local M = {}

-- Reduce a parsed omnibar ref into canonical {org, repo, item} parts.
local function canonicalize(ref)
  ref = ref or {}
  local org, repo, item

  if ref.stage == 'org' then
    org = ref.token
  elseif ref.stage == 'repo' then
    org  = ref.org
    repo = ref.token
  elseif ref.stage == 'item' then
    org  = ref.org
    repo = ref.repo
    item = ref.query
  end

  if org  == '' then org  = nil end
  if repo == '' then repo = nil end
  if item == '' then item = nil end
  return org, repo, item
end

-- Dispatch an omnibar selection. For complete refs that resolve to a
-- specific issue/PR number, open a View. Other shapes (org-only, repo-only,
-- non-numeric items) fall through to a log line until a downstream feature
-- claims them.
function M.select(app, ref)
  local log = app:log()
  local org, repo, item = canonicalize(ref)
  local item_num = item and tonumber(item)

  if org and repo and item_num then
    local View = require('octopunk.view')
    View.open(app, { org = org, repo = repo, number = item_num })
    return
  end

  if org and repo and item then
    log:info('omnibar selected %s/%s "%s" (no numeric ref; not opening)',
      org, repo, item)
  elseif org and repo then
    log:info('omnibar selected %s/%s', org, repo)
  elseif org then
    log:info('omnibar selected org=%s', org)
  else
    log:warn('omnibar selected nothing')
  end
end

M._canonicalize = canonicalize
return M
