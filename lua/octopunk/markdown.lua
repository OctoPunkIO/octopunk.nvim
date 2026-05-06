-- GitHub-aware markdown renderer for comment / description bodies. The
-- only job is to shorten github.com URLs into context-relative display
-- text and emit a link entry per substitution. The original URL stays
-- the OSC 8 hyperlink target -- this plugin never deep-links inside
-- itself, it just makes the rendered text human-readable and clickable.
--
-- Recognized URL kinds (display text shown for same-repo / cross-repo):
--   PR / Issue                     #N           / owner/repo#N
--     with #issuecomment-X anchor  appends ' (comment)'
--   Discussion                     Discussion #N / owner/repo Discussion #N
--     with #discussioncomment-X    appends ' (comment)'
--   Discussions tab                Discussions  / owner/repo Discussions
--   Commit                         {short}      / owner/repo@{short}      (7-char SHA)
--   Tree                           {ref}/{path} / owner/repo:{ref}/{path}
--   Blob                           {filename}   / owner/repo:{filename}
--   Compare                        {spec}       / owner/repo: {spec}
--   Action Run                     Run #N       / owner/repo Run #N
--   Action Job                     Run #N Job   / owner/repo Run #N Job
--   Release tag                    {tag}        / owner/repo@{tag}
--   Releases tab                   Releases     / owner/repo Releases
--   Milestone                      Milestone #N / owner/repo Milestone #N
--   Org Project                    {org} Project #N
--   User Project                   {user}'s Project #N
--   Repository                     owner/repo
--   User profile                   @user
local Box   = require('octopunk.view.box')
local Emoji = require('octopunk.emoji')

local M = {}

local function split_trailing_punct(url)
  local trailing = ''
  while #url > 0 do
    local last = url:sub(-1)
    if last == '.' or last == ',' or last == ')' or last == ';' or last == ':' then
      trailing = last .. trailing
      url = url:sub(1, -2)
    else
      break
    end
  end
  return url, trailing
end

-- Owner/repo segment is alphanumeric plus `.`, `-`, `_`. Lua's `[]` class
-- requires `%` escaping for `.`/`-` here.
local OWNER  = '[%w%.%-_]+'
local REPO   = '[%w%.%-_]+'
local PATTERNS = {
  -- More-specific PR / issue / discussion forms (with comment anchor) first.
  { kind = 'pr_comment',
    pat  = '^(' .. OWNER .. ')/(' .. REPO .. ')/pull/(%d+)#issuecomment%-%d+$',
    map  = function(o, r, n) return { owner=o, repo=r, number=tonumber(n), anchored='comment' } end },
  { kind = 'pr_review_comment',
    pat  = '^(' .. OWNER .. ')/(' .. REPO .. ')/pull/(%d+)#discussion_r%d+$',
    map  = function(o, r, n) return { owner=o, repo=r, number=tonumber(n), anchored='comment' } end },
  { kind = 'pr',
    pat  = '^(' .. OWNER .. ')/(' .. REPO .. ')/pull/(%d+)$',
    map  = function(o, r, n) return { owner=o, repo=r, number=tonumber(n) } end },

  { kind = 'issue_comment',
    pat  = '^(' .. OWNER .. ')/(' .. REPO .. ')/issues/(%d+)#issuecomment%-%d+$',
    map  = function(o, r, n) return { owner=o, repo=r, number=tonumber(n), anchored='comment' } end },
  { kind = 'issue',
    pat  = '^(' .. OWNER .. ')/(' .. REPO .. ')/issues/(%d+)$',
    map  = function(o, r, n) return { owner=o, repo=r, number=tonumber(n) } end },

  { kind = 'discussion_comment',
    pat  = '^(' .. OWNER .. ')/(' .. REPO .. ')/discussions/(%d+)#discussioncomment%-%d+$',
    map  = function(o, r, n) return { owner=o, repo=r, number=tonumber(n), anchored='comment' } end },
  { kind = 'discussion',
    pat  = '^(' .. OWNER .. ')/(' .. REPO .. ')/discussions/(%d+)$',
    map  = function(o, r, n) return { owner=o, repo=r, number=tonumber(n) } end },
  { kind = 'discussions_tab',
    pat  = '^(' .. OWNER .. ')/(' .. REPO .. ')/discussions/?$',
    map  = function(o, r) return { owner=o, repo=r } end },

  { kind = 'commit',
    pat  = '^(' .. OWNER .. ')/(' .. REPO .. ')/commit/(%x+)$',
    map  = function(o, r, sha) return { owner=o, repo=r, sha=sha } end },

  -- Action job (more specific) before action run.
  { kind = 'action_job',
    pat  = '^(' .. OWNER .. ')/(' .. REPO .. ')/actions/runs/(%d+)/job/(%d+)$',
    map  = function(o, r, run, job) return { owner=o, repo=r, run=tonumber(run), job=tonumber(job) } end },
  { kind = 'action_run',
    pat  = '^(' .. OWNER .. ')/(' .. REPO .. ')/actions/runs/(%d+)$',
    map  = function(o, r, run) return { owner=o, repo=r, run=tonumber(run) } end },

  { kind = 'release',
    pat  = '^(' .. OWNER .. ')/(' .. REPO .. ')/releases/tag/([^/]+)$',
    map  = function(o, r, tag) return { owner=o, repo=r, tag=tag } end },
  { kind = 'releases_tab',
    pat  = '^(' .. OWNER .. ')/(' .. REPO .. ')/releases/?$',
    map  = function(o, r) return { owner=o, repo=r } end },

  -- /milestones/N (plural) and /milestone/N (singular) are both used.
  { kind = 'milestone',
    pat  = '^(' .. OWNER .. ')/(' .. REPO .. ')/milestones?/(%d+)$',
    map  = function(o, r, n) return { owner=o, repo=r, number=tonumber(n) } end },

  { kind = 'tree',
    pat  = '^(' .. OWNER .. ')/(' .. REPO .. ')/tree/(.+)$',
    map  = function(o, r, ref) return { owner=o, repo=r, ref_path=ref } end },
  { kind = 'blob',
    pat  = '^(' .. OWNER .. ')/(' .. REPO .. ')/blob/(.+)$',
    map  = function(o, r, ref) return { owner=o, repo=r, ref_path=ref } end },

  { kind = 'compare',
    pat  = '^(' .. OWNER .. ')/(' .. REPO .. ')/compare/(.+)$',
    map  = function(o, r, spec) return { owner=o, repo=r, spec=spec } end },

  { kind = 'org_project',
    pat  = '^orgs/(' .. OWNER .. ')/projects/(%d+)$',
    map  = function(o, n) return { org=o, number=tonumber(n) } end },
  { kind = 'user_project',
    pat  = '^users/(' .. OWNER .. ')/projects/(%d+)$',
    map  = function(u, n) return { user=u, number=tonumber(n) } end },

  -- Bare repo / user must come last.
  { kind = 'repo',
    pat  = '^(' .. OWNER .. ')/(' .. REPO .. ')/?$',
    map  = function(o, r) return { owner=o, repo=r } end },
  { kind = 'user',
    pat  = '^(' .. OWNER .. ')/?$',
    map  = function(o) return { owner=o } end },
}

local function parse_github_url(url)
  local rest = url:match('^https://github%.com/(.+)$')
  if not rest then return nil end
  for _, p in ipairs(PATTERNS) do
    local m = { rest:match(p.pat) }
    if m[1] then
      local out = p.map(table.unpack(m))
      out.kind = p.kind
      return out
    end
  end
  return nil
end

local function basename(path)
  return path:match('([^/]+)$') or path
end

local function display_text(parsed, ctx)
  local same = ctx and parsed.owner and ctx.org == parsed.owner and ctx.repo == parsed.repo
  local k = parsed.kind
  local function repo_prefix() return parsed.owner .. '/' .. parsed.repo end
  local function comment_suffix() return parsed.anchored == 'comment' and ' (comment)' or '' end

  if k == 'pr' or k == 'issue' or k == 'pr_comment' or k == 'issue_comment' or k == 'pr_review_comment' then
    local n = string.format('#%d', parsed.number)
    return (same and n or (repo_prefix() .. n)) .. comment_suffix()
  elseif k == 'discussion' or k == 'discussion_comment' then
    local d = string.format('Discussion #%d', parsed.number)
    return (same and d or (repo_prefix() .. ' ' .. d)) .. comment_suffix()
  elseif k == 'discussions_tab' then
    return same and 'Discussions' or (repo_prefix() .. ' Discussions')
  elseif k == 'commit' then
    local short = parsed.sha:sub(1, 7)
    return same and short or (repo_prefix() .. '@' .. short)
  elseif k == 'tree' then
    return same and parsed.ref_path or (repo_prefix() .. ':' .. parsed.ref_path)
  elseif k == 'blob' then
    local file = basename(parsed.ref_path)
    return same and file or (repo_prefix() .. ':' .. file)
  elseif k == 'compare' then
    return same and parsed.spec or (repo_prefix() .. ': ' .. parsed.spec)
  elseif k == 'action_run' then
    local r = string.format('Run #%d', parsed.run)
    return same and r or (repo_prefix() .. ' ' .. r)
  elseif k == 'action_job' then
    local r = string.format('Run #%d Job', parsed.run)
    return same and r or (repo_prefix() .. ' ' .. r)
  elseif k == 'release' then
    return same and parsed.tag or (repo_prefix() .. '@' .. parsed.tag)
  elseif k == 'releases_tab' then
    return same and 'Releases' or (repo_prefix() .. ' Releases')
  elseif k == 'milestone' then
    local m = string.format('Milestone #%d', parsed.number)
    return same and m or (repo_prefix() .. ' ' .. m)
  elseif k == 'org_project' then
    return string.format('%s Project #%d', parsed.org, parsed.number)
  elseif k == 'user_project' then
    return string.format("%s's Project #%d", parsed.user, parsed.number)
  elseif k == 'repo' then
    return repo_prefix()
  elseif k == 'user' then
    return '@' .. parsed.owner
  end
  return nil
end

-- Replace github URLs in a single line. Returns the rendered text plus
-- a list of `{ start_col, end_col (exclusive), url }` byte ranges within
-- the rendered string.
local function substitute_line(line, ctx)
  if not line or line == '' then return line or '', {} end

  -- Emoji shortcode pass first so the link-search regex below sees
  -- the post-substitution byte offsets directly. Emoji substitution
  -- can't accidentally swallow URL characters (URLs don't contain
  -- `:name:` shortcodes), so the order is safe.
  line = Emoji.substitute(line)

  local out, links = {}, {}

  local function is_word_char(c)
    return c ~= '' and c ~= nil and c:match('[%w_]') ~= nil
  end

  -- Whether the byte span [s, e] in `rendered` overlaps any link
  -- already added by an earlier pass. Used by every post-URL scanner
  -- (mentions, bare PR refs, bare SHAs) to avoid double-marking text
  -- that's already inside a substituted github URL.
  local function span_overlaps_link(s, e)
    for _, lk in ipairs(links) do
      if lk.start_col < e and lk.end_col > (s - 1) then return true end
    end
    return false
  end

  -- After GitHub-URL substitution and emoji substitution, scan the
  -- final rendered line for `@username` mentions and add hover-only
  -- URL extmarks. We do this AFTER the main URL pass so `@user`
  -- spans inside a github.com/<user> link aren't double-marked
  -- (`span_overlaps_link` skip below).
  local function add_user_mentions(rendered)
    local p = 1
    while p <= #rendered do
      -- Match `@<owner>` first. GitHub usernames + organization
      -- logins: alphanumeric + hyphens; first char after `@` MUST
      -- be alphanumeric so we don't match `@@` or `@-foo`.
      local s, e = rendered:find('@[%w][%w%-]*', p)
      if not s then break end
      -- Peek for `/team-slug` to capture team mentions
      -- (`@org/team-name`, used in CODEOWNERS and team @-mentions).
      -- Slug rules are similar to logins. If the suffix matches, the
      -- whole `@org/slug` becomes a single hover span -- the team
      -- branch in fetch_user keys off the `/` to switch query types.
      if rendered:sub(e + 1, e + 1) == '/' then
        local _, team_e = rendered:find('^/[%w][%w%-]*', e + 1)
        if team_e then e = team_e end
      end
      if not span_overlaps_link(s, e) then
        local login = rendered:sub(s + 1, e)
        table.insert(links, {
          start_col = s - 1,
          end_col   = e,
          url       = 'octopunk-user-hover://' .. login,
        })
      end
      p = e + 1
    end
  end

  -- Bare GitHub PR / issue references: `owner/repo#NNNN` (cross-repo,
  -- explicit) and `#NNNN` (same-repo, requires ctx). Both produce a
  -- hover-only `octopunk-issue-hover://` extmark spanning the matched
  -- text. The same scheme covers PRs and issues since github.com's
  -- `/issues/N` route 302s to `/pull/N` for PRs; the popup's fetch
  -- resolves which kind it is.
  local function add_pr_refs(rendered)
    -- Cross-repo first; matching same-repo `#NNNN` afterwards would
    -- otherwise also fire on the `#NNNN` tail of an `owner/repo#NNNN`
    -- match. Adding the cross-repo span first lets the same-repo pass
    -- skip it via the overlap check.
    do
      local p = 1
      while p <= #rendered do
        local s, e = rendered:find('[%w%.%-_]+/[%w%.%-_]+#%d+', p)
        if not s then break end
        local before = s > 1 and rendered:sub(s - 1, s - 1) or ''
        local after  = e < #rendered and rendered:sub(e + 1, e + 1) or ''
        if not is_word_char(before) and not is_word_char(after)
            and not span_overlaps_link(s, e) then
          local owner, repo, n = rendered:sub(s, e):match('^([^/]+)/([^#]+)#(%d+)$')
          if owner and repo and n then
            table.insert(links, {
              start_col = s - 1,
              end_col   = e,
              url       = 'octopunk-issue-hover://' .. owner .. '/' .. repo .. '/' .. n,
            })
          end
        end
        p = e + 1
      end
    end
    if not (ctx and ctx.org and ctx.repo) then return end
    local p = 1
    while p <= #rendered do
      local s, e = rendered:find('#%d+', p)
      if not s then break end
      local before = s > 1 and rendered:sub(s - 1, s - 1) or ''
      local after  = e < #rendered and rendered:sub(e + 1, e + 1) or ''
      if not is_word_char(before) and not is_word_char(after)
          and not span_overlaps_link(s, e) then
        local n = rendered:sub(s + 1, e)
        table.insert(links, {
          start_col = s - 1,
          end_col   = e,
          url       = 'octopunk-issue-hover://' .. ctx.org .. '/' .. ctx.repo .. '/' .. n,
        })
      end
      p = e + 1
    end
  end

  -- Bare commit SHA: 7-40 hex chars at a word boundary. We require at
  -- least one a-f letter to filter out the most common false positives
  -- (long all-digit IDs, timestamps, port numbers, etc.) — a random
  -- 7-char hex has a ~99.4% chance of containing an a-f letter, so
  -- real short-SHAs almost always survive. Same-repo only; cross-repo
  -- `owner/repo@<sha>` isn't a syntax humans actually type, only the
  -- URL form does, and that's already handled by the URL pass.
  local function add_commit_refs(rendered)
    if not (ctx and ctx.org and ctx.repo) then return end
    local p = 1
    while p <= #rendered do
      local s, e = rendered:find('%x%x%x%x%x%x%x+', p)
      if not s then break end
      local len = e - s + 1
      if len <= 40 then
        local before = s > 1 and rendered:sub(s - 1, s - 1) or ''
        local after  = e < #rendered and rendered:sub(e + 1, e + 1) or ''
        if not is_word_char(before) and not is_word_char(after)
            and not span_overlaps_link(s, e) then
          local sha = rendered:sub(s, e)
          if sha:lower():find('[a-f]') then
            table.insert(links, {
              start_col = s - 1,
              end_col   = e,
              url       = 'octopunk-commit-hover://' .. ctx.org .. '/' .. ctx.repo .. '/' .. sha,
            })
          end
        end
      end
      p = e + 1
    end
  end

  local rendered_so_far, pos = 0, 1
  while pos <= #line do
    local s, e = line:find('https://github%.com/[^%s%)%]>]+', pos)
    if not s then
      table.insert(out, line:sub(pos))
      break
    end

    if s > pos then
      local pre = line:sub(pos, s - 1)
      table.insert(out, pre)
      rendered_so_far = rendered_so_far + #pre
    end

    local raw = line:sub(s, e)
    local stripped, trailing = split_trailing_punct(raw)
    local parsed = parse_github_url(stripped)
    local display = parsed and display_text(parsed, ctx)

    if display then
      table.insert(out, display)
      -- Commit URLs get a custom hover scheme so the View's hover
      -- handler can fetch the commit's metadata + show a popup.
      -- The original github.com URL is preserved by the dispatcher
      -- when the user clicks (vim.ui.open opens the browser).
      local url = stripped
      if parsed.kind == 'commit' then
        url = string.format('octopunk-commit-hover://%s/%s/%s',
          parsed.owner, parsed.repo, parsed.sha)
      end
      table.insert(links, {
        start_col = rendered_so_far,
        end_col   = rendered_so_far + #display,
        url       = url,
      })
      rendered_so_far = rendered_so_far + #display
      if trailing ~= '' then
        table.insert(out, trailing)
        rendered_so_far = rendered_so_far + #trailing
      end
    else
      table.insert(out, raw)
      rendered_so_far = rendered_so_far + #raw
    end
    pos = e + 1
  end
  local rendered = table.concat(out)
  add_user_mentions(rendered)
  add_pr_refs(rendered)
  add_commit_refs(rendered)
  return rendered, links
end

-- Multi-line render. Returns:
--   { lines = {...}, links = {{ row, start_col, end_col, url }, ...} }
-- with row 0-indexed against `lines` and start/end_col in bytes.
function M.render_body(text, opts)
  opts = opts or {}
  if not text or text == '' then return { lines = {}, links = {} } end

  local out_lines, out_links = {}, {}
  for line in (text .. '\n'):gmatch('([^\n]*)\n') do
    local rendered, line_links = substitute_line(line, opts.ctx)
    if opts.wrap then
      local wrapped, wrapped_links = Box.wrap_with_links(rendered, opts.wrap, line_links)
      local off = #out_lines
      for _, l in ipairs(wrapped) do table.insert(out_lines, l) end
      for _, lk in ipairs(wrapped_links) do
        lk.row = lk.row + off
        table.insert(out_links, lk)
      end
    else
      local row = #out_lines
      table.insert(out_lines, rendered)
      for _, lk in ipairs(line_links) do
        lk.row = row
        table.insert(out_links, lk)
      end
    end
  end
  if out_lines[#out_lines] == '' then table.remove(out_lines) end

  return { lines = out_lines, links = out_links }
end

-- Test hooks
M._parse_github_url = parse_github_url
M._display_text     = display_text
M._substitute_line  = substitute_line

return M
