-- File diff for review mode. Owns two scratch buffers (base / head),
-- the two windows that display them, and the gutter signs marking
-- threads anchored to the current view.
--
-- Public surface:
--   D = Diff.new(opts)
--   D:open(path, base_content, head_content)
--   D:set_threads(threads, viewing_sha, base_sha, head_sha)
--   D:close()
--   D:is_open()
--
-- Layout assumption: the View calls open() while a single right window
-- is focused (the "review home" window). open() splits that window
-- vertically and lays out base | head. close() collapses back to one
-- window.

local DiffParse = require('octopunk.review.diff_parse')
local Threads   = require('octopunk.review.threads')
local Git       = require('octopunk.review.git')
local Icons     = require('octopunk.icons')

local SIGN_GROUP          = 'octopunk_review_threads'
local SIGN_NAME           = 'OctopunkReviewThread'
local SIGN_NAME_RESOLVED  = 'OctopunkReviewThreadResolved'
local NS                  = vim.api.nvim_create_namespace('octopunk_diff_signs')

-- Default highlight for resolved threads. Purple so the eye reads
-- "this discussion is done" at a glance and ignores it when scanning
-- for active threads. `default = true` so a user :hi override wins.
pcall(vim.api.nvim_set_hl, 0, 'OctopunkResolved',
  { default = true, fg = '#a878d8' })

local Diff = {}
Diff.__index = Diff

local M = {}

-- One-time sign definitions. Re-runs are no-ops in Vim.
local function define_sign()
  pcall(vim.fn.sign_define, SIGN_NAME, {
    text   = Icons.get('comment'),
    texthl = 'Special',
  })
  pcall(vim.fn.sign_define, SIGN_NAME_RESOLVED, {
    text   = Icons.get('comment'),
    texthl = 'OctopunkResolved',
  })
end

local function set_lines(buf, content)
  local lines = vim.split(content or '', '\n', { plain = true })
  -- Drop the trailing empty produced by a final newline so line counts
  -- match what `:diffthis` expects.
  if #lines > 0 and lines[#lines] == '' then table.remove(lines) end
  vim.bo[buf].modifiable = true
  vim.api.nvim_buf_set_lines(buf, 0, -1, false, lines)
  vim.bo[buf].modifiable = false
end

local function make_diff_buf(name_hint)
  local b = vim.api.nvim_create_buf(false, true)
  pcall(vim.api.nvim_buf_set_var, b, 'octopunk', true)
  vim.bo[b].buftype    = 'nofile'
  -- bufhidden=hide (not wipe): the thread pane swaps these buffers
  -- out of their windows when it shows a thread. With bufhidden=wipe
  -- the buffer would self-destruct on swap-out and we'd lose it on
  -- thread-close. Diff:close wipes them explicitly.
  vim.bo[b].bufhidden  = 'hide'
  vim.bo[b].swapfile   = false
  vim.bo[b].modifiable = false
  pcall(vim.api.nvim_buf_set_name, b, name_hint)
  return b
end

local function restore_window_view_now(win, view)
  if not (win and view and vim.api.nvim_win_is_valid(win)) then return end
  local cur = vim.api.nvim_get_current_win()
  local saved_ei = vim.o.eventignore
  vim.o.eventignore = 'all'
  local ok = pcall(vim.api.nvim_set_current_win, win)
  if ok then
    pcall(vim.fn.winrestview, view)
    pcall(vim.cmd, 'redraw')
  end
  if cur and vim.api.nvim_win_is_valid(cur) then
    pcall(vim.api.nvim_set_current_win, cur)
  end
  vim.o.eventignore = saved_ei
end

-- Build a Diff. opts.host_win is the window the View was using for the
-- "review home" buffer; we vsplit from it.
function M.new(opts)
  define_sign()
  local self = setmetatable({}, Diff)
  self._app       = opts.app
  self._host_win  = opts.host_win   -- the window we'll vsplit out from
  self._base_win  = nil
  self._head_win  = nil
  self._base_buf  = nil
  self._head_buf  = nil
  self._path      = nil
  self._anchored  = {}              -- list of { line, side, thread_id, idx }
  self._on_thread      = opts.on_thread       -- <CR> on a sign line -> open thread popup
  self._on_add_comment = opts.on_add_comment  -- `a` on a line / visual range
  self._on_toggle_mode = opts.on_toggle_mode  -- `T` flips back to timeline mode
  self._on_help        = opts.on_help         -- `?` shows keybindings
  return self
end

function Diff:is_open()
  return self._head_win ~= nil
      and vim.api.nvim_win_is_valid(self._head_win)
end

function Diff:buffers()
  return self._base_buf, self._head_buf
end

-- True when `win_id` is one of the diff's two windows. Used by the
-- View's WinClosed autocmd to detect "user `:q`'d a diff/thread
-- window" without poking private fields.
function Diff:owns_window(win_id)
  return win_id ~= nil
      and (win_id == self._head_win or win_id == self._base_win)
end

-- Open `path` with the given base/head text. The first call creates
-- the windows; subsequent calls reuse them and just swap content.
function Diff:open(path, base_content, head_content)
  self._path = path

  if not self:is_open() then
    -- Vsplit from the host window: left window (host) becomes `base`,
    -- new right window becomes `head`.
    if not self._host_win or not vim.api.nvim_win_is_valid(self._host_win) then
      error('Diff:open requires a valid host_win', 0)
    end
    -- Move focus into host_win so the split is anchored there.
    pcall(vim.api.nvim_set_current_win, self._host_win)

    -- Buffer names use a path-style format (no `://`) so plugins that
    -- canonicalize buffer names via `vim.fs.abspath` (dropbar, some
    -- statuslines, etc.) don't choke. Including the actual file path
    -- in the name lets vim.filetype.match infer the language from
    -- the extension automatically.
    self._base_buf = make_diff_buf('octopunk/base/' .. (path or 'unknown'))
    self._head_buf = make_diff_buf('octopunk/head/' .. (path or 'unknown'))

    -- The View pinned host_win with winfixbuf=true to keep accidental
    -- buffer swaps from clobbering its content. Diff is the legitimate
    -- way to swap, so we drop the pin for our own set_buf call and
    -- re-pin afterwards.
    pcall(vim.api.nvim_set_option_value, 'winfixbuf', false,
      { scope = 'local', win = self._host_win })

    -- Place base in the host window.
    self._base_win = self._host_win
    vim.api.nvim_win_set_buf(self._base_win, self._base_buf)

    -- Vsplit to create the head window.
    vim.cmd('rightbelow vsplit')
    self._head_win = vim.api.nvim_get_current_win()
    vim.api.nvim_win_set_buf(self._head_win, self._head_buf)

    for _, win in ipairs({ self._base_win, self._head_win }) do
      pcall(vim.api.nvim_set_option_value, 'number',     true,  { scope = 'local', win = win })
      pcall(vim.api.nvim_set_option_value, 'wrap',       false, { scope = 'local', win = win })
      pcall(vim.api.nvim_set_option_value, 'foldcolumn', '0',   { scope = 'local', win = win })
      pcall(vim.api.nvim_set_option_value, 'signcolumn', 'yes', { scope = 'local', win = win })
      pcall(vim.api.nvim_set_option_value, 'winfixbuf',  true,  { scope = 'local', win = win })
    end

  else
    -- Reusing windows: just rename buffers (cosmetic) and reset diff state.
    pcall(vim.api.nvim_buf_set_name, self._base_buf, 'octopunk/base/' .. (path or 'unknown'))
    pcall(vim.api.nvim_buf_set_name, self._head_buf, 'octopunk/head/' .. (path or 'unknown'))
    -- Clear `:diffthis` from the old file so the new file diffs cleanly.
    if vim.api.nvim_win_is_valid(self._base_win) then
      pcall(vim.api.nvim_win_call, self._base_win, function() vim.cmd('diffoff') end)
    end
    if vim.api.nvim_win_is_valid(self._head_win) then
      pcall(vim.api.nvim_win_call, self._head_win, function() vim.cmd('diffoff') end)
    end
  end

  set_lines(self._base_buf, base_content or '')
  set_lines(self._head_buf, head_content or '')

  -- Filetype hint so language servers / treesitter attach correctly.
  -- Re-applied on every open so swapping from a.lua to b.go updates it.
  local ft = vim.filetype.match({ filename = path }) or ''
  if ft ~= '' then
    pcall(vim.api.nvim_set_option_value, 'filetype', ft, { buf = self._base_buf })
    pcall(vim.api.nvim_set_option_value, 'filetype', ft, { buf = self._head_buf })
  end

  -- Apply :diffthis on each window.
  pcall(vim.api.nvim_win_call, self._base_win, function() vim.cmd('diffthis') end)
  pcall(vim.api.nvim_win_call, self._head_win, function() vim.cmd('diffthis') end)

  -- <CR> on a thread-marked line opens the thread; the View wires the
  -- callback. Bind on both buffers since threads anchor on either side.
  if self._on_thread then
    for _, buf in ipairs({ self._base_buf, self._head_buf }) do
      pcall(vim.keymap.set, 'n', '<CR>', function() self:_handle_enter() end,
        { buffer = buf, silent = true, desc = 'octopunk: open thread under cursor' })
    end
  end

  -- T on the diff buffers flips back to timeline mode. Without this
  -- binding, the user would have to first jump back to the tree pane
  -- (which has T bound) before toggling.
  if self._on_toggle_mode then
    for _, buf in ipairs({ self._base_buf, self._head_buf }) do
      pcall(vim.keymap.set, 'n', 'T', function() self._on_toggle_mode() end,
        { buffer = buf, silent = true, nowait = true,
          desc = 'octopunk: toggle timeline / review mode' })
      if self._on_help then
        pcall(vim.keymap.set, 'n', '?', function() self._on_help() end,
          { buffer = buf, silent = true, nowait = true,
            desc = 'octopunk: show keybindings' })
      end
    end
  end

  -- `a` adds a new review comment on the current line (or visual range).
  -- The side is inferred from which buffer the user is in: head buffer
  -- => RIGHT, base buffer => LEFT (commenting on a deleted line).
  if self._on_add_comment then
    for _, buf in ipairs({ self._base_buf, self._head_buf }) do
      local side = (buf == self._base_buf) and 'LEFT' or 'RIGHT'
      pcall(vim.keymap.set, 'n', 'a', function()
        local lnum = vim.api.nvim_win_get_cursor(0)[1]
        self._on_add_comment({ path = self._path, side = side,
          line = lnum, start_line = nil })
      end, { buffer = buf, silent = true,
             desc = 'octopunk: add comment on this line' })
      -- Visual mode: comment spans the highlighted range. After the
      -- keymap fires, opening the Editor float steals focus, which
      -- ends visual mode naturally — no explicit <Esc> needed.
      pcall(vim.keymap.set, 'x', 'a', function()
        local s = vim.fn.line("v")
        local e = vim.fn.line(".")
        if s > e then s, e = e, s end
        self._on_add_comment({ path = self._path, side = side,
          line = e, start_line = (s ~= e) and s or nil })
      end, { buffer = buf, silent = true,
             desc = 'octopunk: add comment on visual range' })
    end
  end

  -- Focus head by default — that's the side users navigate.
  pcall(vim.api.nvim_set_current_win, self._head_win)
end

-- Replace the gutter signs to reflect the given threads. `viewing_sha`
-- decides tier-1 vs tier-2 anchoring; `base_sha`/`head_sha` are used
-- to compute the diff that threads anchor against.
function Diff:set_threads(threads, viewing_sha, base_sha, head_sha)
  self._anchored = {}
  if not (self._base_buf and self._head_buf) then return end
  if not self._path then return end

  -- Clear existing signs across both buffers.
  pcall(vim.fn.sign_unplace, SIGN_GROUP, { buffer = self._base_buf })
  pcall(vim.fn.sign_unplace, SIGN_GROUP, { buffer = self._head_buf })

  if not threads or #threads == 0 then return end
  if not (base_sha and head_sha) then return end

  -- Compute the unified diff for this file in the current view. We
  -- use the local clone so this is a fast `git diff` shell call.
  local raw = Git.diff_file(base_sha, head_sha, self._path)
  if not raw or raw == '' then return end
  local parsed = DiffParse.parse(raw)

  for _, t in ipairs(threads) do
    if t.path == self._path then
      local res = Threads.anchor(t, parsed, viewing_sha or head_sha)
      if res.kind == 'anchored' and res.line then
        local target_buf = (res.side == 'LEFT') and self._base_buf or self._head_buf
        local target_line = res.line
        local lines_in_buf = vim.api.nvim_buf_line_count(target_buf)
        if target_line >= 1 and target_line <= lines_in_buf then
          -- Resolved threads get the muted-purple sign so the eye
          -- skips them when scanning for active discussions; they
          -- stay clickable for context.
          local sign = t.is_resolved and SIGN_NAME_RESOLVED or SIGN_NAME
          pcall(vim.fn.sign_place, 0, SIGN_GROUP, sign, target_buf,
            { lnum = target_line, priority = 30 })
          table.insert(self._anchored, {
            line      = target_line,
            side      = res.side,
            thread_id = t.id,
            buf       = target_buf,
            resolved  = t.is_resolved or false,
          })
        end
      end
    end
  end
end

-- Public: open the thread(s) anchored at the current cursor line.
-- Equivalent to pressing <CR> on a diff buffer. Delegates to the
-- on_thread callback wired by the View.
function Diff:open_thread_at_cursor()
  if not self._on_thread then return end
  local buf = vim.api.nvim_get_current_buf()
  local row = vim.api.nvim_win_get_cursor(0)[1]
  local ids = {}
  local anchor
  for _, a in ipairs(self._anchored) do
    if a.buf == buf and a.line == row then
      table.insert(ids, a.thread_id)
      anchor = anchor or { line = a.line, side = a.side }
    end
  end
  if #ids == 0 then return end
  self._on_thread(ids, anchor)
end

function Diff:_handle_enter()
  self:open_thread_at_cursor()
end

-- ----- Thread-pane layout management -------------------------------
-- Diff owns its windows, so layout reshuffles for the thread pane
-- live here. The four modes ('in-diff', 'split-middle', 'split-below',
-- 'split-above') trade off compactness against keeping the diff peer
-- intact:
--
--   in-diff       Swap thread_buf into the diff side OPPOSITE the
--                 comment. Most compact. The remaining diff side
--                 loses its peer and renders without diff highlights.
--                 Acceptable in narrow terminals where a third
--                 column doesn't fit.
--
--   split-middle  Vsplit a new column between base and head:
--                 tree | base | thread | head. Both diffs stay live.
--                 Wide-terminal default.
--
--   split-below   Restructure: thread occupies a new horizontal split
--                 BELOW the base+head row, spanning both columns.
--                 Layout becomes
--                   tree | (top: base | head, bot: thread).
--                 Both diff sides remain in :diffthis.
--
--   split-above   Same as split-below but ABOVE.
--
-- For split-below / split-above we have to close head_win and
-- recreate it inside a nested layout, since vim's window tree is
-- built from the order of splits. We save/restore head_buf's view
-- state across the recreate so the user's reading position survives.

-- Open the thread pane with `buf` in the appropriate window for
-- `mode`. `anchor` carries the comment's side ('LEFT' / 'RIGHT')
-- which only matters for in-diff mode. Returns:
--   { win = <thread_win>, original_buf = <swapped buf or nil> }
-- where original_buf is set only for in-diff mode (so ThreadPane
-- knows what to restore on close).
function Diff:open_thread(buf, mode, anchor, opts)
  opts = opts or {}
  if not self:is_open() then return nil end
  mode = mode or 'split-middle'

  if mode == 'in-diff' then
    -- Save both views before touching anything — diffoff on one
    -- window can cause vim to re-scroll the other.
    local base_view = vim.api.nvim_win_call(self._base_win, function()
      return vim.fn.winsaveview()
    end)
    local head_view = vim.api.nvim_win_call(self._head_win, function()
      return vim.fn.winsaveview()
    end)

    -- Swap into the side opposite the comment so the user keeps eyes
    -- on the line being discussed. This drops the diff peer; vim will
    -- render the remaining diff side without highlights, accepted as
    -- the in-diff trade-off.
    local target = (anchor and anchor.side == 'LEFT')
      and self._head_win or self._base_win
    local original = vim.api.nvim_win_get_buf(target)
    local other_win  = (target == self._head_win) and self._base_win or self._head_win
    local other_view = (target == self._head_win) and base_view or head_view

    -- Suspend diff mode on BOTH file windows while the thread is open.
    -- Leaving the peer in diff mode keeps scrollbind/cursorbind alive,
    -- which can make the remaining file window track the thread buffer
    -- and jump to line 1.
    for _, win in ipairs({ self._base_win, self._head_win }) do
      pcall(vim.api.nvim_win_call, win, function() vim.cmd('diffoff') end)
      pcall(vim.api.nvim_set_option_value, 'diff',       false, { scope = 'local', win = win })
      pcall(vim.api.nvim_set_option_value, 'scrollbind', false, { scope = 'local', win = win })
      pcall(vim.api.nvim_set_option_value, 'cursorbind', false, { scope = 'local', win = win })
    end

    pcall(vim.api.nvim_set_option_value, 'winfixbuf', false,
      { scope = 'local', win = target })
    pcall(vim.api.nvim_win_set_buf, target, buf)
    pcall(vim.api.nvim_set_option_value, 'winfixbuf', true,
      { scope = 'local', win = target })

    -- Restore the peer window's scroll position after suspending diff
    -- mode and swapping the thread buffer in.
    restore_window_view_now(other_win, other_view)

    -- Store the target's saved view for restoration on close, and the
    -- peer view so ThreadPane can refresh it again after paint/focus.
    local target_view = (target == self._head_win) and head_view or base_view
    self._thread_mode      = 'in-diff'
    self._thread_win       = target
    self._thread_swapped   = original
    self._thread_view      = target_view
    self._thread_peer_win  = other_win
    self._thread_peer_view = other_view
    return { win = target, original_buf = original }

  elseif mode == 'split-middle' then
    -- Vsplit to the right of base, lands between base and head.
    pcall(vim.api.nvim_set_current_win, self._base_win)
    vim.cmd('vert rightbelow split')
    local thread_win = vim.api.nvim_get_current_win()
    pcall(vim.api.nvim_win_set_buf, thread_win, buf)
    self._thread_mode = 'split-middle'
    self._thread_win  = thread_win
    return { win = thread_win }

  elseif mode == 'split-below' or mode == 'split-above' then
    -- Save head's view, close head_win, hsplit base's column to
    -- create the thread window, then vsplit base's top half to
    -- recreate head_win. Resulting layout has thread spanning the
    -- full base+head width below (or above) the diff row.
    local head_view = vim.api.nvim_win_call(self._head_win, function()
      return vim.fn.winsaveview()
    end)
    pcall(vim.api.nvim_win_close, self._head_win, true)

    pcall(vim.api.nvim_set_current_win, self._base_win)
    if mode == 'split-below' then
      vim.cmd('rightbelow split')
    else
      vim.cmd('leftabove split')
    end
    local thread_win = vim.api.nvim_get_current_win()
    pcall(vim.api.nvim_win_set_buf, thread_win, buf)

    -- Recreate head_win as a vsplit from the base half.
    pcall(vim.api.nvim_set_current_win, self._base_win)
    vim.cmd('vert rightbelow split')
    local new_head = vim.api.nvim_get_current_win()
    pcall(vim.api.nvim_win_set_buf, new_head, self._head_buf)
    pcall(vim.api.nvim_win_call, new_head, function()
      if head_view then vim.fn.winrestview(head_view) end
    end)
    pcall(vim.api.nvim_set_option_value, 'number',     true,  { scope = 'local', win = new_head })
    pcall(vim.api.nvim_set_option_value, 'wrap',       false, { scope = 'local', win = new_head })
    pcall(vim.api.nvim_set_option_value, 'foldcolumn', '0',   { scope = 'local', win = new_head })
    pcall(vim.api.nvim_set_option_value, 'signcolumn', 'yes', { scope = 'local', win = new_head })
    pcall(vim.api.nvim_set_option_value, 'winfixbuf',  true,  { scope = 'local', win = new_head })

    -- Re-establish diff between base and the recreated head.
    pcall(vim.api.nvim_win_call, self._base_win, function() vim.cmd('diffthis') end)
    pcall(vim.api.nvim_win_call, new_head, function() vim.cmd('diffthis') end)

    self._head_win    = new_head
    self._thread_mode = mode
    self._thread_win  = thread_win

    -- Resize the thread split toward the configured height.
    local thread_h = opts.thread_split_height or 12
    pcall(vim.api.nvim_win_set_height, thread_win, thread_h)

    return { win = thread_win }
  end

  return nil
end

function Diff:restore_thread_peer_view()
  if self._thread_mode ~= 'in-diff' then return end
  restore_window_view_now(self._thread_peer_win, self._thread_peer_view)
end

-- Reverse whatever open_thread did. For in-diff mode, swaps the
-- original buffer back and re-enables diff. For split modes, closing
-- the thread window is enough — vim collapses the parent split and
-- the diff layout naturally returns to tree | base | head.
function Diff:close_thread()
  local mode = self._thread_mode
  local win  = self._thread_win
  self._thread_mode    = nil
  self._thread_win     = nil

  if mode == 'in-diff' then
    local original   = self._thread_swapped
    local saved_view = self._thread_view
    self._thread_swapped   = nil
    self._thread_view      = nil
    self._thread_peer_win  = nil
    self._thread_peer_view = nil
    if win and vim.api.nvim_win_is_valid(win)
        and original and vim.api.nvim_buf_is_valid(original) then
      -- Save the peer window's view before diffthis disturbs it.
      local other_win = (win == self._head_win) and self._base_win or self._head_win
      local other_view = nil
      if other_win and vim.api.nvim_win_is_valid(other_win) then
        other_view = vim.api.nvim_win_call(other_win, function()
          return vim.fn.winsaveview()
        end)
      end

      pcall(vim.api.nvim_set_option_value, 'winfixbuf', false,
        { scope = 'local', win = win })
      pcall(vim.api.nvim_win_set_buf, win, original)
      pcall(vim.api.nvim_set_option_value, 'winfixbuf', true,
        { scope = 'local', win = win })

      -- Re-establish diff mode on both file windows, then restore
      -- views after diffthis has had a chance to recompute layout.
      pcall(vim.api.nvim_win_call, self._base_win, function() vim.cmd('diffthis') end)
      pcall(vim.api.nvim_win_call, self._head_win, function() vim.cmd('diffthis') end)

      if saved_view then
        pcall(vim.api.nvim_win_call, win, function()
          vim.fn.winrestview(saved_view)
        end)
      end
      restore_window_view_now(other_win, other_view)
    end
    return
  end

  -- split-middle / below / above: just close the thread window.
  if win and vim.api.nvim_win_is_valid(win) then
    pcall(vim.api.nvim_win_close, win, true)
  end
end

function Diff:thread_win() return self._thread_win end

-- Returns an iterator over (line, side, thread_id) of anchored threads
-- in the current view. Useful when the View wants to know "is the
-- cursor on a thread line?" without re-anchoring.
function Diff:anchored() return self._anchored end

-- Move the cursor to (side, line). Used by the timeline-side "go to
-- diff" action so clicking a review-comment's snippet header lands
-- the user on the discussed line. Clamps to buffer length so an
-- out-of-range request just lands at the last line rather than
-- raising. `zz` recenters so the line sits in the middle of the
-- diff window.
function Diff:focus_line(side, line)
  if not self:is_open() then return end
  if not line or line < 1 then return end
  local target_win = (side == 'LEFT') and self._base_win or self._head_win
  local target_buf = (side == 'LEFT') and self._base_buf or self._head_buf
  if not (target_win and vim.api.nvim_win_is_valid(target_win)) then return end
  if not (target_buf and vim.api.nvim_buf_is_valid(target_buf)) then return end
  local total = vim.api.nvim_buf_line_count(target_buf)
  if total == 0 then return end
  local target_line = math.max(1, math.min(line, total))
  pcall(vim.api.nvim_set_current_win, target_win)
  pcall(vim.api.nvim_win_set_cursor, target_win, { target_line, 0 })
  pcall(vim.api.nvim_win_call, target_win, function() vim.cmd('normal! zz') end)
end

-- Closes the head window and returns the host window to its original
-- buffer. Caller is responsible for restoring the host_win's buffer
-- (we don't know what was there before).
function Diff:close()
  if self._head_win and vim.api.nvim_win_is_valid(self._head_win) then
    pcall(vim.api.nvim_win_close, self._head_win, true)
  end
  if self._base_win and vim.api.nvim_win_is_valid(self._base_win) then
    pcall(vim.api.nvim_win_call, self._base_win, function() vim.cmd('diffoff') end)
  end
  -- Diff buffers are bufhidden=hide so they survive being swapped out
  -- by the thread pane mid-session; explicitly wipe them here so we
  -- don't leak buffers across file-open / mode-toggle cycles.
  for _, b in ipairs({ self._head_buf, self._base_buf }) do
    if b and vim.api.nvim_buf_is_valid(b) then
      pcall(vim.api.nvim_buf_delete, b, { force = true })
    end
  end
  self._head_win = nil
  self._base_win = nil
  self._head_buf = nil
  self._base_buf = nil
  self._path     = nil
  self._anchored = {}
end

return M
