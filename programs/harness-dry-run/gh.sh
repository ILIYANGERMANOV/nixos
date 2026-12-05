# shellcheck shell=bash
# A fake `gh` for a dry run, over one PR, #1, in $HARNESS_DRY_RUN_GH_STATE/pr.json.
# Every call is logged to calls.log first. A `pr` call names the PR by number
# or URL, or else means the current branch's PR, failing as gh words it when
# there is none. `--json` picks fields and `--jq` filters, as gh does;
# `--repo` is accepted and ignored, there being one repo. The head commit is
# the head branch on origin, read on every call. `pr list --json` lists that
# PR, or nothing, filtered by `--head`.
#
# `pr checks` is green, or with HARNESS_DRY_RUN_CI=red-once red while the head
# is still the first commit it checked, so a fix pushed after turns it green.
# It answers at once, so --watch changes nothing. Each answer is logged to
# checks.log as `<pass|fail> <sha>`. Its one run, 1, fails as a runner lost
# mid-job does: `run view 1` and its `--log-failed` show that, and
# `run rerun 1` turns it green on the same head.
#
# Any other call or flag fails loudly: a flow that needs it has to teach it
# here, never get a silent success.

dir=${HARNESS_DRY_RUN_GH_STATE:?"fake gh: HARNESS_DRY_RUN_GH_STATE is not set"}
pr="$dir/pr.json"
printf '%s\n' "$*" >>"$dir/calls.log"
url=https://github.com/harness-dry-run/toy/pull/1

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
      # gh prints a table with no --json: no flow reads one yet.
      [[ -n $fields && -z $target ]] || no_fake "$@"
      list
      ;;
    "pr edit")
      parse_flags "$@"
      # Only a body edit is faked: no flow edits anything else yet.
      [[ -n $body && -z $title$base ]] || no_fake "$@"
      resolve_pr
      # shellcheck disable=SC2016 # a jq filter, $body is jq's
      update '.body = $body'
      echo "$url"
      ;;
    "pr ready")
      parse_flags "$@"
      resolve_pr
      update '.isDraft = false'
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
      touch "$dir/rerun"
      echo "Requested rerun of run 1"
      ;;
    "issue create")
      echo https://github.com/harness-dry-run/toy/issues/1
      ;;
    *) no_fake "$@" ;;
  esac
}

no_fake() {
  echo "fake gh: no fake for \`gh $*\`: teach programs/harness-dry-run/gh.sh" >&2
  exit 1
}

# Sets target, fields, jq_filter, title, body, base, head, draft and log from
# the flags the faked calls share, after the two words naming the call. A flag
# none of them knows is no fake.
parse_flags() {
  local call=("$@")
  shift 2
  target="" fields="" jq_filter="" title="" body="" base="" head="" draft=false log=false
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
      --draft | -d) draft=true && shift && continue ;;
      --log | --log-failed) log=true && shift && continue ;;
      --watch | --failed) shift && continue ;;
      -*) no_fake "${call[@]}" ;;
      *) target=$1 && shift && continue ;;
    esac
    shift 2
  done
}

# Fails as gh does unless the call names the fake's PR or runs on its branch.
resolve_pr() {
  case "$target" in
    "")
      local remotes branch head=""
      # Outside a repo, such as a 10x run's notes dir, there is no remote.
      remotes=$(git remote 2>/dev/null || true)
      if [[ -z $remotes ]]; then
        echo "no git remotes found" >&2
        exit 1
      fi
      branch=$(git branch --show-current)
      if [[ -f $pr ]]; then
        head=$(head_ref)
      fi
      if [[ $head != "$branch" ]]; then
        echo "no pull requests found for branch \"$branch\"" >&2
        exit 1
      fi
      ;;
    1 | */pull/1)
      if [[ ! -f $pr ]]; then
        not_found
      fi
      ;;
    *) not_found ;;
  esac
}

resolve_run() {
  case "$target" in
    1 | */runs/1) ;;
    *)
      echo "failed to get run: HTTP 404: Not Found (https://api.github.com/repos/harness-dry-run/toy/actions/runs/$target)" >&2
      exit 1
      ;;
  esac
}

not_found() {
  echo "GraphQL: Could not resolve to a PullRequest with the number of ${target##*/}. (repository.pullRequest)" >&2
  exit 1
}

# The --json fields of a PR object, as a jq function.
# shellcheck disable=SC2016 # a jq function, $f and $p are jq's
pick='def pick($f): . as $p | reduce ($f | split(","))[] as $k ({}; .[$k] = $p[$k]);'

view() {
  local out
  out=$(pr_object)
  if [[ -n $fields ]]; then
    out=$(jq -c --arg f "$fields" "$pick"' pick($f)' <<<"$out")
  fi
  print "$out"
}

# The open PRs, the fake's one or none, matching --head when it is given.
list() {
  local out='[]' ref=""
  if [[ -f $pr ]]; then
    ref=$(head_ref)
  fi
  if [[ -n $ref && ${head:-$ref} == "$ref" ]]; then
    out=$(pr_object)
    out="[$out]"
  fi
  out=$(jq -c --arg f "$fields" "$pick"' map(pick($f))' <<<"$out")
  print "$out"
}

pr_object() {
  local oid
  oid=$(head_oid)
  jq -c --arg oid "$oid" '. + {headRefOid: $oid}' "$pr"
}

# Prints a JSON answer, through --jq when it is given.
print() {
  local out=$1
  if [[ -n $jq_filter ]]; then
    jq -r "$jq_filter" <<<"$out"
  else
    printf '%s\n' "$out"
  fi
}

create() {
  head=${head:-$(git branch --show-current)}
  jq -n -c --arg url "$url" --arg base "${base:-main}" --arg head "$head" \
    --argjson draft "$draft" --arg title "$title" --arg body "$body" \
    '{number: 1, url: $url, baseRefName: $base, headRefName: $head, isDraft: $draft,
      state: "OPEN", title: $title, body: $body, comments: [], reviews: [], commits: []}' >"$pr"
  echo "$url"
}

update() {
  jq -c --arg body "$body" "$1" "$pr" >"$pr.new"
  mv "$pr.new" "$pr"
}

checks() {
  local sha verdict
  sha=$(head_oid)
  verdict=$(verdict "$sha")
  echo "$verdict $sha" >>"$dir/checks.log"
  printf 'ci\t%s\t0s\thttps://github.com/harness-dry-run/toy/actions/runs/1\n' "$verdict"
  # gh pr checks exits 1 on a failed check, with or without --watch.
  [[ $verdict == pass ]] || exit 1
}

# The run as `gh run view` sums it up, X failed and ✓ passed.
run_summary() {
  local branch sha now mark=✓
  branch=$(head_ref)
  sha=$(head_oid)
  now=$(verdict "$sha")
  [[ $now == pass ]] || mark=X
  printf '\n%s %s ci · 1\nTriggered via pull_request\n\nJOBS\n%s ci in 0s (ID 1)\n' \
    "$mark" "$branch" "$mark"
  [[ $now == fail ]] || return 0
  printf '\nTo see what failed, try: gh run view 1 --log-failed\n'
}

# The failed steps' log, as gh prints it: job, step, then the line. Nothing
# while the run is green.
run_log() {
  local sha now at=$'ci\tRun check\t2026-01-01T00:00:00.0000000Z'
  sha=$(head_oid)
  now=$(verdict "$sha")
  [[ $now == fail ]] || return 0
  printf '%s ##[error]The runner has received a shutdown signal. This can happen when the runner service is stopped, or a manually started runner is canceled.\n' "$at"
  printf '%s ##[error]The operation was canceled.\n' "$at"
}

# The CI verdict on the head commit $1. The first head it sees is the one
# red-once fails.
verdict() {
  local first
  if [[ ! -f $dir/first-checked-sha ]]; then
    echo "$1" >"$dir/first-checked-sha"
  fi
  first=$(cat "$dir/first-checked-sha")
  case "${HARNESS_DRY_RUN_CI-green}" in
    green) echo pass ;;
    red-once) red_once "$1" "$first" ;;
    *)
      echo "fake gh: HARNESS_DRY_RUN_CI is green or red-once, not $HARNESS_DRY_RUN_CI" >&2
      exit 1
      ;;
  esac
}

# Red on the first head $2 until a rerun, green on any later head.
red_once() {
  if [[ $1 == "$2" && ! -f $dir/rerun ]]; then
    echo fail
  else
    echo pass
  fi
}

head_oid() {
  local ref line
  ref=$(head_ref)
  line=$(git ls-remote origin "refs/heads/$ref")
  echo "${line%%[[:space:]]*}"
}

head_ref() {
  jq -r .headRefName "$pr"
}

main "$@"
