-- Tiny status spinner for long-running async operations. Shown as a
-- centered floating window with a braille-frame animation and a label.
--
-- Usage:
--   local s = Spinner.start('cloning…')
--   s.update('checking out…')   -- swap the label mid-flight
--   s.stop()                    -- close the window, kill the timer
--
-- Designed to be cheap and non-modal: the window is unfocusable, no
-- keymaps; the user keeps control of the editor. Multiple concurrent
-- spinners are supported (each Spinner.start returns its own handle).
local M = {}

local FRAMES = { '⠋', '⠙', '⠹', '⠸', '⠼', '⠴', '⠦', '⠧', '⠇', '⠏' }
local TICK_MS = 80

local function open_window(text)
  local buf = vim.api.nvim_create_buf(false, true)
  vim.bo[buf].bufhidden = 'wipe'

  local total_lines = vim.o.lines
  local total_cols  = vim.o.columns
  local w = math.max(20, #text + 8)
  local h = 1
  local row = math.max(1, math.floor((total_lines - h) / 2))
  local col = math.max(1, math.floor((total_cols  - w) / 2))

  local win = vim.api.nvim_open_win(buf, false, {
    relative  = 'editor',
    row       = row,
    col       = col,
    width     = w,
    height    = h,
    style     = 'minimal',
    border    = 'rounded',
    focusable = false,
    noautocmd = true,
    zindex    = 200,
  })
  pcall(vim.api.nvim_set_option_value, 'winhighlight',
    'Normal:OctopunkEditorBg,FloatBorder:OctopunkEditorHeader',
    { scope = 'local', win = win })
  return buf, win, row, col, w
end

function M.start(text)
  text = text or 'working…'
  local buf, win, row, col, w = open_window(text)

  local i = 0
  local timer = vim.uv.new_timer()
  timer:start(0, TICK_MS, vim.schedule_wrap(function()
    if not vim.api.nvim_buf_is_valid(buf) then return end
    i = (i % #FRAMES) + 1
    pcall(vim.api.nvim_buf_set_lines, buf, 0, -1, false,
      { ' ' .. FRAMES[i] .. '  ' .. text })
  end))

  local function update(new_text)
    text = new_text or text
    -- Resize window only if the new text needs more space.
    local new_w = math.max(w, #text + 8)
    if new_w ~= w and vim.api.nvim_win_is_valid(win) then
      w = new_w
      local total_cols = vim.o.columns
      col = math.max(1, math.floor((total_cols - w) / 2))
      pcall(vim.api.nvim_win_set_config, win,
        { relative = 'editor', row = row, col = col, width = w, height = 1 })
    end
  end

  local function stop()
    pcall(function() timer:stop(); timer:close() end)
    if win and vim.api.nvim_win_is_valid(win) then
      pcall(vim.api.nvim_win_close, win, true)
    end
  end

  return { update = update, stop = stop }
end

return M
