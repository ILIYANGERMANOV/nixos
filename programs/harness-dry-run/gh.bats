#!/usr/bin/env bats
# shellcheck disable=SC2312 # a masked failure fails the assertion around it

load ../shell-check/test_helper

# A repo on branch feat, pushed to a bare origin beside it.
setup() {
  export HARNESS_DRY_RUN_GH_STATE="$BATS_TEST_TMPDIR/gh"
  mkdir -p "$HARNESS_DRY_RUN_GH_STATE"
  git init -q --bare "$BATS_TEST_TMPDIR/origin.git"
  repo="$BATS_TEST_TMPDIR/repo"
  git init -q -b feat "$repo"
  cd "$repo" || return 1
  git config user.name t
  git config user.email t@example.invalid
  git remote add origin "$BATS_TEST_TMPDIR/origin.git"
  push_commit
}

gh() {
  bash -euo pipefail "$BATS_TEST_DIRNAME/gh.sh" "$@"
}

red_once() {
  HARNESS_DRY_RUN_CI=red-once gh "$@"
}

push_commit() {
  git commit -q --allow-empty -m c
  git push -q origin HEAD
}

@test "pr view with no PR fails as gh words it" {
  run gh pr view --json url

  [ "$status" -eq 1 ]
  [[ $output == *'no pull requests found for branch "feat"'* ]]
}

@test "pr view in a repo with no remote fails as gh words it" {
  git remote remove origin

  run gh pr view --json url

  [ "$status" -eq 1 ]
  [[ $output == *'no git remotes found'* ]]
}

@test "a created draft PR is the branch's PR in draft, at origin's head" {
  gh pr create --draft --base main --title t --body b

  run gh pr view --json url,baseRefName,headRefName,isDraft,state,headRefOid

  [ "$status" -eq 0 ]
  [ "$output" = '{"url":"https://github.com/harness-dry-run/toy/pull/1","baseRefName":"main","headRefName":"feat","isDraft":true,"state":"OPEN","headRefOid":"'"$(git rev-parse HEAD)"'"}' ]
}

@test "a PR created with --head is that branch's, from any branch" {
  git switch -q -c other
  gh pr create --draft --head feat --title t --body b
  git switch -q feat

  run gh pr view --json headRefName

  [ "$status" -eq 0 ]
  [ "$output" = '{"headRefName":"feat"}' ]
}

@test "pr list --head lists the branch's PR" {
  gh pr create --draft --title t --body b

  run gh pr list --head feat --json url,isDraft

  [ "$status" -eq 0 ]
  [ "$output" = '[{"url":"https://github.com/harness-dry-run/toy/pull/1","isDraft":true}]' ]
}

@test "pr list --head of another branch lists nothing" {
  gh pr create --draft --title t --body b

  run gh pr list --head other --json url --jq length

  [ "$status" -eq 0 ]
  [ "$output" = 0 ]
}

@test "pr list with no PR is empty" {
  run gh pr list --json url

  [ "$status" -eq 0 ]
  [ "$output" = '[]' ]
}

@test "on another branch the PR is not the branch's" {
  gh pr create --draft --title t --body b
  git switch -q -c other

  run gh pr view --json url

  [ "$status" -eq 1 ]
  [[ $output == *'no pull requests found for branch "other"'* ]]
}

@test "pr view by number or URL answers the PR on any branch" {
  gh pr create --title t --body b
  git switch -q -c other

  [ "$(gh pr view 1 --json number --jq .number)" = 1 ]
  [ "$(gh pr view https://github.com/o/r/pull/1 --repo o/r --json url --jq .url)" = https://github.com/harness-dry-run/toy/pull/1 ]
}

@test "pr view of another number fails as gh words it" {
  gh pr create --title t --body b

  run gh pr view 7 --json url

  [ "$status" -eq 1 ]
  [[ $output == *'Could not resolve to a PullRequest with the number of 7'* ]]
}

@test "the review fields of a new PR are its title, body and empty lists" {
  printf 'the body\n' >"$BATS_TEST_TMPDIR/body.md"
  gh pr create --draft --title t --body-file "$BATS_TEST_TMPDIR/body.md"

  run gh pr view 1 --json title,body,comments,reviews,commits

  [ "$output" = '{"title":"t","body":"the body","comments":[],"reviews":[],"commits":[]}' ]
}

@test "pr edit --body-file replaces the body" {
  gh pr create --draft --title t --body old
  printf 'new body\n' >"$BATS_TEST_TMPDIR/body.md"

  gh pr edit 1 --body-file "$BATS_TEST_TMPDIR/body.md"

  [ "$(gh pr view --json body --jq .body)" = 'new body' ]
}

@test "pr edit of anything but the body has no fake" {
  gh pr create --draft --title t --body b

  run --separate-stderr gh pr edit 1 --base dev

  [ "$status" -eq 1 ]
  [[ $stderr == *'gh pr edit 1 --base dev'* ]]
}

@test "pr ready takes the PR out of draft" {
  gh pr create --draft --title t --body b
  gh pr ready 1

  [ "$(gh pr view --json isDraft --jq .isDraft)" = false ]
}

@test "pr checks is green by default, as gh prints and exits" {
  gh pr create --draft --title t --body b

  run gh pr checks 1

  [ "$status" -eq 0 ]
  [[ $output == ci$'\t'pass$'\t'* ]]
}

@test "with red-once, checks stay red on the first head and turn green on a new push" {
  gh pr create --draft --title t --body b
  red=$(git rev-parse HEAD)

  run red_once pr checks 1
  [ "$status" -eq 1 ]
  [[ $output == ci$'\t'fail$'\t'* ]]
  run red_once pr checks 1 --watch
  [ "$status" -eq 1 ]

  push_commit
  run red_once pr checks 1 --watch
  [ "$status" -eq 0 ]

  [ "$(cat "$HARNESS_DRY_RUN_GH_STATE/checks.log")" = "fail $red
fail $red
pass $(git rev-parse HEAD)" ]
}

@test "with red-once, the red run's failed log tells why it failed" {
  gh pr create --draft --title t --body b
  red_once pr checks 1 || true

  run red_once run view 1 --repo harness-dry-run/toy --log-failed

  [ "$status" -eq 0 ]
  [[ $output == ci$'\t'*'##[error]'* ]]
}

@test "with red-once, the run's summary shows it failed and where to look" {
  gh pr create --draft --title t --body b
  red_once pr checks 1 || true

  run red_once run view 1

  [ "$status" -eq 0 ]
  [[ $output == *'X ci in 0s (ID 1)'* ]]
  [[ $output == *'gh run view 1 --log-failed'* ]]
}

@test "a green run's summary shows it passed" {
  gh pr create --draft --title t --body b

  run gh run view https://github.com/harness-dry-run/toy/actions/runs/1

  [ "$status" -eq 0 ]
  [[ $output == *'✓ ci in 0s (ID 1)'* ]]
}

@test "a green run has no failed log" {
  gh pr create --draft --title t --body b

  run gh run view 1 --log-failed

  [ "$status" -eq 0 ]
  [ -z "$output" ]
}

@test "with red-once, a rerun turns checks green on the same head" {
  gh pr create --draft --title t --body b
  red_once pr checks 1 || true

  red_once run rerun 1 --failed
  run red_once pr checks 1

  [ "$status" -eq 0 ]
  [[ $output == ci$'\t'pass$'\t'* ]]
}

@test "run view of another run fails as gh words it" {
  gh pr create --draft --title t --body b

  run --separate-stderr gh run view 2 --log-failed

  [ "$status" -eq 1 ]
  [[ $stderr == *'failed to get run: HTTP 404: Not Found'* ]]
}

@test "an unknown CI mode fails naming it" {
  gh pr create --draft --title t --body b

  HARNESS_DRY_RUN_CI=purple run --separate-stderr gh pr checks 1

  [ "$status" -eq 1 ]
  [[ $stderr == *purple* ]]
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

@test "a flag with no fake fails naming the call" {
  run --separate-stderr gh pr view --web

  [ "$status" -eq 1 ]
  [[ $stderr == *'gh pr view --web'* ]]
}

@test "with no state dir set it fails before doing anything" {
  unset HARNESS_DRY_RUN_GH_STATE

  run --separate-stderr gh issue create --title t

  [ "$status" -ne 0 ]
  [[ $stderr == *HARNESS_DRY_RUN_GH_STATE* ]]
  [ ! -e "$BATS_TEST_TMPDIR/gh/calls.log" ]
}
