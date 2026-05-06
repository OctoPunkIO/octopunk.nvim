local Cache = {}
Cache.__index = Cache

local M = {}

-- TTL cache. Inject `now` for testability; defaults to os.time.
function M.new(opts)
  opts = opts or {}
  return setmetatable({
    _entries     = {},
    _default_ttl = opts.default_ttl or 60,
    _now         = opts.now or os.time,
  }, Cache)
end

function Cache:get(key)
  local entry = self._entries[key]
  if not entry then return nil end
  if self._now() - entry.ts > entry.ttl then
    self._entries[key] = nil
    return nil
  end
  return entry.value
end

function Cache:set(key, value, ttl)
  self._entries[key] = {
    value = value,
    ts    = self._now(),
    ttl   = ttl or self._default_ttl,
  }
end

function Cache:invalidate(key)
  self._entries[key] = nil
end

function Cache:clear()
  self._entries = {}
end

return M
