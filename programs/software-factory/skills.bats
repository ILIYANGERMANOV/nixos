#!/usr/bin/env bats
# shellcheck disable=SC2154,SC2312 # test_helper and check.nix set the variables, and a masked failure fails the assertion around it
# factory-relink-skills (default.nix) and what `factory-ctl status` reports about
# it. Kategory's programs/skills-link tests factory-link-skills itself. Some
# tests race a reader against the writers, which pins that a relink updates
# ~/.claude/skills in place; each has its own world and its own reader.

load test_helper

skills="$HOME/.claude/skills"

# Two farms holding the same skill, as two generations do.
setup() {
  fresh_world
  mkdir -p "$skills" "$work/farm-a/alpha" "$work/farm-a/beta" "$work/farm-b/alpha"
}

status_reports() {
  factory-ctl status >"$work/out"
  grep -qxF "$1" "$work/out" || fail_showing "$work/out" "status does not report: $1"
}

@test "factory-relink-skills: replaces links a GC left dangling; status counts them, then none" {
  ln -s "$work/collected/alpha" "$skills/alpha"
  ln -s "$work/collected/gamma" "$skills/gamma"
  ln -s "$work/farm-a/beta" "$skills/beta"
  status_reports "Skills: 2 dangling link(s): alpha gamma"

  factory-relink-skills "$work/farm-a"

  [ "$(readlink "$skills/alpha")" = "$work/farm-a/alpha" ] || fail "alpha was not relinked"
  [ ! -L "$skills/gamma" ] || fail "a link of the old farm survived"
  status_reports "Skills: 0 dangling links"
}

@test "factory-relink-skills: works on a first run with no ~/.claude" {
  rm -rf "${HOME:?}/.claude"

  factory-relink-skills "$work/farm-a"

  [ "$(readlink "$skills/beta")" = "$work/farm-a/beta" ] || fail "the first run linked nothing"
}

# A reader: touches $1 whenever the rest of its arguments fail, until the test
# ends.
flag_unless() {
  local flag=$1
  shift
  while true; do
    "$@" || touch "$flag"
  done
}

@test "factory-relink-skills: a skill never goes missing while it swaps farms" {
  factory-relink-skills "$work/farm-a"
  in_background flag_unless "$work/skill-missing" test -e "$skills/alpha"
  reader=$!

  for _ in $(seq 40); do
    factory-relink-skills "$work/farm-b"
    factory-relink-skills "$work/farm-a"
  done

  alive "$reader" || fail "the reader died"
  stop_background
  [ ! -e "$work/skill-missing" ] || fail "a reader saw the skill missing during a relink"
}

@test "factory-relink-skills: waits for the lock, and gives up without failing" {
  factory-relink-skills "$work/farm-a"
  exec 8>"$HOME/.claude/.factory.lock"
  flock 8

  factory-relink-skills "$work/farm-b" 2>"$work/out"
  exec 8>&-

  grep -q "left ~/.claude/skills as it was" "$work/out" || fail "the skipped relink says nothing"
  [ "$(readlink "$skills/alpha")" = "$work/farm-a/alpha" ] || fail "relinked without holding the lock"
  factory-relink-skills "$work/farm-b"
  [ "$(readlink "$skills/alpha")" = "$work/farm-b/alpha" ] || fail "did not relink once the lock was free"
}
