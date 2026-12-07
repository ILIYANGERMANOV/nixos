# shellcheck shell=bash
# `harness-dry-run-relay <run> <restart> <prompt>`: the launcher a dry run's
# AGENT_RELAY names, which `state next` prints after a context handover and the
# lead runs in its worktree. claude-relay cannot run in the world: it needs
# tmux, Remote Control, CLAUDE_PID and a trust write. This one asks the kernel
# for the successor, then leaves starting it to the dry run's driver, which
# runs `state relay ended` in the run's worktree once this session exits, then
# `claude -p "<prompt>"` in the successor's dir, as claude-relay does. `state`
# is the harness's, on the lead's PATH.
#
# The record, one file per launch at $HARNESS_DRY_RUN_RELAY_DIR/<run>-<restart>,
# five lines in this order: the run, the restart, the prompt, the run's
# worktree (`pwd -P`) and the successor's dir, as the kernel's `successor dir:`
# line names it. The kernel's prompt holds no quote and no newline.

if [[ $# -ne 3 ]]; then
  echo "usage: harness-dry-run-relay <run> <restart> <prompt>" >&2
  exit 2
fi
dir=${HARNESS_DRY_RUN_RELAY_DIR:?"harness-dry-run-relay: HARNESS_DRY_RUN_RELAY_DIR is not set"}
run=$1 restart=$2 prompt=$3

# A refusal (exit 2) records nothing: there is no successor to start.
asked=$(state relay successor --session-name "probe-$run-$restart" --tmux-session none --platform linux)
printf '%s\n' "$asked"
successor_dir=$(sed -n 's/^successor dir: //p' <<<"$asked")
: "${successor_dir:?harness-dry-run-relay: state relay successor named no successor dir}"

worktree=$(pwd -P)
mkdir -p "$dir"
printf '%s\n' "$run" "$restart" "$prompt" "$worktree" "$successor_dir" >"$dir/$run-$restart"
echo "harness-dry-run-relay: successor recorded; end this session now"
