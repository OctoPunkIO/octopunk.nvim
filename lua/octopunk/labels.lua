-- GitHub-style label pills. Each label renders as ` name ` where the
-- caps (Powerline rounded ends) are tinted in the label's GitHub color
-- and the body cell carries that color as a background with a
-- contrasting foreground. Falls back to `( name )` with a single muted
-- bg when icons are off / Nerd Fonts unavailable.
--
-- Highlight groups are created on demand:
--   OctopunkLabel_<hex>      bg = #<hex>, fg = contrasting (text body)
--   OctopunkLabelCap_<hex>   fg = #<hex>           (rounded cap glyph)
-- and re-applied on every ensure call so a colorscheme switch that
-- blows them away gets repaired the next time a label renders.
local Icons = require('octopunk.icons')

local M = {}

local LEFT_CAP  = '\u{E0B6}'  -- nf-pl-left_soft_divider (rounded)
local RIGHT_CAP = '\u{E0B4}'  -- nf-pl-right_soft_divider (rounded)
-- Non-breaking space, 2 bytes UTF-8 (0xC2 0xA0). Used as the body
-- padding inside `pill_named` so wrap_text treats the whole pill as
-- one indivisible word and never splits it across line breaks. Renders
-- as a regular space cell visually.
local NBSP = '\u{00A0}'

local function parse_hex(hex)
  if not hex or #hex < 6 then return nil end
  hex = hex:gsub('^#', '')
  local r = tonumber(hex:sub(1, 2), 16)
  local g = tonumber(hex:sub(3, 4), 16)
  local b = tonumber(hex:sub(5, 6), 16)
  if not (r and g and b) then return nil end
  return r, g, b
end

-- Pick black or white text for the body so the label stays readable
-- against any GitHub color. Threshold matches GitHub's own contrast
-- heuristic: weighted luminance > 140 (≈ 55% on a 0..255 scale) -> dark
-- text, else light text.
local function contrasting_fg(r, g, b)
  local lum = 0.299 * r + 0.587 * g + 0.114 * b
  return lum > 140 and '#000000' or '#ffffff'
end

-- Returns { body = <hl>, cap = <hl> } for the given GitHub color hex.
-- Always (re-)defines the highlights so a colorscheme change that
-- cleared them gets healed on the next render.
function M.ensure_hl(hex)
  local key = (hex or ''):lower():gsub('^#', '')
  local r, g, b = parse_hex(key)
  if not r then
    vim.api.nvim_set_hl(0, 'OctopunkLabelDefault',
      { default = true, bg = '#5a5a69', fg = '#e6e6f0' })
    vim.api.nvim_set_hl(0, 'OctopunkLabelDefaultCap',
      { default = true, fg = '#5a5a69' })
    return { body = 'OctopunkLabelDefault', cap = 'OctopunkLabelDefaultCap' }
  end
  local body = 'OctopunkLabel_' .. key
  local cap  = 'OctopunkLabelCap_' .. key
  local bg = string.format('#%s', key)
  local fg = contrasting_fg(r, g, b)
  vim.api.nvim_set_hl(0, body, { bg = bg, fg = fg })
  vim.api.nvim_set_hl(0, cap,  { fg = bg })
  return { body = body, cap = cap }
end

-- Build a tree-component child node for one label. Returns a table
-- with `label` (the rendered string) and `hl_ranges` (a list of
-- { start, end, hl } byte offsets within `label`) the Tree component
-- consumes to paint the pill via extmarks.
--
-- With icons on:    bug  -> caps painted in label color, body painted
-- with body color (bg=label color, fg=contrasting).
-- With icons off:  ( bug ) -> single muted bg highlight over the whole
-- string; readable everywhere even without a Nerd Font.
function M.pill_node(name, hex)
  local hl = M.ensure_hl(hex)
  if Icons.enabled() then
    local label = LEFT_CAP .. ' ' .. name .. ' ' .. RIGHT_CAP
    local left_end  = #LEFT_CAP                              -- 3
    local body_end  = left_end + 1 + #name + 1               -- + ' name '
    local right_end = body_end + #RIGHT_CAP
    return {
      label = label,
      hl_ranges = {
        { start = 0,        ['end'] = left_end,  hl = hl.cap  },
        { start = left_end, ['end'] = body_end,  hl = hl.body },
        { start = body_end, ['end'] = right_end, hl = hl.cap  },
      },
    }
  end
  local label = '( ' .. name .. ' )'
  return {
    label = label,
    hl_ranges = {
      { start = 0, ['end'] = #label, hl = hl.body },
    },
  }
end

-- Pill with caller-supplied highlight groups (no per-instance hex).
-- Use this for fixed-state pills (PR state, thread state) where the
-- color is defined once in setup_highlights() rather than derived from
-- a per-row color code.
--
-- Internal padding is NBSP (vs regular space in pill_node) so the pill
-- survives wrap_text intact when embedded in a flowing title. The
-- non-icon fallback uses square brackets — flush against the body, no
-- internal spacing — so a `[OPEN]`-style tag still reads as a state
-- chip in text mode.
function M.pill_named(name, hl_body, hl_cap)
  if Icons.enabled() then
    local label = LEFT_CAP .. NBSP .. name .. NBSP .. RIGHT_CAP
    local left_end  = #LEFT_CAP                              -- 3
    local body_end  = left_end + #NBSP + #name + #NBSP       -- 3 + 2 + #name + 2
    local right_end = body_end + #RIGHT_CAP
    return {
      label = label,
      hl_ranges = {
        { start = 0,        ['end'] = left_end,  hl = hl_cap  },
        { start = left_end, ['end'] = body_end,  hl = hl_body },
        { start = body_end, ['end'] = right_end, hl = hl_cap  },
      },
    }
  end
  local label = '[' .. name .. ']'
  return {
    label = label,
    hl_ranges = {
      { start = 0, ['end'] = #label, hl = hl_body },
    },
  }
end

-- Test hooks
M._parse_hex       = parse_hex
M._contrasting_fg  = contrasting_fg
M._left_cap        = LEFT_CAP
M._right_cap       = RIGHT_CAP
M._nbsp            = NBSP

return M
