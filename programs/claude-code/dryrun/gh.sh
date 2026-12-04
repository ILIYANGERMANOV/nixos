# shellcheck shell=bash
# A fake `gh` for the dry run's sandbox, over one PR in $DRYRUN_GH_DIR/pr.json,
# as the kernel's e2e fake. Every call is logged to calls.log. `pr view` with a
# URL answers that PR open for review; without one, the branch's PR or none, as
# gh words it. `pr create` and `issue create` print a URL; `pr ready` takes the
# PR out of draft. Any other call only logs.

dir="$DRYRUN_GH_DIR"
pr="$dir/pr.json"
printf '%s\n' "$*" >>"$dir/calls.log"
# Outside a repo, such as a 10x run's notes dir, there is no branch.
branch=$(git branch --show-current 2>/dev/null || true)

pr_json() {
  printf '{"url":"%s","baseRefName":"main","headRefName":"%s","isDraft":%s,"state":"OPEN"}\n' "$1" "$2" "$3"
}

case "${1:-} ${2:-}" in
  "pr view")
    case "${3:-}" in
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
      [[ $arg != --draft && $arg != -d ]] || draft=true
    done
    url=https://github.com/dryrun/toy/pull/1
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
    echo https://github.com/dryrun/toy/issues/1
    ;;
  *) ;;
esac
