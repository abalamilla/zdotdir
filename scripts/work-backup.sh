#!/usr/bin/env bash
# Daily encrypted backup of two git repos (a bundle of each, plus a tar of the docs
# working tree) into one symmetric gpg file in a cloud-synced folder.
#
#   work-backup.sh [--config FILE] [--state-dir DIR] [--passphrase-cmd CMD] [--date YYYY-MM-DD]
#
# Settings come from a KEY=VALUE config file (default ~/.config/work-backup.conf), never sourced:
#   CLAUDE_DIR  git repo bundled as claude.bundle
#   DOCS_DIR    git repo bundled as docs.bundle, its working files tarred as docs-files.tar
#   OUT_DIR     existing folder that receives work-backup-YYYY-MM-DD.tar.gz.gpg
#   KEYCHAIN_SERVICE  keychain item holding the passphrase (used by the default --passphrase-cmd)
#   KEEP        number of newest backups to keep in OUT_DIR
#
# The result of the last run is one line in STATE_DIR/last-result.
set -euo pipefail

export PATH="/usr/bin:/bin:/usr/sbin:/sbin:/opt/homebrew/bin:/usr/local/bin:$PATH"

CONFIG="$HOME/.config/work-backup.conf"
STATE_DIR="$HOME/.local/state/work-backup"
PASSPHRASE_CMD=""
DATE=$(date +%Y-%m-%d)

while (($#)); do
	case $1 in
	--config) CONFIG=${2:?--config needs a value}; shift 2 ;;
	--state-dir) STATE_DIR=${2:?--state-dir needs a value}; shift 2 ;;
	--passphrase-cmd) PASSPHRASE_CMD=${2:?--passphrase-cmd needs a value}; shift 2 ;;
	--date) DATE=${2:?--date needs a value}; shift 2 ;;
	*) echo "unknown argument: $1" >&2; exit 2 ;;
	esac
done

STAGING=""
OUT_TMP=""
REASON=""
RESULT=""

log() { printf '%s %s\n' "$(date '+%Y-%m-%d %H:%M:%S')" "$*"; }

fail() {
	REASON=$1
	echo "work-backup: $1" >&2
	exit 1
}

finish() {
	local rc=$?
	trap - EXIT ERR
	[[ -n $STAGING ]] && rm -rf "$STAGING"
	[[ -n $OUT_TMP ]] && rm -f "$OUT_TMP"
	mkdir -p "$STATE_DIR" 2>/dev/null || true
	if ((rc == 0)); then
		[[ -n $RESULT ]] && echo "$(date '+%Y-%m-%d %H:%M') ok $RESULT" >"$STATE_DIR/last-result"
	else
		echo "$(date '+%Y-%m-%d %H:%M') FAILED ${REASON:-unexpected error (exit $rc)}" >"$STATE_DIR/last-result"
	fi
	exit "$rc"
}
trap finish EXIT
trap 'REASON=${REASON:-"command failed at line $LINENO"}' ERR

[[ -f $CONFIG ]] || fail "config file not found: $CONFIG"

CLAUDE_DIR="" DOCS_DIR="" OUT_DIR="" KEYCHAIN_SERVICE="" KEEP=""
while IFS= read -r line || [[ -n $line ]]; do
	[[ $line =~ ^[[:space:]]*(#|$) ]] && continue
	[[ $line =~ ^[[:space:]]*([A-Z_]+)[[:space:]]*=[[:space:]]*(.*[^[:space:]])?[[:space:]]*$ ]] || continue
	key=${BASH_REMATCH[1]}
	val=${BASH_REMATCH[2]:-}
	case $key in
	CLAUDE_DIR) CLAUDE_DIR=$val ;;
	DOCS_DIR) DOCS_DIR=$val ;;
	OUT_DIR) OUT_DIR=$val ;;
	KEYCHAIN_SERVICE) KEYCHAIN_SERVICE=$val ;;
	KEEP) KEEP=$val ;;
	esac
done <"$CONFIG"

[[ -n $CLAUDE_DIR ]] || fail "CLAUDE_DIR missing in config"
[[ -n $DOCS_DIR ]] || fail "DOCS_DIR missing in config"
[[ -n $OUT_DIR ]] || fail "OUT_DIR missing in config"
[[ -n $KEEP ]] || fail "KEEP missing in config"
[[ $KEEP =~ ^[1-9][0-9]*$ ]] || fail "KEEP must be a positive integer"
if [[ -z $PASSPHRASE_CMD ]]; then
	[[ -n $KEYCHAIN_SERVICE ]] || fail "KEYCHAIN_SERVICE missing in config"
fi
[[ $DATE =~ ^[0-9]{4}-[0-9]{2}-[0-9]{2}$ ]] || fail "bad --date: $DATE"

GIT=$(command -v git) || fail "git not found"
GPG=$(command -v gpg || true)
[[ -n $GPG ]] || GPG=/opt/homebrew/bin/gpg
[[ -x $GPG ]] || fail "gpg not found"
TAR=/usr/bin/tar

git -C "$CLAUDE_DIR" rev-parse --git-dir >/dev/null 2>&1 || fail "CLAUDE_DIR is not a git repo: $CLAUDE_DIR"
git -C "$DOCS_DIR" rev-parse --git-dir >/dev/null 2>&1 || fail "DOCS_DIR is not a git repo: $DOCS_DIR"
[[ -d $OUT_DIR ]] || fail "OUT_DIR does not exist: $OUT_DIR"

if [[ -n $PASSPHRASE_CMD ]]; then
	PASS=$(bash -c "$PASSPHRASE_CMD") || fail "passphrase command failed"
else
	PASS=$(security find-generic-password -s "$KEYCHAIN_SERVICE" -w) || fail "passphrase lookup failed"
fi
[[ -n $PASS ]] || fail "passphrase is empty"

STAGING=$(mktemp -d)
chmod 700 "$STAGING"
FINAL="work-backup-$DATE.tar.gz.gpg"
OUT_TMP="$OUT_DIR/$FINAL.tmp"
NAMES=$'claude.bundle\ndocs-files.tar\ndocs.bundle'

log "bundling claude repo"
"$GIT" -C "$CLAUDE_DIR" bundle create "$STAGING/claude.bundle" --all >/dev/null 2>&1 || fail "claude bundle failed"
"$GIT" bundle verify "$STAGING/claude.bundle" >/dev/null 2>&1 || fail "claude bundle verify failed"

log "bundling docs repo"
"$GIT" -C "$DOCS_DIR" bundle create "$STAGING/docs.bundle" --all >/dev/null 2>&1 || fail "docs bundle failed"
"$GIT" bundle verify "$STAGING/docs.bundle" >/dev/null 2>&1 || fail "docs bundle verify failed"

log "archiving docs files"
(
	cd "$DOCS_DIR"
	git ls-files -co --exclude-standard -z |
		while IFS= read -r -d '' f; do
			if [[ -e $f || -L $f ]]; then printf '%s\0' "$f"; fi
		done |
		"$TAR" --null -T - -s ',^,docs/,' -cf "$STAGING/docs-files.tar"
) || fail "docs files archive failed"

log "encrypting"
"$TAR" -czf - -C "$STAGING" claude.bundle docs.bundle docs-files.tar |
	"$GPG" --batch --yes --quiet --pinentry-mode loopback --passphrase-fd 3 --symmetric \
		--cipher-algo AES256 --s2k-mode 3 --s2k-digest-algo SHA512 --s2k-count 65011712 \
		--compress-algo none -o "$OUT_TMP" 3< <(printf '%s' "$PASS") || fail "encryption failed"

log "verifying"
listing=$("$GPG" --batch --quiet --pinentry-mode loopback --passphrase-fd 3 --decrypt "$OUT_TMP" 3< <(printf '%s' "$PASS") |
	"$TAR" -tzf - | sort) || fail "verification failed: cannot decrypt or list"
[[ $listing == "$NAMES" ]] || fail "verification failed: unexpected archive contents"

mv -f "$OUT_TMP" "$OUT_DIR/$FINAL" || fail "move into OUT_DIR failed"
OUT_TMP=""
SIZE=$(wc -c <"$OUT_DIR/$FINAL" | tr -d ' ')
RESULT="$FINAL $SIZE"

log "rotating, keeping $KEEP"
backups=()
for f in "$OUT_DIR"/work-backup-????-??-??.tar.gz.gpg; do
	[[ -f $f ]] && backups+=("$f")
done
total=${#backups[@]}
if ((total > KEEP)); then
	for ((i = 0; i < total - KEEP; i++)); do
		rm -f "${backups[i]}"
		log "removed $(basename "${backups[i]}")"
	done
fi

log "ok $FINAL $SIZE bytes"
