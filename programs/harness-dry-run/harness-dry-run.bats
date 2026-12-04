#!/usr/bin/env bats
# shellcheck disable=SC2016,SC2312 # a stub's body expands when the stub runs; a masked failure fails the assertion around it

load ../shell-check/test_helper

setup() {
  export HOME="$BATS_TEST_TMPDIR/real-home"
  export XDG_STATE_HOME="$BATS_TEST_TMPDIR/real-state"
  export TMPDIR="$BATS_TEST_TMPDIR/tmp"
  export GH_TOKEN=real-gh-token GITHUB_TOKEN=real-github-token
  export CLAUDE_CONFIG_DIR="$HOME/.claude"
  mkdir -p "$HOME" "$TMPDIR"
  config="$XDG_STATE_HOME/harness-dry-run/config"

  git init -q "$BATS_TEST_TMPDIR/checkout"
  cd "$BATS_TEST_TMPDIR/checkout" || return 1

  # A harness whose claude-kategory records what it was started with. env -i
  # drops every variable, so the record path is baked into its body.
  harness="$BATS_TEST_TMPDIR/harness"
  mkdir -p "$harness/bin"
  printf '#!%s\nenv >%q/env\nprintf "%%s\\n" "$@" >%q/argv\npwd -P >%q/cwd\n' \
    "$BASH" "$BATS_TEST_TMPDIR" "$BATS_TEST_TMPDIR" "$BATS_TEST_TMPDIR" >"$harness/bin/claude-kategory"
  chmod +x "$harness/bin/claude-kategory"
  stub nix "echo \"\$*\" >>'$BATS_TEST_TMPDIR/nix.log'; echo '$harness'"

  export claude_bin="$BATS_TEST_TMPDIR/bin/claude"
  stub claude "env >'$BATS_TEST_TMPDIR/env'; pwd -P >'$BATS_TEST_TMPDIR/cwd'"
}

harness_dry_run() { bash -euo pipefail "$BATS_TEST_DIRNAME/harness-dry-run.sh" "$@"; }

logged_in() {
  mkdir -p "$config"
  echo '{}' >"$config/.credentials.json"
}

# The one run dir under TMPDIR.
run_dir() {
  local dirs=("$TMPDIR"/*)
  [ "${#dirs[@]}" -eq 1 ]
  echo "${dirs[0]}"
}

recorded_env() { sed -n "s/^$1=//p" "$BATS_TEST_TMPDIR/env"; }

@test "with no login it names the config dir and the login command, and builds nothing" {
  run --separate-stderr harness_dry_run smoke Max

  [ "$status" -eq 1 ]
  [[ $stderr == *"$config"* ]]
  [[ $stderr == *"harness-dry-run login"* ]]
  [ ! -e "$BATS_TEST_TMPDIR/nix.log" ]
}

@test "it builds the checkout's harness-dry-run-harness" {
  logged_in

  harness_dry_run smoke Max

  [ "$(cat "$BATS_TEST_TMPDIR/nix.log")" = "build --no-link --print-out-paths $BATS_TEST_TMPDIR/checkout#harness-dry-run-harness" ]
}

@test "the harness runs in a run-dir HOME and kernel store, never the real ones" {
  logged_in

  harness_dry_run smoke Max

  run=$(run_dir)
  [ "$(recorded_env HOME)" = "$run/home" ]
  [ "$(recorded_env XDG_STATE_HOME)" = "$run/state" ]
  [ "$(recorded_env HARNESS_DRY_RUN_GH_STATE)" = "$run/gh" ]
  [ "$(readlink -f "$run/home/.claude-kategory")" = "$(readlink -f "$config")" ]
}

@test "the caller's tokens and config dir never reach the harness" {
  logged_in

  harness_dry_run smoke Max

  run -1 grep -E '^(GH_TOKEN|GITHUB_TOKEN|CLAUDE_CONFIG_DIR)=' "$BATS_TEST_TMPDIR/env"
}

@test "the harness runs on Haiku with low effort, in auto mode, with the fuel in the prompt" {
  logged_in

  harness_dry_run smoke Balanced

  [ "$(cat "$BATS_TEST_TMPDIR/argv")" = "--model
haiku
-p
Fuel: Balanced
Reply with the single word READY.
--permission-mode
auto
--max-turns
3" ]
  [ "$(recorded_env CLAUDE_CODE_SUBAGENT_MODEL)" = haiku ]
  [ "$(recorded_env CLAUDE_CODE_SUBAGENT_MODEL_FORCE)" = 1 ]
  [ "$(recorded_env CLAUDE_CODE_EFFORT_LEVEL)" = low ]
}

@test "the harness runs in a repo tracking the run's bare origin, under its own identity" {
  logged_in

  harness_dry_run smoke Max

  run=$(run_dir)
  repo=$(cat "$BATS_TEST_TMPDIR/cwd")
  [ "$repo" = "$(cd "$run/repo" && pwd -P)" ]
  [ "$(git -C "$repo" remote get-url origin)" = "$run/origin.git" ]
  [ "$(git -C "$repo" config --local user.email)" = harness-dry-run@example.invalid ]
  [ "$(git -C "$run/origin.git" rev-parse main)" = "$(git -C "$repo" rev-parse HEAD)" ]
}

@test "it exits with the harness's status" {
  logged_in
  printf '#!%s\nexit 7\n' "$BASH" >"$harness/bin/claude-kategory"

  run harness_dry_run smoke Max

  [ "$status" -eq 7 ]
}

@test "a second run while one holds the lock fails" {
  logged_in
  exec 8>"$config/.lock"
  flock 8

  run --separate-stderr harness_dry_run smoke Max

  [ "$status" -eq 1 ]
  [[ $stderr == *"another run"* ]]
  [ ! -e "$BATS_TEST_TMPDIR/argv" ]
}

@test "an unknown flow or fuel is a usage error" {
  logged_in

  run --separate-stderr harness_dry_run nope Max
  [ "$status" -eq 2 ]
  run --separate-stderr harness_dry_run smoke High
  [ "$status" -eq 2 ]
  run --separate-stderr harness_dry_run smoke
  [ "$status" -eq 2 ]
  [ ! -e "$BATS_TEST_TMPDIR/nix.log" ]
}

@test "login starts the raw claude on the config dir, in a run-dir HOME, without the caller's tokens" {
  harness_dry_run login

  run=$(run_dir)
  [ "$(recorded_env CLAUDE_CONFIG_DIR)" = "$config" ]
  [ "$(recorded_env HOME)" = "$run/home" ]
  [ -d "$config" ]
  run -1 grep -E '^(GH_TOKEN|GITHUB_TOKEN)=' "$BATS_TEST_TMPDIR/env"
}
