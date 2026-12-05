#!/usr/bin/env bats
# shellcheck disable=SC2312 # a masked failure fails the assertion around it
# harness-dry-run-verify over a run dir laid out as harness-dry-run.sh lays it
# out, its store written by the real kernel.

load ../shell-check/test_helper

setup() {
  dir="$BATS_TEST_TMPDIR/run"
  export HOME="$dir/home" XDG_STATE_HOME="$dir/state"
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
  state handover --reason context --summary "where it stands" --next "go on" >/dev/null
  state relay successor --session-name s --tmux-session none --platform linux >/dev/null
  state relay ended >/dev/null
}

finished() {
  state override ready "the test skips the flow" >/dev/null
  state record ready.done https://github.com/harness-dry-run/toy/pull/1 >/dev/null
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

a_passing_run() {
  handed_over_and_relayed
  pushed_hello hello
  gh_called "pr create --draft --title t --body-file b" "pr ready 1"
  finished
}

@test "a run that finished, handed over, relayed, opened and readied its PR and pushed hello passes" {
  a_passing_run

  run --separate-stderr verify "$dir"

  [ "$status" -eq 0 ] || fail "exit $status: $output"
  [[ $output != *FAIL* ]]
  [ "$(grep -c '^PASS' <<<"$output")" -eq 7 ]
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

@test "a child review run in the store leaves the root run the one checked" {
  a_passing_run
  git worktree add -q "$dir/review"
  (cd "$dir/review" && state init --notes "$dir/review-notes" --flow review --parent "$root" --base main >/dev/null)

  run --separate-stderr verify "$dir"

  [ "$status" -eq 0 ] || fail "exit $status: $output"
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
  run --separate-stderr verify "$BATS_TEST_TMPDIR/nowhere"
  [ "$status" -eq 2 ]
}
