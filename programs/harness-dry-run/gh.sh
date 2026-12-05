# shellcheck shell=bash
# A fake `gh` for a dry run, over the PRs in $HARNESS_DRY_RUN_GH_STATE/prs,
# one gh-shaped object per PR as <number>.json, numbered from 1 in creation
# order. Every call is logged to calls.log first. A `pr` call names the PR by
# number or URL, or else means the current branch's newest PR, failing as gh
# words it when there is none. `--json` picks fields and `--jq` filters, as
# gh does; `--repo` is accepted and ignored, there being one repo. That repo
# is the bare origin.git beside the state dir, read by path, so a call from a
# dir with no remote sees it too: a PR's head commit is its head branch there,
# read on every call. `pr list --json` lists the open PRs, newest first,
# filtered by `--head`; with no `--json` it prints them as gh does to a pipe.
# `repo view --json` names the one repo, its default branch main.
#
# `pr merge --squash --match-head-commit` squashes the head onto the base in
# origin.git as GitHub does. `pr review --approve` is refused, as GitHub
# refuses an author's self-approval, unless HARNESS_DRY_RUN_AS_OWNER=1 says
# the repo's owner calls. `api` answers a compare, the base's check-runs, a
# PR's commits, the branches and the default branch's root contents.
#
# Each PR has one run, numbered as the PR. `pr checks` is green, or with
# HARNESS_DRY_RUN_CI=red-once red while PR #1's head is still the first commit
# it checked, so a fix pushed after turns it green. It answers at once, so
# --watch changes nothing. Each answer is logged to checks.log as
# `<pass|fail> <sha>`. The red run fails as a runner lost mid-job does:
# `run view 1` and its `--log-failed` show that, and `run rerun 1` turns it
# green on the same head.
#
# Any other call or flag fails loudly: a flow that needs it has to teach it
# here, never get a silent success.

dir=${HARNESS_DRY_RUN_GH_STATE:?"fake gh: HARNESS_DRY_RUN_GH_STATE is not set"}
printf '%s\n' "$*" >>"$dir/calls.log"
prs="$dir/prs"
origin="$dir/../origin.git"
repo=harness-dry-run/toy
# The user, the repo's owner, as a review's author.
owner=harness-dry-run

main() {
  case "${1-} ${2-}" in
    "pr view")
      parse_flags "$@"
      resolve_pr
      view
      ;;
    "pr create")
      parse_flags "$@"
      create
      ;;
    "pr list")
      parse_flags "$@"
      [[ -z $target ]] || no_fake "$@"
      if [[ -n $fields ]]; then
        list
      else
        list_lines
      fi
      ;;
    "repo view")
      parse_flags "$@"
      [[ -n $fields ]] || no_fake "$@"
      repo_view
      ;;
    "pr edit")
      parse_flags "$@"
      # Only a body edit is faked: no flow edits anything else yet.
      [[ -n $body && -z $title$base ]] || no_fake "$@"
      resolve_pr
      # shellcheck disable=SC2016 # a jq filter, $body is jq's
      update '.body = $body' --arg body "$body"
      pr_url "$n"
      ;;
    "pr ready")
      parse_flags "$@"
      resolve_pr
      update '.isDraft = false'
      ;;
    "pr merge")
      parse_flags "$@"
      # Only a squash pinned to the head read is faked, as the merge loop runs it.
      [[ $squash == true && -n $match ]] || no_fake "$@"
      resolve_pr
      merge
      ;;
    "pr review")
      parse_flags "$@"
      [[ $approve == true ]] || no_fake "$@"
      resolve_pr
      approve
      ;;
    "pr checks")
      parse_flags "$@"
      [[ -z $fields$jq_filter ]] || no_fake "$@"
      resolve_pr
      checks
      ;;
    "run view")
      parse_flags "$@"
      [[ -z $fields$jq_filter ]] || no_fake "$@"
      resolve_run
      if [[ $log == true ]]; then
        run_log
      else
        run_summary
      fi
      ;;
    "run rerun")
      parse_flags "$@"
      resolve_run
      mkdir -p "$dir/ci"
      touch "$dir/ci/$n.rerun"
      echo "Requested rerun of run $n"
      ;;
    "issue create")
      echo https://github.com/harness-dry-run/toy/issues/1
      ;;
    api\ *)
      parse_flags "$@"
      [[ -z $target ]] || no_fake "$@"
      api "$@"
      ;;
    *) no_fake "$@" ;;
  esac
}

no_fake() {
  echo "fake gh: no fake for \`gh $*\`: teach programs/harness-dry-run/gh.sh" >&2
  exit 1
}

# Sets target, fields, jq_filter, title, body, base, head, draft, log, squash,
# match and approve from the flags the faked calls share, after the two words
# naming the call. A flag none of them knows is no fake.
parse_flags() {
  local call=("$@")
  shift 2
  target="" fields="" jq_filter="" title="" body="" base="" head="" match=""
  draft=false log=false squash=false approve=false
  while (($# > 0)); do
    # A flag with a value takes two words, the rest one.
    case "$1" in
      --json) fields=$2 ;;
      --jq | -q) jq_filter=$2 ;;
      --repo | -R) ;;
      --title | -t) title=$2 ;;
      --body | -b) body=$2 ;;
      --body-file | -F) body=$(cat "$2") ;;
      --base | -B) base=$2 ;;
      --head | -H) head=$2 ;;
      --match-head-commit) match=$2 ;;
      --draft | -d) draft=true && shift && continue ;;
      --log | --log-failed) log=true && shift && continue ;;
      --squash | -s) squash=true && shift && continue ;;
      --approve | -a) approve=true && shift && continue ;;
      --watch | --failed) shift && continue ;;
      -*) no_fake "${call[@]}" ;;
      *) target=$1 && shift && continue ;;
    esac
    shift 2
  done
}

# Sets n and pr to the PR the call names, or the current branch's, failing as
# gh does when there is none.
resolve_pr() {
  case "$target" in
    "")
      local remotes branch all
      # Outside a repo, such as a 10x run's notes dir, there is no remote.
      remotes=$(git remote 2>/dev/null || true)
      if [[ -z $remotes ]]; then
        echo "no git remotes found" >&2
        exit 1
      fi
      branch=$(git branch --show-current)
      all=$(all_prs)
      n=$(jq -r --arg b "$branch" 'map(select(.headRefName == $b)) | last | .number // empty' <<<"$all")
      if [[ -z $n ]]; then
        echo "no pull requests found for branch \"$branch\"" >&2
        exit 1
      fi
      ;;
    *)
      n=${target##*/}
      if [[ ! $n =~ ^[0-9]+$ || ! -f $prs/$n.json ]]; then
        echo "GraphQL: Could not resolve to a PullRequest with the number of $n. (repository.pullRequest)" >&2
        exit 1
      fi
      ;;
  esac
  pr="$prs/$n.json"
}

# Sets n and pr to the PR whose run the call names: run n is PR #n's.
resolve_run() {
  n=${target##*/}
  if [[ ! $n =~ ^[0-9]+$ || ! -f $prs/$n.json ]]; then
    echo "failed to get run: HTTP 404: Not Found (https://api.github.com/repos/$repo/actions/runs/$n)" >&2
    exit 1
  fi
  pr="$prs/$n.json"
}

# Every PR as a JSON array, in number order.
all_prs() {
  local files=("$prs"/*.json)
  # With no PR the glob stays as written.
  if [[ -f ${files[0]} ]]; then
    jq -c -s 'sort_by(.number)' "${files[@]}"
  else
    echo '[]'
  fi
}

# The --json fields of a PR object, as a jq function.
# shellcheck disable=SC2016 # a jq function, $f and $p are jq's
pick='def pick($f): . as $p | reduce ($f | split(","))[] as $k ({}; .[$k] = $p[$k]);'

view() {
  local out
  out=$(pr_object "$pr")
  if [[ -n $fields ]]; then
    out=$(jq -c --arg f "$fields" "$pick"' pick($f)' <<<"$out")
  fi
  print "$out"
}

# The open PRs, newest first, matching --head when it is given.
list() {
  local all numbers out
  all=$(all_prs)
  numbers=$(jq -r --arg h "$head" \
    'map(select(.state == "OPEN" and ($h == "" or .headRefName == $h))) | reverse[] | .number' <<<"$all")
  out=$(for m in $numbers; do pr_object "$prs/$m.json"; done)
  out=$(jq -c -s --arg f "$fields" "$pick"' map(pick($f))' <<<"$out")
  print "$out"
}

# The open PRs as gh prints them to a pipe: number, title, head and state,
# tab separated. gh adds a created-at column; no PR here stores one.
list_lines() {
  local fields=number,title,headRefName,isDraft jq_filter
  jq_filter='.[] | [.number, .title, .headRefName, (if .isDraft then "DRAFT" else "OPEN" end)] | @tsv'
  list
}

repo_view() {
  local out
  out=$(jq -n -c --arg r "$repo" --arg f "$fields" "$pick"' {nameWithOwner: $r,
    defaultBranchRef: {name: "main"}, url: "https://github.com/\($r)",
    sshUrl: "git@github.com:\($r).git"} | pick($f)')
  print "$out"
}

# The stored PR $1 with what GitHub derives: its head commit, and mergeable,
# always MERGEABLE since a conflict makes `pr merge` fail loudly instead.
pr_object() {
  local oid
  oid=$(pr_head "$1")
  jq -c --arg oid "$oid" '. + {headRefOid: $oid, mergeable: "MERGEABLE"}' "$1"
}

# Prints a JSON answer, through --jq when it is given, compact as gh prints
# to a pipe.
print() {
  local out=$1
  if [[ -n $jq_filter ]]; then
    jq -r -c "$jq_filter" <<<"$out"
  else
    printf '%s\n' "$out"
  fi
}

# Takes the next number under a lock, since children may create PRs at once,
# and refuses a second open PR from a head into the same base, as gh does.
create() {
  local all existing url
  head=${head:-$(git branch --show-current)}
  base=${base:-main}
  mkdir -p "$prs"
  {
    flock 9
    all=$(all_prs)
    existing=$(jq -r --arg h "$head" --arg b "$base" \
      'map(select(.state == "OPEN" and .headRefName == $h and .baseRefName == $b)) | first | .url // empty' <<<"$all")
    if [[ -n $existing ]]; then
      printf 'a pull request for branch "%s" into branch "%s" already exists:\n%s\n' "$head" "$base" "$existing" >&2
      exit 1
    fi
    n=$(jq length <<<"$all")
    n=$((n + 1))
    url=$(pr_url "$n")
    # Written aside and moved in, so a reader never sees half a PR.
    jq -n -c --argjson n "$n" --arg url "$url" --arg base "$base" --arg head "$head" \
      --argjson draft "$draft" --arg title "$title" --arg body "$body" \
      '{number: $n, url: $url, baseRefName: $base, headRefName: $head, isDraft: $draft,
        state: "OPEN", title: $title, body: $body, comments: [], reviews: [], commits: []}' \
      >"$prs/.$n.new"
    mv "$prs/.$n.new" "$prs/$n.json"
  } 9>"$dir/lock"
  echo "$url"
}

pr_url() {
  echo "https://github.com/$repo/pull/$1"
}

# Rewrites the PR through the jq filter $1, with the jq arguments after it.
update() {
  jq -c "${@:2}" "$1" "$pr" >"$pr.new"
  mv "$pr.new" "$pr"
}

# Merges as gh and GitHub do: a merged PR only warns; a closed or draft PR or
# a head moved since --match-head-commit's read is refused.
merge() {
  local state draft title target_base oid
  state=$(jq -r .state "$pr")
  draft=$(jq -r .isDraft "$pr")
  title=$(jq -r .title "$pr")
  target_base=$(jq -r .baseRefName "$pr")
  case $state in
    MERGED)
      echo "! Pull request $repo#$n was already merged" >&2
      return 0
      ;;
    CLOSED) refuse "Pull Request is closed" ;;
    OPEN) ;;
    *)
      echo "fake gh: PR #$n's state is OPEN, CLOSED or MERGED, not $state" >&2
      exit 1
      ;;
  esac
  [[ $draft == false ]] || refuse "Pull Request is still a draft"
  oid=$(pr_head "$pr")
  [[ $oid == "$match" ]] || refuse "Head branch was modified. Review and try the merge again."
  squash_onto "$target_base" "$oid" "$title (#$n)"
  update '.state = "MERGED"'
  echo "✓ Squashed and merged pull request $repo#$n ($title)" >&2
}

refuse() {
  echo "GraphQL: $1 (mergePullRequest)" >&2
  exit 1
}

# Squashes commit $2 onto branch $1 in origin.git with message $3, as one
# commit GitHub makes, by plumbing: a bare repo has no worktree to merge in.
# The update is a compare-and-swap, so a base moved meanwhile fails it.
squash_onto() {
  local ref="refs/heads/$1" old tree new
  old=$(git --git-dir="$origin" rev-parse --verify "$ref")
  tree=$(git --git-dir="$origin" merge-tree --write-tree "$old" "$2") ||
    refuse "Pull Request is not mergeable"
  new=$(GIT_AUTHOR_NAME=$owner GIT_AUTHOR_EMAIL=$owner@example.invalid \
    GIT_COMMITTER_NAME=GitHub GIT_COMMITTER_EMAIL=noreply@github.com \
    git --git-dir="$origin" commit-tree "$tree" -p "$old" -m "$3")
  git --git-dir="$origin" update-ref "$ref" "$new" "$old"
}

# An approval by the owner at the head, the only review a flow gets.
approve() {
  local oid now
  if [[ ${HARNESS_DRY_RUN_AS_OWNER-} != 1 ]]; then
    echo "failed to create review: GraphQL: Can not approve your own pull request (addPullRequestReview)" >&2
    exit 1
  fi
  oid=$(pr_head "$pr")
  now=$(date -u +%Y-%m-%dT%H:%M:%SZ)
  # shellcheck disable=SC2016 # a jq filter, $owner, $oid and $now are jq's
  update '.reviews += [{author: {login: $owner}, authorAssociation: "OWNER", body: "",
    state: "APPROVED", commit: {oid: $oid}, submittedAt: $now}]' \
    --arg owner "$owner" --arg oid "$oid" --arg now "$now"
  echo "✓ Approved pull request $repo#$n" >&2
}

# The REST calls the merge loop makes, on any owner and repo.
api() {
  case "$2" in
    repos/*/*/compare/*...*) compare "${2#repos/*/*/compare/}" ;;
    repos/*/*/commits/HEAD/check-runs*)
      print '{"total_count":1,"check_runs":[{"name":"ci","status":"completed","conclusion":"success"}]}'
      ;;
    repos/*/*/pulls/*/commits)
      target=${2#repos/*/*/pulls/}
      target=${target%/commits}
      resolve_pr
      pr_commits
      ;;
    repos/*/*/branches) branches ;;
    repos/*/*/contents) contents ;;
    *) no_fake "$@" ;;
  esac
}

branches() {
  local refs out
  refs=$(git --git-dir="$origin" for-each-ref --format='%(refname:short) %(objectname)' refs/heads)
  out=$(jq -R -s -c 'split("\n") | map(select(. != "") | split(" ") | {name: .[0], commit: {sha: .[1]}})' <<<"$refs")
  print "$out"
}

# PR $pr's commits ahead of its base, oldest first, as GitHub lists them.
pr_commits() {
  local base oid shas sha message commits out=()
  base=$(jq -r .baseRefName "$pr")
  oid=$(pr_head "$pr")
  shas=$(git --git-dir="$origin" rev-list --reverse "$base..$oid")
  for sha in $shas; do
    message=$(git --git-dir="$origin" log -1 --format=%B "$sha")
    out+=("$(jq -n -c --arg sha "$sha" --arg m "$message" '{sha: $sha, commit: {message: $m}}')")
  done
  commits=$(jq -s -c . <<<"${out[*]-}")
  print "$commits"
}

# The root of main, as GitHub lists a directory: blobs are files, trees dirs.
contents() {
  local tree out
  tree=$(git --git-dir="$origin" ls-tree main)
  out=$(jq -R -s -c 'split("\n") | map(select(. != "") | split("\t") as [$meta, $name] | ($meta | split(" ")) as [$mode, $type, $sha]
      | {name: $name, path: $name, sha: $sha, type: (if $type == "tree" then "dir" else "file" end)})' <<<"$tree")
  print "$out"
}

# Compares <base>...<head> in $1 as GitHub does: the head's commits ahead of
# the base and the base's behind it, from their merge base.
compare() {
  local base=${1%%...*} head=${1#*...} counts behind ahead status out
  if ! git --git-dir="$origin" rev-parse -q --verify "$base^{commit}" >/dev/null ||
    ! git --git-dir="$origin" rev-parse -q --verify "$head^{commit}" >/dev/null; then
    echo "gh: Not Found (HTTP 404)" >&2
    exit 1
  fi
  counts=$(git --git-dir="$origin" rev-list --left-right --count "$base...$head")
  read -r behind ahead <<<"$counts"
  case "$behind $ahead" in
    "0 0") status=identical ;;
    "0 "*) status=ahead ;;
    *" 0") status=behind ;;
    *) status=diverged ;;
  esac
  out=$(jq -n -c --arg s "$status" --argjson a "$ahead" --argjson b "$behind" \
    '{status: $s, ahead_by: $a, behind_by: $b, total_commits: $a}')
  print "$out"
}

checks() {
  local sha verdict
  sha=$(pr_head "$pr")
  verdict=$(verdict "$sha")
  echo "$verdict $sha" >>"$dir/checks.log"
  printf 'ci\t%s\t0s\thttps://github.com/%s/actions/runs/%s\n' "$verdict" "$repo" "$n"
  # gh pr checks exits 1 on a failed check, with or without --watch.
  [[ $verdict == pass ]] || exit 1
}

# The run as `gh run view` sums it up, X failed and ✓ passed.
run_summary() {
  local branch sha now mark=✓
  branch=$(jq -r .headRefName "$pr")
  sha=$(head_oid "$branch")
  now=$(verdict "$sha")
  [[ $now == pass ]] || mark=X
  printf '\n%s %s ci · %s\nTriggered via pull_request\n\nJOBS\n%s ci in 0s (ID %s)\n' \
    "$mark" "$branch" "$n" "$mark" "$n"
  [[ $now == fail ]] || return 0
  printf '\nTo see what failed, try: gh run view %s --log-failed\n' "$n"
}

# The failed steps' log, as gh prints it: job, step, then the line. Nothing
# while the run is green.
run_log() {
  local sha now at=$'ci\tRun check\t2026-01-01T00:00:00.0000000Z'
  sha=$(pr_head "$pr")
  now=$(verdict "$sha")
  [[ $now == fail ]] || return 0
  printf '%s ##[error]The runner has received a shutdown signal. This can happen when the runner service is stopped, or a manually started runner is canceled.\n' "$at"
  printf '%s ##[error]The operation was canceled.\n' "$at"
}

# The CI verdict on PR #n's head commit $1. The first head it sees is the one
# red-once fails, on PR #1 only: one child's CI is red once.
verdict() {
  local first
  mkdir -p "$dir/ci"
  if [[ ! -f $dir/ci/$n.first ]]; then
    echo "$1" >"$dir/ci/$n.first"
  fi
  first=$(cat "$dir/ci/$n.first")
  case "${HARNESS_DRY_RUN_CI-green}" in
    green) echo pass ;;
    red-once) red_once "$1" "$first" ;;
    *)
      echo "fake gh: HARNESS_DRY_RUN_CI is green or red-once, not $HARNESS_DRY_RUN_CI" >&2
      exit 1
      ;;
  esac
}

# Red on PR #1's first head $2 until a rerun, green on any later head.
red_once() {
  if [[ $n == 1 && $1 == "$2" && ! -f $dir/ci/$n.rerun ]]; then
    echo fail
  else
    echo pass
  fi
}

# The head commit of the PR stored in file $1.
pr_head() {
  local ref
  ref=$(jq -r .headRefName "$1")
  head_oid "$ref"
}

# The commit branch $1 is at on origin, or nothing before its first push, as
# gh shows a PR whose head is gone. Exit 1 is that absence; any other fails.
head_oid() {
  git --git-dir="$origin" rev-parse -q --verify "refs/heads/$1" || [[ $? == 1 ]]
}

main "$@"
