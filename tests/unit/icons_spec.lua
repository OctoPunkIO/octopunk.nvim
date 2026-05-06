local assert = require('helpers.assert')
local Icons  = require('octopunk.icons')

local function detector(yes)
  return function() return yes end
end

describe('octopunk.icons use_icons', function()
  it('returns true when mode == true', function()
    assert.eq(Icons.use_icons(true, detector(false)), true)
  end)

  it('returns false when mode == false', function()
    assert.eq(Icons.use_icons(false, detector(true)), false)
  end)

  it('delegates to detector when mode is auto/nil', function()
    assert.eq(Icons.use_icons('auto', detector(true)),  true)
    assert.eq(Icons.use_icons('auto', detector(false)), false)
    assert.eq(Icons.use_icons(nil,    detector(true)),  true)
  end)
end)

describe('octopunk.icons get', function()
  before_each(function() Icons._reset() end)

  it('returns the fallback when set_mode(false)', function()
    Icons.set_mode(false)
    assert.eq(Icons.get('pr'),  'PR')
    assert.eq(Icons.get('org'), 'ORG')
  end)

  it('returns a glyph (3-byte UTF-8) when set_mode(true)', function()
    Icons.set_mode(true)
    assert.eq(#Icons.get('pr'),  3, 'expected 3-byte glyph for pr')
    assert.eq(#Icons.get('org'), 3, 'expected 3-byte glyph for org')
  end)

  it('returns the literal name for unknown keys', function()
    Icons.set_mode(false)
    assert.eq(Icons.get('not_a_real_icon'), 'not_a_real_icon')
  end)

  it('catalog covers the names used by view tree sections', function()
    Icons.set_mode(false)
    for _, k in ipairs({
      'status', 'branches', 'labels', 'assignees',
      'reviewers', 'participants',
      'state.open', 'state.closed', 'state.merged', 'state.draft',
      'mergeable.yes', 'mergeable.no', 'mergeable.unknown',
      'arrow_right', 'arrow_left',
    }) do
      local v = Icons.get(k)
      assert.truthy(v ~= k, 'missing catalog entry for ' .. k)
    end
  end)
end)
