# shellcheck shell=bash disable=SC2154 # $out comes from the derivation
# programs/agents/conftest.py points bash_commands.py at $SHFMT, as a guard's build does.
cd "$PYTHON_SOURCE" || exit 1
HOME=$TMPDIR HYPOTHESIS_STORAGE_DIRECTORY=$TMPDIR/hypothesis PYTHONDONTWRITEBYTECODE=1 pytest
touch "$out"
