-- Modal editor for composing or editing a comment / review body.
-- Floating window over the conversation pane. The buffer is the editable
-- area. The header (e.g. "@user · editing comment · just now") renders
-- as a winbar so it can't be modified by the user.
--
-- Lifecycle:
--   :w                      -> on_submit(text); close
--   <Esc> in normal mode    -> on_discard(); close
--   :q  / <C-w>q / window-close any other way
--                            -> on_discard(); close (BufWipeout fires)
local Picker = require('octopunk.view.picker')

local M = {}

local function open(opts)
  opts = opts or {}

  local buf = vim.api.nvim_create_buf(false, true)
  pcall(vim.api.nvim_buf_set_var, buf, 'octopunk', true)
  vim.bo[buf].buftype   = 'acwrite'         -- BufWriteCmd handles `:w`
  vim.bo[buf].bufhidden = 'wipe'
  vim.bo[buf].swapfile  = false
  -- Real markdown filetype so render-markdown.nvim and friends attach
  -- and the user gets the full preview while editing.
  vim.bo[buf].filetype  = 'markdown'
  -- Preserve newline structure exactly as it was on the API. Vim's
  -- `fixendofline` would otherwise quietly add or drop a final EOL on
  -- write, and `endofline` decides whether to round-trip a trailing
  -- newline. We need the bytes we send back via the GraphQL mutation
  -- to match what we received, including whether the body ends in
  -- `\n` (GitHub markdown distinguishes "ends with newline" from "no
  -- trailing newline" for a few edge cases like list continuation).
  vim.bo[buf].fixendofline = false
  vim.bo[buf].endofline    = false
  -- Give the buffer a unique name so `:w` (which always wants one) does
  -- not error. Bufnr keeps it unique within the session.
  pcall(vim.api.nvim_buf_set_name, buf, string.format('octopunk/edit/%d', buf))

  -- Seed body. GitHub serves comment bodies with CRLF line endings on
  -- some content paths; split-on-\n alone leaves a trailing CR on
  -- each line, which Vim renders as `^M` when `list` (or any plugin
  -- forcing it) is active. Strip lone CRs before splitting -- the
  -- mutation API normalizes line endings server-side, so we don't
  -- need to preserve them for round-trip correctness.
  local body = (opts.body or ''):gsub('\r\n', '\n'):gsub('\r', '\n')
  local body_lines = vim.split(body, '\n', { plain = true })
  vim.api.nvim_buf_set_lines(buf, 0, -1, false, body_lines)
  vim.bo[buf].modified = false

  local total_lines = vim.o.lines
  local total_cols  = vim.o.columns
  -- Default to a generous size so a typical comment / description has
  -- room to breathe. `+`/`-` resize from here.
  local h = math.min(30, math.max(10, math.floor(total_lines * 0.7)))
  local w = math.min(130, math.max(60, math.floor(total_cols  * 0.75)))
  local row = math.floor((total_lines - h) / 2)
  local col = math.floor((total_cols  - w) / 2)

  local win = vim.api.nvim_open_win(buf, true, {
    relative = 'editor',
    row      = row,
    col      = col,
    width    = w,
    height   = h,
    style    = 'minimal',
    -- Single colored strip on the left edge only. The other sides are
    -- empty so the float reads as "this is an editable card" with one
    -- accent line, like an IDE's left-rail indicator.
    border   = {
      { ' ', 'OctopunkEditorHeader' },  -- topleft  (corner is part of the left strip)
      '',                                -- top
      '',                                -- topright
      '',                                -- right
      '',                                -- botright
      '',                                -- bottom
      { ' ', 'OctopunkEditorHeader' },  -- botleft
      { ' ', 'OctopunkEditorHeader' },  -- left
    },
  })

  -- Header in winbar (per-window). Uses OctopunkEditorHeader (default-
  -- linked to Todo) so the bar reads as an alerting yellow against the
  -- timeline behind, signaling "you're mutating something here." Escape
  -- `%` because winbar interprets it as a status-line directive.
  if opts.header then
    pcall(vim.api.nvim_set_option_value, 'winbar',
      '%#OctopunkEditorHeader# ' .. vim.fn.escape(opts.header, '%') .. ' %#Normal#',
      { scope = 'local', win = win })
  end

  pcall(vim.api.nvim_set_option_value, 'winfixbuf', true, { scope = 'local', win = win })
  pcall(vim.api.nvim_set_option_value, 'wrap',     true, { scope = 'local', win = win })
  pcall(vim.api.nvim_set_option_value, 'number',   false, { scope = 'local', win = win })
  pcall(vim.api.nvim_set_option_value, 'cursorline', true, { scope = 'local', win = win })

  -- Float body uses OctopunkEditorBg (default-linked to Pmenu); the
  -- single-line border picks up OctopunkEditorHeader so it matches the
  -- alerting yellow of the winbar header.
  pcall(vim.api.nvim_set_option_value, 'winhighlight',
    'Normal:OctopunkEditorBg,FloatBorder:OctopunkEditorHeader',
    { scope = 'local', win = win })

  local submitted = false
  local group = vim.api.nvim_create_augroup('OctopunkEditor_' .. buf, { clear = true })

  vim.api.nvim_create_autocmd('BufWriteCmd', {
    group = group, buffer = buf,
    callback = function()
      if submitted then return end
      submitted = true
      local text = table.concat(vim.api.nvim_buf_get_lines(buf, 0, -1, false), '\n')
      vim.bo[buf].modified = false
      pcall(vim.api.nvim_win_close, win, true)
      if opts.on_submit then opts.on_submit(text) end
    end,
  })

  -- :q on a modified acwrite buffer would prompt; clear the modified
  -- flag in QuitPre so :q always discards cleanly.
  vim.api.nvim_create_autocmd('QuitPre', {
    group = group, buffer = buf,
    callback = function() vim.bo[buf].modified = false end,
  })

  vim.api.nvim_create_autocmd('BufWipeout', {
    group = group, buffer = buf,
    callback = function()
      pcall(vim.api.nvim_del_augroup_by_id, group)
      if not submitted and opts.on_discard then opts.on_discard() end
    end,
  })

  -- # / @ trigger a picker for issue / user search. The trigger char
  -- itself stays in the buffer; the picker appends the chosen suffix
  -- (number or login) at the editor's current cursor position when the
  -- user submits, then we resume insert mode so they can keep typing.
  local function insert_at_cursor(text)
    if not vim.api.nvim_win_is_valid(win) or not vim.api.nvim_buf_is_valid(buf) then return end
    local cur = vim.api.nvim_win_get_cursor(win)
    local row, col = cur[1] - 1, cur[2]
    pcall(vim.api.nvim_buf_set_text, buf, row, col, row, col, { text })
    pcall(vim.api.nvim_win_set_cursor, win, { cur[1], col + #text })
  end

  local function resume_editor_insert()
    if vim.api.nvim_get_current_win() == win then
      vim.cmd('startinsert!')   -- ! puts cursor at end of line; we already moved it
    end
  end

  vim.api.nvim_create_autocmd('InsertCharPre', {
    group = group, buffer = buf,
    callback = function()
      local ch = vim.v.char
      if ch ~= '#' and ch ~= '@' then return end
      vim.schedule(function()
        if not vim.api.nvim_win_is_valid(win) then return end
        if ch == '#' then
          Picker.open_issues({
            ctx = opts.ctx,
            on_pick = function(item)
              if item and item.number then
                insert_at_cursor(tostring(item.number))
              end
              resume_editor_insert()
            end,
            on_close = resume_editor_insert,
          })
        else
          Picker.open_users({
            on_pick = function(item)
              if item and item.login then
                insert_at_cursor(item.login)
              end
              resume_editor_insert()
            end,
            on_close = resume_editor_insert,
          })
        end
      end)
    end,
  })

  vim.keymap.set('n', '<Esc>', function()
    if submitted then return end
    vim.bo[buf].modified = false
    pcall(vim.api.nvim_win_close, win, true)
  end, { buffer = buf, silent = true, nowait = true,
         desc = 'octopunk: discard edit' })

  -- + / - grow / shrink the float, bounded to a sane min and the
  -- viewport's outer dimensions. Re-centers after each step so the
  -- window doesn't drift off-screen as it grows.
  local MIN_H, MIN_W = 6, 40
  local function resize(dh, dw)
    return function()
      if not vim.api.nvim_win_is_valid(win) then return end
      local total_lines = vim.o.lines
      local total_cols  = vim.o.columns
      local cfg = vim.api.nvim_win_get_config(win)
      local new_h = math.max(MIN_H, math.min(cfg.height + dh, total_lines - 4))
      local new_w = math.max(MIN_W, math.min(cfg.width  + dw, total_cols  - 4))
      if new_h == cfg.height and new_w == cfg.width then return end
      pcall(vim.api.nvim_win_set_config, win, {
        relative = 'editor',
        row    = math.floor((total_lines - new_h) / 2),
        col    = math.floor((total_cols  - new_w) / 2),
        width  = new_w,
        height = new_h,
      })
    end
  end
  vim.keymap.set('n', '+', resize( 2,  4),
    { buffer = buf, silent = true, nowait = true, desc = 'octopunk: grow editor' })
  vim.keymap.set('n', '-', resize(-2, -4),
    { buffer = buf, silent = true, nowait = true, desc = 'octopunk: shrink editor' })

  vim.notify(':w submit  ·  <Esc> or :q discard', vim.log.levels.INFO)

  -- Re-assert focus on the float in case something during setup
  -- (vim.notify, autocmds) moved current_win.
  pcall(vim.api.nvim_set_current_win, win)

  -- Position cursor at end of body if requested (for quote-reply, the
  -- user types after the quoted block).
  if opts.cursor_at_end then
    local last = vim.api.nvim_buf_line_count(buf)
    pcall(vim.api.nvim_win_set_cursor, win,
      { last, #(vim.api.nvim_buf_get_lines(buf, last - 1, last, false)[1] or '') })
  end
  if opts.start_insert then vim.cmd('startinsert!') end

  return { buf = buf, win = win }
end

M.open = open
return M
