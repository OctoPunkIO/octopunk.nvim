-- 2x4 floating-window emoji picker for adding a reaction to a comment.
-- Opens anchored near the cursor; closes on Escape, click outside, or
-- after a selection. Each emoji cell is its own ranged OSC 8 hyperlink
-- so the visual affordance + click handling matches the rest of the
-- plugin (file-header rows, reaction spans, tree leaves).

local Reactions = require('octopunk.reactions')

local NS = vim.api.nvim_create_namespace('octopunk_reaction_picker')

-- Glyph-only display: GitHub's web picker shows just the emoji with a
-- hover tooltip for the name. The terminal can't tooltip, but the row
-- is short enough that the names would clutter — keep it tight.
--
-- Each cell is `<emoji> ` (emoji + trailing space) so adjacent cells
-- have visible separation. The trailing space is part of the cell's
-- click range so a slightly-off click still hits the emoji.
local CELL_SEP = '  '
local COLS     = 4

local M = {}

-- Compose the two grid rows + per-cell extmark spans. Returns
-- {lines, links, cells} where `cells` is a row->col->{ content, ... }
-- map used by keyboard navigation. Pure: no Neovim API.
local function compose()
  local lines, links, cells = {}, {}, {}
  for r = 1, 2 do cells[r] = {} end

  for i, content in ipairs(Reactions.ORDER) do
    local r = math.floor((i - 1) / COLS) + 1
    local c = ((i - 1) % COLS) + 1

    local cell_text = Reactions.glyph(content) .. ' '
    cells[r][c] = { content = content, cell_text = cell_text }
  end

  for r = 1, 2 do
    local row_text = ''
    local pos = 0
    for c = 1, COLS do
      local cell = cells[r][c]
      if not cell then break end
      if c > 1 then
        row_text = row_text .. CELL_SEP
        pos = pos + #CELL_SEP
      end
      cell.start_col = pos
      cell.end_col   = pos + #cell.cell_text
      row_text = row_text .. cell.cell_text
      pos = pos + #cell.cell_text
      table.insert(links, {
        row       = r - 1,
        start_col = cell.start_col,
        end_col   = cell.end_col,
        url       = 'octopunk-reaction-pick://' .. cell.content,
      })
    end
    table.insert(lines, row_text)
  end

  return { lines = lines, links = links, cells = cells }
end

-- Window dimensions: emojis are 2 cells each, with 1 cell padding +
-- 2 cells of separator. 4 emojis per row = 4*2 + 3*2 + padding ≈ 17.
-- Allow a little extra for ambiguous-width terminals.
local WIN_WIDTH  = 22
local WIN_HEIGHT = 2

-- Open the picker. `on_pick(content)` fires with the chosen enum value
-- before the picker closes; the caller is responsible for the
-- mutation + subsequent refresh.
function M.open(on_pick)
  local rendered = compose()

  local buf = vim.api.nvim_create_buf(false, true)
  pcall(vim.api.nvim_buf_set_var, buf, 'octopunk', true)
  vim.bo[buf].bufhidden = 'wipe'
  vim.bo[buf].modifiable = true
  vim.api.nvim_buf_set_lines(buf, 0, -1, false, rendered.lines)
  vim.bo[buf].modifiable = false

  -- One ranged extmark per cell (URL only, no hl_group). Terminals
  -- that honor OSC 8 underline the emoji and switch to a pointer
  -- cursor on hover.
  for _, lk in ipairs(rendered.links) do
    pcall(vim.api.nvim_buf_set_extmark, buf, NS,
      lk.row, lk.start_col, {
        end_row = lk.row,
        end_col = lk.end_col,
        url     = lk.url,
      })
  end

  local win = vim.api.nvim_open_win(buf, true, {
    relative = 'cursor',
    row      = 1,
    col      = 0,
    width    = WIN_WIDTH,
    height   = WIN_HEIGHT,
    style    = 'minimal',
    border   = 'rounded',
    zindex   = 200,
    title    = ' react ',
    title_pos = 'left',
  })
  pcall(vim.api.nvim_set_option_value, 'cursorline', true,
    { scope = 'local', win = win })
  pcall(vim.api.nvim_set_option_value, 'winhighlight', 'Normal:NormalFloat',
    { scope = 'local', win = win })

  -- Cursor bookkeeping for keyboard navigation. Position: (row, col)
  -- in 1-indexed grid coords; mapped back to a buffer cursor on
  -- redraw_cursor.
  local pos = { r = 1, c = 1 }
  local cells = rendered.cells

  local function redraw_cursor()
    local cell = cells[pos.r] and cells[pos.r][pos.c]
    if not cell then return end
    -- nvim_win_set_cursor wants 1-based row, 0-based col.
    pcall(vim.api.nvim_win_set_cursor, win, { pos.r, cell.start_col })
  end
  redraw_cursor()

  local closed = false
  local function close()
    if closed then return end
    closed = true
    if vim.api.nvim_win_is_valid(win) then
      pcall(vim.api.nvim_win_close, win, true)
    end
  end

  local function pick_at(r, c)
    local cell = cells[r] and cells[r][c]
    if not cell then return end
    close()
    if on_pick then on_pick(cell.content) end
  end

  local function pick_current() pick_at(pos.r, pos.c) end

  local function move(dr, dc)
    local nr = pos.r + dr
    local nc = pos.c + dc
    if cells[nr] and cells[nr][nc] then
      pos.r, pos.c = nr, nc
      redraw_cursor()
    end
  end

  local kopts = { buffer = buf, silent = true, nowait = true }
  vim.keymap.set('n', '<CR>',  pick_current, kopts)
  vim.keymap.set('n', '<Esc>', close,        kopts)
  vim.keymap.set('n', 'q',     close,        kopts)
  vim.keymap.set('n', 'h',     function() move(0, -1) end, kopts)
  vim.keymap.set('n', 'l',     function() move(0,  1) end, kopts)
  vim.keymap.set('n', 'j',     function() move(1,  0) end, kopts)
  vim.keymap.set('n', 'k',     function() move(-1, 0) end, kopts)
  vim.keymap.set('n', '<Left>',  function() move(0, -1) end, kopts)
  vim.keymap.set('n', '<Right>', function() move(0,  1) end, kopts)
  vim.keymap.set('n', '<Down>',  function() move(1,  0) end, kopts)
  vim.keymap.set('n', '<Up>',    function() move(-1, 0) end, kopts)

  -- Mouse: single-click on a cell selects it. The click already
  -- positioned the cursor at the click site, so read the cursor's
  -- column to find the cell.
  local function pick_at_cursor()
    local cur = vim.api.nvim_win_get_cursor(win)
    local r   = cur[1]
    local col = cur[2]
    local row_cells = cells[r]
    if not row_cells then return end
    for c = 1, COLS do
      local cell = row_cells[c]
      if cell and col >= cell.start_col and col < cell.end_col then
        pick_at(r, c)
        return
      end
    end
  end
  vim.keymap.set('n', '<LeftRelease>',  pick_at_cursor, kopts)
  vim.keymap.set('n', '<2-LeftMouse>',  pick_at_cursor, kopts)

  -- Auto-close on focus loss so a picker doesn't linger when the user
  -- clicks elsewhere.
  vim.api.nvim_create_autocmd('WinLeave', {
    buffer = buf,
    once   = true,
    callback = function() vim.schedule(close) end,
  })
end

-- Test hook
M._compose = compose

return M
