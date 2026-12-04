# `just dry-run`: Haiku on this build's prose and kernel, in a sandbox, and the
# stall list it finds. A runner and never a flake check: it needs the user's
# Claude login and costs money. It bakes in the branch's own `state` and
# `state-hook`, rendered skills and agents (claude-kategory's, one render) and
# advice goldens, so a dry run on a branch tests that branch.
{
  pkgs,
  # programs/agents: `state` and `state-hook`, with the advice goldens.
  state,
  # claude-kategory: `passthru.files` is the rendered skills and agents.
  kategory,
}:
let
  inherit (pkgs) lib;
  shellCheck = import ../../shell-check { inherit pkgs; };

  src = lib.fileset.toSource {
    root = ./.;
    fileset = lib.fileset.unions [
      ./dryrun.py
      ./claude.py
      ./sandbox.py
      ./advice.py
      ./first.py
      ./flow.py
      ./shim.py
    ];
  };

  # The fake GitHub every sandbox puts on its PATH as `gh`.
  gh = shellCheck.writeShellApplication {
    name = "gh";
    runtimeInputs = [
      pkgs.coreutils
      pkgs.gnused
      pkgs.git
    ];
    text = shellCheck.fragment ./gh.sh;
  };
in
shellCheck.writeShellApplication {
  name = "dryrun";
  runtimeInputs = [
    pkgs.git
    pkgs.coreutils
  ];
  text = ''
    export DRYRUN_STATE_BIN=${state}/bin DRYRUN_FILES=${kategory.files}
    export DRYRUN_GOLDENS=${state.goldens} DRYRUN_GH=${lib.getExe gh}
    exec ${lib.getExe pkgs.python3} ${src}/dryrun.py "$@"
  '';
}
