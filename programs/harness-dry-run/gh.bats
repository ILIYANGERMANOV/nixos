#!/usr/bin/env bats
# shellcheck disable=SC2312 # a masked failure fails the assertion around it

load ../shell-check/test_helper

setup() {
  export HARNESS_DRY_RUN_GH_STATE="$BATS_TEST_TMPDIR/gh"
  mkdir -p "$HARNESS_DRY_RUN_GH_STATE"
  repo="$BATS_TEST_TMPDIR/repo"
  git init -q -b feat "$repo"
  cd "$repo" || return 1
}

gh() {
  bash -euo pipefail "$BATS_TEST_DIRNAME/gh.sh" "$@"
}

@test "pr view with no PR fails as gh words it" {
  run gh pr view --json url

  [ "$status" -eq 1 ]
  [[ $output == *'no pull requests found for branch "feat"'* ]]
}

@test "a created draft PR is the branch's PR in draft" {
  gh pr create --draft --title t --body b

  run gh pr view --json url,baseRefName,headRefName,isDraft,state

  [ "$status" -eq 0 ]
  [ "$output" = '{"url":"https://github.com/harness-dry-run/toy/pull/1","baseRefName":"main","headRefName":"feat","isDraft":true,"state":"OPEN"}' ]
}

@test "pr ready takes the PR out of draft" {
  gh pr create --draft --title t --body b
  gh pr ready

  [[ $(gh pr view --json isDraft) == *'"isDraft":false'* ]]
}

@test "pr view by URL answers that PR open for review" {
  run gh pr view https://github.com/o/r/pull/7 --json url

  [ "$output" = '{"url":"https://github.com/o/r/pull/7","baseRefName":"main","headRefName":"feat","isDraft":false,"state":"OPEN"}' ]
}

@test "issue create prints a URL" {
  run gh issue create --title t --body b

  [ "$output" = https://github.com/harness-dry-run/toy/issues/1 ]
}

@test "every call is logged, a failing one too" {
  gh issue create --title t
  gh pr view --json url || true

  [ "$(cat "$HARNESS_DRY_RUN_GH_STATE/calls.log")" = 'issue create --title t
pr view --json url' ]
}

@test "a subcommand with no fake fails naming it" {
  run --separate-stderr gh pr merge --squash

  [ "$status" -eq 1 ]
  [[ $stderr == *'gh pr merge --squash'* ]]
}

@test "with no state dir set it fails before doing anything" {
  unset HARNESS_DRY_RUN_GH_STATE

  run --separate-stderr gh issue create --title t

  [ "$status" -ne 0 ]
  [[ $stderr == *HARNESS_DRY_RUN_GH_STATE* ]]
  [ ! -e "$BATS_TEST_TMPDIR/gh/calls.log" ]
}
