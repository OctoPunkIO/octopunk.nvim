local assert   = require('helpers.assert')
local log_sink = require('helpers.log_sink')
local Logger   = require('octopunk.log')
local Review   = require('octopunk.review')

local function fake_app()
  local sink = log_sink.new()
  local log  = Logger.new({ sink = sink:fn() })
  return { log = function() return log end }, sink
end

describe('octopunk.review parse_github_url', function()
  local p = Review._parse_github_url

  it('parses ssh remote with .git suffix', function()
    assert.eq(p('git@github.com:cilium/cilium.git'),
      { owner = 'cilium', repo = 'cilium' })
  end)

  it('parses ssh remote without .git suffix', function()
    assert.eq(p('git@github.com:ldelossa/cilium'),
      { owner = 'ldelossa', repo = 'cilium' })
  end)

  it('parses https remote with .git suffix', function()
    assert.eq(p('https://github.com/isovalent/cilium.git'),
      { owner = 'isovalent', repo = 'cilium' })
  end)

  it('parses https remote without .git suffix', function()
    assert.eq(p('https://github.com/cilium/cilium'),
      { owner = 'cilium', repo = 'cilium' })
  end)

  it('returns nil for non-github URLs', function()
    assert.eq(p('https://gitlab.com/foo/bar'), nil)
    assert.eq(p(''), nil)
    assert.eq(p(nil), nil)
  end)
end)

describe('octopunk.review state', function()
  before_each(function() Review._reset() end)

  it('is_active false by default', function()
    assert.falsy(Review.is_active())
  end)

  it('flips on _set_active and back off after _reset', function()
    Review._set_active({ ref = { org = 'a', repo = 'b', number = 1 }, prior_branch = 'main', cwd = '/' })
    assert.truthy(Review.is_active())
    Review._reset()
    assert.falsy(Review.is_active())
  end)
end)

describe('octopunk.review enter pre-flight', function()
  before_each(function() Review._reset() end)

  it('errors when current buffer has no octopunk_view_ref', function()
    local app, sink = fake_app()
    -- Use a fresh scratch buffer with no buffer var.
    local buf = vim.api.nvim_create_buf(false, true)
    vim.api.nvim_set_current_buf(buf)
    Review.enter(app)
    assert.truthy(sink:has(vim.log.levels.ERROR, 'PR view buffer'))
    vim.api.nvim_buf_delete(buf, { force = true })
  end)

  it('errors when an active session already exists', function()
    local app, sink = fake_app()
    Review._set_active({
      ref = { org = 'cilium', repo = 'cilium', number = 99 },
      prior_branch = 'main',
      cwd = '/tmp',
    })
    -- Buffer with valid ref so we get past the buffer check.
    local buf = vim.api.nvim_create_buf(false, true)
    vim.api.nvim_buf_set_var(buf, 'octopunk_view_ref',
      { org = 'cilium', repo = 'cilium', number = 100 })
    vim.api.nvim_set_current_buf(buf)
    Review.enter(app)
    assert.truthy(sink:has(vim.log.levels.ERROR, 'already in review'))
    vim.api.nvim_buf_delete(buf, { force = true })
  end)
end)

describe('octopunk.review exit', function()
  before_each(function() Review._reset() end)

  it('errors when no active session', function()
    local app, sink = fake_app()
    Review.exit(app)
    assert.truthy(sink:has(vim.log.levels.ERROR, 'no active review'))
  end)

  it('errors when cwd has changed since entry', function()
    local app, sink = fake_app()
    Review._set_active({
      ref = { org = 'a', repo = 'b', number = 1 },
      prior_branch = 'main',
      cwd = '/some/other/path/that/is/not/cwd',
    })
    Review.exit(app)
    assert.truthy(sink:has(vim.log.levels.ERROR, 'cd back first'))
  end)
end)
