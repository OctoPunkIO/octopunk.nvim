local M = {}

local function fmt_value(v)
  if type(v) == 'string' then
    return string.format('%q', v)
  end
  if type(v) == 'table' then
    return vim.inspect(v)
  end
  return tostring(v)
end

local function deep_eq(a, b)
  if a == b then return true end
  if type(a) ~= 'table' or type(b) ~= 'table' then return false end
  for k, v in pairs(a) do
    if not deep_eq(v, b[k]) then return false end
  end
  for k, _ in pairs(b) do
    if a[k] == nil then return false end
  end
  return true
end

function M.eq(actual, expected, msg)
  if not deep_eq(actual, expected) then
    error(string.format('%seq failed:\n  actual:   %s\n  expected: %s',
      msg and (msg .. ': ') or '', fmt_value(actual), fmt_value(expected)), 2)
  end
end

function M.neq(actual, expected, msg)
  if deep_eq(actual, expected) then
    error(string.format('%sneq failed: both sides equal %s',
      msg and (msg .. ': ') or '', fmt_value(actual)), 2)
  end
end

function M.truthy(v, msg)
  if not v then
    error(string.format('%sexpected truthy, got %s',
      msg and (msg .. ': ') or '', fmt_value(v)), 2)
  end
end

function M.falsy(v, msg)
  if v then
    error(string.format('%sexpected falsy, got %s',
      msg and (msg .. ': ') or '', fmt_value(v)), 2)
  end
end

function M.contains(haystack, needle, msg)
  if type(haystack) == 'string' then
    if not haystack:find(needle, 1, true) then
      error(string.format('%scontains failed:\n  haystack: %s\n  needle:   %s',
        msg and (msg .. ': ') or '', fmt_value(haystack), fmt_value(needle)), 2)
    end
    return
  end
  if type(haystack) == 'table' then
    for _, v in ipairs(haystack) do
      if deep_eq(v, needle) then return end
    end
    error(string.format('%scontains failed:\n  table:  %s\n  needle: %s',
      msg and (msg .. ': ') or '', fmt_value(haystack), fmt_value(needle)), 2)
  end
end

function M.error_matches(fn, pattern, msg)
  local ok, err = pcall(fn)
  if ok then
    error(string.format('%sexpected error matching %q, function returned cleanly',
      msg and (msg .. ': ') or '', pattern), 2)
  end
  if not tostring(err):find(pattern) then
    error(string.format('%serror did not match:\n  pattern: %s\n  got:     %s',
      msg and (msg .. ': ') or '', pattern, tostring(err)), 2)
  end
end

return M
