# shellcheck shell=bash
# A fake `gh` for a dry run, over the PRs in $HARNESS_DRY_RUN_GH_STATE/prs,
# one gh-shaped object per PR as <number>.json, numbered from 1 in creation
# order. Every call is logged to calls.log first. A `pr` call names the PR by
# number or URL, or else means the current branch's newest PR, failing as gh
# words it when there is none. `--json` picks fields and `--jq` filters, as
# gh does; `--repo` is accepted and ignored, there being one repo. That repo
# is the bare origin.git beside the state dir, read by path, so a call from a
# dir with no remote sees it too: a PR's head commit is its head branch there,
# read on every call. `pr create` writes refs/pull/<n>/head there, as GitHub
# does at open. `pr list --json` lists the open PRs, newest first,
# filtered by `--head`; with no `--json` it prints them as gh does to a pipe.
# `repo view --json` names the one repo, its default branch main.
#
# `pr merge --squash --match-head-commit` squashes the head onto the base in
# origin.git as GitHub does. `pr review --approve` is refused, as GitHub
# refuses an author's self-approval, unless HARNESS_DRY_RUN_AS_OWNER=1 says
# the repo's owner calls. `api` answers a compare, a commit's check-runs, a
# PR's commits and files, the branches and the default branch's root
# contents, all GET. It also lists a PR's reviews, and creates one by a POST
# of the JSON body
# --input names, as github-actions[bot]: a create-review's comments become
# review threads. A seeded file review-422 in the state dir fails the next
# create-review as GitHub refuses an unresolvable line, HTTP 422, and is
# used up by it. `pr view` serves isCrossRepository as stored, else false.
# `api graphql` answers the review gather's two queries, picked by their
# operation name: Gather reads a PR, its conversation and the issues it
# closes, SimilarPrs maps commits to the PRs squash-merged as them.
#
# Each head an open PR's branch reaches gets its own run, as a push does on
# GitHub, numbered from 1 in the order the fake first sees the heads: any CI
# call first gives every open PR's current head a run. So a push or rebase
# gets a new run, and the old head keeps its old one. `pr checks` shows the
# current head's run, `run list` lists the runs newest first, and
# `commits/<sha>/check-runs` shows that head's run; a commit with no PR run,
# such as the base's head, has one green push check. A run is green, or with
# HARNESS_DRY_RUN_CI=red-once PR #1's first run is red until rerun. CI answers
# at once, so --watch changes nothing. Each `pr checks` answer is logged to
# checks.log as `<pass|fail> <sha>`. The red run fails as a runner lost
# mid-job does: `run view 1` and its `--log-failed` show that, and
# `run rerun 1` turns it green on the same head.
#
# Any other call or flag fails loudly: a flow that needs it has to teach it
# here, never get a silent success.
#
# The repo is $GH_REPO, as gh reads it, else harness-dry-run/toy. Each write
# served here, and each call not served, is also logged to writes.log, so a
# flow that must not write can be checked: only a served read is known safe.

dir=${HARNESS_DRY_RUN_GH_STATE:?"fake gh: HARNESS_DRY_RUN_GH_STATE is not set"}
printf '%s\n' "$*" >>"$dir/calls.log"
prs="$dir/prs"
# One run per line: its id, its PR's number, its head and when it started,
# tab separated, the id being the line's number.
runs="$dir/ci/runs.tsv"
origin="$dir/../origin.git"
# gh's own variable for the repo a call means, OWNER/REPO.
repo=${GH_REPO:-harness-dry-run/toy}
runs_url="https://github.com/$repo/actions/runs"
# The user, the repo's owner, as a review's author.
owner=harness-dry-run

main() {
  case "${1-} ${2-}" in
    "pr view")
      parse_flags "$@"
      resolve_pr
      view
      ;;
    "pr diff")
      parse_flags "$@"
      resolve_pr
      diff_pr
      ;;
    "pr create")
      parse_flags "$@"
      wrote "$@"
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
      wrote "$@"
      resolve_pr
      # shellcheck disable=SC2016 # a jq filter, $body is jq's
      update '.body = $body' --arg body "$body"
      pr_url "$n"
      ;;
    "pr ready")
      parse_flags "$@"
      wrote "$@"
      resolve_pr
      update '.isDraft = false'
      ;;
    "pr merge")
      parse_flags "$@"
      # Only a squash pinned to the head read is faked, as the merge loop runs it.
      [[ $squash == true && -n $match ]] || no_fake "$@"
      wrote "$@"
      resolve_pr
      merge
      ;;
    "pr review")
      parse_flags "$@"
      [[ $approve == true ]] || no_fake "$@"
      wrote "$@"
      resolve_pr
      approve
      ;;
    "pr checks")
      parse_flags "$@"
      [[ -z $jq_filter || -n $fields ]] || no_fake "$@"
      resolve_pr
      checks
      ;;
    "run list")
      parse_flags "$@"
      [[ -z $target$title$body$base$head ]] || no_fake "$@"
      run_list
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
      wrote "$@"
      resolve_run
      touch "$dir/ci/$id.rerun"
      echo "Requested rerun of run $id"
      ;;
    "issue create")
      parse_flags "$@"
      [[ -z $target ]] || no_fake "$@"
      wrote "$@"
      # No flow reads a created issue back, so none is stored: every one
      # is #1. The issues a Gather reads are seeded in issues/.
      echo "https://github.com/$repo/issues/1"
      ;;
    # Claude Code asks at start. The world's gh is logged out, as gh words it.
    "auth token")
      echo "no oauth token found for github.com" >&2
      exit 1
      ;;
    # Before `api *`: its -f and -F are fields, not parse_flags' body file.
    "api graphql") graphql "$@" ;;
    api\ *)
      parse_flags "$@"
      [[ -n $target ]] || no_fake "$@"
      api "$target" "$@"
      ;;
    *) no_fake "$@" ;;
  esac
}

no_fake() {
  wrote "$@"
  echo "fake gh: no fake for \`gh $*\`: teach programs/harness-dry-run/gh.sh" >&2
  exit 1
}

# A call with a flag the fake does not know. An api read answers as
# unserved_read does, whatever its output flags. A read sends no method flag
# and no field (gh's -X, -f, -F, --input). Any other has no fake.
unknown_flag() {
  local word
  [[ $1 == api ]] || no_fake "$@"
  for word in "${@:3}"; do
    case "$word" in
      -X* | --method* | -f* | --raw-field* | -F* | --field* | --input*) no_fake "$@" ;;
      *) ;;
    esac
  done
  unserved_read "${2-}" "$@"
}

# An api read of endpoint $1 the fake serves not, then the call. A read of a
# repo other than $repo answers 404, as GitHub answers a repo the world
# lacks: a reviewer checking an action's pin makes one. Any other has no fake.
unserved_read() {
  [[ $1 != repos/* || $1 == "repos/$repo/"* ]] || http_error 404 "Not Found" '[]'
  shift
  no_fake "$@"
}

wrote() {
  printf '%s\n' "$*" >>"$dir/writes.log"
}

# Sets target, fields, jq_filter, title, body, base, head, draft, log, squash,
# match, approve, name_only, on_branch, on_commit, limit, method and input
# from the flags the faked calls share, after the words naming the call. A
# flag none of them knows goes to unknown_flag. An api-only flag on another
# call is no fake.
parse_flags() {
  local call=("$@")
  # api's one positional word, its endpoint, may come after its flags, so
  # it is the target.
  if [[ $1 == api ]]; then shift; else shift 2; fi
  target="" fields="" jq_filter="" title="" body="" base="" head="" match=""
  on_branch="" on_commit="" limit=20 method="" input=""
  draft=false log=false squash=false approve=false paginate=false name_only=false
  while (($# > 0)); do
    # A flag with a value takes two words, the rest one.
    case "$1" in
      --json) fields=$2 ;;
      --jq | -q) jq_filter=$2 ;;
      --repo | -R) ;;
      # A label changes nothing a flow reads back.
      --label | -l) ;;
      --title | -t) title=$2 ;;
      --body | -b) body=$2 ;;
      --body-file | -F) body=$(cat "$2") ;;
      --base | -B) base=$2 ;;
      --head | -H) head=$2 ;;
      --match-head-commit) match=$2 ;;
      --branch) on_branch=$2 ;;
      --commit) on_commit=$2 ;;
      --limit | -L) limit=$2 ;;
      # CI answers at once, so --watch's poll interval changes nothing.
      --interval | -i) ;;
      --method | -X) method=$2 ;;
      --input) input=$2 ;;
      # Every list fits one page here, so following the next pages changes
      # nothing.
      --paginate) paginate=true && shift && continue ;;
      --draft | -d) draft=true && shift && continue ;;
      --log | --log-failed) log=true && shift && continue ;;
      --squash | -s) squash=true && shift && continue ;;
      --approve | -a) approve=true && shift && continue ;;
      --watch | --failed) shift && continue ;;
      --name-only) name_only=true && shift && continue ;;
      -*) unknown_flag "${call[@]}" ;;
      *) target=$1 && shift && continue ;;
    esac
    shift 2
  done
  [[ ${call[0]} == api || $method$input == "" && $paginate == false ]] || no_fake "${call[@]}"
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

# Sets id, n, pr and sha to the run the call names, its PR and its head.
resolve_run() {
  local found
  id=${target##*/}
  register_runs
  found=$(run_line "$id")
  if [[ -z $found ]]; then
    echo "failed to get run: HTTP 404: Not Found (https://api.github.com/repos/$repo/actions/runs/$id)" >&2
    exit 1
  fi
  IFS=$'\t' read -r id n sha _ <<<"$found"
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

# A run's verdict, pass or fail, as a check's conclusion, as a jq function.
# shellcheck disable=SC2016 # a jq function, $v is jq's
conclusion='def conclusion($v): if $v == "pass" then "success" else "failure" end;'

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

# The stored PR $1 with what GitHub derives: its head and base commits, and
# mergeable, always MERGEABLE since a conflict makes `pr merge` fail loudly
# instead. A PR is from this repo's own branch unless a test seeds
# isCrossRepository.
pr_object() {
  local oid base
  oid=$(pr_head "$1")
  base=$(jq -r .baseRefName "$1")
  base=$(head_oid "$base")
  jq -c --arg oid "$oid" --arg base "$base" \
    '{isCrossRepository: false} + . + {headRefOid: $oid, baseRefOid: $base, mergeable: "MERGEABLE"}' "$1"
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
    pull_ref "$n" "$head"
  } 9>"$dir/lock"
  echo "$url"
}

# PR $n's changes as gh prints them: from the merge base of its base branch
# and its pushed head, whole or, with --name-only, the paths alone.
diff_pr() {
  local range flags=()
  range=$(pr_range "$pr")
  [[ $name_only == false ]] || flags=(--name-only)
  git --git-dir="$origin" diff "${flags[@]}" "$range"
}

# The base...head range of the PR stored in file $1, on its pull ref: GitHub
# keeps refs/pull/<n>/head after the head branch is deleted, so the PR's
# changes outlive its branch.
pr_range() {
  jq -r '"refs/heads/\(.baseRefName)...refs/pull/\(.number)/head"' "$1"
}

# GitHub makes refs/pull/<n>/head when the PR opens, at its head's commit;
# origin's post-receive hook moves it on each later push. A head not pushed
# yet has no commit, so no ref.
pull_ref() {
  local oid
  oid=$(head_oid "$2")
  [[ -z $oid ]] || git --git-dir="$origin" update-ref "refs/pull/$1/head" "$oid"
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
  local state draft title target_base oid merged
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
  merged=$(squash_onto "$target_base" "$oid" "$title (#$n)")
  # shellcheck disable=SC2016 # a jq filter, $sha is jq's
  update '.state = "MERGED" | .mergeCommit = {oid: $sha}' --arg sha "$merged"
  echo "✓ Squashed and merged pull request $repo#$n ($title)" >&2
}

refuse() {
  echo "GraphQL: $1 (mergePullRequest)" >&2
  exit 1
}

# Squashes commit $2 onto branch $1 in origin.git with message $3, as one
# commit GitHub makes, by plumbing: a bare repo has no worktree to merge in.
# The update is a compare-and-swap, so a base moved meanwhile fails it.
# Prints the new commit.
squash_onto() {
  local ref="refs/heads/$1" old tree new
  old=$(git --git-dir="$origin" rev-parse --verify "$ref")
  tree=$(git --git-dir="$origin" merge-tree --write-tree "$old" "$2") ||
    refuse "Pull Request is not mergeable"
  new=$(GIT_AUTHOR_NAME=$owner GIT_AUTHOR_EMAIL=$owner@example.invalid \
    GIT_COMMITTER_NAME=GitHub GIT_COMMITTER_EMAIL=noreply@github.com \
    git --git-dir="$origin" commit-tree "$tree" -p "$old" -m "$3")
  git --git-dir="$origin" update-ref "$ref" "$new" "$old"
  echo "$new"
}

# An approval by the owner at the head, the only review a flow gets.
approve() {
  local oid now
  if [[ ${HARNESS_DRY_RUN_AS_OWNER-} != 1 ]]; then
    echo "failed to create review: GraphQL: Can not approve your own pull request (addPullRequestReview)" >&2
    exit 1
  fi
  oid=$(pr_head "$pr")
  now=$(utc_now)
  # shellcheck disable=SC2016 # a jq filter, $owner, $oid and $now are jq's
  update '.reviews += [{author: {login: $owner}, authorAssociation: "OWNER", body: "",
    state: "APPROVED", commit: {oid: $oid}, submittedAt: $now}]' \
    --arg owner "$owner" --arg oid "$oid" --arg now "$now"
  echo "✓ Approved pull request $repo#$n" >&2
}

# Now, as GitHub stamps a review or a run: UTC, to the second.
utc_now() {
  date -u +%Y-%m-%dT%H:%M:%SZ
}

# The REST calls the merge loop and the PR review make, on any owner and repo.
# Takes the endpoint, then the call. As gh does, the method is GET, or POST
# when --input gives a body.
api() {
  local endpoint=$1
  shift
  [[ -n $method || -z $input ]] || method=POST
  method=${method:-GET}
  case "$method $endpoint" in
    "GET repos/"*/*/compare/*...*) compare "${endpoint#repos/*/*/compare/}" ;;
    "GET repos/"*/*/commits/*/check-runs*)
      target=${endpoint#repos/*/*/commits/}
      check_runs "${target%%/check-runs*}"
      ;;
    "GET repos/"*/*/pulls/*/commits)
      target=${endpoint#repos/*/*/pulls/}
      target=${target%/commits}
      resolve_pr
      pr_commits
      ;;
    "GET repos/"*/*/pulls/*/files | "GET repos/"*/*/pulls/*/files\?*)
      rest_pr "${endpoint%%\?*}" /files
      pr_files
      ;;
    "GET repos/"*/*/pulls/*/reviews)
      rest_pr "$endpoint" /reviews
      reviews
      ;;
    "POST repos/"*/*/pulls/*/reviews)
      wrote "$@"
      rest_pr "$endpoint" /reviews
      create_review
      ;;
    "GET repos/"*/*/branches) branches ;;
    "GET repos/"*/*/contents) contents ;;
    "GET "*) unserved_read "$endpoint" "$@" ;;
    *) no_fake "$@" ;;
  esac
}

# Sets n and pr to the PR REST path $1, ending in $2, names, failing as gh
# does on an unknown one.
rest_pr() {
  n=${1#repos/*/*/pulls/}
  n=${n%"$2"}
  pr="$prs/$n.json"
  [[ $n =~ ^[0-9]+$ && -f $pr ]] || http_error 404 "Not Found" '[]'
}

# Fails as gh does on an HTTP error: GitHub's JSON answer on stdout, unfiltered
# by --jq, and its message, each of its errors and the status on stderr.
http_error() {
  local answer message
  answer=$(jq -n -c --arg m "$2" --argjson e "$3" --arg s "$1" \
    '{message: $m} + (if $e == [] then {} else {errors: $e} end)
      + {documentation_url: "https://docs.github.com/rest", status: $s}')
  message=$(jq -r '[.message] + (.errors // []) | join("\n")' <<<"$answer")
  printf '%s\n' "$answer"
  printf 'gh: %s (HTTP %s)\n' "$message" "$1" >&2
  exit 1
}

# A stored review as GitHub's REST API gives it, numbered $id, as a jq
# function. Reviews are stored gh-shaped, as `pr review` writes them.
# shellcheck disable=SC2016 # a jq function, $url is jq's
rest_review='def rest_review($id): {id: $id, user: {login: .author.login}, body, state,
  html_url: "\($url)#pullrequestreview-\($id)", author_association: .authorAssociation,
  submitted_at: .submittedAt, commit_id: .commit.oid};'

# PR $pr's reviews, oldest first, each numbered by its place, as GitHub lists
# them.
reviews() {
  local url out
  url=$(pr_url "$n")
  out=$(jq -c --arg url "$url" "$rest_review"'
    .reviews | to_entries | map(.key as $k | .value | rest_review($k + 1))' "$pr")
  print "$out"
}

# Creates a review on PR $pr from the JSON body --input names, as
# github-actions[bot], at its commit_id or else the head, under the lock like
# create. Each comment opens a review thread, from its start_line when it has
# one, as GraphQL's startLine. GitHub also refuses a comment
# whose line is outside the diff; that is not checked here, only seeded.
create_review() {
  local request oid now url out
  request=$(cat -- "$input")
  url=$(pr_url "$n")
  oid=$(pr_head "$pr")
  now=$(utc_now)
  {
    flock 9
    if [[ -f $dir/review-422 ]]; then
      rm "$dir/review-422"
      http_error 422 "Unprocessable Entity" '["Line could not be resolved"]'
    fi
    # The request goes in on stdin: a long review passes an argument's limit.
    # shellcheck disable=SC2016 # a jq filter, $req, $bot, $oid and $now are jq's
    update '$req[0] as $r | ($r.commit_id // $oid) as $sha | {author: {login: $bot}, authorAssociation: "NONE",
        body: ($r.body // ""), commit: {oid: $sha}, submittedAt: $now,
        state: {APPROVE: "APPROVED", REQUEST_CHANGES: "CHANGES_REQUESTED", COMMENT: "COMMENTED"}[$r.event]} as $review
      | .reviews += [$review]
      | .reviewThreads += [$r.comments // [] | .[] | {path, startLine: .start_line, line, subjectType: "LINE", diffSide: (.side // "RIGHT"),
          isResolved: false, isOutdated: false, comments: [{author: $review.author, createdAt: $now, body}]}]' \
      --slurpfile req /dev/stdin --arg bot "github-actions[bot]" --arg oid "$oid" --arg now "$now" <<<"$request"
    out=$(jq -c --arg url "$url" "$rest_review"'.reviews | length as $id | last | rest_review($id)' "$pr")
  } 9>"$dir/lock"
  print "$out"
}

# A GraphQL call as `gh api graphql` takes it: `-f key=value` a string,
# `-F key=value` typed as gh types it (an integer, true, false or null, else a
# string), the `query` field the query text and every other a variable. It
# answers by the operation the query names; owner and name are ignored, there
# being one repo.
graphql() {
  local call=("$@") query
  shift 2
  vars='{}' jq_filter=""
  while (($# > 0)); do
    case "$1" in
      --jq | -q) jq_filter=$2 ;;
      -f | --raw-field) field "$2" '.' ;;
      # gh reads a file for -F key=@path: no flow passes one.
      -F | --field)
        [[ ${2#*=} != @* ]] || no_fake "${call[@]}"
        field "$2" 'if test("^-?[0-9]+$") then tonumber
          elif . == "true" then true elif . == "false" then false
          elif . == "null" then null else . end'
        ;;
      *) no_fake "${call[@]}" ;;
    esac
    shift 2
  done
  query=$(jq -r '.query // ""' <<<"$vars")
  vars=$(jq -c 'del(.query)' <<<"$vars")
  [[ $query =~ ^[[:space:]]*query[[:space:]]+([A-Za-z_][A-Za-z0-9_]*) ]] || no_fake "${call[@]}"
  case "${BASH_REMATCH[1]}" in
    Gather) gather ;;
    SimilarPrs) similar_prs ;;
    *) no_fake "${call[@]}" ;;
  esac
}

# Adds field $1, key=value, to vars, its value typed by the jq filter $2.
field() {
  [[ $1 == *=* ]] || {
    echo "field \"$1\" requires a value separated by an '=' sign" >&2
    exit 1
  }
  vars=$(jq -c --arg k "${1%%=*}" --arg v "${1#*=}" ".[\$k] = (\$v | $2)" <<<"$vars")
}

# GraphQL's shapes of a stored PR's comments and review threads, as jq
# functions. The viewer is the owner, who posts every review a flow makes.
# Comments are stored gh-shaped, {author: {login}, createdAt, body}; a stored
# review has submittedAt instead, which stands for GitHub's createdAt. One
# stored with no authorAssociation is the owner's when the owner wrote it,
# else NONE. Review threads are stored as {path, startLine, line,
# subjectType, diffSide, isResolved, isOutdated, comments}.
# shellcheck disable=SC2016 # jq functions, $owner is jq's
graphql_shapes='
  def connection(f): {totalCount: length, nodes: map(f)};
  def comment: {viewerDidAuthor: (.author.login == $owner), author: {login: .author.login},
    authorAssociation: (.authorAssociation // (if .author.login == $owner then "OWNER" else "NONE" end)),
    createdAt: (.createdAt // .submittedAt), body};
  def comments: .comments // [] | connection(comment);
  def threads: .reviewThreads // [] | connection({path, line, subjectType, diffSide, isResolved, isOutdated,
    comments: comments});'

# The Gather query: the repo's name, PR $number's title, body, refs, comments, reviews and review
# threads, and the issues it closes. Issues are stored gh-shaped as
# issues/<number>.json, {number, title, body, url, comments}; a PR's stored
# closingIssuesReferences names them, [{number}].
gather() {
  local number base oid issues out
  number=$(jq -r '.number | numbers' <<<"$vars")
  if [[ -z $number ]]; then
    # shellcheck disable=SC2016 # GitHub's words, $number the variable's name
    echo 'gh: Variable $number of type Int! was provided invalid value' >&2
    exit 1
  fi
  pr="$prs/$number.json"
  if [[ ! -f $pr ]]; then
    # gh prints GitHub's answer and the error both.
    jq -n -c --argjson n "$number" '{data: {repository: {pullRequest: null}},
      errors: [{type: "NOT_FOUND", path: ["repository", "pullRequest"],
        message: "Could not resolve to a PullRequest with the number of \($n)."}]}'
    echo "gh: Could not resolve to a PullRequest with the number of $number." >&2
    exit 1
  fi
  base=$(jq -r .baseRefName "$pr")
  base=$(head_oid "$base")
  oid=$(pr_head "$pr")
  issues=$(all_issues)
  out=$(jq -c --arg owner "$owner" --arg repo "$repo" --arg base "$base" --arg oid "$oid" --argjson issues "$issues" "$graphql_shapes"'
    {data: {repository: {nameWithOwner: $repo, pullRequest: {
      title,
      body,
      comments: comments,
      closingIssuesReferences: (.closingIssuesReferences // [] | map($issues[.number | tostring])
        | connection({number, title, body, url, repository: {nameWithOwner: $repo}, comments: comments})),
      baseRefOid: $base,
      headRefOid: $oid,
      reviews: (.reviews | connection(comment)),
      reviewThreads: threads
    }}}}' "$pr")
  print "$out"
}

# Every stored issue as a JSON object keyed by its number.
all_issues() {
  local files=("$dir"/issues/*.json)
  # With no issue the glob stays as written.
  if [[ -f ${files[0]} ]]; then
    jq -c -s 'map({key: (.number | tostring), value: .}) | from_entries' "${files[@]}"
  else
    echo '{}'
  fi
}

# The SimilarPrs query: for each variable cN, a commit sha, the PR squash-merged
# as that commit with its body, comments and review threads, as
# `cN: object(oid: $cN) { ... on Commit {
# associatedPullRequests } }` answers. A commit origin lacks is null; one no
# merge made has no PR. GitHub also links a commit to the open PRs whose head
# holds it: no flow asks that of an unmerged commit, so it is not faked.
similar_prs() {
  local all keys key sha answers=() out
  all=$(all_prs)
  keys=$(jq -r 'keys_unsorted[] | select(test("^c[0-9]+$"))' <<<"$vars")
  for key in $keys; do
    sha=$(jq -r --arg k "$key" '.[$k]' <<<"$vars")
    if git --git-dir="$origin" rev-parse -q --verify "$sha^{commit}" >/dev/null; then
      answers+=("$(jq -c --arg k "$key" --arg sha "$sha" --arg owner "$owner" "$graphql_shapes"'{($k): {associatedPullRequests: {nodes:
        map(select(.mergeCommit.oid == $sha) | {number, title, url, state, body,
          comments: comments, reviewThreads: threads})}}}' <<<"$all")")
    else
      answers+=("$(jq -n -c --arg k "$key" '{($k): null}')")
    fi
  done
  out=$(jq -s -c 'add // {} | {data: {repository: .}}' <<<"${answers[*]-}")
  print "$out"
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

# PR $pr's files from the merge base of its base and its head, as GitHub's
# REST lists them: each path, its status, its line counts and its hunks. A
# rename lists as a removal and an addition: the fake detects none.
pr_files() {
  local range changed status path counts added deleted patch files out=()
  range=$(pr_range "$pr")
  changed=$(git --git-dir="$origin" diff --no-renames --name-status "$range")
  while IFS=$'\t' read -r status path; do
    # An empty diff reads as one empty line.
    [[ -n $path ]] || continue
    counts=$(git --git-dir="$origin" diff --no-renames --numstat "$range" -- "$path")
    read -r added deleted _ <<<"$counts"
    patch=$(git --git-dir="$origin" diff --no-renames "$range" -- "$path")
    patch=$(sed -n '/^@@/,$p' <<<"$patch")
    out+=("$(jq -n -c --arg f "$path" --arg s "$status" --arg a "$added" --arg d "$deleted" --arg p "$patch" \
      '{A: "added", D: "removed", M: "modified", T: "changed"} as $word
        # A binary file counts "-" lines, as git does: GitHub counts it 0.
        | ($a | tonumber? // 0) as $a | ($d | tonumber? // 0) as $d
        | {filename: $f, status: $word[$s], additions: $a, deletions: $d, changes: ($a + $d), patch: $p}')")
  done <<<"$changed"
  files=$(jq -s -c . <<<"${out[*]-}")
  print "$files"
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
  local branch id verdict out
  register_runs
  sha=$(pr_head "$pr")
  id=$(head_run "$n" "$sha")
  if [[ -z $id ]]; then
    branch=$(jq -r .headRefName "$pr")
    echo "no checks reported on the '$branch' branch" >&2
    exit 1
  fi
  verdict=$(verdict "$id")
  echo "$verdict $sha" >>"$dir/checks.log"
  if [[ -n $fields ]]; then
    out=$(jq -n -c --arg v "$verdict" --arg link "$runs_url/$id" --arg f "$fields" "$pick"'
      [{name: "ci", workflow: "ci", event: "pull_request", description: "", link: $link,
        bucket: $v, state: (if $v == "pass" then "SUCCESS" else "FAILURE" end)} | pick($f)]')
    # gh pr checks --json exits 0 whatever the checks say.
    print "$out"
    return
  fi
  printf 'ci\t%s\t0s\t%s/%s\n' "$verdict" "$runs_url" "$id"
  # gh pr checks exits 1 on a failed check, with or without --watch.
  [[ $verdict == pass ]] || exit 1
}

# The runs as `gh run list` gives them, newest first, at most --limit, those
# of --branch and --commit only when given.
run_list() {
  local lines i objects=() out
  register_runs
  mapfile -t lines <"$runs"
  # The register appends, so its last line is the newest run.
  for ((i = ${#lines[@]} - 1; i >= 0; i--)); do
    objects+=("$(run_object "${lines[i]%%$'\t'*}")")
  done
  out=$(jq -c -s --arg b "$on_branch" --arg c "$on_commit" --argjson l "$limit" \
    'map(select(($b == "" or .headBranch == $b) and ($c == "" or .headSha == $c))) | .[:$l]' <<<"${objects[*]-}")
  if [[ -n $fields ]]; then
    out=$(jq -c --arg f "$fields" "$pick"' map(pick($f))' <<<"$out")
    print "$out"
  else
    # As gh prints to a pipe: status, conclusion, title, workflow, branch,
    # event, id, elapsed and start.
    jq -r '.[] | [.status, .conclusion, .displayTitle, .workflowName, .headBranch, .event,
      .databaseId, "0s", .createdAt] | @tsv' <<<"$out"
  fi
}

# Run $1 as gh's --json fields of a workflow run name it.
run_object() {
  local found m sha created verdict attempt=1
  found=$(run_line "$1")
  IFS=$'\t' read -r _ m sha created <<<"$found"
  verdict=$(verdict "$1")
  [[ ! -f $dir/ci/$1.rerun ]] || attempt=2
  jq -c --argjson id "$1" --arg sha "$sha" --arg created "$created" --arg v "$verdict" \
    --arg url "$runs_url/$1" --argjson attempt "$attempt" \
    "$conclusion"'{databaseId: $id, number: $id, attempt: $attempt, headSha: $sha, headBranch: .headRefName,
      status: "completed", conclusion: conclusion($v),
      name: "ci", workflowName: "ci", displayTitle: .title, event: "pull_request", url: $url,
      createdAt: $created, startedAt: $created, updatedAt: $created}' "$prs/$m.json"
}

# Commit $1's check runs as GitHub's REST API lists them: each PR run on
# that head, or, for a commit no PR run checked, one green push check.
check_runs() {
  local ref=$1 sha ids run verdict checks=() out
  # HEAD is the default branch's head, as on GitHub, whatever origin.git's
  # own HEAD names.
  [[ $ref != HEAD ]] || ref=main
  sha=$(git --git-dir="$origin" rev-parse -q --verify "$ref^{commit}") || {
    echo "gh: No commit found for SHA: $1 (HTTP 422)" >&2
    exit 1
  }
  register_runs
  ids=$(awk -F'\t' -v s="$sha" '$3 == s {print $1}' "$runs")
  for run in $ids; do
    verdict=$(verdict "$run")
    checks+=("$(jq -n -c --argjson id "$run" --arg sha "$sha" --arg url "$runs_url/$run" --arg v "$verdict" \
      "$conclusion"'{id: $id, name: "ci", head_sha: $sha, status: "completed",
        conclusion: conclusion($v), html_url: $url, details_url: $url}')")
  done
  if ((${#checks[@]} == 0)); then
    checks=("$(jq -n -c --arg sha "$sha" '{name: "ci", head_sha: $sha, status: "completed", conclusion: "success"}')")
  fi
  out=$(jq -c -s '{total_count: length, check_runs: .}' <<<"${checks[*]}")
  print "$out"
}

# Gives every open PR's pushed head that has no run yet its run, numbered
# next, under the lock: children call gh at once.
register_runs() {
  local all heads m branch sha known count now
  mkdir -p "$dir/ci"
  {
    flock 9
    touch "$runs"
    all=$(all_prs)
    heads=$(jq -r '.[] | select(.state == "OPEN") | [.number, .headRefName] | @tsv' <<<"$all")
    now=$(utc_now)
    while IFS=$'\t' read -r m branch; do
      # With no open PR the here-string is one empty line.
      [[ -n $m ]] || continue
      sha=$(head_oid "$branch")
      known=$(head_run "$m" "$sha")
      [[ -n $sha && -z $known ]] || continue
      count=$(wc -l <"$runs")
      printf '%s\t%s\t%s\t%s\n' "$((count + 1))" "$m" "$sha" "$now" >>"$runs"
    done <<<"$heads"
  } 9>"$dir/lock"
}

# Run $1's line of the register, or nothing when there is no such run.
run_line() {
  awk -F'\t' -v id="$1" '$1 == id' "$runs"
}

# The id of PR #$1's run on head $2, or nothing when it has none.
head_run() {
  awk -F'\t' -v m="$1" -v s="$2" '$2 == m && $3 == s {print $1}' "$runs"
}

# The run as `gh run view` sums it up, X failed and ✓ passed.
run_summary() {
  local branch now mark=✓
  branch=$(jq -r .headRefName "$pr")
  now=$(verdict "$id")
  [[ $now == pass ]] || mark=X
  printf '\n%s %s ci · %s\nTriggered via pull_request\n\nJOBS\n%s ci in 0s (ID %s)\n' \
    "$mark" "$branch" "$id" "$mark" "$id"
  [[ $now == fail ]] || return 0
  printf '\nTo see what failed, try: gh run view %s --log-failed\n' "$id"
}

# The failed steps' log, as gh prints it: job, step, then the line. Nothing
# while the run is green.
run_log() {
  local now at=$'ci\tRun check\t2026-01-01T00:00:00.0000000Z'
  now=$(verdict "$id")
  [[ $now == fail ]] || return 0
  printf '%s ##[error]The runner has received a shutdown signal. This can happen when the runner service is stopped, or a manually started runner is canceled.\n' "$at"
  printf '%s ##[error]The operation was canceled.\n' "$at"
}

# The CI verdict of run $1, pass or fail.
verdict() {
  case "${HARNESS_DRY_RUN_CI-green}" in
    green) echo pass ;;
    red-once) red_once "$1" ;;
    *)
      echo "fake gh: HARNESS_DRY_RUN_CI is green or red-once, not $HARNESS_DRY_RUN_CI" >&2
      exit 1
      ;;
  esac
}

# Red on PR #1's first run $1 until a rerun, green on any other: one child's
# CI is red once.
red_once() {
  local first
  first=$(awk -F'\t' '$2 == 1 {print $1; exit}' "$runs")
  if [[ $1 == "$first" && ! -f $dir/ci/$1.rerun ]]; then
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
