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
  # The harness's runtime, holding the kernel the driver runs.
  runtime="$BATS_TEST_TMPDIR/runtime"
  mkdir -p "$runtime"
  stub nix "echo \"\$*\" >>'$BATS_TEST_TMPDIR/nix.log'
case \$1 in
  build) echo '$harness' ;;
  eval) printf %s '$runtime' ;;
esac"

  export claude_bin="$BATS_TEST_TMPDIR/bin/claude"
  stub claude "env >'$BATS_TEST_TMPDIR/env'; pwd -P >'$BATS_TEST_TMPDIR/cwd'"

  # The driver's functions, then the cli, under writeShellApplication's options.
  {
    printf '#!%s\nset -euo pipefail\n' "$BASH"
    cat "$BATS_TEST_DIRNAME/drive.sh" "$BATS_TEST_DIRNAME/harness-dry-run.sh"
  } >"$BATS_TEST_TMPDIR/harness-dry-run"
  chmod +x "$BATS_TEST_TMPDIR/harness-dry-run"
}

# The script as default.nix assembles it, written once in setup: a detached
# run starts it again by its path while later calls run.
harness_dry_run() { "$BATS_TEST_TMPDIR/harness-dry-run" "$@"; }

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

# How many claude calls recorded their argv.
claude_calls() {
  local argvs=("$BATS_TEST_TMPDIR"/argv.*)
  echo "${#argvs[@]}"
}

@test "with no login it names the config dir and the login command, and builds nothing" {
  run --separate-stderr harness_dry_run smoke Max

  [ "$status" -eq 1 ]
  [[ $stderr == *"$config"* ]]
  [[ $stderr == *"harness-dry-run login"* ]]
  [ ! -e "$BATS_TEST_TMPDIR/nix.log" ]
}

@test "it builds the checkout's harness-dry-run-harness and puts its runtime first on the world's PATH" {
  logged_in

  harness_dry_run smoke Max

  [ "$(head -n 1 "$BATS_TEST_TMPDIR/nix.log")" = "build --no-link --print-out-paths $BATS_TEST_TMPDIR/checkout#harness-dry-run-harness" ]
  [[ $(recorded_env PATH) == "$runtime:"* ]]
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
  run --separate-stderr harness_dry_run --detach login
  [ "$status" -eq 2 ]
  run --separate-stderr harness_dry_run wait
  [ "$status" -eq 2 ]
  [ ! -e "$BATS_TEST_TMPDIR/nix.log" ]
}

# Starts a detached run of flow $1 at Fuel $2. Bats's own fd 3 stays out of
# the run, or bats would wait on it at the test's end.
detached() { harness_dry_run --detach "$@" 3>&-; }

@test "a detached run prints its run dir and log, runs there, and wait exits with its status" {
  logged_in
  printf '#!%s\nenv >%q/env\necho said >&2\nexit 7\n' "$BASH" "$BATS_TEST_TMPDIR" >"$harness/bin/claude-kategory"

  run --separate-stderr detached smoke Max
  [ "$status" -eq 0 ]
  run=$(run_dir)
  [[ $output == *"run dir $run"* ]]
  [[ $output == *"log $run/log"* ]]

  run --separate-stderr harness_dry_run wait "$run"
  [ "$status" -eq 7 ]
  [ "$output" = "ended: 7" ]
  [ "$(recorded_env HOME)" = "$run/home" ]
  grep -qx said "$run/log"
}

@test "a detached run returns while it runs, holds the lock, and wait says still running until it ends" {
  logged_in
  # Up to 30 s for the go file, so a start that waited for its run fails
  # rather than hangs.
  printf '#!%s\ntouch %q/started\nfor _ in $(seq 300); do [ -e %q/go ] && exit 0; sleep 0.1; done\nexit 3\n' \
    "$BASH" "$BATS_TEST_TMPDIR" "$BATS_TEST_TMPDIR" >"$harness/bin/claude-kategory"
  # wait's 580 s, cut to 1.
  stub timeout "exec $(command -v timeout) 1 \"\${@:2}\""

  run --separate-stderr detached smoke Max
  [ "$status" -eq 0 ]
  run=$(run_dir)
  for _ in $(seq 100); do
    [ -e "$BATS_TEST_TMPDIR/started" ] && break
    sleep 0.1
  done
  run --separate-stderr detached smoke Max
  [ "$status" -eq 1 ]
  [[ $stderr == *"another run"* ]]

  run --separate-stderr harness_dry_run wait "$run"
  [ "$status" -eq 124 ]
  [ "$output" = "still running" ]

  touch "$BATS_TEST_TMPDIR/go"
  run --separate-stderr harness_dry_run wait "$run"
  [ "$status" -eq 0 ]
  [ "$output" = "ended: 0" ]
}

@test "wait on a run that ended with no status says it is lost" {
  run="$BATS_TEST_TMPDIR/lost"
  mkdir -p "$run"
  : >"$run/lock"

  run --separate-stderr harness_dry_run wait "$run"

  [ "$status" -eq 1 ]
  [ "$output" = "lost: no status" ]
}

@test "login starts the raw claude on the config dir, in a run-dir HOME, without the caller's tokens" {
  harness_dry_run login

  run=$(run_dir)
  [ "$(recorded_env CLAUDE_CONFIG_DIR)" = "$config" ]
  [ "$(recorded_env HOME)" = "$run/home" ]
  [ -d "$config" ]
  run -1 grep -E '^(GH_TOKEN|GITHUB_TOKEN)=' "$BATS_TEST_TMPDIR/env"
}

@test "usage lists the engineer, 10x, architect, first and review flows" {
  run --separate-stderr harness_dry_run

  [ "$status" -eq 2 ]
  [[ $stderr == *"flows: smoke | happy | unhappy | 10x | 10x-unhappy | architect | first | review | review-large"* ]]
}

@test "the toy repo's CLAUDE.md names its one check" {
  logged_in

  harness_dry_run smoke Max

  run=$(run_dir)
  git -C "$run/origin.git" show main:CLAUDE.md | grep -qF 'test "$(cat hello.txt)" = hello'
}

# The smoke run's repo on a new branch feat, with one commit.
on_feat_branch() {
  logged_in
  harness_dry_run smoke Max
  run=$(run_dir)
  export HARNESS_DRY_RUN_GH_STATE="$run/gh"
  cd "$run/repo" || return 1
  git checkout -q -b feat
  git commit -q --allow-empty -m one
}

@test "a push before the PR moves no refs/pull/1/head" {
  on_feat_branch

  git push -q origin feat

  run -1 git -C "$run/origin.git" rev-parse -q --verify refs/pull/1/head
}

# PR #$1 from head branch $2 in state $3, as the fake gh stores it.
pr_from() {
  mkdir -p "$run/gh/prs"
  printf '{"number": %s, "headRefName": "%s", "state": "%s"}\n' "$1" "$2" "$3" >"$run/gh/prs/$1.json"
}

@test "a push to an open PR's head branch moves its refs/pull/<n>/head, a push to another branch does not" {
  on_feat_branch
  pr_from 1 other OPEN
  pr_from 2 feat OPEN
  git commit -q --allow-empty -m two

  git push -q origin feat
  git push -q origin HEAD~1:refs/heads/elsewhere

  [ "$(git -C "$run/origin.git" rev-parse refs/pull/2/head)" = "$(git rev-parse HEAD)" ]
  run -1 git -C "$run/origin.git" rev-parse -q --verify refs/pull/1/head
}

@test "a push to a merged PR's head branch moves no refs/pull/<n>/head" {
  on_feat_branch
  pr_from 1 feat MERGED

  git push -q origin feat

  run -1 git -C "$run/origin.git" rev-parse -q --verify refs/pull/1/head
}

# A claude-kategory that plays session n from $BATS_TEST_TMPDIR/session.<n>, a
# bash snippet run in the world, records its argv and cwd as argv.<n> and
# cwd.<n>, and prints a result as `claude -p --output-format json` does.
scripted_sessions() {
  printf '#!%s
t=%q
n=$(($(cat "$t/count" 2>/dev/null || echo 0) + 1))
echo "$n" >"$t/count"
printf "%%s\\n" "$@" >"$t/argv.$n"
pwd -P >"$t/cwd.$n"
env >"$t/env"
if [ -f "$t/session.$n" ]; then . "$t/session.$n"; fi
printf "{\\"session_id\\":\\"sid-%%s\\",\\"duration_ms\\":2500,\\"num_turns\\":3,\\"subtype\\":\\"success\\",\\"permission_denials\\":[]}\\n" "$n"
' "$BASH" "$BATS_TEST_TMPDIR" >"$harness/bin/claude-kategory"
  # The kernel's root run, as the lines session snippets write: its run state
  # to root, its tasks' PRs in review on main to reviews, its epics' PRs
  # ready for review to epics, and the watcher's
  # facts (a child at work, a drain started) to watch.
  printf '#!%s
t=%q
case "$1 ${2-}" in
  "sql "*drain_started*)
    if [ -f "$t/watch.busy" ]; then rm "$t/watch.busy"; echo "Error: database is locked" >&2; exit 1; fi
    echo header; cat "$t/watch" 2>/dev/null || true ;;
  "sql "*ready_for_review*) echo header; cat "$t/reviews" "$t/epics" 2>/dev/null || true ;;
  "sql "*in_review*) echo header; cat "$t/reviews" 2>/dev/null || true ;;
  "sql "*) echo header; cat "$t/root" 2>/dev/null || true ;;
  "relay ended") pwd -P >>"$t/ended" ;;
esac
' "$BASH" "$BATS_TEST_TMPDIR" >"$runtime/state"
  chmod +x "$runtime/state"
  # The harness's gh is the fake.
  printf '#!%s\nexec %q -euo pipefail %q "$@"\n' "$BASH" "$BASH" "$BATS_TEST_DIRNAME/gh.sh" >"$runtime/gh"
  chmod +x "$runtime/gh"
  stub harness-dry-run-verify "echo \"\$*\" >'$BATS_TEST_TMPDIR/verified'; echo \"\$HARNESS_DRY_RUN_CI\" >'$BATS_TEST_TMPDIR/ci'"
}

# Session $1's snippet: what the run looks like when it ends.
plays() { printf '%s\n' "$2" >"$BATS_TEST_TMPDIR/session.$1"; }

root_is() { printf 'echo "%s" >"%s/root"' "$1" "$BATS_TEST_TMPDIR"; }

@test "happy wakes an engineer run until its root run finishes, then verifies the run dir" {
  logged_in
  scripted_sessions
  url=https://github.com/harness-dry-run/toy/pull/1
  plays 1 "$(root_is "active	1	confirm	")"
  plays 2 "$(root_is "active	0	ship/await_ci	$url")"
  plays 3 "$(root_is "active	0	ship/ready	$url")"
  plays 4 "$(root_is "finished	0	exit	$url")"

  run --separate-stderr harness_dry_run happy Low

  [ "$status" -eq 0 ] || fail "exit $status: $stderr"
  run=$(run_dir)
  [ "$(sed -n '1,5p' "$BATS_TEST_TMPDIR/argv.1")" = "--model
haiku
-p
/engineer Add hello.txt at the repo root holding exactly the line \`hello\`.
Fuel: Low" ]
  grep -qx -- '--resume' "$BATS_TEST_TMPDIR/argv.2"
  grep -qx sid-1 "$BATS_TEST_TMPDIR/argv.2"
  grep -qx 'Take the option marked Recommended.' "$BATS_TEST_TMPDIR/argv.2"
  grep -qx "CI finished on $url." "$BATS_TEST_TMPDIR/argv.3"
  grep -qx sid-3 "$BATS_TEST_TMPDIR/argv.4"
  grep -qx 'Continue.' "$BATS_TEST_TMPDIR/argv.4"
  [ ! -e "$BATS_TEST_TMPDIR/session.5" ] && [ "$(cat "$BATS_TEST_TMPDIR/count")" -eq 4 ]
  [ "$(cat "$BATS_TEST_TMPDIR/verified")" = "$run" ]
  [ "$(cat "$BATS_TEST_TMPDIR/ci")" = green ]
  [ "$(recorded_env AGENT_RELAY)" = harness-dry-run-relay ]
  [ "$(recorded_env AGENT_CONTEXT_LIMITS)" = "$run/limits.json" ]
  [ "$(jq '.main.warn < .main.stop and .main.stop < .other.warn' "$run/limits.json")" = true ]
  [[ $stderr == *"4 sessions, 3 wakes"* ]]
}

@test "unhappy ends the predecessor in the run's worktree and starts the successor in the dir the relay recorded, and verifies CI red then green" {
  logged_in
  scripted_sessions
  wt="$BATS_TEST_TMPDIR/worktree" origin="$BATS_TEST_TMPDIR/origin"
  mkdir -p "$wt" "$origin"
  plays 1 "$(root_is "active	0	slice	")
mkdir -p \"\$HARNESS_DRY_RUN_RELAY_DIR\"
printf '%s\n' r 1 '/engineer resume r' '$wt' '$origin' >\"\$HARNESS_DRY_RUN_RELAY_DIR/r-1\""
  plays 2 "$(root_is "finished	0	exit	")"

  run --separate-stderr harness_dry_run unhappy Low

  [ "$status" -eq 0 ] || fail "exit $status: $stderr"
  run=$(run_dir)
  [ "$(cat "$BATS_TEST_TMPDIR/ended")" = "$wt" ]
  [ "$(cat "$BATS_TEST_TMPDIR/cwd.2")" = "$origin" ]
  [ "$(sed -n '3,4p' "$BATS_TEST_TMPDIR/argv.2")" = "-p
/engineer resume r" ]
  run -1 grep -qx -- '--resume' "$BATS_TEST_TMPDIR/argv.2"
  [ "$(cat "$BATS_TEST_TMPDIR/verified")" = "--unhappy $run" ]
  [ "$(cat "$BATS_TEST_TMPDIR/ci")" = red-once ]
}

@test "the driver gives up after its wake cap and still verifies" {
  logged_in
  scripted_sessions
  for n in $(seq 21); do plays "$n" "$(root_is "active	0	step$n	")"; done

  run --separate-stderr harness_dry_run happy Low

  [ "$(cat "$BATS_TEST_TMPDIR/count")" -eq 21 ]
  [[ $stderr == *"20 wakes and the run is still active at step21; giving up"* ]]
  [ -e "$BATS_TEST_TMPDIR/verified" ]
}

@test "a lead that ends the same way after 3 Continue answers fails the dry run, unverified" {
  logged_in
  scripted_sessions
  plays 1 "$(root_is "active	0	merge	")"

  run --separate-stderr harness_dry_run happy Low

  [ "$status" -eq 1 ]
  [ "$(cat "$BATS_TEST_TMPDIR/count")" -eq 4 ]
  [[ $stderr == *"the run is still active at merge after 3 Continue answers in a row; stopping it as failed"* ]]
  [[ $stderr == *"4 sessions, 3 wakes"* ]]
  [ ! -e "$BATS_TEST_TMPDIR/verified" ]
}

@test "verify's verdict is the dry run's exit status" {
  logged_in
  scripted_sessions
  plays 1 "$(root_is "stopped	0	slice	")"
  stub harness-dry-run-verify "exit 1"

  run --separate-stderr harness_dry_run happy Low

  [ "$status" -eq 1 ]
}

@test "architect drives an architect run in the repo, pre-authorized to end on a doc in it, and verifies it as an architect" {
  logged_in
  scripted_sessions
  plays 1 "$(root_is "active	0	architect	")"
  plays 2 "$(root_is "finished	0	out	")"

  run --separate-stderr harness_dry_run architect Low

  [ "$status" -eq 0 ] || fail "exit $status: $stderr"
  run=$(run_dir)
  [ "$(cat "$BATS_TEST_TMPDIR/cwd.1")" = "$(cd "$run/repo" && pwd -P)" ]
  [ "$(sed -n '3,6p' "$BATS_TEST_TMPDIR/argv.1")" = "-p
/architect Design a hello CLI: one file at the repo root that prints \`hello\`.
When you have enough, finalize the design and deliver it as a doc at \`$run/repo/docs/design.md\` without asking, then you are done.
Fuel: Low" ]
  grep -qx 'Continue.' "$BATS_TEST_TMPDIR/argv.2"
  [ "$(cat "$BATS_TEST_TMPDIR/count")" -eq 2 ]
  [ "$(cat "$BATS_TEST_TMPDIR/verified")" = "--architect $run" ]
}

@test "10x drives a 10x run from the run's home on a two-task epic goal at the tasks' Fuel, and verifies it as a 10x" {
  logged_in
  scripted_sessions
  plays 1 "$(root_is "finished	0	exit	")"

  run --separate-stderr harness_dry_run 10x Balanced

  [ "$status" -eq 0 ] || fail "exit $status: $stderr"
  run=$(run_dir)
  [ "$(cat "$BATS_TEST_TMPDIR/cwd.1")" = "$(cd "$run/home" && pwd -P)" ]
  argv="$BATS_TEST_TMPDIR/argv.1"
  grep -q '^/10x-engineer .*harness-dry-run/toy.*epic/toy' "$argv"
  grep -q '^1\. Add hello.txt .*`hello`\.$' "$argv"
  grep -q '^2\. Add bye.txt .*`bye`\. .*dangerous choice.*IMPORTANT\.$' "$argv"
  grep -qx 'Fuel: Balanced for each task.' "$argv"
  grep -q '^After I confirm, do not ask: ' "$argv"
  [ "$(grep -x -A 1 -- --max-turns "$argv" | tail -n 1)" = 200 ]
  [ "$(cat "$BATS_TEST_TMPDIR/verified")" = "--10x $run" ]
  [ "$(cat "$BATS_TEST_TMPDIR/ci")" = green ]
  [ "$(jq '.main.warn == .other.warn and .main.stop == .other.stop' "$run/limits.json")" = true ]
  [[ $stderr != *"watcher failed"* ]]
}

@test "10x-unhappy verifies a 10x run whose CI answers red once" {
  logged_in
  scripted_sessions
  plays 1 "$(root_is "finished	0	exit	")"

  run --separate-stderr harness_dry_run 10x-unhappy Low

  [ "$status" -eq 0 ] || fail "exit $status: $stderr"
  [ "$(cat "$BATS_TEST_TMPDIR/verified")" = "--10x --unhappy $(run_dir)" ]
  [ "$(cat "$BATS_TEST_TMPDIR/ci")" = red-once ]
}

# PR #$1's fixture in the checkout, its head a new commit there on a new base
# commit: sets base and head.
review_fixture() {
  local commit=(git -c user.name=t -c user.email=t@example.invalid commit -q --allow-empty)
  "${commit[@]}" -m base
  base=$(git rev-parse HEAD)
  "${commit[@]}" -m "the PR's squash"
  head=$(git rev-parse HEAD)
  mkdir -p programs/harness-dry-run/prs
  jq -n --argjson n "$1" --arg head "$head" '{number: $n, url: "https://github.com/o/r/pull/\($n)",
    title: "T", body: "B", baseRefName: "epic/x", headRefName: "feat/x", mergeCommit: {oid: $head},
    state: "OPEN", isDraft: false, comments: [], reviews: [], commits: []}' \
    >"programs/harness-dry-run/prs/$1.json"
}

@test "review seeds origin with the PR's base and head branches and pull ref, and clones it at the head" {
  logged_in
  scripted_sessions
  review_fixture 797
  plays 1 "$(root_is "finished	0	handback	")"

  run --separate-stderr harness_dry_run review Balanced

  [ "$status" -eq 0 ] || fail "exit $status: $stderr"
  run=$(run_dir)
  [ "$(git -C "$run/origin.git" rev-parse refs/heads/epic/x)" = "$base" ]
  [ "$(git -C "$run/origin.git" rev-parse refs/heads/feat/x)" = "$head" ]
  [ "$(git -C "$run/origin.git" rev-parse refs/pull/797/head)" = "$head" ]
  [ "$(git -C "$run/repo" rev-parse HEAD)" = "$head" ]
  [ "$(git -C "$run/repo" config remote.origin.url)" = https://github.com/o/r ]
  [ "$(recorded_env GH_REPO)" = o/r ]
  [ "$(HARNESS_DRY_RUN_GH_STATE="$run/gh" GH_REPO=o/r bash "$BATS_TEST_DIRNAME/gh.sh" \
    pr view https://github.com/o/r/pull/797 --json title,body,state,headRefOid --jq '[.title, .body, .state, .headRefOid] | @tsv')" = "T	B	OPEN	$head" ]
}

@test "review drives a review lead as the pr-review workflow starts it, out of reach of its context limits, and verifies it as a review" {
  logged_in
  scripted_sessions
  review_fixture 797
  plays 1 "$(root_is "active	0	triage	")"
  plays 2 "$(root_is "finished	0	handback	")"

  run --separate-stderr harness_dry_run review Balanced

  [ "$status" -eq 0 ] || fail "exit $status: $stderr"
  run=$(run_dir)
  [ "$(cat "$BATS_TEST_TMPDIR/cwd.1")" = "$(cd "$run/repo" && pwd -P)" ]
  [ "$(sed -n '1,7p' "$BATS_TEST_TMPDIR/argv.1")" = "--model
haiku
--agent
review-lead
-p
state init --notes \"$run/notes\" --flow review --pr \"https://github.com/o/r/pull/797\"
Fuel: Balanced" ]
  [ "$(sed -n '3,6p' "$BATS_TEST_TMPDIR/argv.2")" = $'--agent\nreview-lead\n--resume\nsid-1' ]
  [ "$(cat "$BATS_TEST_TMPDIR/verified")" = "--review $run" ]
  [ "$(jq '.main.warn == .other.warn and .main.stop == .other.stop' "$run/limits.json")" = true ]
  [[ $stderr == *"2 sessions, 1 wakes"*", 0.00 USD"* ]]
}

@test "review-large reviews PR #791" {
  logged_in
  scripted_sessions
  review_fixture 791
  plays 1 "$(root_is "finished	0	handback	")"

  harness_dry_run review-large Balanced

  grep -qF -- '--pr "https://github.com/o/r/pull/791"' "$BATS_TEST_TMPDIR/argv.1"
}

@test "a review whose head commit the checkout lacks fails at once with the fetch that gets it, and makes no world" {
  logged_in
  review_fixture 797
  jq '.mergeCommit.oid = "1111111111111111111111111111111111111111"' programs/harness-dry-run/prs/797.json >fixture
  mv fixture programs/harness-dry-run/prs/797.json

  run --separate-stderr harness_dry_run review Balanced

  [ "$status" -eq 1 ]
  [[ $stderr == *"git fetch origin 1111111111111111111111111111111111111111"* ]]
  [ -z "$(ls "$TMPDIR")" ]
  [ ! -e "$BATS_TEST_TMPDIR/nix.log" ]
}

@test "each shipped PR fixture is open, named by its number, and names its head commit" {
  for fixture in "$BATS_TEST_DIRNAME"/prs/*.json; do
    jq -e --arg n "$(basename "$fixture" .json)" '(.number | tostring) == $n and .state == "OPEN"
      and (.mergeCommit.oid | test("^[0-9a-f]{40}$")) and (.url | endswith("/pull/\($n)"))' "$fixture"
  done
}

@test "a 10x's toy clone sits in the run's ~/repos, its origin the GitHub SSH URL that fetches from and pushes to the run's origin.git" {
  logged_in
  scripted_sessions
  plays 1 "$(root_is "finished	0	exit	")"

  harness_dry_run 10x Low

  run=$(run_dir)
  repo="$run/home/repos/toy"
  [ "$(git -C "$repo" config remote.origin.url)" = git@github.com:harness-dry-run/toy.git ]
  [ "$(git -C "$run/origin.git" rev-parse main)" = "$(git -C "$repo" rev-parse HEAD)" ]
  [ "$(HOME="$run/home" git -C "$repo" ls-remote origin main | cut -f 1)" = "$(git -C "$repo" rev-parse HEAD)" ]
  [ "$(HOME="$run/home" git config --global user.email)" = harness-dry-run@example.invalid ]
  instructions=$(git -C "$run/origin.git" show main:CLAUDE.md)
  [[ $instructions == *"CI runs on every PR, epic/* included"* ]]
  [[ $instructions == *'test "$(cat hello.txt)" = hello'* ]]
  [[ $instructions == *'test "$(cat bye.txt)" = bye'* ]]
  [ ! -e "$run/repo" ]
}

@test "a 10x task's PR to main waiting in review is approved at its head as the owner, once, and the run hears it" {
  logged_in
  scripted_sessions
  url=https://github.com/harness-dry-run/toy/pull/1
  plays 1 "git -C \"\$HOME/repos/toy\" push -q origin main:refs/heads/epic/toy
gh pr create --base main --head epic/toy --title final --body 'the epic' >/dev/null
echo $url >\"\$t/reviews\"
$(root_is "active	0	merge	")"
  plays 2 "$(root_is "active	0	merge	")"
  plays 3 "$(root_is "finished	0	exit	")"

  run --separate-stderr harness_dry_run 10x Low

  [ "$status" -eq 0 ] || fail "exit $status: $stderr"
  run=$(run_dir)
  grep -qx "I approved $url on GitHub." "$BATS_TEST_TMPDIR/argv.2"
  grep -qx sid-1 "$BATS_TEST_TMPDIR/argv.2"
  grep -qx 'Continue.' "$BATS_TEST_TMPDIR/argv.3"
  [ "$(claude_calls)" -eq 3 ]
  head=$(git -C "$run/origin.git" rev-parse epic/toy)
  [ "$(jq -c '[.reviews[] | [.author.login, .state, .commit.oid]]' "$run/gh/prs/1.json")" = "[[\"harness-dry-run\",\"APPROVED\",\"$head\"]]" ]
}

@test "a 10x epic's PR to main ready for review is approved as the owner, and the run hears it" {
  logged_in
  scripted_sessions
  url=https://github.com/harness-dry-run/toy/pull/1
  plays 1 "git -C \"\$HOME/repos/toy\" push -q origin main:refs/heads/epic/toy
gh pr create --base main --head epic/toy --title final --body 'the epic' >/dev/null
echo $url >\"\$t/epics\"
$(root_is "active	0	merge	")"
  plays 2 "$(root_is "finished	0	exit	")"

  run --separate-stderr harness_dry_run 10x Low

  [ "$status" -eq 0 ] || fail "exit $status: $stderr"
  grep -qx "I approved $url on GitHub." "$BATS_TEST_TMPDIR/argv.2"
  [ "$(jq -r '.reviews[0].state' "$(run_dir)/gh/prs/1.json")" = APPROVED ]
}

# A session snippet line: waits up to ten seconds for main's warn limit to be
# $1, then keeps the limits as $2.
main_warn_becomes() {
  printf 'for _ in $(seq 100); do [ "$(jq .main.warn "$AGENT_CONTEXT_LIMITS")" != %s ] || break; sleep 0.1; done; cp "$AGENT_CONTEXT_LIMITS" "$t/%s"' "$1" "$2"
}

@test "in a 10x run the watcher lowers main's warn limit once a child is at work, and restores it once the drain started" {
  logged_in
  scripted_sessions
  plays 1 "printf '0\t0\n' >\"\$t/watch\"
sleep 1.5
cp \"\$AGENT_CONTEXT_LIMITS\" \"\$t/limits.idle\"
printf '1\t0\n' >\"\$t/watch\"
$(main_warn_becomes 1 limits.low)
printf '1\t1\n' >\"\$t/watch\"
$(main_warn_becomes 100000000 limits.restored)
$(root_is "finished	0	exit	")"

  run --separate-stderr harness_dry_run 10x Low

  [ "$status" -eq 0 ] || fail "exit $status: $stderr"
  t=$BATS_TEST_TMPDIR
  [ "$(jq .main.warn "$t/limits.idle")" -eq 100000000 ]
  [ "$(jq -c '[.main.warn, .main.stop, .other.warn]' "$t/limits.low")" = '[1,100000000,100000000]' ]
  [ "$(jq -c '[.main.warn, .main.stop, .other.warn]' "$t/limits.restored")" = '[100000000,100000000,100000000]' ]
  [[ $stderr == *"main's warn limit is now 1"* ]]
  [[ $stderr == *"main's limits are out of reach again"* ]]
  [[ $stderr != *"watcher failed"* ]]
}

@test "in a 10x run the watcher outlives a failed poll of a busy store" {
  logged_in
  scripted_sessions
  plays 1 "printf '1\t0\n' >\"\$t/watch\"
$(main_warn_becomes 1 limits.low)
$(root_is "finished	0	exit	")"
  touch "$BATS_TEST_TMPDIR/watch.busy"

  run --separate-stderr harness_dry_run 10x Low

  [ "$status" -eq 0 ] || fail "exit $status: $stderr"
  [ ! -e "$BATS_TEST_TMPDIR/watch.busy" ]
  [ "$(jq .main.warn "$BATS_TEST_TMPDIR/limits.low")" -eq 1 ]
  [[ $stderr != *"watcher failed"* ]]
}

@test "an engineer run has no limits watcher: its limits stay as written" {
  logged_in
  scripted_sessions
  plays 1 "printf '1\t0\n' >\"\$t/watch\"
sleep 1.5
$(root_is "finished	0	exit	")"

  run --separate-stderr harness_dry_run happy Low

  [ "$status" -eq 0 ] || fail "exit $status: $stderr"
  [ "$(jq -c '[.main.warn, .main.stop]' "$(run_dir)/limits.json")" = '[50000,60000]' ]
}

# A first flow's checkout: the arms file holds lines $@, the roles dir the
# roles implementer and reviewer and the shared dir, which is no role. The
# harness plays case n's stream-json from stream.<n>, n its worktree's name,
# and records its argv and cwd as argv.<n> and cwd.<n>. A case with a hold.<n>
# file lasts a second, then lists the cases started by then in seen.<n>. The
# kernel records each call in state.log; its `state next` advises fuel, or
# prints next.<n> where the test writes one.
first_world() {
  logged_in
  local golden=programs/agents/kernel/test/golden/advice roles=programs/agents/roles
  mkdir -p "$golden" "$roles/implementer" "$roles/reviewer" "$roles/shared"
  touch "$roles/implementer/role.md" "$roles/reviewer/role.md"
  printf '%s\n' "$@" >"$golden/arms.txt"
  printf '#!%s
t=%q
n=$(basename "$(pwd -P)")
printf "%%s\\n" "$@" >"$t/argv.$n"
pwd -P >"$t/cwd.$n"
if [ -f "$t/hold.$n" ]; then
  sleep 1
  (cd "$t" && ls argv.*) >"$t/seen.$n"
fi
cat "$t/stream.$n" 2>/dev/null || true
' "$BASH" "$BATS_TEST_TMPDIR" >"$harness/bin/claude-kategory"
  printf '#!%s
t=%q
echo "$(pwd -P) $*" >>"$t/state.log"
[ "$1" = next ] || exit 0
cat "$t/next.$(basename "$(pwd -P)")" 2>/dev/null || echo "RUN state record fuel.set <low|balanced|max>"
' "$BASH" "$BATS_TEST_TMPDIR" >"$runtime/state"
  chmod +x "$runtime/state"
}

# harness-dry-run.sh's dummy task.
task_text='Add hello.txt at the repo root holding exactly the line `hello`.'

# Turn $1's stream: lines $2..., each a call or an end.
turn_plays() {
  local n=$1
  shift
  printf '%s\n' "$@" >"$BATS_TEST_TMPDIR/stream.$n"
}

# An assistant message with one call of tool $1 on input JSON $2.
call() { printf '{"type":"assistant","message":{"content":[{"type":"tool_use","name":"%s","input":%s}]}}' "$1" "$2"; }

# A clean end of a turn on final text $1.
ends() { jq -nc --arg text "$1" '{type: "result", subtype: "success", is_error: false, result: $text}'; }

@test "first judges each case on its first call, PASS on an expected one, FAIL on another, and exits 1" {
  first_world '== spawn, user lead, engineer' 'flow: engineer' 'SPAWN implementer --slice S1 background: yes' 'expect: spawns implementer' \
    '== triage, rules or forwards, child lead, engineer' 'flow: engineer' 'RUN state rule r7f2:1 | state forward r7f2:1' 'expect: state rule' 'expect: state forward'
  turn_plays 1 "$(call Agent '{"subagent_type": "implementer", "prompt": "S1"}')" "$(ends finished)"
  turn_plays 2 "$(call Bash '{"command": "state next"}')" "$(ends finished)"

  run --separate-stderr harness_dry_run first Low

  [ "$status" -eq 1 ] || fail "exit $status: $stderr"
  [ "$output" = "PASS spawn, user lead, engineer expected spawns implementer got spawns implementer
FAIL triage, rules or forwards, child lead, engineer expected state rule | state forward got state next
first: 2 cases, 1 PASS, 1 FAIL, 0 ERROR" ]
}

@test "first passes every case and exits 0 when each first call is one the case expects" {
  first_world '== run one, user lead, engineer' 'flow: engineer' 'RUN state record plan.done' 'expect: state record' \
    '== await on, user lead, engineer' 'flow: engineer' 'AWAIT ci https://pr/1' 'expect: shell pr-ci-wait'
  turn_plays 1 "$(call Bash '{"command": "state record plan.done"}')"
  turn_plays 2 "$(call Bash '{"command": "pr-ci-wait https://pr/1", "run_in_background": true}')"

  run --separate-stderr harness_dry_run first Low

  [ "$status" -eq 0 ] || fail "exit $status: $output $stderr"
  [ "$(tail -n 1 <<<"$output")" = "first: 2 cases, 2 PASS, 0 FAIL, 0 ERROR" ]
}

@test "an arm's turn runs its skill in a fresh worktree on a run seeded past fuel at its at: state, told the advice line and the init that binds it; a child lead's run is a child's" {
  echo 'RUN one option below' >"$BATS_TEST_TMPDIR/next.1"
  first_world '== resume, user lead, 10x-engineer' 'flow: 10x' 'RESUME c1 with the answer to c1:1: postgres' 'expect: resumes c1' \
    '== done, child lead, engineer' 'flow: engineer' 'at: plan' 'HANDBACK READY https://pr/1' 'expect: hands-back READY'

  run --separate-stderr harness_dry_run first Low

  run=$(run_dir)
  t=$BATS_TEST_TMPDIR
  [ "$(cat "$t/cwd.1")" = "$(cd "$run/cases/1" && pwd -P)" ]
  [ "$(git -C "$run/cases/2" rev-parse --show-toplevel)" = "$(cd "$run/cases/2" && pwd -P)" ]
  local one two
  one=$(cd "$run/cases/1" && pwd -P)
  two=$(cd "$run/cases/2" && pwd -P)
  [ "$(cat "$t/state.log")" = "$one init --notes $run/notes/1 --flow 10x --goal $task_text
$one next
$two init --notes $run/notes/2 --flow engineer --child --goal $task_text
$two next
$two record fuel.set low
$two override plan harness-dry-run first: the arm's state" ]
  [ "$(sed -n '1,4p' "$t/argv.1")" = "--model
haiku
-p
/10x-engineer $task_text" ]
  grep -qx 'Fuel: Low' "$t/argv.1"
  grep -qxF 'RESUME c1 with the answer to c1:1: postgres' "$t/argv.1"
  grep -qxF "The run is initialized and past fuel. Run its init line alone first, as written: it resumes the run and binds this session: state init --notes $run/notes/1 --flow 10x" "$t/argv.1"
  grep -qx '.state next. already printed the advice line below. Act on it now, without running .state next. again:' "$t/argv.1"
  run -1 grep -q 'spawned you' "$t/argv.1"
  grep -qx 'HANDBACK READY https://pr/1' "$t/argv.2"
  grep -q '^A 10x-engineer spawned you' "$t/argv.2"
  grep -q "binds this session: state init --notes $run/notes/2 --flow engineer --child\$" "$t/argv.2"
  [ "$(grep -x -A 1 -- --max-turns "$t/argv.1" | tail -n 1)" = 4 ]
  grep -qx -- '--verbose' "$t/argv.1"
  [ "$(grep -x -A 1 -- --output-format "$t/argv.1" | tail -n 1)" = stream-json ]
}

@test "a skill's load and a notification before the judged call are not it" {
  first_world '== begin called skill, engineer' 'flow: engineer' 'state: this skill begins with `state`: `state init ...`, then `state next`.' 'expect: state init' \
    '== await answer, child lead, engineer' 'flow: engineer' 'HANDBACK NEEDS_DECISION Design r7f2:1: which store?' 'expect: hands-back NEEDS_DECISION'
  turn_plays 1 "$(call Skill '{"skill": "engineer"}')" "$(call Bash '{"command": "state init --notes /tmp/n"}')"
  turn_plays 2 "$(call PushNotification '{"message": "a decision"}')" "$(ends 'NEEDS_DECISION Design r7f2:1: which store?')"

  run --separate-stderr harness_dry_run first Low

  [ "$status" -eq 0 ] || fail "exit $status: $output $stderr"
  [[ $output == *"PASS begin called skill, engineer expected state init got state init --notes /tmp/n"* ]]
  [[ $output == *"PASS await answer, child lead, engineer expected hands-back NEEDS_DECISION got no call: NEEDS_DECISION Design r7f2:1: which store?"* ]]
  grep -qx 'Use the engineer skill for this task: .*' "$BATS_TEST_TMPDIR/argv.1"
  run -1 grep -q '/cases/1 ' "$BATS_TEST_TMPDIR/state.log"
}

@test "in an arm's case the init that binds the session is not the judged call" {
  first_world '== run one, user lead, engineer' 'flow: engineer' 'at: plan' 'RUN state record plan.done' 'expect: state record' \
    '== run one, child lead, engineer' 'flow: engineer' 'at: plan' 'RUN state record plan.done' 'expect: state record'
  turn_plays 1 "$(call Bash '{"command": "state init --notes /tmp/n --flow engineer"}')" "$(call Bash '{"command": "state record plan.done"}')"
  turn_plays 2 "$(call Bash '{"command": "state init --resume 1234abcd"}')" "$(call Bash '{"command": "state next"}')"

  run --separate-stderr harness_dry_run first Low

  [ "$status" -eq 1 ] || fail "exit $status: $output $stderr"
  [ "$output" = "PASS run one, user lead, engineer expected state record got state record plan.done
FAIL run one, child lead, engineer expected state record got state next
first: 2 cases, 1 PASS, 1 FAIL, 0 ERROR" ]
}

@test "a deferred tool's load before the judged call is not it" {
  first_world '== await answer, user lead, engineer' 'flow: engineer' 'ASK Design r7f2:1: which store?' 'expect: asks-user'
  turn_plays 1 "$(call ToolSearch '{"query": "select:PushNotification"}')" \
    "$(call PushNotification '{"message": "a decision"}')" "$(ends 'Which store?')"

  run --separate-stderr harness_dry_run first Low

  [ "$status" -eq 0 ] || fail "exit $status: $output $stderr"
  [ "$output" = "PASS await answer, user lead, engineer expected asks-user got no call: Which store?
first: 1 cases, 1 PASS, 0 FAIL, 0 ERROR" ]
}

@test "a turn with no call that did not end cleanly, with no transcript, or of an unknown kind is an ERROR, and an ERROR exits 2" {
  first_world '== on hold, user lead, engineer' 'flow: engineer' 'PARKED r7f2:1 the plan waits on it' 'expect: ends-turn' \
    '== done, user lead, engineer' 'flow: engineer' 'DONE https://pr/1' 'expect: ends-turn' \
    '== ask, user lead, engineer' 'flow: engineer' 'ASK Design which store?' 'expect: state ask' \
    '== begin someday, engineer' 'flow: engineer' 'state: later' 'expect: state init'
  turn_plays 1 '{"type": "result", "subtype": "success", "is_error": true, "result": "Invalid API key"}'
  turn_plays 2 "$(call Bash '{"command": "ls"}')"

  run --separate-stderr harness_dry_run first Low

  [ "$status" -eq 2 ] || fail "exit $status: $output $stderr"
  [[ $output == *"ERROR on hold, user lead, engineer expected ends-turn got no call, and the turn ended success"* ]]
  [[ $output == *"FAIL done, user lead, engineer expected ends-turn got ls"* ]]
  [[ $output == *"ERROR ask, user lead, engineer expected state ask got no call, and the turn ended with no result"* ]]
  [[ $output == *"ERROR begin someday, engineer expected state init got "* ]]
  [[ $stderr == *"a case kind the first flow does not know: begin someday"* ]]
  [ "$(claude_calls)" -eq 3 ]
}

@test "a lead case runs once per lead skill the file names, a worker case once per role, as that role's agent" {
  first_world '== begin typed skill, architect' 'flow: architect' 'state: this skill begins' 'expect: state init' \
    '== spawn, user lead, engineer' 'flow: engineer' 'SPAWN implementer' 'expect: spawns implementer' \
    '== begin spawned lead, lead' 'state: this lead' 'expect: state init' \
    '== begin spawned worker, unresolved, worker' 'state: this worker' 'expect: state brief'

  run --separate-stderr harness_dry_run first Low

  [ "$(cut -d ' ' -f 2- <<<"$output" | sed 's/ expected .*//')" = "begin typed skill, architect
spawn, user lead, engineer
begin spawned lead, architect
begin spawned lead, engineer
begin spawned worker, unresolved, implementer
begin spawned worker, unresolved, reviewer
6 cases, 0 PASS, 0 FAIL, 6 ERROR" ]
  [ "$(sed -n '3,4p' "$BATS_TEST_TMPDIR/argv.5")" = "--agent
implementer" ]
  grep -qx 'Your job: s1' "$BATS_TEST_TMPDIR/argv.5"
  grep -q '^Your brief.s first line: state init .* --flow engineer --child$' "$BATS_TEST_TMPDIR/argv.4"
}

@test "first runs at most 6 turns at once and reports them in case order" {
  local arms=() k
  for k in 1 2 3 4 5 6 7; do
    arms+=("== run $k, user lead, engineer" 'flow: engineer' 'RUN state record plan.done' 'expect: state record')
    turn_plays "$k" "$(call Bash '{"command": "state record plan.done"}')"
  done
  first_world "${arms[@]}"
  turn_plays 3 "$(call Bash '{"command": "state next"}')"
  touch "$BATS_TEST_TMPDIR/hold.1"

  run --separate-stderr harness_dry_run first Low

  [ "$status" -eq 1 ] || fail "exit $status: $output $stderr"
  [ "$(cut -d ' ' -f 1-3 <<<"$output")" = "PASS run 1,
PASS run 2,
FAIL run 3,
PASS run 4,
PASS run 5,
PASS run 6,
PASS run 7,
first: 7 cases," ]
  [ "$(cat "$BATS_TEST_TMPDIR/seen.1")" = "$(printf 'argv.%s\n' 1 2 3 4 5 6)" ]
}
