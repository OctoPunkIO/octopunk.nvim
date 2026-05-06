-- Single GraphQL fetch for a PR or issue. Returns view_data with an
-- `events` list that interleaves IssueComment and PullRequestReview
-- timeline items. Inline review comments (PullRequestReviewComment, on
-- a file diff) are deliberately skipped here; they belong to review mode.
local Reactions = require('octopunk.reactions')

local M = {}

-- Repository.issueOrPullRequest returns whichever kind exists for the
-- given number (or null if neither). Issuing both pullRequest(number:)
-- and issue(number:) in one query fails for the non-matching kind with
-- a GraphQL error, which gh surfaces as a non-zero exit even when the
-- data field is populated. issueOrPullRequest sidesteps that.
local QUERY = [[
query($org: String!, $repo: String!, $number: Int!) {
  repository(owner: $org, name: $repo) {
    issueOrPullRequest(number: $number) {
      __typename
      ... on PullRequest {
        id number title state isDraft body url createdAt
        viewerCanUpdate
        # Reactions on the PR body itself; surfaced on the synthesized
        # `opened` event so the description card carries the same row
        # of emoji buttons as any other comment.
        reactionGroups { content viewerHasReacted users { totalCount } }
        author { login }
        baseRefName headRefName mergeable
        labels(first: 50)    { nodes { name color } }
        assignees(first: 20) { nodes { login } }
        reviewRequests(first: 20) {
          nodes { requestedReviewer {
            __typename
            ... on User { login }
            ... on Team { slug organization { login } }
          } }
        }
        # One node per author (their most recent review). We use this
        # to render the Reviewers tree section with each user's final
        # state (APPROVED / CHANGES_REQUESTED / COMMENTED / DISMISSED)
        # rather than only listing pending review-requests, which made
        # already-approving reviewers vanish from the tree.
        latestReviews(first: 50) {
          nodes {
            state
            author { login }
          }
        }
        timelineItems(first: 100, itemTypes: [ISSUE_COMMENT, PULL_REQUEST_REVIEW]) {
          pageInfo { endCursor hasNextPage }
          nodes {
            __typename
            ... on IssueComment      {
              id author { login } body createdAt url
              viewerCanUpdate viewerCanDelete
              reactionGroups { content viewerHasReacted users { totalCount } }
            }
            ... on PullRequestReview {
              id author { login } body state createdAt url
              viewerCanUpdate viewerCanDelete
              reactionGroups { content viewerHasReacted users { totalCount } }
              comments(first: 100) { nodes { path } }
            }
          }
        }
        # All checks attached to the PR's HEAD commit. Two sources:
        #   * checkSuites — GitHub Actions runs. One CheckSuite per
        #     workflow run (potentially many reruns of the same
        #     workflow); the normalizer dedupes by workflow name and
        #     keeps the latest runNumber.
        #   * status.contexts — legacy commit statuses (Status API).
        #     Used by Codecov / Sentry / Vercel / Renovate / Circle
        #     and any third-party app that hasn't migrated to the
        #     Checks API. Flat list, each context = one leaf.
        # Both are merged into `data.checks` and rendered together
        # under the tree's "Checks" section. `first: 100` is GitHub's
        # GraphQL hard cap on connections; status.contexts is a plain
        # list with no first/cursor and returns all entries.
        commits(last: 1) {
          nodes {
            commit {
              checkSuites(first: 100) {
                pageInfo { endCursor hasNextPage }
                nodes {
                  status
                  conclusion
                  workflowRun {
                    runNumber
                    url
                    workflow { name }
                  }
                }
              }
              status {
                contexts {
                  context
                  state
                  targetUrl
                  description
                }
              }
            }
          }
        }
        # reviewThreads carries the inline-comment threads attached to
        # each review submission. We render each thread as a small
        # diff-snippet + reply chain under the review event in the
        # timeline (mirrors the desktop's ReviewedEvent layout).
        reviewThreads(first: 100) {
          pageInfo { endCursor hasNextPage }
          nodes {
            id
            isResolved
            isOutdated
            path
            line
            startLine
            originalLine
            originalStartLine
            diffSide
            comments(first: 50) {
              pageInfo { endCursor hasNextPage }
              nodes {
                id
                author { login }
                body
                createdAt
                url
                diffHunk
                originalCommit { oid }
                commit { oid }
                pullRequestReview { id }
                viewerCanUpdate
                viewerCanDelete
                reactionGroups { content viewerHasReacted users { totalCount } }
              }
            }
          }
        }
      }
      ... on Issue {
        id number title state body url createdAt
        viewerCanUpdate
        reactionGroups { content viewerHasReacted users { totalCount } }
        author { login }
        labels(first: 50)    { nodes { name color } }
        assignees(first: 20) { nodes { login } }
        timelineItems(first: 100, itemTypes: [ISSUE_COMMENT]) {
          pageInfo { endCursor hasNextPage }
          nodes {
            __typename
            ... on IssueComment {
              id author { login } body createdAt url
              viewerCanUpdate viewerCanDelete
              reactionGroups { content viewerHasReacted users { totalCount } }
            }
          }
        }
      }
    }
  }
}
]]

local function decode_json(stdout)
  if not stdout or stdout == '' then return nil end
  -- luanil.object=true makes JSON null inside objects decode to Lua nil
  -- rather than vim.NIL, so downstream `if not field` checks behave.
  local ok, parsed = pcall(vim.json.decode, stdout, { luanil = { object = true } })
  if not ok then return nil end
  return parsed
end

local function map_mergeable(m)
  if m == 'MERGEABLE'   then return true  end
  if m == 'CONFLICTING' then return false end
  return nil
end

local function login_or(node, fallback)
  if node and node.login then return node.login end
  return fallback or '?'
end

-- Normalize one inline-thread comment node into the card shape used
-- by the renderer (matches the timeline event shape so the renderer
-- can treat it uniformly: bullet + header + body, with edit/delete/
-- reply driven by `id` + `kind = 'review_comment'`).
local function normalize_review_comment(c, parent)
  return {
    kind       = 'review_comment',
    id         = c.id,
    author     = login_or(c.author),
    body       = c.body or '',
    created_at = c.createdAt,
    url        = c.url,
    can_update = c.viewerCanUpdate or false,
    can_delete = c.viewerCanDelete or false,
    reactions  = Reactions.normalize(c.reactionGroups),
    parent     = parent,   -- { thread_id, review_id, path, line, side }
  }
end

-- Normalize a reviewThreads response into a list of threads keyed by
-- the parent review's id. Each thread carries enough context for the
-- renderer to draw a diff snippet + comment chain under its parent
-- review event.
local function normalize_threads(thread_nodes)
  local out = {}
  for _, t in ipairs(thread_nodes or {}) do
    local raw = (t.comments and t.comments.nodes) or {}
    if #raw > 0 then
      local root = raw[1]
      local review_id = root.pullRequestReview and root.pullRequestReview.id or nil
      local parent = {
        thread_id = t.id,
        review_id = review_id,
        path      = t.path,
        line      = t.line or t.originalLine,
        side      = t.diffSide or 'RIGHT',
      }
      local comments = {}
      for _, c in ipairs(raw) do
        table.insert(comments, normalize_review_comment(c, parent))
      end
      table.insert(out, {
        id          = t.id,
        review_id   = review_id,
        is_resolved = t.isResolved or false,
        is_outdated = t.isOutdated or false,
        path        = t.path,
        line        = t.line,
        start_line  = t.startLine,
        original_line       = t.originalLine,
        original_start_line = t.originalStartLine,
        side        = t.diffSide or 'RIGHT',
        diff_hunk   = root.diffHunk or '',
        -- Commit anchors carried so the timeline-side "go to diff"
        -- action can pick the right file-view mode (all-commits when
        -- the thread's commit matches HEAD; the specific commit when
        -- it doesn't; fall back to all-commits when the commit was
        -- force-pushed away).
        original_commit_id = root.originalCommit and root.originalCommit.oid,
        head_commit_id     = root.commit and root.commit.oid,
        comments    = comments,
      })
    end
  end
  return out
end

-- Translate a GraphQL timelineItems response into our flat events list.
-- Each event carries a `kind` so the renderer / tree builder can branch
-- without re-checking GitHub's __typename. `threads_by_review` (a map
-- review_id -> [thread]) is consumed during normalization so each
-- review event picks up the threads that belong to it.
local function normalize_events(timeline_nodes, threads_by_review)
  threads_by_review = threads_by_review or {}
  local events = {}
  for _, n in ipairs(timeline_nodes or {}) do
    local t = n.__typename
    if t == 'IssueComment' then
      table.insert(events, {
        kind       = 'comment',
        id         = n.id,
        author     = login_or(n.author),
        body       = n.body or '',
        created_at = n.createdAt,
        url        = n.url,
        can_update = n.viewerCanUpdate or false,
        can_delete = n.viewerCanDelete or false,
        reactions  = Reactions.normalize(n.reactionGroups),
      })
    elseif t == 'PullRequestReview' then
      local threads = threads_by_review[n.id] or {}
      local has_body    = n.body and n.body ~= ''
      local has_threads = #threads > 0
      -- COMMENTED reviews with no body and no inline threads add no
      -- signal; skip them. Reviews that DO have threads now render the
      -- full inline chain (replacing the old "change to review mode"
      -- sub-box), so empty-body inline-only reviews are kept.
      if n.state ~= 'COMMENTED' or has_body or has_threads then
        table.insert(events, {
          kind       = 'review',
          id         = n.id,
          author     = login_or(n.author),
          body       = n.body or '',
          state      = n.state,
          created_at = n.createdAt,
          threads    = threads,
          url        = n.url,
          can_update = n.viewerCanUpdate or false,
          can_delete = n.viewerCanDelete or false,
          reactions  = Reactions.normalize(n.reactionGroups),
        })
      end
    end
  end
  -- Defensive sort; GitHub already returns chronological.
  table.sort(events, function(a, b)
    return (a.created_at or '') < (b.created_at or '')
  end)
  return events
end

local function normalize(response)
  if not response
      or not response.data
      or not response.data.repository then
    return nil, 'unexpected GraphQL response shape'
  end
  local source = response.data.repository.issueOrPullRequest
  if not source then return nil, 'neither PR nor issue found' end
  local pr    = source.__typename == 'PullRequest' and source or nil
  local issue = source.__typename == 'Issue'       and source or nil

  local labels = {}
  for _, l in ipairs((source.labels and source.labels.nodes) or {}) do
    table.insert(labels, { name = l.name, color = l.color })
  end

  local assignees = {}
  for _, a in ipairs((source.assignees and source.assignees.nodes) or {}) do
    table.insert(assignees, a.login)
  end

  local data = {
    kind       = pr and 'pr' or 'issue',
    id         = source.id,         -- needed as subjectId for addComment
    number     = source.number,
    title      = source.title,
    state      = (source.state or ''):lower(),
    is_draft   = source.isDraft or false,
    author     = login_or(source.author),
    body       = source.body or '',
    url        = source.url,
    created_at = source.createdAt,
    labels     = labels,
    assignees  = assignees,
    can_update = source.viewerCanUpdate or false,
    -- Reactions on the PR / issue body itself; the synthesized
    -- `opened` event in `all_events` carries them through to the
    -- description card so it gets the same emoji row as comments.
    reactions  = Reactions.normalize(source.reactionGroups),
  }

  if pr then
    data.head_ref  = pr.headRefName
    data.base_ref  = pr.baseRefName
    data.mergeable = map_mergeable(pr.mergeable)
    local req = {}
    for _, r in ipairs((pr.reviewRequests and pr.reviewRequests.nodes) or {}) do
      local rr = r.requestedReviewer
      if rr then
        -- User reviewer: just the login.
        if rr.login then
          table.insert(req, rr.login)
        -- Team reviewer (CODEOWNERS group, GitHub team review): use
        -- the canonical `@org/team-slug` form so the tree and hover
        -- machinery can detect the slash and route to a team query.
        elseif rr.slug and rr.organization and rr.organization.login then
          table.insert(req, rr.organization.login .. '/' .. rr.slug)
        end
      end
    end
    data.requested_reviewers = req

    -- Combined reviewer roster. Merge latestReviews (one node per
    -- author with their final state) with reviewRequests (people who
    -- still need to review). When a user appears in both — i.e. they
    -- were re-requested after submitting a review — the request takes
    -- precedence: re-requested means GitHub considers their previous
    -- review stale and they need to re-review. Order: state-by-priority
    -- so the user can scan the section quickly:
    --   CHANGES_REQUESTED first (action needed)
    --   REQUESTED          (still pending)
    --   APPROVED
    --   COMMENTED
    --   DISMISSED          (last; review was discarded)
    local roster = {}    -- login -> { login, state }
    for _, r in ipairs((pr.latestReviews and pr.latestReviews.nodes) or {}) do
      local login = r.author and r.author.login
      if login then
        roster[login] = { login = login, state = r.state or 'COMMENTED' }
      end
    end
    for _, login in ipairs(req) do
      roster[login] = { login = login, state = 'REQUESTED' }
    end

    local PRIORITY = {
      CHANGES_REQUESTED = 1,
      REQUESTED         = 2,
      APPROVED          = 3,
      COMMENTED         = 4,
      DISMISSED         = 5,
    }
    local list = {}
    for _, r in pairs(roster) do table.insert(list, r) end
    table.sort(list, function(a, b)
      local pa = PRIORITY[a.state] or 99
      local pb = PRIORITY[b.state] or 99
      if pa ~= pb then return pa < pb end
      return a.login < b.login
    end)
    data.reviewers = list

    -- Checks for the PR's HEAD commit. Two sources merged:
    --   1. Actions workflow runs (CheckSuite with workflowRun).
    --      Deduped by workflow name keeping the most recent runNumber
    --      so reruns surface as one leaf in the latest state.
    --   2. Legacy commit statuses (Status API) -- Codecov, Sentry,
    --      Vercel, Renovate, Circle, etc. Each context = one leaf.
    --      No dedup needed; the API only returns the latest state
    --      per context name.
    -- Stored as a flat list with a `kind` discriminator so the tree
    -- renderer can apply the right state-icon mapping per type.
    local commit_node = (pr.commits and pr.commits.nodes
                         and pr.commits.nodes[1]
                         and pr.commits.nodes[1].commit) or {}
    local suite_nodes = (commit_node.checkSuites
                         and commit_node.checkSuites.nodes) or {}
    local status_contexts = (commit_node.status
                             and commit_node.status.contexts) or {}

    local by_workflow = {}    -- name -> { kind, name, status, conclusion, url, run_number }
    for _, s in ipairs(suite_nodes) do
      local wr = s.workflowRun
      local name = wr and wr.workflow and wr.workflow.name
      if name then
        local entry = {
          kind        = 'workflow',
          name        = name,
          status      = s.status,
          conclusion  = s.conclusion,
          url         = wr.url,
          run_number  = wr.runNumber or 0,
        }
        local existing = by_workflow[name]
        if (not existing) or entry.run_number > existing.run_number then
          by_workflow[name] = entry
        end
      end
    end

    local checks = {}
    for _, e in pairs(by_workflow) do table.insert(checks, e) end
    for _, ctx in ipairs(status_contexts) do
      if ctx.context then
        table.insert(checks, {
          kind        = 'status',
          name        = ctx.context,
          state       = ctx.state,           -- SUCCESS|PENDING|FAILURE|ERROR|EXPECTED
          description = ctx.description,
          url         = ctx.targetUrl,
        })
      end
    end

    -- Stable display order: failures first, then in-progress, then
    -- passes, then skipped/cancelled. Within each bucket, alphabetic
    -- by name so the list reads predictably across refreshes.
    -- `check_priority` accepts both shapes -- workflow uses
    -- conclusion/status, status-context uses .state.
    local function check_priority(c)
      if c.kind == 'status' then
        if c.state == 'FAILURE' or c.state == 'ERROR' then return 1 end
        if c.state == 'PENDING' or c.state == 'EXPECTED' then return 2 end
        if c.state == 'SUCCESS' then return 3 end
        return 4
      end
      if c.conclusion == 'FAILURE' or c.conclusion == 'TIMED_OUT'
          or c.conclusion == 'STARTUP_FAILURE' then return 1 end
      if c.status ~= 'COMPLETED' then return 2 end
      if c.conclusion == 'SUCCESS' or c.conclusion == 'NEUTRAL' then return 3 end
      return 4
    end
    table.sort(checks, function(a, b)
      local pa, pb = check_priority(a), check_priority(b)
      if pa ~= pb then return pa < pb end
      return (a.name or '') < (b.name or '')
    end)
    data.checks = checks
  end

  -- Group threads by their parent review id so normalize_events can
  -- attach each thread under the right review event. PRs only; issues
  -- have no reviewThreads field.
  local threads_by_review = {}
  if pr then
    local threads = normalize_threads(
      (pr.reviewThreads and pr.reviewThreads.nodes) or {})
    for _, t in ipairs(threads) do
      if t.review_id then
        local list = threads_by_review[t.review_id] or {}
        table.insert(list, t)
        threads_by_review[t.review_id] = list
      end
    end
  end

  data.events = normalize_events(
    source.timelineItems and source.timelineItems.nodes or {},
    threads_by_review)

  return data
end

-- ----- Pagination helpers ------------------------------------------
--
-- The initial QUERY fetches the first page (up to 100 items) of each
-- paginatable connection. Connections with `hasNextPage = true` need
-- follow-up queries to retrieve the rest. We dispatch one paginator
-- per connection AFTER the initial response lands, mutate the raw
-- response in-place to append the additional nodes, and run normalize
-- once when every paginator finishes. This keeps the existing
-- normalize logic untouched -- it still sees a single response with
-- complete `nodes` arrays.

-- Issue a single GraphQL request. `vars` is a string-keyed table;
-- string values get -f, anything else -F. Calls callback(response,
-- err) on the main loop.
local function gh_graphql(query, vars, callback)
  local args = { 'gh', 'api', 'graphql', '-f', 'query=' .. query }
  for k, v in pairs(vars or {}) do
    if type(v) == 'string' then
      table.insert(args, '-f'); table.insert(args, k .. '=' .. v)
    else
      table.insert(args, '-F'); table.insert(args, k .. '=' .. tostring(v))
    end
  end
  vim.system(args, { text = true }, function(out)
    vim.schedule(function()
      if out.code ~= 0 then
        callback(nil, out.stderr ~= '' and out.stderr or ('gh exited ' .. out.code))
        return
      end
      local resp = decode_json(out.stdout)
      if not resp then callback(nil, 'parse error'); return end
      if resp.errors then callback(nil, vim.inspect(resp.errors)); return end
      callback(resp)
    end)
  end)
end

-- Drive a paginated query. `query_fn(after, cb)` issues one page; cb
-- receives `(nodes, page_info, err)` where page_info has fields
-- endCursor + hasNextPage. The helper concatenates pages until
-- hasNextPage is false, then calls `done(all_nodes, err)`.
--
-- `initial_after` is the cursor to start from. Callers pass the
-- initial response's `endCursor` so this helper fetches page 2
-- onward; without it the first request would re-fetch page 1.
--
-- Recursion guard at 50 pages so a runaway server response (or our
-- own bug returning the same cursor) can't spin forever.
local function paginate(query_fn, initial_after, done)
  local all = {}
  local guard = 0
  local function step(after)
    guard = guard + 1
    if guard > 50 then done(all, 'pagination guard tripped after 50 pages'); return end
    query_fn(after, function(nodes, page_info, err)
      if err then done(nil, err); return end
      for _, n in ipairs(nodes or {}) do table.insert(all, n) end
      if page_info and page_info.hasNextPage and page_info.endCursor then
        step(page_info.endCursor)
      else
        done(all)
      end
    end)
  end
  step(initial_after)
end

-- Per-connection follow-up queries. Each fetches the connection in
-- isolation with cursor support. Used only when the initial fetch's
-- pageInfo says there's more.
local TIMELINE_PAGE_QUERY = [[
query($org: String!, $repo: String!, $number: Int!, $after: String) {
  repository(owner: $org, name: $repo) {
    pullRequest(number: $number) {
      timelineItems(first: 100, after: $after,
                    itemTypes: [ISSUE_COMMENT, PULL_REQUEST_REVIEW]) {
        pageInfo { endCursor hasNextPage }
        nodes {
          __typename
          ... on IssueComment      {
            id author { login } body createdAt url
            viewerCanUpdate viewerCanDelete
            reactionGroups { content viewerHasReacted users { totalCount } }
          }
          ... on PullRequestReview {
            id author { login } body state createdAt url
            viewerCanUpdate viewerCanDelete
            reactionGroups { content viewerHasReacted users { totalCount } }
            comments(first: 100) { nodes { path } }
          }
        }
      }
    }
  }
}
]]

local TIMELINE_PAGE_QUERY_ISSUE = [[
query($org: String!, $repo: String!, $number: Int!, $after: String) {
  repository(owner: $org, name: $repo) {
    issue(number: $number) {
      timelineItems(first: 100, after: $after, itemTypes: [ISSUE_COMMENT]) {
        pageInfo { endCursor hasNextPage }
        nodes {
          __typename
          ... on IssueComment {
            id author { login } body createdAt url
            viewerCanUpdate viewerCanDelete
            reactionGroups { content viewerHasReacted users { totalCount } }
          }
        }
      }
    }
  }
}
]]

local REVIEW_THREADS_PAGE_QUERY = [[
query($org: String!, $repo: String!, $number: Int!, $after: String) {
  repository(owner: $org, name: $repo) {
    pullRequest(number: $number) {
      reviewThreads(first: 100, after: $after) {
        pageInfo { endCursor hasNextPage }
        nodes {
          id isResolved isOutdated path line startLine
          originalLine originalStartLine diffSide
          comments(first: 50) {
            pageInfo { endCursor hasNextPage }
            nodes {
              id author { login } body createdAt url diffHunk
              originalCommit { oid } commit { oid }
              pullRequestReview { id }
              viewerCanUpdate viewerCanDelete
              reactionGroups { content viewerHasReacted users { totalCount } }
            }
          }
        }
      }
    }
  }
}
]]

-- Per-thread comment pagination. A single review thread can have
-- more than 50 comments; the outer thread fetch only returns the
-- first page. This query targets one specific thread by Node id
-- via `node(id:)` and pages through its remaining comments.
local THREAD_COMMENTS_PAGE_QUERY = [[
query($id: ID!, $after: String) {
  node(id: $id) {
    ... on PullRequestReviewThread {
      comments(first: 50, after: $after) {
        pageInfo { endCursor hasNextPage }
        nodes {
          id author { login } body createdAt url diffHunk
          originalCommit { oid } commit { oid }
          pullRequestReview { id }
          viewerCanUpdate viewerCanDelete
          reactionGroups { content viewerHasReacted users { totalCount } }
        }
      }
    }
  }
}
]]

local CHECK_SUITES_PAGE_QUERY = [[
query($org: String!, $repo: String!, $number: Int!, $after: String) {
  repository(owner: $org, name: $repo) {
    pullRequest(number: $number) {
      commits(last: 1) { nodes { commit {
        checkSuites(first: 100, after: $after) {
          pageInfo { endCursor hasNextPage }
          nodes {
            status conclusion
            workflowRun { runNumber url workflow { name } }
          }
        }
      } } }
    }
  }
}
]]

-- Drive `M.fetch`: initial query, then for each connection that has
-- more pages, fire its paginator. Append paginated nodes back into
-- the original `response` so the existing `normalize()` sees a
-- single complete response shape. All paginators run in parallel;
-- the final callback fires when every one has returned.
-- `on_partial` (optional, 5th arg) fires once with a normalized
-- snapshot of the FIRST page of every connection, before any
-- pagination follow-ups run. Lets the View render the timeline
-- immediately on heavy PRs while the rest streams in. After all
-- follow-ups complete, `callback` fires with the fully-paginated
-- data. For PRs entirely under the page caps, on_partial is skipped
-- (no follow-ups means the partial == final, redundant render).
--
-- Both callbacks receive the same shape; downstream consumers can
-- treat the on_partial render as a normal `_render(data)` call,
-- relying on the existing _snapshot_conv_state / _restore_conv_state
-- to preserve cursor + folds across the second render.
function M.fetch(org, repo, number, callback, on_partial)
  local vars = {
    org    = org,
    repo   = repo,
    number = number,    -- non-string -> -F
  }
  gh_graphql(QUERY, vars, function(response, err)
    if err then callback(nil, err); return end
    local source = response and response.data and response.data.repository
                   and response.data.repository.issueOrPullRequest
    if not source then
      callback(nil, 'unexpected response shape')
      return
    end

    local first_err = nil
    local function fail(e)
      if first_err then return end
      first_err = e
      callback(nil, e)
    end

    -- Second-stage: per-thread comment pagination. After the outer
    -- pagination has merged all thread nodes into source.reviewThreads,
    -- scan each thread for `comments.pageInfo.hasNextPage` and fire
    -- a per-thread paginator. Final callback runs once every thread
    -- (and there were zero) has been drained.
    local function paginate_thread_comments(then_normalize)
      if first_err then return end
      local thread_nodes = (source.reviewThreads
                            and source.reviewThreads.nodes) or {}
      local pending2 = 0
      for _, t in ipairs(thread_nodes) do
        if t.comments and t.comments.pageInfo
            and t.comments.pageInfo.hasNextPage and t.id then
          pending2 = pending2 + 1
        end
      end
      if pending2 == 0 then then_normalize(); return end
      local function thread_done()
        if first_err then return end
        pending2 = pending2 - 1
        if pending2 == 0 then then_normalize() end
      end
      for _, t in ipairs(thread_nodes) do
        if t.comments and t.comments.pageInfo
            and t.comments.pageInfo.hasNextPage and t.id then
          paginate(function(after, cb)
            local pv = { id = t.id, after = after }
            gh_graphql(THREAD_COMMENTS_PAGE_QUERY, pv, function(resp, perr)
              if perr then cb(nil, nil, perr); return end
              local conn = resp.data and resp.data.node
                           and resp.data.node.comments
              if not conn then cb({}, nil); return end
              cb(conn.nodes, conn.pageInfo)
            end)
          end, t.comments.pageInfo.endCursor, function(more_nodes, perr)
            if perr then fail(perr); return end
            for _, c in ipairs(more_nodes) do
              table.insert(t.comments.nodes, c)
            end
            thread_done()
          end)
        end
      end
    end

    local function finalize()
      paginate_thread_comments(function()
        if first_err then return end
        local data, derr = normalize(response)
        if derr then callback(nil, derr); return end
        data.org = org; data.repo = repo
        callback(data)
      end)
    end

    local pending = 0
    local function done()
      if first_err then return end
      pending = pending - 1
      if pending == 0 then finalize() end
    end

    -- Detect whether we'll need any follow-ups so we can fire
    -- on_partial only when there's actually a gap to fill. For PRs
    -- entirely under the caps the initial response IS the final, so
    -- a partial render would just be a redundant re-render.
    local needs_outer = false
    if source.timelineItems and source.timelineItems.pageInfo
        and source.timelineItems.pageInfo.hasNextPage then needs_outer = true end
    if source.__typename == 'PullRequest'
        and source.reviewThreads and source.reviewThreads.pageInfo
        and source.reviewThreads.pageInfo.hasNextPage then needs_outer = true end
    do
      local commit_node = source.commits and source.commits.nodes
                          and source.commits.nodes[1]
                          and source.commits.nodes[1].commit
      if commit_node and commit_node.checkSuites
          and commit_node.checkSuites.pageInfo
          and commit_node.checkSuites.pageInfo.hasNextPage then
        needs_outer = true
      end
    end
    -- We can't cheaply detect "any thread has more comments" without
    -- iterating; we approximate by saying any follow-up at all
    -- (outer) implies "render partial first." Heavy threads alone
    -- without other overflow are rare enough that an extra final
    -- render is fine.
    if on_partial and needs_outer then
      local partial, perr = normalize(response)
      if not perr then
        partial.org = org; partial.repo = repo
        pcall(on_partial, partial)
      end
    end

    -- timelineItems
    local timeline = source.timelineItems
    if timeline and timeline.pageInfo and timeline.pageInfo.hasNextPage then
      pending = pending + 1
      local is_pr = source.__typename == 'PullRequest'
      local page_q = is_pr and TIMELINE_PAGE_QUERY or TIMELINE_PAGE_QUERY_ISSUE
      paginate(function(after, cb)
        local pv = { org = org, repo = repo, number = number, after = after }
        gh_graphql(page_q, pv, function(resp, perr)
          if perr then cb(nil, nil, perr); return end
          local conn
          if is_pr then
            conn = resp.data.repository.pullRequest.timelineItems
          else
            conn = resp.data.repository.issue.timelineItems
          end
          cb(conn.nodes, conn.pageInfo)
        end)
      end, timeline.pageInfo.endCursor, function(more_nodes, perr)
        if perr then fail(perr); return end
        for _, n in ipairs(more_nodes) do
          table.insert(source.timelineItems.nodes, n)
        end
        done()
      end)
    end

    -- reviewThreads (PR only)
    if source.__typename == 'PullRequest'
        and source.reviewThreads and source.reviewThreads.pageInfo
        and source.reviewThreads.pageInfo.hasNextPage then
      pending = pending + 1
      paginate(function(after, cb)
        local pv = { org = org, repo = repo, number = number, after = after }
        gh_graphql(REVIEW_THREADS_PAGE_QUERY, pv, function(resp, perr)
          if perr then cb(nil, nil, perr); return end
          local conn = resp.data.repository.pullRequest.reviewThreads
          cb(conn.nodes, conn.pageInfo)
        end)
      end, source.reviewThreads.pageInfo.endCursor, function(more_nodes, perr)
        if perr then fail(perr); return end
        for _, n in ipairs(more_nodes) do
          table.insert(source.reviewThreads.nodes, n)
        end
        done()
      end)
    end

    -- checkSuites (nested under commits.last:1)
    local commit_node = source.commits and source.commits.nodes
                        and source.commits.nodes[1]
                        and source.commits.nodes[1].commit
    if commit_node and commit_node.checkSuites
        and commit_node.checkSuites.pageInfo
        and commit_node.checkSuites.pageInfo.hasNextPage then
      pending = pending + 1
      paginate(function(after, cb)
        local pv = { org = org, repo = repo, number = number, after = after }
        gh_graphql(CHECK_SUITES_PAGE_QUERY, pv, function(resp, perr)
          if perr then cb(nil, nil, perr); return end
          local conn = resp.data.repository.pullRequest.commits.nodes[1]
                       .commit.checkSuites
          cb(conn.nodes, conn.pageInfo)
        end)
      end, commit_node.checkSuites.pageInfo.endCursor, function(more_nodes, perr)
        if perr then fail(perr); return end
        for _, n in ipairs(more_nodes) do
          table.insert(commit_node.checkSuites.nodes, n)
        end
        done()
      end)
    end

    -- No outer follow-ups needed -- jump straight to the per-thread
    -- comments pass, which itself runs the final normalize.
    if pending == 0 then finalize() end
  end)
end

-- Synthesize the "opened" event from author/body/created_at and prepend it
-- to the timeline. Both the conversation renderer and the tree's Comments
-- section consume the result, so the description renders as a normal
-- author-authored card and the tree lists it like any other entry.
function M.all_events(data)
  if not data then return {} end
  local out = {}
  -- The synthesized "opened" event carries the PR/issue's id + author
  -- permission so it routes through update_pr_body / update_issue_body
  -- when the user edits the description. Delete is intentionally not
  -- offered for opened (you can't delete a PR/issue body).
  table.insert(out, {
    kind       = 'opened',
    id         = data.id,
    author     = data.author,
    body       = data.body or '',
    created_at = data.created_at,
    url        = data.url,
    can_update = data.can_update or false,
    can_delete = false,
    reactions  = data.reactions or {},
  })
  for _, ev in ipairs(data.events or data.comments or {}) do
    table.insert(out, ev)
  end
  return out
end

-- Cards in RENDER order: top-level events from all_events, with each
-- review's inline thread comments interleaved immediately after the
-- review event. Used by the View's cursor-row-to-card lookup so a
-- single index space addresses both top-level events and nested
-- review-comment cards. Index here is 1:1 with the renderer's `boxes`
-- output (each card is one box).
function M.all_cards(data)
  if not data then return {} end
  local out = {}
  for _, ev in ipairs(M.all_events(data)) do
    table.insert(out, ev)
    if ev.kind == 'review' and ev.threads then
      for _, t in ipairs(ev.threads) do
        for _, c in ipairs(t.comments or {}) do
          table.insert(out, c)
        end
      end
    end
  end
  return out
end

-- ----- Mutations ----------------------------------------------------

local ADD_COMMENT = [[
mutation($subjectId: ID!, $body: String!) {
  addComment(input: { subjectId: $subjectId, body: $body }) {
    commentEdge { node { id } }
  }
}
]]

local UPDATE_ISSUE_COMMENT = [[
mutation($id: ID!, $body: String!) {
  updateIssueComment(input: { id: $id, body: $body }) {
    issueComment { id }
  }
}
]]

local UPDATE_PR_REVIEW = [[
mutation($id: ID!, $body: String!) {
  updatePullRequestReview(input: { pullRequestReviewId: $id, body: $body }) {
    pullRequestReview { id }
  }
}
]]

local DELETE_ISSUE_COMMENT = [[
mutation($id: ID!) {
  deleteIssueComment(input: { id: $id }) { __typename }
}
]]

local DELETE_PR_REVIEW = [[
mutation($id: ID!) {
  deletePullRequestReview(input: { pullRequestReviewId: $id }) {
    pullRequestReview { id }
  }
}
]]

local UPDATE_PR_BODY = [[
mutation($id: ID!, $body: String!) {
  updatePullRequest(input: { pullRequestId: $id, body: $body }) {
    pullRequest { id }
  }
}
]]

local UPDATE_ISSUE_BODY = [[
mutation($id: ID!, $body: String!) {
  updateIssue(input: { id: $id, body: $body }) {
    issue { id }
  }
}
]]

-- Reactions: GraphQL takes a single subjectId + content (enum). Works
-- against any Reactable (PR/issue body, IssueComment, PullRequestReview,
-- PullRequestReviewComment) -- no per-type endpoints, no reaction-id
-- lookup for removal. ReactionContent enum values arrive as JSON
-- strings via the -f flag and are coerced server-side.
local ADD_REACTION = [[
mutation($subjectId: ID!, $content: ReactionContent!) {
  addReaction(input: { subjectId: $subjectId, content: $content }) {
    reaction { content }
  }
}
]]

local REMOVE_REACTION = [[
mutation($subjectId: ID!, $content: ReactionContent!) {
  removeReaction(input: { subjectId: $subjectId, content: $content }) {
    reaction { content }
  }
}
]]

-- Run a graphql mutation. `vars` is `{ key = value }`; strings are passed
-- via -f, everything else via -F. Callback `(response, err)` runs on the
-- main loop.
local function run_mutation(query, vars, callback)
  local args = { 'gh', 'api', 'graphql', '-f', 'query=' .. query }
  for k, v in pairs(vars or {}) do
    if type(v) == 'string' then
      table.insert(args, '-f')
      table.insert(args, k .. '=' .. v)
    else
      table.insert(args, '-F')
      table.insert(args, k .. '=' .. tostring(v))
    end
  end
  vim.system(args, { text = true }, function(out)
    vim.schedule(function()
      if out.code ~= 0 then
        callback(nil, out.stderr ~= '' and out.stderr or ('gh exited ' .. tostring(out.code)))
        return
      end
      local resp = decode_json(out.stdout)
      if resp and resp.errors then
        callback(nil, vim.inspect(resp.errors))
        return
      end
      callback(resp)
    end)
  end)
end

function M.add_comment(subject_id, body, callback)
  run_mutation(ADD_COMMENT, { subjectId = subject_id, body = body }, callback)
end
function M.update_comment(id, body, callback)
  run_mutation(UPDATE_ISSUE_COMMENT, { id = id, body = body }, callback)
end
function M.update_review(id, body, callback)
  run_mutation(UPDATE_PR_REVIEW, { id = id, body = body }, callback)
end
function M.delete_comment(id, callback)
  run_mutation(DELETE_ISSUE_COMMENT, { id = id }, callback)
end
function M.delete_review(id, callback)
  run_mutation(DELETE_PR_REVIEW, { id = id }, callback)
end
function M.update_pr_body(id, body, callback)
  run_mutation(UPDATE_PR_BODY, { id = id, body = body }, callback)
end
function M.update_issue_body(id, body, callback)
  run_mutation(UPDATE_ISSUE_BODY, { id = id, body = body }, callback)
end

function M.add_reaction(subject_id, content, callback)
  run_mutation(ADD_REACTION, { subjectId = subject_id, content = content }, callback)
end
function M.remove_reaction(subject_id, content, callback)
  run_mutation(REMOVE_REACTION, { subjectId = subject_id, content = content }, callback)
end

-- Hover-popup support: who-reacted lookup. We don't pull this into the
-- main timeline fetch because per-reaction-group reactor lists explode
-- the response size on heavy PRs (8 groups × N users × M comments).
-- On-demand on hover keeps the timeline-render fetch lean.
--
-- Reactable is an interface; node(id:) returns Node. The fragment
-- spread `... on Reactable` resolves on any concrete type that
-- implements both Node + Reactable (Issue, PullRequest, IssueComment,
-- PullRequestReview, PullRequestReviewComment) — which covers every
-- subject id we'd ever pass here.
--
-- `reactors.nodes` is `[Reactor]`, a union of User/Bot/Mannequin/
-- Organization. A single `... on User { login }` returns `{}` for
-- non-User reactors (notably Bots, which react surprisingly often),
-- so we enumerate all four union members. Every concrete type
-- exposes `login`, so the Lua extractor only checks `u.login`.
local REACTORS_QUERY = [[
query($id: ID!) {
  node(id: $id) {
    ... on Reactable {
      reactionGroups {
        content
        reactors(first: 50) {
          totalCount
          nodes {
            __typename
            ... on User         { login }
            ... on Bot          { login }
            ... on Mannequin    { login }
            ... on Organization { login }
          }
        }
      }
    }
  }
}
]]

-- Returns a map of `content -> { logins = {...}, total = N }` in the
-- callback. `logins` is capped at 50 (per the query); `total` carries
-- the true count so the consumer can render an "... and X more" line.
-- Per-commit details for the hover-card popup. Used when the user
-- hovers a `https://github.com/.../commit/<sha>` URL inside a
-- comment body (the markdown renderer rewrites those URLs to the
-- octopunk-commit-hover:// scheme so dispatch + hover route here).
-- Cached per-sha on the View so re-hovering is instant.
local COMMIT_QUERY = [[
query($org: String!, $repo: String!, $oid: GitObjectID!) {
  repository(owner: $org, name: $repo) {
    object(oid: $oid) {
      ... on Commit {
        oid
        abbreviatedOid
        messageHeadline
        messageBody
        committedDate
        author { name email user { login } }
        url
      }
    }
  }
}
]]

function M.fetch_commit(org, repo, sha, callback)
  local args = { 'gh', 'api', 'graphql',
    '-f', 'query=' .. COMMIT_QUERY,
    '-f', 'org='  .. org,
    '-f', 'repo=' .. repo,
    '-f', 'oid='  .. sha }
  vim.system(args, { text = true }, function(out)
    vim.schedule(function()
      if out.code ~= 0 then
        callback(nil, out.stderr ~= '' and out.stderr or ('gh exited ' .. tostring(out.code)))
        return
      end
      local resp = decode_json(out.stdout)
      if resp and resp.errors then
        callback(nil, vim.inspect(resp.errors))
        return
      end
      local c = resp and resp.data and resp.data.repository and resp.data.repository.object
      if not c then callback({}); return end
      callback({
        sha     = c.oid,
        short   = c.abbreviatedOid or (c.oid and c.oid:sub(1, 7)),
        subject = c.messageHeadline or '',
        body    = c.messageBody or '',
        date    = c.committedDate,
        author  = (c.author and c.author.user and c.author.user.login)
                  or (c.author and c.author.name)
                  or '?',
        url     = c.url,
      })
    end)
  end)
end

-- Lightweight PR/issue lookup used by the in-body `#NNNN` hover
-- popup. Mirrors the desktop's "preview on hover" — title, state,
-- author, a body excerpt, label list, comment count. Issues and PRs
-- share `issueOrPullRequest`; the `__typename` discriminates.
local ISSUE_HOVER_QUERY = [[
query($org: String!, $repo: String!, $number: Int!) {
  repository(owner: $org, name: $repo) {
    issueOrPullRequest(number: $number) {
      __typename
      ... on Issue {
        number
        title
        state
        body
        url
        createdAt
        author { login }
        comments { totalCount }
        labels(first: 10) { nodes { name color } }
      }
      ... on PullRequest {
        number
        title
        state
        isDraft
        body
        url
        createdAt
        author { login }
        comments { totalCount }
        labels(first: 10) { nodes { name color } }
        baseRefName
        headRefName
      }
    }
  }
}
]]

function M.fetch_issue(org, repo, number, callback)
  local args = { 'gh', 'api', 'graphql',
    '-f', 'query='  .. ISSUE_HOVER_QUERY,
    '-f', 'org='    .. org,
    '-f', 'repo='   .. repo,
    '-F', 'number=' .. tostring(number) }
  vim.system(args, { text = true }, function(out)
    vim.schedule(function()
      if out.code ~= 0 then
        callback(nil, out.stderr ~= '' and out.stderr or ('gh exited ' .. tostring(out.code)))
        return
      end
      local resp = decode_json(out.stdout)
      if resp and resp.errors then
        callback(nil, vim.inspect(resp.errors))
        return
      end
      local n = resp and resp.data and resp.data.repository
                and resp.data.repository.issueOrPullRequest
      if not n then callback({}); return end
      local kind = n.__typename == 'PullRequest' and 'pr' or 'issue'
      local labels = {}
      for _, lab in ipairs(n.labels and n.labels.nodes or {}) do
        table.insert(labels, { name = lab.name, color = lab.color })
      end
      callback({
        kind     = kind,
        number   = n.number,
        title    = n.title or '',
        state    = n.state,
        is_draft = n.isDraft and true or false,
        body     = n.body or '',
        url      = n.url,
        date     = n.createdAt,
        author   = (n.author and n.author.login) or '?',
        comments = (n.comments and n.comments.totalCount) or 0,
        labels   = labels,
        base     = n.baseRefName,
        head     = n.headRefName,
      })
    end)
  end)
end

-- Profile lookup for the hover-card popup. The GraphQL `user(login:)`
-- query alone returns null + an error for any login that's actually
-- an organization (e.g. `@isovalent-ariane` is an org), so we query
-- BOTH `user(login:)` and `organization(login:)` and use whichever
-- resolves. Either field returning null is fine — GraphQL surfaces
-- a `Could not resolve` error in the partial response, but the
-- non-null sibling still arrives. We tolerate `errors` as long as
-- `data` carries at least one match.
--
-- Bots, mannequins, and EnterpriseUserAccounts aren't directly
-- queryable by login on either field; those return null on both
-- and the popup is suppressed (acceptable -- bot profile cards
-- are sparse anyway). Cached per-login in the View regardless of
-- type, so re-hover is instant.
local USER_QUERY = [[
query($login: String!) {
  user(login: $login) {
    login
    name
    bio
    company
    location
    websiteUrl
    url
    followers { totalCount }
    repositories(privacy: PUBLIC) { totalCount }
  }
  organization(login: $login) {
    login
    name
    description
    location
    websiteUrl
    url
    membersWithRole { totalCount }
    repositories(privacy: PUBLIC) { totalCount }
  }
}
]]

-- GitHub team mention `@org/slug`. Used for CODEOWNERS-style group
-- mentions and team review requests. organization.team(slug:)
-- returns a Team node whose fields we render in the hover popup.
local TEAM_QUERY = [[
query($org: String!, $slug: String!) {
  organization(login: $org) {
    team(slug: $slug) {
      slug
      name
      description
      url
      members { totalCount }
    }
  }
}
]]

function M.fetch_user(login, callback)
  -- A `/` in the login means it's an `@org/team-slug` team mention,
  -- not a user / org. Route to the team query instead.
  if login:find('/', 1, true) then
    local org, slug = login:match('^([^/]+)/([^/]+)$')
    if not (org and slug) then callback({}); return end
    local args = { 'gh', 'api', 'graphql',
      '-f', 'query=' .. TEAM_QUERY,
      '-f', 'org=' .. org,
      '-f', 'slug=' .. slug }
    vim.system(args, { text = true }, function(out)
      vim.schedule(function()
        if out.code ~= 0 then
          callback(nil, out.stderr ~= '' and out.stderr
                  or ('gh exited ' .. tostring(out.code)))
          return
        end
        local resp = decode_json(out.stdout)
        local team = resp and resp.data and resp.data.organization
                     and resp.data.organization.team
        if not team then
          if resp and resp.errors then
            callback(nil, vim.inspect(resp.errors))
          else
            callback({})
          end
          return
        end
        callback({
          kind    = 'team',
          login   = org .. '/' .. team.slug,
          name    = team.name,
          bio     = team.description,
          url     = team.url,
          members = (team.members and team.members.totalCount) or 0,
          org     = org,
          slug    = team.slug,
        })
      end)
    end)
    return
  end

  local args = { 'gh', 'api', 'graphql',
    '-f', 'query=' .. USER_QUERY,
    '-f', 'login=' .. login }
  vim.system(args, { text = true }, function(out)
    vim.schedule(function()
      -- gh exits non-zero whenever the GraphQL response carries any
      -- `errors`, even if `data` still has one populated field. That
      -- is the *expected* case here: a real user makes the
      -- `organization(login:)` half error out and vice versa. So we
      -- always parse stdout first and only surface the exit code if
      -- there is genuinely no usable data.
      local resp = decode_json(out.stdout)
      local u   = resp and resp.data and resp.data.user
      local org = resp and resp.data and resp.data.organization
      if not (u or org) then
        if out.code ~= 0 then
          callback(nil, out.stderr ~= '' and out.stderr
                  or ('gh exited ' .. tostring(out.code)))
        elseif resp and resp.errors then
          callback(nil, vim.inspect(resp.errors))
        else
          callback({})
        end
        return
      end
      if u then
        callback({
          kind         = 'user',
          login        = u.login,
          name         = u.name,
          bio          = u.bio,
          company      = u.company,
          location     = u.location,
          website      = u.websiteUrl,
          url          = u.url,
          followers    = (u.followers and u.followers.totalCount) or 0,
          public_repos = (u.repositories and u.repositories.totalCount) or 0,
        })
      else
        callback({
          kind         = 'org',
          login        = org.login,
          name         = org.name,
          bio          = org.description,
          location     = org.location,
          website      = org.websiteUrl,
          url          = org.url,
          members      = (org.membersWithRole and org.membersWithRole.totalCount) or 0,
          public_repos = (org.repositories and org.repositories.totalCount) or 0,
        })
      end
    end)
  end)
end

function M.fetch_reactors(subject_id, callback)
  local args = { 'gh', 'api', 'graphql',
    '-f', 'query=' .. REACTORS_QUERY,
    '-f', 'id=' .. subject_id }
  vim.system(args, { text = true }, function(out)
    vim.schedule(function()
      if out.code ~= 0 then
        callback(nil, out.stderr ~= '' and out.stderr or ('gh exited ' .. tostring(out.code)))
        return
      end
      local resp = decode_json(out.stdout)
      if resp and resp.errors then
        callback(nil, vim.inspect(resp.errors))
        return
      end
      local node = resp and resp.data and resp.data.node
      if not (node and node.reactionGroups) then
        callback({}); return
      end
      local out_map = {}
      for _, g in ipairs(node.reactionGroups) do
        if g.content and g.reactors then
          local logins = {}
          for _, u in ipairs(g.reactors.nodes or {}) do
            if u.login then table.insert(logins, u.login) end
          end
          out_map[g.content] = {
            logins = logins,
            total  = g.reactors.totalCount or #logins,
          }
        end
      end
      callback(out_map)
    end)
  end)
end

-- ----- Assignee / Label / Reviewer pickers + mutations -------------
--
-- These power the omnibar action subcommands (assignees-add / -remove,
-- labels-add / -remove, reviewers-add / -remove). The fetchers return
-- the universe of pickable items; mutations apply the change.
--
-- We mix REST and GraphQL deliberately:
--   * REST `/assignees` is what github.com itself uses for the
--     "assign someone" dropdown — collaborators + org members + recent
--     participants. There is no GraphQL equivalent that hits exactly
--     the same set.
--   * REST `/labels` returns name+color in one call (GraphQL repo
--     labels need a query roundtrip through the repo node).
--   * GraphQL mutations take node ids (returned in REST responses as
--     `node_id`), so we pass those through.
--   * Reviewer REMOVAL only exists as REST DELETE
--     `/pulls/N/requested_reviewers` with `reviewers[]=login`.
--     GraphQL has `requestReviews` for set-replacement but no
--     symmetric remove. REST keeps the implementation simple.

local function rest(method, path, params, callback)
  -- gh api supports method via -X. Params: list of "k=v" / "k[]=v"
  -- strings appended as -f / -F flags. For DELETE bodies, gh sends
  -- params as the JSON body when -X is set.
  local args = { 'gh', 'api', '-X', method, path }
  for _, p in ipairs(params or {}) do
    table.insert(args, '-f')
    table.insert(args, p)
  end
  vim.system(args, { text = true }, function(out)
    vim.schedule(function()
      if out.code ~= 0 then
        callback(nil, out.stderr ~= '' and out.stderr or ('gh exited ' .. out.code))
        return
      end
      callback(decode_json(out.stdout))
    end)
  end)
end

-- REST GET with --paginate so we don't truncate at 100 items.
local function rest_paged(path, callback)
  vim.system({ 'gh', 'api', '--paginate', path }, { text = true }, function(out)
    vim.schedule(function()
      if out.code ~= 0 then
        callback(nil, out.stderr ~= '' and out.stderr or ('gh exited ' .. out.code))
        return
      end
      callback(decode_json(out.stdout))
    end)
  end)
end

-- Repo's assignable users (login + node_id) — what github.com's
-- assignee dropdown surfaces.
function M.fetch_assignable_users(org, repo, callback)
  rest_paged(string.format('/repos/%s/%s/assignees?per_page=100', org, repo),
    function(data, err)
      if err or not data then callback(nil, err); return end
      local out = {}
      for _, u in ipairs(data) do
        table.insert(out, { login = u.login, node_id = u.node_id })
      end
      callback(out)
    end)
end

-- Repo's full label set (name + color + node_id).
function M.fetch_labels(org, repo, callback)
  rest_paged(string.format('/repos/%s/%s/labels?per_page=100', org, repo),
    function(data, err)
      if err or not data then callback(nil, err); return end
      local out = {}
      for _, l in ipairs(data) do
        table.insert(out, { name = l.name, color = l.color, node_id = l.node_id })
      end
      callback(out)
    end)
end

-- Repo's review-requestable users (collaborators with read access). We
-- piggy-back on the GraphQL `assignableUsers` connection — it's the
-- same population GitHub allows for review requests.
local ASSIGNABLE_USERS_QUERY = [[
query($org: String!, $repo: String!, $cursor: String) {
  repository(owner: $org, name: $repo) {
    assignableUsers(first: 100, after: $cursor) {
      pageInfo { hasNextPage endCursor }
      nodes { id login }
    }
  }
}
]]

function M.fetch_reviewable_users(org, repo, callback)
  local out = {}
  local function page(cursor)
    local vars = { org = org, repo = repo }
    if cursor then vars.cursor = cursor end
    -- Manually run because the helper doesn't carry a cursor parameter
    -- type cleanly (string vs nil).
    local args = {
      'gh', 'api', 'graphql',
      '-f', 'query=' .. ASSIGNABLE_USERS_QUERY,
      '-f', 'org=' .. org,
      '-f', 'repo=' .. repo,
    }
    if cursor then
      table.insert(args, '-f'); table.insert(args, 'cursor=' .. cursor)
    end
    vim.system(args, { text = true }, function(o)
      vim.schedule(function()
        if o.code ~= 0 then
          callback(nil, o.stderr ~= '' and o.stderr or 'gh failed')
          return
        end
        local resp = decode_json(o.stdout)
        local conn = resp and resp.data and resp.data.repository
                    and resp.data.repository.assignableUsers
        for _, u in ipairs((conn and conn.nodes) or {}) do
          table.insert(out, { login = u.login, node_id = u.id })
        end
        if conn and conn.pageInfo and conn.pageInfo.hasNextPage then
          page(conn.pageInfo.endCursor)
        else
          callback(out)
        end
      end)
    end)
  end
  page(nil)
end

-- Helper: build a JSON array literal from a list of strings. Used to
-- inline node-id lists into mutation queries (gh CLI's -f / -F flags
-- don't natively serialize Lua arrays as GraphQL list variables, and
-- node ids come from GitHub so injection isn't a concern).
local function json_string_array(strs)
  local parts = {}
  for _, s in ipairs(strs) do
    table.insert(parts, string.format('%q', s))
  end
  return '[' .. table.concat(parts, ',') .. ']'
end

function M.add_assignees(pr_id, user_node_ids, callback)
  local q = string.format([[
mutation($id: ID!) {
  addAssigneesToAssignable(input: {
    assignableId: $id, assigneeIds: %s
  }) { clientMutationId }
}
]], json_string_array(user_node_ids))
  run_mutation(q, { id = pr_id }, callback)
end

function M.remove_assignees(pr_id, user_node_ids, callback)
  local q = string.format([[
mutation($id: ID!) {
  removeAssigneesFromAssignable(input: {
    assignableId: $id, assigneeIds: %s
  }) { clientMutationId }
}
]], json_string_array(user_node_ids))
  run_mutation(q, { id = pr_id }, callback)
end

function M.add_labels(labelable_id, label_node_ids, callback)
  local q = string.format([[
mutation($id: ID!) {
  addLabelsToLabelable(input: {
    labelableId: $id, labelIds: %s
  }) { clientMutationId }
}
]], json_string_array(label_node_ids))
  run_mutation(q, { id = labelable_id }, callback)
end

function M.remove_labels(labelable_id, label_node_ids, callback)
  local q = string.format([[
mutation($id: ID!) {
  removeLabelsFromLabelable(input: {
    labelableId: $id, labelIds: %s
  }) { clientMutationId }
}
]], json_string_array(label_node_ids))
  run_mutation(q, { id = labelable_id }, callback)
end

-- Request reviews. `union = true` ADDS to the existing set (the
-- alternative is a hard set-replace, which would clobber other
-- reviewers' pending requests).
function M.request_reviewers(pr_id, user_node_ids, callback)
  local q = string.format([[
mutation($id: ID!) {
  requestReviews(input: {
    pullRequestId: $id, userIds: %s, union: true
  }) { clientMutationId }
}
]], json_string_array(user_node_ids))
  run_mutation(q, { id = pr_id }, callback)
end

-- Remove a requested reviewer. GraphQL has no symmetric mutation for
-- this; REST DELETE on /pulls/N/requested_reviewers is the documented
-- path. Removing a reviewer who already submitted a review is allowed
-- — it just clears the pending re-request; the review history stays.
function M.remove_requested_reviewer(org, repo, number, login, callback)
  rest('DELETE',
    string.format('/repos/%s/%s/pulls/%d/requested_reviewers', org, repo, number),
    { 'reviewers[]=' .. login },
    callback)
end

-- Test hooks
M._normalize = normalize
M._normalize_events = normalize_events
M._QUERY = QUERY

return M
