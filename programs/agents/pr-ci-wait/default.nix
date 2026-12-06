# `pr-ci-wait <pr-url>`: the lead's CI wait (pr-ci-wait.sh), on PATH in every
# session beside `ctx`.
{ pkgs, shellCheck }:

let
  inherit (pkgs) lib;
in
shellCheck.writeShellApplication {
  name = "pr-ci-wait";
  runtimeInputs = [ pkgs.coreutils ];
  text = lib.concatLines [
    # The session's own gh, the one logged in (or harness-dry-run's fake),
    # comes first: this one only fills in for none, as the kernel's does.
    ''PATH="$PATH:${lib.makeBinPath [ pkgs.gh ]}"''
    (shellCheck.fragment ./pr-ci-wait.sh)
    ''main "$@"''
  ];
}
