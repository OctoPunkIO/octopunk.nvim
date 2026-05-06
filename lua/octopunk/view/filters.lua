-- Filter-key spec for the omnibar / picker. Mirrors the desktop's
-- src/lib/utils/filterKeyDefinitions.js so the two clients accept the
-- same query language. Entries with `values = {}` accept any string and
-- have no static completions today (some, like label/author, will
-- eventually pull from a live loader).
--
-- Three sets:
--   ISSUE_PR  -> for the `#` picker (issues + PRs in the current repo)
--   USER      -> for the `@` picker (GitHub user search)
--   OMNIBAR   -> shorter common-case set
--
-- Each entry: { key, description, values }

local M = {}

local BASE = {
  { key = 'is',           description = 'Type or state',                   values = { 'pr', 'issue', 'open', 'closed', 'merged', 'draft', 'queued', 'locked', 'unlocked', 'public', 'private' } },
  { key = 'type',         description = 'Issue type',                      values = { 'Bug', 'Enhancement', 'Task' } },
  { key = 'state',        description = 'open, closed',                    values = { 'open', 'closed' } },
  { key = 'reason',       description = 'Close reason',                    values = { 'completed', 'not planned' } },
  { key = 'in',           description = 'Search in',                       values = { 'title', 'body', 'comments' } },
  { key = 'author',       description = 'Filter by author',                values = { '@me' } },
  { key = 'assignee',     description = 'Filter by assignee',              values = { '*', 'none', '@me' } },
  { key = 'mentions',     description = '@-mentions a user',               values = { '@me' } },
  { key = 'commenter',    description = 'Comment author',                  values = { '@me' } },
  { key = 'involves',     description = 'Author / assignee / mention / commenter', values = { '@me' } },
  { key = 'user',         description = 'Repos owned by user',             values = {} },
  { key = 'org',          description = 'Repos in organization',           values = {} },
  { key = 'label',        description = 'Filter by label name',            values = {} },
  { key = 'milestone',    description = 'Milestone (name, *, none)',       values = { '*', 'none' } },
  { key = 'project',      description = 'Project number',                  values = {} },
  { key = 'no',           description = 'Missing metadata',                values = { 'label', 'milestone', 'assignee', 'project' } },
  { key = 'linked',       description = 'Linked to PR or issue',           values = { 'pr', 'issue' } },
  { key = 'created',      description = 'Created date (YYYY-MM-DD)',       values = {} },
  { key = 'updated',      description = 'Updated date',                    values = {} },
  { key = 'closed',       description = 'Closed date',                     values = {} },
  { key = 'comments',     description = 'Comment count (>n, n..m)',        values = {} },
  { key = 'interactions', description = 'Reactions + comments count',      values = {} },
  { key = 'reactions',    description = 'Reaction count',                  values = {} },
  { key = 'repo',         description = 'owner/repo',                      values = {} },
  { key = 'language',     description = 'Repository language',             values = {} },
  { key = 'archived',     description = 'In archived repos',               values = { 'true', 'false' } },
  { key = 'sort',         description = 'Sort order',                      values = { 'created', 'updated', 'comments', 'reactions' } },
}

local PR_EXTRA = {
  { key = 'review',                 description = 'Review status',           values = { 'none', 'required', 'approved', 'changes_requested' } },
  { key = 'reviewed-by',            description = 'Reviewed by user',        values = { '@me' } },
  { key = 'review-requested',       description = 'Review requested from',   values = { '@me' } },
  { key = 'user-review-requested',  description = 'Direct review request',   values = { '@me' } },
  { key = 'team-review-requested',  description = 'Team review request',     values = {} },
  { key = 'team',                   description = 'Team mention',            values = {} },
  { key = 'head',                   description = 'PR head branch',          values = {} },
  { key = 'base',                   description = 'PR base branch',          values = {} },
  { key = 'status',                 description = 'Commit status',           values = { 'pending', 'success', 'failure' } },
  { key = 'merged',                 description = 'Merged date',             values = {} },
  { key = 'draft',                  description = 'Draft PR',                values = { 'true', 'false' } },
}

-- GitHub /search/users syntax. Keys here come from
-- docs.github.com/en/search-github/searching-on-github/searching-users.
-- Different vocabulary than issues — `type` selects user vs org, `in`
-- selects login/name/email, etc.
local USER = {
  { key = 'type',      description = 'user or org',                    values = { 'user', 'org' } },
  { key = 'in',        description = 'Search in',                      values = { 'login', 'name', 'email', 'fullname' } },
  { key = 'user',      description = 'Specific user (username)',       values = {} },
  { key = 'org',       description = 'Specific organization',          values = {} },
  { key = 'fullname',  description = 'Full real name',                 values = {} },
  { key = 'repos',     description = 'Repo count (>n, n..m)',          values = {} },
  { key = 'followers', description = 'Follower count (>n, n..m)',      values = {} },
  { key = 'location',  description = 'Geographic location',            values = {} },
  { key = 'language',  description = 'Primary language',               values = {} },
  { key = 'created',   description = 'Account created date',           values = {} },
  { key = 'sort',      description = 'Sort order',                     values = { 'followers', 'repositories', 'joined' } },
}

local function combine(...)
  local out = {}
  for _, list in ipairs({ ... }) do
    for _, e in ipairs(list) do table.insert(out, e) end
  end
  return out
end

M.ISSUE_PR = combine(BASE, PR_EXTRA)
M.USER     = USER

local function index_by_key(spec)
  local m = {}
  for _, e in ipairs(spec) do m[e.key:lower()] = e end
  return m
end

local INDEXES = {
  ['#'] = index_by_key(M.ISSUE_PR),
  ['@'] = index_by_key(M.USER),
}

-- Returns the full key entry (or nil) for a qualifier under `kind`.
function M.lookup(kind, qualifier)
  if not qualifier then return nil end
  local idx = INDEXES[kind]; if not idx then return nil end
  return idx[qualifier:lower()]
end

-- Returns all key entries for `kind`. Used when the user has typed a
-- partial key with no `:` yet (e.g. "auth" should suggest "author:").
function M.keys_for(kind)
  return kind == '#' and M.ISSUE_PR or M.USER
end

-- ----- Value-shape validation ---------------------------------------
-- Open-ended values (those with empty `values` in the spec) accept
-- free input from the user. Some accept any non-whitespace string
-- (label, language, head, base, ...); others have a strict syntax
-- (date, number, owner/repo). When the user is mid-typing one of the
-- strict ones (e.g. `created:202`) we don't want to fire a result
-- search until the value is shape-complete — otherwise we burn API
-- calls on every keystroke and the partial token confuses GitHub's
-- query parser.
--
-- Shape tags map qualifier -> validator. Anything not listed defaults
-- to `string` (any non-empty, non-whitespace token).

local DATE   = 'date'
local NUMBER = 'number'
local REPO   = 'repo'
local STRING = 'string'

local SHAPE = {
  -- issue/PR
  created      = DATE,
  updated      = DATE,
  closed       = DATE,
  merged       = DATE,
  comments     = NUMBER,
  interactions = NUMBER,
  reactions    = NUMBER,
  repo         = REPO,
  -- user
  repos        = NUMBER,
  followers    = NUMBER,
}

local function shape_for(qualifier)
  return SHAPE[qualifier:lower()] or STRING
end

-- A complete date is YYYY-MM-DD with optional comparison prefix or
-- range form. `*` is GitHub's open-ended bound.
local function is_complete_date(v)
  if v:match('^[<>]=?(%d%d%d%d%-%d%d%-%d%d)$') then return true end
  if v:match('^%d%d%d%d%-%d%d%-%d%d$')         then return true end
  if v:match('^%d%d%d%d%-%d%d%-%d%d%.%.%d%d%d%d%-%d%d%-%d%d$') then return true end
  if v:match('^%d%d%d%d%-%d%d%-%d%d%.%.%*$')   then return true end
  if v:match('^%*%.%.%d%d%d%d%-%d%d%-%d%d$')   then return true end
  return false
end

local function is_complete_number(v)
  if v:match('^[<>]=?%d+$')       then return true end
  if v:match('^%d+$')             then return true end
  if v:match('^%d+%.%.%d+$')      then return true end
  if v:match('^%d+%.%.%*$')       then return true end
  if v:match('^%*%.%.%d+$')       then return true end
  return false
end

local function is_complete_repo(v)
  -- owner/repo, both segments non-empty, no embedded whitespace.
  return v:match('^[^/%s]+/[^/%s]+$') ~= nil
end

-- `@me`, `*`, `none` are GitHub-search SHORTCUTS — not real values an
-- entry is restricted to. An entry whose entire `values` list consists
-- of these is open-ended in practice (e.g. `author:` lists `@me` but
-- `author:ldelossa` is also valid).
local SHORTCUT_VALUES = { ['@me'] = true, ['*'] = true, ['none'] = true }

local function is_open_ended(entry)
  if not entry.values or #entry.values == 0 then return true end
  for _, v in ipairs(entry.values) do
    if not SHORTCUT_VALUES[v] then return false end
  end
  return true
end

-- Strips the surrounding double-quotes from a value if it is a
-- complete `"..."` pair. Returns (inner, complete). A bare opening
-- quote with no closing quote is reported as not-complete; the inner
-- content (still including the open quote) comes back unchanged so
-- callers can decide what to do.
local function unquote(value)
  if value:sub(1, 1) ~= '"' then return value, true, false end
  if #value >= 2 and value:sub(-1) == '"' then
    return value:sub(2, -2), true, true
  end
  return value, false, true
end

-- Returns true if the user-typed `value` is a complete, well-formed
-- value for `qualifier` under `kind`. Static-enum qualifiers (is:,
-- state:, type:, ...) are handled by membership; open-ended ones by
-- shape; unknown qualifiers default to "any non-whitespace token".
-- Quoted values are unwrapped before validation.
function M.value_complete(kind, qualifier, value)
  if not value or value == '' then return false end
  local inner, closed, was_quoted = unquote(value)
  if not closed then return false end       -- "...still typing
  if inner == '' then return false end       -- bare ""
  local entry = M.lookup(kind, qualifier)
  if not entry then return true end  -- unknown qualifier, let it through
  if entry.values and #entry.values > 0 then
    for _, v in ipairs(entry.values) do
      if inner:lower() == v:lower() then return true end
    end
    if not is_open_ended(entry) then return false end
  end
  -- Quoted form is the user explicitly asking us to treat the inner
  -- content as a free string (commonly to embed spaces in label /
  -- milestone / branch names). Skip date/number/repo shape checks
  -- there — they wouldn't quote a date anyway.
  if was_quoted then
    return true
  end
  local shape = shape_for(qualifier)
  if shape == DATE   then return is_complete_date(inner)   end
  if shape == NUMBER then return is_complete_number(inner) end
  if shape == REPO   then return is_complete_repo(inner)   end
  -- STRING: any non-whitespace token counts as complete.
  return inner:match('^%S+$') ~= nil
end

local SHAPE_HINTS = {
  [DATE]   = 'expected: YYYY-MM-DD  (>YYYY-MM-DD, YYYY-MM-DD..YYYY-MM-DD, YYYY-MM-DD..*)',
  [NUMBER] = 'expected: N  (>N, >=N, <N, N..M, N..*)',
  [REPO]   = 'expected: owner/repo',
  [STRING] = 'expected: a value',
}

-- Returns a non-selectable suggestion-list item describing the shape
-- expected for `qualifier`. Used while the user is mid-typing.
function M.value_hint_item(kind, qualifier, negate)
  local entry = M.lookup(kind, qualifier)
  local menu
  if entry and entry.values and #entry.values > 0 then
    menu = 'expected: ' .. table.concat(entry.values, ' | ')
  else
    menu = SHAPE_HINTS[shape_for(qualifier)]
  end
  local pfx = negate and '-' or ''
  return {
    _filter = true,
    _hint   = true,
    label   = pfx .. qualifier .. ':',
    menu    = menu,
  }
end

-- ----- Trailing-token parsing + completion helpers -----------------
-- Shared by the picker (`#`/`@` flows in the editor) and the omnibar
-- item stage. The "trailing token" is the last whitespace-delimited
-- chunk of the input — the thing the user is currently typing.

local function starts_with(s, prefix)
  if prefix == '' then return true end
  return s:lower():sub(1, #prefix) == prefix:lower()
end

-- Quote-aware split into (prefix, trailing_token). A space inside an
-- open `"..."` is part of the same token; quoted values like
-- `label:"good first issue"` survive as one trailing chunk. Returns
-- prefix == whole input + last == '' when input ends in whitespace
-- outside any open quote.
local function split_trailing(s)
  local last_start = nil
  local in_quote   = false
  local i, n       = 1, #s
  while i <= n do
    local c = s:sub(i, i)
    if c == '"' then
      if last_start == nil then last_start = i end
      in_quote = not in_quote
    elseif c == ' ' or c == '\t' then
      if not in_quote then last_start = nil end
    else
      if last_start == nil then last_start = i end
    end
    i = i + 1
  end
  if last_start == nil then return s, '' end
  return s:sub(1, last_start - 1), s:sub(last_start)
end

-- Returns one of:
--   { mode = 'empty',  prefix = ... }
--   { mode = 'key',    prefix = ..., partial = 'auth', negate = bool }
--   { mode = 'value',  prefix = ..., qualifier = 'is', value = 'o',
--                      negate = bool }
-- where `prefix` is everything before the trailing token (preserving
-- intra-input whitespace) and `negate` reflects a leading `-` on the
-- trailing token (GitHub search's exclusion marker).
function M.parse_trailing(text)
  if not text or text == '' then
    return { prefix = '', mode = 'empty' }
  end
  local before, last = split_trailing(text)
  if last == '' then
    return { prefix = before, mode = 'empty' }
  end
  local negate = false
  local body   = last
  if body:sub(1, 1) == '-' then
    negate = true
    body   = body:sub(2)  -- may be '' when the user just typed '-'
  end
  -- Leading `:` is the "filter key palette" shortcut. Bare `:` lists
  -- every key; `:la` filters to keys starting with `la` (label,
  -- language). Anything after the `:` becomes the key partial. The
  -- whole `:partial` is the trailing token, so the standard prefix-
  -- based accept cleanly overwrites it with the chosen `key:`.
  if body:sub(1, 1) == ':' then
    return {
      prefix     = before,
      mode       = 'key',
      partial    = body:sub(2),
      negate     = negate,
      from_colon = true,
    }
  end
  local q, v = body:match('^([%w%-]+):(.*)$')
  if q then
    return { prefix = before, mode = 'value', qualifier = q, value = v, negate = negate }
  end
  return { prefix = before, mode = 'key', partial = body, negate = negate }
end

-- Items returned have the shape:
--   { _filter = true, _replace_with = 'is:open ', label = 'is:open',
--     menu = '<description>' }
-- `_replace_with` is what should overwrite the trailing token (already
-- includes the trailing space when the value completes a token). Use
-- `M.render_item` to format for a 1-line suggestion list.

function M.key_completions(kind, partial, negate)
  local pfx = negate and '-' or ''
  local out = {}
  for _, e in ipairs(M.keys_for(kind)) do
    if starts_with(e.key, partial) then
      table.insert(out, {
        _filter       = true,
        _replace_with = pfx .. e.key .. ':',
        label         = pfx .. e.key .. ':',
        menu          = e.description or 'filter',
      })
    end
  end
  return out
end

function M.value_completions(kind, qualifier, partial, negate)
  local entry = M.lookup(kind, qualifier)
  if not entry then return {} end
  local pfx = negate and '-' or ''
  local out = {}
  for _, v in ipairs(entry.values or {}) do
    if starts_with(v, partial) then
      table.insert(out, {
        _filter       = true,
        _replace_with = pfx .. qualifier .. ':' .. v .. ' ',
        label         = pfx .. qualifier .. ':' .. v,
        menu          = entry.description or 'filter',
      })
    end
  end
  return out
end

function M.render_item(item)
  return string.format('%-30s  %s', item.label, item.menu or '')
end

-- One-line summary of available filter keys for `kind`. Used as the
-- omnibar / picker hint row above the suggestion list. Includes a
-- leading label so it's clear what these tokens mean.
function M.hint_string(kind)
  local label = kind == '@' and 'user filters' or 'filters'
  local parts = { label .. ':' }
  for _, e in ipairs(M.keys_for(kind)) do
    table.insert(parts, e.key .. ':')
  end
  table.insert(parts, '(prefix - to negate, "..." for values with spaces)')
  return table.concat(parts, '  ')
end

return M
