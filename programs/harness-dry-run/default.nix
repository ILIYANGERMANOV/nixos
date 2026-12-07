# `harness-dry-run <flow> <fuel>`: the checkout's harness on Haiku in a
# throwaway world, with a fake gh and a bare local remote. `harness-dry-run
# login` logs it in once; `--detach` and `wait` run one past a tool call's
# time limit. Linux only, like the factory that installs it.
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
      pkgs.flock
      pkgs.git
      pkgs.jq
    ];
    text = shellCheck.fragment ./gh.sh;
  };

  # kategory's harness with the fake gh in place of the real one, so hooks and
  # the kernel find it first: kategory's runtime goes ahead of the caller's PATH.
  # Its lead's sleeper sleeps 15 s, not past the stall threshold: under
  # `claude -p` a pending asyncRewake hook holds the session open, so the
  # driver's every wake would wait the whole sleep. The short sleep's check
  # finds no stall and exits 0, the session ends and the driver resumes it.
  # In a dry run the sleeper never wakes anything, so a longer one only adds
  # to every session's time.
  harness = kategory.override {
    inherit gh;
    wakeSleep = 15;
  };

  # The seconds the claude-wake a harness's settings run on Stop sleeps: its
  # `sleep_seconds=` line, from wake/default.nix's toShellVars.
  wakeSleepOf =
    target:
    ''"$(grep -oP '^sleep_seconds=\K[0-9]+' "$(jq -r '.hooks.Stop[].hooks[] | select(.asyncRewake) | .command' ${target.settingsFile})")"'';

  # The launcher a run's AGENT_RELAY names: see relay.sh. Its `state` is the
  # harness's, on the lead's PATH.
  relay = shellCheck.writeShellApplication {
    name = "harness-dry-run-relay";
    runtimeInputs = [ pkgs.coreutils ];
    text = shellCheck.fragment ./relay.sh;
  };

  # The pass checks over a run dir: see verify.sh. Its `state` is the caller's,
  # the kernel of the harness under test that wrote the store.
  verify = shellCheck.writeShellApplication {
    name = "harness-dry-run-verify";
    runtimeInputs = [
      pkgs.coreutils
      pkgs.gnugrep
      pkgs.git
      pkgs.jq
    ];
    text = shellCheck.fragment ./verify.sh;
  };
in
rec {
  inherit
    gh
    harness
    relay
    verify
    ;

  # Not nix: the host's own, with its daemon and its flake settings.
  cli = shellCheck.writeShellApplication {
    name = "harness-dry-run";
    runtimeInputs = [
      pkgs.coreutils
      pkgs.git
      pkgs.flock
      pkgs.jq
      # setsid, for a detached run.
      pkgs.util-linux
      # On the world's PATH, which is this one.
      relay
      verify
    ];
    text = ''
      ${pkgs.lib.toShellVars { claude_bin = "${claude-code}/bin/claude"; }}
      ${shellCheck.fragment ./drive.sh}
      ${shellCheck.fragment ./harness-dry-run.sh}
    '';
  };

  # The gh that the harness's PATH finds first is the fake, its lead's sleeper
  # sleeps 15 s where the real harness's sleeps 1860 s, and the cli builds:
  # its shellcheck runs on drive.sh and harness-dry-run.sh joined.
  check = pkgs.runCommand "harness-dry-run-check" { nativeBuildInputs = [ pkgs.jq ]; } ''
    [ "$(PATH=${harness.runtimePath} command -v gh)" = ${pkgs.lib.getExe gh} ]
    [ ${wakeSleepOf harness} = 15 ]
    [ ${wakeSleepOf kategory} = 1860 ]
    [ -x ${pkgs.lib.getExe cli} ]
    touch "$out"
  '';
}
