-- Friendly relative timestamps. Input is an ISO-8601 string from the
-- GitHub API ("2026-05-06T14:00:00Z"); output is e.g. "3 hours ago" or
-- "just now".
local M = {}

local function parse_iso8601(s)
  if not s or s == '' then return nil end
  -- Match YYYY-MM-DDTHH:MM:SSZ (and tolerate trailing fractional seconds).
  local y, mo, d, h, mi, se = s:match('^(%d+)-(%d+)-(%d+)T(%d+):(%d+):(%d+)')
  if not y then return nil end
  -- Treat the timestamp as UTC. os.time interprets the table as local
  -- time, so we add the offset between local and UTC for the same wall
  -- clock to land on the actual UTC epoch.
  local tbl = {
    year = tonumber(y), month = tonumber(mo), day = tonumber(d),
    hour = tonumber(h), min = tonumber(mi), sec = tonumber(se),
    isdst = false,
  }
  local local_epoch = os.time(tbl)
  if not local_epoch then return nil end
  local utc_offset = os.difftime(local_epoch, os.time(os.date('!*t', local_epoch)))
  return local_epoch + utc_offset
end

-- Format `delta` (seconds) as a human-readable phrase like "3 hours ago".
local function format_delta(delta)
  if delta < 30   then return 'just now'      end
  if delta < 60   then return 'less than a minute ago' end
  local mins = math.floor(delta / 60)
  if mins < 60   then return string.format('%d minute%s ago', mins, mins == 1 and '' or 's') end
  local hours = math.floor(mins / 60)
  if hours < 24  then return string.format('%d hour%s ago',   hours, hours == 1 and '' or 's') end
  local days = math.floor(hours / 24)
  if days < 30   then return string.format('%d day%s ago',    days, days == 1 and '' or 's') end
  local months = math.floor(days / 30)
  if months < 12 then return string.format('%d month%s ago',  months, months == 1 and '' or 's') end
  local years = math.floor(months / 12)
  return string.format('%d year%s ago', years, years == 1 and '' or 's')
end

-- iso: ISO-8601 string. now: optional unix timestamp for testing.
function M.format(iso, now)
  local epoch = parse_iso8601(iso)
  if not epoch then return iso or '' end
  now = now or os.time()
  local delta = now - epoch
  if delta < 0 then return 'in the future' end
  return format_delta(delta)
end

M._parse_iso8601 = parse_iso8601
M._format_delta  = format_delta
return M
