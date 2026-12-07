#!/usr/bin/env bats
# shellcheck disable=SC2016,SC2312 # a stub's body expands when the stub runs, and a masked failure fails the assertion around it
# pr-ci-wait, assembled as default.nix splices it, over stubs: `gh` answers
# the watch from $WATCHES (one exit per try, the last repeating; "none" is
# gh's "no checks reported"), the PR from $PR_STATE and the buckets from
# $BUCKETS. `timeout` runs its command, or exits 124 when $TIMES_OUT is 1.
# `sleep` only records its call.

load ../../shell-check/test_helper

url=https://github.com/o/r/pull/7

setup() {
  export CALLS="$BATS_TEST_TMPDIR/calls" TRIES="$BATS_TEST_TMPDIR/tries"
  export WATCHES=0 PR_STATE="OPEN MERGEABLE" BUCKETS='["pass"]' TIMES_OUT=0
  : >"$CALLS"
  echo 0 >"$TRIES"

  stub gh '
echo "gh $*" >>"$CALLS"
case "$1 $2 $4" in
  "pr checks --watch")
    try=$(($(cat "$TRIES") + 1))
    echo "$try" >"$TRIES"
    read -ra watches <<<"$WATCHES"
    answer=${watches[try - 1]:-${watches[-1]}}
    echo "ci  pending  table"
    case "$answer" in
      none) echo "no checks reported on the '"'"'b'"'"' branch" >&2; exit 1 ;;
      *) exit "$answer" ;;
    esac ;;
  "pr checks --json")
    jq -c "map({bucket: .})" <<<"$BUCKETS" | jq -r "$7" ;;
  "pr view --json")
    [ "$PR_STATE" != error ] || { echo "HTTP 502" >&2; exit 1; }
    read -r state mergeable <<<"$PR_STATE"
    jq -n -c --arg s "$state" --arg m "$mergeable" "{state: \$s, mergeable: \$m}" | jq -r "$7" ;;
  *) echo "unexpected gh $*" >&2; exit 99 ;;
esac'
  stub timeout '
echo "timeout $1" >>"$CALLS"
[ "$TIMES_OUT" = 0 ] || exit 124
shift
exec "$@"'
  stub sleep 'echo "sleep $*" >>"$CALLS"'
}

# The assembled script, run on $url.
wait_ci() {
  {
    echo "source '$BATS_TEST_DIRNAME/pr-ci-wait.sh'"
    echo 'main "$@"'
  } >"$BATS_TEST_TMPDIR/pr-ci-wait"
  run --separate-stderr bash -euo pipefail "$BATS_TEST_TMPDIR/pr-ci-wait" "$url"
}

@test "a green watch on an open PR ends green, exit 0, the ci: line alone on stdout" {
  wait_ci

  [ "$status" -eq 0 ]
  [ "$output" = "ci: green $url" ]
  [[ $stderr == *"ci  pending  table"* ]]
  [ "$(head -2 "$CALLS")" = "timeout 60m
gh pr checks $url --watch --interval 30" ]
}

@test "a failed check ends red, exit 1" {
  WATCHES=1 wait_ci

  [ "$status" -eq 1 ]
  [ "$output" = "ci: red $url" ]
}

# gh's `fail` bucket holds TIMED_OUT, so the watch exits 1 as on a failure.
@test "a timed-out check run, gh's watch exit 1, ends red and reads no buckets" {
  WATCHES=1 BUCKETS='["fail"]' wait_ci

  [ "$output" = "ci: red $url" ]
  ! grep -q -- '--json bucket' "$CALLS" || fail "read the buckets after a red watch"
}

@test "a cancelled check after a green watch ends red, never green" {
  BUCKETS='["pass", "cancel"]' wait_ci

  [ "$status" -eq 1 ]
  [ "$output" = "ci: red $url" ]
}

@test "every check skipped after a green watch ends no-checks" {
  BUCKETS='["skipping", "skipping"]' wait_ci

  [ "$status" -eq 1 ]
  [ "$output" = "ci: no-checks $url" ]
}

@test "some checks skipped beside a pass ends green" {
  BUCKETS='["skipping", "pass"]' wait_ci

  [ "$status" -eq 0 ]
  [ "$output" = "ci: green $url" ]
}

@test "no checks at first, then a green watch, ends green after one 20 s retry" {
  WATCHES="none 0" wait_ci

  [ "$status" -eq 0 ]
  [ "$output" = "ci: green $url" ]
  [ "$(grep -c -- '--watch' "$CALLS")" -eq 2 ]
  [ "$(grep '^sleep' "$CALLS")" = "sleep 20" ]
}

@test "still no checks after 3 tries ends no-checks" {
  WATCHES=none wait_ci

  [ "$status" -eq 1 ]
  [ "$output" = "ci: no-checks $url" ]
  [ "$(grep -c -- '--watch' "$CALLS")" -eq 3 ]
  [ "$(grep -c '^sleep 20$' "$CALLS")" -eq 2 ]
}

@test "a watch past 60 minutes ends timeout" {
  TIMES_OUT=1 wait_ci

  [ "$status" -eq 1 ]
  [ "$output" = "ci: timeout $url" ]
}

@test "a merged PR ends merged, whatever the watch said" {
  WATCHES=1 PR_STATE="MERGED UNKNOWN" wait_ci

  [ "$status" -eq 1 ]
  [ "$output" = "ci: merged $url" ]
}

@test "a closed PR ends closed, whatever the watch said" {
  PR_STATE="CLOSED MERGEABLE" wait_ci

  [ "$status" -eq 1 ]
  [ "$output" = "ci: closed $url" ]
}

# No CI runs on a conflicting PR, so gh reports no checks on every try.
@test "a conflicting PR ends conflicting" {
  WATCHES=none PR_STATE="OPEN CONFLICTING" wait_ci

  [ "$status" -eq 1 ]
  [ "$output" = "ci: conflicting $url" ]
}

@test "a mergeable still UNKNOWN counts as not conflicting: the watch decides" {
  PR_STATE="OPEN UNKNOWN" wait_ci

  [ "$status" -eq 0 ]
  [ "$output" = "ci: green $url" ]
}

@test "a gh exit the watch cannot read as an outcome fails with it and no ci: line" {
  WATCHES=4 wait_ci

  [ "$status" -eq 4 ]
  [ -z "$output" ]
  ! grep -q 'pr view' "$CALLS" || fail "read the PR after a failed watch"
}

@test "a failed PR read fails with gh's error and no ci: line" {
  PR_STATE=error wait_ci

  [ "$status" -eq 1 ]
  [ -z "$output" ]
  [[ $stderr == *"HTTP 502"* ]]
}
