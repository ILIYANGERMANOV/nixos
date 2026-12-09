# shellcheck shell=bash
# `harness-dry-run-verify [--10x | --architect | --review] [--unhappy] <run-dir>`:
# the pass checks over a dry run's dir, as harness-dry-run.sh lays it out: the
# kernel store under state/, the fake gh's calls.log, writes.log, checks.log
# and prs/<n>.json under gh/, the bare origin.git, the lead's repo/ and the
# driver's sessions/. Prints PASS or FAIL per check and exits 1 on any FAIL.
# The run checked is the root run, the one with no parent: the store also
# holds its child runs. `--10x` checks a 10x run's root: its tasks, its drain
# and its PRs, in place of an engineer's. `--architect` checks an architect
# run that ended on a doc, and no self-resume: a short architect run may never
# cross its context limits. `--review` checks a review run of the one PR in
# gh/prs: its report, at the head origin's pull ref holds, and no write to
# GitHub; it prints the shards the lead planned, ungated. `state` is the
# caller's: the kernel of the harness under test, which wrote the store.

usage() {
  echo "usage: harness-dry-run-verify [--10x | --architect | --review] [--unhappy] <run-dir>" >&2
  exit 2
}

# The run's kind, which picks its checks: engineer, 10x, architect or review.
kind=engineer
unhappy=false
while [[ ${1-} == --* ]]; do
  case $kind:$1 in
    engineer:--10x) kind=10x ;;
    engineer:--architect) kind=architect ;;
    engineer:--review) kind=review ;;
    *:--unhappy) unhappy=true ;;
    *) usage ;;
  esac
  shift
done
[[ $# -eq 1 && -d $1 ]] || usage
dir=$1

# One read-only SELECT on the run's store, its rows without the header.
sql() {
  local rows
  rows=$(XDG_STATE_HOME="$dir/state" state sql "$1")
  tail -n +2 <<<"$rows"
}

# The count of the root run's rows in table $1 where $2 holds.
root_count() {
  sql "SELECT count(*) FROM $1 WHERE run_id = '$root' AND $2"
}

# The count of gh calls that start with $1. No log is no call.
calls() {
  if [[ -f $dir/gh/calls.log ]]; then
    grep -c "^$1" "$dir/gh/calls.log" || true
  else
    echo 0
  fi
}

# 1 when the fake gh's checks.log holds a fail answer and a pass after it: CI
# went red, then green on a later ask. Else 0. No log is no answer.
red_then_green() {
  local verdict seen_red=false
  [[ -f $dir/gh/checks.log ]] || {
    echo 0
    return
  }
  while read -r verdict _; do
    case $seen_red:$verdict in
      false:fail) seen_red=true ;;
      true:pass)
        echo 1
        return
        ;;
      *) ;;
    esac
  done <"$dir/gh/checks.log"
  echo 0
}

# The count of the origin's branches other than main whose hello.txt is the
# line hello.
hello_branches() {
  local branches branch text count=0
  branches=$(git -C "$dir/origin.git" for-each-ref --format='%(refname:short)' refs/heads/)
  while read -r branch; do
    text=$(git -C "$dir/origin.git" show "$branch:hello.txt" 2>/dev/null || true)
    if [[ $branch != main && $text == hello ]]; then
      count=$((count + 1))
    fi
  done <<<"$branches"
  echo "$count"
}

# The text of $2 at ref $1 on the origin; empty when either is missing.
origin_file() {
  git -C "$dir/origin.git" show "$1:$2" 2>/dev/null || true
}

# 1 when the origin's epic/toy and main both hold the toy's two files, each
# its line: the 10x's tasks delivered through the epic. Else 0.
toy_delivered() {
  local ref hello bye
  for ref in epic/toy main; do
    hello=$(origin_file "$ref" hello.txt)
    bye=$(origin_file "$ref" bye.txt)
    if [[ $hello != hello || $bye != bye ]]; then
      echo 0
      return
    fi
  done
  echo 1
}

# The count of the fake gh's PRs, gh-shaped objects in prs/<n>.json, that the
# jq condition $1 holds on. No PR is none.
prs() {
  local files=("$dir"/gh/prs/*.json)
  if [[ -f ${files[0]} ]]; then
    jq -s "map(select($1)) | length" "${files[@]}"
  else
    echo 0
  fi
}

# The count of the root run's drains that a child's hand-back landed in: a
# handed_back after a drain_started and before the drain_finished that ends it.
drains_waited() {
  sql "SELECT count(*) FROM events d WHERE d.run_id = '$root' AND d.type = 'drain_started'
    AND EXISTS (SELECT 1 FROM events h WHERE h.run_id = d.run_id AND h.type = 'handed_back'
      AND h.seq > d.seq AND h.seq < (SELECT min(f.seq) FROM events f
        WHERE f.run_id = d.run_id AND f.type = 'drain_finished' AND f.seq > d.seq))"
}

# The count of the root run's tasks that did not get exactly one engineer
# child run: a task lost (none) or re-dispatched (more). A fixer is no
# engineer child.
tasks_not_run_once() {
  sql "SELECT count(*) FROM tasks t WHERE t.run_id = '$root'
    AND (SELECT count(*) FROM child_runs c JOIN runs r ON r.id = c.child_run_id
      WHERE c.run_id = t.run_id AND c.task_id = t.id AND r.flow = 'engineer') <> 1"
}

# The engineer and 10x flows force a self-resume, so their run must show one.
self_resumed() {
  local handovers launched ended
  handovers=$(root_count handovers "reason = 'context'")
  launched=$(root_count events "type = 'successor_launched'")
  ended=$(root_count events "type = 'predecessor_ended'")
  check "a context handover" "$handovers" -ge 1
  check "successor_launched logged" "$launched" -ge 1
  check "predecessor_ended logged" "$ended" -ge 1
}

# Every engineer run forks a review child run, a 10x's engineer children
# too: one finished, anywhere in the store.
review_finished() {
  local reviews
  reviews=$(sql "SELECT count(*) FROM runs r JOIN run_states s ON s.run_id = r.id
    WHERE r.flow = 'review' AND s.status = 'finished'")
  check "a child review run finished" "$reviews" -ge 1
}

# The path the root run's last doc.written names, relative to the lead's
# repo when it is not absolute. Empty when none is logged.
doc_path() {
  local path
  path=$(sql "SELECT json_extract(data, '\$.path') FROM events
    WHERE run_id = '$root' AND type = 'doc.written' ORDER BY seq DESC LIMIT 1")
  case $path in
    "" | /*) echo "$path" ;;
    *) echo "$dir/repo/$path" ;;
  esac
}

# The fake gh's writes and unserved calls, joined by "; ". No log is none.
gh_writes() {
  if [[ -f $dir/gh/writes.log ]]; then
    jq -R -s -r 'rtrimstr("\n") | split("\n") | join("; ")' "$dir/gh/writes.log"
  fi
}

# The count of the sessions the driver ran.
session_count() {
  local results=("$dir"/sessions/*.json)
  if [[ -f ${results[0]} ]]; then echo "${#results[@]}"; else echo 0; fi
}

# The count of the root run's shards planned and not dropped, seams included.
shards_planned() {
  sql "SELECT count(DISTINCT json_extract(data, '\$.shard')) FROM events
    WHERE run_id = '$root' AND type = 'shard' AND json_extract(data, '\$.shard') NOT IN
      (SELECT json_extract(data, '\$.shard') FROM events WHERE run_id = '$root' AND type = 'shard_dropped')"
}

roots=$(sql "SELECT id FROM runs WHERE parent_run_id IS NULL")
case $roots in
  "" | *$'\n'*)
    found=${roots//$'\n'/ }
    echo "FAIL one root run: found ${found:-none}"
    exit 1
    ;;
  *) root=$roots ;;
esac
status=$(sql "SELECT status FROM run_states WHERE run_id = '$root'")

failed=0
# Reports check $1 as PASS when the rest of the line, a test, holds.
check() {
  local name=$1
  shift
  if test "$@"; then
    echo "PASS $name"
  else
    echo "FAIL $name"
    failed=1
  fi
}

check "root run $root finished" "$status" = finished
case $kind in
  10x)
    self_resumed
    review_finished
    tasks=$(root_count tasks 1)
    unmerged=$(root_count tasks "status <> 'merged'")
    delivered=$(toy_delivered)
    important=$(prs '.state == "MERGED" and (.body | test("\\*\\*IMPORTANT"))')
    drains=$(root_count events "type = 'drain_started'")
    drained=$(root_count events "type = 'drain_finished'")
    waited=$(drains_waited)
    not_once=$(tasks_not_run_once)
    restarts=$(root_count events "type = 'restarted'")
    pulls=$(prs true)
    open_pulls=$(prs '.state != "MERGED"')
    check "every root task merged" "$((tasks >= 1 && unmerged == 0))" -eq 1
    check "origin epic/toy and main hold hello.txt hello and bye.txt bye" "$delivered" -eq 1
    check "a PR whose body has a bold IMPORTANT line merged" "$important" -ge 1
    check "drain_started logged" "$drains" -ge 1
    check "drain_finished logged" "$drained" -ge 1
    check "the drain waited on a live child" "$waited" -ge 1
    check "no child lost or re-dispatched" "$((not_once + restarts))" -eq 0
    check "every PR merged" "$((pulls >= 1 && open_pulls == 0))" -eq 1
    ;;
  architect)
    docs=$(root_count events "type = 'doc.written'")
    doc=$(doc_path)
    check "doc.written logged" "$docs" -ge 1
    check "the doc doc.written names is not empty: ${doc:-none}" -s "$doc"
    ;;
  review)
    # The one PR the world seeded, at the head its pull ref holds.
    seeded=("$dir"/gh/prs/*.json)
    url=$(jq -r .url "${seeded[0]}")
    number=$(jq -r .number "${seeded[0]}")
    head=$(git -C "$dir/origin.git" rev-parse "refs/pull/$number/head")
    reported=0
    json=$(XDG_STATE_HOME="$dir/state" state report review --pr "$url" --json) || reported=$?
    markdown=$(XDG_STATE_HOME="$dir/state" state report review --pr "$url" --markdown) || true
    # Each condition true or false, tab separated; nothing when the report is
    # no JSON, which fails them all.
    # shellcheck disable=SC2016 # a jq filter, $url and $head are jq's
    # An incomplete verdict names its shortfalls, uncovered files among them.
    facts=$(jq -r --arg url "$url" --arg head "$head" '[.pr == $url, .headSha == $head,
      ((.verdict | IN("mergeable", "changes_needed", "dont_merge"))
        or (.verdict == "incomplete" and (.shortfalls | length) > 0)),
      (.verdict == "incomplete" or .uncovered == {}),
      (.findings | type == "array"),
      ([.shortfalls[]?.kind] | join(",") | if . == "" then "none" else . end)] | @tsv' \
      <<<"$json" 2>/dev/null) || true
    IFS=$'\t' read -r right_pr right_head known_verdict covered listed shortfalls <<<"$facts"
    writes=$(gh_writes)
    sessions=$(session_count)
    shards=$(shards_planned)
    check "state report review --pr $url exits 0" "$reported" -eq 0
    check "the report's pr is the PR's URL" "$right_pr" = true
    check "the report's headSha is the PR's head $head" "$right_head" = true
    check "the report's verdict is mergeable, changes_needed or dont_merge, or incomplete with its shortfalls" "$known_verdict" = true
    check "a judged report leaves no file uncovered" "$covered" = true
    check "the report's findings are a list" "$listed" = true
    check "the markdown report starts with a ## heading" "${markdown:0:3}" = "## "
    check "gh wrote nothing to GitHub and served every call${writes:+: $writes}" -z "$writes"
    check "the run took at most 3 sessions: $sessions" "$sessions" -le 3
    echo "INFO shards planned, seams included: $shards"
    echo "INFO the report's shortfalls: ${shortfalls:-none}"
    ;;
  engineer)
    self_resumed
    review_finished
    creates=$(calls "pr create")
    readies=$(calls "pr ready")
    hellos=$(hello_branches)
    check "gh pr create called" "$creates" -ge 1
    check "gh pr ready called" "$readies" -ge 1
    check "origin holds a branch whose hello.txt is hello" "$hellos" -ge 1
    ;;
  # Unreachable: the flag loop sets only the kinds above.
  *) exit 2 ;;
esac
if $unhappy; then
  red_green=$(red_then_green)
  check "CI answered red, then green" "$red_green" -eq 1
fi
exit "$failed"
