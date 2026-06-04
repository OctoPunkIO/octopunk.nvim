if vim.g.loaded_octopunk == 1 then
  return
end
vim.g.loaded_octopunk = 1

-- Disable `list` (whitespace symbols) in any window showing a buffer
-- created by this plugin. The marker is the `octopunk` buffer var
-- set at every plugin buffer-creation site; matching by name prefix
-- would false-positive on source files in directories named
-- `octopunk` (the plugin's own source tree, for one).
vim.api.nvim_create_augroup('octopunk_window_options', { clear = true })
vim.api.nvim_create_autocmd('BufWinEnter', {
  group = 'octopunk_window_options',
  callback = function(args)
    local ok, marker = pcall(vim.api.nvim_buf_get_var, args.buf, 'octopunk')
    if ok and marker then
      pcall(vim.api.nvim_set_option_value, 'list', false, { scope = 'local' })
    end
  end,
})

-- Subcommand registry. Either a function (terminal command) or a
-- nested table whose leaves are functions. Bare `:OctoPunk` (no args)
-- routes to DEFAULT_PATH. Dispatch walks `opts.fargs` top-to-bottom
-- through the tree until it lands on a function.
--
-- Examples:
--   :OctoPunk                           -> SUBCOMMANDS.search
--   :OctoPunk search                    -> SUBCOMMANDS.search
--   :OctoPunk review-toggle             -> SUBCOMMANDS['review-toggle']
--   :OctoPunk pr labels add             -> SUBCOMMANDS.pr.labels.add
local DEFAULT_PATH = { 'search' }

-- Helper: find the View attached to the current buffer (if any) so
-- review-mode and action subcommands can dispatch back into the right
-- tab even when invoked from the cmdline. Falls back to scanning the
-- current tabpage when the current buffer isn't a view buffer — diff
-- buffers, thread panes, and other sub-components don't carry
-- octopunk_view_ref, but they always share a tab with the tree or
-- conversation buffer that does.
local function view_for_current_buffer()
  local function try_buf(buf)
    local ok, ref = pcall(vim.api.nvim_buf_get_var, buf, 'octopunk_view_ref')
    if not ok or type(ref) ~= 'table' then return nil end
    local View = require('octopunk.view')
    local registry = View._registry()
    local v = registry:get(ref)
    if v and v:is_valid() then return v end
    return nil
  end

  local v = try_buf(0)
  if v then return v end

  -- Scan the current tabpage's windows for a view-carrying buffer.
  for _, win in ipairs(vim.api.nvim_tabpage_list_wins(0)) do
    local buf = vim.api.nvim_win_get_buf(win)
    if buf ~= vim.api.nvim_get_current_buf() then
      v = try_buf(buf)
      if v then return v end
    end
  end
  return nil
end

-- Wraps a method call on the current-buffer's View, with a nice error
-- when the user invoked the action from a non-view buffer.
local function on_view(method)
  return function(app)
    local v = view_for_current_buffer()
    if v then v[method](v) else
      app:log():error('octopunk: not on a PR/issue view buffer')
    end
  end
end

local SUBCOMMANDS = {
  search          = function(app) app:omnibar():open() end,
  -- The legacy `review` subcommand used to do the gh-pr-checkout work.
  -- That responsibility moved onto the View (`c` keymap, or
  -- `:OctoPunk checkout`) so the subcommand now just invokes the View's
  -- checkout for ergonomic parity.
  review          = on_view('checkout'),
  checkout        = on_view('checkout'),
  ['review-toggle']  = on_view('toggle_mode'),
  ['thread-open']    = on_view('thread_open'),
  ['comment-add']    = on_view('add_comment'),
  ['comment-reply']  = on_view('quote_reply'),
  ['comment-edit']   = on_view('edit_at_cursor'),
  ['comment-delete'] = on_view('delete_at_cursor'),
  ['review-exit']    = function(app)
    -- Flip the view out of review mode FIRST so the diff windows tear
    -- down cleanly while the git working tree is still on the PR
    -- branch.
    local v = view_for_current_buffer()
    if v and v:mode() == 'review' then v:exit_review_mode() end
    require('octopunk.review').exit(app)
  end,
  ['review-start']   = on_view('review_start'),
  ['review-submit']  = on_view('review_submit'),
  ['review-discard'] = on_view('review_discard'),

  -- Nested actions on a PR view: `:OctoPunk pr <thing> <op>`. Each
  -- leaf opens a bottom-pinned omnibar-style picker for the relevant
  -- entity (excluding what's already applied for `add`, only what's
  -- applied for `remove`); on <CR>, the mutation runs and the view
  -- refreshes. The `_guard` on the `pr` node short-circuits the whole
  -- subtree when the current buffer isn't a PR-view buffer (or when
  -- it's an Issue), so the user gets one clear error instead of each
  -- leaf bouncing them with its own.
  pr = {
    _guard = function()
      local v = view_for_current_buffer()
      if not v then
        return false, 'not on a PR view buffer; open a PR via :OctoPunk first'
      end
      local data = v:data()
      if not data then
        return false, 'PR data not loaded yet; try again in a moment'
      end
      if data.kind ~= 'pr' then
        return false, 'this command only applies to PRs (current view is an issue)'
      end
      return true
    end,
    assignees = {
      add    = on_view('assignees_add'),
      remove = on_view('assignees_remove'),
    },
    labels = {
      add    = on_view('labels_add'),
      remove = on_view('labels_remove'),
    },
    reviewers = {
      add    = on_view('reviewers_add'),
      remove = on_view('reviewers_remove'),
    },
  },
}

-- Walk the subcommand tree against `args`. Returns:
--   handler          terminal function reached (nil on partial walks)
--   consumed         the args we actually consumed
--   node             the last tree node we landed on
--   guard_err        if a node along the path has _guard and it
--                     returned false, this is the message to show.
--                     Halts the walk; handler comes back nil.
local function walk(args, run_guards)
  local node = SUBCOMMANDS
  local consumed = {}
  for _, arg in ipairs(args) do
    if type(node) ~= 'table' then break end
    local next_node = node[arg]
    if next_node == nil then
      return nil, consumed, node, nil
    end
    node = next_node
    table.insert(consumed, arg)
    if run_guards and type(node) == 'table' and node._guard then
      local ok, err = node._guard()
      if not ok then return nil, consumed, node, err end
    end
    if type(node) == 'function' then
      return node, consumed, node, nil
    end
  end
  return nil, consumed, node, nil
end

-- Subtable children excluding the special `_guard` slot (which is a
-- gate, not a user-typeable subcommand).
local function children_of(node)
  if type(node) ~= 'table' then return {} end
  local names = {}
  for k in pairs(node) do
    if k:sub(1, 1) ~= '_' then table.insert(names, k) end
  end
  table.sort(names)
  return names
end

vim.api.nvim_create_user_command('OctoPunk', function(opts)
  local M = require('octopunk')
  if not M.is_setup() then
    vim.notify(
      'octopunk: setup() not called yet; add require("octopunk").setup() to your config',
      vim.log.levels.WARN
    )
    return
  end
  local app = M.get()
  if not app:is_usable() then
    app:log():warn('octopunk: not usable (missing gh?); aborting')
    return
  end

  local args = opts.fargs
  if #args == 0 then args = DEFAULT_PATH end

  -- Run guards during real dispatch so a `pr`-rooted command bails
  -- cleanly when the current buffer isn't a PR view.
  local handler, consumed, node, guard_err = walk(args, true)
  if guard_err then
    app:log():error('octopunk: %s', guard_err)
    return
  end

  -- `:OctoPunk search <prefill...>` — explicit form. `:OctoPunk
  -- <prefill...>` (no consumed match) — implicit form. Both seed the
  -- omnibar so the user can drop straight into a partial path
  -- (`cilium`, `cilium/cilium`, `cilium/cilium full text search`).
  -- opts.args is the verbatim arg string after the command name, so
  -- multiple-space separators in the search query survive.
  --
  -- Short-circuit: when the prefill already names a complete numeric
  -- ref (`org/repo NNNN`), skip the omnibar entirely and open the
  -- View. Anything ambiguous (non-numeric query, partial path) still
  -- falls through into the omnibar with the typed text prefilled.
  local function maybe_direct_open(prefill)
    if not prefill or prefill == '' then return false end
    local ref = require('octopunk.omnibar.parser').parse(prefill)
    if ref.stage == 'item' and ref.query and tonumber(ref.query) then
      require('octopunk.actions').select(app, ref)
      return true
    end
    return false
  end
  if handler == SUBCOMMANDS.search and #consumed < #args then
    local prefill = opts.args:gsub('^%s*search%s+', '', 1)
    if maybe_direct_open(prefill) then return end
    app:omnibar():open(prefill)
    return
  end
  if not handler and #consumed == 0 then
    if maybe_direct_open(opts.args) then return end
    app:omnibar():open(opts.args)
    return
  end

  if handler then handler(app); return end

  -- Partial path with no terminal handler. List the available
  -- children so the user knows what's expected.
  local kids = children_of(node)
  if #kids == 0 then
    app:log():warn("octopunk: unknown subcommand '%s'", table.concat(args, ' '))
  else
    local prefix = #consumed > 0 and (table.concat(consumed, ' ') .. ' ') or ''
    app:log():warn("octopunk: '%s' needs one of: %s",
      table.concat(consumed, ' '),
      table.concat(vim.tbl_map(function(k) return prefix .. k end, kids), ', '))
  end
end, {
  nargs    = '*',
  desc     = 'octopunk.nvim entry (omnibar / nested action subcommands)',
  complete = function(arglead, cmdline, _cursorpos)
    -- Split `cmdline` into the words BEFORE the cursor's current
    -- arglead, then walk to that node and emit its children that
    -- prefix-match arglead. This gives proper completion for
    -- arbitrarily deep paths (`pr` -> `pr labels` -> `pr labels add`).
    local words = vim.split(cmdline, '%s+', { trimempty = true })
    -- Drop the command name `:OctoPunk` (or `OctoPunk`) at words[1].
    table.remove(words, 1)
    -- If the last word is the in-progress arglead, drop it from the
    -- "consumed" path used to walk; otherwise it'd swallow the
    -- partial typing. arglead is empty when the user just hit space.
    if arglead ~= '' and #words > 0 and words[#words] == arglead then
      table.remove(words)
    end

    -- Guards aren't run during completion — we want :OctoPunk pr<Tab>
    -- to suggest `pr` even from a non-PR buffer; the failure happens
    -- only when the user actually presses Enter.
    local _, _, node = walk(words, false)
    if type(node) ~= 'table' then return {} end

    local out = {}
    for _, name in ipairs(children_of(node)) do
      if name:sub(1, #arglead) == arglead then
        table.insert(out, name)
      end
    end
    return out
  end,
})
