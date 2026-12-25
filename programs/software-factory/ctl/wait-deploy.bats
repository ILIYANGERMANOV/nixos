#!/usr/bin/env bats
# shellcheck disable=SC2154,SC2312 # test_helper and check.nix set the variables, and a masked failure fails the assertion around it

load ../test_helper

sha=0123456789abcdef0123456789abcdef01234567
other_sha=89abcdef0123456789abcdef0123456789abcdef
url="https://github.com/owner/nixos/commit/$sha"

# The commit's system is `new`; the box still runs `old` and GitHub knows nothing.
setup() {
  fresh_world
  given_two_systems
  echo '[]' >"$GH/deployments.json"
  settings_unit active
}

running() { ln -sfn "$work/systems/$1" "$work/current-system"; }
profile_set() { ln -sfn "$work/systems/$1" "$work/profiles/system"; }
given_box_matches() {
  running new
  profile_set new
}
# settings_unit <state>: the state of Home Manager's unit.
settings_unit() {
  mkdir -p "$UNITS.states"
  echo "$1" >"$UNITS.states/home-manager-$(id -un).service"
}
# recorded <op> <state> [sha]: the last root operation on this box.
recorded() {
  mkdir -p "$work/ops"
  jq -n --arg op "$1" --arg state "$2" --arg sha "${3:-$sha}" '{$op, $state, $sha}' >"$work/ops/last.json"
}
# on_github <state> [host]: the commit's deployment and its newest status.
on_github() {
  jq -n --arg sha "$sha" --arg host "${2:-software-factory-lenovo}" \
    '[{id: 7, $sha, environment: $host}]' >"$GH/deployments.json"
  jq -n --arg state "$1" '[{$state}]' >"$GH/statuses.json"
}
# after_each_look <step>...: the box takes one step after each look at it. The
# fake GitHub runs them, the last thing a look reads, with the functions above:
# from a file, since factory-ctl would replace an exported `running` by its own.
after_each_look() {
  declare -f running profile_set settings_unit recorded >"$GH/step-functions"
  printf '%s\n' "$@" >"$GH/steps"
}

# ends <exit code> <last line>: what a wait for the commit comes to.
ends() {
  run "-$1" --separate-stderr factory-ctl wait-deploy "$sha"
  [ "$output" = "$2" ] || fail "expected '$2', got '$output'"
}

@test "wait-deploy: success once the box runs the commit's system and its settings are applied" {
  given_box_matches
  recorded deploy success

  ends 0 "deploy: success $url"

  called "nix eval --read-only --no-accept-flake-config --raw github:owner/nixos/$sha#nixosConfigurations.software-factory-lenovo.config.system.build.toplevel.outPath"
}

@test "wait-deploy: a matching box is a success with no record of this deploy" {
  given_box_matches
  ends 0 "deploy: success $url"

  recorded gc failure
  ends 0 "deploy: success $url"

  recorded deploy failure "$other_sha"
  ends 0 "deploy: success $url"
}

@test "wait-deploy: waits through a deploy, then success on the last look" {
  after_each_look \
    "recorded deploy in_progress $sha; running new; settings_unit activating" \
    "settings_unit active; profile_set new" \
    "recorded deploy success $sha"

  ends 0 "deploy: success $url"
}

@test "wait-deploy: waits while the new system runs but is not the profile yet" {
  running new

  ends 1 "deploy: timeout $url"
}

@test "wait-deploy: waits while the profile is set but another system runs" {
  profile_set new

  ends 1 "deploy: timeout $url"
}

@test "wait-deploy: waits on a matching box until the deploy records its end" {
  given_box_matches
  recorded deploy in_progress

  ends 1 "deploy: timeout $url"
}

@test "wait-deploy: failure when a matching box recorded that the deploy failed" {
  given_box_matches
  recorded deploy failure

  ends 1 "deploy: failure $url"
}

@test "wait-deploy: settings-failed when Home Manager failed on a matching box" {
  given_box_matches
  settings_unit failed

  ends 1 "deploy: settings-failed $url"
}

@test "wait-deploy: a failed Home Manager from before the deploy does not count" {
  settings_unit failed

  ends 1 "deploy: timeout $url"
}

@test "wait-deploy: waits while Home Manager has not finished on a matching box" {
  given_box_matches

  for state in activating inactive; do
    settings_unit "$state"
    ends 1 "deploy: timeout $url"
  done
}

@test "wait-deploy: failure when GitHub says the deploy failed" {
  for state in failure error; do
    on_github "$state"
    ends 1 "deploy: failure $url"
  done
}

@test "wait-deploy: superseded when a newer deploy took its place" {
  on_github inactive

  ends 1 "deploy: superseded $url"
}

@test "wait-deploy: waits while GitHub shows a deploy that has not reached this box" {
  for state in in_progress success; do
    on_github "$state"
    ends 1 "deploy: timeout $url"
  done
}

@test "wait-deploy: another host's failed deploy does not count" {
  on_github failure software-factory-other

  ends 1 "deploy: timeout $url"
}

@test "wait-deploy: GitHub never changes the outcome of a matching box" {
  given_box_matches

  for state in failure error inactive in_progress; do
    on_github "$state"
    ends 0 "deploy: success $url"
  done
}

@test "wait-deploy: a GitHub that does not answer ends nothing" {
  touch "$GH/github-down"
  ends 1 "deploy: timeout $url"

  given_box_matches
  ends 0 "deploy: success $url"
}

@test "wait-deploy: error when the commit's system does not evaluate" {
  given_box_matches
  touch "$GH/build-fails"

  ends 1 "deploy: error $url"
}

@test "wait-deploy: takes one full sha and nothing else, and never echoes what it got" {
  for bad in "" main "${sha:0:7}" "${sha}0" "${sha^^}" "$sha#x" "$sha"$'\n'; do
    run -1 --separate-stderr factory-ctl wait-deploy "$bad"
    [ "$output" = "deploy: error https://github.com/owner/nixos" ] || fail "unexpected answer to '$bad': $output"
    [ "$stderr" = "usage: factory-ctl wait-deploy <sha>, all 40 lowercase hex digits of one commit" ] || fail "unexpected reason for '$bad': $stderr"
  done
  run -1 factory-ctl wait-deploy
  run -1 factory-ctl wait-deploy "$sha" "$sha"

  [ ! -s "$CALLS" ] || fail_showing "$CALLS" "a bad argument reached another program"
}
