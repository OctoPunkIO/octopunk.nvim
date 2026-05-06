-- Opt-in debug log. Enabled by passing `debug = '/path/to/log'` (or `true`,
-- which uses /tmp/octopunk-debug.log) to require('octopunk').setup. When
-- enabled, the module:
--
-- - opens a fresh log file and writes a session header
-- - wraps the buffer-modifying nvim_api calls so any third-party plugin
--   trying to modify one of our tracked buffers gets logged with a Lua
--   traceback identifying the caller
-- - records BufEnter / BufWinEnter / WinEnter / CursorMoved / TextChanged
--   events fired on our buffers, with timestamps
--
-- The intent is to make E21-style "Cannot make changes" reports easy to
-- diagnose without pasting one-off lua snippets.
local M = {}

local _file       = nil
local _enabled    = false
local _patched    = false
local _our_bufs   = {}      -- buf -> kind ('conv' / 'tree' / etc.)

local function timestamp()
  local now = vim.uv.now()
  local ms = math.floor(now % 1000)
  return os.date('!%H:%M:%S.') .. string.format('%03d', ms)
end

local function w(msg)
  if not _file then return end
  _file:write('[' .. timestamp() .. '] ' .. msg .. '\n')
  _file:flush()
end

local function is_tracked(buf)
  if buf == 0 then buf = vim.api.nvim_get_current_buf() end
  return _our_bufs[buf] ~= nil
end

local function patch_api()
  if _patched then return end
  _patched = true

  local orig_lines = vim.api.nvim_buf_set_lines
  vim.api.nvim_buf_set_lines = function(buf, s, e, strict, lines, ...)
    if is_tracked(buf) then
      w(string.format('SET_LINES buf=%d range=%d..%d nlines=%d  trace:\n%s',
        buf, s, e, lines and #lines or 0, debug.traceback('', 2)))
    end
    return orig_lines(buf, s, e, strict, lines, ...)
  end

  local orig_text = vim.api.nvim_buf_set_text
  vim.api.nvim_buf_set_text = function(buf, ...)
    if is_tracked(buf) then
      w(string.format('SET_TEXT buf=%d  trace:\n%s', buf, debug.traceback('', 2)))
    end
    return orig_text(buf, ...)
  end
end

function M.enable(path)
  if _enabled then return _file end
  _enabled = true
  if path == true or path == nil or path == '' then
    path = '/tmp/octopunk-debug.log'
  end
  _file = io.open(path, 'w')
  if not _file then
    _enabled = false
    error('octopunk.debug: cannot open ' .. tostring(path))
  end
  w('=== octopunk debug session ===  pid=' .. tostring(vim.fn.getpid()))
  patch_api()
  return path
end

function M.is_enabled() return _enabled end

function M.note(msg)
  if _enabled then w('NOTE: ' .. tostring(msg)) end
end

-- Track a buffer: any later API write to it gets logged with a traceback,
-- and the listed events firing on it are recorded.
function M.track(buf, kind)
  if not _enabled then return end
  _our_bufs[buf] = kind or 'tracked'
  w(string.format('TRACK buf=%d kind=%s', buf, _our_bufs[buf]))

  local group = vim.api.nvim_create_augroup(
    'OctopunkDebug_' .. buf, { clear = true })
  local events = {
    'BufEnter', 'BufLeave', 'BufWinEnter', 'BufWinLeave',
    'WinEnter', 'WinLeave',
    'TextChanged', 'TextChangedI',
    'CursorMoved', 'CursorMovedI',
    'OptionSet',
  }
  for _, ev in ipairs(events) do
    vim.api.nvim_create_autocmd(ev, {
      group   = group,
      buffer  = buf,
      callback = function(args)
        w(string.format('EVENT %-15s buf=%d cur_buf=%d cur_win=%d match=%s',
          ev, buf,
          vim.api.nvim_get_current_buf(),
          vim.api.nvim_get_current_win(),
          tostring(args.match or '')))
      end,
    })
  end
  vim.api.nvim_create_autocmd('BufWipeout', {
    group   = group,
    buffer  = buf,
    callback = function()
      w('WIPE buf=' .. buf)
      _our_bufs[buf] = nil
    end,
  })
end

return M
