#!/usr/bin/env bats
# shellcheck disable=SC2016,SC2312 # a stub's body expands when the stub runs, and a masked failure fails the assertion around it
# claude-wake, assembled as default.nix splices it, with `state` and `sleep`
# as stubs that record their calls. The kernel's side of `state wake` is
# tested in its own suite (State.Cli.Shell.WakeSpec).

load ../../shell-check/test_helper

setup() {
  export WORK="$BATS_TEST_TMPDIR" CALLS="$BATS_TEST_TMPDIR/calls"
  export ARM_EXIT=0 CHECK_EXIT=0
  : >"$CALLS"
  mkdir -p "$WORK/repo"

  stub state '
echo "state $* session=$STATE_SESSION dir=$PWD" >>"$CALLS"
case "$2" in
  arm) echo "wake armed"; exit "$ARM_EXIT" ;;
  check) echo "wake checked"; echo "No run event for 31m. Run state next." >&2; exit "$CHECK_EXIT" ;;
esac'
  stub sleep 'echo "sleep $*" >>"$CALLS"'
}

# The assembled script, its settings as default.nix's toShellVars writes them,
# fed the hook payload $1.
wake() {
  {
    echo "state=state sleep_seconds=1860"
    echo "source '$BATS_TEST_DIRNAME/claude-wake.sh'"
    echo 'main'
  } >"$WORK/claude-wake"
  run --separate-stderr timeout 30 bash -euo pipefail "$WORK/claude-wake" <<<"$1"
}

lead() {
  jq -cn --arg cwd "$WORK/repo" '{session_id: "s1", cwd: $cwd, hook_event_name: "Stop"}'
}

@test "arms in the session's worktree, sleeps, and lets a lead the check keeps asleep sleep" {
  wake "$(lead)"

  [ "$status" -eq 0 ]
  [ -z "$output" ] && [ -z "$stderr" ]
  [ "$(cat "$CALLS")" = "state wake arm session=s1 dir=$WORK/repo
sleep 1860
state wake check session=s1 dir=$WORK/repo" ]
}

@test "wakes the lead with the check's reminder when the check exits 2" {
  CHECK_EXIT=2 wake "$(lead)"

  [ "$status" -eq 2 ]
  [ "$stderr" = "No run event for 31m. Run state next." ]
  [ -z "$output" ]
}

@test "exits at once, with no sleep, when there is no live run to arm" {
  ARM_EXIT=1 wake "$(lead)"

  [ "$status" -eq 0 ]
  [ "$(cat "$CALLS")" = "state wake arm session=s1 dir=$WORK/repo" ]
}

@test "lets the lead sleep when the check fails" {
  CHECK_EXIT=1 wake "$(lead)"

  [ "$status" -eq 0 ]
  [ -z "$stderr" ]
}

@test "leaves a subagent's StopFailure alone, never asking the kernel" {
  wake "$(jq -cn --arg cwd "$WORK/repo" '{session_id: "s1", agent_id: "a1", cwd: $cwd, hook_event_name: "StopFailure"}')"

  [ "$status" -eq 0 ]
  [ ! -s "$CALLS" ]
}

@test "fails with exit 1, never a wake's 2, on a payload it cannot read" {
  wake "not json"

  [ "$status" -eq 1 ]
  [ ! -s "$CALLS" ]
}
