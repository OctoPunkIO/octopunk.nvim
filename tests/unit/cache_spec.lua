local assert = require('helpers.assert')
local Cache = require('octopunk.omnibar.cache')

local function clock()
  local t = { now = 1000 }
  function t.fn() return t.now end
  function t.advance(by) t.now = t.now + by end
  return t
end

describe('octopunk.omnibar.cache', function()
  it('returns nil for missing key', function()
    local c = Cache.new()
    assert.eq(c:get('nope'), nil)
  end)

  it('returns the set value before TTL expires', function()
    local clk = clock()
    local c = Cache.new({ now = clk.fn })
    c:set('k', 'v', 60)
    assert.eq(c:get('k'), 'v')
    clk.advance(30)
    assert.eq(c:get('k'), 'v')
  end)

  it('returns nil after TTL elapses', function()
    local clk = clock()
    local c = Cache.new({ now = clk.fn })
    c:set('k', 'v', 60)
    clk.advance(61)
    assert.eq(c:get('k'), nil)
  end)

  it('uses default_ttl when set has no explicit ttl', function()
    local clk = clock()
    local c = Cache.new({ default_ttl = 10, now = clk.fn })
    c:set('k', 'v')
    clk.advance(11)
    assert.eq(c:get('k'), nil)
  end)

  it('invalidate drops a single entry', function()
    local c = Cache.new()
    c:set('k', 'v')
    c:invalidate('k')
    assert.eq(c:get('k'), nil)
  end)

  it('clear drops all entries', function()
    local c = Cache.new()
    c:set('a', 1)
    c:set('b', 2)
    c:clear()
    assert.eq(c:get('a'), nil)
    assert.eq(c:get('b'), nil)
  end)

  it('preserves table values by reference', function()
    local c = Cache.new()
    local list = { 'x', 'y' }
    c:set('k', list)
    assert.eq(c:get('k'), list)
  end)
end)
