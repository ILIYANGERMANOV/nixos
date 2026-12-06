# shellcheck shell=bash
# claude-relay end to end, with the real kernel and tmux: a run handed over in
# a worktree outside its repository, a predecessor that exits 0 on SIGINT as
# Claude Code does, and a fake Claude Code as the successor. Called with the
# relay to test; `state`, `state-hook`, git, tmux and jq on PATH.
set -euo pipefail
relay=$1

export HOME=$PWD/home XDG_STATE_HOME=$PWD/state CLAUDE_CONFIG_DIR=$PWD/config TMUX_TMPDIR=$PWD/tmux
export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@t GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@t
mkdir -p "$HOME" "$XDG_STATE_HOME" "$CLAUDE_CONFIG_DIR" "$TMUX_TMPDIR"
fail() {
  echo "relay e2e: $*" >&2
  exit 1
}

# Given: a repository the user trusted once, and a run in a worktree outside
# it, which its lead, launched in the repository, started there.
git init -q repo
git -C repo commit -q --allow-empty -m init
git -C repo worktree add -q ../worktree
main=$(cd repo && pwd -P)
work=$(cd worktree && pwd -P)
jq -n --arg main "$main" '{projects: {($main): {hasTrustDialogAccepted: true}}}' >"$CLAUDE_CONFIG_DIR/.claude.json"
cd "$work"
printed=$(state init --notes "$PWD/../notes")
run=$(sed -n 's/^run \([^ ]*\).*/\1/p' <<<"$printed" | head -1)
[ -n "$run" ] || fail "state init named no run"
jq -n --arg main "$main" --arg work "$work" --arg printed "$printed" --arg transcript "$PWD/../s1.jsonl" \
  '{session: "s1", cwd: $main, agent: null, harness: "claude-code", transcript_path: $transcript,
    launch_dir: $main, event: "afterTool", tool: "shell", call: null,
    input: {command: "cd \($work) && state init", description: "start the run"},
    output: {stdout: "\($printed)\n", stderr: "", interrupted: false}, context: null}' |
  (cd "$main" && state-hook bind) >/dev/null
state record instructed goal "build it" >/dev/null
state handover --reason user --summary "where it stands" --next "go on" >/dev/null

# Given: the predecessor, ended by SIGINT with exit 0, started in plan mode,
# and session variables that must not reach the successor.
# Job control, so the background predecessor does not ignore SIGINT.
set -m
(
  trap 'kill "$sleeper"; exit 0' INT
  sleep 600 &
  sleeper=$!
  wait "$sleeper"
) &
predecessor=$!
set +m
export CLAUDE_CODE_CHILD_SESSION=1 CLAUDECODE=1 STATE_SESSION=s1 CLAUDE_CODE_RETRY_WATCHDOG=1
export CLAUDE_RELAY_PERMISSION_MODE=plan

# When: the lead runs the launcher as `state next` names it.
out=$(CLAUDE_PID=$predecessor "$relay" "$run" 1 "/engineer resume $run")
echo "$out"

# Then: the successor started in the repository, where the lead was
# launched, with the prompt, the note that it lacks the bridge's tools, the
# predecessor's permission mode, a clean session environment and the
# watchdog; the repository is trusted; the predecessor ended and the run's
# log, in the worktree, tells both. The session's name holds a middle dot, written as bytes, as
# the linter cannot print it.
dot=$'\xc2\xb7'
for _ in $(seq 1 30); do
  state show | grep -q 'predecessor ended' && break
  sleep 1
done
state show | grep -q "successor launched: restart 1, session worktree $dot restart 1, tmux claude-relay-$run-1, linux" ||
  fail "no successor_launched in the run's log"
state show | grep -q 'predecessor ended' || fail "no predecessor_ended in the run's log"
! kill -0 "$predecessor" 2>/dev/null || fail "the predecessor still runs"
started=$PWD/../successor
cwd=$(<"$started/cwd")
args=$(<"$started/args")
[ "$cwd" = "$main" ] || fail "the successor started in $cwd"
[[ $args == "--permission-mode plan --append-system-prompt This session was started by the relay"*"claude-code-remote"*" --remote-control worktree $dot restart 1 /engineer resume $run" ]] ||
  fail "the successor got: $args"
! grep -qE '^(CLAUDE_CODE_CHILD_SESSION|CLAUDECODE|STATE_SESSION|CLAUDE_PID)=' "$started/env" ||
  fail "a session variable reached the successor"
grep -qx 'CLAUDE_CODE_RETRY_WATCHDOG=1' "$started/env" || fail "the watchdog did not carry over"
grep -qx 'CLAUDE_RELAY_PERMISSION_MODE=plan' "$started/env" || fail "the next relay would lose the permission mode"
grep -qx 'CLAUDE_CODE_DISABLE_NOTIFICATION_PRESENCE_CHECK=1' "$started/env" || fail "pushes stay held"
jq -e --arg main "$main" '.projects[$main].hasTrustDialogAccepted and .remoteDialogSeen' \
  "$CLAUDE_CONFIG_DIR/.claude.json" >/dev/null || fail "the repository is not trusted"

# And: the same restart again is refused, and nothing more starts.
if CLAUDE_PID=$predecessor "$relay" "$run" 1 "/engineer resume $run"; then
  fail "a second relay of one handover started"
fi
tmux -L "claude-relay-$run-1" kill-server
