local assert     = require('helpers.assert')
local IconButton = require('octopunk.view.icon_button')

describe('octopunk.view.icon_button', function()
  it('composes a row of buttons with byte-coord URL spans', function()
    local out = IconButton.compose({
      { glyph = 'AA', url = 'a://1' },
      { glyph = 'BB', url = 'b://2' },
    })
    assert.eq(out.text, 'AA  BB')
    assert.eq(out.width, 6)
    assert.eq(#out.links, 2)
    assert.eq(out.links[1].start_col, 0)
    assert.eq(out.links[1].end_col,   2)
    assert.eq(out.links[1].url,       'a://1')
    assert.eq(out.links[2].start_col, 4)   -- 2 (AA) + 2 (sep)
    assert.eq(out.links[2].end_col,   6)
    assert.eq(out.links[2].url,       'b://2')
  end)

  it('skips empty-glyph buttons without leaving stray separators', function()
    local out = IconButton.compose({
      { glyph = 'A', url = 'u' },
      { glyph = '',  url = 'u' },   -- skipped, no separator emitted
      { glyph = 'B', url = 'u' },
    })
    assert.eq(out.text, 'A  B')
    assert.eq(out.width, 4)
  end)

  it('omits the link entry when a button has no url', function()
    local out = IconButton.compose({
      { glyph = 'X' },                         -- no url
      { glyph = 'Y', url = 'u' },
    })
    assert.eq(#out.links, 1)
    assert.eq(out.links[1].url, 'u')
  end)

  it('returns an empty width when no buttons survive', function()
    local out = IconButton.compose({ nil, { glyph = '' } })
    assert.eq(out.text, '')
    assert.eq(out.width, 0)
    assert.eq(#out.links, 0)
  end)
end)
