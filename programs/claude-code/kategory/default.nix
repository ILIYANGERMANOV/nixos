# claude-kategory: the factory's harness for anyone with Nix, in its own
# config dir. A pure half, the factory profile as Claude Code's files under
# ~/.claude-kategory in the store, and an effect half, the wrapper that links
# them in and starts Claude Code. Nothing of the user's ~/.claude or
# ~/.claude.json is read or written.
{
  pkgs,
  lib,
  claude-code,
  # seconds -> codegen's mkTarget, its settings running the lead's sleeper
  # sleeping that long before its check.
  mkTarget,
  # How long the lead's sleeper sleeps: programs/harness-dry-run shortens it.
  wakeSleep,
  foldTargets,
  # The folded factory profile and its settings, as claude-factory gets them.
  profile,
  settings,
  # name -> the role's rendered agents/<name>.md.
  roleSources,
  # Permission deny rules that hold off the factory too: no push to main, no
  # reading credentials or keys. The factory allows force pushes; this flavor
  # keeps denying them (forcePushDeny).
  deny,
  # The gh on the harness's PATH, ahead of the caller's: programs/harness-dry-run
  # swaps in its fake.
  gh ? pkgs.gh,
  # flags -> claude-relay starting its sessions with them (../relay).
  mkRelay,
  # The grep -E pattern a ~/.claude path hits: relocate.sh fails on one left.
  homePathPattern,
}:

let
  shellCheck = import ../../shell-check { inherit pkgs; };
  home = import ../codegen/home.nix { inherit lib; };

  name = "claude-kategory";
  configDir = ".${name}";

  # What the user may choose and Claude Code saves to their settings.json.
  # `--settings` outranks that file, so any of these left in would undo the
  # user's choice on every launch.
  userKeys = [
    "model"
    "effortLevel"
    "modelSettings"
    "theme"
    "enabledPlugins"
  ];

  # Each rule naming the ~/.claude config dir, kept and repeated for this
  # one: the user's own ~/.claude login stays as guarded as the one here.
  denyHere = lib.map (lib.replaceStrings [ "~/.claude/" ] [ "~/${configDir}/" ]) (
    lib.filter (lib.hasInfix "~/.claude/") deny
  );

  # The factory leaves force pushes to GitHub's branch protection (ADR 0007).
  # That choice is the factory's alone: this flavor keeps denying them.
  forcePushDeny = [
    "Bash(git push --force *)"
    "Bash(git push -f *)"
  ];

  target = mkTarget wakeSleep {
    inherit name profile;
    settings = lib.recursiveUpdate (removeAttrs settings userKeys) {
      permissions.deny = settings.permissions.deny ++ deny ++ forcePushDeny ++ denyHere;
      # The harness's own files: what link.sh writes in the config dir, and
      # the store its skills and roles link into and its instructions name.
      # Only these: the rest of the config dir holds secrets (.claude.json
      # keeps MCP env and headers in plain text) and transcripts, so reading
      # it keeps prompting. Claude Code allows a read through a symlink only
      # when both the link and its target match. Read only. `//` is an
      # absolute path: a single `/` would anchor at this settings file's own
      # store dir. `or [ ]` keeps an allow list added upstream:
      # recursiveUpdate replaces whole lists.
      permissions.allow =
        (settings.permissions.allow or [ ])
        ++ lib.map (path: "Read(~/${configDir}/${path})") [
          "skills/**"
          "agents/**"
          "CLAUDE.md"
        ]
        ++ [ "Read(/${builtins.storeDir}/**)" ];
    };
  };

  # A successor session starts as this wrapper starts one, its files already
  # linked by the session before it.
  relay = mkRelay [
    "--settings"
    "${target.settingsFile}"
  ];

  # What load.sh puts ahead of the caller's PATH. tmux and claude-relay start
  # the session that takes a run on after a context handover.
  runtimePath = lib.makeBinPath (
    target.runtime
    ++ [
      claude-code
      relay
      pkgs.tmux
      gh
      pkgs.git
      pkgs.jq
      pkgs.ripgrep
      pkgs.coreutils
      pkgs.python3
    ]
  );

  # The files in the layout of codegen/home.nix, folded so one path with two
  # sources is an eval error, then relocated: every link resolved and every
  # ~/.claude path in their text pointed at ~/.claude-kategory. Not the
  # settings, whose deny rules name both dirs on purpose and go in as
  # `--settings` from the store.
  files = pkgs.runCommand "${name}-home" { } ''
    bash ${./relocate.sh} ${
      pkgs.linkFarm "${name}-links" (
        foldTargets (
          [ { ${home.instructions} = target.instructions; } ]
          ++ home.skills target.skillFarm profile.skills
          ++ home.roles roleSources
        )
      )
    } "$out" ${configDir} ${lib.escapeShellArg homePathPattern}
  '';
in
shellCheck.writeShellApplication {
  inherit name;
  passthru = {
    # For the check that both credential deny rules and the read-only allow
    # rules reach `--settings`.
    inherit (target) settingsFile;
    # For the check that a swapped-in gh is the one hooks and the kernel find.
    inherit runtimePath;
  };
  runtimeInputs = [ pkgs.coreutils ];
  text = lib.concatLines [
    (lib.toShellVars {
      claude_bin = "${claude-code}/bin/claude";
      config_dir = configDir;
      store_dir = builtins.storeDir;
      skills_dir = "${files}/${home.skillsDir}";
      agents_dir = "${files}/${home.agentsDir}";
      instructions_file = "${files}/${home.instructions}";
      settings_file = target.settingsFile;
      runtime_path = runtimePath;
      secret_files = target.secretFiles;
    })
    # The launcher `state next` names after a context handover. A session's
    # own value wins, so a probe names its own.
    ''export AGENT_RELAY="''${AGENT_RELAY:-claude-relay}"''
    (shellCheck.fragment ./permission-mode.sh)
    (shellCheck.fragment ./link.sh)
    (shellCheck.fragment ../load/load.sh)
  ];
}
