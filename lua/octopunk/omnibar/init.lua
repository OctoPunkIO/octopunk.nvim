local Window  = require('octopunk.omnibar.window')
local Parser  = require('octopunk.omnibar.parser')
local Sources = require('octopunk.omnibar.sources')
local Cache   = require('octopunk.omnibar.cache')
local Actions = require('octopunk.actions')
local Icons   = require('octopunk.icons')
local Filters = require('octopunk.view.filters')

local Omnibar = {}
Omnibar.__index = Omnibar

local M = {}

local TTL_ORGS         = 60 * 60
local TTL_ORGS_SEARCH  = 60 * 5
local TTL_REPOS        = 60 * 5
local TTL_ITEMS        = 30
local DEBOUNCE_MS      = 200

function M.new(app)
  local self = setmetatable({}, Omnibar)
  self._app      = app
  self._cache    = Cache.new()
  self._window   = nil
  self._timer    = nil
  self._inflight = {}
  self._last_ref = nil
  return self
end

-- `initial_text` (optional) seeds the input field. Used by the
-- `:Octopunk <text>` shorthand so the user can drop into the omnibar
-- already typed (`:Octopunk cilium/cilium` lands them at the repo
-- stage with the cursor at end-of-line, ready to add a query).
function Omnibar:open(initial_text)
  if self._window and self._window:is_open() then
    if initial_text and initial_text ~= '' then
      self._window:set_text(initial_text)
      self:_refresh()
    end
    return
  end
  self._window = Window.new({
    on_input  = function(text) self:_on_input(text)  end,
    on_submit = function(text) self:_on_submit(text) end,
    on_accept = function(item) self:_on_accept(item) end,
    on_close  = function()     self:_on_close()      end,
  })
  self._window:open()
  if initial_text and initial_text ~= '' then
    self._window:set_text(initial_text)
  end
  self:_refresh()
end

function Omnibar:close()
  if self._window then self._window:close() end
end

function Omnibar:_on_input(_text)
  self:_cancel_timer()
  self._timer = vim.uv.new_timer()
  self._timer:start(DEBOUNCE_MS, 0, vim.schedule_wrap(function()
    self:_refresh()
  end))
end

function Omnibar:_cancel_timer()
  if self._timer then
    pcall(function() self._timer:stop(); self._timer:close() end)
    self._timer = nil
  end
end

function Omnibar:_refresh()
  if not (self._window and self._window:is_open()) then return end
  local text = self._window:get_text()
  local ref  = Parser.parse(text)
  self._last_ref = ref

  -- Hint row: only the item stage accepts GitHub search qualifiers.
  -- Org / repo stages just match against cached lists, so no syntax to
  -- advertise — clear the hint there.
  if ref.stage == 'item' then
    self._window:set_hint(Filters.hint_string('#'))
  else
    self._window:set_hint('')
  end

  if ref.stage == 'org' then
    local locals   = self._cache:get('orgs') or {}
    local searched = (ref.token ~= '' and self._cache:get('orgs:search:' .. ref.token)) or {}
    local merged, seen = {}, {}
    for _, o in ipairs(locals) do
      if not seen[o] then seen[o] = true; table.insert(merged, o) end
    end
    for _, o in ipairs(searched) do
      if not seen[o] then seen[o] = true; table.insert(merged, o) end
    end
    local matches = Parser.filter(merged, ref.token)
    self._window:set_suggestions(matches, function(item)
      return string.format('%s  %s', Icons.get('org'), item)
    end)
    self:_ensure_orgs()
    if ref.token ~= '' then self:_ensure_org_search(ref.token) end
  elseif ref.stage == 'repo' then
    local key = 'repos:' .. ref.org
    local repos = self._cache:get(key) or {}
    local matches = Parser.filter(repos, ref.token)
    self._window:set_suggestions(matches, function(item)
      return string.format('%s  %s/%s', Icons.get('repo'), ref.org, item)
    end)
    self:_ensure_repos(ref.org)
  elseif ref.stage == 'item' then
    -- Filter syntax: when the trailing token of the query portion looks
    -- like a partial filter (key or key:value), surface filter
    -- completions instead of result rows. Falls through to the live
    -- search when the user has typed past a static value list (e.g.
    -- `author:foo`), so the qualifier still narrows the API hit.
    local query = ref.query or ''
    local parsed = Filters.parse_trailing(query)
    if parsed.mode == 'key' and (parsed.partial ~= '' or parsed.negate or parsed.from_colon) then
      local items = Filters.key_completions('#', parsed.partial, parsed.negate)
      if #items > 0 then
        self._window:set_suggestions(items, Filters.render_item)
        return
      end
    elseif parsed.mode == 'value' then
      local items = Filters.value_completions('#', parsed.qualifier, parsed.value, parsed.negate)
      if #items > 0 then
        self._window:set_suggestions(items, Filters.render_item)
        return
      end
      -- No static value completions. Gate the API call on shape
      -- validation: a half-typed date like `created:202` or an open
      -- quote (`label:"good first`) shouldn't hit /search/issues
      -- until the value is complete.
      if not Filters.value_complete('#', parsed.qualifier, parsed.value) then
        local hint = Filters.value_hint_item('#', parsed.qualifier, parsed.negate)
        self._window:set_suggestions({ hint }, Filters.render_item)
        return
      end
    end

    local key = ('items:%s/%s|%s'):format(ref.org, ref.repo, query)
    local items = self._cache:get(key) or {}
    self._window:set_suggestions(items, function(item)
      local kind = item.isPullRequest and 'pr' or 'issue'
      -- Derive a display state from the search-API fields. PRs gain
      -- merged/draft from isMerged/isDraft; everything else collapses
      -- to open/closed.
      local state_key
      if item.isPullRequest and item.isMerged then
        state_key = 'state.merged'
      elseif item.isPullRequest and item.isDraft then
        state_key = 'state.draft'
      elseif item.state == 'closed' then
        state_key = 'state.closed'
      else
        state_key = 'state.open'
      end
      -- Compact format: state, kind, number, title separated by single
      -- spaces. The number is right-padded to 5 cols so titles still
      -- align across rows; the state/kind columns float.
      return string.format('%s %s #%-5d %s',
        Icons.get(state_key), Icons.get(kind), item.number or 0, item.title or '')
    end)
    self:_ensure_items(ref.org, ref.repo, ref.query or '')
  end
end

function Omnibar:_ensure_orgs()
  if self._inflight['orgs'] then return end
  if self._cache:get('orgs') then return end
  self._inflight['orgs'] = true
  Sources.fetch_orgs(function(list, err)
    self._inflight['orgs'] = nil
    if err then
      self._app:log():warn('omnibar: fetch_orgs failed: %s', err)
      return
    end
    -- Prepend the user's own login as a pseudo-org so personal repos are reachable.
    Sources.fetch_user_login(function(login)
      local merged = list or {}
      if login and login ~= '' then
        local seen = {}
        for _, o in ipairs(merged) do seen[o] = true end
        if not seen[login] then table.insert(merged, 1, login) end
      end
      self._cache:set('orgs', merged, TTL_ORGS)
      self:_refresh_if_stage('org')
    end)
  end)
end

function Omnibar:_ensure_org_search(token)
  local key = 'orgs:search:' .. token
  if self._inflight[key] then return end
  if self._cache:get(key) then return end
  self._inflight[key] = true
  Sources.search_orgs(token, function(list, err)
    self._inflight[key] = nil
    if err then
      self._app:log():warn('omnibar: search_orgs(%s) failed: %s', token, err)
      return
    end
    self._cache:set(key, list, TTL_ORGS_SEARCH)
    self:_refresh_if_stage('org')
  end)
end

function Omnibar:_ensure_repos(org)
  local key = 'repos:' .. org
  if self._inflight[key] then return end
  if self._cache:get(key) then return end
  self._inflight[key] = true
  Sources.fetch_repos(org, function(list, err)
    self._inflight[key] = nil
    if err then
      self._app:log():warn('omnibar: fetch_repos(%s) failed: %s', org, err)
      return
    end
    self._cache:set(key, list, TTL_REPOS)
    self:_refresh_if_stage('repo')
  end)
end

function Omnibar:_ensure_items(org, repo, query)
  local key = ('items:%s/%s|%s'):format(org, repo, query)
  if self._inflight[key] then return end
  if self._cache:get(key) then return end
  self._inflight[key] = true
  Sources.fetch_items(org, repo, query, function(list, err)
    self._inflight[key] = nil
    if err then
      self._app:log():warn('omnibar: fetch_items(%s/%s) failed: %s', org, repo, err)
      return
    end
    self._cache:set(key, list, TTL_ITEMS)
    self:_refresh_if_stage('item')
  end)
end

function Omnibar:_refresh_if_stage(stage)
  if not (self._window and self._window:is_open()) then return end
  local ref = self._last_ref or {}
  if ref.stage ~= stage then return end
  self:_refresh()
end

function Omnibar:_on_accept(item)
  if type(item) == 'table' and item._hint then return end
  -- Filter row: replace just the trailing token of the buffer with the
  -- chosen `_replace_with`. The rest of the input (org/repo + earlier
  -- qualifiers) stays put, and refresh re-reads to pick the next stage.
  if type(item) == 'table' and item._filter then
    local full   = self._window:get_text()
    local parsed = Filters.parse_trailing(full)
    self._window:set_text((parsed.prefix or '') .. item._replace_with)
    self:_refresh()
    return
  end
  local ref = self._last_ref
  if not ref then return end
  if ref.stage == 'org' then
    self._window:set_text(item .. '/')
  elseif ref.stage == 'repo' then
    self._window:set_text(ref.org .. '/' .. item .. ' ')
  elseif ref.stage == 'item' then
    self._window:set_text(string.format('%s/%s %s', ref.org, ref.repo, item.number))
  end
  self:_refresh()
end

function Omnibar:_on_submit(text)
  -- <CR> on a filter row commits the filter inline rather than closing
  -- the omnibar — the user is still composing the query.
  local picked = self._window and self._window:selected_item()
  if picked and type(picked) == 'table' and picked._hint then return end
  if picked and type(picked) == 'table' and picked._filter then
    local full   = self._window:get_text()
    local parsed = Filters.parse_trailing(full)
    self._window:set_text((parsed.prefix or '') .. picked._replace_with)
    self:_refresh()
    return
  end

  local ref = Parser.parse(text)
  -- At item stage, <CR> opens the currently highlighted suggestion
  -- without requiring a prior <Tab>. Three cases:
  --   * empty query (`org/repo `, just space)         -> use picked
  --   * non-numeric query (`org/repo crash bug`)      -> use picked
  --   * bare numeric query (`org/repo 123`)           -> use as-is,
  --     so the user can jump to a specific issue/PR by number even
  --     if the suggestion list happens to highlight a different one
  -- The selected item tracks C-n/C-p navigation, so up/down still
  -- changes which entry <CR> opens.
  if ref.stage == 'item' then
    local q = ref.query or ''
    if q == '' or not tonumber(q) then
      if picked and picked.number then
        ref.query = tostring(picked.number)
        ref.token = ref.query
      end
    end
  end
  self._window:close()
  Actions.select(self._app, ref)
end

function Omnibar:_on_close()
  self:_cancel_timer()
end

return M
