-- Review-mode tree node builder. Two top-level sections:
--   Commits        — one node per commit on the PR, oldest-first.
--   Changed Files  — files in the union (when no commit selected) or
--                    only the files touched by the selected commit.
--
-- Filter rules (from desktop's PullRequestPage.svelte):
--   * `selected_sha == nil`  -> show all PR files (union over commits)
--   * `selected_sha == sha`  -> show only that commit's files
--
-- Per-file diff stats (`+A -R`, colored via OctopunkDiffAdd / Del) are
-- carried inline on each leaf so the user gets a sense of churn at a
-- glance. The file list is whatever the caller passed in, so it
-- changes with the commit selection — the stats are on the leaves
-- regardless.
--
-- Threads are counted per-file: a file's leaf shows the count of
-- threads anchored to it. In per-commit view, only threads that anchor
-- successfully against the commit's diff are counted (outdated threads
-- vanish for that commit). The caller passes `thread_counts` as a
-- precomputed map { [path] = count }.
local Icons = require('octopunk.icons')

local M = {}

-- Counts threads per file. Each entry is { active, resolved } so the
-- file label can show "active threads" prominently and resolved as a
-- muted secondary count. Callers needing anchoring (per-commit view)
-- should filter `threads` first.
function M.count_threads(threads, _viewing_sha)
  local counts = {}
  for _, t in ipairs(threads or {}) do
    if t.path then
      local c = counts[t.path] or { active = 0, resolved = 0 }
      if t.is_resolved then
        c.resolved = c.resolved + 1
      else
        c.active = c.active + 1
      end
      counts[t.path] = c
    end
  end
  return counts
end

-- Circle markers communicate which commit (if any) is currently in
-- focus. Every row carries a circle so the column reads as a stable
-- gutter:
--   * selected_sha == nil   -> ○ on every row (viewing all commits;
--                              no commit is highlighted)
--   * selected_sha == sha   -> ● on the matching row, ○ on the rest
local function commit_node(c, selected_sha)
  local marker = (selected_sha and c.sha == selected_sha) and '● ' or '○ '
  return {
    label    = string.format('%s%s  %s', marker, c.short or '???????', c.subject or ''),
    icon     = nil,
    data     = { kind = 'commit', sha = c.sha, subject = c.subject, body = c.body, author = c.author, date = c.date },
    children = nil,
    url      = 'octopunk-tree://commit',
  }
end

-- ----- File trie + rollup -----------------------------------------
-- Build a directory trie out of a flat list of file entries (each
-- carrying its numstat), then render to tree-component nodes.
-- Single-child chains collapse the same way they did before:
--   * dir-with-one-dir-child  -> stack the names into one row
--                                (`pkg/api/v2/`)
--   * dir-with-one-file-child -> directory + file collapse into one
--                                row (`endpoint/endpoint.go`)
-- The collapse stops as soon as a node has more than one child, so
-- meaningful directory boundaries stay visible.

local function build_trie(files)
  local root = { children = {}, n_children = 0 }
  for _, f in ipairs(files or {}) do
    local node = root
    for part in f.path:gmatch('[^/]+') do
      if not node.children[part] then
        node.children[part] = { children = {}, n_children = 0 }
        node.n_children = node.n_children + 1
      end
      node = node.children[part]
    end
    node.is_file = true
    node.path    = f.path
    node.added   = f.added   or 0
    node.removed = f.removed or 0
    node.binary  = f.binary  or false
  end
  return root
end

-- Build a file leaf: `<name>  +A -R  <comment-glyph> <count>`. The
-- diff-stat segments emit hl_ranges so the +A is colored as an
-- addition and -R as a deletion via the OctopunkDiffAdd/Del groups.
-- Binary files render `bin` instead of `+0 -0`.
local function file_leaf(display_name, file_node, thread_count)
  local parts     = { display_name }
  local hl_ranges = {}
  local pos       = #display_name

  if file_node.binary then
    local s = '  bin'
    table.insert(parts, s)
    pos = pos + #s
  elseif file_node.added > 0 or file_node.removed > 0 then
    local sep = '  '
    table.insert(parts, sep)
    pos = pos + #sep

    local add_str = '+' .. file_node.added
    table.insert(parts, add_str)
    table.insert(hl_ranges,
      { start = pos, ['end'] = pos + #add_str, hl = 'OctopunkDiffAdd' })
    pos = pos + #add_str

    table.insert(parts, ' ')
    pos = pos + 1

    local rem_str = '-' .. file_node.removed
    table.insert(parts, rem_str)
    table.insert(hl_ranges,
      { start = pos, ['end'] = pos + #rem_str, hl = 'OctopunkDiffDel' })
    pos = pos + #rem_str
  end

  if thread_count and (thread_count.active > 0 or thread_count.resolved > 0) then
    table.insert(parts, ' ')
    table.insert(parts, Icons.get('comment'))
    if thread_count.active > 0 then
      table.insert(parts, ' ' .. tostring(thread_count.active))
    end
    if thread_count.resolved > 0 then
      if thread_count.active > 0 then
        table.insert(parts, string.format(' (%d resolved)', thread_count.resolved))
      else
        table.insert(parts, string.format(' all %d resolved', thread_count.resolved))
      end
    end
  end

  return {
    label     = table.concat(parts),
    hl_ranges = hl_ranges,
    icon      = nil,
    data      = { kind = 'file', path = file_node.path },
    url       = 'octopunk-tree://file',
  }
end

local function render_trie_node(name, node, counts)
  if node.is_file then
    return file_leaf(name, node, counts and counts[node.path])
  end

  -- Directory. Walk the single-child chain.
  local rolled = name
  local cur = node
  while cur.n_children == 1 do
    local only_name, only_node = next(cur.children)
    if only_node.is_file then
      return file_leaf(rolled .. '/' .. only_name, only_node,
        counts and counts[only_node.path])
    end
    rolled = rolled .. '/' .. only_name
    cur = only_node
  end

  local kids = {}
  for k, v in pairs(cur.children) do
    table.insert(kids, { name = k, node = v })
  end
  table.sort(kids, function(a, b)
    local a_is_dir = not a.node.is_file
    local b_is_dir = not b.node.is_file
    if a_is_dir ~= b_is_dir then return a_is_dir end
    return a.name < b.name
  end)

  local children = {}
  for _, kv in ipairs(kids) do
    table.insert(children, render_trie_node(kv.name, kv.node, counts))
  end
  return {
    label    = rolled .. '/',
    icon     = 'folder',
    data     = { kind = 'directory' },
    children = children,
  }
end

-- Build the review tree.
--   args.commits        list of { sha, short, subject, body, author, date }
--   args.files          list of { path, added, removed, binary } (already
--                          filtered for current view)
--   args.selected_sha   nil | sha (commit currently selected; nil = all commits)
--   args.thread_counts  { [path] = count } for the current view
function M.build(args)
  args = args or {}

  local commits_children = {}
  for _, c in ipairs(args.commits or {}) do
    table.insert(commits_children, commit_node(c, args.selected_sha))
  end
  if #commits_children == 0 then
    table.insert(commits_children, { label = '(none)', data = { kind = 'placeholder' } })
  end

  local files_children = {}
  local counts = args.thread_counts or {}
  if #(args.files or {}) > 0 then
    local trie = build_trie(args.files)
    local kids = {}
    for k, v in pairs(trie.children) do
      table.insert(kids, { name = k, node = v })
    end
    table.sort(kids, function(a, b)
      local a_is_dir = not a.node.is_file
      local b_is_dir = not b.node.is_file
      if a_is_dir ~= b_is_dir then return a_is_dir end
      return a.name < b.name
    end)
    for _, kv in ipairs(kids) do
      table.insert(files_children, render_trie_node(kv.name, kv.node, counts))
    end
  else
    table.insert(files_children, { label = '(no files)', data = { kind = 'placeholder' } })
  end

  return {
    {
      label = 'Commits',
      icon  = 'commits',
      data  = { kind = 'section', name = 'commits' },
      children = commits_children,
    },
    {
      label = args.selected_sha and 'Changed Files (commit)' or 'Changed Files',
      icon  = 'files',
      data  = { kind = 'section', name = 'files' },
      children = files_children,
    },
  }
end

return M
