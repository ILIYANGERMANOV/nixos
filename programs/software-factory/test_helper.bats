#!/usr/bin/env bats
# shellcheck disable=SC2154 # check.nix sets the variables

load test_helper

@test "stop_background: ends a process that ignores TERM" {
  # shellcheck disable=SC2016 # expands in the process
  in_background bash -c '
    trap "" TERM
    : >"$work/ready"
    read -rt 30 <>"$work/silence"
    : >"$work/own-end"
  '
  appears "$work/ready" || fail "the process never started"

  stop_background

  [ ! -e "$work/own-end" ] || fail "the process ran to its own end"
}
