local M = {}

M.defaults = {
  log = {
    file_level    = vim.log.levels.INFO,
    notify_level  = vim.log.levels.INFO,
    file_path     = nil,
    notify_prefix = '[octopunk] ',
  },
  keymaps = {},
  -- 'auto' detects nvim-web-devicons or mini.icons; true forces on; false forces off.
  icons   = 'auto',
  -- nil/false off; true uses /tmp/octopunk-debug.log; string is an explicit path.
  -- Logs buffer modifications and events on our buffers; see lua/octopunk/debug.lua.
  debug   = false,

  review = {
    -- How the thread pane is displayed when the user opens a review
    -- thread on a diff sign. Options:
    --
    --   'in-diff'      Replace the diff side OPPOSITE the comment with the
    --                  thread. Most compact, but the remaining diff side
    --                  loses its peer and renders without diff highlights
    --                  (vim only shows diff display when 2+ windows have
    --                  diff=true). Best for narrow terminals.
    --
    --   'split-middle' Inject the thread as a new column BETWEEN base and
    --                  head: tree | base | thread | head. Both diff sides
    --                  stay fully diffed. Wide terminals only — three
    --                  columns plus the tree pane gets cramped.
    --
    --   'split-below'  Place the thread BELOW the diff windows, spanning
    --                  the full width of the base+head columns. Restructures
    --                  the layout when the thread opens; reverts on close.
    --
    --   'split-above'  Same as 'split-below' but ABOVE the diff windows.
    thread_layout = 'split-middle',
    -- Thread height (rows) for split-below / split-above. Ignored for
    -- the other layouts.
    thread_split_height = 12,
  },
}

local function deep_merge(into, from)
  for k, v in pairs(from) do
    if type(v) == 'table' and type(into[k]) == 'table' and not vim.islist(v) and not vim.islist(into[k]) then
      deep_merge(into[k], v)
    else
      into[k] = v
    end
  end
  return into
end

function M.merge(user_opts)
  local out = vim.deepcopy(M.defaults)
  if user_opts == nil then
    return out
  end
  if type(user_opts) ~= 'table' then
    error("octopunk.setup: opts must be a table, got " .. type(user_opts))
  end
  return deep_merge(out, user_opts)
end

return M
