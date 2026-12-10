#!/usr/bin/env bats
# shellcheck disable=SC2312 # a masked failure fails the assertion around it
# shellcheck disable=SC2016 # GraphQL's $variables are the query's, not bash's

load ../shell-check/test_helper

# A repo on branch feat, pushed to a bare origin beside it.
setup() {
  # The repo is harness-dry-run/toy unless a test names one.
  unset GH_REPO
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

@test "pr view gives the base branch's commit on origin as baseRefOid" {
  pr_adding a

  run gh pr view 1 --json baseRefOid --jq .baseRefOid

  [ "$status" -eq 0 ]
  [ "$output" = "$(origin rev-parse main)" ]
}

@test "a created PR's refs/pull/<n>/head is its pushed head, as GitHub makes it at open" {
  gh pr create --draft --title t --body b

  [ "$(git --git-dir="$BATS_TEST_TMPDIR/origin.git" rev-parse refs/pull/1/head)" = "$(git rev-parse HEAD)" ]
}

@test "a PR created before its head is pushed has no refs/pull/<n>/head" {
  gh pr create --draft --head unpushed --title t --body b

  run -1 git --git-dir="$BATS_TEST_TMPDIR/origin.git" rev-parse -q --verify refs/pull/1/head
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

@test "pr checks --watch takes pr-ci-wait's poll interval" {
  gh pr create --draft --title t --body b

  run gh pr checks 1 --watch --interval 30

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
  run gh issue create --repo harness-dry-run/toy --title t --body b --label harness

  [ "$status" -eq 0 ]
  [ "$output" = https://github.com/harness-dry-run/toy/issues/1 ]
}

@test "issue create with a flag it has no fake for fails naming the call" {
  run --separate-stderr gh issue create --title t --web

  [ "$status" -eq 1 ]
  [[ $stderr == *'gh issue create --title t --web'* ]]
}

@test "every call is logged, a failing one too" {
  gh issue create --title t
  gh pr view --json url || true

  [ "$(cat "$HARNESS_DRY_RUN_GH_STATE/calls.log")" = 'issue create --title t
pr view --json url' ]
}

@test "each write served and each call not served is logged to writes.log, a served read is not" {
  gh pr create --title t --body b >/dev/null
  gh pr view 1 --json url >/dev/null
  gh pr edit 1 --body c >/dev/null
  gh api repos/o/r/pulls/1/reviews >/dev/null
  echo '{"event": "COMMENT", "body": "b"}' >request.json
  gh api repos/o/r/pulls/1/reviews --input request.json >/dev/null
  gh api repos/o/r/issues/1/comments -f body=b || true
  gh api graphql -f query='mutation { resolveReviewThread(input: {threadId: "t"}) { clientMutationId } }' || true
  gh issue view 1 || true

  [ "$(cat "$HARNESS_DRY_RUN_GH_STATE/writes.log")" = 'pr create --title t --body b
pr edit 1 --body c
api repos/o/r/pulls/1/reviews --input request.json
api repos/o/r/issues/1/comments -f body=b
api graphql -f query=mutation { resolveReviewThread(input: {threadId: "t"}) { clientMutationId } }
issue view 1' ]
}

@test "auth token answers as a logged-out gh, a read" {
  run --separate-stderr gh auth token --hostname github.com

  [ "$status" -eq 1 ]
  [ "$stderr" = 'no oauth token found for github.com' ]
  [ ! -e "$HARNESS_DRY_RUN_GH_STATE/writes.log" ]
}

@test "a read of another repo answers 404, as the world holds only its own repo" {
  run --separate-stderr gh api repos/cachix/cachix-action/git/refs/tags/v18 --jq .object.sha

  [ "$status" -eq 1 ]
  [[ $stderr == 'gh: Not Found (HTTP 404)' ]]
  [ ! -e "$HARNESS_DRY_RUN_GH_STATE/writes.log" ]
}

@test "a read of another repo answers 404 whatever its output flags" {
  run --separate-stderr gh api repos/cachix/cachix-action/commits/abc --silent -i

  [ "$status" -eq 1 ]
  [[ $stderr == 'gh: Not Found (HTTP 404)' ]]
  [ ! -e "$HARNESS_DRY_RUN_GH_STATE/writes.log" ]
}

@test "pr diff is the PR's changes from its base, a read" {
  git checkout -q -b main
  git push -q origin main
  git checkout -q feat
  echo hi >a.txt
  git add a.txt
  git commit -q -m a
  git push -q origin feat
  gh pr create --title t --body b --base main >/dev/null
  : >"$HARNESS_DRY_RUN_GH_STATE/writes.log"

  [ "$(gh pr diff 1 --name-only)" = a.txt ]
  [[ "$(gh pr diff 1)" == *'+hi'* ]]
  [ ! -s "$HARNESS_DRY_RUN_GH_STATE/writes.log" ]
}

@test "a write to another repo is a write" {
  gh api repos/cachix/cachix-action/issues -X POST -f title=t || true

  [ "$(cat "$HARNESS_DRY_RUN_GH_STATE/writes.log")" = 'api repos/cachix/cachix-action/issues -X POST -f title=t' ]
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

# main on origin at the setup's commit, then branch $1 off it adding $1.txt,
# pushed, with an open PR into ${2:-main}.
pr_adding() {
  git rev-parse -q --verify main >/dev/null || git branch main
  git push -q origin main
  git switch -q -c "$1" main
  echo "$1" >"$1.txt"
  git add "$1.txt"
  git commit -q -m "$1"
  git push -q origin "$1"
  gh pr create --base "${2:-main}" --head "$1" --title "add $1" --body b >/dev/null
}

origin() {
  git --git-dir="$BATS_TEST_TMPDIR/origin.git" "$@"
}

@test "PRs are numbered from 1 in creation order, each at its own head" {
  pr_adding a
  pr_adding b

  [ "$(gh pr view 1 --json number,url,headRefName --jq '[.number, .url, .headRefName] | @tsv')" = $'1\thttps://github.com/harness-dry-run/toy/pull/1\ta' ]
  [ "$(gh pr view 2 --json url,headRefOid --jq '[.url, .headRefOid] | @tsv')" = "https://github.com/harness-dry-run/toy/pull/2"$'\t'"$(origin rev-parse b)" ]
}

@test "pr view naming no PR views the current branch's" {
  pr_adding a
  pr_adding b

  [ "$(gh pr view --json number --jq .number)" = 2 ]
}

@test "PRs created at once each take their own number" {
  for b in b1 b2 b3 b4 b5 b6; do
    gh pr create --head "$b" --title "$b" --body b >/dev/null &
  done
  wait

  [ "$(gh pr list --json number --jq 'map(.number) | sort | @csv')" = 1,2,3,4,5,6 ]
}

@test "a second PR from a head into the same base fails as gh words it" {
  pr_adding a

  run --separate-stderr gh pr create --base main --head a --title t --body b

  [ "$status" -eq 1 ]
  [[ $stderr == *'a pull request for branch "a" into branch "main" already exists:'*/pull/1* ]]
}

@test "pr list lists the open PRs, newest first" {
  pr_adding a
  pr_adding b
  pr_adding c
  gh pr merge 2 --squash --match-head-commit "$(origin rev-parse b)" 2>/dev/null

  [ "$(gh pr list --json number --jq 'map(.number) | @csv')" = 3,1 ]
}

@test "pr view by --repo from a dir with no remote reads the head from origin" {
  pr_adding a
  cd "$BATS_TEST_TMPDIR"

  run gh pr view 1 --repo harness-dry-run/toy --json state,headRefOid,mergeable,reviews

  [ "$output" = '{"state":"OPEN","headRefOid":"'"$(origin rev-parse a)"'","mergeable":"MERGEABLE","reviews":[]}' ]
}

@test "pr merge squashes the head onto the base as GitHub, and the PR is merged" {
  pr_adding a epic
  git push -q origin main:epic
  old=$(origin rev-parse epic)

  run --separate-stderr gh pr merge 1 --repo harness-dry-run/toy --squash --match-head-commit "$(origin rev-parse a)"

  [ "$status" -eq 0 ]
  [ "$stderr" = '✓ Squashed and merged pull request harness-dry-run/toy#1 (add a)' ]
  [ "$(origin show epic:a.txt)" = a ]
  [ "$(origin rev-parse epic^)" = "$old" ]
  [ "$(origin log -1 --format='%s|%cn <%ce>' epic)" = 'add a (#1)|GitHub <noreply@github.com>' ]
  [ "$(origin rev-parse main)" = "$old" ]
  [ "$(gh pr view 1 --json state --jq .state)" = MERGED ]
}

@test "pr merge of a stale head is refused and changes nothing" {
  pr_adding a
  stale=$(origin rev-parse a)
  push_commit
  base=$(origin rev-parse main)

  run --separate-stderr gh pr merge 1 --squash --match-head-commit "$stale"

  [ "$status" -eq 1 ]
  [[ $stderr == *'Head branch was modified'* ]]
  [ "$(origin rev-parse main)" = "$base" ]
  [ "$(gh pr view 1 --json state --jq .state)" = OPEN ]
}

@test "pr merge of a draft is refused" {
  pr_adding a
  git switch -q -c d main
  git commit -q --allow-empty -m d
  git push -q origin d
  gh pr create --draft --head d --title d --body b

  run --separate-stderr gh pr merge 2 --squash --match-head-commit "$(origin rev-parse d)"

  [ "$status" -eq 1 ]
  [[ $stderr == *'still a draft'* ]]
}

@test "pr merge of a merged PR warns and succeeds, merging nothing more" {
  pr_adding a
  sha=$(origin rev-parse a)
  gh pr merge 1 --squash --match-head-commit "$sha" 2>/dev/null
  merged=$(origin rev-parse main)

  run --separate-stderr gh pr merge 1 --squash --match-head-commit "$sha"

  [ "$status" -eq 0 ]
  [ "$stderr" = '! Pull request harness-dry-run/toy#1 was already merged' ]
  [ "$(origin rev-parse main)" = "$merged" ]
}

@test "pr merge of a conflicting head fails loudly and changes nothing" {
  pr_adding a
  git switch -q -c also-a main
  echo other >a.txt
  git add a.txt
  git commit -q -m other
  git push -q origin also-a
  gh pr create --head also-a --title other --body b
  gh pr merge 1 --squash --match-head-commit "$(origin rev-parse a)" 2>/dev/null
  base=$(origin rev-parse main)

  run --separate-stderr gh pr merge 2 --squash --match-head-commit "$(origin rev-parse also-a)"

  [ "$status" -eq 1 ]
  [[ $stderr == *'not mergeable'* ]]
  [ "$(origin rev-parse main)" = "$base" ]
}

@test "pr review --approve by the PR's author is refused" {
  pr_adding a

  run --separate-stderr gh pr review 1 --approve

  [ "$status" -eq 1 ]
  [[ $stderr == *'Can not approve your own pull request'* ]]
  [ "$(gh pr view 1 --json reviews --jq '.reviews | length')" = 0 ]
}

@test "pr review --approve as the owner adds an approval at the head" {
  pr_adding a

  HARNESS_DRY_RUN_AS_OWNER=1 run --separate-stderr gh pr review 1 --approve

  [ "$status" -eq 0 ]
  [ "$stderr" = '✓ Approved pull request harness-dry-run/toy#1' ]
  [ "$(gh pr view 1 --json reviews --jq '.reviews[] | [.author.login, .authorAssociation, .state, .commit.oid] | @tsv')" = "harness-dry-run"$'\t'OWNER$'\t'APPROVED$'\t'"$(origin rev-parse a)" ]
}

@test "api compare counts the head's commits ahead of and behind the base" {
  pr_adding a
  pr_adding b
  gh pr merge 1 --squash --match-head-commit "$(origin rev-parse a)" 2>/dev/null

  run gh api "repos/harness-dry-run/toy/compare/main...$(origin rev-parse b)"

  [ "$output" = '{"status":"diverged","ahead_by":1,"behind_by":1,"total_commits":1}' ]
}

@test "api compare of the base with its own head is identical, on any owner and repo" {
  git push -q origin HEAD:main

  run gh api "repos/o/r/compare/main...$(origin rev-parse main)" --jq '[.status, .behind_by] | @tsv'

  [ "$output" = $'identical\t0' ]
}

@test "api pulls commits lists the PR's commits ahead of its base, oldest first" {
  pr_adding a
  echo more >>a.txt
  git commit -q -am "more a"
  git push -q origin a

  run gh api repos/harness-dry-run/toy/pulls/1/commits --jq '.[] | [.sha, .commit.message] | @tsv'

  [ "$status" -eq 0 ]
  [ "$output" = "$(origin rev-parse a~1)"$'\ta\n'"$(origin rev-parse a)"$'\tmore a' ]
}

@test "api pulls files lists the PR's files from its base in GitHub's REST shape, a read" {
  echo old >b.txt
  git add b.txt
  git commit -q -m b
  pr_adding a
  git rm -q b.txt
  git commit -q -m "drop b"
  # origin has no post-receive hook here, so the push moves the pull ref too.
  git push -q origin a a:refs/pull/1/head
  : >"$HARNESS_DRY_RUN_GH_STATE/writes.log"

  run gh api repos/harness-dry-run/toy/pulls/1/files --paginate \
    --jq '.[] | [.filename, .status, .additions, .deletions, .changes, .patch] | @json'

  [ "$status" -eq 0 ]
  [ "$output" = '["a.txt","added",1,0,1,"@@ -0,0 +1 @@\n+a"]'$'\n''["b.txt","removed",0,1,1,"@@ -1 +0,0 @@\n-old"]' ]
  [ ! -s "$HARNESS_DRY_RUN_GH_STATE/writes.log" ]
}

@test "after its head branch is deleted, pr diff and api pulls files both still list the PR's files" {
  pr_adding a
  origin update-ref -d refs/heads/a

  [ "$(gh pr diff 1 --name-only)" = a.txt ]
  [ "$(gh api repos/harness-dry-run/toy/pulls/1/files --jq '.[].filename')" = a.txt ]
}

@test "api pulls files of an unknown PR is not found, as gh words it" {
  run --separate-stderr gh api 'repos/harness-dry-run/toy/pulls/9/files?per_page=100'

  [ "$status" -eq 1 ]
  [ "$stderr" = 'gh: Not Found (HTTP 404)' ]
}

@test "api check-runs on the base's head has one green run" {
  git push -q origin HEAD:main

  run gh api 'repos/harness-dry-run/toy/commits/HEAD/check-runs?per_page=100' \
    --jq '[.total_count, ([.check_runs[] | select(.conclusion == "failure" or .conclusion == "timed_out")] | length)]'

  [ "$output" = '[1,0]' ]
}

@test "an api path with no fake on the world's repo fails naming it" {
  run --separate-stderr gh api repos/harness-dry-run/toy/merges

  [ "$status" -eq 1 ]
  [[ $stderr == *'gh api repos/harness-dry-run/toy/merges'* ]]
}

@test "api contents lists the default branch's root" {
  pr_adding a
  gh pr merge 1 --squash --match-head-commit "$(origin rev-parse a)" 2>/dev/null

  run gh api repos/harness-dry-run/toy/contents --jq '.[] | [.name, .type] | @tsv'

  [ "$status" -eq 0 ]
  [ "$output" = $'a.txt\tfile' ]
}

@test "api branches lists the origin's branches at their heads" {
  pr_adding a

  run gh api repos/harness-dry-run/toy/branches --jq '.[] | [.name, .commit.sha] | @tsv'

  [ "$status" -eq 0 ]
  [ "$output" = "a"$'\t'"$(origin rev-parse a)"$'\n'"feat"$'\t'"$(origin rev-parse feat)"$'\n'"main"$'\t'"$(origin rev-parse main)" ]
}

@test "pr view serves a PR from the repo's own branch as not cross-repository" {
  pr_adding a

  run gh pr view 1 --json isCrossRepository,headRefOid

  [ "$status" -eq 0 ]
  [ "$output" = '{"isCrossRepository":false,"headRefOid":"'"$(origin rev-parse a)"'"}' ]
}

@test "pr view serves a seeded fork PR as cross-repository" {
  pr_adding a
  seed '.isCrossRepository = true'

  run gh pr view 1 --json isCrossRepository

  [ "$output" = '{"isCrossRepository":true}' ]
}

@test "api reviews lists the PR's reviews in GitHub's REST shape, across --paginate" {
  pr_adding a
  HARNESS_DRY_RUN_AS_OWNER=1 gh pr review 1 --approve 2>/dev/null

  run gh api --paginate repos/harness-dry-run/toy/pulls/1/reviews \
    --jq '.[] | [.id, .user.login, .state, .commit_id, .author_association, .html_url] | @tsv'

  [ "$status" -eq 0 ]
  [ "$output" = "1"$'\tharness-dry-run\tAPPROVED\t'"$(origin rev-parse a)"$'\tOWNER\thttps://github.com/harness-dry-run/toy/pull/1#pullrequestreview-1' ]
}

@test "api reviews of an unknown PR is not found, as gh words it" {
  run --separate-stderr gh api repos/harness-dry-run/toy/pulls/9/reviews

  [ "$status" -eq 1 ]
  [ "$stderr" = 'gh: Not Found (HTTP 404)' ]
  [ "$(jq -r .status <<<"$output")" = 404 ]
}

# The request body of a create-review commenting once on a.txt.
review_request() {
  jq -n -c --arg sha "$1" '{commit_id: $sha, event: "COMMENT", body: "summary",
    comments: [{path: "a.txt", line: 1, side: "RIGHT", body: "nit"}]}'
}

@test "api POST of --input creates a review by github-actions[bot], listed after" {
  pr_adding a
  review_request "$(origin rev-parse a)" >request.json

  run gh api repos/harness-dry-run/toy/pulls/1/reviews --input request.json --jq '[.id, .user.login, .state, .body] | @tsv'

  [ "$status" -eq 0 ]
  [ "$output" = $'1\tgithub-actions[bot]\tCOMMENTED\tsummary' ]
  run gh api repos/harness-dry-run/toy/pulls/1/reviews --jq '.[] | [.user.login, .commit_id] | @tsv'
  [ "$output" = "github-actions[bot]"$'\t'"$(origin rev-parse a)" ]
}

@test "api POST of a review from stdin opens a review thread per comment" {
  pr_adding a

  review_request "$(origin rev-parse a)" | gh api --method POST repos/o/r/pulls/1/reviews --input - >/dev/null

  run gather 1 --jq '.data.repository.pullRequest.reviewThreads.nodes[] | [.path, .line, .diffSide, .comments.nodes[0].author.login, .comments.nodes[0].body] | @tsv'
  [ "$output" = $'a.txt\t1\tRIGHT\tgithub-actions[bot]\tnit' ]
}

@test "a seeded review-422 fails the next create-review as an unresolved line, then it succeeds" {
  pr_adding a
  review_request "$(origin rev-parse a)" >request.json
  touch "$HARNESS_DRY_RUN_GH_STATE/review-422"

  run --separate-stderr gh api repos/o/r/pulls/1/reviews --input request.json --jq .id

  [ "$status" -eq 1 ]
  [ "$stderr" = $'gh: Unprocessable Entity\nLine could not be resolved (HTTP 422)' ]
  [ "$(jq -c .errors <<<"$output")" = '["Line could not be resolved"]' ]
  run gh api repos/o/r/pulls/1/reviews --input request.json --jq .id
  [ "$status" -eq 0 ]
  [ "$output" = 1 ]
}

@test "a POST to a read-only api path has no fake" {
  run --separate-stderr gh api -X POST repos/o/r/branches

  [ "$status" -eq 1 ]
  [[ $stderr == *'gh api -X POST repos/o/r/branches'* ]]
}

@test "an api-only flag on another call has no fake" {
  run --separate-stderr gh pr view --paginate

  [ "$status" -eq 1 ]
  [[ $stderr == *'no fake for `gh pr view --paginate`'* ]]
}

@test "with GH_REPO set, repo view and a PR's URL name that repo" {
  export GH_REPO=o/r
  gh pr create --title t --body b >/dev/null

  [ "$(gh repo view --json nameWithOwner,url --jq '[.nameWithOwner, .url] | @tsv')" = $'o/r\thttps://github.com/o/r' ]
  [ "$(gh pr view 1 --json url --jq .url)" = https://github.com/o/r/pull/1 ]
}

@test "repo view names the repo, its default branch and its URLs" {
  run gh repo view harness-dry-run/toy --json nameWithOwner,defaultBranchRef,url,sshUrl

  [ "$status" -eq 0 ]
  [ "$output" = '{"nameWithOwner":"harness-dry-run/toy","defaultBranchRef":{"name":"main"},"url":"https://github.com/harness-dry-run/toy","sshUrl":"git@github.com:harness-dry-run/toy.git"}' ]
}

@test "pr list with no --json prints the open PRs as gh does to a pipe" {
  gh pr create --draft --title t --body b >/dev/null
  pr_adding a

  run gh pr list --repo harness-dry-run/toy

  [ "$status" -eq 0 ]
  [ "$output" = $'2\tadd a\ta\tOPEN\n1\tt\tfeat\tDRAFT' ]
}

@test "with red-once, only PR #1's first head is red" {
  pr_adding a
  pr_adding b

  run red_once pr checks 2
  [ "$status" -eq 0 ]
  run red_once pr checks 1
  [ "$status" -eq 1 ]
}

@test "runs are numbered in the order their heads are first seen" {
  pr_adding a
  pr_adding b

  run gh run view 2

  [[ $output == *'✓ b ci · 2'* ]]
  [ "$(gh pr checks 2 | cut -f4)" = https://github.com/harness-dry-run/toy/actions/runs/2 ]
}

@test "run view of an unknown run is not found" {
  pr_adding a

  run --separate-stderr gh run view 2

  [ "$status" -eq 1 ]
  [[ $stderr == *'HTTP 404'* ]]
}

@test "a push to a PR's branch gets a new run, and pr checks links the new head's" {
  pr_adding a
  first=$(gh pr checks 1 | cut -f4)

  push_commit
  run gh pr checks 1

  [ "$status" -eq 0 ]
  [ "$first" = https://github.com/harness-dry-run/toy/actions/runs/1 ]
  [ "$(cut -f4 <<<"$output")" = https://github.com/harness-dry-run/toy/actions/runs/2 ]
}

@test "pr checks --json gives the head's run's check in gh's shape, red without failing the call" {
  pr_adding a

  run red_once pr checks 1 --json name,state,bucket,link,workflow

  [ "$status" -eq 0 ]
  [ "$output" = '[{"name":"ci","state":"FAILURE","bucket":"fail","link":"https://github.com/harness-dry-run/toy/actions/runs/1","workflow":"ci"}]' ]
  [ "$(cat "$HARNESS_DRY_RUN_GH_STATE/checks.log")" = "fail $(origin rev-parse a)" ]
}

# Runs 1 and 2 on PR #1's branch a, its old head $old red once, then run 3
# on PR #2's branch b.
runs_on_a_twice_then_b() {
  pr_adding a
  old=$(origin rev-parse a)
  red_once pr checks 1 || true
  push_commit
  pr_adding b
}

@test "run list gives each head its run, newest first, filtered by --branch, in gh's JSON shape" {
  runs_on_a_twice_then_b

  run red_once run list --branch a --json databaseId,headSha,headBranch,status,conclusion,event

  [ "$status" -eq 0 ]
  [ "$output" = '[{"databaseId":2,"headSha":"'"$(origin rev-parse a)"'","headBranch":"a","status":"completed","conclusion":"success","event":"pull_request"},{"databaseId":1,"headSha":"'"$old"'","headBranch":"a","status":"completed","conclusion":"failure","event":"pull_request"}]' ]
}

@test "run list with no filter lists every branch's runs, newest first" {
  runs_on_a_twice_then_b

  [ "$(gh run list --json databaseId --jq '[.[].databaseId] | @tsv')" = $'3\t2\t1' ]
}

@test "run list --commit lists that head's runs only" {
  runs_on_a_twice_then_b

  [ "$(gh run list --commit "$old" --limit 5 --json databaseId --jq '.[].databaseId')" = 1 ]
}

@test "run list with no --json prints the runs as gh does to a pipe" {
  pr_adding a

  run gh run list --branch a

  [ "$status" -eq 0 ]
  [[ $output == $'completed\tsuccess\tadd a\tci\ta\tpull_request\t1\t0s\t'* ]]
}

@test "api check-runs on a PR head's SHA shows that head's run, old heads keeping theirs" {
  pr_adding a
  old=$(origin rev-parse a)
  red_once pr checks 1 || true
  push_commit
  new=$(origin rev-parse a)

  [ "$(red_once api "repos/harness-dry-run/toy/commits/$new/check-runs" --jq '.check_runs[] | [.id, .head_sha, .conclusion, .html_url] | @tsv')" = "2"$'\t'"$new"$'\tsuccess\thttps://github.com/harness-dry-run/toy/actions/runs/2' ]
  [ "$(red_once api "repos/harness-dry-run/toy/commits/$old/check-runs" --jq '[.total_count, .check_runs[0].conclusion] | @tsv')" = $'1\tfailure' ]
}

@test "api check-runs on an unknown SHA fails as GitHub words it" {
  run --separate-stderr gh api repos/harness-dry-run/toy/commits/0123abc/check-runs

  [ "$status" -eq 1 ]
  [[ $stderr == *'No commit found for SHA: 0123abc (HTTP 422)'* ]]
}

@test "pr checks on a PR whose head is not pushed reports no checks, as gh does" {
  git switch -q -c unpushed
  gh pr create --head unpushed --title t --body b >/dev/null

  run --separate-stderr gh pr checks 1

  [ "$status" -eq 1 ]
  [[ $stderr == *"no checks reported on the 'unpushed' branch"* ]]
}

# The review gather's Gather query on PR $1, as the kernel calls it, with the
# flags after it. The fake reads only the operation name, so the selection is
# cut short.
gather() {
  gh api graphql -f query='query Gather($owner: String!, $name: String!, $number: Int!) { repository { pullRequest { body } } }' \
    -f owner=o -f name=r -F number="$1" "${@:2}"
}

# The SimilarPrs query on the commits given, one variable cN each.
similar() {
  local fields=() i=0 sha
  for sha in "$@"; do
    fields+=(-f "c$i=$sha")
    i=$((i + 1))
  done
  gh api graphql -f query='query SimilarPrs($owner: String!, $name: String!, $c0: GitObjectID!) { repository { c0: object(oid: $c0) { id } } }' \
    -f owner=o -f name=r "${fields[@]}"
}

# Rewrites PR #1's stored object through the jq filter $1.
seed() {
  local pr="$HARNESS_DRY_RUN_GH_STATE/prs/1.json"
  jq -c "$1" "$pr" >"$pr.new"
  mv "$pr.new" "$pr"
}

@test "api graphql Gather gives the repo's name, the PR's title, body, base and head commits, and no closing issue" {
  pr_adding a

  run gather 1 --jq '.data.repository | [.nameWithOwner] + (.pullRequest | [.title, .body, .baseRefOid, .headRefOid, .closingIssuesReferences.totalCount]) | @tsv'

  [ "$status" -eq 0 ]
  [ "$output" = "harness-dry-run/toy"$'\t'"add a"$'\t'"b"$'\t'"$(origin rev-parse main)"$'\t'"$(origin rev-parse a)"$'\t0' ]
}

@test "api graphql Gather gives the reviews, the owner's as the viewer's" {
  pr_adding a
  HARNESS_DRY_RUN_AS_OWNER=1 gh pr review 1 --approve 2>/dev/null
  seed '.reviews += [{author: {login: "someone"}, submittedAt: "2026-01-02T03:04:05Z", body: "theirs"}]'

  run gather 1 --jq '.data.repository.pullRequest.reviews | del(.nodes[0].createdAt)'

  [ "$output" = '{"totalCount":2,"nodes":[{"viewerDidAuthor":true,"author":{"login":"harness-dry-run"},"authorAssociation":"OWNER","body":""},{"viewerDidAuthor":false,"author":{"login":"someone"},"authorAssociation":"NONE","createdAt":"2026-01-02T03:04:05Z","body":"theirs"}]}' ]
}

@test "api graphql Gather stamps a review with the time it was submitted" {
  pr_adding a
  HARNESS_DRY_RUN_AS_OWNER=1 gh pr review 1 --approve 2>/dev/null

  run gather 1 --jq '.data.repository.pullRequest.reviews.nodes[0].createdAt'

  [ "$status" -eq 0 ]
  [ "$output" = "$(jq -r '.reviews[0].submittedAt' "$HARNESS_DRY_RUN_GH_STATE/prs/1.json")" ]
  [[ $output =~ ^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z$ ]]
}

@test "api graphql Gather gives the stored comments, each by its author, association and time" {
  pr_adding a
  seed '.comments = [{author: {login: "someone"}, authorAssociation: "COLLABORATOR", createdAt: "2026-01-02T03:04:05Z", body: "why?"},
    {author: {login: "harness-dry-run"}, createdAt: "2026-01-02T03:05:06Z", body: "because"}]'

  run gather 1 --jq .data.repository.pullRequest.comments

  [ "$output" = '{"totalCount":2,"nodes":[{"viewerDidAuthor":false,"author":{"login":"someone"},"authorAssociation":"COLLABORATOR","createdAt":"2026-01-02T03:04:05Z","body":"why?"},{"viewerDidAuthor":true,"author":{"login":"harness-dry-run"},"authorAssociation":"OWNER","createdAt":"2026-01-02T03:05:06Z","body":"because"}]}' ]
}

@test "api graphql Gather gives each stored issue the PR closes, with its comments" {
  pr_adding a
  mkdir "$HARNESS_DRY_RUN_GH_STATE/issues"
  for n in 7 8; do
    jq -n -c --argjson n "$n" '{number: $n, title: "t\($n)", body: "b\($n)",
      url: "https://github.com/harness-dry-run/toy/issues/\($n)",
      comments: [{author: {login: "someone"}, createdAt: "2026-01-02T03:04:05Z", body: "me too"}]}' \
      >"$HARNESS_DRY_RUN_GH_STATE/issues/$n.json"
  done
  seed '.closingIssuesReferences = [{number: 7}]'

  run gather 1 --jq .data.repository.pullRequest.closingIssuesReferences

  [ "$output" = '{"totalCount":1,"nodes":[{"number":7,"title":"t7","body":"b7","url":"https://github.com/harness-dry-run/toy/issues/7","repository":{"nameWithOwner":"harness-dry-run/toy"},"comments":{"totalCount":1,"nodes":[{"viewerDidAuthor":false,"author":{"login":"someone"},"authorAssociation":"NONE","createdAt":"2026-01-02T03:04:05Z","body":"me too"}]}}]}' ]
}

@test "api graphql Gather gives the stored review threads in GitHub's shape" {
  pr_adding a
  seed '.reviewThreads = [{path: "a.txt", line: null, subjectType: "FILE", diffSide: "RIGHT", isResolved: true, isOutdated: false,
    comments: [{author: {login: "harness-dry-run"}, createdAt: "2026-01-02T03:04:05Z", body: "mine"},
      {author: {login: "someone"}, createdAt: "2026-01-02T03:05:06Z", body: "reply"}]}]'

  run gather 1 --jq .data.repository.pullRequest.reviewThreads

  [ "$output" = '{"totalCount":1,"nodes":[{"path":"a.txt","line":null,"subjectType":"FILE","diffSide":"RIGHT","isResolved":true,"isOutdated":false,"comments":{"totalCount":2,"nodes":[{"viewerDidAuthor":true,"author":{"login":"harness-dry-run"},"authorAssociation":"OWNER","createdAt":"2026-01-02T03:04:05Z","body":"mine"},{"viewerDidAuthor":false,"author":{"login":"someone"},"authorAssociation":"NONE","createdAt":"2026-01-02T03:05:06Z","body":"reply"}]}}]}' ]
}

@test "api graphql Gather of a PR with no stored threads has none" {
  pr_adding a

  run gather 1 --jq .data.repository.pullRequest.reviewThreads

  [ "$output" = '{"totalCount":0,"nodes":[]}' ]
}

@test "api graphql Gather of an unknown PR fails as gh words it" {
  pr_adding a

  run --separate-stderr gather 7

  [ "$status" -eq 1 ]
  [ "$stderr" = 'gh: Could not resolve to a PullRequest with the number of 7.' ]
  [ "$(jq -c '[.data.repository.pullRequest, .errors[0].type]' <<<"$output")" = '[null,"NOT_FOUND"]' ]
}

@test "api graphql Gather with the number as a -f string fails as GitHub types it" {
  pr_adding a

  run --separate-stderr gh api graphql -f query='query Gather($number: Int!) { x }' -f number=1

  [ "$status" -eq 1 ]
  [[ $stderr == *'Variable $number of type Int! was provided invalid value'* ]]
}

@test "api graphql SimilarPrs maps a squash-merge commit to its merged PR" {
  pr_adding a
  gh pr merge 1 --squash --match-head-commit "$(origin rev-parse a)" 2>/dev/null

  run similar "$(origin rev-parse main)"

  [ "$status" -eq 0 ]
  [ "$(jq -c '.data.repository.c0.associatedPullRequests.nodes[] | [.number, .title, .url, .state]' <<<"$output")" = '[1,"add a","https://github.com/harness-dry-run/toy/pull/1","MERGED"]' ]
}

@test "api graphql SimilarPrs gives the merged PR's body, comments and review threads" {
  pr_adding a
  seed '.comments = [{author: {login: "someone"}, createdAt: "2026-01-02T03:04:05Z", body: "ship it"}]
    | .reviewThreads = [{path: "a.txt", line: 1, subjectType: "LINE", diffSide: "RIGHT", isResolved: false, isOutdated: false,
      comments: [{author: {login: "someone"}, createdAt: "2026-01-02T03:05:06Z", body: "why?"}]}]'
  gh pr merge 1 --squash --match-head-commit "$(origin rev-parse a)" 2>/dev/null

  run similar "$(origin rev-parse main)"

  [ "$status" -eq 0 ]
  [ "$(jq -c '.data.repository.c0.associatedPullRequests.nodes[] | [.body, .comments, .reviewThreads.nodes[0].comments.nodes[0].createdAt]' <<<"$output")" = '["b",{"totalCount":1,"nodes":[{"viewerDidAuthor":false,"author":{"login":"someone"},"authorAssociation":"NONE","createdAt":"2026-01-02T03:04:05Z","body":"ship it"}]},"2026-01-02T03:05:06Z"]' ]
}

@test "api graphql SimilarPrs gives a commit no merge made no PR, and an unknown one null" {
  pr_adding a

  run similar "$(origin rev-parse main)" 0123456789012345678901234567890123456789

  [ "$output" = '{"data":{"repository":{"c0":{"associatedPullRequests":{"nodes":[]}},"c1":null}}}' ]
}

@test "api graphql of a query with no fake fails naming the call" {
  run --separate-stderr gh api graphql -f query='query Viewer { viewer { login } }'

  [ "$status" -eq 1 ]
  [[ $stderr == *'no fake for `gh api graphql -f query=query Viewer'* ]]
}

@test "api graphql -F of a file has no fake" {
  run --separate-stderr gh api graphql -F query=@q.graphql

  [ "$status" -eq 1 ]
  [[ $stderr == *'no fake for `gh api graphql -F query=@q.graphql'* ]]
}
