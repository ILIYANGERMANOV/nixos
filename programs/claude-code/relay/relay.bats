#!/usr/bin/env bats
# shellcheck disable=SC2016,SC2312 # a stub's body expands when the stub runs, and a masked failure fails the assertion around it
# claude-relay, assembled as default.nix splices it, with `state`, tmux and
# systemctl as stubs that record their calls. The `state` stub names
# $SUCCESSOR_DIR as the successor's dir, else the dir it runs in, and records
# that dir in $STATE_DIRS. e2e.sh runs it with the real kernel and tmux.

load ../../shell-check/test_helper

setup() {
  export WORK="$BATS_TEST_TMPDIR"
  export HOME="$WORK/home" CALLS="$WORK/calls" STATE_DIRS="$WORK/state-dirs"
  unset SUCCESSOR_DIR
  export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@t GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@t
  unset CLAUDE_CONFIG_DIR CLAUDE_RELAY_PERMISSION_MODE
  mkdir -p "$HOME"
  : >"$CALLS"
  config="$HOME/.claude.json"

  stub state 'echo "state $*" >>"$CALLS"
pwd -P >>"$STATE_DIRS"
[ "$1 $2" != "relay successor" ] || echo "successor dir: ${SUCCESSOR_DIR:-$(pwd -P)}"'
  stub tmux 'echo "tmux $*" >>"$CALLS"'
  stub systemctl 'exit 1'
}

# A predecessor the relay failed to end would hold the suite open.
teardown() {
  [ -z "${predecessor-}" ] || kill -KILL "$predecessor" 2>/dev/null || true
}

# The assembled script, its settings as default.nix's toShellVars writes them.
relay() {
  {
    echo "claude=(claude) settle_seconds=0 end_seconds=${end_seconds:-1}"
    echo "source '$BATS_TEST_DIRNAME/../../software-factory/trust.sh'"
    echo "source '$BATS_TEST_DIRNAME/relay.sh'"
    echo 'main "$@"'
  } >"$WORK/claude-relay"
  timeout 30 bash -euo pipefail "$WORK/claude-relay" "$@"
}

# A repository at $WORK/repo, and its worktree at $WORK/worktree.
repo_with_worktree() {
  git init -q "$WORK/repo"
  git -C "$WORK/repo" commit -q --allow-empty -m init
  git -C "$WORK/repo" worktree add -q "$WORK/worktree"
}

trust_dir() {
  jq -n --arg dir "$1" '{oauthAccount: {id: 1}, projects: {($dir): {hasTrustDialogAccepted: true}}}' >"$config"
}

@test "trusts a worktree whose repository's main checkout is trusted, then asks the kernel and starts the successor" {
  repo_with_worktree
  trust_dir "$WORK/repo"
  cd "$WORK/worktree"

  CLAUDE_PID=$$ relay run1 3 "/engineer resume run1"

  local work name
  work=$(pwd -P)
  # The session's name, its middle dot as bytes.
  name="worktree "$'\xc2\xb7'" restart 3"
  jq -e --arg dir "$work" '.projects[$dir].hasTrustDialogAccepted and .remoteDialogSeen and .hasSeenAutoModeOutsideReadPrompt and .oauthAccount.id == 1' \
    "$config" >/dev/null || fail "the worktree was not trusted, or the user's keys were lost"
  grep -qxF "state relay successor --session-name $name --tmux-session claude-relay-run1-3 --platform linux" "$CALLS" ||
    fail "the kernel was not asked: $(cat "$CALLS")"
  grep -qx "tmux -L claude-relay-run1-3 new-session -d -s claude-relay-run1-3 -c $work -x 200 -y 50 claude --remote-control $name /engineer resume run1" "$CALLS" ||
    fail "the successor did not start: $(cat "$CALLS")"
}

@test "an already-trusted worktree still gets the global answers before the successor starts" {
  repo_with_worktree
  trust_dir "$WORK/worktree"
  cd "$WORK/worktree"

  CLAUDE_PID=$$ relay run1 2 "/engineer resume run1"

  jq -e '.remoteDialogSeen and .hasSeenAutoModeOutsideReadPrompt and .oauthAccount.id == 1' "$config" >/dev/null ||
    fail "the global answers were not recorded, or the user's keys were lost: $(cat "$config")"
  grep -q '^tmux -L claude-relay-run1-2 new-session ' "$CALLS" ||
    fail "the successor did not start: $(cat "$CALLS")"
}

@test "starts the successor in the dir the kernel names, and asks and ends in the run's worktree" {
  repo_with_worktree
  trust_dir "$WORK/repo"
  cd "$WORK/worktree"

  SUCCESSOR_DIR="$WORK/repo" CLAUDE_PID=$$ relay run1 1 "/engineer resume run1"

  local work
  work=$(pwd -P)
  grep -q "^tmux -L claude-relay-run1-1 new-session .* -c $WORK/repo " "$CALLS" ||
    fail "the successor did not start in the origin: $(cat "$CALLS")"
  grep -q "^tmux -L claude-relay-run1-1 run-shell -b -c $work " "$CALLS" ||
    fail "the predecessor's end does not run in the run's worktree: $(cat "$CALLS")"
  [ "$(sort -u "$STATE_DIRS")" = "$work" ] || fail "a state call ran outside the run's worktree: $(cat "$STATE_DIRS")"
}

@test "starts the successor in the run's worktree when the kernel names it, as for a gone origin" {
  repo_with_worktree
  trust_dir "$WORK/repo"
  cd "$WORK/worktree"

  SUCCESSOR_DIR="$WORK/worktree" CLAUDE_PID=$$ relay run1 1 "/engineer resume run1"

  grep -q "^tmux -L claude-relay-run1-1 new-session .* -c $WORK/worktree " "$CALLS" ||
    fail "the successor did not start in the run's worktree: $(cat "$CALLS")"
}

@test "starts nothing when the kernel names no successor dir" {
  repo_with_worktree
  trust_dir "$WORK/repo"
  stub state 'echo "state $*" >>"$CALLS"'
  cd "$WORK/worktree"

  CLAUDE_PID=$$ run relay run1 1 "/engineer resume run1"

  [ "$status" -ne 0 ] || fail "exit $status: $output"
  ! grep -q '^tmux' "$CALLS" || fail "a successor started: $(cat "$CALLS")"
}

@test "refuses a successor dir in a repository nobody trusted, and starts nothing" {
  repo_with_worktree
  echo '{}' >"$config"
  cd "$WORK/worktree"

  CLAUDE_PID=$$ run relay run1 1 "/engineer resume run1"

  [ "$status" -eq 2 ] || fail "exit $status: $output"
  [[ "$output" == *"is not trusted"*"/engineer resume run1"* ]] || fail "no way on: $output"
  [[ "$output" == *"fix: start Claude Code once in $WORK/repo and trust it"* ]] || fail "the fix does not name the main checkout: $output"
  ! grep -q '^tmux' "$CALLS" || fail "a successor started: $(cat "$CALLS")"
  [ "$(cat "$config")" = '{}' ] || fail ".claude.json changed"
}

@test "refuses a successor dir outside any repository" {
  echo '{}' >"$config"
  mkdir "$WORK/plain"
  cd "$WORK/plain"

  CLAUDE_PID=$$ run relay run1 1 "/engineer resume run1"

  [ "$status" -eq 2 ] || fail "exit $status: $output"
  [[ "$output" == *"fix: start Claude Code once in $WORK/plain and trust it"* ]] || fail "the fix does not name the dir: $output"
  ! grep -q '^tmux' "$CALLS" || fail "a successor started: $(cat "$CALLS")"
}

@test "trusts a 10x run's own repository at ~/.10x/<run>, then starts the successor" {
  git init -q "$HOME/.10x/run1"
  echo '{}' >"$config"
  cd "$HOME/.10x/run1"

  CLAUDE_PID=$$ relay run1 1 "/10x-engineer resume"

  local work
  work=$(pwd -P)
  jq -e --arg dir "$work" '.projects[$dir].hasTrustDialogAccepted' "$config" >/dev/null ||
    fail "the run dir was not trusted: $(cat "$config")"
  grep -q "^tmux -L claude-relay-run1-1 new-session .* -c $work " "$CALLS" ||
    fail "the successor did not start: $(cat "$CALLS")"
}

@test "refuses ~/.10x itself, a dir inside a run, and a run that links out of ~/.10x" {
  git init -q "$HOME/.10x/run1"
  mkdir "$HOME/.10x/run1/sub"
  git init -q "$WORK/outside"
  ln -s "$WORK/outside" "$HOME/.10x/linked"
  echo '{}' >"$config"

  local dir
  for dir in "$HOME/.10x" "$HOME/.10x/run1/sub" "$HOME/.10x/linked"; do
    cd "$dir"
    CLAUDE_PID=$$ run relay run1 1 "/10x-engineer resume"
    [ "$status" -eq 2 ] || fail "$dir: exit $status: $output"
  done
  ! grep -q '^tmux' "$CALLS" || fail "a successor started: $(cat "$CALLS")"
  [ "$(cat "$config")" = '{}' ] || fail ".claude.json changed"
}

@test "starts no successor when the kernel refuses the relay" {
  repo_with_worktree
  trust_dir "$WORK/worktree"
  stub state 'echo "state $*" >>"$CALLS"; exit 2'
  cd "$WORK/worktree"

  CLAUDE_PID=$$ run relay run1 51 "/engineer resume run1"

  [ "$status" -eq 2 ] || fail "exit $status: $output"
  ! grep -q '^tmux' "$CALLS" || fail "a successor started: $(cat "$CALLS")"
}

@test "end: a predecessor that exits on SIGINT gets nothing more, and the run's log tells its end" {
  # Job control, so the background predecessor does not ignore SIGINT.
  set -m
  sleep 600 &
  predecessor=$!
  set +m

  run relay end "$predecessor"

  [ "$status" -eq 0 ] || fail "exit $status: $output"
  [[ "$output" == *"SIGINT to $predecessor"* && "$output" != *SIGTERM* ]] || fail "$output"
  ! kill -0 "$predecessor" 2>/dev/null || fail "the predecessor still runs"
  grep -qx 'state relay ended' "$CALLS" || fail "the run's log was not told"
}

@test "end: a predecessor that ignores SIGINT gets SIGTERM and ends" {
  bash -c 'trap "" INT; exec sleep 600' &
  predecessor=$!

  run relay end "$predecessor"

  [ "$status" -eq 0 ] || fail "exit $status: $output"
  [[ "$output" == *"SIGINT to $predecessor"*"SIGTERM to $predecessor"* ]] || fail "$output"
  ! kill -0 "$predecessor" 2>/dev/null || fail "the predecessor still runs"
  grep -qx 'state relay ended' "$CALLS" || fail "the run's log was not told"
}
