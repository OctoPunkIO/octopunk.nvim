-- GraphQL queries and mutations specific to review mode. The base PR
-- view's sources.lua already pulls timeline items; this module fetches
-- the fields we deliberately deferred from there:
--
--   * commits (sha, message, author, date)
--   * head/base SHAs and merge-base (so the local diff matches the API)
--   * review threads with the diff_hunk + side + line + start_line +
--     original_commit_id fields needed for chunk matching
--   * the viewer's PENDING review (if any) and its draft comments
--
-- All fetches are async via `vim.system`; mutations use the same shape
-- as the base sources module (and rely on `gh api graphql` for the
-- viewer's auth/token).

local Reactions = require('octopunk.reactions')

local M = {}

local function decode(stdout)
  if not stdout or stdout == '' then return nil end
  local ok, parsed = pcall(vim.json.decode, stdout, { luanil = { object = true } })
  if not ok then return nil end
  return parsed
end

local function run_query(query, vars, callback)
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
      local resp = decode(out.stdout)
      if resp and resp.errors then
        callback(nil, vim.inspect(resp.errors))
        return
      end
      callback(resp)
    end)
  end)
end

-- ----- PR meta + commits + threads + pending review -----------------
--
-- Single round-trip: everything review mode needs to bootstrap. The
-- caller refreshes by re-fetching this whole bundle; the cost is one
-- API call per refresh, predictable and easy to reason about.

local META_QUERY = [[
query($org: String!, $repo: String!, $number: Int!) {
  viewer { login }
  repository(owner: $org, name: $repo) {
    pullRequest(number: $number) {
      id
      number
      headRefName
      baseRefName
      headRefOid
      baseRefOid
      mergeCommit { oid }
      commits(first: 100) {
        pageInfo { endCursor hasNextPage }
        nodes {
          commit {
            oid
            abbreviatedOid
            messageHeadline
            messageBody
            committedDate
            author { name user { login } }
          }
        }
      }
      reviews(first: 50, states: [PENDING]) {
        nodes {
          id
          author { login }
          state
          body
          createdAt
        }
      }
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
              path
              line
              originalLine
              startLine
              originalStartLine
              originalCommit { oid }
              commit { oid }
              state
              pullRequestReview { id }
              viewerCanUpdate
              viewerCanDelete
              reactionGroups { content viewerHasReacted users { totalCount } }
            }
          }
        }
      }
    }
  }
}
]]

local function normalize_meta(response, viewer_login)
  if not response or not response.data or not response.data.repository
      or not response.data.repository.pullRequest then
    return nil, 'unexpected response shape'
  end
  local pr = response.data.repository.pullRequest

  local commits = {}
  for _, n in ipairs((pr.commits and pr.commits.nodes) or {}) do
    local c = n.commit
    if c then
      table.insert(commits, {
        sha     = c.oid,
        short   = c.abbreviatedOid,
        subject = c.messageHeadline or '',
        body    = c.messageBody or '',
        date    = c.committedDate,
        author  = (c.author and c.author.user and c.author.user.login)
                   or (c.author and c.author.name)
                   or '?',
      })
    end
  end

  local threads = {}
  for _, t in ipairs((pr.reviewThreads and pr.reviewThreads.nodes) or {}) do
    local raw_comments = (t.comments and t.comments.nodes) or {}
    if #raw_comments > 0 then
      local root = raw_comments[1]
      local comments = {}
      for _, c in ipairs(raw_comments) do
        table.insert(comments, {
          id            = c.id,
          author        = (c.author and c.author.login) or '?',
          body          = c.body or '',
          created_at    = c.createdAt,
          url           = c.url,
          state         = c.state,
          review_id     = c.pullRequestReview and c.pullRequestReview.id,
          can_update    = c.viewerCanUpdate or false,
          can_delete    = c.viewerCanDelete or false,
          is_pending    = c.state == 'PENDING',
          reactions     = Reactions.normalize(c.reactionGroups),
        })
      end
      table.insert(threads, {
        id                  = t.id,
        is_resolved         = t.isResolved or false,
        is_outdated         = t.isOutdated or false,
        path                = t.path,
        line                = t.line,
        start_line          = t.startLine,
        original_line       = t.originalLine,
        original_start_line = t.originalStartLine,
        side                = t.diffSide or 'RIGHT',
        diff_hunk           = root.diffHunk or '',
        original_commit_id  = root.originalCommit and root.originalCommit.oid,
        head_commit_id      = root.commit and root.commit.oid,
        comments            = comments,
        root_id             = root.id,
      })
    end
  end

  -- Pick the viewer's pending review if one exists. There's at most
  -- one per (viewer, PR) on GitHub.
  local pending = nil
  for _, r in ipairs((pr.reviews and pr.reviews.nodes) or {}) do
    if r.state == 'PENDING' and r.author and r.author.login == viewer_login then
      pending = {
        id         = r.id,
        body       = r.body or '',
        created_at = r.createdAt,
      }
      break
    end
  end

  return {
    pr_id      = pr.id,
    number     = pr.number,
    head_ref   = pr.headRefName,
    base_ref   = pr.baseRefName,
    head_sha   = pr.headRefOid,
    base_sha   = pr.baseRefOid,
    commits    = commits,
    threads    = threads,
    pending    = pending,    -- nil when no active session
    viewer     = viewer_login,
  }
end

-- Per-connection follow-up queries for pagination. The initial
-- META_QUERY fetches the first page (up to 100 items) of commits and
-- reviewThreads; if either has hasNextPage we fire follow-ups and
-- mutate the original response in-place before normalize.
local COMMITS_PAGE_QUERY = [[
query($org: String!, $repo: String!, $number: Int!, $after: String) {
  repository(owner: $org, name: $repo) {
    pullRequest(number: $number) {
      commits(first: 100, after: $after) {
        pageInfo { endCursor hasNextPage }
        nodes {
          commit {
            oid abbreviatedOid messageHeadline messageBody committedDate
            author { name user { login } }
          }
        }
      }
    }
  }
}
]]

local THREADS_PAGE_QUERY = [[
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
              path line originalLine startLine originalStartLine
              originalCommit { oid } commit { oid }
              state pullRequestReview { id }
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

-- Per-thread comment pagination via `node(id:)`. Same shape as the
-- view-side query but uses review-mode's comment fields plus
-- reactionGroups for the focused thread pane footer.
local THREAD_COMMENTS_PAGE_QUERY = [[
query($id: ID!, $after: String) {
  node(id: $id) {
    ... on PullRequestReviewThread {
      comments(first: 50, after: $after) {
        pageInfo { endCursor hasNextPage }
        nodes {
          id author { login } body createdAt url diffHunk
          path line originalLine startLine originalStartLine
          originalCommit { oid } commit { oid }
          state pullRequestReview { id }
          viewerCanUpdate viewerCanDelete
          reactionGroups { content viewerHasReacted users { totalCount } }
        }
      }
    }
  }
}
]]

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

function M.fetch_meta(org, repo, number, callback)
  run_query(META_QUERY, { org = org, repo = repo, number = number }, function(resp, err)
    if err then callback(nil, err); return end
    local pr = resp and resp.data and resp.data.repository
               and resp.data.repository.pullRequest
    if not pr then callback(nil, 'unexpected response shape'); return end

    local first_err = nil
    local function fail(e)
      if first_err then return end
      first_err = e; callback(nil, e)
    end

    -- Second-stage: per-thread comment pagination.
    local function paginate_thread_comments(then_normalize)
      if first_err then return end
      local thread_nodes = (pr.reviewThreads and pr.reviewThreads.nodes) or {}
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
            run_query(THREAD_COMMENTS_PAGE_QUERY, pv, function(r, perr)
              if perr then cb(nil, nil, perr); return end
              local conn = r.data and r.data.node and r.data.node.comments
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
        local viewer_login = resp.data and resp.data.viewer and resp.data.viewer.login
        local data, derr = normalize_meta(resp, viewer_login)
        if derr then callback(nil, derr); return end
        callback(data)
      end)
    end

    local pending = 0
    local function done()
      if first_err then return end
      pending = pending - 1
      if pending == 0 then finalize() end
    end

    if pr.commits and pr.commits.pageInfo and pr.commits.pageInfo.hasNextPage then
      pending = pending + 1
      paginate(function(after, cb)
        local pv = { org = org, repo = repo, number = number, after = after }
        run_query(COMMITS_PAGE_QUERY, pv, function(r, perr)
          if perr then cb(nil, nil, perr); return end
          local conn = r.data.repository.pullRequest.commits
          cb(conn.nodes, conn.pageInfo)
        end)
      end, pr.commits.pageInfo.endCursor, function(more_nodes, perr)
        if perr then fail(perr); return end
        for _, n in ipairs(more_nodes) do
          table.insert(pr.commits.nodes, n)
        end
        done()
      end)
    end

    if pr.reviewThreads and pr.reviewThreads.pageInfo
        and pr.reviewThreads.pageInfo.hasNextPage then
      pending = pending + 1
      paginate(function(after, cb)
        local pv = { org = org, repo = repo, number = number, after = after }
        run_query(THREADS_PAGE_QUERY, pv, function(r, perr)
          if perr then cb(nil, nil, perr); return end
          local conn = r.data.repository.pullRequest.reviewThreads
          cb(conn.nodes, conn.pageInfo)
        end)
      end, pr.reviewThreads.pageInfo.endCursor, function(more_nodes, perr)
        if perr then fail(perr); return end
        for _, n in ipairs(more_nodes) do
          table.insert(pr.reviewThreads.nodes, n)
        end
        done()
      end)
    end

    if pending == 0 then finalize() end
  end)
end

-- ----- Mutations ----------------------------------------------------

local ADD_REVIEW = [[
mutation($prId: ID!) {
  addPullRequestReview(input: { pullRequestId: $prId, event: PENDING }) {
    pullRequestReview { id state }
  }
}
]]

local SUBMIT_REVIEW = [[
mutation($id: ID!, $event: PullRequestReviewEvent!, $body: String!) {
  submitPullRequestReview(input: { pullRequestReviewId: $id, event: $event, body: $body }) {
    pullRequestReview { id state }
  }
}
]]

local DISCARD_REVIEW = [[
mutation($id: ID!) {
  deletePullRequestReview(input: { pullRequestReviewId: $id }) {
    pullRequestReview { id }
  }
}
]]

-- Add a NEW thread (a comment on a previously-uncommented line). When
-- a pending review exists we attach the comment to it via pullRequestReviewId
-- so it's PENDING; otherwise we use a single-comment review and submit
-- it as COMMENT (the path GitHub reserves for "drop a comment without
-- a review session").
local ADD_REVIEW_THREAD = [[
mutation(
  $prId: ID!,
  $reviewId: ID,
  $body: String!,
  $path: String!,
  $line: Int!,
  $startLine: Int,
  $side: DiffSide!,
  $startSide: DiffSide
) {
  addPullRequestReviewThread(input: {
    pullRequestId: $prId,
    pullRequestReviewId: $reviewId,
    body: $body,
    path: $path,
    line: $line,
    startLine: $startLine,
    side: $side,
    startSide: $startSide
  }) {
    thread { id }
  }
}
]]

-- Reply to an existing thread.
local ADD_REVIEW_COMMENT_REPLY = [[
mutation($threadId: ID!, $body: String!) {
  addPullRequestReviewThreadReply(input: {
    pullRequestReviewThreadId: $threadId,
    body: $body
  }) {
    comment { id }
  }
}
]]

local UPDATE_REVIEW_COMMENT = [[
mutation($id: ID!, $body: String!) {
  updatePullRequestReviewComment(input: {
    pullRequestReviewCommentId: $id, body: $body
  }) {
    pullRequestReviewComment { id }
  }
}
]]

local DELETE_REVIEW_COMMENT = [[
mutation($id: ID!) {
  deletePullRequestReviewComment(input: {
    id: $id
  }) {
    pullRequestReview { id }
  }
}
]]

local RESOLVE_THREAD = [[
mutation($id: ID!) {
  resolveReviewThread(input: { threadId: $id }) {
    thread { id isResolved }
  }
}
]]

local UNRESOLVE_THREAD = [[
mutation($id: ID!) {
  unresolveReviewThread(input: { threadId: $id }) {
    thread { id isResolved }
  }
}
]]

local function run_mutation(query, vars, callback)
  run_query(query, vars, callback)
end

function M.add_review(pr_id, callback)
  run_mutation(ADD_REVIEW, { prId = pr_id }, callback)
end

function M.submit_review(review_id, event, body, callback)
  run_mutation(SUBMIT_REVIEW,
    { id = review_id, event = event, body = body or '' }, callback)
end

function M.discard_review(review_id, callback)
  run_mutation(DISCARD_REVIEW, { id = review_id }, callback)
end

function M.add_thread(args, callback)
  -- args: { prId, reviewId(opt), body, path, line, startLine(opt),
  --         side, startSide(opt) }
  run_mutation(ADD_REVIEW_THREAD, args, callback)
end

function M.reply(thread_id, body, callback)
  run_mutation(ADD_REVIEW_COMMENT_REPLY,
    { threadId = thread_id, body = body }, callback)
end

function M.update_comment(id, body, callback)
  run_mutation(UPDATE_REVIEW_COMMENT, { id = id, body = body }, callback)
end

function M.delete_comment(id, callback)
  run_mutation(DELETE_REVIEW_COMMENT, { id = id }, callback)
end

function M.resolve_thread(id, callback)
  run_mutation(RESOLVE_THREAD, { id = id }, callback)
end

function M.unresolve_thread(id, callback)
  run_mutation(UNRESOLVE_THREAD, { id = id }, callback)
end

M._normalize_meta = normalize_meta
M._META_QUERY     = META_QUERY

return M
