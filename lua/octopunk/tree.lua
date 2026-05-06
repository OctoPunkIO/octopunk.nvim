-- Generic, foldable tree component bound to a buffer. Callers describe
-- their tree as a list of nodes:
--
--   { label = 'Labels', icon = 'labels', children = {
--       { label = 'bug' },
--       { label = 'datapath' },
--   } }
--
-- Each node is rendered as one line. Children indent two spaces. Folding
-- uses Vim's manual fold method: after writing lines, we explicitly
-- create one fold per parent (covering the parent line through its last
-- descendant). This is more robust than foldmethod=expr, which suffered
-- from stale-fold-cache issues across re-renders and interference from
-- other plugins that touch fold options.
--
-- Fold operation works the standard Vim way: `za` toggles, `zc` closes,
-- `zo` opens, `zR` opens all, `zM` closes all. <CR> on a parent line is
-- bound to `za` for convenience; <CR> on a leaf calls on_select.
local Icons  = require('octopunk.icons')
local TextHL = require('octopunk.text_hl')

local Tree = {}
Tree.__index = Tree

local M = {}

-- Per-buffer highlight namespace. Used for pill paints (and any future
-- per-node highlights). Separate from the marquee NS so the marquee
-- repaint cycle does not stomp on persistent paints.
local NS_HL = vim.api.nvim_create_namespace('octopunk_tree_hl')

local function set_buf_lines(buf, lines)
  vim.bo[buf].modifiable = true
  vim.api.nvim_buf_set_lines(buf, 0, -1, false, lines)
  vim.bo[buf].modifiable = false
end

local function render_node(node, depth, lines, line_to_node, parent_ranges, extmarks)
  local indent = string.rep('  ', depth)
  local prefix = ''
  if node.icon and node.icon ~= '' then
    prefix = Icons.get(node.icon) .. ' '
  end
  table.insert(lines, indent .. prefix .. (node.label or ''))
  line_to_node[#lines] = node

  -- Translate node-relative hl_ranges (byte offsets into node.label)
  -- into buffer-absolute extmark coords. Indent + icon prefix bytes
  -- precede the label content and are not painted.
  if node.hl_ranges and #node.hl_ranges > 0 then
    local content_start = #indent + #prefix
    local lnum = #lines  -- 1-indexed
    for _, r in ipairs(node.hl_ranges) do
      table.insert(extmarks, {
        lnum      = lnum,
        col_start = content_start + (r.start or 0),
        col_end   = content_start + (r['end'] or 0),
        hl        = r.hl,
      })
    end
  end

  -- OSC 8 hyperlink covering the whole row (including indent + icon).
  -- Supporting terminals underline the line and switch to a pointer
  -- cursor on hover, signaling "this row is clickable." The URL is
  -- not a real link — `<CR>` and the mouse handlers in the host
  -- buffer dispatch via `node.on_select`. Custom scheme so xdg-open
  -- doesn't act on it if the terminal forwards a click.
  if node.url then
    table.insert(extmarks, {
      lnum      = #lines,
      col_start = 0,
      col_end   = -1,
      hl        = nil,
      url       = node.url,
    })
  end

  if node.children and #node.children > 0 then
    local parent_line = #lines
    for _, child in ipairs(node.children) do
      render_node(child, depth + 1, lines, line_to_node, parent_ranges, extmarks)
    end
    table.insert(parent_ranges, { parent = parent_line, last = #lines })
  end
end

-- Pure: nodes -> lines, line_to_node, parent_ranges, extmarks.
-- `extmarks` is a list of { lnum, col_start, col_end, hl } in buffer
-- coordinates (1-indexed lnum, 0-indexed byte cols). Exposed for tests.
function M.render(nodes)
  local lines, line_to_node, parent_ranges, extmarks = {}, {}, {}, {}
  for _, node in ipairs(nodes or {}) do
    render_node(node, 0, lines, line_to_node, parent_ranges, extmarks)
  end
  if #lines == 0 then lines = { '(empty)' } end
  -- @username mentions across every rendered line. Picks up Reviewers,
  -- Participants, Events leaves uniformly without each builder having
  -- to opt in. Tree extmark shape uses 1-indexed lnum, so translate
  -- the 0-indexed `row` from text_hl.
  for _, m in ipairs(TextHL.find_user_mentions(lines)) do
    table.insert(extmarks, {
      lnum      = m.row + 1,
      col_start = m.start_col,
      col_end   = m.end_col,
      hl        = 'OctopunkUser',
    })
  end
  return lines, line_to_node, parent_ranges, extmarks
end

local WIN_OPTS = {
  foldmethod    = 'manual',
  foldenable    = true,
  foldlevel     = 99,    -- start fully expanded
  -- foldcolumn=0: no marker column at all. With nested directory
  -- folds (e.g. pkg/api/v2 inside pkg/api inside pkg), foldcolumn=1
  -- doesn't have room for the fold-state glyph and instead shows the
  -- fold depth as a digit ("3 3 3 2"). The tree's indentation already
  -- conveys hierarchy; <Tab>/<CR> toggle folds without needing a
  -- visual marker.
  foldcolumn    = '0',
  wrap          = false,
  number        = false,
  relativenumber = false,
  signcolumn    = 'no',
}

local function apply_win_opts(win)
  for name, value in pairs(WIN_OPTS) do
    -- nvim_set_option_value with explicit `win` does not switch windows,
    -- so no WinLeave/WinEnter cycle, no BufEnter on `*` autocmds in
    -- other plugins firing against our nofile buffer.
    pcall(vim.api.nvim_set_option_value, name, value, { scope = 'local', win = win })
  end
end

-- Marquee: when the cursor settles on a tree line that's wider than the
-- window, rotate the line content like an old ticker so the user can
-- read it. Stops on cursor movement, focus loss, or buffer wipe.
local function setup_marquee(self)
  local buf = self._buf
  local NS  = vim.api.nvim_create_namespace('octopunk_tree_marquee')
  local SEPARATOR = '  ·  '
  local DEBOUNCE_MS = 800
  local TICK_MS     = 200

  local debounce_timer
  local marquee_timer
  local active_lnum

  local function stop_timer(t)
    if not t then return end
    pcall(function() t:stop(); t:close() end)
  end

  local function clear()
    stop_timer(debounce_timer); debounce_timer = nil
    stop_timer(marquee_timer);  marquee_timer  = nil
    if vim.api.nvim_buf_is_valid(buf) then
      vim.api.nvim_buf_clear_namespace(buf, NS, 0, -1)
    end
    active_lnum = nil
  end

  local function visible_at(doubled, cycle_chars, offset, available)
    local out, i = '', offset % cycle_chars
    while vim.fn.strdisplaywidth(out) < available do
      local c = vim.fn.strcharpart(doubled, i, 1)
      if c == '' then break end
      if vim.fn.strdisplaywidth(out .. c) > available then break end
      out = out .. c
      i = i + 1
    end
    return out
  end

  local function start_if_eligible()
    if vim.api.nvim_get_current_buf() ~= buf then return end
    local cur_win = vim.api.nvim_get_current_win()
    if vim.api.nvim_win_get_buf(cur_win) ~= buf then return end

    local lnum = vim.api.nvim_win_get_cursor(cur_win)[1]
    local line = vim.api.nvim_buf_get_lines(buf, lnum - 1, lnum, false)[1] or ''
    if line == '' then return end

    -- foldcolumn '1' / 'auto:1' both effectively reserve 1 cell.
    local fc_str = vim.api.nvim_get_option_value('foldcolumn', { win = cur_win })
    local fc = tonumber(fc_str)
      or (fc_str:match('auto:(%d+)') and tonumber(fc_str:match('auto:(%d+)')))
      or (fc_str == '0' and 0) or 1
    local available = vim.api.nvim_win_get_width(cur_win) - fc
    if vim.fn.strdisplaywidth(line) <= available then return end

    active_lnum = lnum
    local doubled = line .. SEPARATOR .. line
    local cycle_chars = vim.fn.strchars(line .. SEPARATOR)
    local offset = 0

    marquee_timer = vim.uv.new_timer()
    marquee_timer:start(0, TICK_MS, vim.schedule_wrap(function()
      if active_lnum ~= lnum then return end
      if not vim.api.nvim_buf_is_valid(buf) then clear(); return end
      if vim.api.nvim_get_current_buf() ~= buf then clear(); return end

      offset = (offset + 1) % cycle_chars
      local rendered = visible_at(doubled, cycle_chars, offset, available)
      vim.api.nvim_buf_clear_namespace(buf, NS, lnum - 1, lnum)
      vim.api.nvim_buf_set_extmark(buf, NS, lnum - 1, 0, {
        virt_text     = { { rendered } },
        virt_text_pos = 'overlay',
      })
    end))
  end

  local function on_cursor_moved()
    clear()
    debounce_timer = vim.uv.new_timer()
    debounce_timer:start(DEBOUNCE_MS, 0, vim.schedule_wrap(start_if_eligible))
  end

  local group = vim.api.nvim_create_augroup('OctopunkTreeMarquee_' .. buf,
    { clear = true })
  vim.api.nvim_create_autocmd({ 'CursorMoved', 'BufEnter', 'WinEnter' }, {
    group = group, buffer = buf, callback = on_cursor_moved,
  })
  vim.api.nvim_create_autocmd({ 'WinLeave', 'BufLeave', 'BufWipeout' }, {
    group = group, buffer = buf, callback = clear,
  })
  -- Re-render via set_nodes invalidates positions / line texts; clear
  -- whatever marquee was running and let the next CursorMoved restart.
  self._marquee_clear = clear
end

function M.attach(buf, opts)
  opts = opts or {}
  local self = setmetatable({}, Tree)
  self._buf            = buf
  self._on_select      = opts.on_select
  self._line_to_node   = {}
  self._nodes          = {}
  self._parent_ranges  = {}

  for _, win in ipairs(vim.api.nvim_list_wins()) do
    if vim.api.nvim_win_get_buf(win) == buf then
      apply_win_opts(win)
    end
  end
  -- Re-apply on every entry into a window holding our buffer. Other
  -- plugins (IDE-style sidebars, statusline plugins) often run
  -- `setlocal number foldcolumn=...` on WinEnter; without this we'd
  -- silently inherit those settings the next time the user focuses
  -- our pane. BufWinEnter alone misses re-focuses without buffer
  -- changes.
  vim.api.nvim_create_autocmd({ 'BufWinEnter', 'WinEnter' }, {
    buffer   = buf,
    callback = function() apply_win_opts(0) end,
  })

  vim.keymap.set('n', '<CR>', function() self:_handle_enter() end,
    { buffer = buf, silent = true, desc = 'octopunk: tree toggle/select' })
  vim.keymap.set('n', '<Tab>', function() self:_toggle_fold() end,
    { buffer = buf, silent = true, desc = 'octopunk: tree toggle fold' })
  -- Double-click on a tree row delegates to <CR>. Single-click stays
  -- as the default cursor placement (the unmapped <LeftMouse>).
  -- Combined with the OSC 8 hyperlink rendered on clickable leaves
  -- (see render_node), this gives mouse users a discoverable
  -- pointer-cursor + click-to-activate affordance.
  vim.keymap.set('n', '<2-LeftMouse>', function() self:_handle_enter() end,
    { buffer = buf, silent = true, desc = 'octopunk: tree click to toggle/select' })

  setup_marquee(self)

  return self
end

function Tree:set_nodes(nodes)
  self._nodes = nodes or {}
  local lines, l2n, ranges, extmarks = M.render(self._nodes)
  self._line_to_node  = l2n
  self._parent_ranges = ranges
  self._extmarks      = extmarks
  if not vim.api.nvim_buf_is_valid(self._buf) then return end
  if self._marquee_clear then self._marquee_clear() end  -- positions changed
  set_buf_lines(self._buf, lines)
  self:_apply_extmarks()
  self:_apply_folds()
  -- Defensive re-apply: the tree's window options (no line numbers,
  -- no signcolumn, foldcolumn=1, etc.) can be clobbered by IDE-style
  -- autocmds that force `setlocal number` on entry. Re-apply on every
  -- render so the outline pane stays clean.
  for _, win in ipairs(vim.api.nvim_list_wins()) do
    if vim.api.nvim_win_get_buf(win) == self._buf then
      apply_win_opts(win)
    end
  end
end

function Tree:_apply_extmarks()
  if not vim.api.nvim_buf_is_valid(self._buf) then return end
  vim.api.nvim_buf_clear_namespace(self._buf, NS_HL, 0, -1)
  for _, em in ipairs(self._extmarks or {}) do
    -- end_col = -1 marks "to end of line"; nvim_buf_set_extmark wants
    -- end_row+end_col for whole-line spans (including the URL slot
    -- so OSC 8 covers the trailing space too).
    local opts = {}
    if em.url then
      opts.end_row = em.lnum   -- 0-indexed exclusive == lnum-1 + 1
      opts.end_col = 0
      opts.url     = em.url
    else
      opts.end_col  = em.col_end
      opts.hl_group = em.hl
    end
    pcall(vim.api.nvim_buf_set_extmark, self._buf, NS_HL,
      em.lnum - 1, em.col_start, opts)
  end
end

function Tree:_apply_folds()
  -- :Nfold and zE/zR genuinely need a window context, so we still use
  -- nvim_win_call. Wrapped in eventignore='all' so the brief window
  -- switch doesn't fire WinLeave/WinEnter/BufEnter against `*` plugin
  -- autocmds (which were trying to do work on our nofile buffer and
  -- spamming E21 against modifiable=false).
  local saved = vim.o.eventignore
  vim.o.eventignore = 'all'
  local ok, err = pcall(function()
    for _, win in ipairs(vim.api.nvim_list_wins()) do
      if vim.api.nvim_win_get_buf(win) == self._buf then
        vim.api.nvim_win_call(win, function()
          pcall(vim.cmd, 'silent! normal! zE')
          for _, r in ipairs(self._parent_ranges) do
            vim.cmd(string.format('silent! %d,%dfold', r.parent, r.last))
          end
          pcall(vim.cmd, 'silent! normal! zR')
        end)
      end
    end
  end)
  vim.o.eventignore = saved
  if not ok then error(err, 0) end
end

function Tree:_toggle_fold()
  if vim.fn.foldlevel('.') > 0 then
    vim.cmd('normal! za')
  end
end

function Tree:_handle_enter()
  local lnum = vim.api.nvim_win_get_cursor(0)[1]
  local node = self._line_to_node[lnum]
  if not node then return end

  if node.children and #node.children > 0 then
    self:_toggle_fold()
    return
  end

  local handler = node.on_select or self._on_select
  if handler then handler(node) end
end

function Tree:nodes()       return self._nodes end
function Tree:node_at(lnum) return self._line_to_node[lnum] end

return M
