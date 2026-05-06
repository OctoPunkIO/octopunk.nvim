local Registry = {}
Registry.__index = Registry

local M = {}

local function key_of(ref)
  return string.format('%s/%s#%d', ref.org or '?', ref.repo or '?', ref.number or 0)
end

function M.new()
  return setmetatable({ _entries = {} }, Registry)
end

function Registry:get(ref)
  return self._entries[key_of(ref)]
end

function Registry:set(ref, view)
  self._entries[key_of(ref)] = view
end

function Registry:remove(ref)
  self._entries[key_of(ref)] = nil
end

function Registry:size()
  local n = 0
  for _ in pairs(self._entries) do n = n + 1 end
  return n
end

function Registry:keys()
  local out = {}
  for k in pairs(self._entries) do table.insert(out, k) end
  table.sort(out)
  return out
end

M._key_of = key_of
return M
