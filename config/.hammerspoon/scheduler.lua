-- Shared scheduling helpers for the Hammerspoon modules: calendar checks, the periodic + wake +
-- unlock trigger setup, and the log line writer.

local M = {}

local HOME = os.getenv("HOME")

local PAUSED = (os.getenv("WORKDAY_APPS_STATE_DIR") or (HOME .. "/.local/state/workday-apps")) .. "/paused-dates"

function M.minutesOf(hm)
	local h, m = hm:match("(%d+):(%d+)")
	return tonumber(h) * 60 + tonumber(m)
end

-- Monday to Friday.
function M.isWeekday()
	local wday = os.date("*t").wday -- 1 = Sunday, 7 = Saturday
	return wday ~= 1 and wday ~= 7
end

-- Today is listed in the workday-apps paused-dates file.
function M.pausedToday()
	local f = io.open(PAUSED, "r")
	if not f then
		return false
	end
	local today = os.date("%Y-%m-%d")
	for line in f:lines() do
		if line:match("^%s*(.-)%s*$") == today then
			f:close()
			return true
		end
	end
	f:close()
	return false
end

-- Monday to Friday and not a paused date.
function M.isWorkday()
	return M.isWeekday() and not M.pausedToday()
end

-- Returns a function that appends "<timestamp> <line>" to path. stamp is an os.date format.
function M.logger(path, stamp)
	return function(line)
		local f = io.open(path, "a")
		if f then
			f:write(os.date(stamp) .. line .. "\n")
			f:close()
		end
	end
end

-- Calls check() once after firstSeconds, every everySeconds, on wake and on unlock. The timers and
-- the watcher are stored on owner (timer, watcher, startTimer) so they are not garbage-collected.
function M.triggers(owner, everySeconds, firstSeconds, check)
	owner.timer = hs.timer.doEvery(everySeconds, function()
		check()
	end)
	owner.watcher = hs.caffeinate.watcher.new(function(event)
		if event == hs.caffeinate.watcher.systemDidWake or event == hs.caffeinate.watcher.screensDidUnlock then
			check()
		end
	end)
	owner.watcher:start()
	owner.startTimer = hs.timer.doAfter(firstSeconds, function()
		check()
	end)
end

return M
