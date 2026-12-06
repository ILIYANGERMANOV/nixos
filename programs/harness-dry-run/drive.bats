#!/usr/bin/env bats
# shellcheck disable=SC2312 # a masked failure fails the assertion around it
# The driver's pure decisions: its wake, one case per state a session can
# leave the run in, the limits watcher's and its count of Continue answers.
# harness-dry-run.bats drives whole flows through them.

load ../shell-check/test_helper

setup() {
  # shellcheck source=programs/harness-dry-run/drive.sh
  source "$BATS_TEST_DIRNAME/drive.sh"
}

url=https://github.com/harness-dry-run/toy/pull/1
final=https://github.com/harness-dry-run/toy/pull/3

@test "a finished or stopped root run stops the driver, whatever else is pending" {
  [ "$(wake finished /run/relay/r-1 1 ship/await_ci "$url" "$final")" = stop ]
  [ "$(wake stopped "" 0 gather "" "")" = stop ]
}

@test "an unconsumed relay record starts the successor before any other wake" {
  [ "$(wake active /run/relay/r-1 1 ship/await_ci "$url" "$final")" = "relay /run/relay/r-1" ]
}

@test "a question awaiting the user takes the recommended option, before any approval" {
  [ "$(wake active "" 1 confirm "" "")" = answer ]
  [ "$(wake active "" 1 merge "" "$final")" = answer ]
}

@test "PRs to main waiting on the user's approval get it" {
  [ "$(wake active "" 0 merge "" "$final")" = "approve $final" ]
  [ "$(wake active "" 0 engineers "" "$url $final")" = "approve $url $final" ]
}

@test "a run awaiting CI on its PR hears that CI finished" {
  [ "$(wake active "" 0 ship/await_ci "$url" "")" = "ci $url" ]
}

@test "an active run at any other step is told to continue" {
  [ "$(wake active "" 0 slice "$url" "")" = continue ]
}

@test "a session that left no run yet is told to continue" {
  [ "$(wake "" "" 0 "" "" "")" = continue ]
}

@test "an unknown run status fails" {
  run --separate-stderr wake paused "" 0 slice "" ""

  [ "$status" -eq 1 ]
  [[ $stderr == *"unknown run status paused"* ]]
}

@test "the limits stay until a root task has an agent at work, then go low to force the drain" {
  [ "$(limits_for 0 0)" = keep ]
  [ "$(limits_for 1 0)" = low ]
}

@test "once the drain started the limits go out of reach, child at work or not" {
  [ "$(limits_for 1 1)" = unreachable ]
  [ "$(limits_for 0 1)" = unreachable ]
}

@test "a fact other than 0 or 1 fails" {
  run --separate-stderr limits_for "" 0

  [ "$status" -eq 1 ]
  [[ $stderr == *"limits_for takes 0 or 1"* ]]
}

@test "Continue answers to the same root facts count up" {
  [ "$(continues continue $'active\t0\tmerge\t' $'active\t0\tmerge\t' 2)" = 3 ]
}

@test "a Continue answer at changed root facts starts the count over" {
  [ "$(continues continue $'active\t0\tmerge\t' $'active\t0\tslice\t' 2)" = 1 ]
}

@test "any wake other than Continue clears the count" {
  [ "$(continues answer $'active\t1\tmerge\t' $'active\t0\tmerge\t' 2)" = 0 ]
}
