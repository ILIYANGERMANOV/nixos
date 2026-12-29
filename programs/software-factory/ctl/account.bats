#!/usr/bin/env bats
# shellcheck disable=SC2154,SC2312 # test_helper and check.nix set the variables, and a masked failure fails the assertion around it

load ../test_helper

# Repositories one and two are on, and off was turned off.
given_two_repos_on_and_one_off() {
  local name
  for name in one two off; do
    clone_repo "$name"
    factory-ctl start "$name"
  done
  factory-ctl stop off
  : >"$CALLS"
}

all_servers="claude-rc-admin.service claude-rc-chief.service claude-rc@one.service claude-rc@two.service"

@test "restart-all: restarts admin, chief and every enabled repository, and starts no disabled one" {
  given_two_repos_on_and_one_off

  factory-ctl restart-all

  called "systemctl --user restart $all_servers"
  ! active off || fail "a disabled repository was started"
}

@test "restart-all: hands the restart to a unit of its own, so it outlives the server that asked" {
  given_two_repos_on_and_one_off

  factory-ctl restart-all

  # The one systemctl call is the unit's.
  [ "$(<"$CALLS")" = "systemd-run --user --collect $(command -v systemctl) --user restart $all_servers
systemctl --user restart $all_servers" ] || fail_showing "$CALLS" "restart-all did not leave the restart to systemd-run"
}

@test "restart-all: says which servers restart and that their sessions end" {
  given_two_repos_on_and_one_off

  run -0 factory-ctl restart-all

  [ "$output" = "Restarting every server. All their sessions end now:
$(tr ' ' '\n' <<<"$all_servers")" ] || fail "unexpected output: $output"
}

@test "restart-all: works over plain SSH, where XDG_RUNTIME_DIR is unset" {
  unset XDG_RUNTIME_DIR

  factory-ctl restart-all

  called "systemctl --user restart claude-rc-admin.service claude-rc-chief.service"
}
