# shellcheck shell=bash
# A fake `gh` for a dry run, over one PR in $HARNESS_DRY_RUN_GH_STATE/pr.json,
# started from PR #636's. Every call is logged to calls.log first. `pr view`
# with a URL answers that PR open for review; without one, the branch's PR or
# none, as gh words it. `pr create` and `issue create` print a URL; `pr ready`
# takes the PR out of draft. Any other call fails loudly: a flow that needs it
# has to teach it here, never get a silent success.

dir=${HARNESS_DRY_RUN_GH_STATE:?"fake gh: HARNESS_DRY_RUN_GH_STATE is not set"}
pr="$dir/pr.json"
printf '%s\n' "$*" >>"$dir/calls.log"
# Outside a repo, such as a 10x run's notes dir, there is no branch.
branch=$(git branch --show-current 2>/dev/null || true)

pr_json() {
  printf '{"url":"%s","baseRefName":"main","headRefName":"%s","isDraft":%s,"state":"OPEN"}\n' "$1" "$2" "$3"
}

case "${1-} ${2-}" in
  "pr view")
    case "${3-}" in
      https://*) pr_json "$3" feat false ;;
      *)
        if [[ -f $pr ]]; then
          cat "$pr"
        else
          echo "no pull requests found for branch \"$branch\"" >&2
          exit 1
        fi
        ;;
    esac
    ;;
  "pr create")
    draft=false
    for arg in "$@"; do
      if [[ $arg == --draft || $arg == -d ]]; then
        draft=true
      fi
    done
    url=https://github.com/harness-dry-run/toy/pull/1
    pr_json "$url" "$branch" "$draft" >"$pr"
    echo "$url"
    ;;
  "pr ready")
    if [[ -f $pr ]]; then
      sed 's/"isDraft":true/"isDraft":false/' "$pr" >"$pr.new"
      mv "$pr.new" "$pr"
    fi
    ;;
  "issue create")
    echo https://github.com/harness-dry-run/toy/issues/1
    ;;
  *)
    echo "fake gh: no fake for \`gh $*\`: teach programs/harness-dry-run/gh.sh" >&2
    exit 1
    ;;
esac
