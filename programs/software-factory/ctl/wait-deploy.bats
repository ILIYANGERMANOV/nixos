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
# settings_unit <state>: the state of the unit that applies the agents' settings.
settings_unit() { unit_state "$settings_unit" "$1"; }
# recorded <op> <state> [sha]: the last root operation on this box.
recorded() {
  mkdir -p "$work/ops"
  jq -n --arg op "$1" --arg state "$2" --arg sha "${3:-$sha}" '{$op, $state, $sha}' >"$work/ops/last.json"
}
# requested [host]: the commit's deployment, not picked up yet, so with no status.
requested() {
  jq -n --arg sha "$sha" --arg host "${1:-software-factory-lenovo}" \
    '[{id: 7, $sha, environment: $host}]' >"$GH/deployments.json"
  echo '[]' >"$GH/statuses.json"
}
# on_github <state> [host]: the commit's deployment and its newest status.
on_github() {
  requested "${@:2}"
  jq -n --arg state "$1" '[{$state}]' >"$GH/statuses.json"
}
# at_each_look <step>...: the world takes one step in each look. The fake GitHub
# runs it once it has found the deployment, before the look reads that one's
# status and then the box. `:` lets a look see the world as the test left it.
# The steps use the functions it names, from a file: factory-ctl would replace an
# exported `running` by its own.
at_each_look() {
  declare -f running profile_set unit_state settings_unit recorded requested on_github >"$GH/step-functions"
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
  at_each_look \
    ":" \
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

@test "wait-deploy: settings-failed, not failure, when the deploy failed on its settings" {
  given_box_matches
  settings_unit failed
  recorded deploy failure
  on_github failure

  ends 1 "deploy: settings-failed $url"
}

@test "wait-deploy: a repeat deploy that is not picked up yet does not end on the last one's failure" {
  given_box_matches
  requested

  recorded deploy failure
  ends 1 "deploy: timeout $url"

  recorded gc success
  settings_unit failed
  ends 1 "deploy: timeout $url"
}

@test "wait-deploy: a repeat deploy picked up in the middle of a look does not end on the last one's failure" {
  given_box_matches
  settings_unit failed
  recorded deploy failure
  requested
  at_each_look \
    "recorded deploy in_progress; on_github in_progress" \
    "settings_unit active; recorded deploy success; on_github success"

  ends 0 "deploy: success $url"
}

@test "wait-deploy: success on a matching box whose deployment a newer one overtook" {
  given_box_matches
  requested
  jq --arg sha "$other_sha" '[{id: 8, $sha, environment: .[0].environment}] + .' \
    "$GH/deployments.json" >"$work/overtaken.json"
  mv "$work/overtaken.json" "$GH/deployments.json"

  ends 0 "deploy: success $url"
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

@test "wait-deploy: no status on GitHub changes the success of a matching box" {
  given_box_matches

  for state in failure error inactive in_progress; do
    on_github "$state"
    ends 0 "deploy: success $url"
  done
}

@test "wait-deploy: a GitHub that does not answer ends nothing" {
  touch "$GH/github-down"
  ends 1 "deploy: timeout $url"
}

@test "wait-deploy: success on a matching box while GitHub does not answer" {
  given_box_matches
  touch "$GH/github-down"

  ends 0 "deploy: success $url"
}

@test "wait-deploy: a recorded failure ends nothing while GitHub does not answer" {
  given_box_matches
  recorded deploy failure
  touch "$GH/github-down"

  ends 1 "deploy: timeout $url"
}

@test "wait-deploy: failed settings end nothing while GitHub does not answer" {
  given_box_matches
  settings_unit failed
  touch "$GH/github-down"

  ends 1 "deploy: timeout $url"
}

@test "wait-deploy: a recorded failure ends nothing when GitHub stops answering before the deployment's status" {
  given_box_matches
  recorded deploy failure
  requested
  at_each_look "touch '$GH/github-down'"

  ends 1 "deploy: timeout $url"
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
