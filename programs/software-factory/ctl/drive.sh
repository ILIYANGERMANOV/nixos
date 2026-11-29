# shellcheck shell=bash disable=SC2154,SC2312 # other fragments and the preamble's pipefail: the assembled script is checked whole
# Moving a run into a driven session (#473): Claude Code hosted by the driver
# (programs/claude-code/drive), which clears its context in place as the
# kernel says. One user unit per run, named after it, so a second call finds
# the first driver instead of starting another.

readonly drive_wait_tenths=600 # how long the driver gets to reach Remote Control
drive_log_dir="${state_file%/*}/drive"

# drive <run> --name <n>: starts the run's driver in this worktree, waits until
# its session is on Remote Control, then ends the session that called it.
cmd_drive() {
  local run="" name="" dir unit log prompt refused caller
  while [ "$#" -gt 0 ]; do
    case "$1" in
      --name)
        [ "$#" -ge 2 ] || drive_usage
        name="$2"
        shift 2
        ;;
      *)
        [ -z "$run" ] || drive_usage
        run="$1"
        shift
        ;;
    esac
  done
  [ -n "$run" ] && [ -n "$name" ] || drive_usage
  dir=$(git rev-parse --show-toplevel 2>/dev/null) || die "not in a git worktree: run drive in the run's worktree"
  unit="claude-drive-$(systemd-escape -- "$run").service"
  log="$drive_log_dir/$unit.log"
  prompt=$(resume_prompt "$run")
  mkdir -p "$drive_log_dir"

  # The unit's name is the lock: systemd refuses a second unit of one name, and
  # --collect frees the name once a driver ends, however it ends.
  if ! refused=$(systemd-run --user --collect --quiet --unit="$unit" \
    --working-directory="$dir" --property=StandardError="truncate:$log" \
    "${drive_unit_args[@]}" -- "$drive_launcher" "$dir" "$name" "$prompt" 2>&1); then
    # shellcheck disable=SC2310 # a predicate
    unit_active "$unit" || die "systemd-run: $refused"
    echo "Run $run is already driven ($unit)."
    return 0
  fi

  await_remote_control "$unit" "$log"
  echo "Run $run is driven ($unit), named \"$name\" on Remote Control. Log: $log"
  caller=$(calling_session)
  if [ -n "$caller" ]; then
    echo "Ending the calling session $caller: the driven session takes the run over."
    kill -TERM "$caller"
  fi
}

drive_usage() { die "usage: drive <run> --name <name>"; }

# The driven session's first message, the one each later generation gets too:
# State.Protocol.Relay's clearPrompt in the kernel, word for word.
resume_prompt() { echo "Resume run $1: run \`state resume\`, then \`state next\`."; }

unit_active() { systemctl --user is-active "$1" >/dev/null; }

# Waits for the driver's "on Remote Control" line. A driver that ends first was
# refused; one still trying after the wait is left running, and nothing ends.
await_remote_control() {
  local unit="$1" log="$2" _
  for _ in $(seq "$drive_wait_tenths"); do
    grep -q '^drive: on Remote Control: ' "$log" 2>/dev/null && return 0
    # shellcheck disable=SC2310 # a predicate
    unit_active "$unit" || die "the driver ended before Remote Control: $(cat "$log" 2>/dev/null || true)"
    sleep 0.1
  done
  die "the driver is not on Remote Control yet; it keeps trying, and this session goes on. Log: $log"
}

# The Remote Control session this command runs under, if any: the nearest
# ancestor with --sdk-url in its command line. A driven session has none, so a
# driver calling drive for another run never ends itself.
calling_session() {
  local pid="$PPID" stat
  while [ "$pid" -gt 1 ]; do
    if grep -qaF -- "$rc_session_flag" "/proc/$pid/cmdline" 2>/dev/null; then
      echo "$pid"
      return 0
    fi
    stat=$(cat "/proc/$pid/stat" 2>/dev/null) || return 0
    # The fields after the last ")": state, then the parent's pid.
    stat="${stat##*) }"
    stat="${stat#* }"
    pid="${stat%% *}"
  done
}
