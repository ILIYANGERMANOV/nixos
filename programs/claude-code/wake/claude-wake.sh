# shellcheck shell=bash disable=SC2154 # set by default.nix's toShellVars: the assembled script is checked whole
# claude-wake: Claude's settings run it, asyncRewake, as the lead's turn ends
# (Stop or StopFailure), with the hook payload on stdin. It asks the kernel to
# arm a sleeper for the session's run, sleeps, then asks whether to wake the
# lead. Exit 2 wakes Claude with stderr as the reminder; any other exit lets
# it sleep. So nothing but the check's own exit 2 may exit 2: a failure here
# exits 1, and a failed check exits 0.
#
#   arm     `state wake arm`: no live run exits at once, with no sleep
#   sleep   $sleep_seconds, past the kernel's stall threshold (but for
#           harness-dry-run's), in polls of $poll_seconds: `state wake
#           ended` exiting 0 (a child the lead spawned ended since the
#           arm) exits 0 at once
#   check   `state wake check`: its exit 2 and reminder pass through
#
# The early exit is for a lead run as `claude -p "<prompt>"`: Claude Code
# holds its turn open until an asyncRewake hook exits, so a child's
# hand-back would wait out the whole sleep. Exiting lets the turn close and
# the child's notification start the next one, whose Stop arms again. Only a
# child's end may exit early: no other event is sure to start a turn.

poll_seconds=10

main() {
  local payload agent session cwd
  payload=$(cat)
  agent=$(field '.agent_id // empty')
  # A subagent's StopFailure: only the lead has a sleeper.
  [ -z "$agent" ] || exit 0
  session=$(field '.session_id')
  cwd=$(field '.cwd')
  cd "$cwd" || exit 1
  export STATE_SESSION="$session"

  "$state" wake arm >/dev/null 2>&1 || exit 0
  # A deadline on the clock, not a count of polls: their own time must not
  # push the check past the hook's timeout.
  local now deadline
  now=$(date +%s)
  deadline=$((now + sleep_seconds))
  while ((now < deadline)); do
    sleep "$poll_seconds"
    ! "$state" wake ended >/dev/null 2>&1 || exit 0
    now=$(date +%s)
  done
  check
}

# The payload's field $1 (a jq filter). jq's own exit 2 must not wake Claude.
field() {
  jq -r "$1" <<<"$payload" || exit 1
}

check() {
  local reminder status=0
  reminder=$("$state" wake check 2>&1 >/dev/null) || status=$?
  case "$status" in
    2)
      printf '%s\n' "$reminder" >&2
      exit 2
      ;;
    *) exit 0 ;;
  esac
}
