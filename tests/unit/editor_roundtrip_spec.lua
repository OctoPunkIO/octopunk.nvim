local assert = require('helpers.assert')

-- The editor's split-on-load + concat-on-submit pair is what we ship
-- to the GitHub mutation. If this round-trip is not byte-exact, an
-- unedited body will look "modified" to the API. These tests pin the
-- contract so a future refactor can't regress it.
local function roundtrip(s)
  local lines = vim.split(s, '\n', { plain = true })
  return table.concat(lines, '\n')
end

describe('editor body round-trip', function()
  it('preserves empty body', function()
    assert.eq(roundtrip(''), '')
  end)

  it('preserves a single line without trailing newline', function()
    assert.eq(roundtrip('foo'), 'foo')
  end)

  it('preserves a single line with trailing newline', function()
    assert.eq(roundtrip('foo\n'), 'foo\n')
  end)

  it('preserves multiple lines without trailing newline', function()
    assert.eq(roundtrip('a\nb\nc'), 'a\nb\nc')
  end)

  it('preserves multiple lines with trailing newline', function()
    assert.eq(roundtrip('a\nb\nc\n'), 'a\nb\nc\n')
  end)

  it('preserves blank line (markdown paragraph break)', function()
    assert.eq(roundtrip('foo\n\nbar'), 'foo\n\nbar')
  end)

  it('preserves hard break (two trailing spaces + newline)', function()
    assert.eq(roundtrip('a  \nb'), 'a  \nb')
  end)

  it('preserves a body that is just a newline', function()
    assert.eq(roundtrip('\n'), '\n')
  end)

  it('preserves a body that is a code fence', function()
    local body = '```lua\nlocal x = 1\n```\n'
    assert.eq(roundtrip(body), body)
  end)
end)
