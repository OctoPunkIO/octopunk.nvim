local M = {}

-- bufhidden:
--   'wipe' — wipe the buffer the moment no window shows it. Right for
--            buffers that are tab-local and uninteresting once hidden.
--   'hide' — keep the buffer alive when hidden. Right for buffers we
--            need to swap in/out of a window during review mode, where
--            'wipe' would destroy them on the first swap-out.
local function make_scratch(filetype, bufhidden)
  local buf = vim.api.nvim_create_buf(false, true)
  vim.bo[buf].buftype    = 'nofile'
  vim.bo[buf].bufhidden  = bufhidden or 'wipe'
  vim.bo[buf].swapfile   = false
  vim.bo[buf].modifiable = false
  -- Specific filetype gives the user (and other plugins) a key to opt
  -- out of buffer-attaching behavior (treesitter, completion,
  -- formatters, etc.) that may otherwise try to modify the buffer and
  -- spam E21 against modifiable=false.
  if filetype then vim.bo[buf].filetype = filetype end
  -- Marker for the global BufWinEnter autocmd that disables `list`
  -- (whitespace symbols) on octopunk-owned windows. Buffer-name-based
  -- matching would false-positive on source files in directories
  -- named `octopunk`, so a buffer var is the unambiguous signal.
  pcall(vim.api.nvim_buf_set_var, buf, 'octopunk', true)
  return buf
end

local function clean_window_opts(wrap)
  vim.wo.wrap           = wrap
  vim.wo.number         = false
  vim.wo.relativenumber = false
  vim.wo.signcolumn     = 'no'
  vim.wo.foldcolumn     = '0'
end

-- Two-column layout: tree on the left (narrow, fixed), conversation on
-- the right (wraps). The tree's window options (foldmethod etc.) are set
-- by the Tree component when it attaches; we only set the window-level
-- presentation knobs here.
function M.create()
  vim.cmd('tabnew')
  local tabid = vim.api.nvim_get_current_tabpage()

  local tree_buf = make_scratch('octopunk_tree')
  -- conv_buf survives being hidden because review mode swaps a diff
  -- buffer into its window; with bufhidden=wipe, conv_buf would
  -- self-destruct on the swap-out and we'd hit "invalid buffer id"
  -- the moment the user toggles back to timeline. View:close wipes
  -- it explicitly when the tab closes.
  local conv_buf = make_scratch('octopunk_view', 'hide')

  local tree_win = vim.api.nvim_get_current_win()
  vim.api.nvim_win_set_buf(tree_win, tree_buf)
  clean_window_opts(false)

  vim.cmd('rightbelow vsplit')
  local conv_win = vim.api.nvim_get_current_win()
  vim.api.nvim_win_set_buf(conv_win, conv_buf)
  -- wrap=false so our manual word-wrap (per box width) is the source of
  -- truth and the right edge `│` lands at the same column on every line.
  clean_window_opts(false)

  -- Pin tree width and prevent equalize from stretching it. Use the
  -- explicit-window form of set_option_value so we don't have to
  -- nvim_win_call, which would fire WinLeave/WinEnter for plugins.
  pcall(vim.api.nvim_win_set_width, tree_win, 36)
  pcall(vim.api.nvim_set_option_value, 'winfixwidth', true,
    { scope = 'local', win = tree_win })

  -- Focus the conversation by default (more useful target for the user).
  vim.api.nvim_set_current_win(conv_win)

  return {
    tabid    = tabid,
    tree_buf = tree_buf,
    conv_buf = conv_buf,
    tree_win = tree_win,
    conv_win = conv_win,
  }
end

return M
