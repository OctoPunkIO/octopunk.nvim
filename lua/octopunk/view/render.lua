-- Render the right pane: a framed two-line header box on top, then a
-- bulleted vertical-rail-connected timeline below (no outer frame). Each
-- timeline event is exposed as a `boxes` range so the view can apply a
-- cycling background highlight per event.
local Icons      = require('octopunk.icons')
local Box        = require('octopunk.view.box')
local Timeago    = require('octopunk.view.timeago')
local Sources    = require('octopunk.view.sources')
local Markdown   = require('octopunk.markdown')
local Reactions  = require('octopunk.reactions')
local IconButton = require('octopunk.view.icon_button')
local Labels     = require('octopunk.labels')
local TextHL     = require('octopunk.text_hl')

local M = {}

local MIN_WIDTH = 40
local MAX_WIDTH = 100

-- Returns (pill_text, hl_body, hl_cap) for a PR/issue state. Pill body
-- uses the uppercase state word (matches the previous `[OPEN]` style
-- and stays loud against the colored pill background); the hl groups
-- are the pre-defined per-state highlights set up in view/init.lua.
local function state_pill_parts(data)
  local s = (data.state or 'open'):lower()
  if data.kind == 'pr' and data.is_draft then
    return 'DRAFT', 'OctopunkStateDraft', 'OctopunkStateDraftCap'
  elseif s == 'merged' then
    return 'MERGED', 'OctopunkStateMerged', 'OctopunkStateMergedCap'
  elseif s == 'closed' then
    return 'CLOSED', 'OctopunkStateClosed', 'OctopunkStateClosedCap'
  end
  return 'OPEN', 'OctopunkStateOpen', 'OctopunkStateOpenCap'
end

local function kind_label(data)
  return data.kind == 'pr' and 'PR' or 'IS'
end

local function review_action(state)
  local s = (state or ''):lower()
  -- Stateful glyph (✓ / ✗ / ◯) sits to the LEFT of the action text. The
  -- bullet at the rail position separately conveys "this is a review."
  --
  -- COMMENTED reads as "left a review" rather than "commented" so the
  -- timeline distinguishes a review submission (a verdict-bearing
  -- event with potential inline threads) from a plain top-level
  -- IssueComment, which already shows up as "commented".
  if s == 'approved'           then return Icons.get('review.approved')   .. ' approved'           end
  if s == 'changes_requested'  then return Icons.get('review.changes')    .. ' requested changes'  end
  if s == 'commented'          then return Icons.get('review.commented')  .. ' left a review'      end
  if s == 'dismissed'          then return Icons.get('review.dismissed')  .. ' dismissed review'    end
  return 'review: ' .. s
end

-- The character at the start of an event row ("rail dot"). When icons
-- are enabled, an event-kind-specific glyph replaces the plain bullet:
-- review events all share one glyph so the rail reads "this is a
-- review activity row" at a glance, with the per-state cue inline.
local function event_bullet(ev)
  if not Icons.enabled() then
    return Icons.get('bullet')
  end
  if ev.kind == 'review'  then return Icons.get('event.review')  end
  if ev.kind == 'opened'  then return Icons.get('event.opened')  end
  if ev.kind == 'comment' then return Icons.get('event.comment') end
  return Icons.get('bullet')
end

local function event_action(ev)
  if ev.kind == 'review' then return review_action(ev.state) end
  if ev.kind == 'opened' then return 'opened'                end
  return 'commented'
end

-- Reactions row: `👍 3  ❤️ 1  🙂` (always with the trailing
-- "add reaction" smiley, so a comment with no current reactions is
-- still addable). Built via IconButton.compose so the byte-coord URL
-- math is shared with the header action-buttons row; one URL per
-- segment so each emoji + count and the picker affordance are
-- independently clickable / hyperlinked.
--
-- URL scheme:
--   octopunk-reaction://<comment_id>/<CONTENT_ENUM>
--   octopunk-reaction://<comment_id>/+pick      (the picker affordance)
local function reactions_row(ev)
  local buttons = {}
  for _, r in ipairs(ev.reactions or {}) do
    table.insert(buttons, {
      glyph = string.format('%s %d', Reactions.glyph(r.content), r.count),
      url   = 'octopunk-reaction://' .. ev.id .. '/' .. r.content,
    })
  end
  table.insert(buttons, {
    glyph = Icons.get('reaction.add'),
    url   = 'octopunk-reaction://' .. ev.id .. '/+pick',
  })
  local row = IconButton.compose(buttons)
  return row.text, row.links
end

-- Header action buttons appended to each card's header line: edit,
-- quote-reply, delete. Visibility per event:
--   * opened: edit (if can_update), quote, NO delete (can't delete the body)
--   * comment / review / review_comment: edit (if can_update), quote, delete (if can_delete)
--   * pending review-comment drafts: edit (if can_update), no quote (nothing to quote), no delete (review_discard owns it)
--
-- Returns the composed segment ({ text, links, width }) or nil when
-- no buttons apply (defensive: a comment with no permissions and a
-- pending flag would shed every button).
local function header_actions(ev)
  if not ev.id then return nil end
  local can_edit   = ev.can_update or false
  local can_quote  = not ev.is_pending
  local can_delete = (ev.kind ~= 'opened') and (ev.can_delete or false)
                     and (not ev.is_pending)
  -- Use table.insert (rather than `cond and ... or nil` slots in a
  -- table literal) because Lua's ipairs stops at the first nil; an
  -- inline-nil middle button would silently truncate the list.
  local buttons = {}
  if can_edit then
    table.insert(buttons, {
      glyph = Icons.get('action.edit'),
      url   = 'octopunk-action://' .. ev.id .. '/edit',
    })
  end
  if can_quote then
    table.insert(buttons, {
      glyph = Icons.get('action.quote'),
      url   = 'octopunk-action://' .. ev.id .. '/quote',
    })
  end
  if can_delete then
    table.insert(buttons, {
      glyph = Icons.get('action.delete'),
      url   = 'octopunk-action://' .. ev.id .. '/delete',
    })
  end
  local row = IconButton.compose(buttons)
  if row.width == 0 then return nil end
  return row
end

-- Append an `actions` segment to the existing `header_text`, padded
-- with `gap` spaces. Returns the new header line + the list of
-- byte-coord link entries (already shifted into line-relative coords)
-- to push into the global `links` list. Pure, no Neovim API.
local function header_with_actions(header_text, actions, gap)
  if not actions then return header_text, {} end
  gap = gap or '    '   -- 4-space breathing room
  local offset = #header_text + #gap
  local line   = header_text .. gap .. actions.text
  local links  = {}
  for _, lk in ipairs(actions.links) do
    table.insert(links, {
      start_col = lk.start_col + offset,
      end_col   = lk.end_col   + offset,
      url       = lk.url,
    })
  end
  return line, links
end

-- Append a reactions row to the timeline pane. `indent` is the byte
-- string to put before the row (rail prefix + any extra nesting); the
-- gap-rail (a bare `│` row above) keeps the row visually attached to
-- the comment body without being hugged by it. Pending review-comment
-- drafts can't be reacted to -- skip the row entirely for them.
--
-- Reactions are rendered INSIDE the event's box range so the bg
-- highlight + fold envelope cover them; callers therefore call this
-- BEFORE pushing the box close. The pushed row index is recorded in
-- `footer_rows` so the consumer can paint it with the same H1 color
-- as the event header (the row reads as a "footer" to the card).
local function append_reactions(out, links, footer_rows, ev, indent, gap_rail, kind)
  if ev.is_pending then return end
  -- Skip when the event has no id (test fixtures, partial data); the
  -- URL builder needs an id to encode the click target.
  if not ev.id then return end
  local row_text, row_links = reactions_row(ev)
  if gap_rail then table.insert(out, gap_rail) end
  table.insert(out, indent .. row_text)
  local row = #out - 1   -- 0-indexed
  local indent_bytes = #indent
  for _, lk in ipairs(row_links) do
    table.insert(links, {
      row       = row,
      start_col = lk.start_col + indent_bytes,
      end_col   = lk.end_col   + indent_bytes,
      url       = lk.url,
    })
  end
  table.insert(footer_rows, { row = #out, kind = kind })
end

local function event_header_line(ev, now)
  return string.format('@%s  %s  ·  %s',
    ev.author or '?', event_action(ev), Timeago.format(ev.created_at, now))
end

-- Per-comment header for inline review-thread comments. The first
-- comment in a thread reads as "commented"; subsequent comments are
-- "replied" so the thread chain reads naturally.
local function review_comment_header(c, idx, now)
  local action = (idx == 1) and 'commented' or 'replied'
  return string.format('@%s  %s  ·  %s',
    c.author or '?', action, Timeago.format(c.created_at, now))
end

-- Truncate a `diff_hunk` to the last N lines (the commented line +
-- some context above) and produce display-ready lines for the diff
-- snippet box. Mirrors the desktop's snippet shape: drop the leading
-- @@ header (we render our own file label on the row above), keep
-- the +/-/space prefix as-is so colors / readability match.
--
-- N comes from `context_above + (line - start_line + 1)`. The desktop
-- uses 4 context lines above the commented anchor; we follow that.
local CONTEXT_ABOVE = 4

local function snippet_lines(diff_hunk, line, start_line)
  if not diff_hunk or diff_hunk == '' then return {} end
  local raw = vim.split(diff_hunk, '\n', { plain = true })
  -- Drop the @@ header and any blank trailers. We re-emit our own
  -- `@@` summary line later so the header stays consistent across
  -- snippet sources (REST diff_hunk vs synthesized).
  local body = {}
  for _, l in ipairs(raw) do
    if l ~= '' and l:sub(1, 2) ~= '@@' then table.insert(body, l) end
  end
  if #body == 0 then return {} end
  local span = 1
  if start_line and line and line >= start_line then
    span = (line - start_line) + 1
  end
  local n = math.min(#body, CONTEXT_ABOVE + span)
  local picked = {}
  for i = #body - n + 1, #body do
    table.insert(picked, body[i])
  end
  return picked
end

-- Build a "@@ -<old> +<new> @@"-style summary for the snippet header.
-- Multi-line comments get a range; single-line a single number.
local function snippet_range_label(thread)
  local s = thread.start_line or thread.line or thread.original_line or 0
  local e = thread.line or thread.original_line or s
  if s == 0 and e == 0 then return '' end
  if s == e then return string.format('line %d', e) end
  return string.format('lines %d-%d', s, e)
end

local function header_section(data, inner, now)
  -- org/repo wedged between state and kind so the title carries enough
  -- context to be unambiguous when multiple PR views are open.
  --
  -- Layout: `<state-pill> <repo>/<repo> <PR|IS> #<n> <title>`. The
  -- pill embeds NBSP padding inside its caps (see Labels.pill_named)
  -- so wrap_text treats it as one indivisible word; sitting at the
  -- start of the title means it always lands on the first wrapped
  -- line, which is where its hl_ranges anchor.
  local repo_id = string.format('%s/%s', data.org or '?', data.repo or '?')
  local state_text, hl_body, hl_cap = state_pill_parts(data)
  local pill = Labels.pill_named(state_text, hl_body, hl_cap)

  local title = string.format('%s %s %s #%d  %s',
    pill.label, repo_id, kind_label(data),
    data.number or 0, data.title or '')
  local title_lines = Box.wrap_text(title, inner)

  local lines = {}
  for _, l in ipairs(title_lines) do table.insert(lines, l) end

  -- hl_ranges anchor at column 0 of the first wrapped line — pill is
  -- the very first word in the title.
  local hl_ranges = {}
  for _, r in ipairs(pill.hl_ranges or {}) do
    table.insert(hl_ranges, {
      row       = 0,
      start_col = r.start,
      end_col   = r['end'],
      hl        = r.hl,
    })
  end

  -- Second header line: author · (branches) · ago, joined with middle dots.
  local meta = { '@' .. (data.author or '?') }
  if data.kind == 'pr' and data.head_ref and data.base_ref then
    table.insert(meta, string.format('%s %s %s',
      data.head_ref, Icons.get('arrow_right'), data.base_ref))
  end
  table.insert(meta, Timeago.format(data.created_at, now))
  table.insert(lines, table.concat(meta, '  ·  '))

  return lines, #title_lines, hl_ranges
end

-- Build the conversation pane content. `total_width` is the header box
-- width in columns. `collapsed` is an optional set { [id] = true } used
-- by the View's custom-fold mechanism: collapsed events / threads /
-- review_comments render as a single summary header row instead of
-- their full content. Returns { lines, boxes } where `boxes` is a
-- list of `{ start, end }` line ranges (1-indexed inclusive) marking
-- each event; the view layer applies a cycling highlight group per range.
function M.conversation(data, total_width, now, collapsed)
  total_width = math.min(MAX_WIDTH, math.max(MIN_WIDTH, total_width or 80))
  collapsed = collapsed or {}
  if not data then
    return { lines = { 'loading...' }, boxes = {}, links = {} }
  end

  -- Header now renders without an ASCII frame; the EventHeader bg
  -- highlight (applied by view/init.lua over header_box) carries the
  -- visual delineation. body_inner still reserves space for the
  -- timeline rail prefix `│   ` (4 cells).
  local header_inner = total_width
  local body_inner   = math.max(1, total_width - 4)

  local out = {}
  local header_lines, title_count, header_hl_ranges =
    header_section(data, header_inner, now)
  for _, l in ipairs(header_lines) do
    table.insert(out, l)
  end
  -- 1-indexed inclusive range covering the header rows so the view
  -- layer can paint them in the EventHeader color.
  local header_box = { start = 1, ['end'] = #out }
  table.insert(out, '')

  -- Helper text: comment mutations + the entry into review mode.
  -- Tracked as a 1-indexed row so the view layer can paint it in
  -- OctopunkHint (default Comment).
  table.insert(out, 'e edit  ·  D delete  ·  a add  ·  q reply  ·  R resolve  ·  r review  ·  gd jump  ·  gR react')
  local hint_row = #out
  table.insert(out, '')

  -- Title rows are clickable in TUIs that support OSC 8 hyperlinks.
  -- They are now the first `title_count` rows of the buffer (0-indexed
  -- 0..title_count-1) since there's no top-corner row above them.
  local links = {}
  if data.url and title_count > 0 then
    for i = 0, title_count - 1 do
      table.insert(links, { row = i, whole_line = true, url = data.url })
    end
  end

  -- Timeline: bullets + rail, no outer frame.
  local rail = Icons.get('rail_v')

  local boxes = {}
  -- Whole-event H1 paint spans (only populated for review events with
  -- threads). See where they are pushed for the rationale.
  local event_envelopes = {}
  -- Reactions row positions ("footer rows"), 1-indexed. Painted by the
  -- consumer with the same H1 color as the event header so the row
  -- reads as a closing bookend to the card.
  local footer_rows = {}
  -- Per-line decorations for diff snippets. Each entry is
  -- { row, kind = 'add' | 'del' | 'context', start_col, end_col }
  -- (0-indexed row, byte-indexed cols) so the consumer can apply
  -- the OctopunkDiffAddLine / OctopunkDiffDelLine bg highlights
  -- inside the snippet box.
  local diff_lines = {}
  -- Per-thread row ranges (1-indexed inclusive) so the consumer can
  -- map ANY row in a thread block (file header, diff snippet, comment
  -- card, resolve marker) back to its parent review_thread. Used to
  -- make actions like `R` (resolve) work from anywhere inside the
  -- thread, not just on a comment card.
  local thread_ranges = {}
  local events = Sources.all_events(data)
  -- Rail prefix (`│   ` or `|   `) added to each body line. Byte length
  -- depends on icons mode (the rail char is 1 vs 3 bytes).
  local rail_prefix = rail .. '   '
  local rail_bytes  = #rail_prefix

  for i, ev in ipairs(events) do
    local start_lnum = #out + 1
    local ev_collapsed = collapsed[ev.id] or false
    -- Header line layout (left-to-right):
    --   *  ▾   @user action · ago    ✎  "  ✗
    --   |  |   |                     +-- header_actions: edit / quote / delete
    --   |  |   +-- user-segment (octopunk-event-header://) for h/l + hover
    --   |  +-- chevron (octopunk-fold://) -- click/<CR> toggles the card fold
    --   +-- kind-specific bullet (review / comment / opened glyph),
    --       sits at col 0 so it aligns with the timeline rail `│`
    --       running between events.
    --
    -- Three URL extmarks per row (fold + user + each action) plus the
    -- whole-line GitHub permalink as a fallback for gx. Chevron flips
    -- to ▸ when the event is collapsed.
    local bullet    = event_bullet(ev)
    local chevron   = ev_collapsed
      and Icons.get('fold.collapsed') or Icons.get('fold.toggle')
    local user_text = event_header_line(ev, now)
    local header_text = string.format('%s %s  %s', bullet, chevron, user_text)
    local actions = header_actions(ev)
    local header_line, action_links = header_with_actions(header_text, actions)
    table.insert(out, header_line)
    if ev.url then
      table.insert(links, { row = start_lnum - 1, whole_line = true, url = ev.url })
    end
    if ev.id then
      local chev_start = #bullet + 1   -- bullet + 1-space gap
      table.insert(links, {
        row       = start_lnum - 1,
        start_col = chev_start,
        end_col   = chev_start + #chevron,
        url       = 'octopunk-fold-recursive://' .. ev.id,
      })
      local user_start = chev_start + #chevron + 2   -- chevron + 2-space gap
      table.insert(links, {
        row       = start_lnum - 1,
        start_col = user_start,
        end_col   = user_start + #user_text,
        url       = 'octopunk-event-header://' .. ev.id,
      })
    end
    for _, lk in ipairs(action_links) do
      table.insert(links, {
        row       = start_lnum - 1,
        start_col = lk.start_col,
        end_col   = lk.end_col,
        url       = lk.url,
      })
    end

    if ev_collapsed then
      -- Skip body, reactions, and ANY threads under this event. The
      -- box covers just the header row so cursor-at-header still
      -- resolves to this event for action dispatch.
      table.insert(boxes, { start = start_lnum, ['end'] = #out, kind = ev.kind })
      if i < #events then
        table.insert(out, rail)
      end
      goto continue_event
    end

    local md = (ev.body and ev.body ~= '')
      and Markdown.render_body(ev.body, { ctx = { org = data.org, repo = data.repo }, wrap = body_inner })
      or { lines = {}, links = {} }

    -- Empty review body collapses to just the header line; we used to
    -- emit "(no review summary)" but it was noise. The reviewer's state
    -- in the header already says everything (e.g. "approved").
    local body_lines = md.lines

    if #body_lines > 0 then
      table.insert(out, rail)
      local body_first_row = #out  -- 0-indexed row of the next line we push
      for _, l in ipairs(body_lines) do
        table.insert(out, rail_prefix .. l)
      end
      -- Translate body links from md-relative coords to conv-buffer coords.
      for _, lk in ipairs(md.links) do
        table.insert(links, {
          row       = body_first_row + lk.row,
          start_col = lk.start_col + rail_bytes,
          end_col   = lk.end_col   + rail_bytes,
          url       = lk.url,
        })
      end
    end

    -- Reactions row sits inside the box so the EventBg highlight
    -- covers it. The gap-rail above it visually separates the
    -- metadata from the body without detaching it.
    append_reactions(out, links, footer_rows, ev, rail_prefix, rail, ev.kind)

    -- Close the review header / body's box BEFORE emitting any inline
    -- thread blocks. The box stays bounded to the review's own header
    -- and body so cursor lookup (find first matching box) returns the
    -- inner review_comment card on thread-comment rows, NOT the parent
    -- review.
    table.insert(boxes, { start = start_lnum, ['end'] = #out, kind = ev.kind })

    if ev.kind == 'review' and ev.threads and #ev.threads > 0 then
      -- Divider width (used for inter-thread separators) is just the
      -- pane's body inner. We don't frame the diff anymore — too many
      -- alignment edge cases with terminal width / ambiwidth — so a
      -- horizontal rule between threads is the only "frame" left.
      local divider_width = math.max(20, body_inner - 4)

      for ti, thread in ipairs(ev.threads) do
        -- Inter-thread separator (and review-body → first-thread
        -- separator): a horizontal divider so distinct discussions
        -- read as distinct sections rather than running together.
        table.insert(out, rail)
        if ti > 1 or #body_lines > 0 then
          table.insert(out, rail_prefix .. string.rep('┄', divider_width))
          table.insert(out, rail)
        end

        -- Track the thread's row range from the file header onward.
        -- Used by the consumer to dispatch thread-level actions (e.g.
        -- R to resolve) from any row in the block, not just comment
        -- cards. The range covers header + snippet + comments +
        -- resolve marker.
        local thread_start = #out + 1
        local thread_collapsed = collapsed[thread.id] or false

        -- Thread header decoration: chevron (fold toggle) + file
        -- path + line range + flags. The chevron flips to ▸ when the
        -- thread is collapsed.
        local flags = {}
        if thread.is_resolved then table.insert(flags, 'RESOLVED') end
        if thread.is_outdated then table.insert(flags, 'OUTDATED') end
        local flag_text = #flags > 0 and ('  [' .. table.concat(flags, ' ') .. ']') or ''
        local thread_chevron = thread_collapsed
          and Icons.get('fold.collapsed') or Icons.get('fold.toggle')
        table.insert(out, rail_prefix .. string.format('%s %s  %s%s',
          thread_chevron,
          thread.path or '?', snippet_range_label(thread), flag_text))
        -- Whole-line URL (navigates to the file diff) -- fallback for
        -- clicks anywhere outside the chevron.
        table.insert(links, {
          row        = #out - 1,
          whole_line = true,
          url        = 'octopunk-thread://navigate',
        })
        -- Chevron fold-toggle button.
        if thread.id then
          local chev_start = #rail_prefix
          table.insert(links, {
            row       = #out - 1,
            start_col = chev_start,
            end_col   = chev_start + #thread_chevron,
            url       = 'octopunk-fold-recursive://' .. thread.id,
          })
        end

        if thread_collapsed then
          -- Skip diff snippet AND all comments. Close the thread
          -- range at the header row and continue to the next thread.
          table.insert(thread_ranges, {
            start     = thread_start,
            ['end']   = #out,
            thread_id = thread.id,
            review_id = ev.id,
            closed    = false,    -- our custom collapse, not vim fold
          })
          goto continue_thread
        end

        -- Diff snippet: plain lines (no frame) prefixed with rail and a
        -- 2-space indent, preserving the +/-/space diff column. Each
        -- `+`/`-` line gets a `diff_lines` entry so the consumer can
        -- apply OctopunkDiffAddLine / OctopunkDiffDelLine bg highlights
        -- to the content range. No gap rail between the file header
        -- and the snippet — the file header row reads as a section
        -- title via Header hi and the snippet is its content; a blank
        -- rail in between would split that visual unit.
        local snippet = snippet_lines(thread.diff_hunk, thread.line, thread.start_line)
        if #snippet > 0 then
          local indent = '  '   -- 2-space indent under the file header
          local content_start_bytes = #rail_prefix + #indent
          for _, sl in ipairs(snippet) do
            table.insert(out, rail_prefix .. indent .. sl)
            local first = sl:sub(1, 1)
            local kind  = (first == '+' and 'add') or (first == '-' and 'del') or 'context'
            if kind ~= 'context' then
              table.insert(diff_lines, {
                row       = #out - 1,
                kind      = kind,
                start_col = content_start_bytes,
                end_col   = content_start_bytes + #sl,
              })
            end
          end
        end

        -- Per-comment cards: each emits its own box. Indent one rail
        -- deeper than the parent review's body so the visual chain
        -- reads as "this comment lives under the review event."
        local thread_prefix = rail_prefix .. '  '   -- two extra spaces of nesting

        -- Single blank row between the diff snippet and the first
        -- comment so the conversation reads as visually distinct from
        -- the code it discusses. The line is padded past
        -- body_indent_col so the H2 thread overlay paints reliably
        -- (extmarks with start_col >= line length can paint
        -- inconsistently across nvim versions).
        if #snippet > 0 and thread.comments and #thread.comments > 0 then
          table.insert(out, thread_prefix)
        end

        for ci, c in ipairs(thread.comments or {}) do
          if ci > 1 then
            table.insert(out, thread_prefix .. rail)
          end
          local card_start = #out + 1
          local card_collapsed = collapsed[c.id] or false
          -- Same `bullet + chevron + user + actions` layout as the
          -- top-level event headers, indented by thread_prefix for
          -- nested visual chaining. Bullet keeps the comment glyph
          -- at the rail node so review_comment cards still read as
          -- comments inside the discussion thread.
          local rc_bullet    = event_bullet({ kind = 'comment' })
          local rc_chevron   = card_collapsed
            and Icons.get('fold.collapsed') or Icons.get('fold.toggle')
          local rc_user_text = review_comment_header(c, ci, now)
          local rc_header_text = thread_prefix
            .. string.format('%s %s  %s', rc_bullet, rc_chevron, rc_user_text)
          local rc_actions = header_actions(c)
          local rc_line, rc_action_links = header_with_actions(rc_header_text, rc_actions)
          table.insert(out, rc_line)
          if c.url then
            table.insert(links, { row = card_start - 1, whole_line = true, url = c.url })
          end
          if c.id then
            local rc_chev_start = #thread_prefix + #rc_bullet + 1
            table.insert(links, {
              row       = card_start - 1,
              start_col = rc_chev_start,
              end_col   = rc_chev_start + #rc_chevron,
              url       = 'octopunk-fold://' .. c.id,
            })
            local rc_user_start = rc_chev_start + #rc_chevron + 2
            table.insert(links, {
              row       = card_start - 1,
              start_col = rc_user_start,
              end_col   = rc_user_start + #rc_user_text,
              url       = 'octopunk-event-header://' .. c.id,
            })
          end
          for _, lk in ipairs(rc_action_links) do
            table.insert(links, {
              row       = card_start - 1,
              start_col = lk.start_col,
              end_col   = lk.end_col,
              url       = lk.url,
            })
          end
          if not card_collapsed then
            local cmd = (c.body and c.body ~= '')
              and Markdown.render_body(c.body, {
                ctx = { org = data.org, repo = data.repo },
                wrap = math.max(20, body_inner - 4),
              })
              or { lines = {}, links = {} }
            if #cmd.lines > 0 then
              table.insert(out, thread_prefix .. rail)
              local body_first_row = #out
              for _, l in ipairs(cmd.lines) do
                table.insert(out, thread_prefix .. rail .. '   ' .. l)
              end
              for _, lk in ipairs(cmd.links) do
                table.insert(links, {
                  row       = body_first_row + lk.row,
                  start_col = lk.start_col + #(thread_prefix .. rail .. '   '),
                  end_col   = lk.end_col   + #(thread_prefix .. rail .. '   '),
                  url       = lk.url,
                })
              end
            end
            -- Reactions row inside the comment card. Indent matches
            -- the body indent; gap rail is at the same nesting level.
            append_reactions(out, links, footer_rows, c,
              thread_prefix .. rail .. '   ',
              thread_prefix .. rail,
              'review_comment')
          end
          table.insert(boxes, {
            start  = card_start,
            ['end'] = #out,
            kind   = 'review_comment',
          })
        end

        table.insert(thread_ranges, {
          start     = thread_start,
          ['end']   = #out,
          thread_id = thread.id,
          review_id = ev.id,
          closed    = false,    -- our custom collapse, not vim fold
        })
        ::continue_thread::
      end
      -- Trailing rail row inside the envelope. Sits AFTER the last
      -- thread (so it's outside thread_ranges → no H2 overlay) but
      -- BEFORE the envelope close → the parent H1 paints it. Reads
      -- as a one-row visual margin between the last review comment
      -- and the next timeline event.
      table.insert(out, rail)
      -- Whole-event H1 envelope. Paint-only span used to fill H1 across
      -- the parent review's body PLUS its threads + inter-thread gaps,
      -- so the leftmost rail and the gap rows read as part of the same
      -- container. Distinct from `boxes` because the boxes array drives
      -- cursor lookup and folds, where extending the parent through
      -- threads would steamroll the inner review_comment cards.
      table.insert(event_envelopes, { start = start_lnum, ['end'] = #out, kind = ev.kind })
    end

    -- Inter-event separator: a rail-only line OUTSIDE any box so the
    -- rail stays continuous without bg color bleeding across events.
    if i < #events then
      table.insert(out, rail)
    end
    ::continue_event::
  end

  -- Append @username highlights as a final pass. Picks up mentions in
  -- event headers AND in markdown bodies; same paint everywhere so the
  -- visual cue for "this is someone" reads consistently.
  local hl_ranges = header_hl_ranges or {}
  for _, m in ipairs(TextHL.find_user_mentions(out)) do
    table.insert(hl_ranges, {
      row       = m.row,
      start_col = m.start_col,
      end_col   = m.end_col,
      hl        = 'OctopunkUser',
    })
  end

  return {
    lines            = out,
    boxes            = boxes,
    links            = links,
    diff_lines       = diff_lines,
    thread_ranges    = thread_ranges,
    event_envelopes  = event_envelopes,
    footer_rows      = footer_rows,
    header_box       = header_box,
    hint_row         = hint_row,
    hl_ranges        = hl_ranges,
    body_indent_col  = rail_bytes,
  }
end

-- Render a single review thread as a stack of comment blocks shaped
-- like the timeline event blocks: bullet + rail + soft-wrapped body,
-- with each comment's row range exposed so the consumer can paint
-- OctopunkEventHeader / OctopunkEventBg per block and identify which
-- comment the cursor is on.
--
-- Pending review comments get a `[PENDING]` tag in the header so they
-- read as drafts rather than posted comments.
--
-- Returns { lines, boxes, links, header_box, comment_rows } where
-- comment_rows is { [comment_id] = { start, end } } (1-indexed).
function M.thread(thread, total_width, opts)
  total_width = math.min(MAX_WIDTH, math.max(MIN_WIDTH, total_width or 80))
  opts = opts or {}
  local now = opts.now
  local ctx = opts.ctx or {}

  local body_inner = math.max(1, total_width - 4)
  local rail = Icons.get('rail_v')
  local rail_prefix = rail .. '   '
  local rail_bytes  = #rail_prefix

  local out = {}

  -- One-line header so the user knows what they're looking at: file
  -- path + anchored line, plus resolution flags. Rendered like the
  -- top-of-conversation header (highlighted via OctopunkEventHeader
  -- by the consumer over the returned header_box range).
  local flags = {}
  if thread.is_resolved then table.insert(flags, 'RESOLVED') end
  if thread.is_outdated then table.insert(flags, 'OUTDATED') end
  local flag_text = #flags > 0 and (' [' .. table.concat(flags, ' ') .. ']') or ''
  -- Position indicator (i/n) when this thread is one of several at the
  -- same line. Single-thread anchors omit it to avoid noise.
  local pos = opts.position
  local multi = pos and pos.total and pos.total > 1
  local pos_text = ''
  if multi then
    pos_text = string.format('  (thread %d of %d on this line)', pos.index or 1, pos.total)
  end
  local where = string.format('%s:%d', thread.path or '?', thread.line or thread.original_line or 0)
  table.insert(out, where .. flag_text .. pos_text)
  local header_box = { start = 1, ['end'] = #out }

  -- Hint row matching the timeline pane. Cycle keys appear only when
  -- there's somewhere to cycle to.
  table.insert(out, '')
  local resolve_label = thread.is_resolved and 'unresolve' or 'resolve'
  local hint = 'e edit  ·  D delete  ·  a add  ·  r reply  ·  R '
    .. resolve_label .. '  ·  q close'
  if multi then
    hint = hint .. '  ·  ] next thread  ·  [ prev thread'
  end
  table.insert(out, hint)
  local hint_row = #out
  table.insert(out, '')

  local boxes = {}
  local links = {}
  local footer_rows = {}
  local comment_rows = {}

  for i, c in ipairs(thread.comments or {}) do
    local start_lnum = #out + 1
    local action = c.is_pending and 'draft' or 'commented'
    local header = string.format('%s  @%s  %s  ·  %s%s',
      Icons.enabled() and Icons.get('event.comment') or Icons.get('bullet'),
      c.author or '?',
      action,
      Timeago.format(c.created_at, now),
      c.is_pending and '  [PENDING]' or '')
    table.insert(out, header)
    if c.url then
      table.insert(links, { row = start_lnum - 1, whole_line = true, url = c.url })
    end

    local md = (c.body and c.body ~= '')
      and Markdown.render_body(c.body, { ctx = ctx, wrap = body_inner })
      or { lines = {}, links = {} }

    if #md.lines > 0 then
      table.insert(out, rail)
      local body_first_row = #out  -- 0-indexed row of the next push
      for _, l in ipairs(md.lines) do
        table.insert(out, rail_prefix .. l)
      end
      for _, lk in ipairs(md.links) do
        table.insert(links, {
          row       = body_first_row + lk.row,
          start_col = lk.start_col + rail_bytes,
          end_col   = lk.end_col   + rail_bytes,
          url       = lk.url,
        })
      end
    end

    append_reactions(out, links, footer_rows, c, rail_prefix, rail, 'comment')

    local end_lnum = #out
    table.insert(boxes, { start = start_lnum, ['end'] = end_lnum, kind = 'comment' })
    comment_rows[c.id] = { start = start_lnum, ['end'] = end_lnum }

    -- Inter-comment rail line OUTSIDE the box range so the rail stays
    -- continuous between comments without bg color bleeding across.
    if i < #(thread.comments or {}) then
      table.insert(out, rail)
    end
  end

  -- @username highlights — same paint as the conv pane so a mention
  -- reads consistently whether you're on the timeline or focused on a
  -- single thread.
  local hl_ranges = {}
  for _, m in ipairs(TextHL.find_user_mentions(out)) do
    table.insert(hl_ranges, {
      row       = m.row,
      start_col = m.start_col,
      end_col   = m.end_col,
      hl        = 'OctopunkUser',
    })
  end

  return {
    lines        = out,
    boxes        = boxes,
    links        = links,
    footer_rows  = footer_rows,
    header_box   = header_box,
    hint_row     = hint_row,
    comment_rows = comment_rows,
    hl_ranges    = hl_ranges,
  }
end

-- Test hooks
M._event_header_line = event_header_line
M._header_section    = header_section

return M
