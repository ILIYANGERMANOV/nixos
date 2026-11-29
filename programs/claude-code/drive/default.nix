# The driver (drive.py) bound to one Claude Code program: `<name> [--name <n>]
# [<prompt>]` hosts that program's session on Remote Control and clears it in
# place when `state relay` says so (#473). `state` is on its PATH for the relay.
{
  pkgs,
  lib,
  state,
}:
{
  name,
  # The Claude Code program to host, such as claude-kategory's executable.
  claude,
}:

(import ../../shell-check { inherit pkgs; }).writeShellApplication {
  inherit name;
  runtimeInputs = [ state ];
  text = ''exec ${lib.getExe pkgs.python3} ${./drive.py} ${claude} "$@"'';
}
