local assert = require('helpers.assert')
local log_sink = require('helpers.log_sink')
local stub = require('helpers.stub')
local App = require('octopunk.app')

local function build_app(extra)
  local sink = log_sink.new()
  local opts = vim.tbl_deep_extend('force', { log = { sink = sink:fn() } }, extra or {})
  local app = App.new(opts)
  return app, sink
end

local function gh_missing(name)
  if name == 'gh' then return 0 end
  return 1
end

describe('octopunk.app App', function()
  local started_apps

  before_each(function()
    started_apps = {}
  end)

  after_each(function()
    for _, app in ipairs(started_apps) do
      pcall(function() app:keymap():clear() end)
    end
  end)

  local function track(app)
    table.insert(started_apps, app)
    return app
  end

  it('constructs without side effects', function()
    local app, sink = build_app()
    assert.truthy(app:config())
    assert.truthy(app:log())
    assert.truthy(app:keymap())
    assert.eq(#sink.entries, 0, 'new() must not log')
  end)

  it('is_usable() is false before start()', function()
    local app = build_app()
    assert.falsy(app:is_usable())
  end)

  it('is_usable() is true after a clean start (gh present)', function()
    local app = build_app()
    track(app):start()
    assert.truthy(app:is_usable())
  end)

  it('start surfaces ERROR when gh missing', function()
    stub.with(vim.fn, 'executable', gh_missing, function()
      local app, sink = build_app()
      track(app):start()
      assert.truthy(sink:has(vim.log.levels.ERROR, "'gh' CLI not found"))
    end)
  end)

  it('is_usable() is false when gh is missing', function()
    stub.with(vim.fn, 'executable', gh_missing, function()
      local app = build_app()
      track(app):start()
      assert.falsy(app:is_usable())
    end)
  end)

  it('start registers the omnibar_open keymap action', function()
    local app = build_app()
    track(app):start()
    assert.truthy(app:keymap()._actions.omnibar_open,
      'omnibar_open should be registered after start()')
    assert.eq(app:keymap()._actions.omnibar_open.default_lhs,
      '<Plug>(OctopunkOmnibarOpen)')
  end)

  it('omnibar() lazily constructs and reuses an instance', function()
    local app = build_app()
    track(app):start()
    local a = app:omnibar()
    local b = app:omnibar()
    assert.truthy(a)
    assert.eq(a, b)
  end)
end)
