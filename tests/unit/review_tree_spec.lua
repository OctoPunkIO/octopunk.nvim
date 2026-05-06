local assert = require('helpers.assert')
local Icons  = require('octopunk.icons')
local RT     = require('octopunk.view.review_tree')

local function file_entry(path, added, removed, binary)
  return { path = path, added = added or 0, removed = removed or 0, binary = binary or false }
end

describe('octopunk.view.review_tree', function()
  before_each(function()
    Icons._reset()
    Icons.set_mode(false)  -- text fallback so labels are deterministic
  end)

  it('emits Commits and Changed Files sections', function()
    local nodes = RT.build({
      commits = {
        { sha = 'aaa', short = 'aaa1234', subject = 'first' },
        { sha = 'bbb', short = 'bbb5678', subject = 'second' },
      },
      files = { file_entry('src/a.lua', 1, 0), file_entry('src/b.lua', 1, 0) },
    })
    assert.eq(#nodes, 2)
    assert.eq(nodes[1].label, 'Commits')
    assert.eq(#nodes[1].children, 2)
    assert.eq(nodes[2].label, 'Changed Files')
    -- Files are a hierarchy: the section has one directory child
    -- 'src/' which contains the two files.
    assert.eq(#nodes[2].children, 1)
    assert.eq(nodes[2].children[1].label, 'src/')
    assert.eq(#nodes[2].children[1].children, 2)
    assert.eq(nodes[2].children[1].children[1].data.path, 'src/a.lua')
    assert.eq(nodes[2].children[1].children[2].data.path, 'src/b.lua')
  end)

  it('marks the selected commit', function()
    local nodes = RT.build({
      commits = {
        { sha = 'aaa', short = 'aaa', subject = 'a' },
        { sha = 'bbb', short = 'bbb', subject = 'b' },
      },
      files = {},
      selected_sha = 'bbb',
    })
    -- In selected mode every commit row gets a circle: `●` on the
    -- selected/checked-out one, `○` on the rest.
    assert.eq(nodes[1].children[1].label:sub(1, 3), '○')
    assert.eq(nodes[1].children[2].label:sub(1, 3), '●')
  end)

  it('shows an empty circle on every row when no commit is selected', function()
    local nodes = RT.build({
      commits = {
        { sha = 'aaa', short = 'aaa', subject = 'a' },
        { sha = 'bbb', short = 'bbb', subject = 'b' },
      },
      files = {},
    })
    -- All-commits mode (selected_sha == nil): every row carries `○`
    -- so the marker column stays a stable gutter; no row is filled.
    for _, child in ipairs(nodes[1].children) do
      assert.eq(child.label:sub(1, 3), '○')
    end
  end)

  it('renames Changed Files to "(commit)" when a commit is selected', function()
    local nodes = RT.build({
      commits      = { { sha = 'aaa', short = 'aaa', subject = 'a' } },
      files        = { file_entry('x', 1, 0) },
      selected_sha = 'aaa',
    })
    assert.eq(nodes[2].label, 'Changed Files (commit)')
  end)

  it('shows (none) / (no files) when sections are empty', function()
    local nodes = RT.build({})
    assert.eq(nodes[1].children[1].label, '(none)')
    assert.eq(nodes[2].children[1].label, '(no files)')
  end)

  it('appends a thread count to files that have threads', function()
    local nodes = RT.build({
      commits = {},
      files   = { file_entry('a.lua', 1, 0), file_entry('b.lua', 1, 0) },
      thread_counts = { ['a.lua'] = { active = 3, resolved = 0 } },
    })
    -- a.lua carries the comment glyph + count; b.lua does not. We
    -- can't just look for digits — both labels carry +1 from numstat.
    local comment_glyph = Icons.get('comment')
    assert.eq(nodes[2].children[1].label:find('3',           1, true) ~= nil, true)
    assert.eq(nodes[2].children[1].label:find(comment_glyph, 1, true) ~= nil, true)
    assert.eq(nodes[2].children[2].label:find(comment_glyph, 1, true) == nil, true)
  end)

  it('shows mixed active/resolved counts', function()
    local nodes = RT.build({
      commits = {},
      files   = { file_entry('a.lua', 1, 0) },
      thread_counts = { ['a.lua'] = { active = 2, resolved = 3 } },
    })
    local label = nodes[2].children[1].label
    assert.eq(label:find('2',          1, true) ~= nil, true)
    assert.eq(label:find('3 resolved', 1, true) ~= nil, true)
  end)

  it('shows "all N resolved" when no active threads remain', function()
    local nodes = RT.build({
      commits = {},
      files   = { file_entry('a.lua', 1, 0) },
      thread_counts = { ['a.lua'] = { active = 0, resolved = 4 } },
    })
    local label = nodes[2].children[1].label
    assert.eq(label:find('all 4 resolved', 1, true) ~= nil, true)
  end)

  describe('per-file diff stats', function()
    it('appends +A -R from numstat with diff hl groups', function()
      local nodes = RT.build({
        commits = {},
        files   = { file_entry('a.lua', 12, 4) },
      })
      local node = nodes[2].children[1]
      assert.eq(node.label:find('+12', 1, true) ~= nil, true)
      assert.eq(node.label:find('-4',  1, true) ~= nil, true)
      local function has_hl(n, hl)
        for _, r in ipairs(n.hl_ranges or {}) do
          if r.hl == hl then return true end
        end
        return false
      end
      assert.eq(has_hl(node, 'OctopunkDiffAdd'), true)
      assert.eq(has_hl(node, 'OctopunkDiffDel'), true)
    end)

    it('renders binary files as `bin` instead of +0 -0', function()
      local nodes = RT.build({
        commits = {},
        files   = { file_entry('pic.png', 0, 0, true) },
      })
      local label = nodes[2].children[1].label
      assert.eq(label:find('bin', 1, true) ~= nil, true)
      assert.eq(label:find('+0',  1, true) == nil, true)
    end)

    it('omits +A -R when both are 0 and not binary (renamed files etc.)', function()
      local nodes = RT.build({
        commits = {},
        files   = { file_entry('a.lua', 0, 0) },
      })
      local label = nodes[2].children[1].label
      assert.eq(label:find('+0', 1, true) == nil, true)
      assert.eq(label:find('-0', 1, true) == nil, true)
    end)
  end)

  describe('count_threads', function()
    it('separates resolved from active', function()
      local counts = RT.count_threads({
        { path = 'a', is_resolved = false },
        { path = 'a', is_resolved = true  },
        { path = 'a', is_resolved = false },
        { path = 'b', is_resolved = true  },
      })
      assert.eq(counts['a'].active,   2)
      assert.eq(counts['a'].resolved, 1)
      assert.eq(counts['b'].active,   0)
      assert.eq(counts['b'].resolved, 1)
    end)
  end)

  describe('file trie', function()
    it('groups files under their shared directory', function()
      local nodes = RT.build({
        commits = {},
        files   = { file_entry('pkg/a.go', 1, 0), file_entry('pkg/b.go', 1, 0) },
      })
      local files = nodes[2].children
      assert.eq(#files, 1)
      assert.eq(files[1].label, 'pkg/')
      assert.eq(files[1].data.kind, 'directory')
      assert.eq(#files[1].children, 2)
    end)

    it('rolls up single-child directory chains', function()
      local nodes = RT.build({
        commits = {},
        files   = {
          file_entry('pkg/api/v2/types.go',    1, 0),
          file_entry('pkg/api/v2/handlers.go', 1, 0),
        },
      })
      local files = nodes[2].children
      assert.eq(#files, 1)
      assert.eq(files[1].label, 'pkg/api/v2/')
      assert.eq(#files[1].children, 2)
    end)

    it('rolls up a directory whose only child is a file', function()
      local nodes = RT.build({
        commits = {},
        files   = { file_entry('pkg/lonely.go', 1, 0) },
      })
      local files = nodes[2].children
      assert.eq(#files, 1)
      assert.contains(files[1].label, 'pkg/lonely.go')
      assert.eq(files[1].data.kind, 'file')
      assert.eq(files[1].data.path, 'pkg/lonely.go')
    end)

    it('rolls up multi-level chains terminating in a single file', function()
      local nodes = RT.build({
        commits = {},
        files   = { file_entry('pkg/api/v2/types.go', 1, 0) },
      })
      local files = nodes[2].children
      assert.eq(#files, 1)
      assert.contains(files[1].label, 'pkg/api/v2/types.go')
      assert.eq(files[1].data.path, 'pkg/api/v2/types.go')
    end)

    it('still keeps siblings separated when one is a single-file dir', function()
      local nodes = RT.build({
        commits = {},
        files   = {
          file_entry('pkg/endpoint/endpoint.go', 1, 0),
          file_entry('pkg/foo/a.go',             1, 0),
          file_entry('pkg/foo/b.go',             1, 0),
        },
      })
      local files = nodes[2].children
      assert.eq(#files, 1)
      assert.eq(files[1].label, 'pkg/')
      assert.eq(#files[1].children, 2)
      assert.contains(files[1].children[1].label, 'endpoint/endpoint.go')
      assert.eq(files[1].children[1].data.kind, 'file')
      assert.eq(files[1].children[2].label, 'foo/')
      assert.eq(files[1].children[2].data.kind, 'directory')
    end)

    it('stops rollup when a directory has multiple children', function()
      local nodes = RT.build({
        commits = {},
        files   = {
          file_entry('a/b/c/x.go', 1, 0),
          file_entry('a/b/d/y.go', 1, 0),
        },
      })
      local files = nodes[2].children
      assert.eq(#files, 1)
      assert.eq(files[1].label, 'a/b/')
      assert.eq(#files[1].children, 2)
      assert.contains(files[1].children[1].label, 'c/x.go')
      assert.contains(files[1].children[2].label, 'd/y.go')
    end)

    it('directories sort before files within the same parent', function()
      local nodes = RT.build({
        commits = {},
        files   = {
          file_entry('README.md', 1, 0),
          file_entry('pkg/x.go',  1, 0),
          file_entry('pkg/y.go',  1, 0),
        },
      })
      local files = nodes[2].children
      assert.eq(files[1].label, 'pkg/')
      assert.eq(files[1].data.kind, 'directory')
      assert.eq(files[2].data.kind, 'file')
      assert.eq(files[2].data.path, 'README.md')
    end)
  end)
end)
