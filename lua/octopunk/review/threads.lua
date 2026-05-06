-- Pure thread-to-diff anchoring. No I/O, no Neovim API.
--
-- A "thread" is a GitHub PullRequestReviewThread. Its root comment
-- carries:
--   diff_hunk          -- the diff hunk text the comment was made on
--   side               -- 'LEFT' | 'RIGHT'
--   line               -- 1-based line on `side` in current HEAD,
--                         null/nil if GitHub couldn't recompute it
--   original_line      -- 1-based line on `side` at original_commit_id
--   start_line         -- multi-line comments only; line where the
--                         selection began (line == anchor / end)
--   original_commit_id -- the commit the comment was made on
--   path
--
-- The desktop app uses two anchoring strategies depending on view mode:
--
--   all-commits view: trust GitHub's `.line` field (already recomputed
--     against HEAD). Thread anchors to (path, side, line). Fast.
--
--   per-commit view (we're viewing commit X's diff): re-anchor every
--     thread against X's diff. Tier 1: if `original_commit_id == X`,
--     use original_line directly. Tier 2: extract content lines from
--     the comment's diff_hunk, content-match them in X's parsed diff,
--     score by content + distance to original_line, accept best within
--     a 10-line distance window (git-blame default).
--
-- Outdated threads (`!line && original_line`) can fall through to the
-- content-match path; we surface "couldn't anchor" so the caller can
-- bucket them into an Outdated section.

local DiffParse = require('octopunk.review.diff_parse')

local M = {}

-- Distance threshold for "this content match is plausibly the same line".
-- Matches the desktop's git-blame-style default.
M.DISTANCE_THRESHOLD = 10

-- Pull the line(s) a comment spans from its diff_hunk. Mirrors the
-- desktop's getCommentedLines: drop `@@` headers and empty lines, take
-- the LAST N lines verbatim (regardless of side), strip the leading
-- +/-/space prefix from each. N is `line - start_line + 1`, or 1 when
-- start_line is nil (single-line comment).
--
-- This works because GitHub's diff_hunk for a single-line comment
-- always ENDS with the commented line: a deletion comment ends with a
-- `-` line, an addition comment with `+`, a context-line comment with
-- ` `. Multi-line comments span the last N lines.
function M.commented_content_lines(diff_hunk, start_line, line, _side)
  if not diff_hunk or diff_hunk == '' then return {} end
  local raw = vim.split(diff_hunk, '\n', { plain = true })
  -- Drop @@ headers and empty trailers; the desktop drops empty lines
  -- entirely (which means a hunk's blank source lines are excluded).
  -- For our purposes mirror that: a real diff_hunk doesn't start with
  -- the file ---/+++ headers, so we don't have to handle those.
  local lines = {}
  for _, l in ipairs(raw) do
    if l:sub(1, 2) ~= '@@' and l ~= '' then table.insert(lines, l) end
  end
  if #lines == 0 then return {} end

  local n
  if start_line and line then
    n = math.max(1, line - start_line + 1)
  else
    n = 1
  end
  n = math.min(n, #lines)

  local picked = {}
  for i = #lines - n + 1, #lines do
    local l = lines[i]
    -- Strip the +/-/space prefix. Anything else is unexpected; pass through.
    local first = l:sub(1, 1)
    if first == '+' or first == '-' or first == ' ' then
      table.insert(picked, l:sub(2))
    else
      table.insert(picked, l)
    end
  end
  return picked
end

-- Find the index in `parsed_lines` (output of DiffParse.parse) that best
-- matches the target content + side, scored by proximity to
-- `original_line`. Returns the index of the ANCHOR line (last target
-- line) or nil if nothing within the distance threshold.
--
-- Algorithm (mirrors desktop commentMatchingUtils):
--   1. For each candidate position where the FIRST target line matches,
--      check that the next (n-1) consecutive matching-side lines also
--      match in order. A successful run becomes a candidate.
--   2. Score each candidate as 1000 - abs(actual_line - original_line).
--   3. Reject if abs(actual_line - original_line) > DISTANCE_THRESHOLD
--      (when original_line is provided).
--   4. Return the highest-scoring run's anchor index (the LAST line of
--      the run).
--
-- `side` is the comment's side; we honor it so e.g. a LEFT comment
-- doesn't accidentally match an addition. Context lines participate on
-- either side because that's how unified diffs work.
function M.find_anchor(parsed_lines, targets, side, original_line)
  if not targets or #targets == 0 then return nil end

  local function on_side(pl)
    if pl.side == 'BOTH' then return true end
    if side == 'LEFT'  and pl.side == 'LEFT'  then return true end
    if side == 'RIGHT' and pl.side == 'RIGHT' then return true end
    return false
  end

  local function matching_line_number(pl)
    if side == 'LEFT'  then return pl.old_line end
    if side == 'RIGHT' then return pl.new_line end
    return pl.new_line or pl.old_line
  end

  local best_idx, best_score = nil, -math.huge

  for i = 1, #parsed_lines do
    local pl = parsed_lines[i]
    if pl.content == targets[1] and on_side(pl) then
      -- Walk forward through `parsed_lines` (skipping non-matching-side
      -- rows) and try to match the rest of `targets` in order.
      local j, k, ok = i, 2, true
      while k <= #targets do
        j = j + 1
        while j <= #parsed_lines and not on_side(parsed_lines[j]) do
          j = j + 1
        end
        if j > #parsed_lines or parsed_lines[j].content ~= targets[k] then
          ok = false
          break
        end
        k = k + 1
      end
      if ok then
        local anchor_idx = j   -- last target = anchor
        local actual_line = matching_line_number(parsed_lines[anchor_idx])
        local score
        if original_line and actual_line then
          local dist = math.abs(actual_line - original_line)
          if dist > M.DISTANCE_THRESHOLD then
            score = nil
          else
            score = 1000 - dist
          end
        else
          score = 0
        end
        if score and score > best_score then
          best_score = score
          best_idx   = anchor_idx
        end
      end
    end
  end
  return best_idx
end

-- High-level: anchor a thread to a parsed diff. Returns:
--   { kind = 'anchored',   line, side, anchor_idx }
--   { kind = 'outdated',                     }
-- where `line` is the line number on `side` in the parsed diff
-- (LEFT -> old_line, RIGHT -> new_line). `anchor_idx` is the parsed
-- diff's index for callers that need to render relative to the diff's
-- own ordering.
--
-- `viewing_commit` is the SHA being viewed (current HEAD or a checked
-- out commit). When equal to thread.original_commit_id, Tier 1 (use
-- original_line directly) applies — no content match needed.
function M.anchor(thread, parsed_diff, viewing_commit)
  if not thread or not parsed_diff then return { kind = 'outdated' } end
  local side = thread.side or 'RIGHT'

  -- Tier 1: same commit as the thread's original anchor. Use the
  -- recorded line directly.
  if viewing_commit
      and thread.original_commit_id
      and thread.original_commit_id == viewing_commit
      and thread.original_line then
    -- Find the parsed line whose side+line matches the recorded one.
    for i, pl in ipairs(parsed_diff) do
      local n = (side == 'LEFT') and pl.old_line or pl.new_line
      if n == thread.original_line and (pl.side == side or pl.side == 'BOTH') then
        return { kind = 'anchored', line = thread.original_line,
                 side = side, anchor_idx = i }
      end
    end
    -- Recorded line not present in this diff -> hunk not in viewed
    -- commit; treat as outdated for this view.
    return { kind = 'outdated' }
  end

  -- Tier 2: content match. Walk the comment's diff_hunk, pull the last
  -- n lines, find them in the parsed diff scored by distance to
  -- original_line.
  local targets = M.commented_content_lines(
    thread.diff_hunk, thread.start_line, thread.line or thread.original_line, side)
  if #targets == 0 then return { kind = 'outdated' } end

  local idx = M.find_anchor(parsed_diff, targets, side, thread.original_line)
  if not idx then return { kind = 'outdated' } end

  local pl = parsed_diff[idx]
  local line_num = (side == 'LEFT') and pl.old_line or pl.new_line
  return { kind = 'anchored', line = line_num, side = side, anchor_idx = idx }
end

return M
