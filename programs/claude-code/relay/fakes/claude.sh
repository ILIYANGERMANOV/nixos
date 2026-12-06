# shellcheck shell=bash
# A fake Claude Code for the relay's e2e.sh: it records how the successor
# started, beside the e2e's worktree, and runs on like a session.
out=$PWD/../successor
mkdir -p "$out"
pwd -P >"$out/cwd"
echo "$*" >"$out/args"
env >"$out/env"
exec sleep 600
