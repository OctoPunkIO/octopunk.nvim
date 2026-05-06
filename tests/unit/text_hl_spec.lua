local assert = require('helpers.assert')
local TextHL = require('octopunk.text_hl')

describe('octopunk.text_hl.find_user_mentions', function()
  it('returns an empty list when there are no mentions', function()
    assert.eq(TextHL.find_user_mentions({ 'no mentions here' }), {})
    assert.eq(TextHL.find_user_mentions({}), {})
    assert.eq(TextHL.find_user_mentions(nil), {})
  end)

  it('finds a single mention with byte-coord ranges', function()
    local out = TextHL.find_user_mentions({ 'hello @alice world' })
    assert.eq(#out, 1)
    assert.eq(out[1].row, 0)
    assert.eq(out[1].start_col, 6)   -- @ is at byte 7 (1-indexed) -> 6 (0-indexed)
    assert.eq(out[1].end_col, 12)    -- last byte of '@alice' inclusive 1-indexed = 12
  end)

  it('handles multiple mentions on the same line', function()
    local out = TextHL.find_user_mentions({ '@a and @b agree' })
    assert.eq(#out, 2)
    assert.eq(out[1].start_col, 0); assert.eq(out[1].end_col, 2)  -- @a
    assert.eq(out[2].start_col, 7); assert.eq(out[2].end_col, 9)  -- @b
  end)

  it('matches GitHub-style logins with hyphens and digits', function()
    local out = TextHL.find_user_mentions({ '@github-code-quality wrote' })
    assert.eq(#out, 1)
    -- '@github-code-quality' -> 20 bytes from col 0
    assert.eq(out[1].start_col, 0)
    assert.eq(out[1].end_col, 20)
  end)

  it('reports row-per-line for multi-line input', function()
    local out = TextHL.find_user_mentions({
      'first by @alice',
      'reply @bob',
    })
    assert.eq(#out, 2)
    assert.eq(out[1].row, 0)
    assert.eq(out[2].row, 1)
  end)
end)
