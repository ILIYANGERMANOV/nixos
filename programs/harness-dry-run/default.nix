# `harness-dry-run <flow> <fuel>`: the checkout's harness on Haiku in a
# throwaway world, with a fake gh and a bare local remote. `harness-dry-run
# login` logs it in once. Linux only, like the factory that installs it.
{
  pkgs,
  # The raw Claude Code: `login` runs it with no harness around it.
  claude-code,
  # claude-kategory, overridable: the dry run's harness is it with the fake gh.
  kategory,
}:

let
  shellCheck = import ../shell-check { inherit pkgs; };

  # The fake GitHub, stateful in $HARNESS_DRY_RUN_GH_STATE: see gh.sh.
  gh = shellCheck.writeShellApplication {
    name = "gh";
    runtimeInputs = [
      pkgs.coreutils
      pkgs.gnused
      pkgs.git
    ];
    text = shellCheck.fragment ./gh.sh;
  };

  # kategory's harness with the fake gh in place of the real one, so hooks and
  # the kernel find it first: kategory's runtime goes ahead of the caller's PATH.
  harness = kategory.override { inherit gh; };
in
{
  inherit gh harness;

  # Not nix: the host's own, with its daemon and its flake settings.
  cli = shellCheck.writeShellApplication {
    name = "harness-dry-run";
    runtimeInputs = [
      pkgs.coreutils
      pkgs.git
      pkgs.flock
    ];
    text = ''
      ${pkgs.lib.toShellVars { claude_bin = "${claude-code}/bin/claude"; }}
      ${shellCheck.fragment ./harness-dry-run.sh}
    '';
  };

  # The gh that the harness's PATH finds first is the fake.
  check = pkgs.runCommand "harness-dry-run-check" { } ''
    [ "$(PATH=${harness.runtimePath} command -v gh)" = ${pkgs.lib.getExe gh} ]
    touch "$out"
  '';
}
