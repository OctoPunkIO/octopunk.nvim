-- Floating popup that shows a single review thread's comments.
-- Layout mirrors the conversation pane in spirit: each comment is a
-- header line + soft-wrapped body. Pending comments are tagged so the
-- user can tell which are draft vs posted.
--
-- Keymaps inside the popup buffer:
--   q / <Esc>  close
--   r          reply (opens Editor; on submit posts a reply on the thread)
--   e          edit comment under cursor (if viewerCanUpdate)
--   D          delete comment under cursor (if viewerCanDelete)
local Editor   = require('octopunk.view.editor')
local Sources  = require('octopunk.review.sources')
local Timeago  = require('octopunk.view.timeago')

local M = {}

local function render(thread)
  -- Lines + per-comment row ranges so e/D can identify which comment
  -- the cursor is on.
  local lines, rows = {}, {}
  for _, c in ipairs(thread.comments or {}) do
    local pending = c.is_pending and '  [PENDING]' or ''
    local header = string.format('@%s  ·  %s%s',
      c.author or '?',
      Timeago.format(c.created_at) or '',
      pending)
    local start = #lines + 1
    table.insert(lines, header)
    table.insert(lines, '')
    for _, l in ipairs(vim.split(c.body or '', '\n', { plain = true })) do
      table.insert(lines, l)
    end
    table.insert(lines, '')
    table.insert(rows, { start = start, last = #lines, comment = c })
  end
  if #lines == 0 then table.insert(lines, '(empty thread)') end
  return lines, rows
end

function M.open(opts)
  -- opts.thread       — thread object
  -- opts.viewer       — viewer login (for permission display)
  -- opts.app          — App
  -- opts.on_change    — function() called after any successful
  --                     reply/edit/delete so the View can refetch
  local thread = opts.thread
  if not thread then return end

  local lines, rows = render(thread)

  local total_lines = vim.o.lines
  local total_cols  = vim.o.columns
  local h = math.min(20, math.max(8, #lines + 2))
  local w = math.min(100, math.max(60, math.floor(total_cols * 0.6)))
  local row = math.max(1, math.floor((total_lines - h) / 2))
  local col = math.max(1, math.floor((total_cols  - w) / 2))

  local buf = vim.api.nvim_create_buf(false, true)
  pcall(vim.api.nvim_buf_set_var, buf, 'octopunk', true)
  vim.bo[buf].buftype    = 'nofile'
  vim.bo[buf].bufhidden  = 'wipe'
  vim.bo[buf].swapfile   = false
  vim.api.nvim_buf_set_lines(buf, 0, -1, false, lines)
  vim.bo[buf].modifiable = false
  vim.bo[buf].filetype   = 'markdown'

  local win = vim.api.nvim_open_win(buf, true, {
    relative = 'editor',
    row = row, col = col, width = w, height = h,
    style    = 'minimal',
    border   = 'rounded',
    title    = ' ' .. (thread.path or 'thread') .. ' ',
    title_pos = 'left',
  })
  pcall(vim.api.nvim_set_option_value, 'wrap', true, { scope = 'local', win = win })
  pcall(vim.api.nvim_set_option_value, 'cursorline', true, { scope = 'local', win = win })
  pcall(vim.api.nvim_set_option_value, 'winhighlight',
    'Normal:OctopunkEditorBg,FloatBorder:OctopunkEditorHeader',
    { scope = 'local', win = win })

  local function close()
    if vim.api.nvim_win_is_valid(win) then
      pcall(vim.api.nvim_win_close, win, true)
    end
  end

  local function comment_at_cursor()
    local lnum = vim.api.nvim_win_get_cursor(win)[1]
    for _, r in ipairs(rows) do
      if lnum >= r.start and lnum <= r.last then return r.comment end
    end
    return nil
  end

  vim.keymap.set('n', 'q',     close, { buffer = buf, silent = true, nowait = true })
  vim.keymap.set('n', '<Esc>', close, { buffer = buf, silent = true, nowait = true })

  vim.keymap.set('n', 'r', function()
    close()
    local viewer = opts.viewer or '?'
    Editor.open({
      header = string.format('@%s  ·  reply on %s', viewer, thread.path or '?'),
      body = '',
      ctx = { org = opts.org, repo = opts.repo },
      start_insert = true,
      on_submit = function(text)
        Sources.reply(thread.id, text, function(_, err)
          if err then
            opts.app:log():error('reply failed: %s', err)
            return
          end
          if opts.on_change then opts.on_change() end
        end)
      end,
    })
  end, { buffer = buf, silent = true, desc = 'octopunk: reply to thread' })

  vim.keymap.set('n', 'e', function()
    local c = comment_at_cursor(); if not c then return end
    if not c.can_update then
      vim.notify('octopunk: you cannot edit this comment', vim.log.levels.WARN); return
    end
    close()
    Editor.open({
      header = string.format('@%s  ·  editing comment', c.author or '?'),
      body   = c.body or '',
      ctx    = { org = opts.org, repo = opts.repo },
      start_insert = false,
      on_submit = function(text)
        Sources.update_comment(c.id, text, function(_, err)
          if err then
            opts.app:log():error('update failed: %s', err); return
          end
          if opts.on_change then opts.on_change() end
        end)
      end,
    })
  end, { buffer = buf, silent = true, desc = 'octopunk: edit comment' })

  vim.keymap.set('n', 'D', function()
    local c = comment_at_cursor(); if not c then return end
    if not c.can_delete then
      vim.notify('octopunk: you cannot delete this comment', vim.log.levels.WARN); return
    end
    local ok = vim.fn.confirm('Delete this comment?', '&Yes\n&No', 2) == 1
    if not ok then return end
    Sources.delete_comment(c.id, function(_, err)
      if err then opts.app:log():error('delete failed: %s', err); return end
      close()
      if opts.on_change then opts.on_change() end
    end)
  end, { buffer = buf, silent = true, desc = 'octopunk: delete comment' })

  return { buf = buf, win = win, close = close }
end

return M
