local assert    = require('helpers.assert')
local Reactions = require('octopunk.reactions')

describe('octopunk.reactions', function()
  it('normalizes reactionGroups into ordered, count-bearing entries', function()
    local groups = {
      { content = 'HEART',     viewerHasReacted = false, users = { totalCount = 2 } },
      { content = 'THUMBS_UP', viewerHasReacted = true,  users = { totalCount = 5 } },
      -- Zero-count groups are dropped (the `+` button handles "react fresh").
      { content = 'EYES',      viewerHasReacted = false, users = { totalCount = 0 } },
    }
    local out = Reactions.normalize(groups)
    assert.eq(#out, 2)
    -- ORDER puts THUMBS_UP first regardless of input order.
    assert.eq(out[1].content, 'THUMBS_UP')
    assert.eq(out[1].count, 5)
    assert.eq(out[1].viewer_reacted, true)
    assert.eq(out[2].content, 'HEART')
    assert.eq(out[2].count, 2)
    assert.eq(out[2].viewer_reacted, false)
  end)

  it('handles missing / nil groups gracefully', function()
    assert.eq(Reactions.normalize(nil), {})
    assert.eq(Reactions.normalize({}), {})
  end)

  it('returns ? for unknown enum values rather than dropping them', function()
    -- Defensive: GitHub could grow the enum (skin-tone variants etc.).
    -- The renderer should still surface SOMETHING rather than crashing.
    assert.eq(Reactions.glyph('UNKNOWN_NEW_REACTION'), '?')
  end)
end)

describe('octopunk.view.reaction_picker', function()
  local Picker = require('octopunk.view.reaction_picker')

  it('compose() builds a 2x4 grid of urls in the canonical order', function()
    local out = Picker._compose()
    assert.eq(#out.lines, 2)
    -- 8 urls, all reaction-pick, in ORDER.
    assert.eq(#out.links, 8)
    for i, lk in ipairs(out.links) do
      local content = lk.url:match('^octopunk%-reaction%-pick://(.+)$')
      assert.eq(content, Reactions.ORDER[i])
    end
    -- Each cell carries non-overlapping byte ranges.
    for r = 1, 2 do
      assert.eq(#out.cells[r], 4)
      for c = 1, 4 do
        local cell = out.cells[r][c]
        assert.truthy(cell.end_col > cell.start_col)
      end
    end
  end)
end)
