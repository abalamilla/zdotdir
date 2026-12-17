#!/usr/bin/env bats
# Run: mise x bats@1.11.1 -- bats test/env/functions/followup.bats
bats_require_minimum_version 1.5.0

setup() {
  FOLLOWUPS_FILE=$(mktemp -u)
  export FOLLOWUPS_FILE
  export FOLLOWUPS_TODAY=2026-11-20
  export FOLLOWUPS_NOW=2026-11-20T10:00:00
  export FOLLOWUPS_TERMINAL=print
  WORKDAY_APPS_STATE_DIR=$(mktemp -d)
  export WORKDAY_APPS_STATE_DIR
  FUNCTIONS="$BATS_TEST_DIRNAME/../../../env/functions"
  HOOK="$BATS_TEST_DIRNAME/../../../config/.claude/scripts/followups-due.sh"
}

teardown() {
  rm -f "$FOLLOWUPS_FILE" "$FOLLOWUPS_FILE".*
  rm -rf "$WORKDAY_APPS_STATE_DIR"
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

@test 'add without --cwd uses WORK_DIR' {
  local d
  d=$(mktemp -d)
  WORK_DIR=$d run followup add --due 2026-12-01 --title t --prompt p
  [[ $status == 0 ]]
  [[ $(field "$output" cwd) == "$d" ]]
  rm -rf "$d"
}

@test 'add without --cwd or WORK_DIR uses the current directory' {
  local d
  d=$(mktemp -d)
  cd "$d"
  unset WORK_DIR
  run followup add --due 2026-12-01 --title t --prompt p
  [[ $status == 0 ]]
  [[ $(field "$output" cwd) == "$PWD" ]]
  cd /
  rm -rf "$d"
}

@test 'an explicit --cwd wins over WORK_DIR' {
  local d
  d=$(mktemp -d)
  WORK_DIR=$d run followup add --due 2026-12-01 --title t --cwd /tmp --prompt p
  [[ $status == 0 ]]
  [[ $(field "$output" cwd) == /tmp ]]
  rm -rf "$d"
}

@test 'add rejects missing required flags' {
  run followup add --title t --prompt p
  [[ $status == 1 ]]
  [[ $output == *"add needs --due and --title"* ]]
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
  FOLLOWUPS_TODAY=2026-11-18 run followup add --due tomorrow --title t --cwd /tmp --prompt p
  [[ $(field "$output" due) == 2026-11-19 ]]
  run followup add --due +10d --title t --cwd /tmp --prompt p
  [[ $(field "$output" due) == 2026-11-30 ]]
}

@test 'list sorts by due and hides done unless --all' {
  queue
  run followup list
  [[ $status == 0 ]]
  [[ ${#lines[@]} == 5 ]]
  [[ ${lines[0]} == "eeeeee  2026-11-15  --:--  started  old start" ]]
  [[ ${lines[4]} == "aaaaaa  2026-11-25  --:--  pending  future" ]]
  [[ $output != *finished* ]]
  run followup list --all
  [[ ${#lines[@]} == 6 ]]
  [[ ${lines[0]} == "dddddd  2026-11-10  --:--  done  finished" ]]
}

@test 'due lists overdue, today and not closed; skips future, done and fresh starts' {
  queue
  run followup due
  [[ $status == 0 ]]
  [[ ${#lines[@]} == 3 ]]
  [[ ${lines[0]} == "eeeeee  2026-11-15  --:--  not closed  old start" ]]
  [[ ${lines[1]} == "bbbbbb  2026-11-18  --:--  overdue  overdue one" ]]
  [[ ${lines[2]} == "cccccc  2026-11-20  --:--  due  today one" ]]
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
  [[ $(field eeeeee due) == 2026-11-23 ]]
  [[ $(field eeeeee started_at) == null ]]
}

@test 'add moves a Saturday due date to Monday with a note' {
  run --separate-stderr followup add --due 2026-11-21 --title t --cwd /tmp --prompt p
  [[ $status == 0 ]]
  [[ $(field "$output" due) == 2026-11-23 ]]
  [[ $stderr == "followup: 2026-11-21 is a Saturday, moved to 2026-11-23" ]]
}

@test 'add moves a Sunday due date to Monday with a note' {
  run --separate-stderr followup add --due 2026-11-22 --title t --cwd /tmp --prompt p
  [[ $status == 0 ]]
  [[ $(field "$output" due) == 2026-11-23 ]]
  [[ $stderr == "followup: 2026-11-22 is a Sunday, moved to 2026-11-23" ]]
}

@test 'tomorrow from a Friday becomes Monday' {
  run --separate-stderr followup add --due tomorrow --title t --cwd /tmp --prompt p
  [[ $(field "$output" due) == 2026-11-23 ]]
  [[ $stderr == *"is a Saturday, moved to 2026-11-23" ]]
}

@test '+1d from a Friday becomes Monday' {
  run followup add --due +1d --title t --cwd /tmp --prompt p
  [[ $(field "${lines[-1]}" due) == 2026-11-23 ]]
}

@test 'a weekday due date is unchanged and silent' {
  run --separate-stderr followup add --due 2026-11-24 --title t --cwd /tmp --prompt p
  [[ $(field "$output" due) == 2026-11-24 ]]
  [[ -z $stderr ]]
}

@test 'snooze to a Sunday becomes Monday' {
  queue
  run followup snooze eeeeee 2026-11-22
  [[ $status == 0 ]]
  [[ $(field eeeeee due) == 2026-11-23 ]]
}

@test 'a paused date moves to the next workday with a note' {
  echo 2026-11-24 >"$WORKDAY_APPS_STATE_DIR/paused-dates"
  run --separate-stderr followup add --due 2026-11-24 --title t --cwd /tmp --prompt p
  [[ $(field "$output" due) == 2026-11-25 ]]
  [[ $stderr == "followup: 2026-11-24 is a paused date, moved to 2026-11-25" ]]
}

@test 'a paused Friday moves to Monday' {
  echo 2026-11-27 >"$WORKDAY_APPS_STATE_DIR/paused-dates"
  run --separate-stderr followup add --due 2026-11-27 --title t --cwd /tmp --prompt p
  [[ $(field "$output" due) == 2026-11-30 ]]
  [[ $stderr == "followup: 2026-11-27 is a paused date, moved to 2026-11-30" ]]
}

@test 'a paused Monday after a weekend date moves to Tuesday' {
  echo 2026-11-23 >"$WORKDAY_APPS_STATE_DIR/paused-dates"
  run --separate-stderr followup add --due 2026-11-21 --title t --cwd /tmp --prompt p
  [[ $(field "$output" due) == 2026-11-24 ]]
  [[ $stderr == "followup: 2026-11-21 is a Saturday, moved to 2026-11-24" ]]
}

@test 'a missing paused-dates file changes nothing' {
  run --separate-stderr followup add --due 2026-11-24 --title t --cwd /tmp --prompt p
  [[ $(field "$output" due) == 2026-11-24 ]]
  [[ -z $stderr ]]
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

add_timed() {
  jq --arg id "$1" --arg due "$2" --arg at "$3" '.followups += [{id: $id, due: $due, at: $at, title: ("timed " + $id), cwd: "/tmp", prompt: "pt", session_id: null, status: "pending", created_at: "x", started_at: null, done_at: null}]' "$FOLLOWUPS_FILE" >"$FOLLOWUPS_FILE.new"
  mv "$FOLLOWUPS_FILE.new" "$FOLLOWUPS_FILE"
}

@test 'add stores --at, null when not given' {
  run followup add --due 2026-12-01 --title t --cwd /tmp --prompt p --at 09:30
  [[ $status == 0 ]]
  [[ $(field "$output" at) == 09:30 ]]
  run followup add --due 2026-12-01 --title t --cwd /tmp --prompt p
  [[ $(field "$output" at) == null ]]
}

@test 'add rejects a bad --at' {
  for bad in 24:00 9:5 ab:cd 12:60 9:30; do
    run followup add --due 2026-12-01 --title t --cwd /tmp --prompt p --at "$bad"
    [[ $status == 1 ]]
    [[ $output == *"not a time"* ]]
  done
  [[ ! -e $FOLLOWUPS_FILE ]]
}

@test 'a timed entry today is not due before its time and due from it' {
  followup add --due 2026-11-20 --title t --cwd /tmp --prompt p --at 14:30
  FOLLOWUPS_NOW=2026-11-20T14:29:59 run followup due
  [[ $status == 1 ]]
  FOLLOWUPS_NOW=2026-11-20T14:30:00 run followup due
  [[ $status == 0 ]]
  [[ $output == *"  2026-11-20  14:30  due  t" ]]
  FOLLOWUPS_NOW=2026-11-20T18:00:00 run followup due
  [[ $status == 0 ]]
}

@test 'an untimed entry today is due all day' {
  followup add --due 2026-11-20 --title t --cwd /tmp --prompt p
  FOLLOWUPS_NOW=2026-11-20T00:01:00 run followup due
  [[ $status == 0 ]]
  [[ $output == *"  2026-11-20  --:--  due  t" ]]
}

@test 'a past-date timed entry is due regardless of time' {
  queue
  add_timed tttttt 2026-11-18 23:59
  FOLLOWUPS_NOW=2026-11-20T00:01:00 run followup due
  [[ $output == *"tttttt  2026-11-18  23:59  overdue  timed tttttt"* ]]
}

@test 'a future timed entry is not due' {
  queue
  add_timed tttttt 2026-11-25 00:00
  run followup due
  [[ $output != *tttttt* ]]
}

@test 'list shows the time column' {
  queue
  add_timed tttttt 2026-11-26 08:15
  run followup list
  [[ ${lines[-1]} == "tttttt  2026-11-26  08:15  pending  timed tttttt" ]]
}

@test 'snooze keeps the time, --at replaces it, in either position' {
  followup add --due 2026-11-20 --title t --cwd /tmp --prompt p --at 09:30
  local id
  id=$(jq -r '.followups[0].id' "$FOLLOWUPS_FILE")
  run followup snooze "$id" 2026-11-24
  [[ $status == 0 ]]
  [[ $(field "$id" at) == 09:30 ]]
  [[ $(field "$id" due) == 2026-11-24 ]]
  run followup snooze "$id" 2026-11-25 --at 16:45
  [[ $status == 0 ]]
  [[ $(field "$id" at) == 16:45 ]]
  run followup snooze "$id" --at 07:05 2026-11-26
  [[ $status == 0 ]]
  [[ $(field "$id" at) == 07:05 ]]
  [[ $(field "$id" due) == 2026-11-26 ]]
}

@test 'snooze rejects a bad --at and leaves the entry alone' {
  queue
  run followup snooze bbbbbb 2026-11-24 --at 25:00
  [[ $status == 1 ]]
  [[ $(field bbbbbb due) == 2026-11-18 ]]
}

@test 'snooze without an at still leaves an untimed entry untimed' {
  queue
  run followup snooze bbbbbb 2026-11-24
  [[ $(field bbbbbb at) == null ]]
}

@test 'hook shows the time and respects the rule' {
  followup add --due 2026-11-20 --title early --cwd /tmp --prompt p --at 09:00
  followup add --due 2026-11-20 --title late --cwd /tmp --prompt p --at 15:00
  run bash "$HOOK"
  [[ ${#lines[@]} == 2 ]]
  [[ ${lines[1]} == "- 2026-11-20 09:00 early ["* ]]
  [[ $output != *late* ]]
  FOLLOWUPS_NOW=2026-11-20T15:00:00 run bash "$HOOK"
  [[ $output == *"- 2026-11-20 15:00 late ["* ]]
}
