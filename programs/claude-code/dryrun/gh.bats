#!/usr/bin/env bats
# shellcheck disable=SC2312 # a masked failure fails the assertion around it

load ../../shell-check/test_helper

setup() {
  export DRYRUN_GH_DIR="$BATS_TEST_TMPDIR/gh"
  mkdir -p "$DRYRUN_GH_DIR"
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
  [ "$output" = '{"url":"https://github.com/dryrun/toy/pull/1","baseRefName":"main","headRefName":"feat","isDraft":true,"state":"OPEN"}' ]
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

  [ "$output" = https://github.com/dryrun/toy/issues/1 ]
}

@test "every call is logged" {
  gh issue create --title t
  gh pr comment --body hi

  [ "$(cat "$DRYRUN_GH_DIR/calls.log")" = 'issue create --title t
pr comment --body hi' ]
}
