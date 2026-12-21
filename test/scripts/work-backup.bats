#!/usr/bin/env bats

SCRIPT="$BATS_TEST_DIRNAME/../../scripts/work-backup.sh"

mkrepo() {
  git init -q "$1"
  git -C "$1" config user.email t@example.invalid
  git -C "$1" config user.name t
  git -C "$1" config commit.gpgsign false
  echo one >"$1/a.txt"
  git -C "$1" add a.txt
  git -C "$1" commit -q -m first
}

setup() {
  T=$(mktemp -d)
  mkrepo "$T/claude"
  mkrepo "$T/docs"
  mkdir -p "$T/out dir"
  printf '%s%s' "pass" "phrase-fake" >"$T/pw"
  write_conf 2
}

teardown() {
  rm -rf "$T"
}

write_conf() {
  cat >"$T/conf" <<CONF
# test config
CLAUDE_DIR=$T/claude
DOCS_DIR=$T/docs
OUT_DIR=$T/out dir
KEYCHAIN_SERVICE=unused-service
KEEP=$1
CONF
}

backup() {
  run bash "$SCRIPT" --config "$T/conf" --state-dir "$T/state" --passphrase-cmd "cat $T/pw" "$@"
}

decrypt() {
  gpg --batch --quiet --pinentry-mode loopback --passphrase-file "$T/pw" --decrypt "$1"
}

@test 'success writes a decryptable archive with exactly three members' {
  echo changed >>"$T/docs/a.txt"
  echo fresh >"$T/docs/new.txt"
  backup --date 2026-01-01
  [ "$status" -eq 0 ]
  f="$T/out dir/work-backup-2026-01-01.tar.gz.gpg"
  [ -f "$f" ]
  names=$(decrypt "$f" | tar -tzf - | sort | tr '\n' ' ')
  [ "$names" = "claude.bundle docs-files.tar docs.bundle " ]
  mkdir "$T/x"
  decrypt "$f" | tar -xzf - -C "$T/x"
  tar -tf "$T/x/docs-files.tar" | grep -qx 'docs/new.txt'
  tar -xOf "$T/x/docs-files.tar" docs/a.txt | grep -qx changed
  git bundle verify "$T/x/claude.bundle"
  grep -q ' ok work-backup-2026-01-01.tar.gz.gpg [0-9]' "$T/state/last-result"
  [ -z "$(ls "$T"/out\ dir/*.tmp 2>/dev/null)" ]
}

@test 'rotation keeps the newest KEEP backups and leaves other files alone' {
  echo keepme >"$T/out dir/notes.txt"
  backup --date 2026-01-01
  backup --date 2026-01-02
  backup --date 2026-01-03
  [ "$status" -eq 0 ]
  [ ! -e "$T/out dir/work-backup-2026-01-01.tar.gz.gpg" ]
  [ -e "$T/out dir/work-backup-2026-01-02.tar.gz.gpg" ]
  [ -e "$T/out dir/work-backup-2026-01-03.tar.gz.gpg" ]
  [ -e "$T/out dir/notes.txt" ]
}

@test 'missing OUT_DIR fails, records FAILED and leaves no staging or tmp files' {
  rmdir "$T/out dir"
  tmproot=${TMPDIR:-/tmp}
  before=$(ls "$tmproot" | wc -l)
  backup --date 2026-01-01
  [ "$status" -ne 0 ]
  [ ! -e "$T/out dir" ]
  grep -q ' FAILED OUT_DIR does not exist' "$T/state/last-result"
  after=$(ls "$tmproot" | wc -l)
  [ "$before" -eq "$after" ]
}

@test 'failure after staging leaves no staging dir and no tmp file' {
  git init -q "$T/empty"
  sed -i.bak "s|^CLAUDE_DIR=.*|CLAUDE_DIR=$T/empty|" "$T/conf"
  tmproot=${TMPDIR:-/tmp}
  before=$(ls "$tmproot" | wc -l)
  backup --date 2026-01-01
  [ "$status" -ne 0 ]
  grep -q ' FAILED claude bundle failed' "$T/state/last-result"
  [ -z "$(ls "$T/out dir")" ]
  [ "$before" -eq "$(ls "$tmproot" | wc -l)" ]
}

@test 'empty passphrase fails' {
  printf '' >"$T/pw"
  backup --date 2026-01-01
  [ "$status" -ne 0 ]
  grep -q ' FAILED passphrase is empty' "$T/state/last-result"
}
