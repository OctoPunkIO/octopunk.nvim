local assert = require('helpers.assert')

local function fresh()
  for k in pairs(package.loaded) do
    if k == 'octopunk' or k:match('^octopunk%.') then
      package.loaded[k] = nil
    end
  end
  return require('octopunk')
end

describe('octopunk init', function()
  it('is_setup() is false before setup', function()
    local M = fresh()
    assert.falsy(M.is_setup())
  end)

  it('get() raises before setup', function()
    local M = fresh()
    assert.error_matches(function() M.get() end, 'setup%(%) not called')
  end)

  it('setup() returns the instance and get() returns the same instance', function()
    local M = fresh()
    local a = M.setup({ log = { notify_level = vim.log.levels.OFF, file_level = vim.log.levels.OFF } })
    local b = M.get()
    assert.eq(a, b)
    assert.truthy(M.is_setup())
  end)

  it('double setup returns existing instance and warns once', function()
    local M = fresh()
    local warn_calls = 0
    local sink = function(_l, msg)
      if tostring(msg):find('setup%(%) already called') then
        warn_calls = warn_calls + 1
      end
    end
    local a = M.setup({ log = { sink = sink } })
    local b = M.setup({ log = { sink = sink } })
    assert.eq(a, b)
    assert.eq(warn_calls, 1, 'second setup should warn exactly once')
  end)
end)
