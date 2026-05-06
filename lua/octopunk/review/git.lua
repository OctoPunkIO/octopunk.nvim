-- Synchronous git helpers used during review mode. Sync because each
-- call is a quick local operation (read-blob, checkout, rev-parse) and
-- the user's UI has just demanded the action — async would only hide
-- failures behind callbacks.
--
-- Credential helper override: any operation that triggers a lazy blob
-- fetch on a `--filter=blob:none` partial clone (checkout, diff, show
-- of an unfetched blob) goes over the network and must authenticate.
-- Inheriting the user's configured chain is fragile: vscode-server
-- installs leave behind stale node-binary helpers; any GUI helper
-- (gnome-ssh-askpass, ...) fails in headless/SSH sessions. We clear
-- the inherited chain (`credential.helper=` empty resets it) and
-- install `gh auth git-credential`, the same mechanism `gh pr
-- checkout` uses internally — auth via gh's stored token, no user
-- config mutation. Harmless on local-only ops (rev-parse, log) and
-- on public repos that wouldn't need auth anyway.
local CREDENTIAL_OVERRIDE = {
  '-c', 'credential.helper=',
  '-c', 'credential.helper=!gh auth git-credential',
}

local M = {}

-- Wrap a git argv with the credential override. Pass the arguments
-- AFTER `git` (e.g. `git_cmd({ 'rev-parse', 'HEAD' })`).
local function git_cmd(args)
  local out = { 'git' }
  for _, a in ipairs(CREDENTIAL_OVERRIDE) do table.insert(out, a) end
  for _, a in ipairs(args) do table.insert(out, a) end
  return out
end

local function sh(args)
  return vim.system(git_cmd(args), { text = true }):wait()
end

-- Public: callers outside this module that need to run an arbitrary
-- git command with the same credential override (Review.enter's
-- async fetch + checkout). Returns the full argv ready for vim.system.
function M.cmd(args)
  return git_cmd(args)
end

-- HEAD's full SHA, or nil on failure.
function M.head_sha()
  local r = sh({ 'rev-parse', 'HEAD' })
  if r.code ~= 0 then return nil end
  return vim.trim(r.stdout or '')
end

function M.current_branch()
  local r = sh({ 'rev-parse', '--abbrev-ref', 'HEAD' })
  if r.code ~= 0 then return nil end
  return vim.trim(r.stdout or '')
end

-- True when HEAD is detached (current_branch == 'HEAD').
function M.is_detached()
  return M.current_branch() == 'HEAD'
end

-- Read the contents of `path` at the given git ref / sha. Returns the
-- bytes (string) on success or nil on failure (file didn't exist at
-- that ref, ref doesn't exist, etc.). Empty string is a valid result
-- for a touched-then-emptied file.
function M.read_blob(ref, path)
  if not ref or not path then return nil end
  local r = sh({ 'show', string.format('%s:%s', ref, path) })
  if r.code ~= 0 then return nil end
  return r.stdout or ''
end

-- The merge-base of two refs. Used to compute the "base" SHA for a PR
-- diff: GitHub's diff is `merge-base(base, head)..head`, not raw
-- `base..head`, so a comment-anchored diff in our view matches what
-- the reviewer sees on github.com.
function M.merge_base(a, b)
  local r = sh({ 'merge-base', a, b })
  if r.code ~= 0 then return nil end
  return vim.trim(r.stdout or '')
end

-- Checkout a sha or branch. Returns (true, nil) or (false, stderr).
-- We do NOT pass --detach for shas; git auto-detaches when the target
-- isn't a branch tip, which is exactly what we want for "view this
-- intermediate commit".
function M.checkout(target)
  local r = sh({ 'checkout', target })
  if r.code == 0 then return true end
  return false, r.stderr ~= '' and r.stderr or 'unknown'
end

-- List of file paths changed between two refs. We use `git diff --name-only`
-- because we want a clean list; downstream code reads the per-file diff
-- separately when the user opens a file.
function M.changed_files(base_sha, head_sha)
  local r = sh({ 'diff', '--name-only', base_sha, head_sha })
  if r.code ~= 0 then return {} end
  local out = {}
  for path in (r.stdout or ''):gmatch('[^\n]+') do
    table.insert(out, path)
  end
  return out
end

-- Commit list (oldest-first) on the PR's history, given base and head
-- shas. Each entry: { sha, short_sha, subject, author, date }.
function M.commits(base_sha, head_sha)
  -- %H = full sha, %h = short, %s = subject, %an = author name,
  -- %aI = author ISO 8601. Use ASCII unit separator (\x1f) as field
  -- delimiter so embedded tabs/spaces in commit subjects don't break
  -- parsing. --reverse for chronological.
  local r = sh({
    'log', '--reverse', '--no-merges',
    '--pretty=format:%H\x1f%h\x1f%s\x1f%an\x1f%aI',
    string.format('%s..%s', base_sha, head_sha),
  })
  if r.code ~= 0 then return {} end
  local out = {}
  for line in (r.stdout or ''):gmatch('[^\n]+') do
    local sha, short, subject, author, date = line:match('^([^\x1f]*)\x1f([^\x1f]*)\x1f([^\x1f]*)\x1f([^\x1f]*)\x1f(.*)$')
    if sha then
      table.insert(out, {
        sha     = sha,
        short   = short,
        subject = subject,
        author  = author,
        date    = date,
      })
    end
  end
  return out
end

-- Files changed by a single commit (vs its parent).
function M.commit_files(sha)
  local r = sh({ 'show', '--name-only', '--pretty=format:', sha })
  if r.code ~= 0 then return {} end
  local out = {}
  for path in (r.stdout or ''):gmatch('[^\n]+') do
    table.insert(out, path)
  end
  return out
end

-- Parse `--numstat` output into a list of { path, added, removed }.
-- Lines are `<added>\t<removed>\t<path>`. Binary files emit `-\t-\t<path>`
-- which we surface as added=0/removed=0 with a `binary=true` flag so
-- the renderer can show a placeholder rather than `+0 -0`.
local function parse_numstat(s)
  local out = {}
  for line in (s or ''):gmatch('[^\n]+') do
    local a, r, path = line:match('^(%S+)\t(%S+)\t(.+)$')
    if path then
      local added   = tonumber(a) or 0
      local removed = tonumber(r) or 0
      table.insert(out, {
        path    = path,
        added   = added,
        removed = removed,
        binary  = a == '-' and r == '-',
      })
    end
  end
  return out
end

-- Per-file added/removed counts for the diff between two refs.
function M.numstat(base_sha, head_sha)
  local r = sh({ 'diff', '--numstat', base_sha, head_sha })
  if r.code ~= 0 then return {} end
  return parse_numstat(r.stdout)
end

-- Per-file added/removed counts for a single commit (vs its parent).
function M.commit_numstat(sha)
  local r = sh({ 'show', '--numstat', '--pretty=format:', sha })
  if r.code ~= 0 then return {} end
  return parse_numstat(r.stdout)
end

-- Full message of a commit. Useful for the hover popup.
function M.commit_message(sha)
  local r = sh({ 'log', '-1', '--pretty=format:%B', sha })
  if r.code ~= 0 then return '' end
  return r.stdout or ''
end

-- The diff for a single file between two refs, in unified format. We
-- pass `-U999999` so the entire file is in the hunk; chunk-matching
-- against threads then has the full context to anchor against.
function M.diff_file(base_sha, head_sha, path)
  local r = sh({
    'diff', '-U999999', '--no-color',
    base_sha, head_sha, '--', path,
  })
  if r.code ~= 0 then return nil end
  return r.stdout or ''
end

-- The unified diff for a single commit, single file (vs its parent).
function M.diff_commit_file(sha, path)
  local r = sh({
    'show', '-U999999', '--no-color',
    '--pretty=format:', sha, '--', path,
  })
  if r.code ~= 0 then return nil end
  -- `git show --pretty=format:` still emits a leading blank line; trim.
  local s = r.stdout or ''
  s = s:gsub('^\n', '')
  return s
end

return M
