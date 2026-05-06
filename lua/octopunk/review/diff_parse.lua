-- Unified diff parser.
--
-- Input: the contents of a unified diff (e.g. the body of a GraphQL
--   `diff_hunk` field, or `git diff` output for a single file).
-- Output: a flat list of line objects, plus a list of hunk headers.
--
-- A line object:
--   {
--     kind     = 'add' | 'del' | 'context' | 'header' | 'meta',
--     content  = '<line content without the leading +/-/space>',
--     side     = 'LEFT' | 'RIGHT' | 'BOTH' | nil,
--     old_line = number | nil,   -- 1-based line number on the base side
--     new_line = number | nil,   -- 1-based line number on the head side
--     hunk_idx = number,         -- 1-based hunk this line belongs to
--   }
--
-- Side semantics match GitHub's review-comment side:
--   LEFT  = deleted line (only old_line set)
--   RIGHT = added line   (only new_line set)
--   BOTH  = context line (both set; can be commented from either side)
--
-- "Headers" are the `@@ -a,b +c,d @@` lines and the file headers
-- (`---`, `+++`, `diff --git`, `index`); we keep them so callers that
-- want to render the raw diff can still see them, but they don't get
-- old_line / new_line.
local M = {}

local function parse_hunk_header(line)
  -- @@ -<old_start>,<old_count> +<new_start>,<new_count> @@ optional title
  local os, nc, ns
  -- Try the four-part form first; fall back to the three-part forms
  -- (single-line additions / deletions, count omitted).
  local old_start, old_count, new_start, new_count =
    line:match('^@@%s+%-(%d+),(%d+)%s+%+(%d+),(%d+)%s+@@')
  if not old_start then
    old_start, new_start, new_count =
      line:match('^@@%s+%-(%d+)%s+%+(%d+),(%d+)%s+@@')
    old_count = '1'
  end
  if not old_start then
    old_start, old_count, new_start =
      line:match('^@@%s+%-(%d+),(%d+)%s+%+(%d+)%s+@@')
    new_count = '1'
  end
  if not old_start then
    old_start, new_start = line:match('^@@%s+%-(%d+)%s+%+(%d+)%s+@@')
    old_count = '1'
    new_count = '1'
  end
  if not old_start then return nil end
  return {
    old_start = tonumber(old_start),
    old_count = tonumber(old_count or '1'),
    new_start = tonumber(new_start),
    new_count = tonumber(new_count or '1'),
  }
end

-- Parses `text` (string with embedded newlines, or list of lines).
-- Returns (lines, hunks). `hunks` indexes into `lines` so callers can
-- iterate hunk-by-hunk if needed.
function M.parse(text)
  local raw
  if type(text) == 'table' then
    raw = text
  else
    raw = vim.split(text or '', '\n', { plain = true })
    -- A trailing newline produces an empty final element; drop it so
    -- the line-count math matches the user's intuition.
    if #raw > 0 and raw[#raw] == '' then table.remove(raw) end
  end

  local lines, hunks = {}, {}
  local hunk_idx = 0
  local old_line, new_line = 0, 0   -- next-line-to-emit counters

  for _, l in ipairs(raw) do
    local first = l:sub(1, 1)
    if l:sub(1, 4) == '@@ -' or l:sub(1, 3) == '@@ ' then
      local h = parse_hunk_header(l)
      if h then
        hunk_idx = hunk_idx + 1
        old_line = h.old_start
        new_line = h.new_start
        h.first_line = #lines + 1
        table.insert(hunks, h)
        table.insert(lines, {
          kind     = 'header',
          content  = l,
          hunk_idx = hunk_idx,
        })
      else
        table.insert(lines, { kind = 'meta', content = l, hunk_idx = hunk_idx })
      end
    elseif l:sub(1, 4) == 'diff'
        or l:sub(1, 5) == 'index'
        or l:sub(1, 3) == '---'
        or l:sub(1, 3) == '+++'
        or l:sub(1, 1) == '\\' then        -- "\ No newline at end of file"
      table.insert(lines, { kind = 'meta', content = l, hunk_idx = hunk_idx })
    elseif first == '+' then
      table.insert(lines, {
        kind     = 'add',
        content  = l:sub(2),
        side     = 'RIGHT',
        new_line = new_line,
        hunk_idx = hunk_idx,
      })
      new_line = new_line + 1
    elseif first == '-' then
      table.insert(lines, {
        kind     = 'del',
        content  = l:sub(2),
        side     = 'LEFT',
        old_line = old_line,
        hunk_idx = hunk_idx,
      })
      old_line = old_line + 1
    elseif first == ' ' or l == '' then
      -- Context line. Empty lines are also context (legal in unified diff
      -- when a hunk includes a blank source line).
      table.insert(lines, {
        kind     = 'context',
        content  = (first == ' ') and l:sub(2) or l,
        side     = 'BOTH',
        old_line = old_line,
        new_line = new_line,
        hunk_idx = hunk_idx,
      })
      old_line = old_line + 1
      new_line = new_line + 1
    else
      -- Anything else (e.g. binary patch markers) we treat as meta so
      -- the parser is total — never raises.
      table.insert(lines, { kind = 'meta', content = l, hunk_idx = hunk_idx })
    end
  end

  return lines, hunks
end

-- Returns the indices of `lines` whose content matches `target_content`.
-- Filters by `side` if given (LEFT / RIGHT / BOTH); a target on a
-- specific side will match a context line (BOTH) too — context lines
-- exist on both sides of the diff.
function M.find_content(lines, target_content, side)
  local out = {}
  for i, l in ipairs(lines) do
    if l.content == target_content then
      if not side or l.side == side or l.side == 'BOTH' then
        table.insert(out, i)
      end
    end
  end
  return out
end

return M
