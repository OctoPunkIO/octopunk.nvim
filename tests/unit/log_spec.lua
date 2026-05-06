local assert = require('helpers.assert')
local log_sink = require('helpers.log_sink')
local Logger = require('octopunk.log')

local function with_sink(opts)
  opts = opts or {}
  local sink = log_sink.new()
  opts.sink = sink:fn()
  return Logger.new(opts), sink
end

describe('octopunk.log Logger', function()
  it('routes all levels through sink when sink is set', function()
    local log, sink = with_sink()
    log:trace('t')
    log:debug('d')
    log:info('i')
    log:warn('w')
    log:error('e')
    assert.eq(#sink.entries, 5)
    assert.eq(sink.entries[1].level, vim.log.levels.TRACE)
    assert.eq(sink.entries[3].level, vim.log.levels.INFO)
    assert.eq(sink.entries[5].level, vim.log.levels.ERROR)
  end)

  it('formats messages with string.format style args', function()
    local log, sink = with_sink()
    log:info('hello %s %d', 'world', 42)
    assert.eq(sink.entries[1].msg, 'hello world 42')
  end)

  it('does not crash on bad format strings', function()
    local log, sink = with_sink()
    log:info('bad %d', 'not-a-number')
    assert.eq(#sink.entries, 1)
    assert.contains(sink.entries[1].msg, 'log fmt error')
  end)

  it('passes through verbatim message when no varargs', function()
    local log, sink = with_sink()
    log:info('100% literal: %d')
    assert.eq(sink.entries[1].msg, '100% literal: %d')
  end)

  it('writes to file path when no sink and file_level allows', function()
    local tmp = vim.fn.tempname()
    local log = Logger.new({
      file_path    = tmp,
      file_level   = vim.log.levels.INFO,
      notify_level = vim.log.levels.OFF,
    })
    log:info('one')
    log:warn('two')
    log:debug('three')
    local f = io.open(tmp, 'r')
    assert.truthy(f, 'log file should exist')
    local body = f:read('*a')
    f:close()
    assert.contains(body, '[INFO] one')
    assert.contains(body, '[WARN] two')
    assert.eq(body:find('three'), nil, 'DEBUG below threshold should not appear')
    os.remove(tmp)
  end)

  it('disables file output after persistent open failure', function()
    local log = Logger.new({
      file_path    = '/proc/this/path/cannot/exist/octopunk.log',
      notify_level = vim.log.levels.OFF,
    })
    log:error('first failure triggers disable')
    log:error('second call must be a no-op, not error')
    assert.truthy(log._file_disabled)
  end)
end)
