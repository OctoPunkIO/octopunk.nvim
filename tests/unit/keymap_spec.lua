local assert = require('helpers.assert')
local Keymap = require('octopunk.keymap')

local function find_map(mode, lhs)
  for _, m in ipairs(vim.api.nvim_get_keymap(mode)) do
    if m.lhs == lhs then return m end
  end
  return nil
end

describe('octopunk.keymap Keymap', function()
  it('rejects bad inputs to define', function()
    local km = Keymap.new()
    assert.error_matches(function() km:define('', { default_lhs = 'a', rhs = function() end }) end, 'non%-empty')
    assert.error_matches(function() km:define('x', nil) end, 'spec must be a table')
    assert.error_matches(function() km:define('x', { default_lhs = 'a' }) end, 'rhs')
    assert.error_matches(function() km:define('x', { rhs = function() end }) end, 'default_lhs')
  end)

  it('apply with empty registry is a no-op', function()
    local km = Keymap.new()
    km:apply()
    assert.eq(km._applied, {})
  end)

  it('applies default_lhs when no override', function()
    local km = Keymap.new()
    local hits = 0
    km:define('ping', {
      mode = 'n',
      default_lhs = '<Plug>(OctoPunkTestPing)',
      rhs = function() hits = hits + 1 end,
    })
    km:apply()
    assert.truthy(find_map('n', '<Plug>(OctoPunkTestPing)'))
    assert.eq(km._applied.ping.lhs, '<Plug>(OctoPunkTestPing)')
    km:clear()
    assert.falsy(find_map('n', '<Plug>(OctoPunkTestPing)'))
  end)

  it('user override replaces default_lhs', function()
    local km = Keymap.new({ ping = '<Plug>(OctoPunkTestOverride)' })
    km:define('ping', {
      mode = 'n',
      default_lhs = '<Plug>(OctoPunkTestPingDefault)',
      rhs = function() end,
    })
    km:apply()
    assert.truthy(find_map('n', '<Plug>(OctoPunkTestOverride)'))
    assert.falsy(find_map('n', '<Plug>(OctoPunkTestPingDefault)'))
    km:clear()
  end)

  it('false override disables the action', function()
    local km = Keymap.new({ ping = false })
    km:define('ping', {
      mode = 'n',
      default_lhs = '<Plug>(OctoPunkTestDisabled)',
      rhs = function() end,
    })
    km:apply()
    assert.falsy(find_map('n', '<Plug>(OctoPunkTestDisabled)'))
    assert.eq(km._applied.ping, nil)
  end)

  it('attaches desc and silent by default', function()
    local km = Keymap.new()
    km:define('ping', {
      mode = 'n',
      default_lhs = '<Plug>(OctoPunkTestDesc)',
      rhs = function() end,
      desc = 'octopunk: test ping',
    })
    km:apply()
    local m = find_map('n', '<Plug>(OctoPunkTestDesc)')
    assert.truthy(m)
    assert.eq(m.desc, 'octopunk: test ping')
    assert.eq(m.silent, 1)
    km:clear()
  end)
end)
