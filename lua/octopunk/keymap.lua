local Keymap = {}
Keymap.__index = Keymap

function Keymap.new(overrides)
  local self = setmetatable({}, Keymap)
  self._actions   = {}
  self._overrides = overrides or {}
  self._applied   = {}
  return self
end

function Keymap:define(name, spec)
  assert(type(name) == 'string' and name ~= '', 'keymap name must be a non-empty string')
  assert(type(spec) == 'table', 'keymap spec must be a table')
  assert(type(spec.rhs) == 'function', 'keymap rhs must be a function')
  assert(type(spec.default_lhs) == 'string', 'keymap default_lhs must be a string')
  self._actions[name] = {
    mode        = spec.mode or 'n',
    default_lhs = spec.default_lhs,
    rhs         = spec.rhs,
    desc        = spec.desc or ('octopunk: ' .. name),
    opts        = spec.opts,
  }
end

function Keymap:_resolve_lhs(name, action)
  local override = self._overrides[name]
  if override == false then
    return nil
  end
  if type(override) == 'string' and override ~= '' then
    return override
  end
  return action.default_lhs
end

function Keymap:apply()
  for name, action in pairs(self._actions) do
    local lhs = self:_resolve_lhs(name, action)
    if lhs then
      local opts = vim.tbl_extend('keep', action.opts or {}, {
        desc   = action.desc,
        silent = true,
      })
      vim.keymap.set(action.mode, lhs, action.rhs, opts)
      self._applied[name] = { mode = action.mode, lhs = lhs }
    end
  end
end

function Keymap:clear()
  for name, applied in pairs(self._applied) do
    pcall(vim.keymap.del, applied.mode, applied.lhs)
    self._applied[name] = nil
  end
end

return Keymap
