# shellcheck shell=bash disable=SC2154 # set by another fragment: the assembled script is checked whole
# Writes the settings, skills and instructions every session shares: the wrapper
# rewrites them on each run, and --version ends it there. Concurrent writers
# would race, so it takes the factory's lock, and leaves it held on fd 9 for a
# caller with more to write.
write_shared_setup() {
  mkdir -p "$HOME/.claude"
  exec 9>"$HOME/.claude/.factory.lock"
  flock --wait "$lock_seconds" 9 || {
    echo "${0##*/}: the factory lock stayed held for ${lock_seconds}s, so nothing was written" >&2
    exit 1
  }
  "$claude_bin" --version >/dev/null
}
