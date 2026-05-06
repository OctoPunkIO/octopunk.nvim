-- Scan-based syntax decorations applied uniformly across rendered
-- text. Today: @username mentions. Each function is pure — it consumes
-- a list of rendered lines and returns byte-coord ranges that the
-- caller wires into whatever extmark shape it already uses (the conv
-- pane's per-line `hl_ranges`, the Tree component's per-node
-- `extmarks` list, or the thread pane's overlay paint).
local M = {}

-- Find every `@<word>` mention across `lines`. Pattern matches `@`
-- followed by 1+ word chars or `-` (GitHub's allowed login chars).
-- Returns a list of { row = 0-indexed, start_col, end_col } byte-
-- coord ranges. Doesn't try to dodge email addresses (`x@host.tld`)
-- because PR/issue prose rarely contains them and the cost of a
-- false-positive highlight is just a stray accent on a domain.
function M.find_user_mentions(lines)
  local out = {}
  for row_idx, line in ipairs(lines or {}) do
    local pos = 1
    while pos <= #line do
      local s, e = line:find('@[%w%-]+', pos)
      if not s then break end
      table.insert(out, { row = row_idx - 1, start_col = s - 1, end_col = e })
      pos = e + 1
    end
  end
  return out
end

return M
