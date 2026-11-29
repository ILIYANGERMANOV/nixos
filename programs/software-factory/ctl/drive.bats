#!/usr/bin/env bats
# shellcheck disable=SC2154,SC2312 # test_helper and check.nix set the variables, and a masked failure fails the assertion around it
# factory-ctl drive, over the in-memory systemd and a fake driver
# (fakes/systemd-run.sh, fakes/drive.sh): one driver per run, the calling
# Remote Control session ended once the driver is on Remote Control.

load ../test_helper

teardown() {
  stop_drivers
  stop_background
}

# A run id with a space and a slash: systemd-escape makes it a unit name.
run_id="run 1/a"
unit='claude-drive-run\x201-a.service'
export OUT="$work/out"
# shellcheck disable=SC2016 # backquotes the prompt holds, not a substitution
prompt='Resume run run 1/a: run `state resume`, then `state next`.'

# A Remote Control session in worktree $1, running factory-ctl drive with the
# rest of the arguments; $! is its pid. What drive printed lands in
# $work/out, its exit code in $work/out.code if the session outlives it.
drive_from_session() {
  # shellcheck disable=SC2016 # expanded by the session's shell
  in_background bash -c 'shift; cd "$1" && shift && factory-ctl drive "$@" >"$OUT" 2>&1; echo "$?" >"$OUT.code"; sleep 300; true' \
    session --sdk-url "$@"
}

finished() {
  local _
  for _ in $(seq 100); do
    [ -s "$work/out.code" ] && return 0
    sleep 0.1
  done
  return 1
}

unit_gone() {
  local _
  for _ in $(seq 100); do
    [ ! -e "$UNITS/$unit" ] && return 0
    sleep 0.1
  done
  return 1
}

# The fake systemd-run's units: the shell holding the unit, and the session it runs.
stop_drivers() {
  local file pid
  for file in "$UNITS"/claude-drive-*; do
    [ -s "$file" ] || continue
    pid=$(cat "$file")
    pkill -P "$pid" 2>/dev/null || true
    kill "$pid" 2>/dev/null || true
  done
}

@test "drive: starts the run's driver in its worktree, then ends the calling session" {
  clone_repo origin
  wt=$(add_worktree origin task)
  printf 'ghp_check' >"$work/gh-token"

  drive_from_session "$wt" "$run_id" --name "fix login"
  caller=$!

  ended "$caller" || fail_showing "$work/out" "the calling session survived"
  grep -q "is driven" "$work/out" || fail_showing "$work/out" "no report"
  called "claude-factory --version"
  called "claude-factory-drive --name fix login · factory-test $prompt GH_TOKEN=ghp_check PWD=$wt"
  grep -F "systemd-run --user --collect --quiet --unit=$unit --working-directory=$wt" "$CALLS" |
    grep -qF -- "--setenv=PATH=/run/current-system/sw/bin --setenv=PLAYWRIGHT_BROWSERS_PATH=/nix/store/browsers --property=UnsetEnvironment=ANTHROPIC_API_KEY ANTHROPIC_BASE_URL" ||
    fail_showing "$CALLS" "the driver's unit is not the run's, or lacks the servers' environment"
  ! grep '^systemd-run' "$CALLS" | grep -qF ghp_check || fail "the token is on the unit's command line"
}

@test "drive: a second call for a driven run is a no-op" {
  clone_repo origin
  wt=$(add_worktree origin task)
  printf 'ghp_check' >"$work/gh-token"
  (cd "$wt" && factory-ctl drive "$run_id" --name "fix login") >/dev/null

  (cd "$wt" && factory-ctl drive "$run_id" --name "fix login") >"$work/out"

  grep -qF "Run $run_id is already driven ($unit)." "$work/out" || fail_showing "$work/out" "no report"
  [ "$(grep -c '^claude-factory-drive ' "$CALLS")" -eq 1 ] || fail_showing "$CALLS" "a second driver started"
}

@test "drive: a driver refused by Remote Control fails, and the calling session goes on" {
  clone_repo origin
  wt=$(add_worktree origin task)
  printf 'ghp_check' >"$work/gh-token"
  export DRIVE_REFUSED=1

  drive_from_session "$wt" "$run_id" --name "fix login"
  caller=$!
  finished || fail "drive never finished"

  [ "$(cat "$work/out.code")" = 1 ] || fail_showing "$work/out" "a refused driver did not fail"
  grep -q "Remote Control refused" "$work/out" || fail_showing "$work/out" "the refusal is not shown"
  alive "$caller" || fail "the calling session was ended"
}

@test "drive: refuses outside a git worktree and without a name, before any effect" {
  mkdir -p "$HOME/plain"

  (cd "$HOME/plain" && run -1 factory-ctl drive "$run_id" --name "fix login" &&
    grep -q "not in a git worktree" <<<"$output") || fail "drive ran outside a worktree"
  for args in "" "$run_id" "--name x" "a b --name x"; do
    # shellcheck disable=SC2086 # split into arguments on purpose
    run -1 factory-ctl drive $args
    grep -q "usage: drive" <<<"$output" || fail "no usage for 'drive $args': $output"
  done
  not_called "systemd-run"
}

@test "drive: kill refuses the driver unless forced" {
  clone_repo origin
  wt=$(add_worktree origin task)
  printf 'ghp_check' >"$work/gh-token"
  (cd "$wt" && factory-ctl drive "$run_id" --name "fix login") >/dev/null
  driver=$(cat "$UNITS/$unit")

  run -2 factory-ctl kill "$driver"

  alive "$driver" || fail "the driver was killed without --force"
}

@test "drive: a driven session is live: terminate ends it, and its unit with it" {
  clone_repo origin
  wt=$(add_worktree origin task)
  printf 'ghp_check' >"$work/gh-token"
  (cd "$wt" && factory-ctl drive "$run_id" --name "fix login") >/dev/null

  factory-ctl terminate origin >"$work/out"

  grep -qx "Ended 1 session(s). Their servers keep running." "$work/out" || fail_showing "$work/out" "the driven session was not seen"
  unit_gone || fail "the driver's unit outlived its session"
}
