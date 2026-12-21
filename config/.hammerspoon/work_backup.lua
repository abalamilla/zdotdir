-- Work backup: a daily encrypted backup of two git repos into a cloud-synced folder, made by
-- scripts/work-backup.sh. It runs here and not in launchd, because macOS refuses launchd jobs
-- access to ~/Documents and to that folder; child processes of Hammerspoon inherit its access.
--
-- Auto run: Monday to Friday, once a day, at or after 17:10. A check runs 8 seconds after load,
-- every 5 minutes, on wake and on unlock, so a day missed at 17:10 is caught up later the same day
-- and never the next one. The workday-apps paused dates are ignored. The date of the last run
-- start is kept in ~/.local/state/work-backup/last-run, so a failed auto run is not repeated by
-- itself: retry it with hyper+B.
--
-- Manual run: hyper+B (bound in init.lua) runs any time and skips the schedule guards.
--
-- A failure shows a dialog (Dismiss / Retry now) that stays until clicked. The same alert shows on load when the last
-- result (last-result, written by the script) says FAILED.

local scheduler = require("scheduler")

local M = {}

local HOME = os.getenv("HOME")
local STATE_DIR = HOME .. "/.local/state/work-backup"
local MARKER = STATE_DIR .. "/last-run"
local RESULT = STATE_DIR .. "/last-result"
local LOG = HOME .. "/Library/Logs/work-backup.log"
local SCRIPT = HOME .. "/zdotdir/scripts/work-backup.sh"
local PATH = "/usr/bin:/bin:/usr/sbin:/sbin:/opt/homebrew/bin:/usr/local/bin"

local RUN_FROM = "17:10"
local CHECK_EVERY = 5 * 60
local FIRST_CHECK_SECONDS = 8

local running = false
local log = scheduler.logger(LOG, "%Y-%m-%d %H:%M:%S ")

local function readFile(path)
	local f = io.open(path, "r")
	if not f then
		return nil
	end
	local text = f:read("*a")
	f:close()
	return text
end

local function lastRunDate()
	local text = readFile(MARKER)
	return text and text:match("%d%d%d%d%-%d%d%-%d%d")
end

local function writeMarker()
	os.execute("/bin/mkdir -p '" .. STATE_DIR .. "'")
	local f = io.open(MARKER, "w")
	if f then
		f:write(os.date("%Y-%m-%d") .. "\n")
		f:close()
	end
end

local function escape(s)
	return (s:gsub("\\", "\\\\"):gsub('"', '\\"'))
end

-- A dialog that stays until clicked; only one at a time. "Retry now" runs a manual backup.
local function failureDialog(text)
	if M.dialogTask and M.dialogTask:isRunning() then
		return
	end
	local script = string.format(
		'display dialog "%s" with title "Work backup" buttons {"Dismiss", "Retry now"} '
			.. 'default button "Retry now" with icon caution',
		escape(text)
	)
	M.dialogTask = hs.task.new("/usr/bin/osascript", function(exitCode, stdOut)
		if exitCode == 0 and (stdOut or ""):find("Retry now", 1, true) then
			M.run(true)
		end
	end, { "-e", script })
	if not M.dialogTask:start() then
		log("WARN could not open failure dialog")
	end
end

local function readableSize(bytes)
	if bytes >= 1024 * 1024 then
		return string.format("%.1f MB", bytes / 1024 / 1024)
	end
	return string.format("%.0f KB", bytes / 1024)
end

local function firstLine(s)
	return ((s or ""):match("[^\n]+") or "")
end

function M.run(manual)
	if running then
		if manual then
			hs.alert.show("work backup already running", 3)
		end
		return
	end
	running = true
	writeMarker()
	log("start" .. (manual and " (manual)" or ""))
	if manual then
		hs.alert.show("work backup started", 3)
	end
	M.task = hs.task.new("/bin/bash", function(exitCode, stdOut, stdErr)
		running = false
		for _, out in ipairs({ stdOut or "", stdErr or "" }) do
			for line in out:gmatch("[^\n]+") do
				log(line)
			end
		end
		log("exit " .. tostring(exitCode))
		if exitCode == 0 then
			local bytes = (readFile(RESULT) or ""):match(" ok %S+ (%d+)")
			if manual then
				hs.alert.show("work backup done" .. (bytes and (", " .. readableSize(tonumber(bytes))) or ""), 4)
			end
		else
			local reason = (readFile(RESULT) or ""):match("FAILED (.-)\n") or firstLine(stdErr)
			failureDialog("work backup failed: " .. reason)
		end
	end, { SCRIPT })
	M.task:setEnvironment({ PATH = PATH, HOME = HOME, USER = os.getenv("USER") or "", LANG = "en_US.UTF-8" })
	if not M.task:start() then
		running = false
		log("WARN could not start backup task")
		failureDialog("work backup failed: could not start the task")
	end
end

function M.check()
	if running or not scheduler.isWeekday() then
		return
	end
	if scheduler.minutesOf(os.date("%H:%M")) < scheduler.minutesOf(RUN_FROM) then
		return
	end
	if lastRunDate() == os.date("%Y-%m-%d") then
		return
	end
	M.run(false)
end

local function alertLastFailure()
	local date, reason = (readFile(RESULT) or ""):match("^(%d%d%d%d%-%d%d%-%d%d) %d%d:%d%d FAILED ([^\n]*)")
	if date then
		failureDialog("last work backup failed on " .. date .. ": " .. reason)
	end
end

function M.start()
	alertLastFailure()
	scheduler.triggers(M, CHECK_EVERY, FIRST_CHECK_SECONDS, M.check)
	return M
end

return M
