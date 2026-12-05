# shellcheck shell=bash
# `harness-dry-run-relay <run> <restart> <prompt>`: the launcher a dry run's
# AGENT_RELAY names, which `state next` prints after a context handover and the
# lead runs in its worktree. claude-relay cannot run in the world: it needs
# tmux, Remote Control, CLAUDE_PID and a trust write. This one asks the kernel
# for the successor, then leaves starting it to the dry run's driver, which
# runs `state relay ended` in the recorded dir once this session exits, then
# `claude -p "<prompt>"` there. `state` is the harness's, on the lead's PATH.
#
# The record, one file per launch at $HARNESS_DRY_RUN_RELAY_DIR/<run>-<restart>,
# four lines in this order: the run, the restart, the prompt and the worktree
# (`pwd -P`). The kernel's prompt holds no quote and no newline.

if [[ $# -ne 3 ]]; then
  echo "usage: harness-dry-run-relay <run> <restart> <prompt>" >&2
  exit 2
fi
dir=${HARNESS_DRY_RUN_RELAY_DIR:?"harness-dry-run-relay: HARNESS_DRY_RUN_RELAY_DIR is not set"}
run=$1 restart=$2 prompt=$3

# A refusal (exit 2) records nothing: there is no successor to start.
state relay successor --session-name "probe-$run-$restart" --tmux-session none --platform linux

worktree=$(pwd -P)
mkdir -p "$dir"
printf '%s\n' "$run" "$restart" "$prompt" "$worktree" >"$dir/$run-$restart"
echo "harness-dry-run-relay: successor recorded; end this session now"
