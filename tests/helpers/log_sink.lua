local M = {}

local LEVEL_NAMES = {
  [vim.log.levels.TRACE] = 'TRACE',
  [vim.log.levels.DEBUG] = 'DEBUG',
  [vim.log.levels.INFO]  = 'INFO',
  [vim.log.levels.WARN]  = 'WARN',
  [vim.log.levels.ERROR] = 'ERROR',
}

local Sink = {}
Sink.__index = Sink

function M.new()
  return setmetatable({ entries = {} }, Sink)
end

function Sink:fn()
  return function(level, msg)
    table.insert(self.entries, { level = level, msg = msg })
  end
end

function Sink:lines()
  local out = {}
  for _, e in ipairs(self.entries) do
    table.insert(out, string.format('[%s] %s', LEVEL_NAMES[e.level] or '?', e.msg))
  end
  return out
end

function Sink:has(level, pattern)
  for _, e in ipairs(self.entries) do
    if e.level == level and tostring(e.msg):find(pattern) then
      return true
    end
  end
  return false
end

function Sink:count(level)
  local n = 0
  for _, e in ipairs(self.entries) do
    if e.level == level then n = n + 1 end
  end
  return n
end

function Sink:clear()
  self.entries = {}
end

return M
