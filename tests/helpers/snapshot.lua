local M = {}

local function fixture_path(name)
  local root = _G.octopunk_plugin_root or vim.fn.getcwd()
  return root .. '/tests/snapshot/fixtures/' .. name
end

local function read_lines(path)
  local f = io.open(path, 'r')
  if not f then return nil end
  local out = {}
  for line in f:lines() do
    table.insert(out, line)
  end
  f:close()
  return out
end

local function write_lines(path, lines)
  local f, err = io.open(path, 'w')
  if not f then
    error('snapshot: cannot write fixture ' .. path .. ': ' .. tostring(err), 0)
  end
  for _, line in ipairs(lines) do
    f:write(line)
    f:write('\n')
  end
  f:close()
end

local function diff(actual, expected)
  local n = math.max(#actual, #expected)
  for i = 1, n do
    if actual[i] ~= expected[i] then
      return string.format(
        'first diff at line %d:\n  actual:   %s\n  expected: %s',
        i,
        actual[i] == nil and '<missing>' or string.format('%q', actual[i]),
        expected[i] == nil and '<missing>' or string.format('%q', expected[i])
      )
    end
  end
  return nil
end

function M.assert_lines(actual_lines, fixture_name)
  local path = fixture_path(fixture_name)
  local expected = read_lines(path)
  local update = vim.env.UPDATE_SNAPSHOTS == '1'
  if expected == nil then
    if update then
      write_lines(path, actual_lines)
      return
    end
    error(string.format('snapshot fixture missing: %s\n  rerun with UPDATE_SNAPSHOTS=1 to create it', path), 0)
  end
  local d = diff(actual_lines, expected)
  if d == nil then return end
  if update then
    write_lines(path, actual_lines)
    return
  end
  error('snapshot mismatch (' .. fixture_name .. ')\n  ' .. d .. '\n  rerun with UPDATE_SNAPSHOTS=1 to accept', 0)
end

function M.assert_buffer(buf, fixture_name)
  local lines = vim.api.nvim_buf_get_lines(buf, 0, -1, false)
  M.assert_lines(lines, fixture_name)
end

return M
