-- A picker for `#` (issues / PRs in the current repo) and `@` (GitHub
-- users) triggered by the editor float. Uses the same bottom-pinned
-- input + suggestion-list window the omnibar uses, since full-text
-- search of these resources doesn't fit Vim's native pum (every
-- keystroke needs a fresh API hit and pum's client-side filtering
-- gets in the way).
--
-- On submit:
--   the chosen item's `insert_word` is appended at the editor's
--   current cursor position via the on_pick callback. The trigger char
--   (`#`/`@`) was already typed by the user and stays put.
local Window  = require('octopunk.omnibar.window')
local Icons   = require('octopunk.icons')
local Filters = require('octopunk.view.filters')

local M = {}

local DEBOUNCE_MS = 200

local function decode(stdout)
  if not stdout or stdout == '' then return nil end
  local ok, parsed = pcall(vim.json.decode, stdout, { luanil = { object = true } })
  if not ok then return nil end
  return parsed
end

local function fetch_issues(org, repo, query, callback)
  local q = ('repo:' .. org .. '/' .. repo .. ' ' .. (query or '')):gsub('%s+$', '')
  local args = {
    'gh', 'api', 'search/issues?q=' .. q:gsub(' ', '+') .. '&per_page=20',
    '--jq', '[.items[] | { number, title, state, ' ..
            'isPullRequest: (.pull_request != null), ' ..
            'isMerged: (.pull_request.merged_at != null), ' ..
            'isDraft: (.draft // false) }]',
  }
  vim.system(args, { text = true }, function(out)
    vim.schedule(function() callback(out.code == 0 and (decode(out.stdout) or {}) or {}) end)
  end)
end

local function fetch_users(query, callback)
  if not query or query == '' then callback({}); return end
  local q = (query .. ' type:user'):gsub(' ', '+')
  local args = {
    'gh', 'api', 'search/users?q=' .. q .. '&per_page=20',
    '--jq', '[.items[] | { login }]',
  }
  vim.system(args, { text = true }, function(out)
    vim.schedule(function() callback(out.code == 0 and (decode(out.stdout) or {}) or {}) end)
  end)
end

local function issue_state_key(item)
  if item.isPullRequest and item.isMerged then return 'state.merged' end
  if item.isPullRequest and item.isDraft  then return 'state.draft'  end
  if item.state == 'closed'                then return 'state.closed' end
  return 'state.open'
end

local function render_issue_item(item)
  return string.format('%s %s #%-5d %s',
    Icons.get(issue_state_key(item)),
    Icons.get(item.isPullRequest and 'pr' or 'issue'),
    item.number or 0, item.title or '')
end

local function render_user_item(item)
  return '@' .. (item.login or '')
end

-- ----- Filter-syntax support ----------------------------------------
-- GitHub's /search/issues and /search/users query languages both
-- support `qualifier:value` tokens mixed with free text. When the last
-- token in the picker's input looks like a partial filter, we suggest
-- the valid completions instead of running a result-search hit.
--
-- Three states for the trailing token:
--   "<key>:<val>" -> show value completions for that key
--   "<partial>"   -> show key completions (e.g. "auth" -> "author:")
--   ""            -> ordinary result search
-- The `kind` ('#' or '@') decides which key spec applies; see
-- view/filters.lua for the per-kind list.

local parse_trailing    = Filters.parse_trailing
local key_completions   = Filters.key_completions
local value_completions = Filters.value_completions
local render_filter_item = Filters.render_item

-- Generic open. kind = '#' or '@'. opts = { ctx = { org, repo }, on_pick = fn }.
local function open(kind, opts)
  opts = opts or {}
  local prev_win = vim.api.nvim_get_current_win()
  local last_query

  local window = Window.new({})
  local current_items = {}
  local debounce_timer

  local function stop_debounce()
    if debounce_timer then
      pcall(function() debounce_timer:stop(); debounce_timer:close() end)
      debounce_timer = nil
    end
  end

  local function refresh()
    local query = window:get_text()
    last_query = query

    -- Filter syntax takes precedence: if the last token is a partial
    -- key or "key:partial", show filter completions and skip the API.
    local parsed = parse_trailing(query)
    if parsed.mode == 'key'
        and (parsed.partial ~= '' or parsed.negate or parsed.from_colon)
        and parsed.partial:lower() ~= '@me' then
      local items = key_completions(kind, parsed.partial, parsed.negate)
      if #items > 0 then
        current_items = items
        if window:is_open() then
          window:set_suggestions(items, render_filter_item)
        end
        return
      end
    elseif parsed.mode == 'value' then
      local items = value_completions(kind, parsed.qualifier, parsed.value, parsed.negate)
      if #items > 0 then
        current_items = items
        if window:is_open() then
          window:set_suggestions(items, render_filter_item)
        end
        return
      end
      -- No static completions. If the value isn't yet shape-complete
      -- (mid-typed date, partial number, missing /, open quote, etc.)
      -- suppress the API hit and surface an inline shape hint instead.
      -- Once the value validates we fall through to the live search.
      if not Filters.value_complete(kind, parsed.qualifier, parsed.value) then
        local hint = Filters.value_hint_item(kind, parsed.qualifier, parsed.negate)
        current_items = { hint }
        if window:is_open() then
          window:set_suggestions({ hint }, render_filter_item)
        end
        return
      end
    end

    if kind == '#' then
      if not (opts.ctx and opts.ctx.org and opts.ctx.repo) then return end
      fetch_issues(opts.ctx.org, opts.ctx.repo, query, function(items)
        if last_query ~= query then return end
        current_items = items
        if window:is_open() then
          window:set_suggestions(items, render_issue_item)
        end
      end)
    else
      fetch_users(query, function(items)
        if last_query ~= query then return end
        current_items = items
        if window:is_open() then
          window:set_suggestions(items, render_user_item)
        end
      end)
    end
  end

  window = Window.new({
    on_input  = function()
      stop_debounce()
      debounce_timer = vim.uv.new_timer()
      debounce_timer:start(DEBOUNCE_MS, 0, vim.schedule_wrap(refresh))
    end,
    on_accept = function(item)
      if item._hint then return end
      -- Tab on a row fills the input with the rendered text. For filter
      -- rows we replace just the trailing token so the rest of the
      -- query stays intact ("is:open auth" -> "is:open author:"), then
      -- re-run refresh so the next stage of completions appears.
      if item._filter then
        local query = window:get_text()
        local parsed = parse_trailing(query)
        window:set_text((parsed.prefix or '') .. item._replace_with)
        refresh()
        return
      end
      if kind == '#' and item.number then
        window:set_text('#' .. tostring(item.number))
      elseif kind == '@' and item.login then
        window:set_text('@' .. tostring(item.login))
      end
    end,
    on_submit = function()
      stop_debounce()
      local picked = window:selected_item()
      if picked and picked._hint then return end
      -- <CR> on a filter row should commit the filter inline (same
      -- behavior as <Tab>) instead of closing the picker. The user
      -- then keeps refining the query.
      if picked and picked._filter then
        local query = window:get_text()
        local parsed = parse_trailing(query)
        window:set_text((parsed.prefix or '') .. picked._replace_with)
        refresh()
        return
      end
      window:close()
      pcall(vim.api.nvim_set_current_win, prev_win)
      if picked and opts.on_pick then opts.on_pick(picked) end
    end,
    on_close  = function()
      stop_debounce()
      pcall(vim.api.nvim_set_current_win, prev_win)
      if opts.on_close then opts.on_close() end
    end,
  })

  window:open()
  window:set_hint(Filters.hint_string(kind))
  refresh()  -- populate initial suggestions
end

function M.open_issues(opts) return open('#', opts) end
function M.open_users(opts)  return open('@', opts) end

return M
