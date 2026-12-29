# shellcheck shell=bash disable=SC2312 # other fragments and the preamble's pipefail: the assembled script is checked whole
# What concerns every Remote Control server at once.

# restart-all: restarts every server, which ends their sessions without asking.
# The caller may be a session of one of them, so the restart runs as a unit of
# its own, and what it does is said before it starts.
cmd_restart_all() {
  local command words units
  command=$(restart_servers_command)
  read -ra words <<<"$command"
  units=$(server_units)
  echo "Restarting every server. All their sessions end now:"
  echo "$units"
  systemd-run --user --collect "${words[@]}"
}

# The command that restarts every server, as one line whose words hold no space.
# Its path is absolute, as systemd wants it in an ExecStopPost=. It restarts
# rather than starts, so a server that is already up is replaced too.
restart_servers_command() {
  local systemctl units
  systemctl=$(command -v systemctl)
  units=$(server_units | paste -sd ' ')
  echo "$systemctl --user restart $units"
}
