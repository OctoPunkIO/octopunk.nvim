-- Active review session — single slot, module-level. There can only be
-- one git working tree per Neovim process, so nesting reviews is not
-- supported.
--
-- Lifecycle:
--   M.enter(app)          -- clone-or-verify cwd, gh pr checkout, save prior branch
--   M.checkout_commit(sha)-- view a specific commit (still under the session)
--   M.return_to_head()    -- back to the PR branch HEAD
--   M.exit(app)           -- git checkout <prior_branch>; clear slot
--
-- The session also caches data fetched from GitHub:
--   meta { pr_id, head_sha, base_sha, commits, threads, pending, viewer }
-- so the view can render the review pane without re-fetching on every
-- redraw. Refresh() pulls the meta again.

local Sources = require('octopunk.review.sources')
local Git     = require('octopunk.review.git')
local Spinner = require('octopunk.spinner')

local M = {}

-- Keys: ref (org/repo/number), prior_branch (string), cwd (string),
-- pr_branch (string, the branch gh pr checkout landed us on), meta
-- (table, see Sources.fetch_meta), viewing_sha (nil = HEAD; otherwise
-- a specific commit's sha for "viewing this commit only").
local _active = nil

-- Set while an async enter() is in flight to short-circuit re-entry.
-- Without this, a user mashing `c` would queue multiple gh-pr-checkout
-- runs in parallel against the same working tree.
local _pending = false

local function ref_from_current_buffer()
  local ok, ref = pcall(vim.api.nvim_buf_get_var, 0, 'octopunk_view_ref')
  if not ok or type(ref) ~= 'table' then
    return nil, 'must be run from a PR view buffer'
  end
  if not (ref.org and ref.repo and ref.number) then
    return nil, 'octopunk_view_ref is malformed'
  end
  return ref, nil
end

local function sh(cmd)
  return vim.system(cmd, { text = true }):wait()
end

-- Convenience: run `git <args>` with the credential override applied.
local function gsh(args)
  return vim.system(Git.cmd(args), { text = true }):wait()
end

local function in_git_repo()
  return gsh({ 'rev-parse', '--is-inside-work-tree' }).code == 0
end

local function parse_github_url(url)
  if not url or url == '' then return nil end
  local owner, repo = url:match('github%.com[:/]([^/]+)/([^/%s]+)')
  if not (owner and repo) then return nil end
  repo = repo:gsub('%.git$', '')
  return { owner = owner, repo = repo }
end

-- Returns the remote name that matches target, or nil. Prefers
-- 'origin' when it matches (common single-remote setup); otherwise
-- the first matching remote.
local function find_matching_remote(target)
  local r = gsh({ 'remote', '-v' })
  if r.code ~= 0 then return nil end
  local t_owner, t_repo = target:match('^([^/]+)/(.+)$')
  if not (t_owner and t_repo) then return nil end
  local olower = t_owner:lower()
  local nlower = t_repo:lower()

  local first_match = nil
  for line in (r.stdout or ''):gmatch('[^\n]+') do
    local remote_name, url = line:match('^(%S+)%s+(%S+)%s+%(')
    local parsed = parse_github_url(url)
    if parsed
        and parsed.owner:lower() == olower
        and parsed.repo:lower()  == nlower then
      if remote_name == 'origin' then return 'origin' end
      first_match = first_match or remote_name
    end
  end
  return first_match
end

local function tracked_tree_clean()
  local a = gsh({ 'diff', '--quiet' })
  local b = gsh({ 'diff', '--cached', '--quiet' })
  return a.code == 0 and b.code == 0
end

-- Async session entry. Sync prechecks (in_git_repo, remote match,
-- tracked-tree-clean, current-branch) run first because they're fast
-- local git calls; the slow ops (`gh repo clone`, `gh pr checkout`) run
-- via vim.system callbacks with a spinner so the editor stays responsive.
--
-- callback signature: function(ok, active_or_err) where ok is bool.
-- callback may be nil. Returns nothing useful synchronously.
function M.enter(app, callback)
  local log = app:log()
  callback = callback or function() end

  if _pending then
    log:info('review: a checkout is already in progress')
    callback(false, 'in progress')
    return
  end

  local ref, err = ref_from_current_buffer()
  if err then log:error('review: %s', err); callback(false, err); return end

  if _active then
    if _active.ref.org == ref.org
        and _active.ref.repo == ref.repo
        and _active.ref.number == ref.number then
      log:info('review: already in session for this PR')
      callback(true, _active); return
    end
    local msg = string.format('already in review for %s/%s#%d; exit first',
      _active.ref.org, _active.ref.repo, _active.ref.number)
    log:error('review: %s', msg)
    callback(false, msg); return
  end

  local target = ref.org .. '/' .. ref.repo
  local cwd = vim.fn.getcwd()

  local need_clone = false
  local fetch_remote = nil
  if in_git_repo() then
    fetch_remote = find_matching_remote(target)
    if not fetch_remote then
      local msg = string.format("no remote in cwd points to '%s'; check `git remote -v`", target)
      log:error('review: %s', msg); callback(false, msg); return
    end
    if not tracked_tree_clean() then
      local msg = 'uncommitted changes in tracked files; commit, stash, or revert first'
      log:error('review: %s', msg); callback(false, msg); return
    end
  else
    need_clone = true
  end

  _pending = true
  local spinner = Spinner.start(need_clone
    and string.format('cloning %s…', target)
    or  string.format('checking out PR #%d…', ref.number))

  local function finish(ok, payload)
    _pending = false
    if spinner then spinner.stop() end
    callback(ok, payload)
  end

  local function do_pr_checkout(fetch_remote)
    -- Save what to restore on `:Octopunk review-exit`. If we're
    -- already on a detached HEAD on entry, the sha is the right
    -- "prior" to return to; otherwise the branch name.
    local prior = Git.current_branch()
    if not prior or prior == '' or prior == 'HEAD' then
      prior = Git.head_sha() or prior
    end
    if not prior or prior == '' then
      log:error('review: could not determine prior ref')
      finish(false, 'no prior ref'); return
    end

    local pr_branch = string.format('octopunk-pr-%d', ref.number)

    -- If we're already on the PR's branch (leftover from a previous
    -- nvim session), git refuses to fetch into a checked-out branch
    -- ("fatal: refusing to fetch into branch ... checked out at"). We
    -- detach HEAD to free the branch, then proceed with fetch +
    -- checkout. Save the SHA as prior so :review-exit returns to that
    -- same commit (detached); we have no better answer because the
    -- pre-existing session's prior wasn't recorded.
    if prior == pr_branch then
      log:info('review: already on %s; detaching HEAD before fetch', pr_branch)
      prior = Git.head_sha() or prior
      local ok, err = Git.checkout('--detach')
      if not ok then
        log:error('review: detach failed: %s', err or 'unknown')
        finish(false, err); return
      end
    end

    -- Direct fetch + checkout, NOT `gh pr checkout`:
    --   * `gh pr checkout` resolves the PR's head branch on the remote
    --     and fetches it. That fails the moment the head branch was
    --     deleted (post-merge) or lives on a fork the local repo
    --     doesn't have configured.
    --   * GitHub maintains `refs/pull/<N>/head` as a virtual ref on the
    --     upstream repo for the lifetime of the PR — open, closed,
    --     merged, branch-deleted, fork or same-repo. Fetching that ref
    --     into a local branch always works.
    --
    -- The local branch is `octopunk-pr-<N>` (force-overwritten on each
    -- entry via the `+` refspec prefix so a stale leftover from a
    -- previous session doesn't cause a non-fast-forward failure).
    --
    -- Credential helper override: a private-repo fetch needs auth.
    -- Inheriting the user's configured credential helper is fragile
    -- (vscode-server installs leave stale node-binary helpers around;
    -- any GUI helper will fail in headless / SSH sessions). We clear
    -- the inherited chain and substitute `gh auth git-credential` —
    -- the same mechanism `gh pr checkout` uses internally — so auth
    -- routes through gh's stored token. Public repos don't need this
    -- but it's harmless for them.
    local refspec = string.format('+refs/pull/%d/head:refs/heads/%s', ref.number, pr_branch)

    spinner.update(string.format('fetching PR #%d (refs/pull/%d/head)…', ref.number, ref.number))
    log:info('review: fetching PR #%d into %s (prior ref: %s)', ref.number, pr_branch, prior)

    -- Git.cmd injects the credential.helper override (see review/git.lua)
    -- so a partial-clone lazy blob fetch during checkout succeeds even
    -- when the user's configured helper is broken (stale vscode-server
    -- node binary, GUI askpass with no display, etc.).
    vim.system(Git.cmd({ 'fetch', fetch_remote or 'origin', refspec }), { text = true }, function(fout)
      vim.schedule(function()
        if fout.code ~= 0 then
          local msg = fout.stderr ~= '' and fout.stderr or ('git exited ' .. fout.code)
          log:error('review: fetch refs/pull/%d/head failed: %s', ref.number, msg)
          finish(false, msg); return
        end

        spinner.update(string.format('checking out %s…', pr_branch))
        vim.system(Git.cmd({ 'checkout', pr_branch }), { text = true }, function(cout)
          vim.schedule(function()
            if cout.code ~= 0 then
              local msg = cout.stderr ~= '' and cout.stderr or ('git exited ' .. cout.code)
              log:error('review: git checkout %s failed: %s', pr_branch, msg)
              finish(false, msg); return
            end
            _active = {
              ref          = ref,
              prior_branch = prior,
              cwd          = cwd,
              pr_branch    = pr_branch,
              meta         = nil,
              viewing_sha  = nil,
            }
            log:info('review: entered for %s/%s#%d', ref.org, ref.repo, ref.number)
            finish(true, _active)
          end)
        end)
      end)
    end)
  end

  if need_clone then
    -- Partial clone (`--filter=blob:none`): pull commit + tree objects
    -- only; file blobs lazy-fetch on demand. Cuts a multi-minute clone
    -- of a big repo (cilium, linux) down to seconds, with the first
    -- `git show <ref>:<path>` per file incurring a small one-shot fetch.
    --
    -- We deliberately avoid `--depth=N` shallow clones: `git diff`,
    -- `git merge-base`, and `git log base..head` all need reachable
    -- history to compute the PR's diff and commit list, and a shallow
    -- boundary can amputate that history unpredictably. Partial clone
    -- keeps the full commit graph, just defers blob payloads.
    log:info('review: cwd is not a git repo; cloning %s into . (--filter=blob:none)', target)
    spinner.update(string.format('cloning %s…', target))
    vim.system(
      { 'gh', 'repo', 'clone', target, '.', '--', '--filter=blob:none' },
      { text = true },
      function(out)
        vim.schedule(function()
          if out.code ~= 0 then
            local msg = out.stderr ~= '' and out.stderr or ('gh exited ' .. out.code)
            log:error('review: clone failed: %s', msg)
            finish(false, msg); return
          end
          do_pr_checkout(fetch_remote)
        end)
      end)
  else
    do_pr_checkout(fetch_remote)
  end
end

function M.exit(app)
  local log = app:log()
  if not _active then
    log:error('review: no active review session')
    return
  end

  local cwd = vim.fn.getcwd()
  if cwd ~= _active.cwd then
    log:error("review: cwd is '%s' but session began in '%s'; cd back first",
      cwd, _active.cwd)
    return
  end

  log:info('review: switching back to %s', _active.prior_branch)
  local ok, err = Git.checkout(_active.prior_branch)
  if not ok then
    log:error('review: git checkout %s failed: %s', _active.prior_branch, err or 'unknown')
    return
  end

  log:info('review: exited; back on %s', _active.prior_branch)
  _active = nil
end

-- Teardown variant intended for autocmd-driven cleanup (BufWipeout
-- on the view tied to the active session). Differences from
-- `M.exit`:
--   * Only acts when `_active` belongs to the given ref. A dying
--     tab for an unrelated PR mustn't restore another PR's branch.
--   * On cwd mismatch, it ALWAYS clears `_active` so a future
--     `r` from another tab can enter review. The git working tree
--     is left on whatever branch it's on, and the user gets a
--     warning so they can `git checkout` manually if they care.
--     The alternative -- refusing to clear the slot -- is what
--     locked users out before this was added.
function M.cleanup(app, ref)
  if not _active then return end
  if not (ref and _active.ref.org == ref.org
              and _active.ref.repo == ref.repo
              and _active.ref.number == ref.number) then
    return
  end
  local log = app:log()
  local cwd = vim.fn.getcwd()
  if cwd == _active.cwd then
    local ok, err = Git.checkout(_active.prior_branch)
    if ok then
      log:info('review: tab closed; restored prior branch %s', _active.prior_branch)
    else
      log:warn('review: tab closed but git checkout %s failed: %s',
        _active.prior_branch, err or 'unknown')
    end
  else
    log:warn(
      "review: tab closed; cwd has moved from '%s' to '%s', leaving git on %s. "
      .. 'Run `git checkout %s` from the original cwd to restore.',
      _active.cwd, cwd, _active.pr_branch or '?', _active.prior_branch)
  end
  _active = nil
end

-- True iff there's an active session AND it belongs to the given
-- ref. Used by autocmds to decide whether a tab teardown should
-- trigger cleanup.
function M.active_for(ref)
  if not (_active and ref) then return false end
  return _active.ref.org == ref.org
     and _active.ref.repo == ref.repo
     and _active.ref.number == ref.number
end

-- Refresh `meta` from GitHub. callback(active) on completion;
-- `active.meta` is populated.
function M.refresh(callback)
  if not _active then
    if callback then callback(nil, 'no active session') end
    return
  end
  Sources.fetch_meta(_active.ref.org, _active.ref.repo, _active.ref.number,
    function(meta, err)
      if err or not meta then
        if callback then callback(nil, err or 'fetch failed') end
        return
      end
      if not _active then
        -- Session ended while we were fetching; drop the result.
        if callback then callback(nil, 'session ended') end
        return
      end
      _active.meta = meta
      if callback then callback(_active) end
    end)
end

-- Move git HEAD to a specific commit on the PR. Auto-detaches because
-- intermediate commits aren't branch tips. `viewing_sha` is updated so
-- thread anchoring uses the right commit reference.
function M.checkout_commit(sha)
  if not _active then return false, 'no active session' end
  if not sha or sha == '' then return false, 'sha required' end
  local ok, err = Git.checkout(sha)
  if not ok then return false, err end
  _active.viewing_sha = sha
  return true
end

-- Return to the PR branch's HEAD (re-attach if detached). When the
-- session was started by `gh pr checkout`, _active.pr_branch is the
-- branch we should land back on.
function M.return_to_head()
  if not _active then return false, 'no active session' end
  local target = _active.pr_branch or _active.ref.head_ref
  if not target or target == '' then
    -- Fall back to the head sha; user ends up detached but on the right commit.
    target = _active.meta and _active.meta.head_sha
  end
  if not target then return false, 'no head branch known' end
  local ok, err = Git.checkout(target)
  if not ok then return false, err end
  _active.viewing_sha = nil
  return true
end

function M.is_active()  return _active ~= nil end
function M.active()     return _active        end
function M.viewing_sha()
  if not _active then return nil end
  return _active.viewing_sha or (_active.meta and _active.meta.head_sha)
end

-- The "effective base" for a PR-level diff is the merge-base of
-- (base_sha, head_sha) — i.e. where the PR forked off. base_sha alone
-- is the *current* tip of the target branch, which on a merged PR
-- (or any PR where the base has advanced) drags in every commit on
-- main since fork. github.com's web UI does the same merge-base
-- computation under the hood. We cache the result on the session so
-- repeated lookups (file list, per-file diff, thread anchoring) stay
-- cheap.
function M.effective_base_sha()
  if not _active or not _active.meta then return nil end
  if _active.merge_base_sha then return _active.merge_base_sha end
  local mb = Git.merge_base(_active.meta.base_sha, _active.meta.head_sha)
  _active.merge_base_sha = mb or _active.meta.base_sha
  return _active.merge_base_sha
end

-- Test hooks.
M._reset             = function() _active = nil end
M._set_active        = function(s) _active = s  end
M._ref_from_current  = ref_from_current_buffer
M._parse_github_url  = parse_github_url

return M
