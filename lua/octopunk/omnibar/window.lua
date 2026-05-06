local Window = {}
Window.__index = Window

local M = {}

local SUGGESTION_HEIGHT = 8

-- Hint marquee: when the hint string is wider than the window, rotate
-- it character-by-character so the user can read all of it. Mirrors the
-- ticker behavior used in the tree pane for truncated lines.
local HINT_TICK_MS = 200
local HINT_SEP     = '   ·   '

function M.new(opts)
  opts = opts or {}
  local self = setmetatable({}, Window)
  self._on_input  = opts.on_input  or function() end
  self._on_submit = opts.on_submit or function() end
  self._on_close  = opts.on_close  or function() end
  self._on_accept = opts.on_accept or function() end
  self._suggestions = {}
  self._selected    = 1
  self._input_buf = nil
  self._input_win = nil
  self._sug_buf   = nil
  self._sug_win   = nil
  self._ns        = vim.api.nvim_create_namespace('octopunk_omnibar')
  return self
end

function Window:is_open()
  return self._input_win ~= nil and vim.api.nvim_win_is_valid(self._input_win)
end

function Window:open()
  if self:is_open() then return end

  local total_lines = vim.o.lines
  local cmdh        = vim.o.cmdheight
  local width       = vim.o.columns
  local input_row   = total_lines - cmdh - 1
  local sug_row     = math.max(0, input_row - SUGGESTION_HEIGHT)

  self._sug_buf = vim.api.nvim_create_buf(false, true)
  pcall(vim.api.nvim_buf_set_var, self._sug_buf, 'octopunk', true)
  vim.bo[self._sug_buf].bufhidden = 'wipe'
  self._sug_win = vim.api.nvim_open_win(self._sug_buf, false, {
    relative  = 'editor',
    row       = sug_row,
    col       = 0,
    width     = width,
    height    = SUGGESTION_HEIGHT,
    style     = 'minimal',
    focusable = false,
    zindex    = 50,
    border    = 'none',
  })
  vim.wo[self._sug_win].wrap = false
  vim.wo[self._sug_win].winhighlight = 'Normal:NormalFloat'

  -- Hint row above the suggestion list. Empty by default; the caller
  -- pushes context-sensitive content via :set_hint(). Hidden visually
  -- when there's no text (still allocated, just blank).
  local hint_row = math.max(0, sug_row - 1)
  self._hint_buf = vim.api.nvim_create_buf(false, true)
  pcall(vim.api.nvim_buf_set_var, self._hint_buf, 'octopunk', true)
  vim.bo[self._hint_buf].bufhidden = 'wipe'
  self._hint_win = vim.api.nvim_open_win(self._hint_buf, false, {
    relative  = 'editor',
    row       = hint_row,
    col       = 0,
    width     = width,
    height    = 1,
    style     = 'minimal',
    focusable = false,
    zindex    = 50,
    border    = 'none',
  })
  vim.wo[self._hint_win].wrap = false
  vim.wo[self._hint_win].winhighlight = 'Normal:Comment'
  self._hint_width = width

  self._input_buf = vim.api.nvim_create_buf(false, true)
  pcall(vim.api.nvim_buf_set_var, self._input_buf, 'octopunk', true)
  vim.bo[self._input_buf].bufhidden = 'wipe'
  self._input_win = vim.api.nvim_open_win(self._input_buf, true, {
    relative  = 'editor',
    row       = input_row,
    col       = 0,
    width     = width,
    height    = 1,
    style     = 'minimal',
    focusable = true,
    zindex    = 51,
    border    = 'none',
  })
  vim.wo[self._input_win].winhighlight = 'Normal:Normal'

  -- Inline prompt prefix; renders before the actual buffer text without
  -- displacing the cursor's logical column.
  vim.api.nvim_buf_set_extmark(self._input_buf, self._ns, 0, 0, {
    virt_text     = { { 'octopunk> ', 'Comment' } },
    virt_text_pos = 'inline',
    right_gravity = false,
  })

  local kopts = { buffer = self._input_buf, silent = true, nowait = true }
  vim.keymap.set('i', '<CR>',  function() self:_submit() end, kopts)
  vim.keymap.set('i', '<Esc>', function() self:close()  end, kopts)
  vim.keymap.set('i', '<Tab>', function() self:_accept() end, kopts)
  vim.keymap.set('i', '<C-n>', function() self:_move(1)  end, kopts)
  vim.keymap.set('i', '<C-p>', function() self:_move(-1) end, kopts)
  vim.keymap.set('n', '<Esc>', function() self:close()  end, kopts)
  vim.keymap.set('n', 'q',     function() self:close()  end, kopts)
  vim.keymap.set('n', '<CR>',  function() self:_submit() end, kopts)

  local group = vim.api.nvim_create_augroup('OctopunkOmnibarWindow', { clear = true })
  vim.api.nvim_create_autocmd({ 'TextChangedI', 'TextChanged' }, {
    group    = group,
    buffer   = self._input_buf,
    callback = function() self._on_input(self:get_text()) end,
  })
  vim.api.nvim_create_autocmd({ 'BufLeave', 'WinLeave' }, {
    group    = group,
    buffer   = self._input_buf,
    callback = function()
      vim.schedule(function()
        if self:is_open() and vim.api.nvim_get_current_win() ~= self._input_win then
          self:close()
        end
      end)
    end,
  })

  vim.cmd('startinsert')
end

function Window:close()
  -- Drop insert mode FIRST. open() did `startinsert` so the cmdline-style
  -- input field could be typed into directly; if we close the windows
  -- without leaving insert mode, focus shifts to whatever buffer is
  -- "previous" (often a fresh PR-view conversation buffer with
  -- modifiable=false), and the next keypress -- including `j` to scroll
  -- -- gets interpreted as an insert and bombs with E21.
  pcall(vim.cmd, 'stopinsert')
  self:_stop_hint_marquee()
  if self._input_win and vim.api.nvim_win_is_valid(self._input_win) then
    pcall(vim.api.nvim_win_close, self._input_win, true)
  end
  if self._sug_win and vim.api.nvim_win_is_valid(self._sug_win) then
    pcall(vim.api.nvim_win_close, self._sug_win, true)
  end
  if self._hint_win and vim.api.nvim_win_is_valid(self._hint_win) then
    pcall(vim.api.nvim_win_close, self._hint_win, true)
  end
  self._input_win = nil
  self._input_buf = nil
  self._sug_win   = nil
  self._sug_buf   = nil
  self._hint_win  = nil
  self._hint_buf  = nil
  self._suggestions = {}
  self._selected    = 1
  pcall(vim.api.nvim_del_augroup_by_name, 'OctopunkOmnibarWindow')
  self._on_close()
end

function Window:get_text()
  if not self._input_buf or not vim.api.nvim_buf_is_valid(self._input_buf) then
    return ''
  end
  local lines = vim.api.nvim_buf_get_lines(self._input_buf, 0, 1, false)
  return lines[1] or ''
end

function Window:set_text(text)
  if not self._input_buf or not vim.api.nvim_buf_is_valid(self._input_buf) then
    return
  end
  vim.api.nvim_buf_set_lines(self._input_buf, 0, -1, false, { text })
  if self._input_win and vim.api.nvim_win_is_valid(self._input_win) then
    vim.api.nvim_win_set_cursor(self._input_win, { 1, #text })
  end
end

function Window:set_suggestions(items, render)
  self._suggestions = items or {}
  self._selected    = 1
  if not self._sug_buf or not vim.api.nvim_buf_is_valid(self._sug_buf) then return end
  local lines = {}
  for _, item in ipairs(self._suggestions) do
    table.insert(lines, render and render(item) or tostring(item))
  end
  if #lines == 0 then lines = { '(no matches)' } end
  vim.api.nvim_buf_set_lines(self._sug_buf, 0, -1, false, lines)
  self:_render_selection()
end

function Window:selected_item()
  return self._suggestions[self._selected]
end

function Window:_stop_hint_marquee()
  if self._hint_timer then
    pcall(function() self._hint_timer:stop(); self._hint_timer:close() end)
    self._hint_timer = nil
  end
end

local function visible_slice(doubled, cycle_chars, offset, available)
  local out, i = '', offset % cycle_chars
  while vim.fn.strdisplaywidth(out) < available do
    local c = vim.fn.strcharpart(doubled, i, 1)
    if c == '' then break end
    if vim.fn.strdisplaywidth(out .. c) > available then break end
    out = out .. c
    i = i + 1
  end
  return out
end

function Window:set_hint(text)
  self:_stop_hint_marquee()
  if not self._hint_buf or not vim.api.nvim_buf_is_valid(self._hint_buf) then return end
  if not text or text == '' then
    pcall(vim.api.nvim_buf_set_lines, self._hint_buf, 0, -1, false, { '' })
    return
  end
  local available = self._hint_width or vim.o.columns
  if vim.fn.strdisplaywidth(text) <= available then
    pcall(vim.api.nvim_buf_set_lines, self._hint_buf, 0, -1, false, { text })
    return
  end
  -- Wider than the row: rotate. Build a doubled string so wrap-around
  -- is just slicing at increasing offsets.
  local doubled = text .. HINT_SEP .. text
  local cycle_chars = vim.fn.strchars(text .. HINT_SEP)
  local offset = 0
  local function paint()
    if not (self._hint_buf and vim.api.nvim_buf_is_valid(self._hint_buf)) then return end
    local out = visible_slice(doubled, cycle_chars, offset, available)
    pcall(vim.api.nvim_buf_set_lines, self._hint_buf, 0, -1, false, { out })
  end
  paint()
  self._hint_timer = vim.uv.new_timer()
  self._hint_timer:start(HINT_TICK_MS, HINT_TICK_MS, vim.schedule_wrap(function()
    if not self:is_open() then self:_stop_hint_marquee(); return end
    offset = (offset + 1) % cycle_chars
    paint()
  end))
end

function Window:_submit()
  self._on_submit(self:get_text())
end

function Window:_accept()
  if #self._suggestions == 0 then return end
  local item = self._suggestions[self._selected]
  if item then self._on_accept(item) end
end

function Window:_move(delta)
  if #self._suggestions == 0 then return end
  local n = #self._suggestions
  self._selected = ((self._selected - 1 + delta) % n) + 1
  self:_render_selection()
end

function Window:_render_selection()
  if not self._sug_buf or not vim.api.nvim_buf_is_valid(self._sug_buf) then return end
  vim.api.nvim_buf_clear_namespace(self._sug_buf, self._ns, 0, -1)
  if #self._suggestions == 0 then return end
  local idx = self._selected - 1
  vim.api.nvim_buf_set_extmark(self._sug_buf, self._ns, idx, 0, {
    end_row  = idx + 1,
    hl_group = 'Visual',
    hl_eol   = true,
  })
  -- Move the (unfocused) suggestion window's cursor so Neovim
  -- auto-scrolls the visible region to keep the highlighted row in
  -- view. Without this, navigating past the SUGGESTION_HEIGHT-th row
  -- with <C-n>/<C-p> makes the highlight extmark draw on a line that
  -- is offscreen.
  if self._sug_win and vim.api.nvim_win_is_valid(self._sug_win) then
    pcall(vim.api.nvim_win_set_cursor, self._sug_win, { self._selected, 0 })
  end
end

return M
