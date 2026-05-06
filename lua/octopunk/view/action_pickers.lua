-- Pickers for omnibar-driven action subcommands (assignees / labels /
-- reviewers add+remove). Each picker:
--   * fetches the candidate set asynchronously
--   * exposes a bottom-pinned omnibar-style window for fuzzy filter
--   * calls `on_pick(item)` when the user submits a row
--
-- Single picker can be reused per subcommand by passing a different
-- fetcher + render function. We keep it simple: client-side filtering
-- on the candidate list (nothing here goes back to the API per
-- keystroke; the universe is already loaded).

local Window = require('octopunk.omnibar.window')

local M = {}

-- Filter `candidates` by a substring match on the field returned by
-- `key(item)`. Case-insensitive, returns the kept items in original
-- order. Empty token returns all.
local function filter(candidates, key, token)
  if not token or token == '' then
    local out = {}
    for _, c in ipairs(candidates) do table.insert(out, c) end
    return out
  end
  local lower = token:lower()
  local out = {}
  for _, c in ipairs(candidates) do
    local k = key(c) or ''
    if k:lower():find(lower, 1, true) then
      table.insert(out, c)
    end
  end
  return out
end

-- Generic picker. opts:
--   title         hint string shown above the suggestion list
--   candidates    pre-fetched list (table)
--   render(item)  -> string for the suggestion list
--   key(item)     -> string used for filtering
--   on_pick(item) -> called with the chosen row on <CR>
function M.open(opts)
  if not opts or not opts.candidates or #opts.candidates == 0 then
    vim.notify('octopunk: no candidates', vim.log.levels.INFO)
    return
  end

  local prev_win = vim.api.nvim_get_current_win()
  local window
  local current = opts.candidates

  local function refresh()
    if not (window and window:is_open()) then return end
    local token = window:get_text()
    current = filter(opts.candidates, opts.key, token)
    window:set_suggestions(current, opts.render)
  end

  window = Window.new({
    on_input  = function() refresh() end,
    on_accept = function(item)
      -- Tab on a row fills the input with the rendered text so the
      -- user can confirm with <CR>. Doesn't mutate any state.
      window:set_text(opts.render(item))
    end,
    on_submit = function()
      local picked = window:selected_item()
      window:close()
      pcall(vim.api.nvim_set_current_win, prev_win)
      if picked and opts.on_pick then opts.on_pick(picked) end
    end,
    on_close  = function()
      pcall(vim.api.nvim_set_current_win, prev_win)
    end,
  })
  window:open()
  if window.set_hint and opts.title then
    window:set_hint(opts.title)
  end
  window:set_suggestions(current, opts.render)
end

return M
