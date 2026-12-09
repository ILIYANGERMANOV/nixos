#!/usr/bin/env bats
# shellcheck disable=SC2312 # a masked failure fails the assertion around it
# The driver's pure decisions: its wake, one case per state a session can
# leave the run in, the limits watcher's and its count of Continue answers;
# its cost sum and the agent a session starts as. harness-dry-run.bats drives
# whole flows through them.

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

# Session result files in order, each `<session id> <total_cost_usd>`.
results() {
  local n=0 sid usd
  while read -r sid usd; do
    n=$((n + 1))
    printf '{"session_id": "%s", "total_cost_usd": %s}\n' "$sid" "$usd" >"$BATS_TEST_TMPDIR/$n.json"
    echo "$BATS_TEST_TMPDIR/$n.json"
  done
}

@test "a resumed session's cost is its last figure, which holds its earlier spend" {
  mapfile -t files < <(results <<<$'a 1.00\na 1.50')

  run_cost "${files[@]}" | jq -e '. == 1.5'
}

@test "the costs of different sessions add up" {
  mapfile -t files < <(results <<<$'a 1.00\nb 0.50\na 1.25')

  run_cost "${files[@]}" | jq -e '. == 1.75'
}

@test "the agent the run starts as reaches its first session and every resume" {
  run="$BATS_TEST_TMPDIR" harness="$BATS_TEST_TMPDIR/harness" max_turns=1 api_ms=0 denials=0 sessions=0
  in_world() { "$@"; }
  stub_harness "$harness"
  mkdir -p "$run/sessions"
  agent=(--agent review-lead)

  session "$BATS_TEST_TMPDIR" go
  session "$BATS_TEST_TMPDIR" Continue. "$sid"

  [ "$(sed -n 3,4p "$BATS_TEST_TMPDIR/argv.1")" = $'--agent\nreview-lead' ]
  [ "$(sed -n 3,6p "$BATS_TEST_TMPDIR/argv.2")" = $'--agent\nreview-lead\n--resume\nsid-1' ]
}

# A claude-kategory in harness dir $1 that records its argv as argv.<n> and
# prints a result.
stub_harness() {
  mkdir -p "$1/bin"
  # shellcheck disable=SC2016 # the stub's body expands when it runs
  printf '#!%s
n=$(($(cat %q/count 2>/dev/null || echo 0) + 1))
echo "$n" >%q/count
printf "%%s\\n" "$@" >%q/argv.$n
printf "{\\"session_id\\":\\"sid-%%s\\",\\"duration_ms\\":1,\\"num_turns\\":1,\\"subtype\\":\\"success\\",\\"permission_denials\\":[]}\\n" "$n"
' "$BASH" "$BATS_TEST_TMPDIR" "$BATS_TEST_TMPDIR" "$BATS_TEST_TMPDIR" >"$1/bin/claude-kategory"
  chmod +x "$1/bin/claude-kategory"
}
