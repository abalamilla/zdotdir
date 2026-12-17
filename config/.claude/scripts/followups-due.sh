#!/bin/bash
# SessionStart hook: list follow-ups that are due (queue kept by the `followup` function).
# Never fails the session: always exits 0 and stays silent on any problem.
{
  file=${FOLLOWUPS_FILE:-$HOME/.claude/followups.json}
  lines=
  if [ -r "$file" ]; then
    today=${FOLLOWUPS_TODAY:-$(date +%F)}
    now=${FOLLOWUPS_NOW:-$(date +%Y-%m-%dT%H:%M:%S)}
    cutoff=$(date -j -v-24H -f %Y-%m-%dT%H:%M:%S "$now" +%Y-%m-%dT%H:%M:%S) || cutoff=
    [ -n "$cutoff" ] && lines=$(/usr/bin/jq -r --arg today "$today" --arg cutoff "$cutoff" --arg hm "$(printf %s "$now" | cut -c12-16)" '
      [.followups[]
       | select((.status == "pending"
                 and (.due < $today or (.due == $today and ((.at // "") == "" or .at <= $hm))))
                or (.status == "started" and (.started_at // "") < $cutoff))]
      | sort_by(.due)[]
      | "- \(.due)\(if .at then " " + .at else "" end) \(.title) [\(.id), \(if .status == "started" then "not closed" else .status end)]"
        + (if .prompt then ": \(.prompt)" else "" end)' "$file") || lines=
  fi
  if [ -n "$lines" ]; then
    echo "Follow-ups due (from ~/.claude/followups.json):"
    echo "$lines"
  fi
  if [ -n "$FOLLOWUP_ID" ]; then
    echo "This session was opened for follow-up $FOLLOWUP_ID; mark it done with: followup done $FOLLOWUP_ID"
    echo "(if followup is not found, use: zsh -ic 'followup done $FOLLOWUP_ID')"
  fi
} 2>/dev/null
exit 0
