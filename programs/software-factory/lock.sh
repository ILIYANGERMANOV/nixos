# shellcheck shell=bash disable=SC2154 # set by another fragment: the assembled script is checked whole
# write_shared_setup <claude wrapper>: writes the settings, skills and
# instructions every session shares: the wrapper rewrites them on each run, and
# --version ends it there. Concurrent writers would race, so it takes the
# factory's lock, and leaves it held for a caller with more to write.
write_shared_setup() {
  take_factory_lock
  "$1" --version >/dev/null
}

# Leaves the lock held on fd 9, until that is closed or the process ends.
take_factory_lock() {
  mkdir -p "$HOME/.claude"
  exec 9>"$HOME/.claude/.factory.lock"
  flock --wait "$lock_seconds" 9 || {
    echo "${0##*/}: the factory lock stayed held for ${lock_seconds}s, so nothing was written" >&2
    exit 1
  }
}
