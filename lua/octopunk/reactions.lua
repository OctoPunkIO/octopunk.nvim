-- GitHub reaction enum <-> emoji char, plus a couple of pure helpers
-- consumed by the renderer and the picker.
--
-- The eight values match GraphQL's `ReactionContent` enum exactly; any
-- other value coming from the API is unknown and we surface a `?`
-- placeholder rather than dropping it (defensive against schema
-- additions like THUMBS_UP_DARK_SKIN_TONE-style growth).

local M = {}

-- Display order matches GitHub's web UI picker: thumbs up, thumbs down,
-- laugh, hooray, confused, heart, rocket, eyes. Picker grid (2x4) reads
-- left-to-right top-to-bottom in this order.
M.ORDER = {
  'THUMBS_UP', 'THUMBS_DOWN', 'LAUGH', 'HOORAY',
  'CONFUSED',  'HEART',       'ROCKET','EYES',
}

M.GLYPHS = {
  THUMBS_UP   = '👍',
  THUMBS_DOWN = '👎',
  LAUGH       = '😄',
  HOORAY      = '🎉',
  CONFUSED    = '😕',
  HEART       = '❤️',
  ROCKET      = '🚀',
  EYES        = '👀',
}

function M.glyph(content)
  return M.GLYPHS[content] or '?'
end

-- Translate GraphQL reactionGroups (list of `{ content, viewerHasReacted,
-- users { totalCount } }`) into a flat, ordered list of `{ content,
-- count, viewer_reacted }` keeping ONLY the entries with at least one
-- reaction. The picker handles "add a fresh reaction" separately, so
-- zero-count groups don't need to appear in the row.
function M.normalize(groups)
  if not groups then return {} end
  local by_content = {}
  for _, g in ipairs(groups) do
    local count = (g.users and g.users.totalCount) or 0
    if count > 0 and g.content then
      by_content[g.content] = {
        content        = g.content,
        count          = count,
        viewer_reacted = g.viewerHasReacted or false,
      }
    end
  end
  local out = {}
  for _, name in ipairs(M.ORDER) do
    if by_content[name] then table.insert(out, by_content[name]) end
  end
  return out
end

return M
