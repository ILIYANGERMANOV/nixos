# shellcheck shell=bash
# `harness-dry-run-verify [--unhappy] <run-dir>`: the pass checks over a dry
# run's dir, as harness-dry-run.sh lays it out: the kernel store under state/,
# the fake gh's calls.log and checks.log under gh/ and the bare origin.git.
# Prints PASS or FAIL per check and exits 1 on any FAIL. The run checked is the
# root run, the one with no parent: the store also holds its child review runs.
# `state` is the caller's: the kernel of the harness under test, which wrote
# the store.

usage() {
  echo "usage: harness-dry-run-verify [--unhappy] <run-dir>" >&2
  exit 2
}

unhappy=false
case "$#:${1-}" in
  1:-*) usage ;;
  1:*) ;;
  2:--unhappy)
    unhappy=true
    shift
    ;;
  *) usage ;;
esac
dir=$1
[[ -d $dir ]] || usage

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
handovers=$(root_count handovers "reason = 'context'")
launched=$(root_count events "type = 'successor_launched'")
ended=$(root_count events "type = 'predecessor_ended'")
creates=$(calls "pr create")
readies=$(calls "pr ready")
hellos=$(hello_branches)
red_green=$(red_then_green)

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
check "a context handover" "$handovers" -ge 1
check "successor_launched logged" "$launched" -ge 1
check "predecessor_ended logged" "$ended" -ge 1
check "gh pr create called" "$creates" -ge 1
check "gh pr ready called" "$readies" -ge 1
check "origin holds a branch whose hello.txt is hello" "$hellos" -ge 1
if $unhappy; then
  check "CI answered red, then green" "$red_green" -eq 1
fi
exit "$failed"
