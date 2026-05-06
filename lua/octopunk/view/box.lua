-- Frame a sequence of "sections" (each a list of plain content lines) with
-- a single rounded ASCII box, joining sections with a horizontal divider.
-- The caller pre-wraps content; this module is purely about drawing the
-- outer frame and padding each line so the right `│` lands at the same
-- column.
local M = {}

local TL, TR, BL, BR = '╭', '╮', '╰', '╯'
local HZ, VT         = '─', '│'
local DL, DR         = '├', '┤'
local LEFT_PAD       = '│ '
local RIGHT_PAD      = ' │'

-- Inner content width budget = total width minus left + right pad widths,
-- in display cells.
local function inner_width(total)
  return math.max(1, total - vim.fn.strdisplaywidth(LEFT_PAD)
                          - vim.fn.strdisplaywidth(RIGHT_PAD))
end

-- Pad `s` on the right with spaces so its display width equals `target`.
local function pad_right(s, target)
  local w = vim.fn.strdisplaywidth(s)
  if w >= target then return s end
  return s .. string.rep(' ', target - w)
end

-- Truncate to fit `inner` cells. Used as a last-resort hard truncate; the
-- caller should already have wrapped soft lines.
local function truncate(s, inner)
  local w = vim.fn.strdisplaywidth(s)
  if w <= inner then return s end
  -- Naively char-trim until it fits. Adequate for a runtime so far.
  while vim.fn.strdisplaywidth(s) > inner and #s > 0 do
    s = s:sub(1, -2)
  end
  return s
end

local function frame_line(content, inner)
  return LEFT_PAD .. pad_right(truncate(content, inner), inner) .. RIGHT_PAD
end

local function horizontal(left, right, total)
  local n = total - vim.fn.strdisplaywidth(left) - vim.fn.strdisplaywidth(right)
  return left .. string.rep(HZ, math.max(0, n)) .. right
end

-- Frame a list of sections. Each section is a list of strings (already
-- wrapped). Sections are joined with a `├──┤` divider. Returns a list of
-- lines totalling `total_width` cells each.
function M.frame(sections, total_width)
  local lines = {}
  local inner = inner_width(total_width)
  table.insert(lines, horizontal(TL, TR, total_width))
  for i, section in ipairs(sections) do
    if i > 1 then
      table.insert(lines, horizontal(DL, DR, total_width))
    end
    for _, raw in ipairs(section) do
      table.insert(lines, frame_line(raw, inner))
    end
  end
  table.insert(lines, horizontal(BL, BR, total_width))
  return lines
end

-- Wrap a paragraph string into a list of lines no wider than `inner` cells.
-- Tries to break at the last space before the limit; falls back to a hard
-- cut. Empty input returns one empty line so we still emit a row.
function M.wrap_text(s, inner)
  if s == nil or s == '' then return { '' } end
  local out = {}
  local cur = ''
  for word in s:gmatch('%S+') do
    local candidate = cur == '' and word or (cur .. ' ' .. word)
    if vim.fn.strdisplaywidth(candidate) <= inner then
      cur = candidate
    else
      if cur ~= '' then table.insert(out, cur) end
      -- The word itself may be longer than inner; cut it.
      while vim.fn.strdisplaywidth(word) > inner do
        local head = word:sub(1, inner)
        while vim.fn.strdisplaywidth(head) > inner do head = head:sub(1, -2) end
        table.insert(out, head)
        word = word:sub(#head + 1)
      end
      cur = word
    end
  end
  if cur ~= '' then table.insert(out, cur) end
  if #out == 0 then table.insert(out, '') end
  return out
end

-- Wrap the body of an event. Lines split on \n first, then each chunk is
-- soft-wrapped to fit `inner`.
function M.wrap_block(s, inner)
  if not s or s == '' then return {} end
  local lines = {}
  for chunk in (s .. '\n'):gmatch('([^\n]*)\n') do
    if chunk == '' then
      table.insert(lines, '')
    else
      for _, w in ipairs(M.wrap_text(chunk, inner)) do
        table.insert(lines, w)
      end
    end
  end
  -- Drop trailing blank from the synthesized newline.
  if lines[#lines] == '' then table.remove(lines) end
  return lines
end

-- Soft-wrap text to `inner` cells while tracking byte ranges of links
-- across the wrap boundaries. `links` is `{ {start_col, end_col, url}, ... }`
-- where start/end_col are byte offsets in the unwrapped `text`.
-- Returns:
--   wrapped_lines (list of strings)
--   wrapped_links { { row, start_col, end_col, url } } -- 0-indexed row,
--     byte offsets within that wrapped line.
-- Words are broken at whitespace runs; a single word longer than `inner`
-- stays intact (no hard cuts), which is what we want for short link
-- displays like `org/repo#42`. Multi-line links (a single link spanning
-- across a wrap boundary) are clipped to the row of their start.
function M.wrap_with_links(text, inner, links)
  if not text or text == '' then return { '' }, {} end

  local lines = {}
  local cur_line = ''
  -- pos_map: 1-indexed byte position in `text` -> { row, col } in output
  local pos_map = {}

  local pos = 1
  while pos <= #text do
    -- Skip whitespace
    while pos <= #text and text:sub(pos, pos):match('%s') do
      pos = pos + 1
    end
    if pos > #text then break end

    -- Capture next word
    local word_end = pos
    while word_end <= #text and not text:sub(word_end, word_end):match('%s') do
      word_end = word_end + 1
    end
    local word = text:sub(pos, word_end - 1)

    local out_col_start
    if cur_line == '' then
      out_col_start = 0
      cur_line = word
    else
      local candidate = cur_line .. ' ' .. word
      if vim.fn.strdisplaywidth(candidate) <= inner then
        out_col_start = #cur_line + 1   -- 0-indexed: position after the inserted space
        cur_line = candidate
      else
        table.insert(lines, cur_line)
        cur_line = word
        out_col_start = 0
      end
    end

    -- Map every byte of this word to (row, col) in output. row is the
    -- 0-indexed position of the line we're building (i.e. #lines).
    local row_for_word = #lines
    for i = 0, #word - 1 do
      pos_map[pos + i] = { row = row_for_word, col = out_col_start + i }
    end

    pos = word_end
  end
  if cur_line ~= '' then table.insert(lines, cur_line) end
  if #lines == 0 then lines = { '' } end

  local out_links = {}
  for _, link in ipairs(links or {}) do
    -- start_col / end_col are 0-indexed byte offsets in `text`; pos_map
    -- is 1-indexed. Convert with +1.
    local s = pos_map[link.start_col + 1]
    local e = pos_map[link.end_col]   -- last included byte = end_col - 1; +1 for 1-indexing -> end_col
    if s and e and s.row == e.row then
      table.insert(out_links, {
        row       = s.row,
        start_col = s.col,
        end_col   = e.col + 1,
        url       = link.url,
      })
    elseif s then
      -- Link straddles a wrap boundary; clip to the row containing the
      -- start. Better than dropping it entirely.
      table.insert(out_links, {
        row       = s.row,
        start_col = s.col,
        end_col   = #lines[s.row + 1],
        url       = link.url,
      })
    end
  end

  return lines, out_links
end

M.inner_width = inner_width
return M
