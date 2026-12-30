#!/usr/bin/env bats
# shellcheck disable=SC2154,SC2312 # test_helper and check.nix set the variables, and a masked failure fails the assertion around it

load ../test_helper

setup() {
  fresh_world
  given_two_systems
}

settings_fail() {
  unit_state "$settings_unit" failed
  activation_exits new 4
}
settings_applied() { [ -e "$UNITS/$settings_unit" ] || fail "the settings were not applied"; }
sshd_is_down() { export SSHD_UP=0; }
new_system_runs() { ln -sfn "$work/systems/new" "$work/current-system"; }
new_system_is_the_profile() { ln -sfn "$work/systems/new" "$work/profiles/system"; }
# Every step before the boot entry is done.
given_the_new_system_passed_the_gate() {
  new_system_runs
  new_system_is_the_profile
}
# The activation moves the link before it restarts the units.
given_an_activation_that_was_cut_off() { new_system_runs; }

runs() { [ "$(readlink "$work/current-system")" = "$work/systems/$1" ] || fail "$1 does not run"; }
boots() {
  [ "$(readlink "$work/profiles/system")" = "$work/systems/$1" ] || fail "the profile is not $1"
  [ "$(readlink "$work/boot-entry")" = "$work/systems/$1" ] || fail "the boot entry is not $1"
}

# reports <state> <description>: how the deploy ended, on GitHub and on this box.
reports() {
  local on_github on_box
  on_github=$(jq -s -r 'last | "\(.state) \(.description)"' "$GH/posted")
  [ "$on_github" = "$1 $2" ] || fail "GitHub got: $on_github"
  on_box=$(jq -r '"\(.state) \(.message)"' "$work/ops/last.json")
  [ "$on_box" = "$1 $2" ] || fail "recorded: $on_box"
}
posted_states() { [ "$(posted)" = "$1" ] || fail "posted $(posted)"; }
posted() { jq -s -r 'map(.state) | join(" ")' "$GH/posted"; }

@test "factory-deploy: nothing pending is a no-op" {
  echo '[]' >"$GH/deployments.json"

  factory-deploy

  not_called "nix "
}

@test "factory-deploy: a deployment with a status is not pending" {
  echo '[{"state": "success"}]' >"$GH/statuses.json"

  factory-deploy

  not_called "nix "
}

@test "factory-deploy: a failed read of a deployment's statuses waits for the next tick" {
  rm "$GH/statuses.json"

  factory-deploy

  not_called "nix "
}

@test "factory-deploy: an unreadable answer about a deployment's statuses waits for the next tick" {
  echo 'not json' >"$GH/statuses.json"

  factory-deploy

  not_called "nix "
}

@test "factory-deploy: builds the tip of main, tests it, then makes it the boot default" {
  factory-deploy

  called "nix build --no-link --print-out-paths github:owner/nixos/$main_tip#nixosConfigurations.software-factory.config.system.build.toplevel"
  called "new test"
  runs new
  boots new
  settings_applied
  posted_states "in_progress success"
  reports success "Deployed $main_tip"
  grep -q 2027-01-01 "$work/ops/token-expires" || fail "the token expiry was not recorded"
}

@test "factory-deploy: the token travels in curl's config, never in argv" {
  factory-deploy

  grep -q 'github_pat_secret' "$GH/config" || fail "the token was not sent"
  ! grep -q 'github_pat_secret' "$CALLS" || fail "the token appeared in argv"
}

@test "factory-deploy: refuses anything but the tip of main, so an older commit of it cannot be deployed" {
  echo '{"sha": "def456"}' >"$GH/main.json"

  run -1 factory-deploy

  not_called "nix build"
  posted_states "in_progress failure"
}

@test "factory-deploy: a failed build changes nothing" {
  touch "$GH/build-fails"

  run -1 factory-deploy

  not_called "new test"
  posted_states "in_progress failure"
}

settings_failed_on_the_new_system() {
  runs new
  boots new
  reports failure "Deployed $main_tip, but $settings_unit failed: agents keep old settings"
}

@test "factory-deploy: settings that fail to apply fail the deploy, which keeps the new system" {
  settings_fail

  run -1 factory-deploy

  settings_failed_on_the_new_system
}

@test "factory-deploy: another failed unit does not fail the deploy" {
  activation_exits new 4

  factory-deploy

  runs new
  boots new
  reports success "Deployed $main_tip"
}

@test "factory-deploy: a switch that NixOS refuses fails the deploy and changes nothing" {
  activation_exits new 1

  run -1 factory-deploy

  runs old
  boots old
  reports failure "NixOS refused to switch to $main_tip: the old system still runs; see journalctl -u factory-deploy"
}

@test "factory-deploy: an activation snippet that fails does not fail the deploy" {
  activation_exits new 2

  factory-deploy

  runs new
  boots new
  reports success "Deployed $main_tip"
}

@test "factory-deploy: an activation that is cut off fails the deploy and leaves the boot default" {
  activation_exits new 137

  run -1 factory-deploy

  runs new
  boots old
  reports failure "The switch to $main_tip stopped half way: deploy this commit again to repeat it"
}

went_back_to_the_old_system() {
  called "new test"
  runs old
  boots old
  reports failure "Health check failed after switching; rolled back"
}

@test "factory-deploy: a failed health gate goes back to the old system: sshd down" {
  sshd_is_down

  run -1 factory-deploy

  went_back_to_the_old_system
}

@test "factory-deploy: a failed health gate goes back to the old system: GitHub unreachable" {
  touch "$GH/github-down"

  run -1 factory-deploy

  went_back_to_the_old_system
}

@test "factory-deploy: an activation that is cut off and fails the health gate goes back to the old system" {
  activation_exits new 137
  sshd_is_down

  run -1 factory-deploy

  went_back_to_the_old_system
}

@test "factory-deploy: a rollback that is cut off does not say that it rolled back" {
  sshd_is_down
  activation_exits old 137

  run -1 factory-deploy

  runs old
  boots old
  reports failure "Health check failed and the rollback stopped half way; see journalctl -u factory-deploy"
}

@test "factory-deploy: a rollback in which a unit fails still says that it rolled back" {
  sshd_is_down
  activation_exits old 4

  run -1 factory-deploy

  went_back_to_the_old_system
}

@test "factory-deploy: a failed rollback does not say that it rolled back" {
  sshd_is_down
  activation_exits old 1

  run -1 factory-deploy

  runs new
  boots old
  reports failure "Health check failed and so did the rollback: $main_tip still runs; see journalctl -u factory-deploy"
}

@test "factory-deploy: a repeat runs an activation that was cut off again" {
  given_an_activation_that_was_cut_off

  factory-deploy

  called "new test"
  boots new
  reports success "Deployed $main_tip"
}

@test "factory-deploy: a repeat of a cut-off activation that fails the health gate goes back to the old system" {
  given_an_activation_that_was_cut_off
  sshd_is_down

  run -1 factory-deploy

  went_back_to_the_old_system
}

@test "factory-deploy: a system that is the profile but does not run is activated, with no system to go back to" {
  new_system_is_the_profile
  sshd_is_down

  run -1 factory-deploy

  called "new test"
  runs new
  reports failure "Health check failed"
}

@test "factory-deploy: a system that passed the gate is not switched again" {
  given_the_new_system_passed_the_gate

  factory-deploy

  not_called "new test"
  posted_states "in_progress success"
  reports success "Deployed $main_tip"
}

@test "factory-deploy: a repeat makes the running system the boot default when it is not" {
  given_the_new_system_passed_the_gate

  factory-deploy

  boots new
}

@test "factory-deploy: a repeat applies the settings that an earlier deploy did not" {
  given_the_new_system_passed_the_gate

  factory-deploy

  settings_applied
}

@test "factory-deploy: a repeat whose settings fail again reports it" {
  given_the_new_system_passed_the_gate
  settings_fail

  run -1 factory-deploy

  settings_failed_on_the_new_system
}

@test "factory-deploy: a repeat that fails the health gate has no system to go back to" {
  given_the_new_system_passed_the_gate
  sshd_is_down

  run -1 factory-deploy

  runs new
  not_called " test"
  not_called "new boot"
  reports failure "Health check failed"
}

@test "factory-deploy: with GitHub refusing every POST, gives up after one failure report and leaves no temporary directory" {
  mkdir "$work/deploy-tmp"
  touch "$GH/post-fails"

  ! TMPDIR="$work/deploy-tmp" timeout 30 factory-deploy >/dev/null 2>&1 || fail "the failed POST did not fail the deploy"

  [ "$(grep -c -- '-X POST' "$CALLS")" -le 3 ] || fail "the failure report repeated without end"
  [ -z "$(ls -A "$work/deploy-tmp")" ] || fail "left behind: $(ls -A "$work/deploy-tmp")"
}
