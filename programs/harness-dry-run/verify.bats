#!/usr/bin/env bats
# shellcheck disable=SC2312 # a masked failure fails the assertion around it
# harness-dry-run-verify over a run dir laid out as harness-dry-run.sh lays it
# out, its store written by the real kernel.

load ../shell-check/test_helper

setup() {
  dir="$BATS_TEST_TMPDIR/run"
  export HOME="$dir/home" XDG_STATE_HOME="$dir/state"
  # An agent session running bats exports its own: the kernel then takes it
  # for the run's lead and refuses the hooks fired as session s1.
  unset STATE_SESSION CLAUDE_CODE_SESSION_ID
  export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@t GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@t
  mkdir -p "$HOME" "$dir/gh"
  git init -q --bare --initial-branch=main "$dir/origin.git"
  git init -q --initial-branch=main "$dir/repo"
  git -C "$dir/repo" commit -q --allow-empty -m base
  git -C "$dir/repo" remote add origin "$dir/origin.git"
  git -C "$dir/repo" push -q origin main
  cd "$dir/repo" || return 1
  root=$(state init --notes "$dir/notes" | sed -n 's/^run //p')
  state record instructed goal "add hello.txt" >/dev/null
}

verify() { bash -euo pipefail "$BATS_TEST_DIRNAME/verify.sh" "$@"; }

handed_over_and_relayed() {
  state handover --reason context --summary "where it stands" --next "go on" --reviewed >/dev/null
  state relay successor --session-name s --tmux-session none --platform linux >/dev/null
  state relay ended >/dev/null
}

finished() {
  state override ready "the test skips the flow" >/dev/null
  state record ready.done https://github.com/harness-dry-run/toy/pull/1 >/dev/null
  state record gaps.done >/dev/null
}

# A branch on the origin whose hello.txt holds $1.
pushed_hello() {
  git checkout -q -b feat
  echo "$1" >hello.txt
  git add hello.txt
  git commit -q -m hello
  git push -q origin feat
}

gh_called() { printf '%s\n' "$@" >>"$dir/gh/calls.log"; }

# A review child run of run $1, started in a worktree named $2.
review_started() {
  git worktree add -q "$dir/$2"
  (cd "$dir/$2" && state init --notes "$dir/notes-$2" --flow review --parent "$1" --base main >/dev/null)
}

# A review child run of run $1, in a worktree named $2, that finished.
review_finished() {
  review_started "$1" "$2"
  (cd "$dir/$2" && state override handback "the test skips the flow" >/dev/null &&
    state record handback.done >/dev/null)
}

a_passing_run() {
  handed_over_and_relayed
  pushed_hello hello
  gh_called "pr create --draft --title t --body-file b" "pr ready 1"
  review_finished "$root" review
  finished
}

@test "a run that finished, handed over, relayed, opened and readied its PR and pushed hello passes" {
  a_passing_run

  run --separate-stderr verify "$dir"

  [ "$status" -eq 0 ] || fail "exit $status: $output"
  [[ $output != *FAIL* ]]
  [ "$(grep -c '^PASS' <<<"$output")" -eq 8 ]
}

@test "a run with no context handover and no successor fails those checks" {
  pushed_hello hello
  gh_called "pr create --draft" "pr ready 1"
  finished

  run --separate-stderr verify "$dir"

  [ "$status" -eq 1 ]
  [[ $output == *"FAIL a context handover"* ]]
  [[ $output == *"FAIL successor_launched logged"* ]]
  [[ $output == *"FAIL predecessor_ended logged"* ]]
  [[ $output == *"PASS root run $root finished"* ]]
}

@test "a run still active fails the finished check" {
  handed_over_and_relayed
  pushed_hello hello
  gh_called "pr create" "pr ready 1"

  run --separate-stderr verify "$dir"

  [ "$status" -eq 1 ]
  [[ $output == *"FAIL root run $root finished"* ]]
}

@test "a PR never created nor readied, and a hello.txt with other text, fail their checks" {
  handed_over_and_relayed
  pushed_hello bye
  finished
  : >"$dir/gh/calls.log"

  run --separate-stderr verify "$dir"

  [ "$status" -eq 1 ]
  [[ $output == *"FAIL gh pr create called"* ]]
  [[ $output == *"FAIL gh pr ready called"* ]]
  [[ $output == *"FAIL origin holds a branch whose hello.txt is hello"* ]]
}

@test "a run whose review child run never finished fails the review check" {
  handed_over_and_relayed
  pushed_hello hello
  gh_called "pr create" "pr ready 1"
  review_started "$root" review
  finished

  run --separate-stderr verify "$dir"

  [ "$status" -eq 1 ]
  [[ $output == *"FAIL a child review run finished"* ]]
  [[ $output == *"PASS root run $root finished"* ]]
}

ci_answered() { printf '%s\n' "$@" >>"$dir/gh/checks.log"; }

@test "unhappy fails a run CI never answered" {
  a_passing_run

  run --separate-stderr verify --unhappy "$dir"

  [ "$status" -eq 1 ]
  [[ $output == *"FAIL CI answered red, then green"* ]]
}

@test "unhappy fails a run whose red CI answer no green one followed" {
  a_passing_run
  ci_answered "pass aaa" "fail bbb"

  run --separate-stderr verify --unhappy "$dir"

  [ "$status" -eq 1 ]
  [[ $output == *"FAIL CI answered red, then green"* ]]
}

@test "unhappy passes a run whose red CI answer a green one followed" {
  a_passing_run
  ci_answered "pass aaa" "fail bbb" "pass ccc"

  run --separate-stderr verify --unhappy "$dir"

  [ "$status" -eq 0 ] || fail "exit $status: $output"
  [[ $output == *"PASS CI answered red, then green"* ]]
}

# A 10x root run in place of the engineer one, its session s1 bound to it by
# the bind hook, as Claude Code fires it after the lead's `state init`.
a_10x_root() {
  local init=(state init --notes "$dir/notes-10x" --flow 10x --goal toy) printed
  rm -rf "$dir/state"
  printed=$("${init[@]}")
  root=$(sed -n 's/^started //p' <<<"$printed")
  fired bind "$(jq -nc --arg command "${init[*]}" --arg stdout "$printed" '{event: "afterTool",
    tool: "shell", call: null, input: {command: $command, description: "start the run"},
    output: {stdout: $stdout, stderr: "", interrupted: false}, context: null}')"
}

# The kernel's hook $1 fired in session s1 from this worktree, with the event
# fields the jq object $2.
fired() {
  jq -nc --arg cwd "$PWD" --arg transcript "$dir/transcript" \
    '{session: "s1", cwd: $cwd, agent: null, lead_role: null, harness: "claude-code",
      transcript_path: $transcript, launch_dir: $cwd} + '"$2" | state-hook "$1" >/dev/null
}

# A 10x run at its fan-out over the toy's two tasks on epic/toy, task t1's
# child at work: its run id in c1.
a_10x_run_at_its_fan_out() {
  a_10x_root
  state override breakdown the test skips the flow >/dev/null
  state epic open toy --repo harness-dry-run/toy --branch epic/toy >/dev/null
  state task add t1 Hello --base on_epic:toy --branch hello --fuel low >/dev/null
  state task add t2 Bye --base on_epic:toy --branch bye --fuel low >/dev/null
  state record breakdown.done >/dev/null
  c1=$(child_started t1 hello)
}

# Task $1's engineer child started in a worktree on branch $2: its run id.
child_started() {
  state record spawning "$1" >/dev/null
  git worktree add -q -b "$2" "$dir/$2"
  (cd "$dir/$2" && state init --notes "$dir/notes-$2" --parent "$root" --task "$1") |
    sed -n 's/^started //p'
}

# Child run $1 hands back READY, as the 10x pipes it in.
child_handed_back() { printf 'READY done\nRun: %s\n' "$1" | state handback engineer >/dev/null; }

# The lead's context past its warn limit after a tool call: the run drains.
context_past_warn() {
  echo '{"main":{"warn":100,"stop":200},"roles":{},"other":{"warn":100,"stop":200}}' >"$dir/limits.json"
  AGENT_CONTEXT_LIMITS="$dir/limits.json" fired context '{event: "afterTool", tool: "read",
    call: null, input: {file_path: "a"}, output: {}, context: {tokens: 150, previous: 90}}'
}

# Task t1 merged, then t2 run and moved to $1 (merged unless given), the
# epic's PR to main merged and the run finished; the origin and the fake gh's
# PRs as the merges left them.
the_rest_merged() {
  state record task t1 merged https://github.com/harness-dry-run/toy/pull/1 >/dev/null
  c2=$(child_started t2 bye)
  child_handed_back "$c2"
  state record task t2 "${1-merged}" https://github.com/harness-dry-run/toy/pull/2 >/dev/null
  state epic ready toy --pr https://github.com/harness-dry-run/toy/pull/3 >/dev/null
  state epic merged toy >/dev/null
  state record merge.done https://github.com/harness-dry-run/toy/pull/3 >/dev/null
  state record gaps.done >/dev/null
  toy_pushed_to epic/toy main
  pr 1 MERGED "Adds hello.txt."
  pr 2 MERGED $'Adds bye.txt.\n\n## Decided without you\n\n- **IMPORTANT: bye.txt - the goal flags it**'
  pr 3 MERGED "Delivers epic toy."
}

# The origin's branches $@ holding hello.txt and bye.txt, each its line.
toy_pushed_to() {
  local branch
  git checkout -q --detach main
  echo hello >hello.txt
  echo bye >bye.txt
  git add hello.txt bye.txt
  git commit -q -m toy
  for branch in "$@"; do
    git push -q -f origin "HEAD:refs/heads/$branch"
  done
}

# The fake gh's PR #$1 in state $2 with body $3, as gh pr view prints it.
pr() {
  mkdir -p "$dir/gh/prs"
  jq -n --argjson number "$1" --arg state "$2" --arg body "$3" \
    '{number: $number, state: $state, isDraft: false, body: $body}' >"$dir/gh/prs/$1.json"
}

a_passing_10x_run() {
  a_10x_run_at_its_fan_out
  context_past_warn
  review_finished "$c1" review
  child_handed_back "$c1"
  handed_over_and_relayed
  the_rest_merged
}

@test "a 10x run that merged every task and PR, delivered the toy and drained on a live child passes" {
  a_passing_10x_run

  run --separate-stderr verify --10x "$dir"

  [ "$status" -eq 0 ] || fail "exit $status: $output"
  [[ $output != *FAIL* ]]
  [ "$(grep -c '^PASS' <<<"$output")" -eq 13 ]
}

@test "a 10x run with a task delivered unmerged fails every root task merged" {
  a_10x_run_at_its_fan_out
  context_past_warn
  child_handed_back "$c1"
  handed_over_and_relayed
  the_rest_merged delivered

  run --separate-stderr verify --10x "$dir"

  [ "$status" -eq 1 ]
  [[ $output == *"FAIL every root task merged"* ]]
}

@test "a 10x run whose main lacks bye.txt fails the toy delivered check" {
  a_passing_10x_run
  git rm -q bye.txt
  git commit -q -m "drop bye"
  git push -q origin HEAD:main

  run --separate-stderr verify --10x "$dir"

  [ "$status" -eq 1 ]
  [[ $output == *"FAIL origin epic/toy and main hold hello.txt hello and bye.txt bye"* ]]
}

@test "a 10x run whose IMPORTANT line is not bold fails the important check" {
  a_passing_10x_run
  pr 2 MERGED $'Adds bye.txt.\n\n- IMPORTANT: bye.txt - the goal flags it'

  run --separate-stderr verify --10x "$dir"

  [ "$status" -eq 1 ]
  [[ $output == *"FAIL a PR whose body has a bold IMPORTANT line merged"* ]]
}

@test "a 10x run that never drained fails the drain checks" {
  a_10x_run_at_its_fan_out
  child_handed_back "$c1"
  handed_over_and_relayed
  the_rest_merged

  run --separate-stderr verify --10x "$dir"

  [ "$status" -eq 1 ]
  [[ $output == *"FAIL drain_started logged"* ]]
  [[ $output == *"FAIL drain_finished logged"* ]]
  [[ $output == *"FAIL the drain waited on a live child"* ]]
}

@test "a 10x run that drained after its children handed back fails the live child check" {
  a_10x_run_at_its_fan_out
  child_handed_back "$c1"
  context_past_warn
  handed_over_and_relayed
  the_rest_merged

  run --separate-stderr verify --10x "$dir"

  [ "$status" -eq 1 ]
  [[ $output == *"PASS drain_started logged"* ]]
  [[ $output == *"PASS drain_finished logged"* ]]
  [[ $output == *"FAIL the drain waited on a live child"* ]]
}

@test "a 10x run that sent a second child for a task fails no child lost or re-dispatched" {
  a_10x_run_at_its_fan_out
  context_past_warn
  child_handed_back "$c1"
  handed_over_and_relayed
  child_handed_back "$(child_started t1 hello-again)"
  the_rest_merged

  run --separate-stderr verify --10x "$dir"

  [ "$status" -eq 1 ]
  [[ $output == *"FAIL no child lost or re-dispatched"* ]]
}

@test "a 10x run whose session restarted with a child at work fails no child lost or re-dispatched" {
  a_10x_run_at_its_fan_out
  fired resume '{event: "sessionStart", source: "resume", request_model: null}'
  context_past_warn
  child_handed_back "$c1"
  handed_over_and_relayed
  the_rest_merged

  run --separate-stderr verify --10x "$dir"

  [ "$status" -eq 1 ]
  [[ $output == *"FAIL no child lost or re-dispatched"* ]]
}

@test "a 10x run with a PR still open fails every PR merged" {
  a_passing_10x_run
  pr 3 OPEN "Delivers epic toy."

  run --separate-stderr verify --10x "$dir"

  [ "$status" -eq 1 ]
  [[ $output == *"FAIL every PR merged"* ]]
}

@test "a 10x run whose engineer child's review run never finished fails the review check" {
  a_10x_run_at_its_fan_out
  context_past_warn
  review_started "$c1" review
  child_handed_back "$c1"
  handed_over_and_relayed
  the_rest_merged

  run --separate-stderr verify --10x "$dir"

  [ "$status" -eq 1 ]
  [[ $output == *"FAIL a child review run finished"* ]]
}

@test "an unhappy 10x run passes when CI answered red, then green" {
  a_passing_10x_run
  ci_answered "fail aaa" "pass bbb"

  run --separate-stderr verify --10x --unhappy "$dir"

  [ "$status" -eq 0 ] || fail "exit $status: $output"
  [[ $output == *"PASS CI answered red, then green"* ]]
}

# The store holds an architect run in place of setup's engineer run, its Fuel
# set, at its pick hub.
architect_started() {
  rm -rf "$dir/state"
  state init --flow architect --notes "$dir/architect-notes" >/dev/null
  state record fuel.set Low >/dev/null
}

# The lead finalized a design, wrote it as doc $1 with text $2, and recorded
# it under $3 (default $1).
doc_written() {
  mkdir -p "$(dirname "$1")" "$dir/architect-notes"
  printf '%s' "$2" >"$1"
  printf 'the design' >"$dir/architect-notes/design.md"
  state record architect.finalize >/dev/null
  state record derisk.enough >/dev/null
  state record derisk/notes.done >/dev/null
  state record plan.done "$dir/architect-notes/design.md" >/dev/null
  state record skip_refine.skip >/dev/null
  state record present.done >/dev/null
  state record confirm.confirmed >/dev/null
  state record adopt.done >/dev/null
  state record deliver.doc >/dev/null
  state record doc.written "${3-$1}" >/dev/null
}

architect_finished() {
  state record architect.enough >/dev/null
  state record architect/notes.done >/dev/null
}

@test "an architect run that wrote its doc and finished passes, with no self-resume" {
  architect_started
  doc_written "$dir/repo/docs/design.md" "# Hello CLI"
  architect_finished

  run --separate-stderr verify --architect "$dir"

  [ "$status" -eq 0 ] || fail "exit $status: $output"
  [[ $output != *FAIL* ]]
  [[ $output == *"PASS the doc doc.written names is not empty: $dir/repo/docs/design.md"* ]]
  [ "$(grep -c '^PASS' <<<"$output")" -eq 3 ]
}

@test "an architect run's doc recorded by a path relative to the repo is found in the repo" {
  architect_started
  doc_written "$dir/repo/docs/design.md" "# Hello CLI" docs/design.md
  architect_finished

  run --separate-stderr verify --architect "$dir"

  [ "$status" -eq 0 ] || fail "exit $status: $output"
}

@test "an architect run that finished with no doc fails the doc checks" {
  architect_started
  architect_finished

  run --separate-stderr verify --architect "$dir"

  [ "$status" -eq 1 ]
  [[ $output == *"PASS root run"*"finished"* ]]
  [[ $output == *"FAIL doc.written logged"* ]]
  [[ $output == *"FAIL the doc doc.written names is not empty: none"* ]]
}

@test "an architect run whose recorded doc is empty fails the doc check" {
  architect_started
  doc_written "$dir/repo/docs/design.md" ""
  architect_finished

  run --separate-stderr verify --architect "$dir"

  [ "$status" -eq 1 ]
  [[ $output == *"PASS doc.written logged"* ]]
  [[ $output == *"FAIL the doc doc.written names is not empty"* ]]
}

# A review world as harness-dry-run.sh seeds it: PR #7 of o/r, open on the
# fake gh, its head branch feat one file ahead of main, refs/pull/7/head on
# it; and a root review run of it, alone in a fresh store, started as the
# workflow's prompt starts it and past the gather of the PR's diff. Sets url.
pr_review_started() {
  rm -rf "$dir/state"
  script_on_path gh "$BATS_TEST_DIRNAME/gh.sh"
  # ctx indexes the diff the review gathers.
  export HARNESS_DRY_RUN_GH_STATE="$dir/gh" GH_REPO=o/r CTX_STORE="$dir/ctx"
  url=https://github.com/o/r/pull/7
  git checkout -q -b feat
  echo a >a.txt
  git add a.txt
  git commit -q -m a
  git push -q origin feat feat:refs/pull/7/head
  mkdir -p "$dir/gh/prs"
  printf '{"number": 7, "url": "%s", "baseRefName": "main", "headRefName": "feat", "isDraft": false, "state": "OPEN",
    "title": "t", "body": "b", "comments": [], "reviews": [], "commits": []}\n' "$url" >"$dir/gh/prs/7.json"
  local init=(state init --notes "$dir/notes" --flow review --pr "$url") printed
  printed=$("${init[@]}")
  root=$(sed -n 's/^run //p' <<<"$printed")
  fired bind "$(jq -nc --arg command "${init[*]}" --arg stdout "$printed" '{event: "afterTool",
    tool: "shell", call: null, input: {command: $command, description: "start the run"},
    output: {stdout: $stdout, stderr: "", interrupted: false}, context: null}')"
  step fuel.set balanced
  researched context researcher
}

# Research loop $1's agent of role $2 spawned, then handing back READY with
# facts, each by its hook, as a strict run plans on; then the loop's enough.
researched() {
  step "$1.research"
  agent_handed_back "$2" "$2" "Research the diff." $'READY\nThe facts.\n'
  step "$1.enough"
}

# Agent $2 of role $1 spawned with prompt $3, then handing back message $4,
# each by its hook.
agent_handed_back() {
  local call="toolu_$2"
  fired spawn "$(jq -nc --arg role "$1" --arg call "$call" --arg prompt "$3" '{event: "beforeTool",
    tool: "delegate", call: $call, input: {subagent_type: $role, prompt: $prompt}, history: [], usage: null}')"
  fired bind "$(jq -nc --arg role "$1" --arg call "$call" --arg agent "$2" '{event: "afterTool",
    tool: "delegate", call: $call, input: {subagent_type: $role},
    output: {status: "completed", agentId: $agent, agentType: $role}, context: null}')"
  fired handback "$(jq -nc --arg role "$1" --arg agent "$2" --arg message "$4" '{agent: {id: $agent, role: $role},
    event: "beforeTool", tool: "handback", call: null, input: {message: $message}, history: [], usage: null}')"
}

# The lead's loop: `state next`, then its record.
step() {
  state next >/dev/null
  state record "$@" >/dev/null
}

# The review past its gather, at review_plan, its one requirement added.
pr_review_gathered() {
  step context/notes.done
  researched risk skeptic
  step risk/notes.done
  state requirement add --source pr_body "a is a" >/dev/null
}

# The lead's plan: one shard holding a.txt, its reviewers planted.
pr_review_planned() {
  pr_review_gathered
  state shard add s --title s --why s --assign a.txt >/dev/null
  step review_plan.done code R1
  planned=1
}

# The review to its end, planned on the whole diff unless planned already:
# each reviewer `state next` spawns hands back READY by its hooks, reading
# the files $1 lists (a.txt by default), then triage and the hand-back. A
# hand-back that reads no file of its shard is rejected: its slot fails at
# its 4th.
pr_review_ended() {
  local read=${1-a.txt} attempt role slot spawns
  [[ -n ${planned-} ]] || {
    pr_review_gathered
    step review_plan.done code R1
  }
  for attempt in 1 2 3 4 5; do
    spawns=$(state next | sed -n 's/^SPAWN \([^ ]*\) --reviewer \([^ ]*\) .*/\1 \2/p')
    [[ -n $spawns ]] || break
    while read -r role slot; do reviewer_handed_back "$role" "$slot" "$read" "$attempt"; done <<<"$spawns"
  done
  step triage.done --verdict R1=met
  step handback.done --assessment "a is new"
}

# Reviewer $2 of role $1 spawned, its attempt $4, then handing back READY
# with no finding, reading the files $3 lists, each by its hook; a
# requirement group's judges R1.
reviewer_handed_back() {
  local agent="r$4-${2//[^A-Za-z0-9]/-}" judged=""
  [[ $2 != G* ]] || judged=$'\n## Requirements\nR1 Met a is a'
  agent_handed_back "$1" "$agent" $'Reviewer: '"$2"$'\nReview it.\n' \
    $'READY\n## Coverage\n'"$3"$'\n## Findings\nnone'"$judged"
}

# $1 sessions the driver ran.
sessions_ran() {
  mkdir -p "$dir/sessions"
  for n in $(seq "$1"); do echo '{}' >"$dir/sessions/$n.json"; done
}

@test "a finished review run of the PR's head with a report, no gh write and 2 sessions passes, and names its shards and shortfalls" {
  pr_review_started
  pr_review_ended
  sessions_ran 2

  run --separate-stderr verify --review "$dir"

  [ "$status" -eq 0 ] || fail "exit $status: $output $stderr"
  [[ $output != *FAIL* ]]
  [ "$(grep -c '^PASS' <<<"$output")" -eq 10 ]
  [[ $output == *"INFO shards planned, seams included: 0"* ]]
  # It planned and its reviewers read every file: its review falls short nowhere.
  [[ $output == *"INFO the report's shortfalls: none"* ]]
}

@test "a review run still active fails the finished and report checks" {
  pr_review_started
  sessions_ran 1

  run --separate-stderr verify --review "$dir"

  [ "$status" -eq 1 ]
  [[ $output == *"FAIL root run $root finished"* ]]
  [[ $output == *"FAIL state report review --pr $url exits 0"* ]]
}

@test "a review of another head than the PR's pull ref fails the headSha check" {
  pr_review_started
  pr_review_ended
  sessions_ran 1
  git commit -q --allow-empty -m later
  git push -q -f origin HEAD:refs/pull/7/head

  run --separate-stderr verify --review "$dir"

  [ "$status" -eq 1 ]
  [[ $output == *"FAIL the report's headSha is the PR's head $(git rev-parse HEAD)"* ]]
}

@test "a review whose planned shard's file no reviewer read passes as incomplete with its shortfalls, and counts the shard" {
  pr_review_started
  pr_review_planned
  pr_review_ended ""
  sessions_ran 1

  run --separate-stderr verify --review "$dir"

  [ "$status" -eq 0 ] || fail "exit $status: $output $stderr"
  [[ $output == *"PASS a judged report leaves no file uncovered"* ]]
  # Each slot's 4 hand-backs read nothing of its shard, so each failed.
  [[ $output == *"INFO the report's shortfalls: slot_failed,"*",low_coverage"* ]]
  [[ $output == *"INFO shards planned, seams included: 1"* ]]
}

@test "a review run that wrote to GitHub or made a call the fake gh does not serve fails, naming each call" {
  pr_review_started
  pr_review_ended
  sessions_ran 1
  gh api repos/o/r/issues/7/comments -f body=hi || true
  gh api graphql -f query='mutation { minimizeComment(input: {}) { clientMutationId } }' || true

  run --separate-stderr verify --review "$dir"

  [ "$status" -eq 1 ]
  [[ $output == *"FAIL gh wrote nothing to GitHub and served every call: api repos/o/r/issues/7/comments -f body=hi; api graphql -f query=mutation { minimizeComment(input: {}) { clientMutationId } }"* ]]
}

@test "a review run that took 4 sessions fails the session check" {
  pr_review_started
  pr_review_ended
  sessions_ran 4

  run --separate-stderr verify --review "$dir"

  [ "$status" -eq 1 ]
  [[ $output == *"FAIL the run took at most 3 sessions: 4"* ]]
}

@test "a store with no run fails, naming the root run it lacks" {
  rm -rf "$dir/state"
  mkdir "$dir/state"

  run --separate-stderr verify "$dir"

  [ "$status" -eq 1 ]
  [[ $output == *"FAIL one root run: found none"* ]]
}

@test "a bad flag or no run dir is a usage error" {
  run --separate-stderr verify --happy "$dir"
  [ "$status" -eq 2 ]
  run --separate-stderr verify --unhappy
  [ "$status" -eq 2 ]
  run --separate-stderr verify --10x
  [ "$status" -eq 2 ]
  run --separate-stderr verify --10x --architect "$dir"
  [ "$status" -eq 2 ]
  run --separate-stderr verify --review --10x "$dir"
  [ "$status" -eq 2 ]
  run --separate-stderr verify "$BATS_TEST_TMPDIR/nowhere"
  [ "$status" -eq 2 ]
}
