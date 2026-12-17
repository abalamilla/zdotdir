#!/usr/bin/env bats
# Run: mise x bats@1.11.1 -- bats test/env/functions/followup.bats

setup() {
  FOLLOWUPS_FILE=$(mktemp -u)
  export FOLLOWUPS_FILE
  export FOLLOWUPS_TODAY=2026-11-20
  export FOLLOWUPS_NOW=2026-11-20T10:00:00
  export FOLLOWUPS_TERMINAL=print
  FUNCTIONS="$BATS_TEST_DIRNAME/../../../env/functions"
  HOOK="$BATS_TEST_DIRNAME/../../../config/.claude/scripts/followups-due.sh"
}

teardown() {
  rm -f "$FOLLOWUPS_FILE" "$FOLLOWUPS_FILE".*
}

followup() {
  zsh -fc 'fpath=("$1" $fpath); autoload -Uz followup; shift; followup "$@"' _ "$FUNCTIONS" "$@"
}

field() {
  jq -r --arg id "$1" ".followups[] | select(.id == \$id) | .$2" "$FOLLOWUPS_FILE"
}

queue() {
  cat >"$FOLLOWUPS_FILE" <<JSON
{"version":1,"followups":[
 {"id":"aaaaaa","due":"2026-11-25","title":"future","cwd":"/tmp","prompt":"p1","session_id":null,"status":"pending","created_at":"x","started_at":null,"done_at":null},
 {"id":"bbbbbb","due":"2026-11-18","title":"overdue one","cwd":"/tmp","prompt":"p2","session_id":null,"status":"pending","created_at":"x","started_at":null,"done_at":null},
 {"id":"cccccc","due":"2026-11-20","title":"today one","cwd":"/tmp","prompt":null,"session_id":"sess-1","status":"pending","created_at":"x","started_at":null,"done_at":null},
 {"id":"dddddd","due":"2026-11-10","title":"finished","cwd":"/tmp","prompt":"p4","session_id":null,"status":"done","created_at":"x","started_at":null,"done_at":"y"},
 {"id":"eeeeee","due":"2026-11-15","title":"old start","cwd":"/tmp","prompt":"p5","session_id":null,"status":"started","created_at":"x","started_at":"2026-11-19T09:00:00","done_at":null},
 {"id":"ffffff","due":"2026-11-15","title":"new start","cwd":"/tmp","prompt":"p6","session_id":null,"status":"started","created_at":"x","started_at":"2026-11-20T08:00:00","done_at":null}
]}
JSON
}

@test 'add with --handoff builds the prompt and creates the file' {
  run followup add --due 2026-12-01 --title 'ABC-1 recheck' --cwd /tmp --handoff notes/handoff.md
  [[ $status == 0 ]]
  [[ $output =~ ^[0-9a-f]{6}$ ]]
  [[ $(field "$output" prompt) == "Read notes/handoff.md and continue." ]]
  [[ $(field "$output" status) == pending ]]
  [[ $(field "$output" due) == 2026-12-01 ]]
  [[ $(field "$output" created_at) == 2026-11-20T10:00:00 ]]
  [[ $(jq .version "$FOLLOWUPS_FILE") == 1 ]]
}

@test 'add expands ~ in cwd and keeps a session id' {
  run followup add --due 2026-12-01 --title t --cwd '~/x' --session-id abc-123
  [[ $status == 0 ]]
  [[ $(field "$output" cwd) == "$HOME/x" ]]
  [[ $(field "$output" session_id) == abc-123 ]]
  [[ $(field "$output" prompt) == null ]]
}

@test 'add rejects a bad date' {
  run followup add --due 2026-02-30 --title t --cwd /tmp --prompt p
  [[ $status == 1 ]]
  [[ $output == *"not a date"* ]]
  [[ ! -e $FOLLOWUPS_FILE ]]
}

@test 'add rejects a past date' {
  run followup add --due 2026-11-19 --title t --cwd /tmp --prompt p
  [[ $status == 1 ]]
  [[ $output == *"in the past"* ]]
}

@test 'add rejects a missing target' {
  run followup add --due 2026-12-01 --title t --cwd /tmp
  [[ $status == 1 ]]
  [[ $output == *"at least one of"* ]]
}

@test 'add accepts tomorrow and +Nd' {
  run followup add --due tomorrow --title t --cwd /tmp --prompt p
  [[ $(field "$output" due) == 2026-11-21 ]]
  run followup add --due +10d --title t --cwd /tmp --prompt p
  [[ $(field "$output" due) == 2026-11-30 ]]
}

@test 'list sorts by due and hides done unless --all' {
  queue
  run followup list
  [[ $status == 0 ]]
  [[ ${#lines[@]} == 5 ]]
  [[ ${lines[0]} == "eeeeee  2026-11-15  started  old start" ]]
  [[ ${lines[4]} == "aaaaaa  2026-11-25  pending  future" ]]
  [[ $output != *finished* ]]
  run followup list --all
  [[ ${#lines[@]} == 6 ]]
  [[ ${lines[0]} == "dddddd  2026-11-10  done  finished" ]]
}

@test 'due lists overdue, today and not closed; skips future, done and fresh starts' {
  queue
  run followup due
  [[ $status == 0 ]]
  [[ ${#lines[@]} == 3 ]]
  [[ ${lines[0]} == "eeeeee  2026-11-15  not closed  old start" ]]
  [[ ${lines[1]} == "bbbbbb  2026-11-18  overdue  overdue one" ]]
  [[ ${lines[2]} == "cccccc  2026-11-20  due  today one" ]]
}

@test 'due exits 1 when nothing is due or there is no file' {
  run followup due
  [[ $status == 1 ]]
  followup add --due 2026-12-01 --title t --cwd /tmp --prompt p
  run followup due
  [[ $status == 1 ]]
  [[ -z $output ]]
}

@test 'start prints a kitten command and marks started' {
  queue
  run followup start bbbbbb
  [[ $status == 0 ]]
  [[ $output == *"launch --type=tab"* ]]
  [[ $output == *'--tab-title overdue\ one '* ]]
  [[ $output == *"--env FOLLOWUP_ID=bbbbbb"* ]]
  [[ $output == *"--env FOLLOWUP_PROMPT=p2"* ]]
  [[ $output == *'zsh -lic claude\ \"\$FOLLOWUP_PROMPT\"' ]]
  [[ $(field bbbbbb status) == started ]]
  [[ $(field bbbbbb started_at) == 2026-11-20T10:00:00 ]]
}

@test 'start without a prompt resumes the session' {
  queue
  run followup start cccccc
  [[ $status == 0 ]]
  [[ $output == *'zsh -lic claude\ --resume\ sess-1' ]]
  [[ $output != *FOLLOWUP_PROMPT* ]]
}

@test 'done marks the entry' {
  queue
  run followup done bbbbbb
  [[ $status == 0 ]]
  [[ $(field bbbbbb status) == done ]]
  [[ $(field bbbbbb done_at) == 2026-11-20T10:00:00 ]]
}

@test 'snooze resets to pending with a new due date' {
  queue
  run followup snooze eeeeee tomorrow
  [[ $status == 0 ]]
  [[ $(field eeeeee status) == pending ]]
  [[ $(field eeeeee due) == 2026-11-21 ]]
  [[ $(field eeeeee started_at) == null ]]
}

@test 'unknown id fails on stderr' {
  queue
  for sub in start done; do
    run followup $sub zzzzzz
    [[ $status == 1 ]]
    [[ $output == *"no such id"* ]]
  done
  run followup snooze zzzzzz tomorrow
  [[ $status == 1 ]]
}

@test 'no args prints usage' {
  run followup
  [[ $status == 0 ]]
  [[ $output == usage:* ]]
}

@test 'hook is silent without a file' {
  run bash "$HOOK"
  [[ $status == 0 ]]
  [[ -z $output ]]
}

@test 'hook is silent when nothing is due' {
  followup add --due 2026-12-01 --title t --cwd /tmp --prompt p
  run bash "$HOOK"
  [[ $status == 0 ]]
  [[ -z $output ]]
}

@test 'hook prints due entries' {
  queue
  run bash "$HOOK"
  [[ $status == 0 ]]
  [[ ${lines[0]} == "Follow-ups due (from ~/.claude/followups.json):" ]]
  [[ ${lines[1]} == "- 2026-11-15 old start [eeeeee, not closed]: p5" ]]
  [[ ${lines[2]} == "- 2026-11-18 overdue one [bbbbbb, pending]: p2" ]]
  [[ ${lines[3]} == "- 2026-11-20 today one [cccccc, pending]" ]]
  [[ $output != *"This session"* ]]
}

@test 'hook prints the FOLLOWUP_ID line when set' {
  queue
  FOLLOWUP_ID=ffffff run bash "$HOOK"
  [[ $status == 0 ]]
  [[ $output == *"This session was opened for follow-up ffffff; mark it done with: followup done ffffff"* ]]
}

@test 'hook exits 0 on invalid JSON' {
  echo 'not json' >"$FOLLOWUPS_FILE"
  run bash "$HOOK"
  [[ $status == 0 ]]
  [[ -z $output ]]
}
