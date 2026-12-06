# claude-wake: the lead's sleeper, an asyncRewake hook on its turn's end
# (claude-wake.sh). `state` is a store path, as the state hooks' is: the
# settings that name this script were built with it.
{
  pkgs,
  lib,
  # The installed kernel command (programs/agents).
  state,
  # How long it sleeps before its check.
  sleepSeconds,
}:

let
  shellCheck = import ../../shell-check { inherit pkgs; };
in
shellCheck.writeShellApplication {
  name = "claude-wake";
  runtimeInputs = [
    pkgs.jq
    pkgs.coreutils
  ];
  text = lib.concatLines [
    (lib.toShellVars {
      state = lib.getExe state;
      sleep_seconds = sleepSeconds;
    })
    (shellCheck.fragment ./claude-wake.sh)
    "main"
  ];
}
