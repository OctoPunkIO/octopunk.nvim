local M = {}

local instance = nil

function M.setup(opts)
  if instance ~= nil then
    instance:log():warn('setup() already called; ignoring new opts')
    return instance
  end
  local App = require('octopunk.app')
  instance = App.new(opts)
  instance:start()
  return instance
end

function M.get()
  if instance == nil then
    error('octopunk: setup() not called', 2)
  end
  return instance
end

function M.is_setup()
  return instance ~= nil
end

return M
