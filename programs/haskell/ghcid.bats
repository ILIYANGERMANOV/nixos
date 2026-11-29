#!/usr/bin/env bats
# shellcheck disable=SC2016,SC2312 # a stub's body expands when the stub runs, and a masked failure fails the assertion around it
# The session client's verdicts, against hand-written session files, and the
# daemon's launch and reaping with stubs: the daemon itself needs GHC, so
# `nix run .#kernel-quick-typecheck` covers it.

load ../shell-check/test_helper.bash

setup() {
  # shellcheck source=programs/haskell/ghcid.sh
  source "$BATS_TEST_DIRNAME/ghcid.sh"
  name=kernel
  source_dirs=(src)
  cabal_files=(state.cabal)
  cd "$BATS_TEST_TMPDIR" || exit
  mkdir -p src state
  touch state.cabal src/A.hs
  session_paths "$BATS_TEST_TMPDIR/state"
  touch -d '-1 minute' state.cabal src/A.hs
  touch -d '-30 seconds' "$session"
}

@test "a green verdict is one line without its time" {
  echo 'All good (3 modules, at 12:00:01)' >"$outf"
  run report
  [ "$status" -eq 0 ]
  [ "$output" = 'All good (3 modules)' ]
}

@test "a red verdict is GHC's output, capped" {
  max_report_lines=2
  printf 'src/A.hs:1:1: error\nline\nline\nline\n' >"$outf"
  run report
  [ "$status" -eq 1 ]
  [ "${lines[2]}" = "[... 2 more lines, see $outf]" ]
}

@test "a verdict older than a source edit is stale" {
  echo 'All good' >"$outf"
  [ -z "$(stale_inputs)" ]
  touch src/A.hs
  [ "$(stale_inputs)" = src/A.hs ]
}

@test "a cabal edit after the session started is stale" {
  echo 'All good' >"$outf"
  touch state.cabal
  [ "$(stale_inputs)" = state.cabal ]
}

# A live daemon whose verdict settled, a stand-in for one GHCi stopped at a
# failing module: a later source edit is outside what it loaded.
settled_daemon() {
  bash -c 'sleep 1000; :' "ghcid --outputfile $outf" >/dev/null 2>&1 3>&- &
  daemon=$!
  version=1
  echo "$version" >"$stamp"
  respawn_on=()
  settle_seconds=0
  spawn_seconds=0
}

@test "a red verdict that stopped watching still shows GHC's errors" {
  printf 'src/A.hs:1:1: error\n' >"$outf"
  touch -d '-10 seconds' "$outf"
  touch src/B.hs
  settled_daemon
  run typecheck
  kill "$daemon"
  [ "$status" -eq 1 ]
  [ "${lines[0]}" = 'src/A.hs:1:1: error' ]
  [ "${lines[-1]}" = src/B.hs ]
}

@test "a green verdict that stopped watching names what is unchecked" {
  echo 'All good' >"$outf"
  touch -d '-10 seconds' "$outf"
  touch src/B.hs
  settled_daemon
  run typecheck
  kill "$daemon"
  [ "$status" -eq 2 ]
  [ "${lines[-1]}" = src/B.hs ]
}

@test "a filter that runs no example fails" {
  request_id=7
  echo '7 0 0' >"$test_result"
  run report_run Nothing
  [ "$status" -eq 1 ]
  [ "$output" = 'kernel: no test matches "Nothing"' ]
}

@test "a lock whose owner died is taken over" {
  mkdir "$lock"
  echo 999999999 >"$lock/owner"
  acquire_lock
  [ "$(<"$lock/owner")" = "$$" ]
}

# A daemon launch with nix and the watchdog stubbed to record their arguments.
launch_daemon() {
  root=$BATS_TEST_TMPDIR
  stub nix 'printf "%s\n" "$*" >"$BATS_TEST_TMPDIR/nix.args"'
  stub kernel-ghcid-watchdog 'printf "%s\n" "$@" >"$BATS_TEST_TMPDIR/watchdog.args"'
  stub systemd-escape 'echo "escaped$2" | tr / -'
  stub systemd-run 'printf "%s\n" "$*" >"$BATS_TEST_TMPDIR/systemd-run.args"
while [ "$1" != nix ]; do shift; done
exec "$@"'
  start_daemon
  wait_for "$BATS_TEST_TMPDIR/nix.args"
  wait_for "$BATS_TEST_TMPDIR/watchdog.args"
}

# Whether process $1 ends within ten seconds.
ended() {
  local _
  for _ in $(seq 100); do
    alive "$1" || return 0
    sleep 0.1
  done
  return 1
}

# Killed, a process is a zombie until the test's shell reaps it.
alive() { [ -e "/proc/$1" ] && [ "$(cut -d ' ' -f 3 "/proc/$1/stat")" != Z ]; }

@test "on the factory the daemon runs in a capped scope under ghci.slice" {
  stub systemctl '[ "$*" = "--user show -p FragmentPath --value ghci.slice" ] && echo /etc/systemd/user/ghci.slice'
  launch_daemon
  [[ "$(<"$BATS_TEST_TMPDIR/systemd-run.args")" == "--user --scope --collect --quiet --unit=ghcid-escaped${PWD//\//-} --slice=ghci.slice -p MemoryMax=16G -p MemorySwapMax=0 nix develop $root#kernel "* ]]
}

@test "without a ghci.slice unit file the daemon starts as a plain process" {
  stub systemctl 'echo'
  launch_daemon
  [ ! -e "$BATS_TEST_TMPDIR/systemd-run.args" ]
  [[ "$(<"$BATS_TEST_TMPDIR/nix.args")" == "develop $root#kernel "* ]]
}

@test "the watchdog of a package below the root watches the worktree root" {
  stub systemctl 'echo'
  cd src
  launch_daemon
  [ "$(sed -n 2p "$BATS_TEST_TMPDIR/watchdog.args")" = "$root" ]
}

@test "the watchdog stops the daemon once its worktree is removed" {
  local daemon
  bash -c 'sleep 1000; :' "ghcid --outputfile $outf" >/dev/null 2>&1 3>&- &
  daemon=$!
  touch "$lastuse"
  # One watchdog tick, then its loop ends: one that missed the removal returns
  # with the daemon alive. Any other sleep is a real one.
  REAL_SLEEP=$(command -v sleep)
  export REAL_SLEEP
  stub sleep '[ "$1" = 60 ] || exec "$REAL_SLEEP" "$@"
[ ! -e "$BATS_TEST_TMPDIR/slept" ] || exit 1
touch "$BATS_TEST_TMPDIR/slept"'
  run_ghcid_watchdog "$state" "$BATS_TEST_TMPDIR/removed"
  ended "$daemon"
}
