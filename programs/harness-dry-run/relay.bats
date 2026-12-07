#!/usr/bin/env bats
# shellcheck disable=SC2312 # a masked failure fails the assertion around it
# harness-dry-run-relay against the real kernel, in a run's worktree.

load ../shell-check/test_helper

setup() {
  export HOME="$BATS_TEST_TMPDIR/home" XDG_STATE_HOME="$BATS_TEST_TMPDIR/state"
  export HARNESS_DRY_RUN_RELAY_DIR="$BATS_TEST_TMPDIR/relay"
  export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@t GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@t
  mkdir -p "$HOME"
  git init -q "$BATS_TEST_TMPDIR/repo"
  git -C "$BATS_TEST_TMPDIR/repo" commit -q --allow-empty -m base
  cd "$BATS_TEST_TMPDIR/repo" || return 1
  run_id=$(state init --notes "$BATS_TEST_TMPDIR/notes" | sed -n 's/^run //p')
  state record instructed goal "add hello.txt" >/dev/null
}

relay() { bash -euo pipefail "$BATS_TEST_DIRNAME/relay.sh" "$@"; }

launches() { state sql "SELECT count(*) FROM events WHERE type = 'successor_launched'" | tail -n 1; }

handed_over() { state handover --reason context --summary "where it stands" --next "go on" --reviewed >/dev/null; }

@test "after a context handover it logs the successor's launch" {
  handed_over

  run --separate-stderr relay "$run_id" 1 "/engineer resume $run_id"

  [ "$status" -eq 0 ] || fail "exit $status: $stderr"
  [ "$(launches)" -eq 1 ]
}

@test "after a context handover it records the run, restart, prompt, worktree and successor dir" {
  handed_over

  run --separate-stderr relay "$run_id" 1 "/engineer resume $run_id"

  [ "$status" -eq 0 ] || fail "exit $status: $stderr"
  [ "$(cat "$HARNESS_DRY_RUN_RELAY_DIR/$run_id-1")" = "$run_id
1
/engineer resume $run_id
$(pwd -P)
$(pwd -P)" ]
}

@test "after a context handover it tells the lead to end its session" {
  handed_over

  run --separate-stderr relay "$run_id" 1 "/engineer resume $run_id"

  [ "$status" -eq 0 ] || fail "exit $status: $stderr"
  [[ $output == *"end this session now"* ]]
}

@test "with no handover the kernel refuses, and nothing is recorded" {
  run --separate-stderr relay "$run_id" 1 "/engineer resume $run_id"

  [ "$status" -eq 2 ]
  [ "$(launches)" -eq 0 ]
  [ ! -e "$HARNESS_DRY_RUN_RELAY_DIR" ]
}

@test "anything but three arguments is a usage error, and the kernel is not asked" {
  handed_over

  run --separate-stderr relay "$run_id" 1

  [ "$status" -eq 2 ]
  [[ $stderr == *usage* ]]
  [ "$(launches)" -eq 0 ]
}
