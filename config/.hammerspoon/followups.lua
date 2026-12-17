-- Follow-ups: ask when a dated follow-up is due and open its Claude session in a kitty tab.
-- Terms are defined in GLOSSARY.md.
--
-- The queue (~/.claude/followups.json) is written by the followup shell function
-- (env/functions/followup). A check runs 5 seconds after load, every 5 minutes, on wake and
-- on unlock, only on workdays (Monday to Friday, not a workday-apps paused date), and not while a
-- dialog is open or a snooze is pending.
--
-- A follow-up with a time ("at") is shown once that time has passed on its date (or later), at any
-- hour. One without a time is shown only between 08:00 and 20:00.
--
-- Manual check: hyper+F (bound in init.lua) shows every due follow-up, skipping the workday,
-- paused date and time window and the snooze.

local M = {}

local HOME = os.getenv("HOME")
local QUEUE = HOME .. "/.claude/followups.json"
local LOG = HOME .. "/Library/Logs/followups.log"
local FUNCTIONS = HOME .. "/zdotdir/env/functions"
local PATH = "/usr/bin:/bin:/usr/sbin:/sbin:/opt/homebrew/bin:/usr/local/bin:/Applications/kitty.app/Contents/MacOS"

local CHECK_FROM = "08:00"
local CHECK_UNTIL = "20:00"
local CHECK_EVERY = 5 * 60
local SNOOZE_MINUTES = 60
local DIALOG_SECONDS = 300
local NOT_CLOSED_HOURS = 24

local PAUSED = (os.getenv("WORKDAY_APPS_STATE_DIR") or (HOME .. "/.local/state/workday-apps")) .. "/paused-dates"

local asking = false -- a dialog is up
local snoozed = false -- a snooze timer is pending

local function minutesOf(hm)
	local h, m = hm:match("(%d+):(%d+)")
	return tonumber(h) * 60 + tonumber(m)
end

local function pausedToday()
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

local function log(line)
	local f = io.open(LOG, "a")
	if f then
		f:write(os.date("%Y-%m-%d %H:%M ") .. line .. "\n")
		f:close()
	end
end

-- Entries that need attention: pending and due (a date before today, or today with no time or a
-- time that has passed), or started more than NOT_CLOSED_HOURS ago.
local function dueEntries()
	local data = hs.json.read(QUEUE)
	if type(data) ~= "table" or type(data.followups) ~= "table" then
		return {}
	end
	local today = os.date("%Y-%m-%d")
	local hm = os.date("%H:%M")
	local cutoff = os.date("%Y-%m-%dT%H:%M:%S", os.time() - NOT_CLOSED_HOURS * 3600)
	local due = {}
	for _, e in ipairs(data.followups) do
		local hasAt = type(e.at) == "string" and e.at ~= ""
		if e.status == "pending" and e.due and (e.due < today or (e.due == today and (not hasAt or e.at <= hm))) then
			e.mark = e.due < today and "overdue" or nil
			table.insert(due, e)
		elseif e.status == "started" and e.started_at and e.started_at < cutoff then
			e.mark = "not closed"
			table.insert(due, e)
		end
	end
	table.sort(due, function(a, b)
		return a.due < b.due
	end)
	return due
end

-- Run the followup function. No login shell: sourcing the profile is blocked outside kitty.
local function runCli(args, done)
	local taskArgs = {
		"-fc",
		'fpath=("$1" $fpath); autoload -Uz followup; shift; followup "$@"',
		"_",
		FUNCTIONS,
	}
	for _, a in ipairs(args) do
		table.insert(taskArgs, a)
	end
	local task = hs.task.new("/bin/zsh", function(exitCode, stdOut, stdErr)
		local text = ((stdOut or "") .. (stdErr or "")):gsub("%s+$", "")
		log("followup " .. table.concat(args, " ") .. ": exit " .. exitCode .. (text ~= "" and (" " .. text) or ""))
		if done then
			done(exitCode)
		end
	end, taskArgs)
	task:setEnvironment({ PATH = PATH, HOME = HOME, USER = os.getenv("USER") or "", LANG = "en_US.UTF-8" })
	M.tasks = M.tasks or {}
	table.insert(M.tasks, task) -- keep a reference until it answers
	task:start()
end

local function escape(s)
	return (s:gsub("\\", "\\\\"):gsub('"', '\\"'))
end

local function ask(entries)
	asking = true
	local lines = {}
	for _, e in ipairs(entries) do
		local when = e.due .. ((type(e.at) == "string" and e.at ~= "") and (" " .. e.at) or "")
		table.insert(lines, "- " .. e.title .. " (due " .. when .. (e.mark and (", " .. e.mark) or "") .. ")")
	end
	local script = string.format(
		'display dialog "%s" with title "Follow-ups due" '
			.. 'buttons {"Tomorrow", "Snooze 1h", "Start"} default button "Start" giving up after %d',
		escape(table.concat(lines, "\n")),
		DIALOG_SECONDS
	)
	local function snooze(reason)
		log("snoozed " .. SNOOZE_MINUTES .. " min (" .. reason .. ")")
		snoozed = true
		M.snoozeTimer = hs.timer.doAfter(SNOOZE_MINUTES * 60, function()
			snoozed = false
			M.check()
		end)
	end
	M.dialogTask = hs.task.new("/usr/bin/osascript", function(exitCode, stdOut, stdErr)
		asking = false
		local out = stdOut or ""
		if exitCode ~= 0 then
			log("dialog failed (" .. (stdErr or ""):gsub("%s+$", "") .. ")")
			snooze("dialog failed")
		elseif out:find("gave up:true", 1, true) then
			snooze("no answer")
		elseif out:find("Snooze 1h", 1, true) then
			snooze("button")
		elseif out:find("Tomorrow", 1, true) then
			for _, e in ipairs(entries) do
				log("tomorrow: " .. e.id .. " " .. e.title)
				runCli({ "snooze", e.id, "tomorrow" })
			end
		else
			for _, e in ipairs(entries) do
				log("start: " .. e.id .. " " .. e.title)
				runCli({ "start", e.id })
			end
		end
	end, { "-e", script })
	M.dialogTask:start()
end

-- manual: true from the hotkey; skips the workday, paused date and time window and the snooze.
function M.check(manual)
	if not manual then
		local wday = os.date("*t").wday -- 1 = Sunday, 7 = Saturday
		if wday == 1 or wday == 7 or pausedToday() then
			return
		end
		if asking or snoozed then
			return
		end
	elseif asking then
		return
	end
	local entries = dueEntries()
	if not manual then
		local now = minutesOf(os.date("%H:%M"))
		if now < minutesOf(CHECK_FROM) or now >= minutesOf(CHECK_UNTIL) then
			local timed = {}
			for _, e in ipairs(entries) do
				if type(e.at) == "string" and e.at ~= "" then
					table.insert(timed, e)
				end
			end
			entries = timed
		end
	end
	if #entries == 0 then
		if manual then
			hs.alert.show("No follow-ups due", 3)
		end
		return
	end
	log("due: " .. #entries .. (manual and " (manual)" or ""))
	ask(entries)
end

function M.start()
	M.timer = hs.timer.doEvery(CHECK_EVERY, function()
		M.check()
	end)
	M.watcher = hs.caffeinate.watcher.new(function(event)
		if event == hs.caffeinate.watcher.systemDidWake or event == hs.caffeinate.watcher.screensDidUnlock then
			M.check()
		end
	end)
	M.watcher:start()
	M.startTimer = hs.timer.doAfter(5, function()
		M.check()
	end)
	return M
end

return M
