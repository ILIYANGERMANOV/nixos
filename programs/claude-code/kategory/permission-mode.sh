# shellcheck shell=bash
# Exports the --permission-mode this session starts in as
# CLAUDE_RELAY_PERMISSION_MODE, so claude-relay starts the session that takes
# a run on after a context handover in it too. These are the wrapper's own
# arguments, the ones it passes on to Claude Code. Unset without the flag, so
# an outer session's mode never leaks in. A mode switched inside the session
# is not seen: Claude Code tells no child of it.

export_permission_mode() {
  unset CLAUDE_RELAY_PERMISSION_MODE
  while [ $# -gt 0 ]; do
    case $1 in
      --permission-mode=*) export CLAUDE_RELAY_PERMISSION_MODE="${1#*=}" ;;
      --permission-mode) export CLAUDE_RELAY_PERMISSION_MODE="${2-}" ;;
      *) ;;
    esac
    shift
  done
}

export_permission_mode "$@"
