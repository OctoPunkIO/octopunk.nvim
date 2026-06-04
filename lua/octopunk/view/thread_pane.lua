-- Inline thread viewer. Delegates layout (which window the thread
-- buffer lives in) to the Diff component so each layout mode
-- ('in-diff', 'split-middle', 'split-below', 'split-above') can be
-- managed in one place. ThreadPane just writes content, applies
-- highlights, and binds keymaps; it doesn't know how the window was
-- created.
--
-- Lifecycle:
--   tp = ThreadPane.new(opts)
--   tp:show(diff, threads, index, ctx, mode, anchor, layout_opts)
--   tp:refresh(threads)
--   tp:hide()                 -- closes via diff:close_thread()
--   tp:is_open()
local Render = require('octopunk.view.render')

local M = {}

local NS = vim.api.nvim_create_namespace('octopunk_thread_pane')

local function set_lines(buf, lines)
  if not vim.api.nvim_buf_is_valid(buf) then return end
  vim.bo[buf].modifiable = true
  vim.api.nvim_buf_set_lines(buf, 0, -1, false, lines)
  vim.bo[buf].modifiable = false
end

-- Apply manual folds over a list of {start,end} 1-indexed inclusive
-- ranges in the given window. `close_all` collapses every fold after
-- creation; otherwise folds default to open.
local function apply_manual_folds(win, ranges, close_all)
  if not (win and vim.api.nvim_win_is_valid(win)) then return end
  pcall(vim.api.nvim_set_option_value, 'foldmethod', 'manual', { scope = 'local', win = win })
  pcall(vim.api.nvim_set_option_value, 'foldenable', true,     { scope = 'local', win = win })
  pcall(vim.api.nvim_set_option_value, 'foldlevel',  99,       { scope = 'local', win = win })
  local saved = vim.o.eventignore
  vim.o.eventignore = 'all'
  pcall(function()
    vim.api.nvim_win_call(win, function()
      pcall(vim.cmd, 'silent! normal! zE')
      for _, r in ipairs(ranges or {}) do
        local s = r.start
        local e = r['end']
        if s and e and e > s then
          pcall(vim.cmd, string.format('silent! %d,%dfold', s, e))
        end
      end
      if close_all then
        pcall(vim.cmd, 'silent! normal! zM')
      else
        pcall(vim.cmd, 'silent! normal! zR')
      end
    end)
  end)
  vim.o.eventignore = saved
end

local function cursor_on_closed_fold()
  return vim.fn.foldclosed('.') ~= -1
end

function M.new(opts)
  local self = setmetatable({}, { __index = M })
  self._app                 = opts.app
  self._on_close            = opts.on_close            or function() end
  self._on_reply            = opts.on_reply            or function() end
  self._on_edit             = opts.on_edit             or function() end
  self._on_delete           = opts.on_delete           or function() end
  self._on_toggle_mode      = opts.on_toggle_mode      or function() end
  self._on_toggle_resolve   = opts.on_toggle_resolve   or function() end
  self._on_reaction_url     = opts.on_reaction_url     or function() end

  self._buf            = nil
  self._win            = nil   -- the window currently displaying the thread
  self._diff           = nil   -- the Diff instance that owns the layout
  self._comment_rows   = {}
  self._threads        = {}
  self._index          = 1
  return self
end

local function current_thread(self)
  return self._threads[self._index]
end

function M:is_open()
  return self._win ~= nil
      and vim.api.nvim_win_is_valid(self._win)
      and self._buf ~= nil
      and vim.api.nvim_buf_is_valid(self._buf)
      and vim.api.nvim_win_get_buf(self._win) == self._buf
end

function M:current_thread_id()
  local t = current_thread(self)
  return t and t.id or nil
end

local function ensure_buf(self)
  if self._buf and vim.api.nvim_buf_is_valid(self._buf) then return self._buf end
  local b = vim.api.nvim_create_buf(false, true)
  pcall(vim.api.nvim_buf_set_var, b, 'octopunk', true)
  vim.bo[b].buftype    = 'nofile'
  vim.bo[b].bufhidden  = 'hide'
  vim.bo[b].swapfile   = false
  vim.bo[b].modifiable = false
  vim.bo[b].filetype   = 'octopunk_thread'
  pcall(vim.api.nvim_buf_set_name, b, 'octopunk/thread/' .. b)
  self._buf = b
  return b
end

local function comment_at_cursor(self)
  if not self:is_open() then return nil end
  local t = current_thread(self); if not t then return nil end
  local lnum = vim.api.nvim_win_get_cursor(self._win)[1]
  for _, c in ipairs(t.comments or {}) do
    local r = self._comment_rows[c.id]
    if r and lnum >= r.start and lnum <= r['end'] then return c end
  end
  return nil
end

local function url_at_cursor(self)
  if not self:is_open() then return nil end
  local row = vim.api.nvim_win_get_cursor(self._win)[1] - 1
  local col = vim.fn.col('.') - 1
  local marks = vim.api.nvim_buf_get_extmarks(
    self._buf, NS, { row, 0 }, { row, -1 }, { details = true })
  local exact, whole_line, any
  for _, m in ipairs(marks) do
    if m[4] and m[4].url then
      any = any or m[4].url
      local is_whole_line = m[4].end_row and m[4].end_row > row
      if is_whole_line then
        whole_line = whole_line or m[4].url
      else
        local start_col = m[3] or 0
        local end_col   = m[4].end_col or (start_col + 1)
        if col >= start_col and col < end_col then
          exact = m[4].url
          break
        end
      end
    end
  end
  return exact or whole_line or any
end

local function dispatch_url(self)
  local url = url_at_cursor(self)
  if not url then return false end
  if url:match('^octopunk%-reaction://') then
    self._on_reaction_url(url)
  else
    vim.ui.open(url)
  end
  return true
end

local function bind_keymaps(self)
  local b = self._buf
  vim.keymap.set('n', 'q', function() self:hide() end,
    { buffer = b, silent = true, nowait = true, desc = 'octopunk: close thread' })
  vim.keymap.set('n', '<Esc>', function() self:hide() end,
    { buffer = b, silent = true, nowait = true, desc = 'octopunk: close thread' })
  vim.keymap.set('n', 'a', function()
    self._on_reply(current_thread(self), nil, 'plain')
  end, { buffer = b, silent = true, nowait = true,
         desc = 'octopunk: add comment to thread' })
  vim.keymap.set('n', 'r', function()
    self._on_reply(current_thread(self), comment_at_cursor(self), 'quote')
  end, { buffer = b, silent = true, nowait = true,
         desc = 'octopunk: quote-reply to comment under cursor' })
  vim.keymap.set('n', 'e', function()
    if cursor_on_closed_fold() then
      if self._app then
        self._app:log():info('octopunk: comment is folded; <Tab> to expand before editing')
      end
      return
    end
    local c = comment_at_cursor(self)
    if c then self._on_edit(c) end
  end, { buffer = b, silent = true, nowait = true, desc = 'octopunk: edit comment' })
  vim.keymap.set('n', 'D', function()
    if cursor_on_closed_fold() then
      if self._app then
        self._app:log():info('octopunk: comment is folded; <Tab> to expand before deleting')
      end
      return
    end
    local c = comment_at_cursor(self)
    if c then self._on_delete(c) end
  end, { buffer = b, silent = true, nowait = true, desc = 'octopunk: delete comment' })
  vim.keymap.set('n', '<Tab>', function()
    if vim.fn.foldlevel('.') > 0 then vim.cmd('normal! za') end
  end, { buffer = b, silent = true, nowait = true,
         desc = 'octopunk: toggle fold of comment under cursor' })
  vim.keymap.set('n', '<CR>', function() dispatch_url(self) end,
    { buffer = b, silent = true, nowait = true,
      desc = 'octopunk: activate link / reaction under cursor' })
  vim.keymap.set('n', 'gx', function() dispatch_url(self) end,
    { buffer = b, silent = true,
      desc = 'octopunk: open URL / activate reaction under cursor' })
  vim.keymap.set('n', '<LeftRelease>', function() dispatch_url(self) end,
    { buffer = b, silent = true,
      desc = 'octopunk: click clickable element to activate' })
  vim.keymap.set('n', 'T', function() self._on_toggle_mode() end,
    { buffer = b, silent = true, nowait = true,
      desc = 'octopunk: toggle timeline / review mode' })
  vim.keymap.set('n', 'R', function()
    self._on_toggle_resolve(current_thread(self))
  end, { buffer = b, silent = true, nowait = true,
         desc = 'octopunk: toggle thread resolved state' })
  vim.keymap.set('n', ']', function() self:cycle(1) end,
    { buffer = b, silent = true, nowait = true,
      desc = 'octopunk: next thread on this line' })
  vim.keymap.set('n', '[', function() self:cycle(-1) end,
    { buffer = b, silent = true, nowait = true,
      desc = 'octopunk: previous thread on this line' })
end

local function paint(self)
  local thread = current_thread(self)
  if not thread or not self:is_open() then return end
  local width = vim.api.nvim_win_get_width(self._win)
  local rendered = Render.thread(thread, width, {
    ctx      = self._ctx,
    position = (#self._threads > 1) and { index = self._index, total = #self._threads } or nil,
  })

  set_lines(self._buf, rendered.lines)
  self._comment_rows = rendered.comment_rows or {}

  vim.api.nvim_buf_clear_namespace(self._buf, NS, 0, -1)

  if rendered.header_box then
    pcall(vim.api.nvim_buf_set_extmark, self._buf, NS,
      (rendered.header_box.start or 1) - 1, 0, {
        end_row  = rendered.header_box['end'],
        end_col  = 0,
        hl_group = 'OctopunkEventHeader',
        hl_eol   = true,
      })
    if thread.is_resolved or thread.is_outdated then
      local first = vim.api.nvim_buf_get_lines(self._buf, 0, 1, false)[1] or ''
      local s, e = first:find('%[[A-Z ]+%]')
      if s and e then
        pcall(vim.api.nvim_buf_set_extmark, self._buf, NS,
          0, s - 1, {
            end_row = 0, end_col = e,
            hl_group = 'OctopunkResolved',
            priority = 200,
          })
      end
    end
  end
  if rendered.hint_row then
    pcall(vim.api.nvim_buf_set_extmark, self._buf, NS,
      rendered.hint_row - 1, 0, {
        end_row  = rendered.hint_row,
        end_col  = 0,
        hl_group = 'OctopunkHint',
        hl_eol   = true,
      })
  end
  for _, box in ipairs(rendered.boxes or {}) do
    local header = (box.start or 1) - 1
    vim.api.nvim_buf_set_extmark(self._buf, NS, header, 0, {
      end_row = header + 1, end_col = 0,
      hl_group = 'OctopunkEventHeader', hl_eol = true,
    })
    local body_end = box['end'] or box.start
    if body_end > header + 1 then
      vim.api.nvim_buf_set_extmark(self._buf, NS, header + 1, 0, {
        end_row = body_end, end_col = 0,
        hl_group = 'OctopunkEventBg', hl_eol = true,
      })
    end
  end
  for _, f in ipairs(rendered.footer_rows or {}) do
    local row = (f.row or 1) - 1
    pcall(vim.api.nvim_buf_set_extmark, self._buf, NS, row, 0, {
      end_row  = row + 1,
      end_col  = 0,
      hl_group = 'OctopunkEventHeader',
      hl_eol   = true,
    })
  end
  for _, link in ipairs(rendered.links or {}) do
    if link.whole_line then
      pcall(vim.api.nvim_buf_set_extmark, self._buf, NS,
        link.row, 0, { end_row = link.row + 1, end_col = 0, url = link.url })
    else
      pcall(vim.api.nvim_buf_set_extmark, self._buf, NS,
        link.row, link.start_col,
        { end_row = link.row, end_col = link.end_col, url = link.url })
    end
  end

  -- Per-line hl ranges (today: @username mentions). Same priority as
  -- the comment-card painters above so the mention's fg shows on top
  -- of the card bg.
  for _, r in ipairs(rendered.hl_ranges or {}) do
    pcall(vim.api.nvim_buf_set_extmark, self._buf, NS,
      r.row, r.start_col, {
        end_row  = r.row,
        end_col  = r.end_col,
        hl_group = r.hl,
        priority = 300,
      })
  end

  -- Fold each comment box. Resolved threads default to all-folded so
  -- the user sees the discussion has wrapped up at a glance; live
  -- threads default to all-open. <Tab> toggles individual folds; e/D
  -- on a folded line short-circuits with a notice.
  local fold_ranges = {}
  for _, c in ipairs(thread.comments or {}) do
    local r = self._comment_rows[c.id]
    if r then table.insert(fold_ranges, r) end
  end
  apply_manual_folds(self._win, fold_ranges, thread.is_resolved == true)
end

local function set_thread_win_options(self)
  pcall(vim.api.nvim_set_option_value, 'diff',       false, { scope = 'local', win = self._win })
  pcall(vim.api.nvim_set_option_value, 'wrap',       true,  { scope = 'local', win = self._win })
  pcall(vim.api.nvim_set_option_value, 'cursorline', true,  { scope = 'local', win = self._win })
  pcall(vim.api.nvim_set_option_value, 'number',     false, { scope = 'local', win = self._win })
  pcall(vim.api.nvim_set_option_value, 'signcolumn', 'no',  { scope = 'local', win = self._win })
  pcall(vim.api.nvim_set_option_value, 'foldcolumn', '0',   { scope = 'local', win = self._win })
end

-- Show one or more threads on the same diff line. `mode` selects the
-- layout ('in-diff' | 'split-middle' | 'split-below' | 'split-above').
-- `anchor` is { line, side } from the diff sign; `side` is consumed
-- by 'in-diff' mode only. `layout_opts.thread_split_height` overrides
-- the row count for split-below / split-above.
function M:show(diff, threads, index, ctx, mode, anchor, layout_opts)
  if not diff then return end
  if type(threads) ~= 'table' or #threads == 0 then return end

  local log = self._app and self._app:log() or nil

  -- In-place refresh while already open. No layout churn.
  if self:is_open() then
    if log then log:info('thread_pane: in-place refresh (%d threads)', #threads) end
    self._threads = threads
    self._index   = index or 1
    if self._index < 1 or self._index > #threads then self._index = 1 end
    self._ctx     = ctx or {}
    paint(self)
    bind_keymaps(self)
    pcall(vim.api.nvim_set_current_win, self._win)
    return
  end

  if log then
    log:info('thread_pane: opening (%s, %d threads)', mode or '?', #threads)
  end

  self._diff    = diff
  self._threads = threads
  self._index   = index or 1
  if self._index < 1 or self._index > #threads then self._index = 1 end
  self._ctx     = ctx or {}

  ensure_buf(self)
  local res = diff:open_thread(self._buf, mode or 'split-middle', anchor, layout_opts)
  if not res or not res.win then
    if log then log:warn('thread_pane: diff:open_thread returned no window') end
    return
  end
  self._win = res.win

  set_thread_win_options(self)
  paint(self)
  bind_keymaps(self)
  if diff.restore_thread_peer_view then
    diff:restore_thread_peer_view()
  end
  pcall(vim.api.nvim_set_current_win, self._win)

  -- If the user closes the thread window manually (`:q`,
  -- `<C-w>q`, etc.) clear our state. `once = true` disposes the
  -- autocmd after firing. We compare against the captured win id so a
  -- subsequent show reusing this thread_pane instance binds a fresh
  -- autocmd to its own window.
  local watched = self._win
  vim.api.nvim_create_autocmd('WinClosed', {
    pattern = tostring(watched),
    once    = true,
    callback = function()
      if self._win == watched then
        self._win  = nil
        self._diff = nil
        self._on_close()
      end
    end,
  })
end

function M:refresh(threads)
  if not self:is_open() then return end
  if type(threads) ~= 'table' or #threads == 0 then
    self:hide(); return
  end
  local prev = current_thread(self)
  local new_index = 1
  if prev and prev.id then
    for i, t in ipairs(threads) do
      if t.id == prev.id then new_index = i; break end
    end
  end
  self._threads = threads
  self._index   = new_index
  paint(self)
end

function M:cycle(delta)
  if #self._threads <= 1 then return end
  local n = #self._threads
  self._index = ((self._index - 1 + delta) % n) + 1
  paint(self)
end

function M:hide()
  local log = self._app and self._app:log() or nil
  local diff = self._diff
  self._win  = nil
  self._diff = nil
  if diff then
    pcall(function() diff:close_thread() end)
  elseif log then
    log:info('thread_pane: hide called with no diff reference')
  end
  self._on_close()
end

return M
