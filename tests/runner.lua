-- Lightweight describe/it/before_each/after_each runner.
-- Kept in-tree so the plugin drops into runtimepath with no plenary or
-- busted dependency. Extend this rather than swapping in a third-party runner.
local M = {}

local state = {
  groups       = {},
  current      = nil,
  before_each  = nil,
  after_each   = nil,
}

local function reset_file_hooks()
  state.before_each = nil
  state.after_each  = nil
end

local function describe(name, body)
  local prev = state.current
  local group = { name = name, tests = {}, parent = prev,
                  before_each = state.before_each, after_each = state.after_each }
  if prev then
    table.insert(prev.tests, { kind = 'group', group = group })
  else
    table.insert(state.groups, group)
  end
  state.current = group
  local ok, err = pcall(body)
  state.current = prev
  if not ok then
    error('describe(' .. tostring(name) .. ') raised during registration: ' .. tostring(err), 0)
  end
end

local function it(name, body)
  if not state.current then
    error("'it' called outside any 'describe' block: " .. tostring(name), 0)
  end
  table.insert(state.current.tests, {
    kind        = 'test',
    name        = name,
    body        = body,
    before_each = state.before_each,
    after_each  = state.after_each,
  })
end

local function before_each(fn) state.before_each = fn end
local function after_each(fn)  state.after_each  = fn end

local function discover(roots)
  local files = {}
  for _, root in ipairs(roots) do
    local glob = vim.fn.globpath(root, '**/*_spec.lua', false, true)
    for _, f in ipairs(glob) do
      table.insert(files, f)
    end
  end
  table.sort(files)
  return files
end

local function collect_hooks(node, kind)
  local hooks = {}
  local n = node
  while n do
    if n[kind] then
      table.insert(hooks, 1, n[kind])
    end
    n = n.parent
  end
  return hooks
end

local function full_name(group, leaf_name)
  local parts = {}
  local n = group
  while n do
    table.insert(parts, 1, n.name)
    n = n.parent
  end
  table.insert(parts, leaf_name)
  return table.concat(parts, ' > ')
end

local function run_test(group, t, results)
  local name = full_name(group, t.name)
  local before = collect_hooks(group, 'before_each')
  local after  = collect_hooks(t,     'after_each')
  for _, h in ipairs(before) do
    local ok, err = pcall(h)
    if not ok then
      table.insert(results.failures, { name = name, err = 'before_each: ' .. tostring(err) })
      return
    end
  end
  if t.before_each and t.before_each ~= group.before_each then
    pcall(t.before_each)
  end
  local ok, err = pcall(t.body)
  for _, h in ipairs(after) do
    pcall(h)
  end
  if ok then
    results.passed = results.passed + 1
    io.write('  ok  ' .. name .. '\n')
  else
    results.failed = results.failed + 1
    table.insert(results.failures, { name = name, err = tostring(err) })
    io.write('FAIL  ' .. name .. '\n        ' .. tostring(err):gsub('\n', '\n        ') .. '\n')
  end
end

local function run_group(group, results)
  for _, child in ipairs(group.tests) do
    if child.kind == 'group' then
      run_group(child.group, results)
    else
      run_test(group, child, results)
    end
  end
end

function M.run(opts)
  opts = opts or {}
  local plugin_root = _G.octopunk_plugin_root or vim.fn.getcwd()
  local roots = opts.roots or { plugin_root .. '/tests' }

  _G.describe    = describe
  _G.it          = it
  _G.before_each = before_each
  _G.after_each  = after_each

  local files = discover(roots)
  if #files == 0 then
    io.write('no spec files found under: ' .. table.concat(roots, ', ') .. '\n')
    vim.cmd('cquit 1')
    return
  end

  for _, f in ipairs(files) do
    state.groups = {}
    state.current = nil
    reset_file_hooks()
    local chunk, lerr = loadfile(f)
    if not chunk then
      io.write('FAIL  load ' .. f .. ': ' .. tostring(lerr) .. '\n')
      vim.cmd('cquit 1')
      return
    end
    io.write('# ' .. f:gsub('^' .. vim.pesc(plugin_root) .. '/', '') .. '\n')
    local ok, err = pcall(chunk)
    if not ok then
      io.write('FAIL  load ' .. f .. ': ' .. tostring(err) .. '\n')
      vim.cmd('cquit 1')
      return
    end
    local results = { passed = 0, failed = 0, failures = {} }
    for _, group in ipairs(state.groups) do
      run_group(group, results)
    end
    if results.failed > 0 then
      io.write(string.format('%d passed, %d failed in %s\n',
        results.passed, results.failed, f))
      vim.cmd('cquit 1')
      return
    end
  end

  io.write('all specs passed\n')
  vim.cmd('qa!')
end

return M
