local M = {}

-- Parse the input string into a structured search ref.
-- The grammar is `org [/ repo [ query]]`. The first '/' separates org from
-- repo; the first ' ' after that separates repo from query. Earlier separators
-- never participate in later stages, so a slash inside the query is literal.
function M.parse(input)
  local s = (input or ''):gsub('^%s+', '')

  local slash = s:find('/', 1, true)
  if not slash then
    return { stage = 'org', token = s }
  end

  local org = s:sub(1, slash - 1)
  local rest = s:sub(slash + 1)
  local space = rest:find(' ', 1, true)
  if not space then
    return { stage = 'repo', org = org, token = rest }
  end

  local repo = rest:sub(1, space - 1)
  local query = rest:sub(space + 1)
  return { stage = 'item', org = org, repo = repo, query = query, token = query }
end

-- Rank candidate strings against a token: exact > prefix > substring.
-- Empty token returns the candidates verbatim.
function M.filter(candidates, token)
  if not token or token == '' then
    local out = {}
    for _, c in ipairs(candidates) do table.insert(out, c) end
    return out
  end
  local lower = token:lower()
  local exact, prefix, sub = {}, {}, {}
  for _, c in ipairs(candidates) do
    local lc = c:lower()
    if lc == lower then
      table.insert(exact, c)
    elseif lc:sub(1, #lower) == lower then
      table.insert(prefix, c)
    elseif lc:find(lower, 1, true) then
      table.insert(sub, c)
    end
  end
  local out = {}
  for _, c in ipairs(exact)  do table.insert(out, c) end
  for _, c in ipairs(prefix) do table.insert(out, c) end
  for _, c in ipairs(sub)    do table.insert(out, c) end
  return out
end

return M
