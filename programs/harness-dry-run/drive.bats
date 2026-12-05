#!/usr/bin/env bats
# shellcheck disable=SC2312 # a masked failure fails the assertion around it
# The driver's wake decision, one case per state a session can leave the run
# in. harness-dry-run.bats drives whole flows through it.

load ../shell-check/test_helper

setup() {
  # shellcheck source=programs/harness-dry-run/drive.sh
  source "$BATS_TEST_DIRNAME/drive.sh"
}

url=https://github.com/harness-dry-run/toy/pull/1

@test "a finished or stopped root run stops the driver, whatever else is pending" {
  [ "$(wake finished /run/relay/r-1 1 ship/await_ci "$url")" = stop ]
  [ "$(wake stopped "" 0 gather "")" = stop ]
}

@test "an unconsumed relay record starts the successor before any other wake" {
  [ "$(wake active /run/relay/r-1 1 ship/await_ci "$url")" = "relay /run/relay/r-1" ]
}

@test "a question awaiting the user takes the recommended option" {
  [ "$(wake active "" 1 confirm "")" = answer ]
}

@test "a run awaiting CI on its PR hears that CI finished" {
  [ "$(wake active "" 0 ship/await_ci "$url")" = "ci $url" ]
}

@test "an active run at any other step is told to continue" {
  [ "$(wake active "" 0 slice "$url")" = continue ]
}

@test "a session that left no run yet is told to continue" {
  [ "$(wake "" "" 0 "" "")" = continue ]
}

@test "an unknown run status fails" {
  run --separate-stderr wake paused "" 0 slice ""

  [ "$status" -eq 1 ]
  [[ $stderr == *"unknown run status paused"* ]]
}
