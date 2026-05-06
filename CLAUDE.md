# octopunk.nvim

A GitHub code review plugin for Neovim. Pure Lua, no runtime dependencies
except the `gh` CLI, which is the sole transport to the GitHub API.

Renamed from `gh-codereview.nvim`; the new directory has no inherited git
history.

Requires Neovim 0.10+: relies on `vim.system`, `vim.uv`, `vim.json.decode`,
and inline virtual text (`virt_text_pos = 'inline'`).

## Goals

(Draft. Refine these before features land.)

- Drive a complete PR review cycle from inside Neovim: list open PRs, open a
  PR's diff, read existing review threads, leave inline comments, submit a
  review verdict (approve / request changes / comment).
- Stay dependency-free. The plugin should drop into `runtimepath` and work
  without plenary, nui, telescope, or any other Lua library. `gh` on `$PATH`
  is the only external requirement.
- Be debuggable. Every meaningful action emits a structured log line. A user
  filing a bug report should be able to attach `octopunk.log` and have enough
  signal for the maintainer to triage.
- Be testable headlessly. The custom runner under `tests/` exists so the
  whole suite executes under `nvim --headless` with no extra setup.

## Non-goals

- Replacing the `gh` CLI's own auth, repo discovery, or token handling. The
  plugin shells out and trusts `gh` for those.
- Supporting non-GitHub forges (Gitea, GitLab, Bitbucket). If that becomes
  interesting, it goes behind a backend interface; until then, no abstraction.
- Generic Neovim git tooling (staging, committing, blame). Other plugins do
  that better.

## Architecture

```
plugin/octopunk.lua          user command registration; thin
lua/octopunk/init.lua        module-level singleton: setup() / get() / is_setup()
lua/octopunk/app.lua         App = composition root; owns Config, Logger, Keymap, Omnibar
lua/octopunk/config.lua      defaults + deep_merge of user opts
lua/octopunk/log.lua         Logger with file sink, vim.notify sink, test sink
lua/octopunk/keymap.lua      registry of named actions; user can rebind or disable
lua/octopunk/actions.lua     dispatch for selections from the omnibar; opens View for numeric refs
lua/octopunk/omnibar/
  init.lua                   Omnibar = stage machine, async fetch, cache, debounce
  parser.lua                 input string -> {stage, org, repo, query, token}
  cache.lua                  TTL cache with injectable clock
  sources.lua                async gh calls (orgs / repos / items)
  window.lua                 bottom-pinned floating input + suggestion windows
lua/octopunk/tree.lua        generic foldable tree component for any side pane
lua/octopunk/icons.lua       Icons.get(name) catalog; nerd-font glyph or text fallback
lua/octopunk/view/
  init.lua                   View.open(app, ref); refresh(); close(); redraw(); is_valid()
  layout.lua                 tabnew + 2 windows (tree | conversation, wrap=false)
  sources.lua                GraphQL fetch + normalize; all_events synthesizes opened
  render.lua                 view_data -> ASCII-framed header box + timeline box
  box.lua                    pure: rounded-corner frame helper, soft word wrap
  timeago.lua                pure: ISO-8601 -> "3 hours ago"
  tree_data.lua              pure: view_data -> tree node list (Status/Branches/...)
  registry.lua               ref -> View map; auto-removed on BufWipeout
lua/octopunk/review/
  init.lua                   enter/exit; in-memory single-slot session state
```

Lifecycle:

1. User calls `require('octopunk').setup(opts)` from their config.
2. `init.lua` constructs the `App` (idempotent: a second `setup()` is a warn
   and the new opts are dropped).
3. `App:start()` checks dependencies (`gh`), applies keymaps, flips
   `_usable` if all checks passed, logs `started`.
4. Public entrypoints (the `:Octopunk` user command, future feature modules)
   gate on `App:is_usable()` before doing anything that needs `gh`.

Why composition over module-level globals: features will grow into
sub-systems (PR list state, comment buffers, diff views). Hanging them off
the `App` object keeps construction explicit and testable; tests build a
fresh `App` per spec with an injected log sink.

## Conventions

- Snake_case methods, PascalCase classes (`App`, `Logger`, `Keymap`,
  `Config`), `_field` for private state.
- Module return convention: `local M = {}` ... `return M`.
- Comments are reserved for non-obvious WHY (e.g. the UTC log timestamp,
  the test stub helper's pcall guard). Do not add comments that restate
  what the code does.
- Errors raised from public APIs use `error(msg, 2)` so the user sees their
  caller's line, not ours.
- Logger formats messages with `string.format`-style varargs. A bad format
  string is captured and surfaced as a `[log fmt error: ...]` suffix rather
  than crashing the call site.

## Testing

```sh
make test                         # run all specs
UPDATE_SNAPSHOTS=1 make test      # accept current output as new fixtures
```

The runner is a small in-tree implementation of `describe` / `it` /
`before_each` / `after_each` (`tests/runner.lua`). It exists to keep the
plugin free of a busted/plenary dependency. Extend it; do not swap in a
third-party runner.

Test layout:

```
tests/minimal_init.lua            runtimepath bootstrap
tests/runner.lua                  describe/it harness, glob discovery
tests/helpers/assert.lua          eq / contains / error_matches / ...
tests/helpers/log_sink.lua        in-memory log capture
tests/helpers/snapshot.lua        line-by-line fixture diffing
tests/helpers/stub.lua            pcall-guarded monkey-patch helper
tests/unit/                       module-scoped specs
tests/log/                        log lifecycle integration specs
tests/snapshot/                   snapshot harness self-tests + fixtures
```

When a test needs to override a vim function (`vim.fn.executable`, etc.),
use `helpers.stub.with(tbl, key, value, body)` so the original is restored
even on assertion failure. Do not save-and-restore by hand.

## The omnibar

The first feature: a search modal, modeled after the desktop app's omnibar
(`/mnt/host/louis/git/js/octopunk/octopunk`). Open with `:Octopunk` (bare
form is shorthand for `:Octopunk search`) or by binding
`<Plug>(OctopunkOmnibarOpen)`. The plugin does not bind a default
keystroke; users wire their own:

```lua
vim.keymap.set('n', '<leader>oo', '<Plug>(OctopunkOmnibarOpen)')
```

The user can override or disable through the keymap registry instead:

```lua
require('octopunk').setup({
  keymaps = {
    omnibar_open = '<C-p>',          -- override
    -- omnibar_open = false,          -- disable, bind your own
  },
})
```

UI: a 1-row floating window pinned just above the cmdline, with an 8-row
suggestion list stacked above it. Both span the editor width and use
`style = 'minimal'`. The prompt prefix `octopunk> ` is rendered as inline
virtual text on the input buffer, so the user's logical cursor column is
always 0-indexed against their typed text.

Icons in the suggestion list are optional. When `nvim-web-devicons` or
`mini.icons` is loaded (taken as a proxy for "the user has Nerd Fonts
configured"), suggestions render with codicon glyphs for org / repo / PR /
issue. Otherwise they fall back to text labels (`ORG`, `REPO`, `PR`, `IS`).
Override per-instance:

```lua
require('octopunk').setup({
  icons = 'auto',  -- default: detect an icon plugin
  -- icons = true,  -- force on
  -- icons = false, -- force off
})
```

We do not call into the icon plugin's API; we only use its presence as a
detector. The glyphs themselves are codicon codepoints from Nerd Fonts.

State machine, derived from the input string:

- `org` -- no `/` typed yet. Suggestions: cached orgs filtered by token.
- `repo` -- `/` present, no space yet. Suggestions: cached repos for the
  parsed org, filtered by token.
- `item` -- space present after the repo. Suggestions: items from
  `gh search issues repo:org/repo query`, capped at 30.

Keys (insert mode in the input buffer):

- `<Tab>` -- accept the selected suggestion. Org accept appends `/`; repo
  accept appends ` `; item accept replaces the query with the issue/PR
  number. State advances naturally because the new buffer text reparses to
  the next stage.
- `<C-n>` / `<C-p>` -- move selection in the suggestion list.
- `<CR>` -- submit. The current ref is dispatched through
  `octopunk.actions.select`, which today only logs (`omnibar selected
  org/repo#N`). Real navigation lands with the next feature.
- `<Esc>` / leaving the window -- close.

Async fetch + caching: completion suggestions are pulled from in-memory
caches (orgs 1h, repos 5m, items 30s). Cache misses kick off a `vim.system`
call to `gh`; when the call returns, the result is cached and the
suggestion list re-renders if the user is still on the same stage. Input
is debounced 200ms before re-rendering so a fast typist does not race
fetches against themselves.

Selection log lines (today's terminal action):

```
[INFO] omnibar selected org=myorg
[INFO] omnibar selected myorg/cilium
[INFO] omnibar selected myorg/cilium#1234
[WARN] omnibar selected nothing
```

Replace `actions.select` when implementing the next feature; the omnibar
itself does not need to change.

## The view (PR / issue tab)

Selecting an issue or PR by number from the omnibar dispatches through
`actions.select` to `octopunk.view.open(app, ref)`. The view is a fresh
Neovim tab containing two windows:

```
┌─────────────┬──────────────────────────────────────┐
│             │  [STATE] PR #N  title                │
│  Tree       │    by @author  date  branches         │
│  (foldable) │                                      │
│             │  ─── Description ───                 │
│  Status     │  ...                                 │
│  Branches   │                                      │
│  Labels     │  ─── @user  date ───                 │
│  Assignees  │  ...                                 │
│  Reviewers  │                                      │
│  Participants                                       │
└─────────────┴──────────────────────────────────────┘
```

Each window's buffer carries `vim.b.octopunk_view_ref = { org, repo,
number }`, which is how downstream features (e.g. review mode) discover
the PR they are operating on.

The tree pane is driven by the generic `octopunk.tree` component (see
"Tree component" below); the conversation pane is a single linear scratch
buffer with `wrap = true`. Tree sections fold using **manual folds**:
after each render, the tree creates one explicit `:N,Mfold` per parent
covering the parent line through its last descendant. This sidesteps the
`foldmethod=expr` cache-staleness issues that bit us across re-renders,
and is robust against other plugins that touch fold options (we keep our
own foldmethod=manual on this window). All standard Vim fold keys work:
`zc`/`zo`/`zR`/`zM`/`za`. `<CR>` on a parent line toggles its fold;
`<CR>` on a leaf calls `on_select(node)` if one is wired up.

The conversation pane renders as:

1. **Header box** (framed) -- two lines: state badge + kind/number/title
   on the first, then `@author  ·  branches  ·  X ago` on the second
   (middle-dot-joined). Drawn via `view/box.lua` with rounded corners.
2. **Timeline** (unframed) -- bulleted, vertical-rail-connected events.
   The first event is a synthesized "opened" carrying the description
   body so the description renders as a normal author-authored card
   matching the rest of the timeline.

Each event card contains:

```
●  @user  <action>  ·  X ago
│
│   body, soft-wrapped to fit
│
●  @next  ...
```

Where `<action>` is `opened`, `commented`, `✓ approved`,
`✗ requested changes`, `◯ commented` (for review-with-summary), etc.
Friendly timestamps come from `view/timeago.lua`.

The renderer returns `{ lines, boxes }` where each box is a
`{ start, end, kind }` line range covering one event. The view applies
a single shared highlight (`OctopunkEventBg`, default-linked to
`CursorLine`, with `default = true` so a user `:hi` override wins) over
each range; an intentional blank line between ranges sits OUTSIDE any
box and stays uncolored, giving each event a clear visual seam without
needing alternating colors. Re-applied on `ColorScheme`. No resize
autocmd -- the header box width is capped (100 cells) at render time,
and the timeline content has no right border, so resize is fine.

Re-selecting the same ref through the omnibar focuses the existing tab
rather than creating a duplicate. Closing the tab wipes the buffers,
which fires `BufWipeout` and removes the entry from the view registry.

Refresh:

- `R` in normal mode in any of the four buffers calls `view:refresh()`.
- `view:refresh()` is also the public API a future poller will call on
  an interval. It re-fetches all sources concurrently and re-renders.

Data: a single GraphQL request via `gh api graphql` against
`Repository.issueOrPullRequest(number:)`. The query inlines fragments for
both `PullRequest` and `Issue` so one call returns whichever kind exists,
plus labels, assignees, requested reviewers, and the timeline items
(`ISSUE_COMMENT` and `PULL_REQUEST_REVIEW`). Inline review comments
(`PullRequestReviewComment`, anchored to a file diff) are deliberately
not fetched here -- they belong to review mode.

The normalized `view_data.events` is a single chronological list with a
`kind` field on each entry (`'comment'` or `'review'`). The renderer and
tree builder both consume that list; review entries carry `state`
(APPROVED / CHANGES_REQUESTED / COMMENTED / DISMISSED). Empty COMMENTED
reviews (inline-only submissions with no top-level body) are dropped at
normalize time.

Issue support comes free: a non-PR number resolves to `Issue` and the
PR-only fields just don't appear. The tree builder and conversation
renderer branch on `data.kind`; PR-only sections (Branches, Reviewers)
and the Mergeable child of Status are omitted for issues.

## Tree component

`lua/octopunk/tree.lua` is generic; it does not know about PRs or
issues. Callers describe their tree as a list of nodes:

```lua
{
  { label = 'Labels', icon = 'labels', children = {
      { label = 'bug' }, { label = 'datapath' },
  } },
  { label = 'Status', icon = 'status', children = {
      { label = 'OPEN', icon = 'state.open' },
  } },
}
```

API:

- `Tree.render(nodes) -> lines, line_to_node, parent_ranges` -- pure;
  produces the rendered text, a 1-indexed line-to-node map, and a list
  of `{ parent = N, last = M }` ranges (one per parent, covering the
  parent line through its last descendant). Used by the buffer-attached
  tree and by tests.
- `Tree.attach(buf, opts)` -- binds a tree to an existing buffer. Sets
  `foldmethod=manual`, `foldenable=true`, `foldlevel=99`, `foldcolumn=1`,
  hides line numbers, and binds `<CR>`/`<Tab>` to "toggle fold if parent,
  otherwise call on_select(node)". `opts.on_select` is a buffer-level
  fallback if a node has no `on_select` of its own.
- `tree:set_nodes(nodes)` -- replace contents and re-render. After
  writing the lines, the tree erases existing manual folds (`zE`),
  recreates one fold per parent range via `:N,Mfold`, then `zR` to
  open them all so the user starts with the full tree visible.

The PR/issue view's left pane uses this component with nodes built by
`view/tree_data.lua`. Future surfaces (file tree on review pane, sub-
issue trees) plug in the same way.

## Icons API

`lua/octopunk/icons.lua` is a single-entry API: `Icons.get(name)`
returns a string. Icons mode is set once at App start via
`Icons.set_mode(mode)`, which evaluates `'auto' | true | false` and
caches the result. Names are loosely modeled on Octicon / codicon
conventions; the catalog is the source of truth for what's available.

Adding a new icon: append to `CATALOG` in `icons.lua` with
`{ codepoint, fallback_text }`. Codepoints come from Nerd Fonts
(`https://www.nerdfonts.com/cheat-sheet`). Always supply a meaningful
text fallback; some users run without Nerd Fonts and `Icons.get` returns
the fallback verbatim.

## Review mode

`:Octopunk review` from a focused PR view buffer enters review mode for
that PR. Pre-flight runs synchronously (the user just invoked an action
and needs the failure mode to surface immediately):

1. Read `vim.b.octopunk_view_ref` from the current buffer; error if absent
   or malformed.
2. If cwd is inside a git repo: verify *any* of the cwd's remotes points
   at the PR's repo. This handles the common multi-remote setup
   (`fork` / `origin` / `upstream` all variants of the same project).
   Implemented by parsing `git remote -v` and matching owner/repo
   case-insensitively, accepting both SSH and HTTPS forms with or without
   a `.git` suffix.
3. If cwd is not in a git repo: `gh repo clone OWNER/REPO .` (clones into
   the current directory, no subdir).
4. Relaxed cleanliness check: fail only on tracked staged/unstaged changes
   (`git diff --quiet && git diff --cached --quiet`). Untracked files are
   allowed.
5. Save the current branch via `git rev-parse --abbrev-ref HEAD`.
6. `gh pr checkout <full-url>` (URL form, not bare number, so gh resolves
   the target repo unambiguously regardless of which remote is gh's
   default; gh handles forks transparently).

State is held in-memory in a single slot inside `review/init.lua`: only
one review session per Neovim process. Entering review while a session
exists errors out -- exit first.

`:Octopunk review-exit` runs `git checkout <prior_branch>` and clears the
slot. Cwd is verified to be the same as where the session began; if the
user has cd'd elsewhere, exit refuses with a clear error.

All git/gh calls in review mode are synchronous (`vim.system(...):wait()`).
This blocks the editor briefly during clone/checkout; that is acceptable
for an interactive command, and the alternative async chain hides
failures behind callbacks.

## Forward-looking notes

These are not commitments, just the next obvious extensions when features
demand them:

- `Keymap` will grow a `buffer = bufnr` field on `define()` for buffer-local
  maps in PR / diff / comment buffers. Add it when the first feature needs
  it, not before.
- `Logger:close()` is a stub today. When log volume grows, replace the
  per-call `io.open` with a long-lived handle and flush on close.
- The omnibar will grow filter expressions (`is:open`, `author:`), browsing
  mode (recent items when input is empty), and streaming repo fetch. Out of
  scope for v1.
- The `:Octopunk` user command dispatches subcommands from a small table in
  `plugin/octopunk.lua` (`SUBCOMMANDS`). The bare form defaults to `search`.
  Currently three entries (`search`, `review`, `review-exit`); when this
  grows past ~5, lift the dispatch and completion function into
  `lua/octopunk/commands.lua`.
- Review mode supports a single in-memory session. Persistent state across
  Neovim restarts (e.g. a `.git/octopunk/review-state` file) is a future
  improvement when users start losing prior-branch info from quitting
  mid-review.
- View tree (left pane) intentionally cut for v1; revisit when there is
  product pressure. The desktop sidebar (`IssueSidebar.svelte`) shows all
  of these:
  - **Milestone** — title + open/closed progress + due date.
  - **Projects** — linked GitHub Projects with titles and per-item icons.
  - **Issue Type** — color-badged type label.
  - **Relationships** (issues only) — Parent issue, Sub-issues with
    completion progress, Blocked by / Blocking with counts, Duplicate of.
  - **Reviewer state per person** — APPROVED / CHANGES_REQUESTED /
    COMMENTED / DISMISSED, including team approval satisfaction.
    (V1 shows the requested-reviewers list only; not their per-person
    review state.)
  - **Participants section avatars** — we render plain logins; desktop
    shows avatar grids.
- `actions.select` is the seam where the next feature lands: it currently
  logs, but the parsed ref it receives is the same shape a future PR/issue
  view will need.
