local assert  = require('helpers.assert')
local Icons   = require('octopunk.icons')
local R       = require('octopunk.view.render')
local Timeago = require('octopunk.view.timeago')

local function find_line(lines, pattern)
  for _, l in ipairs(lines) do
    if l:find(pattern) then return l end
  end
  return nil
end

local REF_ISO = '2026-05-06T13:00:00Z'
local FIXED_NOW = Timeago._parse_iso8601(REF_ISO)

describe('octopunk.view.render conversation', function()
  before_each(function()
    Icons._reset()
    Icons.set_mode(false)
  end)

  it('returns a single loading line when data is nil', function()
    local out = R.conversation(nil, 60)
    assert.truthy(find_line(out.lines, 'loading'))
  end)

  it('renders a header box with state, kind, number, title', function()
    local out = R.conversation({
      kind = 'issue', state = 'open', number = 7, title = 'a bug', author = 'lou',
      created_at = '2026-05-06T13:00:00Z',
    }, 80, FIXED_NOW)
    assert.truthy(find_line(out.lines, '%[OPEN%]'))
    assert.truthy(find_line(out.lines, 'IS #7'))
    assert.truthy(find_line(out.lines, 'a bug'))
    -- Second header line: author · ago, joined by middle dots.
    local meta = find_line(out.lines, '@lou')
    assert.truthy(meta)
    assert.contains(meta, '·')
    assert.contains(meta, 'just now')
  end)

  it('shows PR base/head branches AND ago on the second header line', function()
    local out = R.conversation({
      kind = 'pr', state = 'open', number = 1, title = 't', author = 'lou',
      head_ref = 'feat', base_ref = 'main',
      created_at = '2026-05-06T13:00:00Z',
    }, 80, FIXED_NOW)
    local meta = find_line(out.lines, '@lou')
    assert.truthy(meta)
    assert.contains(meta, 'feat')
    assert.contains(meta, 'main')
    assert.contains(meta, 'just now')
  end)

  it('synthesizes an opened event with the description body', function()
    local out = R.conversation({
      kind = 'issue', state = 'open', number = 1, title = 't', author = 'lou',
      body = 'first line\nsecond line',
      created_at = '2026-05-06T13:00:00Z',
      events = {},
    }, 80, FIXED_NOW)
    assert.truthy(find_line(out.lines, '@lou.*opened'))
    assert.truthy(find_line(out.lines, 'first line'))
    assert.truthy(find_line(out.lines, 'second line'))
  end)

  it('renders comments in the timeline with friendly timestamps', function()
    local out = R.conversation({
      kind = 'issue', state = 'open', number = 1, title = 't', author = 'lou',
      body = '', created_at = '2026-05-06T13:00:00Z',
      events = {
        { kind = 'comment', author = 'alice', body = 'thanks',
          created_at = '2026-05-06T12:00:00Z' },
      },
    }, 80, FIXED_NOW)
    assert.truthy(find_line(out.lines, '@alice.*commented'))
    assert.truthy(find_line(out.lines, 'thanks'))
    assert.truthy(find_line(out.lines, '1 hour ago'))
  end)

  it('renders review events with their state in the action position', function()
    local out = R.conversation({
      kind = 'pr', state = 'open', number = 1, title = 't', author = 'lou',
      body = '', created_at = '2026-05-06T13:00:00Z',
      events = {
        { kind = 'review', author = 'alice', state = 'APPROVED',
          body = 'lgtm', created_at = '2026-05-06T12:30:00Z' },
        { kind = 'review', author = 'bob',   state = 'CHANGES_REQUESTED',
          body = '',       created_at = '2026-05-06T12:45:00Z' },
      },
    }, 80, FIXED_NOW)
    assert.truthy(find_line(out.lines, '@alice.*approved'))
    assert.truthy(find_line(out.lines, 'lgtm'))
    assert.truthy(find_line(out.lines, '@bob.*requested changes'))
    -- Empty-body review collapses to the header line; no placeholder body.
    assert.eq(find_line(out.lines, 'no review summary'), nil)
  end)

  it('header rows are exposed via header_box; timeline content follows', function()
    local out = R.conversation({
      kind = 'issue', state = 'open', number = 1, title = 't', author = 'lou',
      body = 'x', created_at = '2026-05-06T13:00:00Z', events = {},
    }, 60, FIXED_NOW)
    -- header_box gives the (1-indexed) inclusive row range that the view
    -- layer paints in the EventHeader color. No ASCII frame anymore.
    assert.truthy(out.header_box)
    assert.truthy(out.header_box.start >= 1)
    assert.truthy(out.header_box['end'] >= out.header_box.start)
    -- A blank line should sit immediately after the header to separate
    -- it from the timeline.
    assert.eq(out.lines[out.header_box['end'] + 1], '')
    -- No box-corner characters anywhere. Lua patterns are byte-wise,
    -- so a `[╭╮╰╯]` character class would false-positive on any
    -- multi-byte char that shares a leading byte (e.g. ▾ U+25BE
    -- shares 0xE2 with U+256D..U+2570). Use plain-text find per char.
    for _, l in ipairs(out.lines) do
      for _, ch in ipairs({ '╭', '╮', '╰', '╯' }) do
        assert.eq(l:find(ch, 1, true), nil, 'unexpected box-corner: ' .. l)
      end
    end
  end)

  it('emits one box range per event', function()
    local out = R.conversation({
      kind = 'pr', state = 'open', number = 1, title = 't', author = 'lou',
      body = 'desc', created_at = '2026-05-06T13:00:00Z',
      events = {
        { kind = 'comment', author = 'alice', body = 'hi', created_at = '2026-05-06T12:00:00Z' },
        { kind = 'review',  author = 'bob',   state = 'APPROVED',
          body = 'lgtm', created_at = '2026-05-06T12:30:00Z' },
      },
    }, 80, FIXED_NOW)
    -- 1 opened + 1 comment + 1 review = 3 boxes
    assert.eq(#out.boxes, 3)
    assert.eq(out.boxes[1].kind, 'opened')
    assert.eq(out.boxes[2].kind, 'comment')
    assert.eq(out.boxes[3].kind, 'review')
    for _, b in ipairs(out.boxes) do
      assert.truthy(b.start <= b['end'])
      assert.truthy(b['end'] <= #out.lines)
    end
  end)

  it('renders review with inline threads as cards', function()
    local out = R.conversation({
      kind = 'pr', state = 'open', number = 3, title = 't',
      author = 'lou', created_at = '2026-05-06T12:00:00Z',
      labels = {}, assignees = {},
      head_ref = 'a', base_ref = 'b',
      events = {
        { kind = 'review', id = 'R1', author = 'rev', state = 'COMMENTED',
          body = 'see notes', created_at = '2026-05-06T12:30:00Z',
          threads = {
            { id = 'T1', is_resolved = false, is_outdated = false,
              path = 'pkg/foo.go', line = 12, start_line = nil,
              side = 'RIGHT',
              diff_hunk = '@@ -10,3 +10,5 @@\n a\n b\n+gamma',
              comments = {
                { kind = 'review_comment', id = 'C1', author = 'rev',
                  body = 'nit here', created_at = '2026-05-06T12:31:00Z',
                  parent = { thread_id = 'T1', review_id = 'R1',
                             path = 'pkg/foo.go', line = 12, side = 'RIGHT' } },
                { kind = 'review_comment', id = 'C2', author = 'aut',
                  body = 'fixed', created_at = '2026-05-06T12:45:00Z',
                  parent = { thread_id = 'T1', review_id = 'R1',
                             path = 'pkg/foo.go', line = 12, side = 'RIGHT' } },
              },
            },
            { id = 'T2', is_resolved = true, is_outdated = false,
              path = 'pkg/bar.go', line = 50, start_line = nil,
              side = 'RIGHT',
              diff_hunk = '@@ -48,3 +48,3 @@\n a\n-old\n+new',
              comments = {
                { kind = 'review_comment', id = 'C3', author = 'rev',
                  body = 'good', created_at = '2026-05-06T12:50:00Z',
                  parent = { thread_id = 'T2', review_id = 'R1',
                             path = 'pkg/bar.go', line = 50, side = 'RIGHT' } },
              },
            },
          } },
      },
    }, 80, FIXED_NOW)

    -- File header decorations are present.
    assert.truthy(find_line(out.lines, 'pkg/foo%.go'))
    assert.truthy(find_line(out.lines, 'pkg/bar%.go'))
    assert.truthy(find_line(out.lines, 'RESOLVED'))

    -- Card boxes: opened + review + 3 review_comment cards (C1, C2, C3).
    local kinds = {}
    for _, b in ipairs(out.boxes) do table.insert(kinds, b.kind) end
    assert.eq(kinds, { 'opened', 'review', 'review_comment',
                       'review_comment', 'review_comment' })

    -- Inner comment cards no longer carry the `closed` flag — the
    -- OUTER thread range does. Comment cards default-open so that
    -- expanding a folded thread reveals all comments at once.
    for _, b in ipairs(out.boxes) do
      if b.kind == 'review_comment' then
        assert.eq(b.closed or false, false)
      end
    end

    -- Two thread_ranges (one per thread). The renderer no longer
    -- emits `closed = true` for resolved threads -- collapse is now
    -- driven by the View's _collapsed set (seeded from data on first
    -- render), not by a vim-fold flag.
    assert.eq(#out.thread_ranges, 2)
    assert.eq(out.thread_ranges[1].closed, false)
    assert.eq(out.thread_ranges[2].closed, false)
  end)

  it('renders a reactions row with existing reactions and the + button', function()
    local out = R.conversation({
      kind = 'pr', state = 'open', number = 1, title = 't', author = 'lou',
      head_ref = 'feat', base_ref = 'main',
      created_at = '2026-05-06T13:00:00Z', body = 'desc',
      id = 'PR_X',
      reactions = { { content = 'THUMBS_UP', count = 2, viewer_reacted = true } },
      events = {
        { kind = 'comment', id = 'C_X', author = 'a', body = 'hi',
          created_at = '2026-05-06T14:00:00Z',
          reactions = {
            { content = 'HEART', count = 1, viewer_reacted = false },
            { content = 'EYES',  count = 3, viewer_reacted = true  },
          } },
      },
    }, 80, FIXED_NOW)
    -- One reactions row per event card. Each emoji + count and the +
    -- get their own URL extmark.
    local plus_links, content_links = 0, {}
    for _, lk in ipairs(out.links) do
      if lk.url and lk.url:match('^octopunk%-reaction://') then
        if lk.url:match('/%+pick$') then
          plus_links = plus_links + 1
        else
          local id, content = lk.url:match('^octopunk%-reaction://([^/]+)/(.+)$')
          table.insert(content_links, { id = id, content = content })
        end
      end
    end
    assert.eq(plus_links, 2)         -- one + per event
    assert.eq(#content_links, 3)     -- 1 on PR body, 2 on the comment
  end)

  it('skips the reactions row for pending review-comment drafts', function()
    local out = R.conversation({
      kind = 'pr', state = 'open', number = 1, title = 't', author = 'lou',
      head_ref = 'feat', base_ref = 'main',
      created_at = '2026-05-06T13:00:00Z', body = '',
      id = 'PR_X',
      events = {
        { kind = 'review', id = 'R_X', author = 'r', state = 'COMMENTED',
          body = '', created_at = '2026-05-06T14:00:00Z',
          reactions = {},
          threads = { {
            id = 'T1', path = 'a.go', line = 1, side = 'RIGHT', diff_hunk = '',
            comments = { {
              kind = 'review_comment', id = 'C1', author = 'r',
              body = 'draft body', created_at = '2026-05-06T14:00:00Z',
              is_pending = true, reactions = {},
              parent = { thread_id = 'T1', review_id = 'R_X', path = 'a.go', line = 1, side = 'RIGHT' },
            } },
          } } },
      },
    }, 80, FIXED_NOW)
    -- No reaction URL should reference the pending comment.
    for _, lk in ipairs(out.links) do
      if lk.url and lk.url:match('^octopunk%-reaction://C1/') then
        error('pending draft must not get a reactions row')
      end
    end
  end)
end)
