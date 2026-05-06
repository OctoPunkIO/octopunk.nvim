local assert  = require('helpers.assert')
local Sources = require('octopunk.view.sources')

local function pr_response(overrides)
  local payload = {
    __typename = 'PullRequest',
    number = 7, title = 't', state = 'OPEN', isDraft = false,
    body = 'b', url = 'u', createdAt = '2026-05-06T13:00:00Z',
    author = { login = 'lou' },
    baseRefName = 'main', headRefName = 'feat',
    mergeable = 'MERGEABLE',
    labels    = { nodes = { { name = 'bug', color = 'fff' } } },
    assignees = { nodes = { { login = 'lou' } } },
    reviewRequests = { nodes = {
      { requestedReviewer = { login = 'alice' } },
    } },
    timelineItems = { nodes = {} },
  }
  for k, v in pairs(overrides or {}) do payload[k] = v end
  return { data = { repository = { issueOrPullRequest = payload } } }
end

local function issue_response(overrides)
  local payload = {
    __typename = 'Issue',
    number = 8, title = 't', state = 'CLOSED',
    body = 'b', url = 'u', createdAt = '2026-05-06T13:00:00Z',
    author    = { login = 'lou' },
    labels    = { nodes = {} },
    assignees = { nodes = {} },
    timelineItems = { nodes = {} },
  }
  for k, v in pairs(overrides or {}) do payload[k] = v end
  return { data = { repository = { issueOrPullRequest = payload } } }
end

describe('octopunk.view.sources normalize', function()
  it('returns error when GraphQL response shape is unexpected', function()
    local _, err = Sources._normalize({})
    assert.contains(err, 'unexpected')
  end)

  it('returns error when issueOrPullRequest is missing', function()
    local _, err = Sources._normalize({ data = { repository = {} } })
    assert.contains(err, 'neither')
  end)

  it('reads PR fields and labels off the GraphQL shape', function()
    local data = Sources._normalize(pr_response())
    assert.eq(data.kind, 'pr')
    assert.eq(data.state, 'open')
    assert.eq(data.head_ref, 'feat')
    assert.eq(data.base_ref, 'main')
    assert.eq(data.mergeable, true)
    assert.eq(data.labels[1].name, 'bug')
    assert.eq(data.assignees, { 'lou' })
    assert.eq(data.requested_reviewers, { 'alice' })
  end)

  it('reads issue fields when typename is Issue', function()
    local data = Sources._normalize(issue_response())
    assert.eq(data.kind, 'issue')
    assert.eq(data.state, 'closed')
    assert.eq(data.head_ref, nil)
  end)

  it('maps mergeable enum to tri-state bool', function()
    assert.eq(Sources._normalize(pr_response({ mergeable = 'MERGEABLE'   })).mergeable, true)
    assert.eq(Sources._normalize(pr_response({ mergeable = 'CONFLICTING' })).mergeable, false)
    assert.eq(Sources._normalize(pr_response({ mergeable = 'UNKNOWN'     })).mergeable, nil)
  end)
end)

describe('octopunk.view.sources normalize_events', function()
  it('returns empty list for empty input', function()
    assert.eq(Sources._normalize_events({}), {})
    assert.eq(Sources._normalize_events(nil), {})
  end)

  it('maps IssueComment to {kind=comment}', function()
    local events = Sources._normalize_events({
      { __typename = 'IssueComment',
        author = { login = 'alice' }, body = 'hi', createdAt = '2026-05-06T14:00:00Z' },
    })
    assert.eq(#events, 1)
    assert.eq(events[1].kind, 'comment')
    assert.eq(events[1].author, 'alice')
    assert.eq(events[1].body, 'hi')
  end)

  it('maps PullRequestReview to {kind=review} and carries the state', function()
    local events = Sources._normalize_events({
      { __typename = 'PullRequestReview',
        author = { login = 'bob' }, body = 'lgtm', state = 'APPROVED',
        createdAt = '2026-05-06T15:00:00Z' },
    })
    assert.eq(#events, 1)
    assert.eq(events[1].kind, 'review')
    assert.eq(events[1].state, 'APPROVED')
  end)

  it('skips empty COMMENTED reviews (inline-only submissions)', function()
    local events = Sources._normalize_events({
      { __typename = 'PullRequestReview',
        author = { login = 'bob' }, body = '', state = 'COMMENTED',
        createdAt = '2026-05-06T15:00:00Z' },
    })
    assert.eq(#events, 0)
  end)

  it('keeps non-empty COMMENTED reviews', function()
    local events = Sources._normalize_events({
      { __typename = 'PullRequestReview',
        author = { login = 'bob' }, body = 'a thought', state = 'COMMENTED',
        createdAt = '2026-05-06T15:00:00Z' },
    })
    assert.eq(#events, 1)
  end)

  it('sorts events by createdAt ascending', function()
    local events = Sources._normalize_events({
      { __typename = 'IssueComment',
        author = { login = 'b' }, body = 'second', createdAt = '2026-05-06T15:00:00Z' },
      { __typename = 'IssueComment',
        author = { login = 'a' }, body = 'first',  createdAt = '2026-05-06T14:00:00Z' },
    })
    assert.eq(events[1].body, 'first')
    assert.eq(events[2].body, 'second')
  end)
end)

describe('octopunk.view.sources reviewThreads', function()
  it('attaches threads to their parent review by id', function()
    local resp = pr_response({
      timelineItems = { nodes = {
        { __typename = 'PullRequestReview',
          id = 'R1', author = { login = 'rev' }, body = 'lgtm',
          state = 'APPROVED', createdAt = '2026-05-06T14:00:00Z',
          comments = { nodes = {} },
          viewerCanUpdate = false, viewerCanDelete = false },
        { __typename = 'PullRequestReview',
          id = 'R2', author = { login = 'oth' }, body = '',
          state = 'COMMENTED', createdAt = '2026-05-06T15:00:00Z',
          comments = { nodes = {} },
          viewerCanUpdate = false, viewerCanDelete = false },
      } },
      reviewThreads = { nodes = {
        { id = 'T1', isResolved = false, isOutdated = false,
          path = 'a.go', line = 10, startLine = nil,
          originalLine = 10, originalStartLine = nil, diffSide = 'RIGHT',
          comments = { nodes = {
            { id = 'C1a', author = { login = 'rev' }, body = 'nit',
              createdAt = '2026-05-06T14:01:00Z', diffHunk = '@@ -1 +1 @@\n+x',
              pullRequestReview = { id = 'R1' } },
            { id = 'C1b', author = { login = 'aut' }, body = 'fixed',
              createdAt = '2026-05-06T14:30:00Z', diffHunk = '@@ -1 +1 @@\n+x',
              pullRequestReview = { id = 'R1' } },
          } } },
        { id = 'T2', isResolved = true, isOutdated = false,
          path = 'b.go', line = 20, startLine = nil,
          originalLine = 20, originalStartLine = nil, diffSide = 'RIGHT',
          comments = { nodes = {
            { id = 'C2', author = { login = 'rev' }, body = 'done',
              createdAt = '2026-05-06T14:02:00Z', diffHunk = '@@ -1 +1 @@\n+y',
              pullRequestReview = { id = 'R1' } },
          } } },
      } },
    })
    local data = Sources._normalize(resp)
    -- R1 has both threads; R2 (COMMENTED, no body, no threads) is
    -- filtered out by normalize_events because it would render
    -- as zero-signal noise.
    local r1
    for _, e in ipairs(data.events) do
      if e.id == 'R1' then r1 = e end
    end
    assert.eq(#r1.threads, 2)
    -- Thread comments are normalized into review_comment cards.
    local first = r1.threads[1]
    assert.eq(first.path, 'a.go')
    assert.eq(#first.comments, 2)
    assert.eq(first.comments[1].kind, 'review_comment')
    assert.eq(first.comments[1].author, 'rev')
    assert.eq(first.comments[1].parent.thread_id, 'T1')
    assert.eq(first.comments[1].parent.review_id, 'R1')
    -- Resolved thread is flagged.
    local resolved
    for _, t in ipairs(r1.threads) do
      if t.id == 'T2' then resolved = t end
    end
    assert.eq(resolved.is_resolved, true)
  end)

  it('all_cards interleaves review_comments after their parent review', function()
    local resp = pr_response({
      timelineItems = { nodes = {
        { __typename = 'PullRequestReview',
          id = 'R1', author = { login = 'rev' }, body = 'lgtm',
          state = 'APPROVED', createdAt = '2026-05-06T14:00:00Z',
          comments = { nodes = {} },
          viewerCanUpdate = false, viewerCanDelete = false },
      } },
      reviewThreads = { nodes = {
        { id = 'T1', isResolved = false, isOutdated = false,
          path = 'a.go', line = 10,
          originalLine = 10, diffSide = 'RIGHT',
          comments = { nodes = {
            { id = 'C1', author = { login = 'rev' }, body = 'nit',
              createdAt = '2026-05-06T14:01:00Z',
              pullRequestReview = { id = 'R1' } },
            { id = 'C2', author = { login = 'aut' }, body = 'fixed',
              createdAt = '2026-05-06T14:30:00Z',
              pullRequestReview = { id = 'R1' } },
          } } },
      } },
    })
    local data = Sources._normalize(resp)
    local cards = Sources.all_cards(data)
    -- opened (synthesized) + R1 + C1 + C2
    assert.eq(#cards, 4)
    assert.eq(cards[1].kind, 'opened')
    assert.eq(cards[2].kind, 'review')
    assert.eq(cards[2].id, 'R1')
    assert.eq(cards[3].kind, 'review_comment')
    assert.eq(cards[3].id, 'C1')
    assert.eq(cards[4].kind, 'review_comment')
    assert.eq(cards[4].id, 'C2')
  end)
end)

describe('octopunk.view.sources checks', function()
  it('dedupes by workflow name keeping the latest run', function()
    local resp = pr_response({
      commits = { nodes = { {
        commit = { checkSuites = { nodes = {
          { status = 'COMPLETED', conclusion = 'FAILURE',
            workflowRun = { runNumber = 1, url = 'https://x/1',
                            workflow = { name = 'ci-build' } } },
          { status = 'COMPLETED', conclusion = 'SUCCESS',
            workflowRun = { runNumber = 2, url = 'https://x/2',
                            workflow = { name = 'ci-build' } } },
          { status = 'IN_PROGRESS', conclusion = nil,
            workflowRun = { runNumber = 1, url = 'https://x/3',
                            workflow = { name = 'lint' } } },
        } } },
      } } },
    })
    local data = Sources._normalize(resp)
    assert.eq(#data.checks, 2)   -- ci-build deduped
    -- ci-build's surviving entry is the higher runNumber (#2, SUCCESS).
    local by_name = {}
    for _, c in ipairs(data.checks) do by_name[c.name] = c end
    assert.eq(by_name['ci-build'].conclusion, 'SUCCESS')
    assert.eq(by_name['ci-build'].run_number, 2)
    assert.eq(by_name['lint'].status, 'IN_PROGRESS')
  end)

  it('sorts: failures > in-progress > passes > skipped, alpha within bucket', function()
    local resp = pr_response({
      commits = { nodes = { {
        commit = { checkSuites = { nodes = {
          { status = 'COMPLETED', conclusion = 'SUCCESS',
            workflowRun = { runNumber = 1, url = 'a', workflow = { name = 'aaa-pass' } } },
          { status = 'COMPLETED', conclusion = 'FAILURE',
            workflowRun = { runNumber = 1, url = 'b', workflow = { name = 'zzz-fail' } } },
          { status = 'IN_PROGRESS', conclusion = nil,
            workflowRun = { runNumber = 1, url = 'c', workflow = { name = 'mid-run' } } },
          { status = 'COMPLETED', conclusion = 'SKIPPED',
            workflowRun = { runNumber = 1, url = 'd', workflow = { name = 'aaa-skip' } } },
        } } },
      } } },
    })
    local data = Sources._normalize(resp)
    local order = {}
    for _, c in ipairs(data.checks) do table.insert(order, c.name) end
    assert.eq(order, { 'zzz-fail', 'mid-run', 'aaa-pass', 'aaa-skip' })
  end)

  it('skips check suites without a workflowRun (Actions-side filter)', function()
    -- A CheckSuite without a workflowRun isn't an Actions run; either
    -- a Checks-API integration that doesn't go through workflows, or
    -- the rare app-only CheckSuite. Legacy commit statuses come in
    -- through `status.contexts` (separate path, see next test) so
    -- they're still surfaced.
    local resp = pr_response({
      commits = { nodes = { {
        commit = { checkSuites = { nodes = {
          { status = 'COMPLETED', conclusion = 'SUCCESS', workflowRun = nil },
          { status = 'COMPLETED', conclusion = 'SUCCESS',
            workflowRun = { runNumber = 1, url = 'x', workflow = { name = 'real' } } },
        } } },
      } } },
    })
    local data = Sources._normalize(resp)
    assert.eq(#data.checks, 1)
    assert.eq(data.checks[1].name, 'real')
    assert.eq(data.checks[1].kind, 'workflow')
  end)

  it('merges legacy status contexts alongside Actions runs', function()
    local resp = pr_response({
      commits = { nodes = { {
        commit = {
          checkSuites = { nodes = {
            { status = 'COMPLETED', conclusion = 'SUCCESS',
              workflowRun = { runNumber = 1, url = 'a',
                              workflow = { name = 'ci-build' } } },
          } },
          status = { contexts = {
            { context = 'codecov/project', state = 'SUCCESS',
              targetUrl = 'https://cc/1', description = '+0.5%' },
            { context = 'codecov/patch',   state = 'FAILURE',
              targetUrl = 'https://cc/2', description = 'coverage drop' },
          } },
        },
      } } },
    })
    local data = Sources._normalize(resp)
    assert.eq(#data.checks, 3)
    -- Sort: FAILURE first, then SUCCESS, alpha within bucket.
    assert.eq(data.checks[1].name, 'codecov/patch')
    assert.eq(data.checks[1].kind, 'status')
    assert.eq(data.checks[1].state, 'FAILURE')
    assert.eq(data.checks[1].url,   'https://cc/2')
    assert.eq(data.checks[2].name, 'ci-build')
    assert.eq(data.checks[2].kind, 'workflow')
    assert.eq(data.checks[3].name, 'codecov/project')
    assert.eq(data.checks[3].kind, 'status')
  end)

  it('returns empty checks when commit data is missing', function()
    local data = Sources._normalize(pr_response({}))
    assert.eq(data.checks, {})
  end)
end)
