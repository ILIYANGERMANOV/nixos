# shellcheck shell=bash disable=SC2154 # check.nix sets $work
# systemd-run --user [--collect] [--unit=<name>] [--property=ExecStopPost=<command>] <command>...
# Runs the job to its end, where the real one returns once it started.
echo "systemd-run $*" >>"$CALLS"

refuse() {
  echo "$1" >&2
  exit 1
}

unit="run-$$.service" stop_post=()
while [[ ${1:-} == -* ]]; do
  case "$1" in
    # The user's manager is found through this directory alone.
    --user) [ "${XDG_RUNTIME_DIR:-}" = "/run/user/$EUID" ] || refuse "Failed to connect to bus: No medium found" ;;
    --collect) ;;
    --unit=*) unit="${1#--unit=}" unit="${unit%.service}.service" ;;
    --property=ExecStopPost=/*) read -ra stop_post <<<"${1#--property=ExecStopPost=}" ;;
    *) refuse "fake systemd-run: unsupported option $1" ;;
  esac
  shift
done
command -v "${1:-}" >/dev/null || refuse "Failed to find executable ${1:-}"
[ ! -e "$UNITS/$unit" ] || refuse "Failed to start transient service unit: Unit $unit was already loaded or has a fragment file."

# A unit gets the user manager's environment, not its caller's. What it prints
# goes to $work/journal.
in_unit() {
  env -i --chdir="$HOME" HOME="$HOME" PATH="$PATH" XDG_RUNTIME_DIR="$XDG_RUNTIME_DIR" \
    CALLS="$CALLS" UNITS="$UNITS" GH="$GH" work="$work" \
    "$@" </dev/null >>"$work/journal" 2>&1
}

mkdir -p "$UNITS"
touch "$UNITS/$unit"
in_unit "$@"
[ "${#stop_post[@]}" -eq 0 ] || in_unit "${stop_post[@]}"
rm -f "$UNITS/$unit"
