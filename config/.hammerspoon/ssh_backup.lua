-- SSH backup: keeps an encrypted copy of ~/.ssh in a cloud-synced folder. It runs here
-- and not in launchd, because macOS refuses launchd jobs write access to that folder.
--
-- Settings come from ~/.config/ssh-backup.conf (KEY=VALUE lines): FPR (gpg recipient),
-- DEST (output file) and GPG (gpg binary, default /opt/homebrew/bin/gpg).
--
-- A run tars ~/.ssh, skips the upload when the tar hash matches the last backed-up one and DEST exists,
-- and otherwise encrypts the tar to DEST. Runs start 20 s after load, 10 s after the last
-- change in ~/.ssh (debounced), and hourly as a fallback because the pathwatcher has
-- proven unreliable. Only one run at a time: a trigger during a run queues one more.

local M = {}

local HOME = os.getenv("HOME")
local CONF = HOME .. "/.config/ssh-backup.conf"
local STATE_DIR = HOME .. "/.local/state/ssh-backup"
local SSH_DIR = HOME .. "/.ssh"
local LOG = HOME .. "/Library/Logs/ssh-backup.log"

local DEBOUNCE_SECONDS = 10
local FIRST_RUN_SECONDS = 20
local FALLBACK_SECONDS = 3600

local SCRIPT = [==[
set -o pipefail
FPR=$1 DEST=$2 GPG=$3
STATE_DIR="$HOME/.local/state/ssh-backup"
tmpdir=$(mktemp -d) || { echo "mktemp failed" >&2; exit 1; }
trap 'rm -rf "$tmpdir"; rm -f "$DEST.tmp"' EXIT
/usr/bin/tar -C "$HOME" --exclude .ssh/agent -cf "$tmpdir/ssh.tar" .ssh || { echo "tar failed" >&2; exit 1; }
new=$(shasum -a 256 "$tmpdir/ssh.tar" | cut -d' ' -f1)
[[ -n $new ]] || { echo "hash failed" >&2; exit 1; }
old=$(cat "$STATE_DIR/last-sha256" 2>/dev/null)
if [[ $new == "$old" && -s $DEST ]]; then
	echo unchanged
	exit 0
fi
"$GPG" --batch --yes --quiet --trust-model always --recipient "$FPR" --encrypt --output "$DEST.tmp" "$tmpdir/ssh.tar" \
	&& mv -f "$DEST.tmp" "$DEST" || { echo "gpg encrypt or move failed" >&2; exit 1; }
mkdir -p "$STATE_DIR" || { echo "state dir failed" >&2; exit 1; }
echo "$new" > "$STATE_DIR/last-sha256" || { echo "state write failed" >&2; exit 1; }
echo "backed up $(wc -c < "$DEST" | tr -d ' ') bytes"
]==]

local running = false
local pending = false
local conf = nil

local function log(line)
	local f = io.open(LOG, "a")
	if f then
		f:write(os.date("%Y-%m-%d %H:%M:%S ") .. line .. "\n")
		f:close()
	end
end

local function warn(text)
	log("WARN " .. text)
	print("ssh_backup: " .. text)
end

local function readConf()
	local f = io.open(CONF, "r")
	if not f then
		return nil, "config file missing"
	end
	local c = { GPG = "/opt/homebrew/bin/gpg" }
	for line in f:lines() do
		if not line:match("^%s*#") then
			local k, v = line:match("^%s*([%w_]+)%s*=%s*(.-)%s*$")
			if k and v ~= "" then
				c[k] = v
			end
		end
	end
	f:close()
	if not c.FPR then
		return nil, "FPR missing in config"
	end
	if not c.DEST then
		return nil, "DEST missing in config"
	end
	return c
end

local function firstLine(s)
	return ((s or ""):match("[^\n]+") or "")
end

function M.run()
	if running then
		pending = true
		return
	end
	running = true
	M.task = hs.task.new("/bin/zsh", function(exitCode, stdOut, stdErr)
		running = false
		if exitCode == 0 then
			log("ok: " .. firstLine(stdOut))
		else
			local reason = firstLine(stdErr)
			log("FAIL rc=" .. tostring(exitCode) .. ": " .. reason)
			hs.alert.show("ssh backup failed: " .. reason, 10)
		end
		if pending then
			pending = false
			M.run()
		end
	end, { "-f", "-c", SCRIPT, "_", conf.FPR, conf.DEST, conf.GPG })
	if not M.task:start() then
		running = false
		warn("could not start backup task")
	end
end

local function underAgent(path)
	return path:sub(1, #SSH_DIR + 7) == SSH_DIR .. "/agent/"
end

local function onChange(paths)
	local relevant = false
	for _, p in ipairs(paths) do
		if not underAgent(p) then
			relevant = true
			break
		end
	end
	if not relevant then
		return
	end
	if M.debounce then
		M.debounce:stop()
	end
	M.debounce = hs.timer.doAfter(DEBOUNCE_SECONDS, M.run)
end

function M.start()
	local c, reason = readConf()
	if not c then
		warn(reason)
		hs.alert.show("ssh backup: " .. reason, 10)
		return M
	end
	conf = c
	M.watcher = hs.pathwatcher.new(SSH_DIR, onChange)
	M.watcher:start()
	M.startTimer = hs.timer.doAfter(FIRST_RUN_SECONDS, M.run)
	M.timer = hs.timer.doEvery(FALLBACK_SECONDS, M.run)
	return M
end

return M
