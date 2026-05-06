-- Monkey-patch a table field for the duration of body, restoring on exit.
-- Restores even if body raises, so a failing assertion cannot leak a stub
-- into following tests.
local M = {}

function M.with(tbl, key, value, body)
  local saved = tbl[key]
  tbl[key] = value
  local ok, err = pcall(body)
  tbl[key] = saved
  if not ok then
    error(err, 0)
  end
end

return M
