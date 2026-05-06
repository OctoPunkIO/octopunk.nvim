-- IconButton: minimal data primitive + composer for clickable inline
-- buttons in the conv pane. A button is a Lua table:
--
--   { glyph = string, url = string|nil }
--
-- where `glyph` is the raw text to display (an emoji, a Nerd-Font
-- codepoint, plain ASCII — caller's choice; usually the result of
-- Icons.get(...)) and `url` is the OSC 8 hyperlink target. The
-- conv-pane URL router (view/init.lua's dispatch_url) keys on the URL
-- scheme to decide what the button actually does, so the button
-- itself doesn't carry a function pointer — the URL IS the click
-- handler reference.
--
-- This is the shared building block for the reactions row and the
-- per-card header action buttons (edit / quote / delete). Keeps the
-- hyperlink-on-click affordance and the byte-coordinate URL extmark
-- math in one place; callers just describe the buttons they want.

local M = {}

-- Compose a list of buttons into a single render row. `separator` is
-- inserted between consecutive non-empty buttons (defaults to two
-- spaces). Empty-glyph entries are skipped (no separator emitted),
-- but callers must NOT include nil entries inline -- Lua's ipairs
-- stops at the first nil and would silently truncate. Build the list
-- with table.insert under conditionals instead.
--
-- Returns:
--   {
--     text  = string,
--     links = list of { start_col, end_col, url } in BYTE coords
--             relative to the start of `text`,
--     width = byte length of `text`,
--   }
--
-- Pure: no Neovim API calls, no I/O. Tests can call it directly.
function M.compose(buttons, separator)
  separator = separator or '  '
  local pieces = {}
  local links  = {}
  local pos    = 0
  for _, btn in ipairs(buttons or {}) do
    if btn and btn.glyph and btn.glyph ~= '' then
      if pos > 0 then
        table.insert(pieces, separator)
        pos = pos + #separator
      end
      table.insert(pieces, btn.glyph)
      if btn.url then
        table.insert(links, {
          start_col = pos,
          end_col   = pos + #btn.glyph,
          url       = btn.url,
        })
      end
      pos = pos + #btn.glyph
    end
  end
  return { text = table.concat(pieces), links = links, width = pos }
end

return M
