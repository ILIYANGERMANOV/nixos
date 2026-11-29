# shellcheck shell=bash
# systemd-run --user for the in-memory systemd of fakes/systemctl.sh: a unit
# of a name already there is refused as systemd refuses it, else the command
# runs in the background from --working-directory with its stderr in the
# truncate: file, and the unit file holds its pid until it ends (--collect).
echo "systemd-run $*" >>"$CALLS"
unit="" dir="$PWD" stderr=/dev/null
while [ "$1" != -- ]; do
  case "$1" in
    --unit=*) unit="${1#--unit=}" ;;
    --working-directory=*) dir="${1#--working-directory=}" ;;
    --property=StandardError=truncate:*) stderr="${1#--property=StandardError=truncate:}" ;;
    *) ;;
  esac
  shift
done
shift
mkdir -p "$UNITS"
if [ -e "$UNITS/$unit" ]; then
  echo "Failed to start transient service unit: Unit $unit was already loaded or has a fragment file." >&2
  exit 1
fi
# Active from here; the pid lands before the command runs, so an ending one
# cannot race it.
: >"$UNITS/$unit"
(
  echo "$BASHPID" >"$UNITS/$unit"
  cd "$dir" || exit
  "$@" 2>"$stderr"
  rm -f "$UNITS/$unit"
) </dev/null >/dev/null 2>&1 &
