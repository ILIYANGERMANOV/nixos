# shellcheck shell=bash
# The driver bound to Claude Code (programs/claude-code/drive): records how it
# was called, then reports Remote Control on, or refused when $DRIVE_REFUSED
# is set, as drive.py does on stderr. On, it becomes the session it hosts:
# a `claude -p --input-format stream-json` in its working directory.
echo "claude-factory-drive $* GH_TOKEN=$GH_TOKEN PWD=$PWD" >>"$CALLS"
if [ -n "${DRIVE_REFUSED:-}" ]; then
  echo "drive: Remote Control refused: not enabled for this account" >&2
  exit 1
fi
echo "drive: on Remote Control: https://claude.ai/code/session_check" >&2
exec bash -c 'sleep 300; true' claude -p --input-format stream-json
