# shellcheck shell=bash
echo "systemctl $*" >>"$CALLS"
if [ "$1" = --user ]; then
  # The user's manager is found through this directory alone.
  [ "${XDG_RUNTIME_DIR:-}" = "/run/user/$EUID" ] || {
    echo "Failed to connect to bus: No medium found" >&2
    exit 1
  }
  shift
fi
[ "$1" != --no-block ] || shift
mkdir -p "$UNITS"

# Sets matches to the unit files matching glob $1. systemd matches with
# FNM_NOESCAPE, so a `\` in a name like `\x2d` is literal, not an escape as in
# a bash glob.
matching() {
  matches=()
  local unit pattern=${1//\\/\\\\}
  for unit in "$UNITS"/*; do
    [ -e "$unit" ] || continue
    unit=${unit##*/}
    # shellcheck disable=SC2053 # a glob on purpose
    [[ $unit != $pattern ]] || matches+=("$unit")
  done
}

case "$1" in
  start | restart)
    shift
    for unit in "$@"; do
      [ ! -e "$UNITS.states/$unit" ] || [ "$(<"$UNITS.states/$unit")" != failed ] || {
        echo "Job for $unit failed because the control process exited with error code." >&2
        exit 1
      }
      touch "$UNITS/$unit"
    done
    ;;
  stop)
    # stop <pattern>...: no active unit matching a pattern is fine.
    shift
    for pattern in "$@"; do
      matching "$pattern"
      for unit in "${matches[@]}"; do rm -f "$UNITS/$unit"; done
    done
    ;;
  list-units)
    # list-units --plain --no-legend <pattern>...: the active units, one row each.
    shift 3
    for pattern in "$@"; do
      matching "$pattern"
      for unit in "${matches[@]}"; do
        echo "$unit loaded active running Fake unit"
      done
    done
    ;;
  is-active)
    if [ "$2" = --quiet ]; then
      [ "${SSHD_UP:-1}" = 1 ]
      exit
    fi
    # A state written to $UNITS.states/<unit> wins, for those beyond the two.
    if [ -e "$UNITS.states/$2" ]; then
      state=$(<"$UNITS.states/$2")
      echo "$state"
      [ "$state" = active ] || exit 3
    elif [ -e "$UNITS/$2" ]; then echo active; else
      echo inactive
      exit 3
    fi
    ;;
  show)
    # show -p MainPID --value <pattern>...: a unit file holds its MainPID, an
    # empty one has none (0).
    shift 4
    for pattern in "$@"; do
      matching "$pattern"
      for unit in "${matches[@]}"; do
        if [ -s "$UNITS/$unit" ]; then cat "$UNITS/$unit"; else echo 0; fi
      done
    done
    ;;
  *) ;;
esac
