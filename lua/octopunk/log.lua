local Logger = {}
Logger.__index = Logger

local LEVEL_NAMES = {
  [vim.log.levels.TRACE] = 'TRACE',
  [vim.log.levels.DEBUG] = 'DEBUG',
  [vim.log.levels.INFO]  = 'INFO',
  [vim.log.levels.WARN]  = 'WARN',
  [vim.log.levels.ERROR] = 'ERROR',
}

function Logger.new(opts)
  local self = setmetatable({}, Logger)
  self._file_level    = opts.file_level   or vim.log.levels.INFO
  self._notify_level  = opts.notify_level or vim.log.levels.INFO
  self._file_path     = opts.file_path    or (vim.fn.stdpath('log') .. '/octopunk.log')
  self._notify_prefix = opts.notify_prefix or '[octopunk] '
  self._file_disabled = false
  -- When set, the sink receives every emission and the file/notify outputs are skipped.
  -- Used by tests to capture log output without side effects.
  self._sink          = opts.sink
  return self
end

local function fmt(message, ...)
  if select('#', ...) == 0 then
    return tostring(message)
  end
  local ok, formatted = pcall(string.format, message, ...)
  if not ok then
    return tostring(message) .. ' [log fmt error: ' .. tostring(formatted) .. ']'
  end
  return formatted
end

function Logger:_write_file(level, msg)
  if self._file_disabled or level < self._file_level then
    return
  end
  local file, err = io.open(self._file_path, 'a')
  if not file then
    self._file_disabled = true
    vim.schedule(function()
      vim.notify(
        self._notify_prefix .. 'log file unavailable: ' .. tostring(err),
        vim.log.levels.ERROR
      )
    end)
    return
  end
  -- UTC by design: greppable across machines and immune to DST. Do not localize.
  file:write(string.format('%s [%s] %s\n', os.date('!%Y-%m-%dT%H:%M:%SZ'), LEVEL_NAMES[level] or '?', msg))
  file:close()
end

function Logger:_notify(level, msg)
  if level < self._notify_level then
    return
  end
  local payload = self._notify_prefix .. msg
  if vim.in_fast_event() then
    vim.schedule(function() vim.notify(payload, level) end)
  else
    vim.notify(payload, level)
  end
end

function Logger:_emit(level, message, ...)
  local msg = fmt(message, ...)
  if self._sink then
    self._sink(level, msg)
    return
  end
  self:_write_file(level, msg)
  self:_notify(level, msg)
end

function Logger:trace(message, ...) self:_emit(vim.log.levels.TRACE, message, ...) end
function Logger:debug(message, ...) self:_emit(vim.log.levels.DEBUG, message, ...) end
function Logger:info(message, ...)  self:_emit(vim.log.levels.INFO,  message, ...) end
function Logger:warn(message, ...)  self:_emit(vim.log.levels.WARN,  message, ...) end
function Logger:error(message, ...) self:_emit(vim.log.levels.ERROR, message, ...) end

-- No-op today; reserved for a future async backend that holds a handle.
function Logger:close() end

return Logger
