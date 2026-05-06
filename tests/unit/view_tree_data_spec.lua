local assert   = require('helpers.assert')
local TreeData = require('octopunk.view.tree_data')

local function find_section(nodes, label)
  for _, n in ipairs(nodes) do
    if n.label == label then return n end
  end
  return nil
end

local function child_labels(node)
  local out = {}
  for _, c in ipairs(node.children or {}) do
    table.insert(out, c.label)
  end
  return out
end

describe('octopunk.view.tree_data build', function()
  it('returns a single loading node when data is nil', function()
    local nodes = TreeData.build(nil)
    assert.eq(#nodes, 1)
    assert.contains(nodes[1].label, 'loading')
  end)

  it('emits the v1 sections in order for a PR', function()
    local nodes = TreeData.build({
      kind = 'pr', state = 'open', is_draft = false,
      number = 1, title = 't', author = 'lou',
      head_ref = 'feat', base_ref = 'main',
      labels = { { name = 'bug' } },
      assignees = { 'lou' },
      requested_reviewers = { 'alice' },
      mergeable = true,
      comments = { { author = 'bob' } },
    })
    local labels = {}
    for _, n in ipairs(nodes) do table.insert(labels, n.label) end
    assert.eq(labels, {
      'Status', 'Branches', 'Labels', 'Assignees', 'Reviewers', 'Participants', 'Events', 'Checks',
    })
  end)

  it('omits Branches, Reviewers, and Checks for issues', function()
    local nodes = TreeData.build({
      kind = 'issue', state = 'open', number = 1, title = 't', author = 'lou',
      labels = {}, assignees = {}, comments = {},
    })
    assert.eq(find_section(nodes, 'Branches'),  nil)
    assert.eq(find_section(nodes, 'Reviewers'), nil)
    assert.eq(find_section(nodes, 'Checks'),    nil)
    assert.truthy(find_section(nodes, 'Status'))
    assert.truthy(find_section(nodes, 'Participants'))
    assert.truthy(find_section(nodes, 'Events'))
  end)

  it('Checks section mixes workflow runs and legacy status contexts', function()
    local nodes = TreeData.build({
      kind = 'pr', state = 'open',
      labels = {}, assignees = {}, comments = {},
      head_ref = 'feat', base_ref = 'main',
      checks = {
        -- Actions workflow runs.
        { kind = 'workflow', name = 'ci-build', status = 'COMPLETED',
          conclusion = 'SUCCESS', url = 'https://x/1' },
        { kind = 'workflow', name = 'tests',    status = 'COMPLETED',
          conclusion = 'FAILURE', url = 'https://x/2' },
        -- Legacy commit statuses.
        { kind = 'status', name = 'codecov/project',  state = 'SUCCESS', url = 'https://cc/1' },
        { kind = 'status', name = 'codecov/patch',    state = 'PENDING', url = 'https://cc/2' },
      },
    })
    local sec = find_section(nodes, 'Checks')
    assert.truthy(sec)
    assert.eq(#sec.children, 4)
    for _, c in ipairs(sec.children) do
      assert.truthy(c.url)
      assert.truthy(c.hl_ranges and c.hl_ranges[1])
      assert.eq(c.hl_ranges[1].start, 0)
    end
  end)

  it('Checks section renders (none) when checks is missing or empty', function()
    local nodes = TreeData.build({
      kind = 'pr', state = 'open',
      labels = {}, assignees = {}, comments = {},
      head_ref = 'feat', base_ref = 'main',
    })
    local sec = find_section(nodes, 'Checks')
    assert.truthy(sec)
    assert.eq(#sec.children, 1)
    assert.contains(sec.children[1].label, '(none)')
  end)

  it('Mergeable appears only for OPEN PRs', function()
    local open_pr = TreeData.build({
      kind = 'pr', state = 'open', mergeable = false,
      labels = {}, assignees = {}, comments = {},
      head_ref = 'a', base_ref = 'b',
    })
    local merged_pr = TreeData.build({
      kind = 'pr', state = 'merged', mergeable = nil,
      labels = {}, assignees = {}, comments = {},
      head_ref = 'a', base_ref = 'b',
    })
    local issue = TreeData.build({
      kind = 'issue', state = 'open',
      labels = {}, assignees = {}, comments = {},
    })
    assert.eq(#find_section(open_pr,   'Status').children, 2)
    assert.contains(find_section(open_pr, 'Status').children[2].label, 'Mergeable')
    assert.eq(#find_section(merged_pr, 'Status').children, 1)
    assert.eq(#find_section(issue,     'Status').children, 1)
  end)

  it('Comments section lists synthesized opened + each event', function()
    local nodes = TreeData.build({
      kind = 'pr', state = 'open',
      author = 'lou', body = 'desc', created_at = '2026-05-06T13:00:00Z',
      labels = {}, assignees = {},
      events = {
        { kind = 'comment', author = 'alice', created_at = '2026-05-06T14:00:00Z', body = '' },
        { kind = 'review',  author = 'bob',   state = 'APPROVED',
          created_at = '2026-05-06T15:00:00Z', body = 'lgtm' },
      },
    })
    local cs = find_section(nodes, 'Events')
    assert.eq(#cs.children, 3, 'opened + 2 events')
    assert.contains(cs.children[1].label, '@lou')
    assert.contains(cs.children[1].label, 'opened')
    assert.contains(cs.children[2].label, '@alice')
    assert.contains(cs.children[3].label, '@bob')
    assert.contains(cs.children[3].label, 'review: approved')
  end)

  it('Event rows carry an icon-prefix hl_range colored by review state', function()
    local nodes = TreeData.build({
      kind = 'pr', state = 'open',
      author = 'lou', body = 'desc', created_at = '2026-05-06T13:00:00Z',
      labels = {}, assignees = {},
      events = {
        { kind = 'review', author = 'a', state = 'APPROVED',
          created_at = '2026-05-06T14:00:00Z', body = '' },
        { kind = 'review', author = 'b', state = 'CHANGES_REQUESTED',
          created_at = '2026-05-06T15:00:00Z', body = '' },
        { kind = 'review', author = 'c', state = 'COMMENTED',
          created_at = '2026-05-06T16:00:00Z', body = 'note' },
        { kind = 'comment', author = 'd', created_at = '2026-05-06T17:00:00Z', body = '' },
      },
    })
    local cs = find_section(nodes, 'Events')
    -- Children [2..5]: the four events in order (child 1 is the
    -- synthesized "opened" leaf for the PR description).
    local function first_hl(node)
      local r = (node.hl_ranges or {})[1]
      return r and r.hl or nil
    end
    assert.eq(first_hl(cs.children[2]), 'OctopunkReviewApproved')
    assert.eq(first_hl(cs.children[3]), 'OctopunkReviewChanges')
    assert.eq(first_hl(cs.children[4]), 'OctopunkReviewNeutral')
    -- Plain comments don't get a colored prefix.
    assert.eq(first_hl(cs.children[5]), nil)
  end)

  it('Reviewers section shows each reviewer with their state', function()
    local nodes = TreeData.build({
      kind = 'pr', state = 'open',
      labels = {}, assignees = {},
      head_ref = 'a', base_ref = 'b',
      reviewers = {
        { login = 'alice', state = 'CHANGES_REQUESTED' },
        { login = 'bob',   state = 'REQUESTED' },
        { login = 'carol', state = 'APPROVED' },
        { login = 'dave',  state = 'COMMENTED' },
      },
    })
    local r = find_section(nodes, 'Reviewers')
    assert.eq(#r.children, 4)
    -- Order is deterministic (set by sources.normalize) but the test
    -- input is already sorted by priority so children mirror that.
    -- Each label is `<icon>  @<login>` — icon column 0 for alignment;
    -- the state word was dropped (not column-alignable across logins).
    assert.contains(r.children[1].label, '@alice')
    assert.contains(r.children[1].label, '✗')
    assert.contains(r.children[2].label, '@bob')
    assert.contains(r.children[2].label, '○')
    assert.contains(r.children[3].label, '@carol')
    assert.contains(r.children[3].label, '✓')
    assert.contains(r.children[4].label, '@dave')
    assert.contains(r.children[4].label, '◯')
  end)

  it('Reviewers section falls back to requested_reviewers when reviewers absent', function()
    local nodes = TreeData.build({
      kind = 'pr', state = 'open',
      labels = {}, assignees = {},
      head_ref = 'a', base_ref = 'b',
      requested_reviewers = { 'eve' },
    })
    local r = find_section(nodes, 'Reviewers')
    assert.eq(#r.children, 1)
    assert.contains(r.children[1].label, '@eve')
  end)

  it('shows (none) when a section has no items', function()
    local nodes = TreeData.build({
      kind = 'issue', state = 'open',
      labels = {}, assignees = {}, comments = {},
    })
    assert.eq(child_labels(find_section(nodes, 'Labels')),    { '(none)' })
    assert.eq(child_labels(find_section(nodes, 'Assignees')), { '(none)' })
  end)

  it('participants are unique authors across description and comments', function()
    local nodes = TreeData.build({
      kind = 'issue', state = 'open',
      author = 'lou',
      labels = {}, assignees = {},
      comments = {
        { author = 'alice' },
        { author = 'lou'   },  -- duplicate; should be dropped
        { author = 'bob'   },
      },
    })
    assert.eq(child_labels(find_section(nodes, 'Participants')),
      { '@lou', '@alice', '@bob' })
  end)
end)
