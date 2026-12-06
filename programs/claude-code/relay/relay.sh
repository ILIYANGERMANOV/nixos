# shellcheck shell=bash disable=SC2154 # set by another fragment: the assembled script is checked whole
# claude-relay <run> <restart> <prompt>: starts the session that takes a run on
# after its lead's context handover, then ends the lead's own session. The
# lead runs it as `state next` says, in the run's worktree, from its Bash tool,
# so CLAUDE_PID names the predecessor: the Claude Code process it runs under.
#
#   ask     `state relay successor`: the kernel's go, logged as successor_launched,
#           and the successor's dir, where the run's lead was launched
#   trust   the successor's dir, or fail with the line to resume by hand
#   start   `claude --remote-control <name> <prompt>` there, in a tmux server
#           of its own, under a systemd user scope where there is one
#   end     the predecessor, then `state relay ended` once it is gone
#
# Two dirs: the run's worktree (pwd), where every `state` call finds the run,
# and the successor's dir, which the kernel names.
#
# The successor's tmux socket and session are both claude-relay-<run>-<restart>:
# a second start of the same restart fails on the duplicate session, the
# lock on every platform. A socket of its own also gives it a tmux server
# started from this cleaned environment, not an older session's.

main() {
  case "${1-}" in
    end)
      shift
      end_predecessor "$@"
      ;;
    *) relay "$@" ;;
  esac
}

relay() {
  if [ $# -ne 3 ]; then
    echo "usage: claude-relay <run> <restart> <prompt>" >&2
    exit 2
  fi
  local run=$1 restart=$2 prompt=$3 run_dir successor_dir asked main name tmux_name platform log
  : "${CLAUDE_PID:?claude-relay: run it from the Claude Code session that hands over, which sets CLAUDE_PID}"
  run_dir=$(pwd -P)
  name="${run_dir##*/} · restart $restart"
  tmux_name="claude-relay-$run-$restart"
  platform=$(platform_of)

  # Exit 2 with what and why when the kernel refuses, as it prints them.
  asked=$(state relay successor --session-name "$name" --tmux-session "$tmux_name" --platform "$platform") || exit
  printf '%s\n' "$asked"
  successor_dir=$(sed -n 's/^successor dir: //p' <<<"$asked")
  : "${successor_dir:?claude-relay: state relay successor named no successor dir}"
  main=$(main_checkout "$successor_dir")

  # shellcheck disable=SC2310 # a predicate
  if ! trust_worktree "$successor_dir" "$main"; then
    echo "claude-relay: $successor_dir is not trusted, so a successor would wait on Claude Code's trust dialog" >&2
    echo "fix: start Claude Code once in ${main:-$successor_dir} and trust it, then end this session and resume in a fresh one with: $prompt" >&2
    exit 2
  fi

  start_successor "$successor_dir" "$tmux_name" "$platform" "$name" "$prompt"
  sleep "$settle_seconds"
  if ! tmux -L "$tmux_name" has-session -t "$tmux_name" 2>/dev/null; then
    echo "claude-relay: the successor session $tmux_name exited at once" >&2
    echo "fix: end this session and resume in a fresh one with: $prompt" >&2
    exit 1
  fi
  # Run by the successor's tmux server, as this session's end ends this script.
  log=$(log_file "$tmux_name")
  tmux -L "$tmux_name" run-shell -b -c "$run_dir" \
    "$(printf '%q ' "$0" end "$CLAUDE_PID") >>$(printf '%q' "$log") 2>&1"
  echo "claude-relay: started \"$name\" (tmux -L $tmux_name attach); this session ends now"
}

# main_checkout <dir>: its repository's main checkout; outside a repository
# none, so empty, which is never trusted.
main_checkout() {
  local worktrees
  worktrees=$(git -C "$1" worktree list --porcelain) || worktrees=
  sed -n '1s/^worktree //p' <<<"$worktrees"
}

# trust_worktree <dir> <main checkout, or empty>: Claude Code trusts a folder
# whose own record or a parent's accepted the dialog, its walk up stopping at
# the git root. A 10x worktree lives outside its repository, so it is trusted
# here when the repository's main checkout is: the user approves a repository
# once, never each worktree. A 10x run dir, ~/.10x/<run> as the 10x skill
# creates it (10x-engineer/SKILL.md), is its own repository with a name no
# one knows ahead, so it is trusted as it is: only the harness makes dirs
# there. One level only: deeper dirs are a run's worktrees, the rule above.
# This reads prior state on purpose (Keyed): a repository's approval is the
# user's alone. Each write is read back, and tried once more if Claude Code
# wrote the file over it meanwhile.
trust_worktree() {
  local dir=$1 main=$2 attempt
  local -a write
  # shellcheck disable=SC2310 # predicates
  if trusted "$dir"; then
    write=(remote_dialog_seen)
  elif trusted "$main" || [ "${dir%/*}" -ef "$HOME/.10x" ]; then
    write=(trust "$dir")
  else
    return 1
  fi
  for attempt in 1 2; do
    # shellcheck disable=SC2310 # a failed write is retried, as one written over
    "${write[@]}" && asks_nothing "$dir" && return 0
    echo "claude-relay: trust write $attempt of 2 did not hold" >&2
  done
  return 1
}

# linux-systemd, linux or darwin: where the successor starts, as the run's log records it.
platform_of() {
  local os
  os=$(uname -s)
  os=${os,,}
  if [ "$os" = linux ] && systemctl --user show-environment >/dev/null 2>&1; then
    echo linux-systemd
  else
    echo "$os"
  fi
}

# start_successor <dir> <tmux name> <platform> <session name> <prompt>: the
# successor, detached, in <dir>: only ever the dir the kernel names, as tmux
# -c on a missing dir starts the session in $HOME instead, silently. Under
# systemd its tmux server leaves this session's cgroup, which a Remote Control
# server's stop would otherwise kill. It starts
# in CLAUDE_RELAY_PERMISSION_MODE, the mode its flavor's wrapper saw the first
# session start in, and inherits the variable for the relay after it.
start_successor() {
  local dir=$1 tmux_name=$2 platform=$3 name=$4 prompt=$5
  local -a scope=() cleared=() mode=()
  if [ "$platform" = linux-systemd ]; then
    scope=(systemd-run --user --scope --collect --quiet --unit="$tmux_name" --)
  fi
  if [ -n "${CLAUDE_RELAY_PERMISSION_MODE-}" ]; then
    mode=(--permission-mode "$CLAUDE_RELAY_PERMISSION_MODE")
  fi
  session_env
  # Nobody sits at the tmux terminal: without this a question's push is held
  # for the 60 s after any input.
  env "${cleared[@]}" CLAUDE_CODE_DISABLE_NOTIFICATION_PRESENCE_CHECK=1 \
    "${scope[@]}" tmux -L "$tmux_name" new-session -d -s "$tmux_name" -c "$dir" -x 200 -y 50 \
    "${claude[@]}" "${mode[@]}" --append-system-prompt "$relayed_note" --remote-control "$name" "$prompt"
}

# What a relayed successor must know of itself. Remote Control's bridge alone
# gives a session the claude-code-remote tools, and it starts no session on a
# first prompt, so the relay starts a local one. A system prompt, not the
# prompt: that holds the kernel's command, which takes it as arguments.
relayed_note="This session was started by the relay, not by Remote Control's bridge. \
It has no add_repo, subscribe_pr_activity or other claude-code-remote tools. \
Wait on CI with gh pr checks <n> --watch in the background."

# Sets the caller's `cleared` to the `env -u` arguments for what names the
# predecessor's session: Claude Code
# sets these for every child, and with CLAUDE_CODE_CHILD_SESSION set the
# successor writes no transcript. Every CLAUDE_CODE_* goes, so a session
# variable a later version adds goes too, but CLAUDE_CODE_RETRY_WATCHDOG: the
# factory's sessions wait out rate and usage limits. PATH, GH_TOKEN,
# CLAUDE_CONFIG_DIR, AGENT_RELAY and CLAUDE_RELAY_PERMISSION_MODE carry over.
# Auth and provider variables go too, and nothing is lost by it: the successor
# runs --remote-control, which needs the claude.ai login (Claude Code 2.1.332
# refuses an inference-only CLAUDE_CODE_OAUTH_TOKEN for it), so a Bedrock or
# Vertex install starts no Remote Control successor either way.
session_env() {
  local var
  for var in "${!CLAUDE_CODE_@}"; do
    [ "$var" = CLAUDE_CODE_RETRY_WATCHDOG ] || cleared+=(-u "$var")
  done
  for var in CLAUDECODE CLAUDE_PID CLAUDE_EFFORT SESSION_INGRESS_URL STATE_SESSION; do
    cleared+=(-u "$var")
  done
}

# end_predecessor <pid>: ends the predecessor so Remote Control archives it and
# the phone's list drops it. SIGINT: Claude Code exits 0 on it, in a terminal
# and as a Remote Control server's child, whose server archives it only on
# exit 0. SIGTERM, which archives a terminal session but leaves a server's
# child listed, only if SIGINT did not end it. Never SIGKILL: nothing is
# archived then.
end_predecessor() {
  local pid=$1 signal now
  for signal in INT TERM; do
    now=$(date -u +%FT%TZ)
    echo "$now claude-relay: SIG$signal to $pid"
    kill "-$signal" "$pid" 2>/dev/null || true
    # shellcheck disable=SC2310 # a predicate
    if gone "$pid"; then
      state relay ended
      return
    fi
  done
  echo "claude-relay: $pid still runs" >&2
  return 1
}

# gone <pid>: whether <pid> exits within end_seconds.
gone() {
  local waited=0
  while kill -0 "$1" 2>/dev/null; do
    [ "$waited" -lt "$end_seconds" ] || return 1
    sleep 1
    waited=$((waited + 1))
  done
}

log_file() {
  local dir="${XDG_STATE_HOME:-$HOME/.local/state}/claude-relay"
  mkdir -p "$dir"
  printf '%s\n' "$dir/$1.log"
}
