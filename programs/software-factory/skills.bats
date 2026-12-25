#!/usr/bin/env bats
# shellcheck disable=SC2154,SC2312 # test_helper and check.nix set the variables, and a masked failure fails the assertion around it
# The setup every session shares: factory-apply-setup (default.nix), which writes
# it, and what `factory-ctl status` reports about its skills. Kategory tests what
# the flavor wrapper writes.

load test_helper

status_reports() {
  factory-ctl status >"$work/out"
  grep -qxF "$1" "$work/out" || fail_showing "$work/out" "status does not report: $1"
}

# Returns once process $1 waits for a lock: its flock child sleeps.
waits_for_lock() {
  local _
  for _ in $(seq 100); do
    ! pgrep --parent "$1" --runstates S --exact flock >/dev/null || return 0
    sleep 0.1
  done
  return 1
}

@test "factory-apply-setup: writes through the wrapper, under the lock" {
  mkdir -p "$HOME/.claude"

  factory-apply-setup

  called "claude-factory --version LOCKED=yes"
}

@test "factory-apply-setup: works on a first run with no ~/.claude" {
  [ ! -e "$HOME/.claude" ] || fail "the world already has ~/.claude"

  factory-apply-setup

  called "claude-factory --version LOCKED=yes"
}

@test "factory-apply-setup: fails when the wrapper fails" {
  touch "$work/claude-fails"

  run ! factory-apply-setup
}

@test "factory-apply-setup: fails and writes nothing while the lock stays held, then writes once it is free" {
  mkdir -p "$HOME/.claude"
  exec 8>"$HOME/.claude/.factory.lock"
  flock 8

  run -1 factory-apply-setup
  exec 8>&-

  [[ "$output" == *"the factory lock stayed held"* ]] || fail "the failure does not name the lock: $output"
  not_called "claude-factory"
  factory-apply-setup
  called "claude-factory --version LOCKED=yes"
}

@test "factory-apply-setup: waits for another writer, then writes" {
  mkdir -p "$HOME/.claude"
  exec 8>"$HOME/.claude/.factory.lock"
  flock 8
  in_background factory-apply-setup
  waits_for_lock "$!" || fail "nothing waits for the lock"
  not_called "claude-factory"

  # Unlocked, not closed: the waiting process inherited fd 8.
  flock --unlock 8
  wait "$!"

  called "claude-factory --version LOCKED=yes"
}

@test "status: counts the skill links a GC left dangling" {
  skills="$HOME/.claude/skills"
  mkdir -p "$skills" "$work/farm/beta"
  ln -s "$work/farm/beta" "$skills/beta"
  status_reports "Skills: 0 dangling links"

  ln -s "$work/collected/alpha" "$skills/alpha"
  ln -s "$work/collected/gamma" "$skills/gamma"

  status_reports "Skills: 2 dangling link(s): alpha gamma"
}
