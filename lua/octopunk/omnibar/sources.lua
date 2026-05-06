local M = {}

local function decode_json(stdout)
  if not stdout or stdout == '' then return {} end
  local ok, parsed = pcall(vim.json.decode, stdout)
  if not ok then return nil end
  return parsed
end

local function run_gh(args, callback)
  local cmd = { 'gh' }
  for _, a in ipairs(args) do table.insert(cmd, a) end
  vim.system(cmd, { text = true }, function(out)
    vim.schedule(function()
      if out.code ~= 0 then
        callback(nil, out.stderr ~= '' and out.stderr or ('gh exited ' .. tostring(out.code)))
        return
      end
      callback(out.stdout, nil)
    end)
  end)
end

function M.fetch_orgs(callback)
  run_gh({ 'api', 'user/orgs', '--jq', '[.[].login]' }, function(stdout, err)
    if err then callback(nil, err); return end
    local list = decode_json(stdout)
    if not list then callback(nil, 'parse error'); return end
    callback(list)
  end)
end

-- Search GitHub for orgs matching `token` via /search/users with type:org.
-- Used for discovery beyond the user's own membership.
function M.search_orgs(token, callback)
  if not token or token == '' then
    callback({})
    return
  end
  -- GitHub's search endpoint takes `q` as a URL query param. Encoding spaces
  -- as `+` is sufficient for the `token type:org` shape we send; org names do
  -- not contain reserved URL chars.
  local q = (token .. ' type:org'):gsub(' ', '+')
  run_gh(
    { 'api', 'search/users?q=' .. q, '--jq', '[.items[].login]' },
    function(stdout, err)
      if err then callback(nil, err); return end
      local list = decode_json(stdout)
      if not list then callback(nil, 'parse error'); return end
      callback(list)
    end
  )
end

function M.fetch_user_login(callback)
  run_gh({ 'api', 'user', '--jq', '.login' }, function(stdout, err)
    if err then callback(nil, err); return end
    callback(vim.trim(stdout or ''))
  end)
end

-- Try the org-repos endpoint first; on failure, fall back to user-repos.
-- Caller does not need to know which path returned.
function M.fetch_repos(org, callback)
  run_gh(
    { 'api', 'orgs/' .. org .. '/repos?per_page=100', '--jq', '[.[].name]' },
    function(stdout, err)
      if not err then
        local list = decode_json(stdout)
        if list then callback(list); return end
      end
      run_gh(
        { 'api', 'users/' .. org .. '/repos?per_page=100', '--jq', '[.[].name]' },
        function(stdout2, err2)
          if err2 then callback(nil, err2); return end
          local list = decode_json(stdout2)
          if not list then callback(nil, 'parse error'); return end
          callback(list)
        end
      )
    end
  )
end

function M.fetch_items(org, repo, query, callback)
  -- Hit /search/issues directly. This endpoint searches both issues and PRs
  -- (PRs are issues in GitHub's API). Going through `gh search issues` has
  -- two problems: it splits PRs out into a separate subcommand, and it
  -- re-parses the positional query in a way that mangles `repo:X/Y term`.
  local q = string.format('repo:%s/%s', org, repo)
  if query and query ~= '' then
    q = q .. ' ' .. query
  end
  local encoded = q:gsub(' ', '+')
  -- jq projection captures everything the suggestion list renders without
  -- a follow-up enrichment call: state ('open'/'closed'), isMerged
  -- (PR-only, derived from .pull_request.merged_at), isDraft (PR-only).
  run_gh(
    { 'api', 'search/issues?q=' .. encoded .. '&per_page=30',
      '--jq', '[.items[] | {' ..
        'number, title, state, ' ..
        'isPullRequest: (.pull_request != null), ' ..
        'isMerged: (.pull_request.merged_at != null), ' ..
        'isDraft: (.draft // false)' ..
      '}]' },
    function(stdout, err)
      if err then callback(nil, err); return end
      local list = decode_json(stdout)
      if not list then callback(nil, 'parse error'); return end
      callback(list)
    end
  )
end

return M
