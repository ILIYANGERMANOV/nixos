# claude-relay: starts the session that takes a run on after its lead's
# context handover, then ends the lead's (relay.sh). A Claude Code session
# finds it by name through AGENT_RELAY, which `state next` reads: never a
# store path, so a session started before a deploy runs today's, and a probe
# can name its own.
{
  pkgs,
  lib,
  # The successor's command line before `--remote-control`: Claude Code and
  # the flags its flavor starts with. The environment carries the rest.
  claude,
  # programs/software-factory's trust.sh, as a fragment.
  trustFragment,
  # Seconds the successor must outlive its start before the predecessor ends.
  settleSeconds ? 5,
  # Seconds the predecessor gets to exit on each signal.
  endSeconds ? 60,
}:

let
  shellCheck = import ../../shell-check { inherit pkgs; };
in
shellCheck.writeShellApplication {
  name = "claude-relay";
  runtimeInputs = [
    pkgs.tmux
    pkgs.jq
    pkgs.git
    pkgs.coreutils
    pkgs.gnused
  ];
  text = lib.concatLines [
    (lib.toShellVars {
      inherit claude;
      settle_seconds = settleSeconds;
      end_seconds = endSeconds;
    })
    trustFragment
    (shellCheck.fragment ./relay.sh)
    ''main "$@"''
  ];
}
