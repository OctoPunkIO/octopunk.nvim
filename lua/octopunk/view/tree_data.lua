-- Build the side-tree node structure for a PR or issue view. Pure: takes
-- a normalized view_data, returns the nested node table the generic Tree
-- component consumes.
--
-- v1 sections (subset of the desktop IssueSidebar; deferred items tracked
-- in CLAUDE.md):
--   Status, Branches (PR only), Labels, Assignees, Reviewers (PR only),
--   Participants.
local Sources = require('octopunk.view.sources')
local Timeago = require('octopunk.view.timeago')
local Icons   = require('octopunk.icons')
local Labels  = require('octopunk.labels')

local M = {}

-- Reviewer state -> single status icon. Rendered as `<icon>  @<login>`
-- so the icon always occupies column 0 of each reviewer row regardless
-- of username length; the trailing word was dropped because it could
-- not be column-aligned without padding to the longest login.
--   ✓ approved   ✗ changes requested   ◯ commented
--   ─ dismissed  ○ requested / pending
local function reviewer_state_icon(state)
  state = state or ''
  if state == 'APPROVED'          then return Icons.get('review.approved')  end
  if state == 'CHANGES_REQUESTED' then return Icons.get('review.changes')   end
  if state == 'COMMENTED'         then return Icons.get('review.commented') end
  if state == 'DISMISSED'         then return Icons.get('review.dismissed') end
  -- REQUESTED / PENDING share `○`: there's no Nerd Font glyph that
  -- reads as "awaiting"; the empty circle is universal Unicode and
  -- renders identically with or without a Nerd Font.
  if state == 'REQUESTED'         then return '○' end
  if state == 'PENDING'           then return '○' end
  return '·'
end

local function mergeable_text(m)
  if m == true  then return 'yes'     end
  if m == false then return 'NO'      end
  return 'unknown'
end

-- Check state → glyph + highlight group. Handles both shapes:
--   * workflow (Actions) — uses .conclusion / .status
--   * status (legacy commit-status app, e.g. Codecov) — uses .state
-- Mirrors the review-state colors so success reads green / failure
-- red / pending muted regardless of source.
local function check_state_parts(c)
  if c.kind == 'status' then
    if c.state == 'SUCCESS' then
      return Icons.get('status.success'), 'OctopunkReviewApproved'
    end
    if c.state == 'FAILURE' or c.state == 'ERROR' then
      return Icons.get('status.failure'), 'OctopunkReviewChanges'
    end
    -- PENDING / EXPECTED / unknown -> pending.
    return Icons.get('status.pending'), 'OctopunkReviewNeutral'
  end
  if c.conclusion == 'SUCCESS' or c.conclusion == 'NEUTRAL' then
    return Icons.get('status.success'), 'OctopunkReviewApproved'
  end
  if c.conclusion == 'FAILURE' or c.conclusion == 'TIMED_OUT'
      or c.conclusion == 'STARTUP_FAILURE' then
    return Icons.get('status.failure'), 'OctopunkReviewChanges'
  end
  if c.conclusion == 'CANCELLED' then
    return Icons.get('status.cancelled'), 'OctopunkReviewNeutral'
  end
  if c.conclusion == 'SKIPPED' then
    return Icons.get('status.skipped'), 'OctopunkReviewNeutral'
  end
  -- No conclusion yet -> in-progress / queued / requested / waiting.
  return Icons.get('status.pending'), 'OctopunkReviewNeutral'
end

local function mergeable_icon(m)
  if m == true  then return 'mergeable.yes'     end
  if m == false then return 'mergeable.no'      end
  return 'mergeable.unknown'
end

local function unique_logins(data)
  local seen, out = {}, {}
  local function add(login)
    if not login or login == '' or seen[login] then return end
    seen[login] = true
    table.insert(out, login)
  end
  add(data.author)
  for _, ev in ipairs(data.events or data.comments or {}) do add(ev.author) end
  return out
end

local function none_if_empty(children)
  if #children == 0 then
    table.insert(children, { label = '(none)' })
  end
  return children
end

function M.build(data)
  if not data then
    return { { label = 'loading...' } }
  end

  local nodes = {}

  -- Status
  local status_children = {
    {
      label = data.state or '?',
      icon  = data.is_draft and 'state.draft' or ('state.' .. (data.state or 'open')),
    },
  }
  -- Mergeable is meaningful only for open PRs. Closed/merged PRs have it
  -- as null in the API and "unknown" is not useful information.
  if data.kind == 'pr' and data.state == 'open' then
    table.insert(status_children, {
      label = 'Mergeable: ' .. mergeable_text(data.mergeable),
      icon  = mergeable_icon(data.mergeable),
    })
  end
  table.insert(nodes, {
    label = 'Status', icon = 'status', children = status_children,
  })

  -- Branches (PR-only)
  if data.kind == 'pr' and data.head_ref and data.base_ref then
    table.insert(nodes, {
      label = 'Branches', icon = 'branches',
      children = {
        { label = string.format('%s ← %s', data.base_ref, data.head_ref) },
      },
    })
  end

  -- Labels — rendered as GitHub-style colored pills via Labels.pill_node.
  -- Each child carries hl_ranges that the Tree component paints into
  -- per-label highlight groups (created on demand from l.color).
  local label_children = {}
  for _, l in ipairs(data.labels or {}) do
    table.insert(label_children, Labels.pill_node(l.name or '?', l.color))
  end
  table.insert(nodes, {
    label = 'Labels', icon = 'labels',
    children = none_if_empty(label_children),
  })

  -- Assignees
  local assignee_children = {}
  for _, a in ipairs(data.assignees or {}) do
    table.insert(assignee_children, { label = '@' .. a, user = a })
  end
  table.insert(nodes, {
    label = 'Assignees', icon = 'assignees',
    children = none_if_empty(assignee_children),
  })

  -- Reviewers (PR-only). Roster combines latestReviews (one entry
  -- per author with final state) and reviewRequests (still pending).
  -- Re-requested reviewers show as REQUESTED so the user knows the
  -- ball is in that reviewer's court regardless of their prior state.
  if data.kind == 'pr' then
    local rev_children = {}
    for _, r in ipairs(data.reviewers or {}) do
      table.insert(rev_children, {
        label = string.format('%s  @%s', reviewer_state_icon(r.state), r.login),
        user  = r.login,
      })
    end
    -- Backwards compat: if the source didn't provide reviewers (e.g.
    -- old fixture / partial fetch), fall back to requested_reviewers
    -- so empty PRs still show the requested-reviewer list. Same
    -- icon-first shape so the column alignment matches reviewers
    -- with explicit state.
    if #rev_children == 0 then
      for _, r in ipairs(data.requested_reviewers or {}) do
        table.insert(rev_children, {
          label = string.format('○  @%s', r),
          user  = r,
        })
      end
    end
    table.insert(nodes, {
      label = 'Reviewers', icon = 'reviewers',
      children = none_if_empty(rev_children),
    })
  end

  -- Participants (derived from author + comment authors)
  local part_children = {}
  for _, login in ipairs(unique_logins(data)) do
    table.insert(part_children, { label = '@' .. login, user = login })
  end
  table.insert(nodes, {
    label = 'Participants', icon = 'participants',
    children = none_if_empty(part_children),
  })

  -- Events (synthesized "opened" + comments + reviews; inline review
  -- comments are deferred to review mode). Renamed from "Comments" to
  -- "Events" once reviews and other timeline items started showing up
  -- here — we expect to grow this to label/assign/closed/reopened
  -- events later, all under the same root. Each leaf carries its
  -- 1-indexed event_index so the tree on_select can scroll the
  -- conversation pane to the corresponding box.
  --
  -- Layout: `<icon> @<author>  <action>  <ago>`. The icon is colored
  -- via per-state hl groups: green for approved, red for changes
  -- requested, grey for plain comments / reviews-with-no-state.
  local event_children = {}
  for i, ev in ipairs(Sources.all_events(data)) do
    local action, icon_name, icon_hl
    if ev.kind == 'review' then
      local state = (ev.state or ''):upper()
      action = 'review: ' .. ((ev.state or ''):gsub('_', ' '):lower())
      if state == 'APPROVED' then
        icon_name, icon_hl = 'review.approved', 'OctopunkReviewApproved'
      elseif state == 'CHANGES_REQUESTED' then
        icon_name, icon_hl = 'review.changes',  'OctopunkReviewChanges'
      elseif state == 'COMMENTED' then
        icon_name, icon_hl = 'review.commented', 'OctopunkReviewNeutral'
      elseif state == 'DISMISSED' then
        icon_name, icon_hl = 'review.dismissed', 'OctopunkReviewNeutral'
      else
        icon_name, icon_hl = 'review.commented', 'OctopunkReviewNeutral'
      end
    elseif ev.kind == 'opened' then
      action = 'opened'
      icon_name = 'event.opened'
      -- No special color: opened is informational, not a review verdict.
    else
      action = 'commented'
      icon_name = 'event.comment'
    end

    local icon_str = Icons.get(icon_name)
    local label    = string.format('%s @%s %s %s',
      icon_str, ev.author or '?', action, Timeago.format(ev.created_at))
    local hl_ranges
    if icon_hl then
      hl_ranges = { { start = 0, ['end'] = #icon_str, hl = icon_hl } }
    end
    table.insert(event_children, {
      label     = label,
      hl_ranges = hl_ranges,
      data      = { event_index = i },
      url       = 'octopunk-tree://event',
    })
  end
  table.insert(nodes, {
    -- Section is "Events" (open-ended bucket for any timeline item),
    -- but the icon stays the comment bubble — most events here are
    -- still comments, so it reads more naturally than a generic list
    -- glyph.
    label = 'Events', icon = 'comments',
    children = none_if_empty(event_children),
  })

  -- Checks (PR-only). Combines GitHub Actions workflow runs and
  -- legacy commit-statuses (Codecov / Sentry / Vercel / Renovate /
  -- Circle / etc.) into one section. Pinned at the BOTTOM of the
  -- tree so the more frequently-scanned sections (Status, Branches,
  -- Reviewers, Events) don't have to scroll past it. Each leaf
  -- carries the run / target URL on `node.url` so the Tree component
  -- emits an OSC 8 hyperlink AND the per-leaf on_select opens it in
  -- the browser on click / <CR>.
  if data.kind == 'pr' then
    local check_children = {}
    for _, c in ipairs(data.checks or {}) do
      local glyph, hl = check_state_parts(c)
      local label = string.format('%s  %s', glyph, c.name or '?')
      local target_url = c.url
      table.insert(check_children, {
        label     = label,
        hl_ranges = { { start = 0, ['end'] = #glyph, hl = hl } },
        url       = target_url,
        data      = { kind = 'check', check_kind = c.kind,
                      name = c.name, status = c.status,
                      conclusion = c.conclusion, state = c.state,
                      url = target_url },
        on_select = function()
          if target_url and target_url ~= '' then pcall(vim.ui.open, target_url) end
        end,
      })
    end
    table.insert(nodes, {
      label = 'Checks', icon = 'actions',
      children = none_if_empty(check_children),
    })
  end

  return nodes
end

return M
