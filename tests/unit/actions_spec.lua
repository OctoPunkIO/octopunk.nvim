local assert   = require('helpers.assert')
local log_sink = require('helpers.log_sink')
local Logger   = require('octopunk.log')
local Actions  = require('octopunk.actions')
local View     = require('octopunk.view')

local function fake_app()
  local sink = log_sink.new()
  local log  = Logger.new({ sink = sink:fn() })
  return {
    log = function() return log end,
  }, sink
end

describe('octopunk.actions select', function()
  before_each(function() View._reset() end)

  it('dispatches item with numeric query to View.open', function()
    local app, _ = fake_app()
    Actions.select(app, { stage = 'item', org = 'cilium', repo = 'cilium', query = '4234' })
    assert.eq(View._registry():size(), 1)
    -- Clean up the tab the open created
    local v = View._registry():get({ org = 'cilium', repo = 'cilium', number = 4234 })
    if v then v:close() end
  end)

  it('logs (does not open) when item query is non-numeric', function()
    local app, sink = fake_app()
    Actions.select(app, { stage = 'item', org = 'cilium', repo = 'cilium', query = 'rtinfo' })
    assert.eq(View._registry():size(), 0)
    assert.truthy(sink:has(vim.log.levels.INFO, 'no numeric ref'))
  end)

  it('logs org/repo when only those are present', function()
    local app, sink = fake_app()
    Actions.select(app, { stage = 'repo', org = 'cilium', token = 'cilium' })
    assert.truthy(sink:has(vim.log.levels.INFO, 'cilium/cilium'))
  end)

  it('logs org-only when only org token is present', function()
    local app, sink = fake_app()
    Actions.select(app, { stage = 'org', token = 'cilium' })
    assert.truthy(sink:has(vim.log.levels.INFO, 'org=cilium'))
  end)

  it('warns when nothing was typed', function()
    local app, sink = fake_app()
    Actions.select(app, { stage = 'org', token = '' })
    assert.truthy(sink:has(vim.log.levels.WARN, 'selected nothing'))
  end)
end)
