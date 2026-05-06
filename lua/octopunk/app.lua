local Config = require('octopunk.config')
local Logger = require('octopunk.log')
local Keymap = require('octopunk.keymap')

local App = {}
App.__index = App

function App.new(opts)
  local self = setmetatable({}, App)
  self._config  = Config.merge(opts)
  self._log     = Logger.new(self._config.log)
  self._keymap  = Keymap.new(self._config.keymaps)
  -- Flipped to true at the end of a successful start(); features must gate on this.
  self._usable  = false
  self._omnibar = nil
  return self
end

function App:_check_dependencies()
  local ok = true
  if vim.fn.executable('gh') ~= 1 then
    self._log:error("'gh' CLI not found on $PATH; octopunk requires it")
    ok = false
  end
  return ok
end

function App:_register_default_actions()
  local app = self
  self._keymap:define('omnibar_open', {
    mode        = 'n',
    default_lhs = '<Plug>(OctopunkOmnibarOpen)',
    rhs         = function()
      if not app:is_usable() then
        app._log:warn('omnibar: app not usable (missing gh?); aborting')
        return
      end
      app:omnibar():open()
    end,
    desc        = 'octopunk: open omnibar search',
  })
end

function App:start()
  local deps_ok = self:_check_dependencies()
  require('octopunk.icons').set_mode(self._config.icons)
  if self._config.debug then
    local path = require('octopunk.debug').enable(self._config.debug)
    self._log:info('octopunk debug log: %s', path)
  end
  self:_register_default_actions()
  self._keymap:apply()
  self._usable = deps_ok
end

function App:omnibar()
  if not self._omnibar then
    local Omnibar = require('octopunk.omnibar')
    self._omnibar = Omnibar.new(self)
  end
  return self._omnibar
end

-- Returns the authenticated GitHub user's login, cached after the first
-- call. Synchronous because callers (the comment editor's "@viewer"
-- header) need it inline; the call is fast (<200ms).
function App:user_login()
  if self._user_login ~= nil then return self._user_login end
  local r = vim.system({ 'gh', 'api', 'user', '--jq', '.login' },
    { text = true }):wait()
  if r.code == 0 then
    self._user_login = vim.trim(r.stdout or '')
  else
    self._user_login = false
  end
  return self._user_login or nil
end

function App:config()    return self._config end
function App:log()       return self._log    end
function App:keymap()    return self._keymap end
function App:is_usable() return self._usable end

return App
