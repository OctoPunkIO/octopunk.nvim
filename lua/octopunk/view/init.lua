local Layout       = require('octopunk.view.layout')
local Render       = require('octopunk.view.render')
local Sources      = require('octopunk.view.sources')
local Registry     = require('octopunk.view.registry')
local Tree         = require('octopunk.tree')
local TreeData     = require('octopunk.view.tree_data')
local Debug        = require('octopunk.debug')
local Editor       = require('octopunk.view.editor')
local ReactionPicker = require('octopunk.view.reaction_picker')
local Timeago      = require('octopunk.view.timeago')
local Review       = require('octopunk.review')
local ReviewTree   = require('octopunk.view.review_tree')
local ReviewSrc    = require('octopunk.review.sources')
local Git          = require('octopunk.review.git')
local Diff         = require('octopunk.view.diff')
local ThreadPane   = require('octopunk.view.thread_pane')

local View = {}
View.__index = View

local M = {}

local _registry = Registry.new()
local NS_EVENTS = vim.api.nvim_create_namespace('octopunk_view_events')

-- Two highlight groups per event: the first line of an event (the rail
-- dot + author + action + ago) gets `OctopunkEventHeader`, distinct from
-- the body's `OctopunkEventBg`, so the header reads as a tab/title for
-- the block. Both default-link to existing groups so user :hi overrides
-- win and a theme switch is handled via the ColorScheme autocmd.
local function setup_highlights()
  vim.api.nvim_set_hl(0, 'OctopunkEventBg',     { default = true, link = 'CursorLine' })
  vim.api.nvim_set_hl(0, 'OctopunkEventHeader', { default = true, link = 'PmenuSel'   })
  vim.api.nvim_set_hl(0, 'OctopunkHint',        { default = true, link = 'Comment'    })
  -- Inner thread bg. Layered on top of OctopunkEventBg from the body
  -- indent column rightward so the leftmost rail stays the parent
  -- review's H1 envelope while each thread reads as a sub-card nested
  -- inside it. Picked to be noticeably distinct from typical
  -- CursorLine values across common dark colorschemes (Tokyo Night,
  -- Catppuccin, Default) so the nesting is readable; users can `:hi
  -- OctopunkThreadBg` to retune for light themes or personal taste.
  vim.api.nvim_set_hl(0, 'OctopunkThreadBg',
    { default = true, bg = '#2c2e44' })
  -- Explicit shadow color used by the editor float. blend=0 makes the
  -- shadow OPAQUE so any conv-pane text underneath the right/bottom
  -- bands is fully covered. Slightly off-black (dark blue-grey) instead
  -- of pure black so it reads as a soft elevation rather than a void.
  vim.api.nvim_set_hl(0, 'OctopunkShadow',
    { default = true, bg = '#1a1a2e', blend = 0 })
  -- Editor float background. Pmenu links reliably to a "this is a
  -- popup" surface in most colorschemes, so the float's body stands
  -- off the conv pane behind it without needing a literal border.
  vim.api.nvim_set_hl(0, 'OctopunkEditorBg',
    { default = true, link = 'Pmenu' })
  -- Editor header (winbar of the float). Linked to Todo so it picks
  -- up the theme's "alert" color (typically yellow) -- the user is
  -- writing / mutating, the header should read as attention-getting.
  vim.api.nvim_set_hl(0, 'OctopunkEditorHeader',
    { default = true, link = 'Todo' })
  -- Diff-stat counts (e.g. `+12 -3` next to a file in the review tree
  -- or in a commit header). Linked to the standard diff groups so they
  -- inherit whatever the user's colorscheme does for additions /
  -- removals; user `:hi` overrides win because of `default = true`.
  vim.api.nvim_set_hl(0, 'OctopunkDiffAdd',
    { default = true, link = 'DiffAdd'    })
  vim.api.nvim_set_hl(0, 'OctopunkDiffDel',
    { default = true, link = 'DiffDelete' })
  -- Full-line diff body highlight, used for `+`/`-` lines inside the
  -- inline review-thread snippets in the conversation pane. Explicit
  -- subtle bg with no fg so the code text reads at full Normal contrast
  -- regardless of how loud the colorscheme's DiffAdd / DiffDelete are
  -- (DiffDelete in particular is tuned for side-by-side `:diffthis`
  -- and renders as a saturated red fg on many themes, which is
  -- unreadable when applied to a full-line code snippet). Tuned for
  -- dark backgrounds; users on light themes can `:hi OctopunkDiffAddLine`.
  vim.api.nvim_set_hl(0, 'OctopunkDiffAddLine',
    { default = true, bg = '#1e3a1e' })
  vim.api.nvim_set_hl(0, 'OctopunkDiffDelLine',
    { default = true, bg = '#3a1e1e' })
  -- Review-state colors used for the per-event icon prefix in the
  -- tree's Events section (and anywhere else a review state needs a
  -- consistent fg). Linked to Diagnostic groups so we pick up the
  -- theme's success/error/comment colors without bringing in their
  -- backgrounds (DiagnosticOk / DiagnosticError are fg-only in core
  -- Neovim; Comment is the muted grey).
  vim.api.nvim_set_hl(0, 'OctopunkReviewApproved',
    { default = true, link = 'DiagnosticOk'    })
  vim.api.nvim_set_hl(0, 'OctopunkReviewChanges',
    { default = true, link = 'DiagnosticError' })
  vim.api.nvim_set_hl(0, 'OctopunkReviewNeutral',
    { default = true, link = 'Comment'         })
  -- Statusline tint applied while review mode is active. Bright bg
  -- so the user sees at a glance "I'm in review mode" — same idea
  -- as VS Code's status bar going purple in remote/SSH mode. Linked
  -- to DiffChange so the color tracks the user's colorscheme; users
  -- can `:hi OctopunkReviewStatusLine` to retune if their diff
  -- palette is too quiet.
  vim.api.nvim_set_hl(0, 'OctopunkReviewStatusLine',
    { default = true, link = 'DiffChange' })
  vim.api.nvim_set_hl(0, 'OctopunkReviewStatusLineNC',
    { default = true, link = 'DiffChange' })

  -- PR / issue state pills, drawn in the conv-pane header. Colors
  -- track GitHub's web UI palette: green=open, red=closed, purple=merged,
  -- grey=draft. Each pill needs two groups — body (bg+fg) and cap
  -- (fg only, matched to the body's bg so the rounded ends extend
  -- the pill seamlessly). Explicit RGB rather than `link` so a theme
  -- with a quiet DiffAdd/Delete still paints recognizable pills.
  local function state_pill(stem, bg, fg)
    vim.api.nvim_set_hl(0, 'OctopunkState'    .. stem,
      { default = true, bg = bg, fg = fg })
    vim.api.nvim_set_hl(0, 'OctopunkState'    .. stem .. 'Cap',
      { default = true, fg = bg })
  end
  state_pill('Open',   '#1f883d', '#ffffff')
  state_pill('Closed', '#cf222e', '#ffffff')
  state_pill('Merged', '#8250df', '#ffffff')
  state_pill('Draft',  '#6e7681', '#ffffff')

  -- @username mention highlight, applied uniformly across the conv
  -- pane, the thread pane, and the tree's labels. Linked to Keyword
  -- so it picks up the theme's loud-but-readable accent color (most
  -- themes use a bold blue/purple/green for keywords).
  vim.api.nvim_set_hl(0, 'OctopunkUser', { default = true, link = 'Keyword' })
end
setup_highlights()
vim.api.nvim_create_autocmd('ColorScheme', { callback = setup_highlights })

local function set_lines(buf, lines)
  if not vim.api.nvim_buf_is_valid(buf) then return end
  vim.bo[buf].modifiable = true
  vim.api.nvim_buf_set_lines(buf, 0, -1, false, lines)
  vim.bo[buf].modifiable = false
end

-- Apply manual folds over a list of {start,end} 1-indexed inclusive
-- ranges in the given window. `close_all` collapses every fold after
-- creation; otherwise folds default to open. A per-range `closed`
-- flag is honored even when `close_all = false`, so callers can mix
-- "open by default but close THESE specific ones" — used to start
-- resolved review-thread comment cards folded.
--
-- Wraps in eventignore='all' because :Nfold and zE/zR run via
-- nvim_win_call and would otherwise fire WinLeave/WinEnter against
-- `*` autocmds in unrelated plugins.
-- Custom foldtext: just the first line of the fold, with the leading
-- ▾ (open chevron) swapped for ▸ (collapsed chevron) so the
-- collapsed-state indicator is visible at a glance. Vim's default
-- foldtext prepended `+-- N lines: ` which made the row noisy and
-- mis-aligned the user's content. Combined with `fillchars+=fold:·`
-- the fold display reads as
--   ▸  @user  left a review  ·  2 months ago  ················
-- matching the user's mockup.
function _G.octopunk_foldtext()
  local first = vim.fn.getline(vim.v.foldstart) or ''
  local open_glyph = require('octopunk.icons').get('fold.toggle')
  local closed_glyph = require('octopunk.icons').get('fold.collapsed')
  -- Plain-text replace: vim/lua patterns are byte-wise and
  -- gsub on multi-byte chars works fine but the first arg is a
  -- pattern. Use plain string concat to avoid pattern surprises.
  local idx = first:find(open_glyph, 1, true)
  if idx then
    return first:sub(1, idx - 1) .. closed_glyph .. first:sub(idx + #open_glyph)
  end
  return first
end

local function apply_manual_folds(win, ranges, close_all)
  if not (win and vim.api.nvim_win_is_valid(win)) then return end
  pcall(vim.api.nvim_set_option_value, 'foldmethod', 'manual', { scope = 'local', win = win })
  pcall(vim.api.nvim_set_option_value, 'foldenable', true,     { scope = 'local', win = win })
  pcall(vim.api.nvim_set_option_value, 'foldlevel',  99,       { scope = 'local', win = win })
  -- Pin our custom foldtext + dot-fill on every render so other
  -- plugins or autocmds can't drift the fold display back to vim's
  -- noisy default ("+--- N lines:").
  pcall(vim.api.nvim_set_option_value, 'foldtext', 'v:lua.octopunk_foldtext()',
    { scope = 'local', win = win })
  pcall(vim.api.nvim_win_call, win, function()
    pcall(vim.cmd, 'setlocal fillchars+=fold:·')
  end)
  local saved = vim.o.eventignore
  vim.o.eventignore = 'all'
  pcall(function()
    vim.api.nvim_win_call(win, function()
      pcall(vim.cmd, 'silent! normal! zE')
      for _, r in ipairs(ranges or {}) do
        local s = r.start
        local e = r['end']
        if s and e and e > s then
          pcall(vim.cmd, string.format('silent! %d,%dfold', s, e))
        end
      end
      if close_all then
        pcall(vim.cmd, 'silent! normal! zM')
      else
        pcall(vim.cmd, 'silent! normal! zR')
      end
      -- Per-range close after the global open/close pass so the
      -- specific ranges marked `closed = true` end up folded.
      if not close_all then
        for _, r in ipairs(ranges or {}) do
          if r.closed and r.start and r['end'] and r['end'] > r.start then
            pcall(vim.cmd, string.format('silent! %d,%dfoldclose', r.start, r['end']))
          end
        end
      end
    end)
  end)
  vim.o.eventignore = saved
end

-- Returns true if the cursor's current line is inside a closed fold.
-- `vim.fn.foldclosed` returns -1 outside folds, otherwise the start
-- lnum of the closed fold containing the line.
local function cursor_on_closed_fold()
  return vim.fn.foldclosed('.') ~= -1
end

-- Width budget for the conversation box: use the conv window's actual
-- width (signcolumn/foldcolumn already excluded) so the right `│` lines
-- up cleanly.
local function conv_width(layout)
  if layout.conv_win and vim.api.nvim_win_is_valid(layout.conv_win) then
    return vim.api.nvim_win_get_width(layout.conv_win)
  end
  return 80
end

function M.open(app, ref)
  assert(ref and ref.org and ref.repo and ref.number,
    'view.open: ref needs org/repo/number')

  local existing = _registry:get(ref)
  if existing and existing:is_valid() then
    existing:focus()
    return existing
  elseif existing then
    _registry:remove(ref)
  end

  -- Setup creates a new tab and several windows, switches focus,
  -- writes initial buffer content. Each step fires WinLeave/WinEnter/
  -- BufEnter, which `*`-pattern autocmds in third-party plugins react
  -- to. Some of those reactions try to modify our nofile buffer and
  -- spam `E21: Cannot make changes`. Suppressing all events for the
  -- duration of setup means plugins only see a finalized read-only
  -- buffer when it eventually receives focus.
  local self = setmetatable({}, View)
  self._app  = app
  self._ref  = ref
  self._data = nil
  -- Mode flip state. 'timeline' = traditional PR overview;
  -- 'review' = file diffs with thread anchoring. Toggle via :Octopunk
  -- review-toggle / `T`. Entering review (via `c`) checks out the PR
  -- and flips into review mode automatically.
  self._mode = 'timeline'
  self._review = {
    selected_sha     = nil,    -- nil = all-commits view
    selected_file    = nil,
    diff             = nil,    -- Diff instance
    saved_conv_view  = nil,    -- vim.fn.winsaveview() of conv before flip
    saved_tree_view  = nil,
  }
  -- Reaction-hover popup state. _reactor_cache is keyed by
  -- subject_id → content → { logins, total }. Cleared on refresh
  -- (a refresh may bring fresh users), and entries are populated
  -- lazily on hover. _hover holds the active popup window + the
  -- pending timer so CursorMoved can cancel/dismiss cleanly.
  self._reactor_cache = {}
  -- Cache per-user GraphQL profile responses (keyed by lowercase
  -- login) so re-hovering the same @user is instant.
  self._user_cache = {}
  -- Cache per-commit GraphQL fetches for body-URL commit hovers.
  -- Keyed by `<owner>/<repo>/<sha>`. Tree-side commits use the data
  -- already in the node and bypass this cache.
  self._commit_cache = {}
  -- Cache per-issue/PR GraphQL fetches for body `#NNNN` hovers.
  -- Keyed by `<owner>/<repo>/<number>`.
  self._issue_cache  = {}
  self._hover = { win = nil, buf = nil, timer = nil, key = nil }

  -- Custom fold state (independent of vim's fold mechanism). Maps
  -- item id -> true when collapsed. Items: top-level event ids,
  -- thread ids, review_comment card ids. Collapsed items render
  -- as a single summary header line; expanded items render their
  -- full content. Toggle is per-id and completely independent
  -- across nesting levels -- collapsing a card has no effect on
  -- its parent thread or review.
  --
  -- Resolved threads start collapsed -- seeded from data on first
  -- render (see _seed_collapsed_from_data).
  self._collapsed = {}
  self._seeded_collapsed = false

  Debug.note(string.format('view.open begin %s/%s#%d', ref.org, ref.repo, ref.number))
  local saved_ei = vim.o.eventignore
  vim.o.eventignore = 'all'
  local setup_ok, setup_err = pcall(function()
    self._layout = Layout.create()
    self._tree   = Tree.attach(self._layout.tree_buf, {
      -- Single dispatch point for tree <CR>. Branches on the View's
      -- current mode so a single `on_select` callback survives the
      -- timeline <-> review flip without us having to swap it.
      on_select = function(node)
        if self._mode == 'review' then
          self:_handle_review_select(node)
        elseif node and node.data and node.data.event_index then
          self:scroll_to_event(node.data.event_index)
        end
      end,
    })

    -- Pin the tree and conversation windows: forbid loading any other
    -- buffer (winfixbuf, Neovim 0.10+) so the user can't accidentally
    -- replace our content with `:e somefile` or `<C-^>`.
    for _, win in ipairs({ self._layout.tree_win, self._layout.conv_win }) do
      pcall(vim.api.nvim_set_option_value, 'winfixbuf', true,
        { scope = 'local', win = win })
    end

    Debug.track(self._layout.tree_buf, 'tree')
    Debug.track(self._layout.conv_buf, 'conv')

    -- Name the buffers up front, before the GraphQL fetch resolves, so
    -- tab/buffer-line plugins display a meaningful label immediately
    -- (`myorg/myrepo#42`) instead of `[Buffer 22]`. Hyphenated scheme
    -- so Vim treats it as a URI and doesn't prepend the cwd. Kind
    -- (pr/issue) isn't in the path because we don't know it yet, and
    -- renaming mid-life can confuse autocmds keyed on buffer name.
    -- Path-style names (no `://`): modern Neovim's vim.fs.abspath
    -- asserts against URI-style prefixes when filetype/buffer-name
    -- canonicalization happens (dropbar.nvim and friends trigger this
    -- on cursor move). A simple `/`-delimited path keeps tab/buffer
    -- plugins happy without losing the org/repo#N structure.
    pcall(vim.api.nvim_buf_set_name, self._layout.conv_buf,
      string.format('octopunk/%s/%s#%d', ref.org, ref.repo, ref.number))
    pcall(vim.api.nvim_buf_set_name, self._layout.tree_buf,
      string.format('octopunk/tree/%s/%s#%d', ref.org, ref.repo, ref.number))

    for _, buf in ipairs({ self._layout.tree_buf, self._layout.conv_buf }) do
      pcall(vim.api.nvim_buf_set_var, buf, 'octopunk_view_ref', ref)
    end
    -- `R` is context-sensitive on the conv pane: on a review-thread
    -- comment card, toggle the parent thread's resolved state. On any
    -- other card / row, fall through to refresh. The tree pane keeps
    -- the plain refresh binding because tree leaves are never review
    -- comments.
    vim.keymap.set('n', 'R', function() self:refresh() end,
      { buffer = self._layout.tree_buf, silent = true,
        desc = 'octopunk: refresh view' })
    vim.keymap.set('n', 'R', function() self:_resolve_or_refresh() end,
      { buffer = self._layout.conv_buf, silent = true,
        desc = 'octopunk: toggle thread resolve (or refresh)' })

    -- Mutation keymaps live only on the conversation buffer.
    local cb = self._layout.conv_buf
    vim.keymap.set('n', 'e', function() self:edit_at_cursor() end,
      { buffer = cb, silent = true, desc = 'octopunk: edit comment under cursor' })
    vim.keymap.set('n', 'D', function() self:delete_at_cursor() end,
      { buffer = cb, silent = true, desc = 'octopunk: delete comment under cursor' })
    -- <Tab>: toggle the smallest "fold-able item" containing the
    -- cursor (review_comment card > thread > top-level event). The
    -- toggle is non-recursive so collapsing a card leaves siblings
    -- and ancestors untouched. (Recursive expand/collapse from a
    -- container is wired through the chevron's URL.)
    local function toggle_item_at_cursor()
      local id = self:_item_at_cursor()
      if id then self:_toggle_collapsed(id, false) end
    end
    vim.keymap.set('n', '<Tab>', toggle_item_at_cursor,
      { buffer = cb, silent = true, nowait = true,
        desc = 'octopunk: toggle item under cursor (custom fold)' })
    -- <CR> is overridden later to also activate URL buttons; here
    -- it gets the basic toggle as the fallback when no URL fires.
    vim.keymap.set('n', '<CR>', toggle_item_at_cursor,
      { buffer = cb, silent = true, nowait = true,
        desc = 'octopunk: toggle item under cursor (custom fold)' })
    vim.keymap.set('n', 'a', function() self:add_comment() end,
      { buffer = cb, silent = true, desc = 'octopunk: add new comment' })
    vim.keymap.set('n', 'q', function() self:quote_reply() end,
      { buffer = cb, silent = true, nowait = true,
        desc = 'octopunk: quote-reply to comment under cursor' })

    -- Review-mode entry / toggle. `r` checks out the PR (clone-or-
    -- verify cwd, gh pr checkout) and flips the tab into review mode.
    -- `T` toggles between timeline and review views once a session is
    -- active. nowait so Vim fires immediately instead of waiting for a
    -- motion (`r` is normally the replace-char operator, which would
    -- otherwise block this keymap behind timeoutlen).
    for _, b in ipairs({ self._layout.tree_buf, self._layout.conv_buf }) do
      vim.keymap.set('n', 'r', function() self:checkout() end,
        { buffer = b, silent = true, nowait = true,
          desc = 'octopunk: enter review (checkout PR)' })
      vim.keymap.set('n', 'T', function() self:toggle_mode() end,
        { buffer = b, silent = true, nowait = true,
          desc = 'octopunk: toggle timeline / review mode' })
      vim.keymap.set('n', '?', function() self:show_help() end,
        { buffer = b, silent = true, nowait = true,
          desc = 'octopunk: show keybindings' })
    end

    -- gx + double-click: open URL extmark under cursor via vim.ui.open.
    -- The extmark url field also emits an OSC 8 hyperlink to TUI-aware
    -- terminals, but Neovim's mouse=a captures the click before the
    -- terminal sees it, so clicking inside Neovim does nothing without
    -- this fallback. gx is the conventional Vim-native motion.
    --
    -- Falls through to thread-nav when the row carries no URL but the
    -- cursor is sitting in a review-thread block: the file-header line
    -- (`▾ path  line N  [...]`) is then a "click here to open the
    -- diff" affordance.
    -- URL extmark under the cursor (or nil). Columns are byte indices.
    -- Multiple URL extmarks can sit on the same row: action buttons
    -- and the user-segment are column-precise, the GitHub permalink
    -- is whole-line. Preference order matters -- otherwise the
    -- whole-line permalink would win for every click since it covers
    -- every column. Walk all marks, classify each, then pick:
    --   1. column-precise extmark whose byte range contains the cursor
    --   2. whole-line extmark (fallback for clicks in dead zones)
    --   3. any url on the row (last-resort fallback)
    local function url_at_cursor()
      local buf = vim.api.nvim_get_current_buf()
      local row = vim.fn.line('.') - 1
      local col = vim.fn.col('.') - 1
      local marks = vim.api.nvim_buf_get_extmarks(
        buf, NS_EVENTS, { row, 0 }, { row, -1 }, { details = true })
      local exact, whole_line, any
      for _, m in ipairs(marks) do
        if m[4] and m[4].url then
          any = any or m[4].url
          local is_whole_line = m[4].end_row and m[4].end_row > row
          if is_whole_line then
            whole_line = whole_line or m[4].url
          else
            local start_col = m[3] or 0
            local end_col   = m[4].end_col or (start_col + 1)
            if col >= start_col and col < end_col then
              exact = m[4].url
              break    -- column-precise hit always wins
            end
          end
        end
      end
      return exact or whole_line or any
    end

    -- Dispatch a URL from the conv buffer. Custom schemes used purely
    -- as visual affordances (OSC 8 emits underline + pointer cursor on
    -- hover in supporting terminals) get routed to in-editor handlers
    -- rather than xdg-open.
    local function dispatch_url(url)
      if not url then return false end
      if url:match('^octopunk%-thread://') then
        self:_navigate_to_review_at_cursor()
      elseif url:match('^octopunk%-reaction://') then
        self:_handle_reaction_url(url)
      elseif url:match('^octopunk%-action://') then
        self:_handle_action_url(url)
      elseif url:match('^octopunk%-event%-header://') then
        self:_handle_event_header_url(url)
      elseif url:match('^octopunk%-fold%-recursive://') then
        self:_handle_fold_recursive_url(url)
      elseif url:match('^octopunk%-fold://') then
        self:_handle_fold_url(url)
      elseif url:match('^octopunk%-user%-hover://') then
        local login = url:match('^octopunk%-user%-hover://(.+)$')
        if login then vim.ui.open('https://github.com/' .. login) end
      elseif url:match('^octopunk%-commit%-hover://') then
        local owner, repo, sha =
          url:match('^octopunk%-commit%-hover://([^/]+)/([^/]+)/(.+)$')
        if owner and repo and sha then
          vim.ui.open(string.format('https://github.com/%s/%s/commit/%s',
            owner, repo, sha))
        end
      elseif url:match('^octopunk%-issue%-hover://') then
        -- In-editor navigation, NOT a browser hop: opens the PR /
        -- issue as a new tab via View.open. Re-clicking the same
        -- ref focuses the existing tab (registry dedup).
        local owner, repo, number =
          url:match('^octopunk%-issue%-hover://([^/]+)/([^/]+)/(%d+)$')
        if owner and repo and number then
          local M_view = require('octopunk.view')
          M_view.open(self._app, { org = owner, repo = repo, number = tonumber(number) })
        end
      else
        vim.ui.open(url)
      end
      return true
    end

    local function open_url_or_nav()
      if dispatch_url(url_at_cursor()) then return end
      self:_navigate_to_review_at_cursor()
    end
    vim.keymap.set('n', 'gx', open_url_or_nav,
      { buffer = self._layout.conv_buf, silent = true,
        desc = 'octopunk: open URL / jump to thread location' })
    vim.keymap.set('n', '<2-LeftMouse>', open_url_or_nav,
      { buffer = self._layout.conv_buf, silent = true,
        desc = 'octopunk: open URL / jump to thread location' })
    vim.keymap.set('n', 'gd', function() self:_navigate_to_review_at_cursor() end,
      { buffer = self._layout.conv_buf, silent = true,
        desc = 'octopunk: jump to thread location in review' })

    -- gR opens the reaction picker for the comment under cursor. Uses
    -- event_at_cursor (same lookup as e/D/a) so it works regardless of
    -- which row inside the card the cursor is on.
    vim.keymap.set('n', 'gR', function()
      local _, _, ev = self:event_at_cursor()
      if not ev then
        self._app:log():info('octopunk: no comment under cursor to react to')
        return
      end
      if ev.is_pending then
        self._app:log():info('octopunk: cannot react to a pending draft comment')
        return
      end
      self:_open_reaction_picker_for(ev)
    end, { buffer = self._layout.conv_buf, silent = true,
           desc = 'octopunk: open reaction picker for comment under cursor' })

    -- Single-click dispatcher. `<LeftRelease>` fires AFTER the default
    -- `<LeftMouse>` has positioned the cursor, so url_at_cursor reads
    -- the post-click position. Routes through the same custom-scheme
    -- handlers as gx/double-click: thread headers navigate, reaction
    -- spans toggle / open the picker. Other rows: no-op (cursor
    -- placement still happens via the unmapped <LeftMouse>).
    vim.keymap.set('n', '<LeftRelease>', function()
      dispatch_url(url_at_cursor())
    end, { buffer = self._layout.conv_buf, silent = true,
           desc = 'octopunk: click clickable element to activate' })

    -- Per-row segment navigation. Both the reactions footer AND the
    -- header action-button row populate `_segment_rows`; h/l hop
    -- between segment start_cols on the same row (skipping any
    -- static text between them — counts on the footer, "@user
    -- opened · 2 months ago" on the header). <CR> activates the
    -- segment under the cursor. j/k are NOT overridden -- default
    -- movement naturally exits the row, which matches the desired
    -- "j,k just move you out" semantic.
    local function jump_segment(direction)
      local lnum = vim.fn.line('.')
      local segs = self._segment_rows and self._segment_rows[lnum]
      if not segs then
        vim.cmd('normal! ' .. (direction > 0 and 'l' or 'h'))
        return
      end
      local col = vim.fn.col('.') - 1
      local target
      if direction > 0 then
        for _, s in ipairs(segs) do
          if s.start_col > col then target = s; break end
        end
      else
        for i = #segs, 1, -1 do
          if segs[i].start_col < col then target = segs[i]; break end
        end
      end
      if target then
        pcall(vim.api.nvim_win_set_cursor, 0, { lnum, target.start_col })
      end
    end
    vim.keymap.set('n', 'h', function() jump_segment(-1) end,
      { buffer = self._layout.conv_buf, silent = true,
        desc = 'octopunk: prev segment (header/footer row), else default left' })
    vim.keymap.set('n', 'l', function() jump_segment(1) end,
      { buffer = self._layout.conv_buf, silent = true,
        desc = 'octopunk: next segment (header/footer row), else default right' })

    -- j/k snap to first segment when entering a segment row, so
    -- pressing j into a header lands on the @user (the first
    -- segment) rather than at column 0. Skipped when the cursor is
    -- ALREADY inside a segment (e.g. the user mid-row-traversal,
    -- mouse click landed on a specific spot) so we don't yank the
    -- cursor out of an intentional position.
    local function move_and_snap(direction)
      vim.cmd('normal! ' .. (direction > 0 and 'j' or 'k'))
      local lnum = vim.fn.line('.')
      local segs = self._segment_rows and self._segment_rows[lnum]
      if not (segs and #segs > 0) then return end
      local col = vim.fn.col('.') - 1
      for _, s in ipairs(segs) do
        if col >= s.start_col and col < s.end_col then return end
      end
      pcall(vim.api.nvim_win_set_cursor, 0, { lnum, segs[1].start_col })
    end
    vim.keymap.set('n', 'j', function() move_and_snap(1) end,
      { buffer = self._layout.conv_buf, silent = true,
        desc = 'octopunk: down + snap to first segment if landing on one' })
    vim.keymap.set('n', 'k', function() move_and_snap(-1) end,
      { buffer = self._layout.conv_buf, silent = true,
        desc = 'octopunk: up + snap to first segment if landing on one' })

    -- zo / zc operate on the custom-fold state under the cursor.
    -- For a leaf (review_comment card) the toggle is non-recursive.
    -- For a container (top-level event or thread) zo recursively
    -- expands children too -- so opening a review reveals every
    -- thread and comment in one keystroke -- while zc just sets
    -- the parent collapsed (children stay in their own state, but
    -- they're hidden under the collapsed parent anyway).
    vim.keymap.set('n', 'zo', function()
      local id, recursive = self:_item_at_cursor()
      if id and self._collapsed[id] then
        self:_toggle_collapsed(id, recursive)
      end
    end, { buffer = self._layout.conv_buf, silent = true, nowait = true,
           desc = 'octopunk: expand item under cursor (recursive on container)' })
    vim.keymap.set('n', 'zc', function()
      local id = self:_item_at_cursor()
      if id and not self._collapsed[id] then
        self:_toggle_collapsed(id, false)
      end
    end, { buffer = self._layout.conv_buf, silent = true, nowait = true,
           desc = 'octopunk: collapse item under cursor' })

    -- Hover popup. Fires for:
    --   * conv pane: reaction emojis -> reactor list
    --   * conv pane: @user header / body mention -> user card
    --   * tree pane: @user leaves (assignees, reviewers, participants) -> user card
    -- CursorMoved dismisses any open popup AND schedules a fresh one
    -- when the new cursor position has a hover-eligible target. 500ms
    -- debounce matches the typical web hover delay.
    local HOVER_DELAY_MS = 500
    vim.api.nvim_create_autocmd('CursorMoved', {
      buffer   = self._layout.conv_buf,
      callback = function() self:_on_hover_cursor_moved(HOVER_DELAY_MS) end,
    })
    vim.api.nvim_create_autocmd('CursorMoved', {
      buffer   = self._layout.tree_buf,
      callback = function() self:_on_tree_hover_cursor_moved(HOVER_DELAY_MS) end,
    })
    vim.api.nvim_create_autocmd({ 'BufLeave', 'WinLeave' }, {
      buffer   = self._layout.conv_buf,
      callback = function() self:_close_hover() end,
    })
    vim.api.nvim_create_autocmd({ 'BufLeave', 'WinLeave' }, {
      buffer   = self._layout.tree_buf,
      callback = function() self:_close_hover() end,
    })

    -- <CR> dispatches in-pane action URLs (chevron toggle, action
    -- buttons, reaction picker, thread nav). The event-header URL
    -- (@user) opens a GitHub permalink and is intentionally NOT a
    -- <CR> target -- use gx for that. If the cursor isn't on a
    -- dispatchable URL, toggle the item under cursor (so pressing
    -- <CR> on the bullet, gap, or body still folds the card).
    vim.keymap.set('n', '<CR>', function()
      local url = url_at_cursor()
      if url and url:match('^octopunk%-')
          and not url:match('^octopunk%-event%-header://') then
        dispatch_url(url)
        return
      end
      local id = self:_item_at_cursor()
      if id then self:_toggle_collapsed(id, false) end
    end, { buffer = self._layout.conv_buf, silent = true, nowait = true,
           desc = 'octopunk: activate button / toggle item' })

    -- ] / [ jump through every card header (top-level events + nested
    -- review-comment cards). Each box.start in _event_boxes is the
    -- row of one card's header, so iterating in box order naturally
    -- walks the timeline including thread comments.
    --
    -- Folds: jumping to a header inside a closed fold opens every
    -- enclosing fold so the cursor lands on something visible. We
    -- remember which folds we cracked and re-close them on the next
    -- ]/[ press, so the user's pre-traversal fold layout is preserved
    -- once they navigate past the section.
    self._jump_state = self._jump_state or { opened_folds = {} }
    local function close_opened_folds()
      for _, lnum in ipairs(self._jump_state.opened_folds) do
        pcall(vim.cmd, string.format('silent! %dfoldclose', lnum))
      end
      self._jump_state.opened_folds = {}
    end
    -- Pop every closed fold containing `lnum`, outermost first. Must
    -- run BEFORE moving cursor to lnum -- nvim_win_set_cursor on a
    -- row inside a closed fold snaps to the fold display line and
    -- leaves the destination row hidden underneath.
    local function open_folds_for_lnum(lnum)
      for _ = 1, 10 do  -- guard against pathological nesting
        local fold_start = vim.fn.foldclosed(lnum)
        if fold_start == -1 then return end
        pcall(vim.cmd, string.format('silent! %dfoldopen', fold_start))
        table.insert(self._jump_state.opened_folds, fold_start)
      end
    end
    local function jump_box(direction)
      if not (self._event_boxes and #self._event_boxes > 0) then return end
      close_opened_folds()
      local lnum = vim.fn.line('.')
      local target
      if direction > 0 then
        for _, b in ipairs(self._event_boxes) do
          if b.start > lnum then target = b; break end
        end
      else
        for i = #self._event_boxes, 1, -1 do
          if self._event_boxes[i].start < lnum then target = self._event_boxes[i]; break end
        end
      end
      if not target then return end
      open_folds_for_lnum(target.start)
      pcall(vim.api.nvim_win_set_cursor, 0, { target.start, 0 })
      -- Snap to the header's first segment (the chevron) so the
      -- cursor lands on a clickable affordance after the jump.
      local segs = self._segment_rows and self._segment_rows[target.start]
      if segs and #segs > 0 then
        pcall(vim.api.nvim_win_set_cursor, 0, { target.start, segs[1].start_col })
      end
      pcall(vim.cmd, 'normal! zz')
    end
    vim.keymap.set('n', ']', function() jump_box(1) end,
      { buffer = self._layout.conv_buf, silent = true, nowait = true,
        desc = 'octopunk: jump to next message header (open folds en route)' })
    vim.keymap.set('n', '[', function() jump_box(-1) end,
      { buffer = self._layout.conv_buf, silent = true, nowait = true,
        desc = 'octopunk: jump to previous message header (open folds en route)' })

    local group = vim.api.nvim_create_augroup(
      string.format('OctopunkView_%d', self._layout.tabid), { clear = true })
    vim.api.nvim_create_autocmd('BufWipeout', {
      group   = group,
      buffer  = self._layout.tree_buf,
      callback = function()
        _registry:remove(ref)
        -- conv_buf is bufhidden=hide so closing the tab leaves it as
        -- an unlisted hidden buffer; clean it up here so we don't
        -- leak buffers per PR open/close.
        if self._layout and self._layout.conv_buf
            and vim.api.nvim_buf_is_valid(self._layout.conv_buf) then
          pcall(vim.api.nvim_buf_delete, self._layout.conv_buf, { force = true })
        end
        -- If this tab owns the active review session, restore the
        -- user's prior git branch and free the `_active` slot so
        -- another PR can enter review. Without this, closing the
        -- tab while in review leaks the session: the working tree
        -- stays on the PR branch and `r` in any other tab errors
        -- with "already in review for ...; exit first".
        if Review.active_for(ref) then
          pcall(Review.cleanup, self._app, ref)
        end
        pcall(vim.api.nvim_del_augroup_by_id, group)
      end,
    })

    -- Tab teardown + review-mode cleanup.
    --
    -- Tree/conv close -> close the partner so the tab winds down
    -- cleanly. The recursive WinClosed fire from closing the partner
    -- is harmless because the already-closed `closed_win` is no
    -- longer valid by then.
    --
    -- In review mode the right pane vsplits into base|head (and may
    -- be holding a thread_buf in one of them). If the user manually
    -- `:q`s either of those, we collapse out of review mode entirely
    -- so the tab returns to a known state — partial review layouts
    -- (one diff pane gone, the other lingering) are confusing and
    -- lead to follow-on errors.
    vim.api.nvim_create_autocmd('WinClosed', {
      group    = group,
      callback = function(args)
        local closed = tonumber(args.match)
        if not closed then return end
        local tree_win, conv_win = self._layout.tree_win, self._layout.conv_win

        -- Diff/thread window closed manually while in review mode.
        if self._mode == 'review'
            and self._review.diff
            and self._review.diff:owns_window(closed) then
          vim.schedule(function() pcall(function() self:exit_review_mode() end) end)
          return
        end

        if closed ~= tree_win and closed ~= conv_win then return end
        local partner = (closed == tree_win) and conv_win or tree_win
        if vim.api.nvim_win_is_valid(partner) then
          vim.schedule(function()
            pcall(vim.api.nvim_win_close, partner, true)
          end)
        end
      end,
    })

    -- Initial loading-placeholder render also happens under eventignore
    -- so set_lines doesn't trigger TextChanged-driven plugin reactions
    -- against an in-progress buffer.
    self:_render(nil)
  end)
  vim.o.eventignore = saved_ei
  if not setup_ok then error(setup_err, 0) end
  Debug.note('view.open: setup complete, eventignore restored')

  -- Now fire BufEnter / BufWinEnter once with everything finalized, so
  -- plugins that hooked `BufEnter *` see a stable read-only nofile
  -- buffer and do their per-buffer setup HERE rather than catching up
  -- on the user's first CursorMoved -- which manifested as `E21:
  -- Cannot make changes` on first `j`.
  pcall(vim.cmd, 'doautocmd <nomodeline> BufEnter')
  pcall(vim.cmd, 'doautocmd <nomodeline> BufWinEnter')
  Debug.note('view.open: doautocmd BufEnter/BufWinEnter fired')

  _registry:set(ref, self)
  -- Real fetch fires AFTER autocmds re-enable; plugins see the buffer
  -- as a stable, fully-configured nofile read-only buffer at that point.
  Sources.fetch(ref.org, ref.repo, ref.number, function(data, err)
    if not self:is_valid() then return end
    if err then
      self._app:log():warn('view: fetch %s/%s#%d failed: %s',
        ref.org, ref.repo, ref.number, err)
      return
    end
    self._data = data
    self:_render(data)
  end, function(partial)
    -- Streaming render: paint the first page of every connection
    -- before pagination follow-ups complete. Fired only when there
    -- ARE follow-ups (Sources.fetch suppresses when not needed). The
    -- `_render` -> `_snapshot_conv_state` -> `_render` round preserves
    -- cursor + folds when the final data lands.
    if not self:is_valid() then return end
    self._data = partial
    self:_render(partial)
  end)
  return self
end

function View:is_valid()
  return self._layout
    and self._layout.tabid
    and vim.api.nvim_tabpage_is_valid(self._layout.tabid)
end

function View:focus()
  if self:is_valid() then
    vim.api.nvim_set_current_tabpage(self._layout.tabid)
  end
end

function View:close()
  if self:is_valid() then
    local nr = vim.api.nvim_tabpage_get_number(self._layout.tabid)
    pcall(vim.cmd, 'tabclose ' .. nr)
  end
  _registry:remove(self._ref)
end

-- Find the (1-indexed) event under the cursor in the conversation pane.
-- Returns (event_index, box, event) or nils if the cursor isn't in any
-- event's range.
function View:event_at_cursor()
  if not self._event_boxes or not self:is_valid() then return nil end
  if vim.api.nvim_get_current_win() ~= self._layout.conv_win then
    return nil
  end
  local lnum = vim.fn.line('.')
  for i, box in ipairs(self._event_boxes) do
    if box.start <= lnum and lnum <= box['end'] then
      -- all_cards walks the same render order as `boxes` (each card
      -- emits exactly one box), so index lookup is 1:1. Includes both
      -- top-level events AND inline review-thread comments.
      local cards = require('octopunk.view.sources').all_cards(self._data)
      return i, box, cards[i]
    end
  end
  return nil
end

-- e: open editor with the event's body, run the right update
-- mutation. Cursor-aware shim around _edit_event so the action works
-- both from a keystroke (uses event_at_cursor) AND from a header
-- button click (uses the URL-decoded event id).
function View:edit_at_cursor()
  -- A folded box hides the body the user is about to edit. Acting on it
  -- would surprise the user (you'd open the editor with body text you
  -- can't see in context); short-circuit and prompt them to expand.
  if cursor_on_closed_fold() then
    self._app:log():info('octopunk: comment is folded; <Tab> to expand before editing')
    return
  end
  local _, _, ev = self:event_at_cursor()
  if not ev then
    self._app:log():info('octopunk: no comment under cursor')
    return
  end
  self:_edit_event(ev)
end

function View:_edit_event(ev)
  if not ev.can_update then
    local label = ev.kind == 'opened' and 'description' or ev.kind
    self._app:log():warn("octopunk: you don't have permission to edit this %s", label)
    return
  end

  -- Pick header label + the right mutation based on event kind. Opened
  -- routes to updatePullRequest / updateIssue depending on data.kind;
  -- review goes through updatePullRequestReview; review_comment (an
  -- inline review-thread comment rendered under its parent review)
  -- goes through updatePullRequestReviewComment via review/sources;
  -- anything else is a regular IssueComment.
  local kind_label, mutate
  if ev.kind == 'opened' then
    kind_label = 'description'
    mutate = self._data.kind == 'pr' and Sources.update_pr_body or Sources.update_issue_body
  elseif ev.kind == 'review' then
    kind_label = 'review'
    mutate = Sources.update_review
  elseif ev.kind == 'review_comment' then
    kind_label = 'inline comment'
    mutate = ReviewSrc.update_comment
  else
    kind_label = 'comment'
    mutate = Sources.update_comment
  end

  Editor.open({
    header = string.format('@%s  ·  editing %s', ev.author or '?', kind_label),
    body   = ev.body or '',
    ctx    = { org = self._ref.org, repo = self._ref.repo },
    on_submit = function(text)
      local app = self._app
      mutate(ev.id, text, function(_, err)
        if err then
          app:log():error('octopunk: edit failed: %s', err)
          return
        end
        app:log():info('octopunk: edit submitted')
        self:refresh()
      end)
    end,
  })
end

-- D: confirm + delete mutation. Cursor-aware shim around _delete_event.
function View:delete_at_cursor()
  if cursor_on_closed_fold() then
    self._app:log():info('octopunk: comment is folded; <Tab> to expand before deleting')
    return
  end
  local _, _, ev = self:event_at_cursor()
  if not ev then
    self._app:log():info('octopunk: no comment under cursor')
    return
  end
  self:_delete_event(ev)
end

function View:_delete_event(ev)
  if ev.kind == 'opened' then
    self._app:log():info('octopunk: cannot delete the description')
    return
  end
  if not ev.can_delete then
    self._app:log():warn("octopunk: you don't have permission to delete @%s's %s",
      ev.author or '?', ev.kind)
    return
  end

  local kind_label
  if ev.kind == 'review'         then kind_label = 'review'
  elseif ev.kind == 'review_comment' then kind_label = 'inline comment'
  else                                kind_label = 'comment' end
  local choice = vim.fn.confirm(
    string.format("Delete @%s's %s?", ev.author or '?', kind_label),
    '&Yes\n&No', 2)
  if choice ~= 1 then return end

  local app    = self._app
  local mutate
  if ev.kind == 'review'              then mutate = Sources.delete_review
  elseif ev.kind == 'review_comment'  then mutate = ReviewSrc.delete_comment
  else                                     mutate = Sources.delete_comment end
  mutate(ev.id, function(_, err)
    if err then
      app:log():error('octopunk: delete failed: %s', err)
      return
    end
    app:log():info('octopunk: deleted')
    self:refresh()
  end)
end

-- q: open editor seeded with the cursor event's body as a markdown
-- blockquote, ready for the user to type their reply below.
-- Cursor-aware shim around _quote_event.
function View:quote_reply()
  local _, _, ev = self:event_at_cursor()
  if not ev then
    self._app:log():info('octopunk: no comment under cursor to quote')
    return
  end
  self:_quote_event(ev)
end

function View:_quote_event(ev)
  if not self._data or not self._data.id then
    self._app:log():warn('octopunk: data not loaded yet')
    return
  end

  -- Build quoted body. Each line of the source gets a `> ` prefix; the
  -- trailing blank line gives the user a clean place to type below.
  local quoted = {}
  for _, line in ipairs(vim.split(ev.body or '', '\n', { plain = true })) do
    table.insert(quoted, '> ' .. line)
  end
  local seeded = table.concat(quoted, '\n') .. '\n\n'

  local viewer = self._app:user_login() or '?'
  -- Reply destination depends on kind. A review_comment reply goes
  -- back to its parent thread (via addPullRequestReviewThreadReply);
  -- everything else becomes a top-level PR / issue comment.
  local header_what = ev.kind == 'review_comment'
      and string.format('replying to @%s on %s:%d',
        ev.author or '?', ev.parent and ev.parent.path or '?',
        ev.parent and ev.parent.line or 0)
      or string.format('replying to @%s', ev.author or '?')
  Editor.open({
    header        = string.format('@%s  ·  %s', viewer, header_what),
    body          = seeded,
    ctx           = { org = self._ref.org, repo = self._ref.repo },
    cursor_at_end = true,
    start_insert  = true,
    on_submit     = function(text)
      if text == '' or text:gsub('^[%s>]+', '') == '' then
        self._app:log():info('octopunk: empty reply, skipping')
        return
      end
      local app = self._app
      if ev.kind == 'review_comment' and ev.parent and ev.parent.thread_id then
        ReviewSrc.reply(ev.parent.thread_id, text, function(_, err)
          if err then app:log():error('octopunk: thread reply failed: %s', err); return end
          app:log():info('octopunk: reply posted')
          self:refresh()
        end)
      else
        Sources.add_comment(self._data.id, text, function(_, err)
          if err then app:log():error('octopunk: reply failed: %s', err); return end
          app:log():info('octopunk: reply posted')
          self:refresh()
        end)
      end
    end,
  })
end

-- octopunk-event-header://<comment_id> dispatch. Currently routes to
-- the comment's GitHub permalink (same as gx on the whole row), but
-- carved out as its own scheme so we can repoint to a user-info hover
-- popup later without touching the renderer.
function View:_handle_event_header_url(url)
  local id = url:match('^octopunk%-event%-header://([^/]+)$')
  if not id then return end
  local ev = self:_find_event_by_id(id)
  if ev and ev.url then vim.ui.open(ev.url) end
end

-- Custom-fold toggle. Flips `_collapsed[id]` and re-renders the
-- timeline. Independent of vim's fold mechanism -- the renderer
-- emits a single summary header row for collapsed items and full
-- content for expanded ones, so a card-level toggle has no effect
-- on its parent thread or review.
--
-- `recursive` (used for top-level event + thread chevrons) ALSO
-- clears the collapsed state of all descendant items when expanding,
-- so opening a review is guaranteed to show everything inside in
-- one click. When collapsing, only the parent's id is set -- its
-- descendants are hidden anyway.
function View:_toggle_collapsed(id, recursive)
  if not id then return end
  local now_collapsed = not (self._collapsed[id] or false)
  self._collapsed[id] = now_collapsed or nil
  if recursive and self._data and not now_collapsed then
    -- Force-expand every descendant of this container.
    for _, ev in ipairs(self._data.events or {}) do
      if ev.id == id and ev.threads then
        for _, t in ipairs(ev.threads) do
          self._collapsed[t.id] = nil
          for _, c in ipairs(t.comments or {}) do
            self._collapsed[c.id] = nil
          end
        end
      elseif ev.threads then
        for _, t in ipairs(ev.threads) do
          if t.id == id then
            for _, c in ipairs(t.comments or {}) do
              self._collapsed[c.id] = nil
            end
          end
        end
      end
    end
  end
  -- Re-render preserving cursor position by card id.
  local state = self:_snapshot_conv_state()
  if self._data then self:_render(self._data) end
  self:_restore_conv_state(state)
end

function View:_handle_fold_url(url)
  local id = url:match('^octopunk%-fold://([^/]+)$')
  self:_toggle_collapsed(id, false)
end

function View:_handle_fold_recursive_url(url)
  local id = url:match('^octopunk%-fold%-recursive://([^/]+)$')
  self:_toggle_collapsed(id, true)
end

-- Find the smallest "fold-able item" containing the cursor row:
-- review_comment card > thread > top-level event. Returns the item's
-- id (the same id used to key `_collapsed`) and whether it's a
-- top-level event / thread (which use recursive toggle semantics).
function View:_item_at_cursor()
  if not self._event_boxes then return nil, false end
  local lnum = vim.fn.line('.')
  -- Check thread_ranges first; if cursor is in a thread, that's a
  -- container we'd recursive-toggle. But a card box inside the
  -- thread is more specific so we prefer it.
  local card_id
  for i, box in ipairs(self._event_boxes) do
    if box.kind == 'review_comment'
        and box.start <= lnum and lnum <= box['end'] then
      local cards = require('octopunk.view.sources').all_cards(self._data)
      local card = cards[i]
      if card and card.id then card_id = card.id end
    end
  end
  if card_id then return card_id, false end
  local thread_id
  for _, r in ipairs(self._thread_ranges or {}) do
    if r.start <= lnum and lnum <= r['end'] then
      thread_id = r.thread_id
    end
  end
  if thread_id then return thread_id, true end
  for i, box in ipairs(self._event_boxes) do
    if box.kind ~= 'review_comment'
        and box.start <= lnum and lnum <= box['end'] then
      local cards = require('octopunk.view.sources').all_cards(self._data)
      local ev = cards[i]
      if ev and ev.id then return ev.id, true end
    end
  end
  return nil, false
end

-- octopunk-action://<comment_id>/<verb> dispatch. Used by header-row
-- icon-button clicks; routes to the same _edit_event / _quote_event /
-- _delete_event methods the cursor-aware keymaps use, so behavior is
-- identical regardless of how the action was triggered.
function View:_handle_action_url(url)
  local id, verb = url:match('^octopunk%-action://([^/]+)/(.+)$')
  if not (id and verb) then
    self._app:log():warn('octopunk: malformed action url: %s', url)
    return
  end
  local ev = self:_find_event_by_id(id)
  if not ev then
    self._app:log():warn('octopunk: action target %s not found in current data', id)
    return
  end
  if     verb == 'edit'   then self:_edit_event(ev)
  elseif verb == 'quote'  then self:_quote_event(ev)
  elseif verb == 'delete' then self:_delete_event(ev)
  else
    self._app:log():warn('octopunk: unknown action verb %q', verb)
  end
end

-- Identify the thread under the cursor, in priority order:
--   1. Cursor on a review_comment card -> use card.parent.thread_id
--   2. Cursor in a thread row range (file header / diff snippet /
--      resolve marker / inter-card rail) -> use the range's thread.
--   3. Anywhere else -> nil.
-- Used by `R` (resolve), `gd` (jump to diff), and the `<2-LeftMouse>`
-- nav fallback so each action works from any line of the thread block.
function View:_thread_at_cursor()
  local _, _, ev = self:event_at_cursor()
  if ev and ev.kind == 'review_comment' and ev.parent and ev.parent.thread_id then
    return ev.parent.thread_id, ev.parent.review_id
  end
  if vim.api.nvim_get_current_win() == self._layout.conv_win then
    local lnum = vim.fn.line('.')
    for _, r in ipairs(self._thread_ranges or {}) do
      if r.start <= lnum and lnum <= r['end'] then
        return r.thread_id, r.review_id
      end
    end
  end
  return nil, nil
end

-- Decode an `octopunk-reaction://<id>/<content|+pick>` URL and
-- dispatch. Add/remove uses viewerHasReacted on the event's reactions
-- list to decide direction without an extra lookup; +pick opens the
-- 2x4 emoji float anchored at the cursor.
function View:_handle_reaction_url(url)
  local id, what = url:match('^octopunk%-reaction://([^/]+)/(.+)$')
  if not id or not what then
    self._app:log():warn('octopunk: malformed reaction url: %s', url)
    return
  end
  local event = self:_find_event_by_id(id)
  if not event then
    self._app:log():warn('octopunk: reaction target %s not found in current data', id)
    return
  end
  if what == '+pick' then
    self:_open_reaction_picker_for(event)
    return
  end
  -- Existing emoji span: toggle based on whether the viewer has
  -- already reacted with this content.
  local viewer_reacted = false
  for _, r in ipairs(event.reactions or {}) do
    if r.content == what then viewer_reacted = r.viewer_reacted; break end
  end
  self:_apply_reaction_mutation(event.id, what,
    viewer_reacted and Sources.remove_reaction or Sources.add_reaction,
    viewer_reacted and 'removed' or 'added')
end

function View:_open_reaction_picker_for(event)
  ReactionPicker.open(function(content)
    -- The picker handles only ADD: GitHub returns success for adding a
    -- reaction the viewer already has, so no need to pre-check.
    self:_apply_reaction_mutation(event.id, content,
      Sources.add_reaction, 'added')
  end)
end

function View:_apply_reaction_mutation(subject_id, content, mutate, label)
  mutate(subject_id, content, function(_, err)
    if err then
      self._app:log():error('octopunk: reaction %s failed: %s', label, err)
      return
    end
    self._app:log():info('octopunk: reaction %s (%s)', label, content)
    self:refresh()
    local pane = self._review and self._review.thread_pane or nil
    if pane and pane:is_open() then
      self:_refresh_thread_pane_after_change()
    end
  end)
end

-- ----- Reaction-hover popup ----------------------------------------

-- Find the hover target under the cursor (or nil). Hover-eligible
-- segments today:
--   * reactions (octopunk-reaction://...) -> { kind='reactor', ... }
--   * @user header segment (octopunk-event-header://<id>) -> the
--     event's author; resolves to { kind='user', login=<author> }
-- Picker (`+pick`) reactions, action buttons, and other segment
-- types return nil so they don't trigger a popup.
function View:_hover_target()
  if not self._segment_rows then return nil end
  local lnum = vim.fn.line('.')
  local segs = self._segment_rows[lnum]
  if not segs then return nil end
  local col = vim.fn.col('.') - 1
  for _, s in ipairs(segs) do
    if col >= s.start_col and col < s.end_col then
      local id, what = s.url:match('^octopunk%-reaction://([^/]+)/(.+)$')
      if id and what and what ~= '+pick' then
        return { kind = 'reactor', subject_id = id, content = what }
      end
      local ev_id = s.url:match('^octopunk%-event%-header://([^/]+)$')
      if ev_id then
        local ev = self:_find_event_by_id(ev_id)
        if ev and ev.author and ev.author ~= '?' then
          return { kind = 'user', login = ev.author }
        end
      end
      local mention_login = s.url:match('^octopunk%-user%-hover://(.+)$')
      if mention_login then
        return { kind = 'user', login = mention_login }
      end
      local owner, repo, sha =
        s.url:match('^octopunk%-commit%-hover://([^/]+)/([^/]+)/(.+)$')
      if owner and repo and sha then
        return { kind = 'commit', owner = owner, repo = repo, sha = sha }
      end
      local iss_owner, iss_repo, iss_num =
        s.url:match('^octopunk%-issue%-hover://([^/]+)/([^/]+)/(%d+)$')
      if iss_owner and iss_repo and iss_num then
        return { kind = 'issue', owner = iss_owner, repo = iss_repo,
                 number = tonumber(iss_num) }
      end
      return nil
    end
  end
  return nil
end

-- Stable string identifier for a hover target so the timer
-- callback can verify "still on the same target?" before painting
-- the popup. Reactor: subject + content. User: kind + login.
-- Commit: kind + owner/repo/sha.
local function hover_key(t)
  if t.kind == 'reactor' then
    return 'reactor:' .. t.subject_id .. '/' .. t.content
  elseif t.kind == 'user' then
    return 'user:' .. t.login
  elseif t.kind == 'commit' then
    return 'commit:' .. t.owner .. '/' .. t.repo .. '/' .. t.sha
  elseif t.kind == 'issue' then
    return 'issue:' .. t.owner .. '/' .. t.repo .. '/' .. tostring(t.number)
  end
  return ''
end

local function hover_targets_match(a, b)
  if not (a and b and a.kind == b.kind) then return false end
  if a.kind == 'reactor' then
    return a.subject_id == b.subject_id and a.content == b.content
  end
  if a.kind == 'user' then return a.login == b.login end
  if a.kind == 'commit' then
    return a.owner == b.owner and a.repo == b.repo and a.sha == b.sha
  end
  if a.kind == 'issue' then
    return a.owner == b.owner and a.repo == b.repo and a.number == b.number
  end
  return false
end

-- Tree-side hover: same flow as the conv-pane hover, but the
-- target is computed from the tree component's node-at-cursor rather
-- than from URL extmarks. Tree leaves with a `user = login` field
-- (assignees, reviewers, requested_reviewers, participants) trigger
-- the user-profile popup.
function View:_on_tree_hover_cursor_moved(delay_ms)
  self:_close_hover()
  if not self._tree then return end
  local lnum = vim.fn.line('.')
  local node = self._tree:node_at(lnum)
  if not node then return end

  -- Two tree hover paths today:
  --   * leaf with `node.user = login` (assignees / reviewers /
  --     participants in timeline mode) -> user-profile popup
  --   * leaf with `node.data.kind == 'commit'` (review-mode tree
  --     under the Commits section) -> commit hover, no fetch
  --     since the data is already in the node
  local target, on_fire
  if node.user then
    target  = { kind = 'user', login = node.user }
    on_fire = function() self:_show_user_popup(node.user) end
  elseif node.data and node.data.kind == 'commit' and node.data.sha then
    -- We render directly from node.data without a Sources.fetch
    -- because Review.fetch_meta already populated the same fields
    -- (sha, short, subject, body, date, author).
    target = { kind = 'commit',
      owner = self._ref.org, repo = self._ref.repo, sha = node.data.sha }
    on_fire = function()
      self:_render_commit_popup({
        sha     = node.data.sha,
        short   = node.data.sha and node.data.sha:sub(1, 7),
        subject = node.data.subject or '',
        body    = node.data.body,
        date    = node.data.date,
        author  = node.data.author,
      })
    end
  end
  if not target then return end

  local key = hover_key(target)
  self._hover.key = key
  self._hover.timer = vim.defer_fn(function()
    if self._hover.key ~= key then return end
    if not self:is_valid() then return end
    if vim.api.nvim_get_current_buf() ~= self._layout.tree_buf then return end
    local ln = vim.fn.line('.')
    local n = self._tree:node_at(ln)
    if not n then return end
    if target.kind == 'user' and n.user ~= target.login then return end
    if target.kind == 'commit'
        and (not n.data or n.data.sha ~= target.sha) then return end
    on_fire()
  end, delay_ms)
end

function View:_on_hover_cursor_moved(delay_ms)
  -- Always tear down on cursor move; either the cursor is leaving the
  -- popup-eligible position, or it's hopping between segments and we
  -- want a fresh popup pinned at the new spot.
  self:_close_hover()
  local target = self:_hover_target()
  if not target then return end
  local key = hover_key(target)
  self._hover.key = key
  self._hover.timer = vim.defer_fn(function()
    -- Validate state when the timer fires: popup may have been
    -- dismissed or the cursor may have moved off (the corresponding
    -- CursorMoved would have already cleared the timer, but
    -- defer_fn doesn't expose a cancel handle so we double-check).
    if self._hover.key ~= key then return end
    if not self:is_valid() then return end
    if vim.api.nvim_get_current_buf() ~= self._layout.conv_buf then return end
    local now = self:_hover_target()
    if not hover_targets_match(now, target) then return end
    if target.kind == 'reactor' then
      self:_show_reactor_popup(target.subject_id, target.content)
    elseif target.kind == 'user' then
      self:_show_user_popup(target.login)
    elseif target.kind == 'commit' then
      self:_show_commit_popup(target.owner, target.repo, target.sha)
    elseif target.kind == 'issue' then
      self:_show_issue_popup(target.owner, target.repo, target.number)
    end
  end, delay_ms)
end

function View:_close_hover()
  if self._hover.timer then
    -- vim.defer_fn returns a uv.Timer; close it to prevent the
    -- callback firing after we've moved on.
    pcall(function() self._hover.timer:stop(); self._hover.timer:close() end)
    self._hover.timer = nil
  end
  self._hover.key = nil
  if self._hover.win and vim.api.nvim_win_is_valid(self._hover.win) then
    pcall(vim.api.nvim_win_close, self._hover.win, true)
  end
  self._hover.win = nil
  self._hover.buf = nil
end

function View:_show_reactor_popup(subject_id, content)
  local cached = self._reactor_cache[subject_id]
                 and self._reactor_cache[subject_id][content]
  if cached then
    self:_render_reactor_popup(cached, content)
    return
  end
  local expected_key = hover_key({ kind = 'reactor',
    subject_id = subject_id, content = content })
  Sources.fetch_reactors(subject_id, function(map, err)
    if err then
      self._app:log():warn('octopunk: fetch_reactors(%s) failed: %s',
        subject_id:sub(1, 12), err)
      return
    end
    if not self:is_valid() then return end
    self._reactor_cache[subject_id] = map or {}
    if self._hover.key ~= expected_key then return end
    self:_render_reactor_popup(self._reactor_cache[subject_id][content], content)
  end)
end

function View:_show_user_popup(login)
  if not login then return end
  local cached = self._user_cache[login]
  if cached then
    self:_render_user_popup(cached)
    return
  end
  -- Track the expected hover key BEFORE the fetch starts so the
  -- callback can verify the cursor hasn't moved off this user. The
  -- previous check used `_hover_target()`, which only inspects
  -- conv-pane segment rows — when the hover originated from the
  -- tree pane (Participants / Reviewers / Assignees) the post-fetch
  -- check returned nil and the popup was suppressed, making tree
  -- hover work only on the cached re-hover path.
  local expected_key = hover_key({ kind = 'user', login = login })
  Sources.fetch_user(login, function(profile, err)
    if err then
      self._app:log():warn('octopunk: fetch_user(%s) failed: %s', login, err)
      return
    end
    if not self:is_valid() then return end
    self._user_cache[login] = profile or {}
    if self._hover.key ~= expected_key then return end
    self:_render_user_popup(self._user_cache[login])
  end)
end

-- Render the user-profile floating popup. Mirrors the desktop's
-- UserCard layout: avatar omitted (no images in a terminal), but
-- name + bio + company + location + stats. Anchored at cursor with
-- a rounded border, focusable=false so it auto-closes when the
-- cursor moves.
function View:_render_user_popup(profile)
  if not profile or not profile.login then return end
  if not self:is_valid() then return end

  local lines = {}
  local function push(s) table.insert(lines, s) end
  if profile.name and profile.name ~= '' then
    push('  ' .. profile.name)
  end
  if profile.bio and profile.bio ~= '' then
    if #lines > 0 then push('') end
    -- Wrap bio at 50 cells so the popup doesn't get gigantic.
    local body_inner = 50
    for _, l in ipairs(vim.split(profile.bio, '\n', { plain = true })) do
      if l == '' then push('') else
        for _, w in ipairs(require('octopunk.view.box').wrap_text(l, body_inner)) do
          push('  ' .. w)
        end
      end
    end
  end
  local meta = {}
  -- The `kind` discriminator from fetch_user selects the right meta
  -- + stats lines per profile shape (user / org / team).
  local kind = profile.kind or 'user'
  if kind == 'team' then
    table.insert(meta, '🏢 team in @' .. (profile.org or '?'))
  elseif kind == 'org' then
    table.insert(meta, '🏢 organization')
  elseif profile.company and profile.company ~= '' then
    table.insert(meta, '🏢 ' .. profile.company)
  end
  if profile.location and profile.location ~= '' then table.insert(meta, '📍 ' .. profile.location) end
  if #meta > 0 then
    if #lines > 0 then push('') end
    for _, m in ipairs(meta) do push('  ' .. m) end
  end
  local stats
  if kind == 'team' then
    stats = string.format('  👥 %d members', profile.members or 0)
  elseif kind == 'org' then
    stats = string.format('  👥 %d members  ·  📦 %d repos',
      profile.members or 0, profile.public_repos or 0)
  else
    stats = string.format('  👥 %d followers  ·  📦 %d repos',
      profile.followers or 0, profile.public_repos or 0)
  end
  if #lines > 0 then push('') end
  push(stats)

  if #lines == 0 then push('  (no profile data)') end

  local width = 0
  for _, l in ipairs(lines) do
    width = math.max(width, vim.fn.strdisplaywidth(l))
  end
  width  = math.min(60, math.max(28, width + 2))
  local height = math.min(12, #lines)

  local buf = vim.api.nvim_create_buf(false, true)
  pcall(vim.api.nvim_buf_set_var, buf, 'octopunk', true)
  vim.bo[buf].bufhidden  = 'wipe'
  vim.bo[buf].modifiable = true
  vim.api.nvim_buf_set_lines(buf, 0, -1, false, lines)
  vim.bo[buf].modifiable = false

  local title = ' @' .. profile.login .. ' '
  local win = vim.api.nvim_open_win(buf, false, {
    relative  = 'cursor',
    row       = 1,
    col       = 0,
    width     = width,
    height    = height,
    style     = 'minimal',
    border    = 'rounded',
    focusable = false,
    zindex    = 100,
    title     = title,
    title_pos = 'left',
    noautocmd = true,
  })
  pcall(vim.api.nvim_set_option_value, 'winhighlight', 'Normal:NormalFloat',
    { scope = 'local', win = win })

  self._hover.win = win
  self._hover.buf = buf
end

-- Commit hover. `commit` carries { sha, short, subject, body, date,
-- author }. Used by both the body-URL hover (after fetch via
-- Sources.fetch_commit) and the review-tree commit-leaf hover (data
-- already in the node, no fetch).
function View:_show_commit_popup(owner, repo, sha)
  local key = string.format('%s/%s/%s', owner, repo, sha)
  local cached = self._commit_cache[key]
  if cached then
    self:_render_commit_popup(cached)
    return
  end
  local expected_key = hover_key({ kind = 'commit',
    owner = owner, repo = repo, sha = sha })
  Sources.fetch_commit(owner, repo, sha, function(commit, err)
    if err then
      self._app:log():warn('octopunk: fetch_commit(%s) failed: %s',
        sha:sub(1, 7), err)
      return
    end
    if not self:is_valid() then return end
    self._commit_cache[key] = commit or {}
    if self._hover.key ~= expected_key then return end
    self:_render_commit_popup(self._commit_cache[key])
  end)
end

function View:_render_commit_popup(commit)
  if not commit or not commit.sha then return end
  if not self:is_valid() then return end

  local Timeago = require('octopunk.view.timeago')
  local Box = require('octopunk.view.box')

  local lines = {}
  local function push(s) table.insert(lines, s) end

  -- Subject line as the popup body's first row.
  if commit.subject and commit.subject ~= '' then
    local body_inner = 60
    for _, w in ipairs(Box.wrap_text(commit.subject, body_inner)) do
      push('  ' .. w)
    end
  end
  -- Free-form message body, wrapped. Skip when empty so a commit
  -- with subject only just shows the subject.
  if commit.body and commit.body ~= '' then
    if #lines > 0 then push('') end
    local body_inner = 60
    for _, l in ipairs(vim.split(commit.body, '\n', { plain = true })) do
      if l == '' then push('')
      else
        for _, w in ipairs(Box.wrap_text(l, body_inner)) do
          push('  ' .. w)
        end
      end
    end
  end
  if #lines == 0 then push('  (no commit message)') end

  local width = 0
  for _, l in ipairs(lines) do
    width = math.max(width, vim.fn.strdisplaywidth(l))
  end
  width  = math.min(70, math.max(40, width + 2))
  local height = math.min(15, #lines)

  local buf = vim.api.nvim_create_buf(false, true)
  pcall(vim.api.nvim_buf_set_var, buf, 'octopunk', true)
  vim.bo[buf].bufhidden  = 'wipe'
  vim.bo[buf].modifiable = true
  vim.api.nvim_buf_set_lines(buf, 0, -1, false, lines)
  vim.bo[buf].modifiable = false

  local short = commit.short or commit.sha:sub(1, 7)
  local ago = commit.date and (' · ' .. Timeago.format(commit.date)) or ''
  local by  = commit.author and (' by @' .. commit.author) or ''
  local title = string.format(' %s%s%s ', short, by, ago)
  local win = vim.api.nvim_open_win(buf, false, {
    relative  = 'cursor',
    row       = 1,
    col       = 0,
    width     = width,
    height    = height,
    style     = 'minimal',
    border    = 'rounded',
    focusable = false,
    zindex    = 100,
    title     = title,
    title_pos = 'left',
    noautocmd = true,
  })
  pcall(vim.api.nvim_set_option_value, 'winhighlight', 'Normal:NormalFloat',
    { scope = 'local', win = win })

  self._hover.win = win
  self._hover.buf = buf
end

-- Issue / PR hover. Triggered by `#NNNN` and `owner/repo#NNNN`
-- references inside comment bodies (markdown.lua rewrites those to
-- the octopunk-issue-hover:// scheme). The fetch resolves whether
-- it's an Issue or a PullRequest; the popup renders title + state
-- + author + body excerpt + label chips + comment count.
function View:_show_issue_popup(owner, repo, number)
  local key = string.format('%s/%s/%d', owner, repo, number)
  local cached = self._issue_cache[key]
  if cached then
    self:_render_issue_popup(cached, owner, repo, number)
    return
  end
  local expected_key = hover_key({ kind = 'issue',
    owner = owner, repo = repo, number = number })
  Sources.fetch_issue(owner, repo, number, function(issue, err)
    if err then
      self._app:log():warn('octopunk: fetch_issue(%s) failed: %s', key, err)
      return
    end
    if not self:is_valid() then return end
    self._issue_cache[key] = issue or {}
    if self._hover.key ~= expected_key then return end
    self:_render_issue_popup(self._issue_cache[key], owner, repo, number)
  end)
end

function View:_render_issue_popup(issue, owner, repo, number)
  if not (issue and issue.number) then return end
  if not self:is_valid() then return end

  local Timeago = require('octopunk.view.timeago')
  local Box = require('octopunk.view.box')

  local lines = {}
  local function push(s) table.insert(lines, s) end

  local body_inner = 60
  if issue.title and issue.title ~= '' then
    for _, w in ipairs(Box.wrap_text(issue.title, body_inner)) do
      push('  ' .. w)
    end
  end
  if issue.body and issue.body ~= '' then
    if #lines > 0 then push('') end
    -- Cap body preview at 6 lines — popup is a preview, not a full
    -- reader. If truncated, append an ellipsis line so the user
    -- knows there's more.
    local body_lines, cap = {}, 6
    for _, l in ipairs(vim.split(issue.body, '\n', { plain = true })) do
      if l == '' then table.insert(body_lines, '')
      else
        for _, w in ipairs(Box.wrap_text(l, body_inner)) do
          table.insert(body_lines, w)
        end
      end
      if #body_lines > cap then break end
    end
    local truncated = #body_lines > cap
    if truncated then
      while #body_lines > cap do table.remove(body_lines) end
    end
    for _, l in ipairs(body_lines) do push('  ' .. l) end
    if truncated then push('  ...') end
  end
  if issue.labels and #issue.labels > 0 then
    if #lines > 0 then push('') end
    local names = {}
    for _, lab in ipairs(issue.labels) do table.insert(names, lab.name) end
    push('  🏷  ' .. table.concat(names, ', '))
  end

  local meta = {}
  if issue.comments and issue.comments > 0 then
    table.insert(meta, '💬 ' .. tostring(issue.comments))
  end
  if #meta > 0 then
    if #lines > 0 then push('') end
    push('  ' .. table.concat(meta, '  ·  '))
  end

  if #lines == 0 then push('  (no preview)') end

  local width = 0
  for _, l in ipairs(lines) do
    width = math.max(width, vim.fn.strdisplaywidth(l))
  end
  width  = math.min(70, math.max(40, width + 2))
  local height = math.min(18, #lines)

  local buf = vim.api.nvim_create_buf(false, true)
  pcall(vim.api.nvim_buf_set_var, buf, 'octopunk', true)
  vim.bo[buf].bufhidden  = 'wipe'
  vim.bo[buf].modifiable = true
  vim.api.nvim_buf_set_lines(buf, 0, -1, false, lines)
  vim.bo[buf].modifiable = false

  -- State glyph: same conventions used in the omnibar / event header.
  local state = issue.state or '?'
  local kind  = issue.kind  or 'issue'
  local glyph
  if kind == 'pr' then
    if issue.is_draft then glyph = '◯'
    elseif state == 'MERGED' then glyph = '⬢'
    elseif state == 'CLOSED' then glyph = '✗'
    else glyph = '◐' end
  else
    glyph = state == 'CLOSED' and '✗' or '◯'
  end
  local kind_label = kind == 'pr' and 'PR' or 'Issue'
  local ago = issue.date and (' · ' .. Timeago.format(issue.date)) or ''
  local by  = (issue.author and issue.author ~= '?') and (' by @' .. issue.author) or ''
  local title = string.format(' %s %s %s/%s#%d%s%s ',
    glyph, kind_label, owner, repo, number, by, ago)

  local win = vim.api.nvim_open_win(buf, false, {
    relative  = 'cursor',
    row       = 1,
    col       = 0,
    width     = width,
    height    = height,
    style     = 'minimal',
    border    = 'rounded',
    focusable = false,
    zindex    = 100,
    title     = title,
    title_pos = 'left',
    noautocmd = true,
  })
  pcall(vim.api.nvim_set_option_value, 'winhighlight', 'Normal:NormalFloat',
    { scope = 'local', win = win })

  self._hover.win = win
  self._hover.buf = buf
end

function View:_render_reactor_popup(entry, content)
  local Reactions = require('octopunk.reactions')
  if not entry or not entry.logins then return end
  if not self:is_valid() then return end

  local lines = {}
  for _, login in ipairs(entry.logins) do
    table.insert(lines, '  @' .. login)
  end
  if entry.total > #entry.logins then
    table.insert(lines,
      string.format('  ... and %d more', entry.total - #entry.logins))
  end
  if #lines == 0 then return end

  local width = 0
  for _, l in ipairs(lines) do
    width = math.max(width, vim.fn.strdisplaywidth(l))
  end
  width  = math.min(40, math.max(16, width + 2))
  local height = math.min(10, #lines)

  local buf = vim.api.nvim_create_buf(false, true)
  pcall(vim.api.nvim_buf_set_var, buf, 'octopunk', true)
  vim.bo[buf].bufhidden  = 'wipe'
  vim.bo[buf].modifiable = true
  vim.api.nvim_buf_set_lines(buf, 0, -1, false, lines)
  vim.bo[buf].modifiable = false

  local title = string.format(' %s %d ', Reactions.glyph(content), entry.total)
  local win = vim.api.nvim_open_win(buf, false, {
    relative  = 'cursor',
    row       = 1,
    col       = 0,
    width     = width,
    height    = height,
    style     = 'minimal',
    border    = 'rounded',
    focusable = false,
    zindex    = 100,
    title     = title,
    title_pos = 'left',
    noautocmd = true,
  })
  pcall(vim.api.nvim_set_option_value, 'winhighlight', 'Normal:NormalFloat',
    { scope = 'local', win = win })

  self._hover.win = win
  self._hover.buf = buf
end

-- Walk every event (top-level + nested review-thread comments) until
-- we find the one with this id. Reactions need this because the click
-- URL carries a comment id and we have to look up the event record to
-- read viewerHasReacted before deciding add vs remove.
function View:_find_event_by_id(id)
  if not id then return nil end
  if self._data then
    for _, ev in ipairs(Sources.all_events(self._data)) do
      if ev.id == id then return ev end
      if ev.kind == 'review' and ev.threads then
        for _, t in ipairs(ev.threads) do
          for _, c in ipairs(t.comments or {}) do
            if c.id == id then return c end
          end
        end
      end
    end
  end
  local active = Review.active()
  local meta = active and active.meta or nil
  for _, t in ipairs((meta and meta.threads) or {}) do
    for _, c in ipairs(t.comments or {}) do
      if c.id == id then return c end
    end
  end
  return nil
end

-- Look up the normalized thread record by id from the timeline data.
-- Returns nil if the thread isn't present (e.g. data hasn't loaded).
function View:_find_thread(thread_id, review_id)
  for _, e in ipairs(self._data and self._data.events or {}) do
    if e.kind == 'review' and e.id == review_id and e.threads then
      for _, t in ipairs(e.threads) do
        if t.id == thread_id then return t end
      end
    end
  end
  return nil
end

-- R on a review-thread comment card: toggle the parent thread's
-- resolved state via GitHub's resolveReviewThread / unresolveReviewThread
-- mutations. After success, refresh so the [RESOLVED] flag (and the
-- card's fold-by-default state) update in place. On any other row
-- this falls through to a plain refresh.
function View:_resolve_or_refresh()
  local thread_id, review_id = self:_thread_at_cursor()

  if not thread_id then
    self:refresh()
    return
  end

  local thread = self:_find_thread(thread_id, review_id)
  if not thread then
    self._app:log():warn('octopunk: could not find parent thread for resolve')
    return
  end
  local mutate = thread.is_resolved
    and ReviewSrc.unresolve_thread
    or  ReviewSrc.resolve_thread
  local label = thread.is_resolved and 'unresolved' or 'resolved'
  mutate(thread.id, function(_, err)
    if err then
      self._app:log():error('octopunk: toggle resolve failed: %s', err)
      return
    end
    self._app:log():info('octopunk: thread %s', label)
    self:refresh()
  end)
end

-- gd / `<2-LeftMouse>` on a review-thread row: open the file diff in
-- review mode and place the cursor on the discussed line. Mirrors the
-- desktop's `handleGoToLine` for picking the file-view-mode:
--   commit_id == head_sha   -> all-commits view
--   commit_id ∈ PR commits  -> view that specific commit
--   anything else           -> all-commits (force-pushed away)
--
-- Auto-enters the review session (gh pr checkout) if needed; auto-
-- flips into review mode if currently in timeline mode. Each step
-- runs async and the next is wired up in its callback.
function View:_navigate_to_review_at_cursor()
  if self._data and self._data.kind ~= 'pr' then return end

  local thread_id, review_id = self:_thread_at_cursor()
  if not thread_id then return end
  local thread = self:_find_thread(thread_id, review_id)
  if not thread or not thread.path then
    self._app:log():warn('octopunk: thread under cursor has no file path')
    return
  end

  -- Outdated threads have no current diff line to land on — the line
  -- the comment was made against was force-pushed out from under it,
  -- and any commit-view we picked would either skip the file (not
  -- changed in that commit) or land the cursor somewhere unrelated.
  -- Refuse upfront with a notify so the user sees the reason; don't
  -- enter review mode at all (no point flipping just to land on the
  -- review home placeholder).
  if thread.is_outdated then
    vim.notify('octopunk: cannot navigate to outdated hunk',
      vim.log.levels.WARN)
    self._app:log():info(
      'octopunk: refusing nav to outdated thread on %s', thread.path)
    return
  end

  -- Pull the line / side / commit anchors off the thread. `line` is
  -- the comment's anchor line (multi-line comments use the END line);
  -- `start_line` is the multi-line range's start, only used as a
  -- fallback when `line` is null on outdated threads.
  --
  -- commit_id chooses which commit to view at; head_commit_id is the
  -- GraphQL `commit.oid` (latest commit the thread tracks), with
  -- original_commit_id as the fallback for outdated threads. nil is
  -- fine — _apply_navigation falls back to all-commits view at HEAD.
  local nav = {
    thread_id          = thread.id,
    path               = thread.path,
    line               = thread.line or thread.original_line,
    start_line         = thread.start_line,
    side               = thread.side or 'RIGHT',
    commit_id          = thread.head_commit_id or thread.original_commit_id,
    head_commit_id     = thread.head_commit_id,
    original_commit_id = thread.original_commit_id,
    is_outdated        = thread.is_outdated or false,
  }

  -- Single-callback chain: each step either runs the next directly
  -- (state already correct) or kicks off an async op that calls the
  -- next on completion. Avoids racing two parallel Review.refresh
  -- requests, which previously let enter_review_mode's refresh fire
  -- AFTER navigation already opened the file diff -- _render_review
  -- in that callback then re-opened the file from scratch and lost
  -- the cursor placement.
  local function step_apply()
    self:_apply_navigation(nav)
  end

  local function step_enter_review()
    -- enter_review_mode invokes on_ready exactly once after meta is
    -- loaded AND the post-refresh render has been committed.
    self:enter_review_mode(step_apply)
  end

  if not Review.is_active()
      or Review.active().ref.org    ~= self._ref.org
      or Review.active().ref.repo   ~= self._ref.repo
      or Review.active().ref.number ~= self._ref.number then
    -- Need to enter a session first. Ensure focus is on a view buffer
    -- so Review.enter can read octopunk_view_ref.
    local cur = vim.api.nvim_get_current_buf()
    if cur ~= self._layout.tree_buf and cur ~= self._layout.conv_buf then
      pcall(vim.api.nvim_set_current_win, self._layout.conv_win)
    end
    Review.enter(self._app, function(ok)
      if not ok or not self:is_valid() then return end
      step_enter_review()
    end)
    return
  end

  step_enter_review()
end

-- Apply the navigation payload to a ready review session: select the
-- right commit view, open the file diff, position the cursor on the
-- anchored line. Idempotent — re-running with the same nav is a no-op
-- (cursor lands on the same line).
function View:_apply_navigation(nav)
  local active = Review.active()
  if not active or not active.meta then return end
  local meta = active.meta

  -- Decide which commit to view at. Mirrors the desktop's
  -- PullRequestPage.svelte handleGoToLine:
  --   commit_id == head_sha    -> all-commits view (target_sha = nil)
  --   commit_id ∈ meta.commits -> view that specific commit
  --   anything else            -> all-commits at HEAD (the only
  --                               remaining target now that outdated
  --                               threads are refused upstream)
  local target_sha = nil
  if nav.commit_id and nav.commit_id ~= meta.head_sha then
    for _, c in ipairs(meta.commits or {}) do
      if c.sha == nav.commit_id then
        target_sha = nav.commit_id
        break
      end
    end
  end

  self._app:log():info('octopunk: navigate %s to %s%s',
    nav.path,
    target_sha and ('commit ' .. target_sha:sub(1, 7)) or 'all-commits view',
    nav.line and (' line ' .. nav.line) or '')

  if target_sha ~= self._review.selected_sha then
    if target_sha == nil then
      Review.return_to_head()
      self._review.selected_sha = nil
    else
      local ok, err = Review.checkout_commit(target_sha)
      if not ok then
        self._app:log():warn('octopunk: checkout %s failed: %s',
          target_sha:sub(1, 7), err or '?')
        return
      end
      self._review.selected_sha = target_sha
    end
    self:_render_review()
  end

  -- Tear down the thread popup pane if open: it captures one of the
  -- diff windows, and re-opening a file diff while it's still up
  -- would target the hidden buffer.
  self:_close_thread_if_open()

  self:open_file_diff(nav.path)
  -- open_file_diff calls _apply_threads_to_diff, which populates the
  -- Diff's _anchored list. Look up THIS thread's anchored line so we
  -- land where it actually rendered (Tier 2 content matching may
  -- shift the line vs the API's recorded value).
  if not self._review.diff or not self._review.diff:is_open() then return end
  for _, a in ipairs(self._review.diff:anchored()) do
    if a.thread_id == nav.thread_id then
      self._review.diff:focus_line(a.side, a.line)
      return
    end
  end

  -- Anchoring fell through even on a non-outdated thread. Should be
  -- rare: the thread record said is_outdated=false but content
  -- matching against the current diff still couldn't place it (very
  -- heavy refactor or a renamed/moved file the diff doesn't cover).
  -- Leave the file open at the top with a notify.
  self._app:log():info(
    'octopunk: could not anchor thread to current diff; opened %s', nav.path)
  vim.notify(
    string.format('octopunk: opened %s but could not place cursor on the comment line',
      nav.path),
    vim.log.levels.INFO)
end

function View:add_comment()
  -- In review mode, when a file diff is open and the cursor is on a
  -- diff buffer, delegate to adding a review comment on the current
  -- diff line (same as pressing `a` on the diff).
  if self._mode == 'review' and self._review.diff and self._review.diff:is_open() then
    local curbuf = vim.api.nvim_get_current_buf()
    local base_buf, head_buf = self._review.diff:buffers()
    if curbuf == base_buf or curbuf == head_buf then
      self:_add_review_comment_from_diff()
      return
    end
  end

  if not self._data or not self._data.id then
    self._app:log():warn('octopunk: data not loaded yet')
    return
  end

  -- Context-aware add. If the cursor is sitting on a review-thread
  -- comment card, "add" means "reply to THIS thread" — that matches
  -- intuition (the user is reading a thread; they expect adding to
  -- contribute to the thread, not bypass it with a top-level PR
  -- comment). For any other card (or no card), add a top-level
  -- comment as before.
  local _, _, ev = self:event_at_cursor()
  local viewer = self._app:user_login() or '?'

  if ev and ev.kind == 'review_comment' and ev.parent and ev.parent.thread_id then
    -- Find the parent review event so we can name it in the header.
    local review_author = '?'
    for _, e in ipairs(self._data.events or {}) do
      if e.kind == 'review' and e.id == ev.parent.review_id then
        review_author = e.author or '?'
        break
      end
    end
    local where = string.format('%s:%d',
      ev.parent.path or '?', ev.parent.line or 0)
    Editor.open({
      header       = string.format('@%s  ·  reply to @%s\'s review on %s',
        viewer, review_author, where),
      body         = '',
      ctx          = { org = self._ref.org, repo = self._ref.repo },
      start_insert = true,
      on_submit    = function(text)
        if text == '' then
          self._app:log():info('octopunk: empty reply, skipping'); return
        end
        local app = self._app
        ReviewSrc.reply(ev.parent.thread_id, text, function(_, err)
          if err then
            app:log():error('octopunk: thread reply failed: %s', err); return
          end
          app:log():info('octopunk: reply posted to review thread')
          self:refresh()
        end)
      end,
    })
    return
  end

  Editor.open({
    header     = string.format('@%s  ·  new comment', viewer),
    body       = '',
    ctx        = { org = self._ref.org, repo = self._ref.repo },
    start_insert = true,
    on_submit  = function(text)
      if text == '' then
        self._app:log():info('octopunk: empty comment, skipping')
        return
      end
      local app = self._app
      Sources.add_comment(self._data.id, text, function(_, err)
        if err then
          app:log():error('octopunk: add comment failed: %s', err)
          return
        end
        app:log():info('octopunk: comment added')
        self:refresh()
      end)
    end,
  })
end

-- Move the conversation pane's cursor to the line where the Nth event
-- starts, and center it in view. Tree's Comments leaves use this when
-- the user presses <CR> on a leaf. Focus stays on the tree pane.
function View:scroll_to_event(idx)
  local row = self._event_rows and self._event_rows[idx]
  if not row then return end
  if not self._layout
      or not vim.api.nvim_win_is_valid(self._layout.conv_win) then
    return
  end
  pcall(vim.api.nvim_win_set_cursor, self._layout.conv_win, { row, 0 })
  vim.api.nvim_win_call(self._layout.conv_win, function()
    pcall(vim.cmd, 'normal! zz')
  end)
end

function View:refresh()
  if not self:is_valid() then return end

  -- In review mode, R refreshes the review meta + the open file's
  -- thread anchors instead of the timeline data.
  if self._mode == 'review' then
    Review.refresh(function(_, err)
      if err then
        self._app:log():warn('octopunk: review refresh failed: %s', err)
        return
      end
      if not self:is_valid() then return end
      self:_render_review()
      if self._review.diff and self._review.selected_file then
        self:_apply_threads_to_diff()
      end
    end)
    return
  end

  -- Timeline mode: NO "loading" placeholder repaint. Keep the current
  -- content on screen during the async fetch — repainting and then
  -- re-painting with new data resets cursor / scroll / folds, which
  -- is jarring after a small mutation. Snapshot logical state now,
  -- and after the new render is committed jump back to the same card
  -- (by id) and re-apply user-toggled folds.
  local state = self:_snapshot_conv_state()

  -- Render helper shared between the partial (streaming) callback
  -- and the final callback. Both go through the same eventignore +
  -- snapshot-restore dance so the user keeps their cursor /
  -- selected card across mid-flight re-renders.
  local function commit(data)
    if not self:is_valid() then return end
    self._data = data
    self._reactor_cache = {}
    self:_close_hover()
    local saved_ei = vim.o.eventignore
    vim.o.eventignore = 'all'
    pcall(function()
      self:_render(data)
      self:_restore_conv_state(state)
    end)
    vim.o.eventignore = saved_ei
  end

  Sources.fetch(self._ref.org, self._ref.repo, self._ref.number, function(data, err)
    if not self:is_valid() then return end
    if err then
      self._app:log():warn('view: fetch %s/%s#%d failed: %s',
        self._ref.org, self._ref.repo, self._ref.number, err)
      return
    end
    commit(data)
  end, function(partial)
    -- Streaming intermediate render. on_partial only fires when
    -- pagination follow-ups are queued, so the final render after
    -- it will land with the complete data.
    commit(partial)
  end)
end

-- Capture the conv pane's state before a refresh so we can put the
-- user back where they were after the new content lands. Returns nil
-- when there's nothing to capture (initial load, mode mismatch, etc.).
function View:_snapshot_conv_state()
  if self._mode ~= 'timeline' then return nil end
  local conv_win = self._layout.conv_win
  if not (conv_win and vim.api.nvim_win_is_valid(conv_win)) then return nil end
  if not (self._event_boxes and self._data) then return nil end

  local view = vim.api.nvim_win_call(conv_win, function()
    return vim.fn.winsaveview()
  end)

  -- Identify the card the cursor is on by ID (event id / comment id).
  -- Stable across re-renders even when card row positions shift.
  local cursor_card_id, cursor_offset
  local lnum = view.lnum or 1
  local cards = require('octopunk.view.sources').all_cards(self._data)
  for i, box in ipairs(self._event_boxes) do
    if box.start <= lnum and lnum <= box['end'] then
      local card = cards[i]
      if card and card.id then
        cursor_card_id = card.id
        cursor_offset  = lnum - box.start
      end
      break
    end
  end

  -- Snapshot which cards are currently folded. The default render
  -- closes resolved-thread cards via box.closed; this captures any
  -- ADDITIONAL folds the user has toggled on. After re-render we
  -- re-apply them by id.
  local folded_ids = {}
  vim.api.nvim_win_call(conv_win, function()
    for i, box in ipairs(self._event_boxes or {}) do
      if vim.fn.foldclosed(box.start) ~= -1 then
        local card = cards[i]
        if card and card.id then folded_ids[card.id] = true end
      end
    end
  end)

  return {
    view           = view,
    cursor_card_id = cursor_card_id,
    cursor_offset  = cursor_offset,
    folded_ids     = folded_ids,
  }
end

-- Apply the snapshot taken before refresh: scroll position, cursor
-- (re-located to the same logical card by id), and user-toggled folds.
function View:_restore_conv_state(state)
  if not state then return end
  local conv_win = self._layout.conv_win
  if not (conv_win and vim.api.nvim_win_is_valid(conv_win)) then return end
  if not self._data then return end

  -- Baseline scroll restore — will be refined by the by-id cursor
  -- jump below if we still have the same card.
  pcall(vim.api.nvim_win_call, conv_win, function()
    vim.fn.winrestview(state.view)
  end)

  local cards = require('octopunk.view.sources').all_cards(self._data)

  -- Re-jump to the same card by id. If the card was deleted (e.g.
  -- after a delete mutation), winrestview's row is the best fallback.
  if state.cursor_card_id then
    for i, c in ipairs(cards) do
      if c.id == state.cursor_card_id then
        local box = self._event_boxes[i]
        if box then
          local target = math.min(box['end'],
            box.start + (state.cursor_offset or 0))
          pcall(vim.api.nvim_win_set_cursor, conv_win, { target, 0 })
        end
        break
      end
    end
  end

  -- Re-apply user-toggled folds (those NOT already closed by the
  -- default render via box.closed).
  if state.folded_ids and next(state.folded_ids) then
    pcall(vim.api.nvim_win_call, conv_win, function()
      for i, box in ipairs(self._event_boxes or {}) do
        local c = cards[i]
        if c and c.id and state.folded_ids[c.id] then
          pcall(vim.cmd, string.format('silent! %d,%dfoldclose',
            box.start, box['end']))
        end
      end
    end)
  end
end

function View:_render(data)
  if not self:is_valid() then return end
  -- In review mode the tree + conv pane are dedicated to review UI;
  -- a late-arriving timeline fetch would otherwise clobber them.
  -- Stash the data so it's ready when the user flips back to timeline.
  if self._mode == 'review' then
    self._data = data or self._data
    return
  end
  self._tree:set_nodes(TreeData.build(data))
  -- Seed the collapsed set from data on first render. Two rules:
  --   1. Each individual resolved thread starts collapsed.
  --   2. A review event whose threads are ALL resolved (and which
  --      has at least one thread) also starts collapsed -- the
  --      whole discussion is settled, the review header line is
  --      enough; the user can expand if they want to re-read it.
  -- Subsequent renders preserve the user's manual toggles.
  if not self._seeded_collapsed and data and data.events then
    for _, ev in ipairs(data.events) do
      if ev.kind == 'review' and ev.threads and #ev.threads > 0 then
        local all_resolved = true
        for _, t in ipairs(ev.threads) do
          if t.is_resolved then
            self._collapsed[t.id] = true
          else
            all_resolved = false
          end
        end
        if all_resolved then
          self._collapsed[ev.id] = true
        end
      end
    end
    self._seeded_collapsed = true
  end
  local conv = Render.conversation(data, conv_width(self._layout), nil, self._collapsed)
  set_lines(self._layout.conv_buf, conv.lines or {})

  -- Map 1-indexed event index -> 1-indexed conv buffer line, plus the
  -- box ranges (start..end) for cursor-position lookups when the user
  -- hits e/D on a comment block. The tree's Comments leaves carry the
  -- same event_index so scroll_to_event(idx) jumps the conv pane to
  -- the right block.
  self._event_rows  = {}
  self._event_boxes = conv.boxes or {}
  for i, box in ipairs(conv.boxes or {}) do
    self._event_rows[i] = box.start
  end
  -- Per-thread row ranges (1-indexed inclusive) keyed for the
  -- "thread under cursor" lookup used by R-resolve. Includes file
  -- header + diff snippet + comment cards + resolve marker, so the
  -- user can hit R from anywhere inside the thread block.
  self._thread_ranges = conv.thread_ranges or {}

  -- Per-row segment map: 1-indexed row -> sorted list of
  -- { start_col, end_col, url } entries. Includes:
  --   * reactions footer rows (one entry per emoji span and the picker)
  --   * each card's header row: chevron + @user + action buttons
  --   * thread file-header rows: chevron only (rest of row is whole-line)
  -- Powers h/l/<CR> navigation: h/l hop between segment start_cols
  -- on the row, <CR> dispatches the URL under (or nearest to) the
  -- cursor, j/k snap to the first segment when entering a row.
  --
  -- Built by filtering ALL link extmarks down to the in-pane custom
  -- schemes; whole-line GitHub permalink URLs and body-text URLs are
  -- NOT navigable here (they're still accessible via gx / double-click).
  self._segment_rows = {}
  for _, lk in ipairs(conv.links or {}) do
    if lk.url and (lk.url:match('^octopunk%-reaction://')
                or lk.url:match('^octopunk%-action://')
                or lk.url:match('^octopunk%-event%-header://')
                or lk.url:match('^octopunk%-fold%-recursive://')
                or lk.url:match('^octopunk%-fold://')
                or lk.url:match('^octopunk%-user%-hover://')
                or lk.url:match('^octopunk%-commit%-hover://')) then
      local row = lk.row + 1   -- 0-indexed link rows -> 1-indexed buffer rows
      local list = self._segment_rows[row] or {}
      table.insert(list, {
        start_col = lk.start_col,
        end_col   = lk.end_col,
        url       = lk.url,
      })
      self._segment_rows[row] = list
    end
  end
  for _, segs in pairs(self._segment_rows) do
    table.sort(segs, function(a, b) return a.start_col < b.start_col end)
  end

  -- Per-event highlights: header line gets EventHeader, the rest of the
  -- block gets EventBg. Inter-event separator (rail-only line) sits
  -- outside any range so the rail stays continuous without bg color
  -- bleeding between events.
  vim.api.nvim_buf_clear_namespace(self._layout.conv_buf, NS_EVENTS, 0, -1)

  -- The PR/issue header rows use the same EventHeader color as event
  -- header lines so the header reads as a "tab" matching the rest of
  -- the timeline.
  if conv.header_box then
    pcall(vim.api.nvim_buf_set_extmark, self._layout.conv_buf, NS_EVENTS,
      (conv.header_box.start or 1) - 1, 0, {
        end_row  = conv.header_box['end'],
        end_col  = 0,
        hl_group = 'OctopunkEventHeader',
        hl_eol   = true,
        -- Explicit priority so the per-line hl_ranges paint (300 below)
        -- beats it deterministically. Without this, Neovim's default
        -- priority leaves the layering version-dependent.
        priority = 200,
      })
  end

  if conv.hint_row then
    pcall(vim.api.nvim_buf_set_extmark, self._layout.conv_buf, NS_EVENTS,
      conv.hint_row - 1, 0, {
        end_row  = conv.hint_row,
        end_col  = 0,
        hl_group = 'OctopunkHint',
        hl_eol   = true,
      })
  end

  -- Per-line highlight ranges from the renderer (e.g. the PR header
  -- state pill — caps + body painted in per-state colors). Priority
  -- 300 so the pill body's bg deterministically wins against the
  -- header_box (200) and per-box header (200) paints — without this
  -- the pill body shows only its fg (the "OPEN" text) and the bg
  -- collapses into the header's PmenuSel-linked color.
  for _, r in ipairs(conv.hl_ranges or {}) do
    pcall(vim.api.nvim_buf_set_extmark, self._layout.conv_buf, NS_EVENTS,
      r.row, r.start_col, {
        end_row  = r.row,
        end_col  = r.end_col,
        hl_group = r.hl,
        priority = 300,
      })
  end
  -- Conversation-pane highlight stack, all priorities explicit so the
  -- layering is deterministic regardless of nvim_buf_set_extmark's
  -- per-version default priority:
  --   100  OctopunkEventBg envelope: H1 across review events with
  --        threads (review header + body + threads + inter-thread
  --        gaps). The leftmost rail stays this color across the whole
  --        review event.
  --   100  OctopunkEventBg per-box body: same color, redundant on
  --        rows already covered by the envelope, but it's the only
  --        H1 source for non-review events and for inner comment
  --        cards' bodies.
  --   150  OctopunkThreadBg: H2 sub-card overlay on each thread's
  --        rows, indented to body_indent_col so leftmost rail stays
  --        H1. Per-row extmarks (nvim_buf_set_extmark only honors
  --        start_col on the first line of a multi-line range).
  --   200  OctopunkEventHeader: header row of each box. Top-level
  --        events span col 0 (no parent rail); inner comment cards
  --        (kind = 'review_comment') start at body_indent_col so the
  --        parent rail stays H1.
  --   250  diff_lines (below): per-line snippet bg, content range
  --        only.
  local body_indent_col = conv.body_indent_col or 0

  -- H1 envelope first so per-box paints can sit on top with the same
  -- group at the same priority (no visible difference where they
  -- overlap; the envelope just fills the rows boxes don't cover).
  for _, env in ipairs(conv.event_envelopes or {}) do
    local s = (env.start or 1) - 1
    local e = env['end'] or env.start
    pcall(vim.api.nvim_buf_set_extmark, self._layout.conv_buf, NS_EVENTS,
      s, 0, {
        end_row  = e,
        end_col  = 0,
        hl_group = 'OctopunkEventBg',
        hl_eol   = true,
        priority = 100,
      })
  end

  for _, box in ipairs(conv.boxes or {}) do
    local header = (box.start or 1) - 1   -- 0-indexed
    local hdr_start_col = (box.kind == 'review_comment') and body_indent_col or 0
    vim.api.nvim_buf_set_extmark(self._layout.conv_buf, NS_EVENTS,
      header, hdr_start_col, {
        end_row  = header + 1,
        end_col  = 0,
        hl_group = 'OctopunkEventHeader',
        hl_eol   = true,
        priority = 200,
      })
    local body_end = box['end'] or box.start
    if body_end > header + 1 then
      vim.api.nvim_buf_set_extmark(self._layout.conv_buf, NS_EVENTS,
        header + 1, 0, {
          end_row  = body_end,
          end_col  = 0,
          hl_group = 'OctopunkEventBg',
          hl_eol   = true,
          priority = 100,
        })
    end
  end

  for _, t in ipairs(conv.thread_ranges or {}) do
    local s    = (t.start or 1) - 1
    local last = (t['end'] or t.start) - 1
    for row = s, last do
      pcall(vim.api.nvim_buf_set_extmark, self._layout.conv_buf, NS_EVENTS,
        row, body_indent_col, {
          end_row  = row + 1,
          end_col  = 0,
          hl_group = 'OctopunkThreadBg',
          hl_eol   = true,
          priority = 150,
        })
    end
    -- Thread file header row (`▾ path  line N  [RESOLVED ...]`) reads
    -- as the section title for the diff + comment chain below it, so
    -- paint it with Header hi at the same indent as inner comment
    -- headers. Priority above OctopunkThreadBg so the header bg wins.
    pcall(vim.api.nvim_buf_set_extmark, self._layout.conv_buf, NS_EVENTS,
      s, body_indent_col, {
        end_row  = s + 1,
        end_col  = 0,
        hl_group = 'OctopunkEventHeader',
        hl_eol   = true,
        priority = 200,
      })
  end

  -- Reactions row paints with the same EventHeader color as the card's
  -- top header so it reads as a closing "footer" bookend. Top-level
  -- events paint full-line; review_comment cards paint from
  -- body_indent_col so the parent's H1 envelope still owns the
  -- leftmost rail column.
  for _, f in ipairs(conv.footer_rows or {}) do
    local row = (f.row or 1) - 1
    local start_col = (f.kind == 'review_comment') and body_indent_col or 0
    pcall(vim.api.nvim_buf_set_extmark, self._layout.conv_buf, NS_EVENTS,
      row, start_col, {
        end_row  = row + 1,
        end_col  = 0,
        hl_group = 'OctopunkEventHeader',
        hl_eol   = true,
        priority = 200,
      })
  end

  -- Diff line highlighting inside review-thread snippets. Each entry
  -- carries (row, kind, start_col, end_col) — apply our subtle bg-only
  -- groups against the content range only (not the framing `│` columns)
  -- so the box border doesn't pick up the diff bg color. Highest
  -- priority in the conversation-pane stack (above H1 / H2 / header)
  -- so the diff bg wins over both the parent envelope and the
  -- thread-level overlay. Routed through OctopunkDiffAddLine /
  -- OctopunkDiffDelLine rather than DiffAdd / DiffDelete directly so
  -- the colorscheme's loud diff fg colors don't make the code text
  -- unreadable in the conversation pane.
  for _, d in ipairs(conv.diff_lines or {}) do
    local hl
    if     d.kind == 'add' then hl = 'OctopunkDiffAddLine'
    elseif d.kind == 'del' then hl = 'OctopunkDiffDelLine'
    end
    if hl then
      pcall(vim.api.nvim_buf_set_extmark, self._layout.conv_buf, NS_EVENTS,
        d.row, d.start_col, {
          end_row  = d.row,
          end_col  = d.end_col,
          hl_group = hl,
          priority = 250,
        })
    end
  end

  -- Clickable links via OSC 8 (shift-click in supporting TUIs; `gx` /
  -- double-click in Neovim). Two flavors emitted by render: whole-line
  -- (event headers) and ranged (substituted GitHub URLs in body text).
  for _, link in ipairs(conv.links or {}) do
    local opts
    if link.whole_line then
      opts = { end_row = link.row + 1, end_col = 0, url = link.url }
      pcall(vim.api.nvim_buf_set_extmark, self._layout.conv_buf, NS_EVENTS,
        link.row, 0, opts)
    else
      opts = { end_row = link.row, end_col = link.end_col, url = link.url }
      pcall(vim.api.nvim_buf_set_extmark, self._layout.conv_buf, NS_EVENTS,
        link.row, link.start_col, opts)
    end
  end

  -- Vim folds are intentionally NOT used here. Collapse / expand is
  -- driven by the renderer + the View's `_collapsed` set: a
  -- collapsed item renders as a single header row, an expanded item
  -- renders its full content. This avoids vim's range-based fold
  -- semantics (which kept the user's `zc` and `zo` from operating
  -- on the right level of nesting). Toggle paths:
  --   * chevron click / <CR> on chevron -> octopunk-fold://<id>
  --     (non-recursive) or octopunk-fold-recursive://<id>
  --     (recursive: also force-expands children when expanding)
  --   * <Tab> -> _toggle_collapsed for the item under cursor
  --   * zo / zc -> custom keymaps (see open()) that look up the
  --     item under cursor and toggle
  pcall(vim.api.nvim_set_option_value, 'foldenable', false,
    { scope = 'local', win = self._layout.conv_win })
end

function View:ref()  return self._ref  end
function View:data() return self._data end
function View:mode() return self._mode end

-- ----- Assignee / Label / Reviewer actions -------------------------
--
-- Each action opens an action_pickers window populated with the
-- relevant universe (REST `/assignees` / `/labels` / GraphQL
-- assignableUsers). `add` excludes already-applied items so the
-- user only sees what they can ADD; `remove` shows only what's
-- currently applied. On submit, the corresponding mutation runs
-- and the View refreshes (the existing winsaveview-preserving
-- refresh keeps cursor/folds where the user left them).

local ActionPickers = require('octopunk.view.action_pickers')

local function set_lookup(items, key)
  local set = {}
  for _, it in ipairs(items or {}) do
    local k = key(it); if k then set[k] = true end
  end
  return set
end

function View:assignees_add()
  if not (self._data and self._data.id) then
    self._app:log():warn('octopunk: data not loaded yet'); return
  end
  Sources.fetch_assignable_users(self._ref.org, self._ref.repo, function(users, err)
    if err then self._app:log():error('fetch assignees: %s', err); return end
    local current = set_lookup(self._data.assignees or {}, function(a) return a end)
    local pickable = {}
    for _, u in ipairs(users) do
      if not current[u.login] then table.insert(pickable, u) end
    end
    ActionPickers.open({
      title      = 'add assignee',
      candidates = pickable,
      render     = function(u) return '@' .. u.login end,
      key        = function(u) return u.login end,
      on_pick    = function(u)
        Sources.add_assignees(self._data.id, { u.node_id }, function(_, e)
          if e then self._app:log():error('add assignee: %s', e); return end
          self._app:log():info('octopunk: assigned @%s', u.login)
          self:refresh()
        end)
      end,
    })
  end)
end

function View:assignees_remove()
  if not (self._data and self._data.id) then
    self._app:log():warn('octopunk: data not loaded yet'); return
  end
  if #(self._data.assignees or {}) == 0 then
    self._app:log():info('octopunk: no assignees to remove'); return
  end
  -- We need node_ids to call the GraphQL mutation, but data.assignees
  -- only carries logins. Fetch the assignable universe and join by
  -- login to recover node_ids. Same call cost as `add`.
  Sources.fetch_assignable_users(self._ref.org, self._ref.repo, function(users, err)
    if err then self._app:log():error('fetch assignees: %s', err); return end
    local by_login = {}
    for _, u in ipairs(users) do by_login[u.login] = u end
    local pickable = {}
    for _, login in ipairs(self._data.assignees or {}) do
      local u = by_login[login]
      if u then table.insert(pickable, u) end
    end
    ActionPickers.open({
      title      = 'remove assignee',
      candidates = pickable,
      render     = function(u) return '@' .. u.login end,
      key        = function(u) return u.login end,
      on_pick    = function(u)
        Sources.remove_assignees(self._data.id, { u.node_id }, function(_, e)
          if e then self._app:log():error('remove assignee: %s', e); return end
          self._app:log():info('octopunk: unassigned @%s', u.login)
          self:refresh()
        end)
      end,
    })
  end)
end

function View:labels_add()
  if not (self._data and self._data.id) then
    self._app:log():warn('octopunk: data not loaded yet'); return
  end
  Sources.fetch_labels(self._ref.org, self._ref.repo, function(labels, err)
    if err then self._app:log():error('fetch labels: %s', err); return end
    local current = set_lookup(self._data.labels or {}, function(l) return l.name end)
    local pickable = {}
    for _, l in ipairs(labels) do
      if not current[l.name] then table.insert(pickable, l) end
    end
    ActionPickers.open({
      title      = 'add label',
      candidates = pickable,
      render     = function(l) return l.name end,
      key        = function(l) return l.name end,
      on_pick    = function(l)
        Sources.add_labels(self._data.id, { l.node_id }, function(_, e)
          if e then self._app:log():error('add label: %s', e); return end
          self._app:log():info("octopunk: labeled '%s'", l.name)
          self:refresh()
        end)
      end,
    })
  end)
end

function View:labels_remove()
  if not (self._data and self._data.id) then
    self._app:log():warn('octopunk: data not loaded yet'); return
  end
  if #(self._data.labels or {}) == 0 then
    self._app:log():info('octopunk: no labels to remove'); return
  end
  Sources.fetch_labels(self._ref.org, self._ref.repo, function(labels, err)
    if err then self._app:log():error('fetch labels: %s', err); return end
    local by_name = {}
    for _, l in ipairs(labels) do by_name[l.name] = l end
    local pickable = {}
    for _, applied in ipairs(self._data.labels or {}) do
      local l = by_name[applied.name]
      if l then table.insert(pickable, l) end
    end
    ActionPickers.open({
      title      = 'remove label',
      candidates = pickable,
      render     = function(l) return l.name end,
      key        = function(l) return l.name end,
      on_pick    = function(l)
        Sources.remove_labels(self._data.id, { l.node_id }, function(_, e)
          if e then self._app:log():error('remove label: %s', e); return end
          self._app:log():info("octopunk: removed label '%s'", l.name)
          self:refresh()
        end)
      end,
    })
  end)
end

function View:reviewers_add()
  if not (self._data and self._data.id) then
    self._app:log():warn('octopunk: data not loaded yet'); return
  end
  if self._data.kind ~= 'pr' then
    self._app:log():warn('octopunk: reviewers only apply to PRs'); return
  end
  Sources.fetch_reviewable_users(self._ref.org, self._ref.repo, function(users, err)
    if err then self._app:log():error('fetch reviewers: %s', err); return end
    -- Exclude already-pending reviewers AND users who've already
    -- submitted a review (re-requesting them is allowed but rarely
    -- the intent — they'll show up under data.reviewers as REQUESTED
    -- if the user does want to re-request, after explicitly removing
    -- them from the pending set). Excluding already-pending alone
    -- avoids accidentally double-requesting.
    local pending = set_lookup(self._data.requested_reviewers or {},
      function(login) return login end)
    local pickable = {}
    for _, u in ipairs(users) do
      if not pending[u.login] then table.insert(pickable, u) end
    end
    ActionPickers.open({
      title      = 'request reviewer',
      candidates = pickable,
      render     = function(u) return '@' .. u.login end,
      key        = function(u) return u.login end,
      on_pick    = function(u)
        Sources.request_reviewers(self._data.id, { u.node_id }, function(_, e)
          if e then self._app:log():error('request reviewer: %s', e); return end
          self._app:log():info('octopunk: requested review from @%s', u.login)
          self:refresh()
        end)
      end,
    })
  end)
end

function View:reviewers_remove()
  if not (self._data and self._data.id) then
    self._app:log():warn('octopunk: data not loaded yet'); return
  end
  if self._data.kind ~= 'pr' then
    self._app:log():warn('octopunk: reviewers only apply to PRs'); return
  end
  if #(self._data.requested_reviewers or {}) == 0 then
    self._app:log():info('octopunk: no pending reviewer requests to remove'); return
  end
  -- requested_reviewers carries logins only; the REST DELETE endpoint
  -- takes logins directly, so no node-id lookup needed here.
  local pickable = {}
  for _, login in ipairs(self._data.requested_reviewers or {}) do
    table.insert(pickable, { login = login })
  end
  ActionPickers.open({
    title      = 'remove reviewer request',
    candidates = pickable,
    render     = function(u) return '@' .. u.login end,
    key        = function(u) return u.login end,
    on_pick    = function(u)
      Sources.remove_requested_reviewer(self._ref.org, self._ref.repo,
        self._ref.number, u.login, function(_, e)
          if e then self._app:log():error('remove reviewer: %s', e); return end
          self._app:log():info('octopunk: removed review request from @%s', u.login)
          self:refresh()
        end)
    end,
  })
end

-- ----- Review-mode wiring ------------------------------------------

-- `r` keymap: enter the review session (clone-or-verify, gh pr checkout)
-- and flip the tab into review mode. If a session is already active for
-- this PR, just flip the mode without re-running the gh commands.
-- Method name stays `checkout` because that's what it does mechanically;
-- the user-facing label is "review" (mnemonic for the keymap and hint).
function View:checkout()
  if self._data and self._data.kind ~= 'pr' then
    self._app:log():warn('octopunk: review only applies to PRs')
    return
  end
  local active = Review.active()
  if active
      and active.ref.org    == self._ref.org
      and active.ref.repo   == self._ref.repo
      and active.ref.number == self._ref.number then
    -- Already in session for this PR — just flip the view.
    self:enter_review_mode()
    return
  end

  -- Need to enter a session. Review.enter reads octopunk_view_ref off
  -- the current buffer; ensure focus is on a view buffer first.
  local cur = vim.api.nvim_get_current_buf()
  if cur ~= self._layout.tree_buf and cur ~= self._layout.conv_buf then
    pcall(vim.api.nvim_set_current_win, self._layout.conv_win)
  end
  -- Async: spinner runs inside Review.enter; we flip the view only on
  -- success. The user can keep using the editor while clone/checkout runs.
  Review.enter(self._app, function(ok)
    if not ok or not self:is_valid() then return end
    self:enter_review_mode()
  end)
end

function View:toggle_mode()
  if not Review.is_active() then
    self._app:log():info('octopunk: no review session; press `c` to check out the PR')
    return
  end
  if self._mode == 'timeline' then
    self:enter_review_mode()
  else
    self:exit_review_mode()
  end
end

-- `on_ready` (optional) fires once meta has been fetched AND the
-- post-refresh render is committed. Used by the timeline-side "go to
-- diff" flow to chain navigation onto a single async sequence: if it
-- kicked off its own Review.refresh in parallel, the refresh races
-- with the one started here and one of them re-renders the right pane
-- AFTER the navigation already opened the file diff, blowing away the
-- cursor placement.
-- Tint the statusline of every window in this view's tab so the user
-- sees at a glance that they're operating on a checked-out branch.
-- Uses `winhighlight` (window-local override) so other tabs / windows
-- keep their normal statusline. Diff windows and thread popups
-- created later -- via Diff:open / ThreadPane:open -- pick the tint
-- up via WinNew + a per-tab guard inside the autocmd installed here.
function View:_apply_review_statusline()
  if not self:is_valid() then return end
  local tab = self._layout.tabid
  for _, win in ipairs(vim.api.nvim_tabpage_list_wins(tab)) do
    pcall(vim.api.nvim_set_option_value, 'winhighlight',
      'StatusLine:OctopunkReviewStatusLine,StatusLineNC:OctopunkReviewStatusLineNC',
      { scope = 'local', win = win })
  end
  -- Catch later-created windows in this tab (Diff vsplit, thread
  -- pane, etc.). Stored on the View so we can clear it on exit.
  if self._review_statusline_au then return end
  self._review_statusline_au = vim.api.nvim_create_autocmd('WinNew', {
    callback = function()
      if not self:is_valid() then return end
      local cur_tab = vim.api.nvim_get_current_tabpage()
      if cur_tab ~= self._layout.tabid then return end
      if self._mode ~= 'review' then return end
      local win = vim.api.nvim_get_current_win()
      pcall(vim.api.nvim_set_option_value, 'winhighlight',
        'StatusLine:OctopunkReviewStatusLine,StatusLineNC:OctopunkReviewStatusLineNC',
        { scope = 'local', win = win })
    end,
  })
end

-- Reverse `_apply_review_statusline`: clear the override on every
-- window in the tab and remove the WinNew autocmd. Called from
-- exit_review_mode after the diff is torn down.
function View:_clear_review_statusline()
  if not self:is_valid() then
    -- The tab may already be gone (e.g. cleanup from BufWipeout).
    -- Still drop the autocmd so it doesn't keep firing.
    if self._review_statusline_au then
      pcall(vim.api.nvim_del_autocmd, self._review_statusline_au)
      self._review_statusline_au = nil
    end
    return
  end
  local tab = self._layout.tabid
  for _, win in ipairs(vim.api.nvim_tabpage_list_wins(tab)) do
    pcall(vim.api.nvim_set_option_value, 'winhighlight', '',
      { scope = 'local', win = win })
  end
  if self._review_statusline_au then
    pcall(vim.api.nvim_del_autocmd, self._review_statusline_au)
    self._review_statusline_au = nil
  end
end

function View:enter_review_mode(on_ready)
  on_ready = on_ready or function() end
  if self._mode == 'review' then
    self._app:log():info('octopunk: already in review mode')
    -- Already in review mode: meta may or may not be loaded. Drive the
    -- callback off the SAME refresh path so callers can rely on the
    -- contract "on_ready fires when meta is usable."
    Review.refresh(function(_, err)
      if err then
        self._app:log():warn('octopunk: review fetch failed: %s', err)
        return
      end
      if not self:is_valid() then return end
      on_ready()
    end)
    return
  end
  self._app:log():info('octopunk: flipping to review mode')

  -- Save timeline scroll positions for restore on flip-back.
  if vim.api.nvim_win_is_valid(self._layout.conv_win) then
    self._review.saved_conv_view = vim.api.nvim_win_call(self._layout.conv_win,
      function() return vim.fn.winsaveview() end)
  end
  if vim.api.nvim_win_is_valid(self._layout.tree_win) then
    self._review.saved_tree_view = vim.api.nvim_win_call(self._layout.tree_win,
      function() return vim.fn.winsaveview() end)
  end

  self._mode = 'review'
  self:_render_review()
  self:_apply_review_statusline()
  -- Press `?` for keybindings.

  -- Kick off review-meta fetch; tree and any open file refresh on completion.
  Review.refresh(function(active, err)
    if err then
      self._app:log():warn('octopunk: review fetch failed: %s', err)
      return
    end
    if not active then return end
    if not self:is_valid() then return end
    self._app:log():info('octopunk: review meta loaded (%d commits, %d threads)',
      #(active.meta.commits or {}), #(active.meta.threads or {}))
    -- One-time hint when reviewing a non-OPEN PR. Merged/closed PRs are
    -- fully reviewable (the API still accepts comments and edits).
    if self._data and self._data.state and self._data.state ~= 'open' then
      self._app:log():info('octopunk: PR is %s — review is historical (comments still post)',
        self._data.state:upper())
    end
    self:_render_review()    -- now with real commits / files / threads
    if self._review.diff and self._review.selected_file then
      self:_apply_threads_to_diff()
    end
    on_ready()
  end)
end

function View:exit_review_mode()
  if self._mode ~= 'review' then return end
  -- Order matters here:
  --   1. Hide the thread pane (restores its target window's previous
  --      buffer; without this Diff:close would target a window
  --      holding thread_buf).
  --   2. Swap conv_buf back into conv_win (which is also Diff's
  --      base_win). This must come BEFORE diff:close because step 3
  --      wipes base_buf — and `nvim_buf_delete` on a buffer that's
  --      still the displayed buffer of a window can close the window
  --      itself. With conv_buf now in conv_win, base_buf is hidden
  --      and can be wiped cleanly.
  --   3. Close the diff: closes head_win, runs diffoff on base_win,
  --      wipes the (now-hidden) diff buffers.
  self:_close_thread_if_open()
  if vim.api.nvim_win_is_valid(self._layout.conv_win) then
    pcall(vim.api.nvim_set_option_value, 'winfixbuf', false,
      { scope = 'local', win = self._layout.conv_win })
    pcall(vim.api.nvim_win_set_buf, self._layout.conv_win, self._layout.conv_buf)
    pcall(vim.api.nvim_set_option_value, 'winfixbuf', true,
      { scope = 'local', win = self._layout.conv_win })
    if self._review.saved_conv_view then
      pcall(vim.api.nvim_win_call, self._layout.conv_win, function()
        vim.fn.winrestview(self._review.saved_conv_view)
      end)
    end
  end
  if self._review.diff then
    self._review.diff:close()
    self._review.diff = nil
  end
  self._mode = 'timeline'
  self:_clear_review_statusline()
  -- Repaint the timeline tree.
  if self._data then self:_render(self._data) else self:_render(nil) end
  if self._review.saved_tree_view and vim.api.nvim_win_is_valid(self._layout.tree_win) then
    pcall(vim.api.nvim_win_call, self._layout.tree_win, function()
      vim.fn.winrestview(self._review.saved_tree_view)
    end)
  end
end

-- Build review tree contents and paint the right pane as the "review
-- home" placeholder. When a file is already selected from a previous
-- flip, re-open it via the Diff component.
function View:_render_review()
  local active = Review.active()
  local meta   = active and active.meta or nil
  local commits = (meta and meta.commits) or {}
  local threads = (meta and meta.threads) or {}

  -- Files: numstat from the local diff (post-checkout). When viewing a
  -- specific commit, narrow to that commit's files. Otherwise diff
  -- from the merge-base — base_sha is the target branch's *current*
  -- tip, which on a merged or stale PR includes every commit landed
  -- on main since the PR forked.
  local base_sha = Review.effective_base_sha()
  local head_sha = meta and meta.head_sha
  local files
  if self._review.selected_sha then
    files = Git.commit_numstat(self._review.selected_sha)
  elseif base_sha and head_sha then
    files = Git.numstat(base_sha, head_sha)
  else
    files = {}
  end

  local thread_counts = ReviewTree.count_threads(threads)

  local nodes = ReviewTree.build({
    commits        = commits,
    files          = files,
    selected_sha   = self._review.selected_sha,
    thread_counts  = thread_counts,
  })
  self._tree:set_nodes(nodes)

  -- Right pane: re-open the previously focused file if any; otherwise
  -- pick the first file in the current view so the user lands on
  -- something useful instead of a blank placeholder. Selection is
  -- sticky after that — the placeholder only shows when there are
  -- genuinely no files (empty PR / fetch failure).
  if self._review.selected_file then
    self:open_file_diff(self._review.selected_file)
  elseif #files > 0 then
    self:open_file_diff(files[1].path)
  else
    self:_paint_review_home()
  end
end

function View:_paint_review_home()
  if not vim.api.nvim_win_is_valid(self._layout.conv_win) then return end
  -- Reuse conv_buf as the review-home placeholder (we control it; the
  -- timeline content gets reapplied on exit_review_mode via _render).
  pcall(vim.api.nvim_win_set_buf, self._layout.conv_win, self._layout.conv_buf)
  set_lines(self._layout.conv_buf, {
    '',
    '  Review mode',
    '',
    '  Select a file from the tree to view its diff.',
    '  Press T to flip back to the timeline.',
    '',
  })
end

function View:_handle_review_select(node)
  if not node or not node.data then return end
  local d = node.data
  -- Any tree action that mutates diff state must first dismiss the
  -- thread pane: it has one of the diff windows captured (showing
  -- thread_buf instead of base_buf/head_buf), and any subsequent
  -- diff op would target the hidden underlying buffer rather than
  -- what's actually on screen — leaving the thread stuck in place.
  self:_close_thread_if_open()

  if d.kind == 'commit' then
    -- Toggle: clicking the already-selected commit returns to all-commits view.
    if self._review.selected_sha == d.sha then
      Review.return_to_head()
      self._review.selected_sha = nil
    else
      local ok, err = Review.checkout_commit(d.sha)
      if not ok then
        self._app:log():error('octopunk: checkout %s failed: %s', d.sha:sub(1, 7), err or '?')
        return
      end
      self._review.selected_sha = d.sha
    end
    -- Re-render: file list narrows / widens, commit markers update.
    self:_render_review()
  elseif d.kind == 'file' then
    self:open_file_diff(d.path)
  end
end

-- Tear down the thread pane if it's currently swapped into a diff
-- window. Returns the diff windows to their normal base/head state
-- so subsequent diff operations can target them directly.
function View:_close_thread_if_open()
  local pane = self._review.thread_pane
  if pane and pane:is_open() then
    pane:hide()
  end
  self._review.active_thread_anchor = nil
end

function View:open_file_diff(path)
  local active = Review.active()
  local meta   = active and active.meta or nil
  if not meta then
    self._app:log():warn('octopunk: review meta not loaded yet')
    return
  end
  self._review.selected_file = path

  -- Resolve base/head shas for the current view. Per-commit view uses
  -- (sha^, sha); all-commits uses (merge-base(base, head), head).
  local base_sha, head_sha
  if self._review.selected_sha then
    base_sha = self._review.selected_sha .. '^'
    head_sha = self._review.selected_sha
  else
    base_sha = Review.effective_base_sha()
    head_sha = meta.head_sha
  end

  local base_content = Git.read_blob(base_sha, path) or ''
  local head_content = Git.read_blob(head_sha, path) or ''

  if not self._review.diff then
    self._review.diff = Diff.new({
      app             = self._app,
      host_win        = self._layout.conv_win,
      on_thread       = function(thread_id) self:_open_thread(thread_id) end,
      on_add_comment  = function(loc) self:_add_review_comment(loc) end,
      on_toggle_mode  = function() self:toggle_mode() end,
      on_help         = function() self:show_help() end,
    })
  end
  self._review.diff:open(path, base_content, head_content)
  self:_apply_threads_to_diff()
end

function View:_apply_threads_to_diff()
  if not self._review.diff or not self._review.selected_file then return end
  local active = Review.active()
  local meta   = active and active.meta or nil
  if not meta then return end

  local base_sha, head_sha
  if self._review.selected_sha then
    base_sha = self._review.selected_sha .. '^'
    head_sha = self._review.selected_sha
  else
    base_sha = Review.effective_base_sha()
    head_sha = meta.head_sha
  end
  self._review.diff:set_threads(meta.threads or {},
    Review.viewing_sha(), base_sha, head_sha)
end

-- Bridge from `add_comment()` when the cursor is on a diff buffer in
-- review mode. Determines side + line from the current cursor position
-- and delegates to _add_review_comment.
function View:_add_review_comment_from_diff()
  local base_buf, head_buf = self._review.diff:buffers()
  local curbuf = vim.api.nvim_get_current_buf()
  local side = (curbuf == base_buf) and 'LEFT' or 'RIGHT'
  local lnum = vim.api.nvim_win_get_cursor(0)[1]
  self:_add_review_comment({
    path       = self._review.selected_file,
    side       = side,
    line       = lnum,
    start_line = nil,
  })
end

-- Compose + post a new review comment at the given location. If a
-- pending review exists, attach the new thread to it (PENDING state);
-- otherwise GitHub will treat it as a single-comment review which we
-- explicitly submit as COMMENT.
function View:_add_review_comment(loc)
  local active = Review.active()
  local meta   = active and active.meta or nil
  if not meta then
    self._app:log():warn('octopunk: review meta not loaded yet')
    return
  end
  local viewer = self._app:user_login() or '?'
  local where  = string.format('%s:%d', loc.path,
    loc.start_line and loc.start_line or loc.line)
  Editor.open({
    header = string.format('@%s  ·  comment on %s', viewer, where),
    body   = '',
    ctx    = { org = self._ref.org, repo = self._ref.repo },
    start_insert = true,
    on_submit = function(text)
      if text == '' then
        self._app:log():info('octopunk: empty comment, skipping')
        return
      end
      local args = {
        prId      = meta.pr_id,
        reviewId  = meta.pending and meta.pending.id or nil,
        body      = text,
        path      = loc.path,
        line      = loc.line,
        startLine = loc.start_line,
        side      = loc.side,
        startSide = loc.start_line and loc.side or nil,
      }
      ReviewSrc.add_thread(args, function(_, err)
        if err then
          self._app:log():error('octopunk: add comment failed: %s', err)
          return
        end
        self._app:log():info('octopunk: comment added')
        Review.refresh(function() self:_apply_threads_to_diff() end)
      end)
    end,
  })
end

-- Open a thread (or list of threads on the same diff line). `ids` may
-- be a single id or a list; multiple ids surface as a cycleable
-- sequence in the pane.
function View:_open_thread(ids, anchor)
  local active = Review.active()
  local meta   = active and active.meta or nil
  if not meta or not self._review.diff then return end

  if type(ids) ~= 'table' then ids = { ids } end
  local threads = {}
  for _, id in ipairs(ids) do
    for _, t in ipairs(meta.threads or {}) do
      if t.id == id then table.insert(threads, t); break end
    end
  end
  if #threads == 0 then return end

  -- Lazy-construct the thread pane so the wire-up cost is zero on
  -- threadless reviews.
  if not self._review.thread_pane then
    self._review.thread_pane = ThreadPane.new({
      app                = self._app,
      on_close           = function() end,
      on_reply           = function(t, c, intent) self:_reply_thread(t, c, intent) end,
      on_edit            = function(c) self:_edit_thread_comment(c) end,
      on_delete          = function(c) self:_delete_thread_comment(c) end,
      on_toggle_mode     = function() self:toggle_mode() end,
      on_toggle_resolve  = function(t) self:_toggle_resolve_thread(t) end,
      on_reaction_url    = function(url) self:_handle_reaction_url(url) end,
    })
  end
  -- Layout is config-driven. The Diff component owns window setup
  -- for each mode; ThreadPane just paints into the window it gets back.
  local cfg = (self._app:config() and self._app:config().review) or {}
  local mode = cfg.thread_layout or 'split-middle'
  self._review.thread_pane:show(
    self._review.diff, threads, 1,
    { org = self._ref.org, repo = self._ref.repo },
    mode, anchor,
    { thread_split_height = cfg.thread_split_height })
  -- Remember the line we anchored at; mutation refreshes use it to
  -- re-collect the (possibly mutated) thread list at that same line.
  self._review.active_thread_anchor = anchor
end

function View:_refresh_thread_pane_after_change()
  Review.refresh(function(active)
    if not active or not self:is_valid() then return end
    self:_apply_threads_to_diff()
    local pane = self._review.thread_pane
    if not pane or not pane:is_open() then return end
    -- Re-collect the thread list at the same diff line from the
    -- (now-refreshed) anchor results. The pane keeps the user on the
    -- same thread by id when it can, falls back to the first thread
    -- otherwise.
    local anchored = self._review.diff and self._review.diff:anchored() or {}
    local anchor = self._review.active_thread_anchor or {}
    local threads = {}
    for _, a in ipairs(anchored) do
      if a.line == anchor.line and a.side == anchor.side then
        for _, t in ipairs(active.meta.threads or {}) do
          if t.id == a.thread_id then table.insert(threads, t); break end
        end
      end
    end
    pane:refresh(threads)
  end)
end

-- Reply to a thread. `intent` is 'plain' (a) for an empty body or
-- 'quote' (r) which seeds `>`-quoted lines from the comment under the
-- cursor (or falls back to the last comment in the thread).
function View:_reply_thread(thread, comment, intent)
  local viewer = self._app:user_login() or '?'
  local seeded = ''
  local quoted_who
  if intent == 'quote' then
    local target = comment
    if not target and thread.comments and #thread.comments > 0 then
      target = thread.comments[#thread.comments]
    end
    if target and target.body and target.body ~= '' then
      local quoted = {}
      for _, line in ipairs(vim.split(target.body, '\n', { plain = true })) do
        table.insert(quoted, '> ' .. line)
      end
      seeded = table.concat(quoted, '\n') .. '\n\n'
      quoted_who = target.author
    end
  end
  local header
  if quoted_who then
    header = string.format('@%s  ·  replying to @%s on %s',
      viewer, quoted_who, thread.path or '?')
  else
    header = string.format('@%s  ·  reply on %s', viewer, thread.path or '?')
  end
  Editor.open({
    header        = header,
    body          = seeded,
    ctx           = { org = self._ref.org, repo = self._ref.repo },
    cursor_at_end = (seeded ~= ''),
    start_insert  = true,
    on_submit     = function(text)
      if text == '' or text:gsub('^[%s>]+', '') == '' then return end
      ReviewSrc.reply(thread.id, text, function(_, err)
        if err then self._app:log():error('reply failed: %s', err); return end
        self:_refresh_thread_pane_after_change()
      end)
    end,
  })
end

function View:_edit_thread_comment(c)
  if not c.can_update then
    vim.notify('octopunk: you cannot edit this comment', vim.log.levels.WARN)
    return
  end
  Editor.open({
    header = string.format('@%s  ·  editing comment', c.author or '?'),
    body   = c.body or '',
    ctx    = { org = self._ref.org, repo = self._ref.repo },
    on_submit = function(text)
      ReviewSrc.update_comment(c.id, text, function(_, err)
        if err then self._app:log():error('update failed: %s', err); return end
        self:_refresh_thread_pane_after_change()
      end)
    end,
  })
end

function View:_delete_thread_comment(c)
  if not c.can_delete then
    vim.notify('octopunk: you cannot delete this comment', vim.log.levels.WARN)
    return
  end
  if vim.fn.confirm('Delete this comment?', '&Yes\n&No', 2) ~= 1 then return end
  ReviewSrc.delete_comment(c.id, function(_, err)
    if err then self._app:log():error('delete failed: %s', err); return end
    self:_refresh_thread_pane_after_change()
  end)
end

function View:_toggle_resolve_thread(thread)
  if not thread or not thread.id then return end
  local fn = thread.is_resolved and ReviewSrc.unresolve_thread or ReviewSrc.resolve_thread
  fn(thread.id, function(_, err)
    if err then self._app:log():error('octopunk: toggle resolve failed: %s', err); return end
    self:_refresh_thread_pane_after_change()
  end)
end

-- Review-session lifecycle: pending review on GitHub. While a pending
-- Help popup showing keybindings for the current mode and buffer
-- context. Triggered by `?` in normal mode.
function View:show_help()
  local lines = {}
  local function hdr(s) table.insert(lines, '  ' .. s) end
  local function key(k, desc)
    table.insert(lines, string.format('  %-7s %s', k, desc))
  end
  local function sep() table.insert(lines, '') end

  if self._mode == 'review' then
    local curbuf = vim.api.nvim_get_current_buf()
    local on_diff = false
    if self._review.diff and self._review.diff:is_open() then
      local base_buf, head_buf = self._review.diff:buffers()
      on_diff = (curbuf == base_buf or curbuf == head_buf)
    end
    if on_diff then
      hdr('Review (diff)')
      hdr('─────────────')
      key('a',      'add comment on line / visual range')
      key('⏎',       'open thread at cursor')
      key('T',      'toggle to timeline')
      sep()
      key('?',      'show this help')
    else
      hdr('Review (tree)')
      hdr('──────────────')
      key('T',      'toggle to timeline')
      key('⏎',       'select file or commit')
      sep()
      key('?',      'show this help')
    end
  else
    hdr('Timeline')
    hdr('────────')
    key('r',      'enter review (checkout PR)')
    key('T',      'toggle review mode')
    sep()
    key('a',      'add comment')
    key('q',      'quote-reply')
    key('e',      'edit comment under cursor')
    key('D',      'delete comment under cursor')
    key('R',      'refresh  /  resolve thread')
    sep()
    key('⏎ / ↹',  'toggle fold')
    sep()
    key('gx',     'open URL under cursor')
    key('gd',     'navigate to review thread')
    key('gR',     'go to PR details')
    sep()
    key('[ / ]',  'jump between event boxes')
    key('h / l',  'jump column segments')
    sep()
    key('?',      'show this help')
  end

  -- Dimiss any existing help popup.
  if self._help_win and vim.api.nvim_win_is_valid(self._help_win) then
    pcall(vim.api.nvim_win_close, self._help_win, true)
    self._help_win = nil
  end

  local width = 0
  for _, l in ipairs(lines) do
    if #l > width then width = #l end
  end
  width = math.max(42, width + 2)

  local buf = vim.api.nvim_create_buf(false, true)
  pcall(vim.api.nvim_buf_set_var, buf, 'octopunk', true)
  vim.bo[buf].bufhidden  = 'wipe'
  vim.bo[buf].modifiable = true
  vim.api.nvim_buf_set_lines(buf, 0, -1, false, lines)
  vim.bo[buf].modifiable = false

  local win = vim.api.nvim_open_win(buf, true, {
    relative  = 'cursor',
    row       = 1,
    col       = 0,
    width     = width,
    height    = #lines,
    style     = 'minimal',
    border    = 'rounded',
    zindex    = 100,
    title     = ' Octopunk ',
    title_pos = 'left',
    noautocmd = true,
  })
  pcall(vim.api.nvim_set_option_value, 'winhighlight',
    'Normal:NormalFloat', { scope = 'local', win = win })

  -- Dismiss on q, <Esc>, or when leaving the window.
  for _, key in ipairs({ 'q', '<Esc>' }) do
    vim.keymap.set('n', key, function()
      if self._help_win and vim.api.nvim_win_is_valid(self._help_win) then
        pcall(vim.api.nvim_win_close, self._help_win, true)
        self._help_win = nil
      end
    end, { buffer = buf, silent = true, nowait = true })
  end
  vim.api.nvim_create_autocmd('BufLeave', {
    buffer = buf,
    once   = true,
    callback = function()
      if self._help_win and vim.api.nvim_win_is_valid(self._help_win) then
        pcall(vim.api.nvim_win_close, self._help_win, true)
        self._help_win = nil
      end
    end,
  })

  self._help_win = win
end

-- Open the thread pane for review threads anchored at the current
-- cursor position on the diff. Equivalent to <CR> on a diff buffer.
-- Only meaningful in review mode with a file diff open.
function View:thread_open()
  if self._mode ~= 'review' then
    self._app:log():info('octopunk: thread-open only works in review mode')
    return
  end
  if not self._review.diff then
    self._app:log():info('octopunk: no file diff open; select a file from the tree first')
    return
  end
  self._review.diff:open_thread_at_cursor()
end

-- Review-session lifecycle: pending review on GitHub. While a pending
-- review exists, addThread mutations attach to it; without one, a new
-- thread becomes a single-comment review submitted as COMMENT.
function View:review_start()
  local active = Review.active()
  local meta   = active and active.meta or nil
  if not meta then
    self._app:log():warn('octopunk: review meta not loaded yet')
    return
  end
  if meta.pending then
    self._app:log():info('octopunk: a pending review already exists')
    return
  end
  ReviewSrc.add_review(meta.pr_id, function(_, err)
    if err then
      self._app:log():error('octopunk: review-start failed: %s', err)
      return
    end
    self._app:log():info('octopunk: review session started')
    Review.refresh(function() self:_render_review() end)
  end)
end

function View:review_submit()
  local active = Review.active()
  local meta   = active and active.meta or nil
  if not meta or not meta.pending then
    self._app:log():warn('octopunk: no pending review to submit')
    return
  end
  -- Verdict prompt. confirm() returns 1..n for each &-anchored choice;
  -- 0 means user dismissed.
  local choice = vim.fn.confirm('Submit review as:',
    '&Approve\n&Request Changes\n&Comment', 3)
  local event_map = { [1] = 'APPROVE', [2] = 'REQUEST_CHANGES', [3] = 'COMMENT' }
  local event = event_map[choice]
  if not event then return end

  -- Body via the editor float so the user can compose a multi-line summary.
  Editor.open({
    header = string.format('%s  ·  review summary', event),
    body   = meta.pending.body or '',
    ctx    = { org = self._ref.org, repo = self._ref.repo },
    start_insert = true,
    on_submit = function(text)
      ReviewSrc.submit_review(meta.pending.id, event, text or '', function(_, err)
        if err then
          self._app:log():error('octopunk: submit failed: %s', err)
          return
        end
        self._app:log():info('octopunk: review submitted (%s)', event)
        Review.refresh(function() self:_render_review() end)
      end)
    end,
  })
end

function View:review_discard()
  local active = Review.active()
  local meta   = active and active.meta or nil
  if not meta or not meta.pending then
    self._app:log():warn('octopunk: no pending review to discard')
    return
  end
  local ok = vim.fn.confirm('Discard the pending review and all draft comments?',
    '&Yes\n&No', 2) == 1
  if not ok then return end
  ReviewSrc.discard_review(meta.pending.id, function(_, err)
    if err then
      self._app:log():error('octopunk: discard failed: %s', err)
      return
    end
    self._app:log():info('octopunk: review discarded')
    Review.refresh(function() self:_render_review() end)
  end)
end

M._registry = function() return _registry end
M._reset    = function() _registry = Registry.new() end

return M
