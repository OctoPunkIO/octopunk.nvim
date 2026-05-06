-- Single-entry icon API: Icons.get(name) returns a string. Returns the
-- Nerd-Font glyph when icons are enabled (auto-detected from the presence
-- of nvim-web-devicons or mini.icons, or forced via Icons.set_mode), and
-- a plain text fallback otherwise. Names are loosely modeled on Octicon /
-- codicon conventions so the table reads as a glossary of the GitHub
-- entities the plugin renders.
local M = {}

-- name -> { codepoint, fallback_text }
-- Codepoints verified against
-- https://github.com/ryanoasis/nerd-fonts/blob/master/css/nerd-fonts-generated.css
-- so they actually render the named glyph instead of whatever-was-near.
local CATALOG = {
  -- Top-level entities
  pr            = { 0xF407, 'PR'    },  -- nf-oct-git_pull_request
  issue         = { 0xF41B, 'IS'    },  -- nf-oct-issue_opened
  issue_closed  = { 0xF41D, 'ISx'   },  -- nf-oct-issue_closed
  org           = { 0xF42B, 'ORG'   },  -- nf-oct-organization
  repo          = { 0xF401, 'REPO'  },  -- nf-oct-repo

  -- States
  ['state.open']    = { 0xF42E, 'OPEN'   },  -- nf-oct-check
  ['state.closed']  = { 0xF467, 'CLOSED' },  -- nf-oct-x
  ['state.merged']  = { 0xF419, 'MERGED' },  -- nf-oct-git_merge
  ['state.draft']   = { 0xF4DD, 'DRAFT'  },  -- nf-oct-git_pull_request_draft

  -- Tree section headers. Fallbacks are deliberately a single `>` so the
  -- text-mode rendering does not dwarf children with wide section labels;
  -- the section's actual label (e.g. 'Status') is what reads the section.
  status        = { 0xF449, '>' },  -- nf-oct-info
  branches      = { 0xF418, '>' },  -- nf-oct-git_branch
  labels        = { 0xF412, '>' },  -- nf-oct-tag
  assignees     = { 0xF234, '>' },  -- nf-fa-user_plus
  reviewers     = { 0xF4AF, '>' },  -- nf-oct-code_review
  participants  = { 0xF007, '>' },  -- nf-fa-user
  comments      = { 0xF075, '>' },  -- nf-fa-comment
  actions       = { 0xF013, '>' },  -- nf-fa-cog

  -- Mergeable indicator (state value, not section)
  ['mergeable.yes']     = { 0xF42E, 'YES' },  -- nf-oct-check
  ['mergeable.no']      = { 0xF467, 'NO'  },  -- nf-oct-x
  ['mergeable.unknown'] = { 0xF059, '?'   },  -- nf-fa-question_circle

  -- Misc
  arrow_left    = { 0xF060, '<-' },
  arrow_right   = { 0xF061, '->' },

  -- Review tree section icons + per-line markers.
  commits       = { 0xF417, '>' },  -- nf-oct-git_commit
  files         = { 0xF15B, '>' },  -- nf-fa-file
  folder        = { 0xF115, '>' },  -- nf-fa-folder_open
  file          = { 0xF15B, '·' },  -- nf-fa-file (per-leaf icon)
  comment       = { 0xF075, '#' },  -- nf-fa-comment

  -- Review-event icons. Fallbacks use widely supported Unicode dingbats
  -- (U+2713 / U+2717 / U+25CB) so they render even without a Nerd Font.
  ['review.approved']   = { 0xF42E, '✓' },  -- nf-oct-check
  ['review.changes']    = { 0xF467, '✗' },  -- nf-oct-x
  ['review.commented']  = { 0xF075, '◯' },  -- nf-fa-comment
  ['review.dismissed']  = { 0xF517, '─' },  -- nf-oct-skip

  -- GitHub Actions / check status. Same conventions as review-state
  -- glyphs so a quick scan of the tree reads consistently. Pending
  -- uses an empty circle (matches the `requested` reviewer state);
  -- skipped / cancelled use a dash to read as "didn't run / opted
  -- out", differentiating them from a hard failure (✗).
  ['status.success']    = { 0xF42E, '✓' },  -- nf-oct-check
  ['status.failure']    = { 0xF467, '✗' },  -- nf-oct-x
  ['status.pending']    = { 0x25CB, '○' },  -- white circle
  ['status.skipped']    = { 0xF517, '─' },  -- nf-oct-skip
  ['status.cancelled']  = { 0xF517, '─' },  -- nf-oct-skip
  ['event.opened']      = { 0xF055, '+' },  -- nf-fa-plus_circle
  ['event.comment']     = { 0xF075, '○' },  -- nf-fa-comment
  ['event.review']      = { 0xF4AF, '*' },  -- nf-oct-code_review
  bullet                = { 0x25CF, '*' },  -- ●
  rail_v                = { 0x2502, '|' },  -- │

  -- "Add a reaction" affordance. Conventionally a smiley face — same
  -- glyph GitHub's web UI, Slack, and Linear all use to open an emoji
  -- picker. Text fallback is the Unicode emoji directly so non-Nerd-
  -- Font terminals still get the right semantic cue (the reactions
  -- row already renders other Unicode emojis, so the user's terminal
  -- demonstrably supports them).
  ['reaction.add']      = { 0xF118, '🙂' },  -- nf-fa-smile_o

  -- Comment-action buttons rendered on the header row of every card
  -- (edit / quote-reply / delete). Fallbacks use widely supported
  -- Unicode dingbats so they render even without a Nerd Font.
  ['action.edit']       = { 0xF040, '✎' },  -- nf-fa-pencil    / U+270E
  ['action.quote']      = { 0xF10D, '"' },  -- nf-fa-quote_left
  ['action.delete']     = { 0xF1F8, '✗' },  -- nf-fa-trash     / U+2717

  -- Leading chevron prefixed to every card header AND every thread
  -- file header. It's a clickable IconButton whose URL toggles the
  -- enclosing fold via :normal! za, so <CR> / click on the chevron
  -- collapses or expands the section regardless of the URL ambiguity
  -- elsewhere on the row. U+25BE renders without Nerd Font, so the
  -- icon and fallback are intentionally identical.
  ['fold.toggle']       = { 0x25BE, '▾' },  -- U+25BE black down-pointing small triangle
  -- Same chevron flipped horizontally for the foldtext display.
  -- Custom foldtext (see view/init.lua) swaps `▾` -> `▸` on the
  -- summary line so the user can see at a glance which sections
  -- are currently collapsed.
  ['fold.collapsed']    = { 0x25B8, '▸' },  -- U+25B8 black right-pointing small triangle
}

-- Backing state for set_mode/get.
local _mode     = 'auto'   -- 'auto' | true | false
local _resolved = nil      -- cached effective bool

-- Detection: presence of an icon plugin is a Nerd-Font proxy. We do not
-- call into the plugin's API; their tables don't have GitHub entities.
local function default_detector()
  if pcall(require, 'nvim-web-devicons') then return true end
  if pcall(require, 'mini.icons')        then return true end
  return false
end

-- Public: explicit on/off/auto. Detector override exposed for tests.
function M.use_icons(mode, detector)
  if mode == true  then return true  end
  if mode == false then return false end
  return (detector or default_detector)()
end

-- One-time setter; called from App at start so subsequent get() calls
-- avoid repeating the pcall(require, ...) work.
function M.set_mode(mode, detector)
  _mode = mode
  _resolved = M.use_icons(mode, detector)
end

local function resolved()
  if _resolved == nil then
    _resolved = M.use_icons(_mode)
  end
  return _resolved
end

-- Return the resolved string for `name`. Unknown names fall through as
-- the literal name so the caller still gets something printable.
function M.get(name)
  local entry = CATALOG[name]
  if not entry then return tostring(name) end
  if resolved() then
    return vim.fn.nr2char(entry[1])
  end
  return entry[2]
end

-- Is the resolved icon mode currently on? Renderers branch on this when
-- text mode and icon mode want different shapes (e.g. event-specific
-- glyph as the timeline bullet only when icons are available).
function M.enabled()
  return resolved()
end

-- Visible widths of the longest fallback for any of the given names.
-- Used by callers that want columns to align in either icon mode.
function M.fallback_width(names)
  local n = 0
  for _, k in ipairs(names) do
    local entry = CATALOG[k]
    if entry and #entry[2] > n then n = #entry[2] end
  end
  return n
end

-- Test hooks.
M._catalog = CATALOG
M._reset   = function() _mode = 'auto'; _resolved = nil end

return M
