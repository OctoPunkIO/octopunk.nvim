local assert = require('helpers.assert')
local Emoji  = require('octopunk.emoji')

describe('octopunk.emoji', function()
  it('replaces a simple shortcode', function()
    assert.eq(Emoji.substitute('lgtm :rocket:'), 'lgtm 🚀')
  end)

  it('replaces multiple shortcodes in one line', function()
    assert.eq(Emoji.substitute(':+1: :tada:'), '👍 🎉')
  end)

  it('passes through unknown shortcodes verbatim', function()
    assert.eq(Emoji.substitute('hello :nosuch_emoji:'), 'hello :nosuch_emoji:')
  end)

  it('does not touch text without shortcodes', function()
    assert.eq(Emoji.substitute('plain prose'), 'plain prose')
  end)

  it('handles facepalm-style real-world reaction', function()
    assert.eq(Emoji.substitute(':facepalm:'), '🤦')
  end)

  it('supports +/- and digits in shortcodes', function()
    assert.eq(Emoji.substitute(':-1:'), '👎')
    assert.eq(Emoji.substitute(':100:'), '💯')
  end)

  it('case-insensitive fallback', function()
    -- GitHub shortcodes are lowercase, but the user might paste
    -- mixed case. We try the literal name first, then lowercased.
    assert.eq(Emoji.substitute(':ROCKET:'), '🚀')
  end)

  it('returns empty / nil inputs unchanged', function()
    assert.eq(Emoji.substitute(''), '')
    assert.eq(Emoji.substitute(nil), nil)
  end)
end)
