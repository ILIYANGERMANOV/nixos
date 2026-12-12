# The Claude Code configuration itself: the flavors, each the programs/agents
# profiles it gets plus Claude settings. codegen/ turns them into Claude's
# files, link/ writes them into ~/.claude and load/ starts Claude Code. MCP
# servers, the session runtime and secret files come with the profiles.
{
  pkgs,
  lib ? pkgs.lib,
  claude-code,
  agents,
  # programs/software-factory as adapters/software-factory.nix binds it.
  softwareFactory,
  # Writes Claude Code's trust records: a fragment claude-relay sources.
  trustScript,
  theme ? "auto",
  ...
}:

let
  statusline = import ./statusline/statusline.nix { inherit pkgs theme; };
  linkSkills = import ../skills-link { inherit pkgs; };

  settings = import ./codegen/settings.nix { inherit lib statusline; };
  hookSettings = import ./codegen/hooks.nix {
    inherit lib;
    inherit (agents.hooks.vocabulary) sources;
  };
  claudeHookAdapter = import ./hooks/adapter/adapter.nix {
    inherit pkgs;
    agentHook = agents.hooks.module;
    inherit (hookSettings) tools;
  };
  # The lead's sleeper sleeps a minute past the kernel's stall threshold, so
  # an event its own turn's Stop hook logs a moment later never makes the
  # check fall short. Claude kills it two minutes past that.
  wakeSleep = (lib.importJSON agents.state.stall).seconds + 60;
  # The lead's sleeper, sleeping `seconds` before its check.
  mkWake =
    seconds:
    import ./wake {
      inherit pkgs lib;
      inherit (agents) state;
      sleepSeconds = seconds;
    };
  wake = mkWake wakeSleep;
  # codegen whose settings run the lead's sleeper sleeping `seconds`: the
  # flavors' at `wakeSleep`, kategory's at its own.
  mkCodegen =
    seconds:
    import ./codegen/profile.nix {
      inherit pkgs lib;
      inherit (agents.skills) mkSkillFarm;
      inherit (agents) renderLead foldTargets;
      inherit (settings) withSecretFileGuard;
      # A profile's hooks, every event's entry running the adapter over them,
      # and the lead's sleeper.
      withHooks =
        hooks: flavorSettings:
        hookSettings.withWake
          {
            command = lib.getExe (mkWake seconds);
            timeout = seconds + 120;
          }
          (
            hookSettings.withHooks (claudeHookAdapter.hookFor (
              agents.hooks.manifest hooks
            )) hooks flavorSettings
          );
    };
  codegen = mkCodegen wakeSleep;
  renderAgents = import ./codegen/role.nix {
    inherit pkgs lib;
    inherit (agents) renderRole;
  };
  link = import ./link/lib.nix { inherit pkgs lib claude-code; };
  budget = import ./budget {
    inherit pkgs lib;
    inherit (agents.skills) frontmatter;
  };
  inherit (budget) skillOverrides;

  # The profiles every flavor starts from, and the factory's. A profile's
  # instructions are installed the way Claude Code expects them: the lead's
  # render as user-scope memory at ~/.claude/CLAUDE.md, each role's in its
  # agents/<role>.md. Claude Code does not read AGENTS.md at user scope, so the
  # file is copied under the name it does read. A project's own CLAUDE.md still
  # stacks on top of this - user and project memory are separate entries, not
  # competing ones.
  inherit (agents.profiles)
    base
    web-ui
    pm
    local
    qa
    ;
  baseProfiles = [ base ];
  factoryProfiles = [
    base
    qa
    agents.profiles.factory
  ];
  baseProfile = agents.fold baseProfiles;
  factoryProfile = agents.fold factoryProfiles;

  # Flavors as their wrappers; the attr key is the binary name.
  #   profiles      - the programs/agents profiles it gets, folded in order:
  #                   its skills, instructions, MCP servers, runtime and
  #                   secret files, already narrowed to this host's secrets
  #   extraSettings - Nix attrset deep-merged onto the base settings
  #   applySkills   - farm -> shell snippet that links ~/.claude/skills,
  #                   for a flavor mkApplySkills is not safe for
  mkClaudeFlavors = lib.mapAttrsToList (
    name:
    {
      profiles,
      extraSettings ? { },
      applySkills ? link.mkApplySkills,
    }:
    link.mkWrapper {
      inherit name applySkills;
      target = codegen.mkTarget {
        inherit name;
        profile = agents.fold profiles;
        settings = lib.recursiveUpdate settings.base extraSettings;
      };
    }
  );

  # claude-factory's settings over the base. claude-kategory starts from the
  # same ones.
  factoryExtraSettings = {
    inherit skillOverrides;
    # The Claude Docs connector, used once ever and paid for on every call.
    disableClaudeAiConnectors = true;
    # Remote Control's bridge mounts the claude-code-remote MCP server in every
    # session; the factory uses none of its tools (add_repo,
    # subscribe_pr_activity, ...). A deny removes them from context and beats
    # the bridge's --allowedTools. Appended: recursiveUpdate replaces lists.
    permissions.deny = settings.base.permissions.deny ++ [ "mcp__claude-code-remote__*" ];
    # Claude Code's switch for the Workflow tool: 0 uses since Dec 1, ~8.3k
    # tokens on every first turn.
    disableWorkflows = true;
  };

  # The factory's sessions and subagents get its profile's instructions on top
  # of the shared ones, and no other host does.
  agentSources = renderAgents agents.roles baseProfile.instructions;
  factoryAgentSources = renderAgents agents.roles factoryProfile.instructions;

  activation = import ./link/activation.nix {
    inherit lib agentSources;
    inherit (agents) foldTargets;
    settingsFile = pkgs.writeText "claude-base-settings.json" (builtins.toJSON settings.base);
    instructionsFile = codegen.mkLeadInstructions "agent" baseProfile.instructions;
  };
  inherit (activation) toHomeFiles;

  trustFragment = (import ../shell-check { inherit pkgs; }).fragment trustScript;

  # claude-relay for a flavor that starts its sessions with these flags.
  mkRelay =
    flags:
    import ./relay {
      inherit pkgs lib;
      claude = [ "${claude-code}/bin/claude" ] ++ flags;
      inherit trustFragment;
    };

  # claude-relay end to end (relay/e2e.sh), its successor a fake Claude Code
  # that records how it started.
  relayE2e =
    let
      fakeClaude = pkgs.writeShellScript "fake-claude" (builtins.readFile ./relay/fakes/claude.sh);
      relay = import ./relay {
        inherit pkgs lib;
        claude = [ "${fakeClaude}" ];
        inherit trustFragment;
        settleSeconds = 2;
        endSeconds = 10;
      };
    in
    pkgs.runCommand "claude-relay-e2e"
      {
        nativeBuildInputs = [
          agents.state
          pkgs.git
          pkgs.jq
          pkgs.tmux
        ];
      }
      ''
        bash ${./relay/e2e.sh} ${lib.getExe relay}
        touch "$out"
      '';

in
rec {
  inherit statusline;

  # When a changed file reaches a running Claude Code, by path. See
  # load/applies.nix.
  applies = import ./load/applies.nix { inherit lib; };

  # One entry per flavor; the attr name is the binary name. Only `profiles` is
  # required - `claude` is the base and qa profiles plus `local`, the delta
  # every non-factory flavor gets.
  packages = mkClaudeFlavors {
    claude.profiles = [
      base
      qa
      local
    ];

    claude-ts = {
      profiles = [
        base
        qa
        local
      ];
      extraSettings.enabledPlugins = {
        "typescript-lsp@claude-plugins-official" = true;
      };
    };

    claude-web-ui = {
      profiles = [
        base
        qa
        web-ui
        local
      ];
      extraSettings.enabledPlugins = {
        "typescript-lsp@claude-plugins-official" = true;
        "frontend-design@claude-plugins-official" = true;
      };
    };

    # claude-web-ui plus the product-work servers. Spelled out rather than
    # derived from claude-web-ui: flavors are flat by design, and one shared
    # `let` binding for a single pair would hide which binary gets what.
    claude-all = {
      profiles = [
        base
        qa
        web-ui
        pm
        local
      ];
      extraSettings.enabledPlugins = {
        "typescript-lsp@claude-plugins-official" = true;
        "frontend-design@claude-plugins-official" = true;
      };
    };
  };

  # The software-factory server's flavor, kept out of `packages` so no other host
  # installs it. Its settings are only what a flavor may own: policy that must
  # not be editable by the agents themselves lives in the server's managed
  # settings (programs/software-factory).
  #
  # `unwrapped` is the binary the wrapper execs. The factory launches the wrapper
  # once under a lock to apply its files, then starts every Remote Control
  # server from this binary, so concurrent starts cannot race on ~/.claude.
  factory = {
    wrapper = builtins.head (mkClaudeFlavors {
      claude-factory = {
        profiles = factoryProfiles;
        # Other sessions keep running while this one starts, and read the
        # directory the stock rm -rf would empty under them.
        applySkills = farm: "${lib.getExe linkSkills} ${farm}";
        extraSettings = factoryExtraSettings;
      };
    });
    unwrapped = claude-code;
    # The factory's sessions start as its Remote Control servers start them:
    # the unwrapped binary, its files already in ~/.claude.
    relay = mkRelay [ ];
    agentFiles = toHomeFiles factoryAgentSources;
    # What the wrapper puts on PATH, for hosts whose sessions run `unwrapped`.
    inherit (factoryProfile) runtime;
  };

  # The factory's harness for anyone with Nix, in ~/.claude-kategory: see
  # kategory/. Outside `packages` and `check`, so no host installs it and no
  # existing check changes. Overridable for programs/harness-dry-run's gh.
  kategory = lib.makeOverridable (import ./kategory) {
    inherit pkgs lib claude-code;
    mkTarget = seconds: (mkCodegen seconds).mkTarget;
    inherit wakeSleep;
    inherit (agents) foldTargets homePathPattern;
    profile = factoryProfile;
    settings = lib.recursiveUpdate settings.base factoryExtraSettings;
    roleSources = factoryAgentSources;
    inherit (softwareFactory.managedSettingsValue.permissions) deny;
    inherit mkRelay;
  };

  # The adapter running a profile's hooks and the tool table it reads, for
  # `python-tests` to run.
  hookAdapter = { inherit (claudeHookAdapter) bin toolsFile; };

  # The lead's sleeper every flavor's settings run, for `shell-embedded`.
  inherit wake;

  # home.file entries for the subagents. Every flavor of a profile gets the same
  # ones, so unlike skills they need no per-flavor relink. The factory profile
  # installs `factory.agentFiles` instead.
  agentFiles = toHomeFiles agentSources;

  # checks.claude-config: this configuration against its size ceilings. See
  # config-check.nix.
  check =
    let
      flavors = packages ++ [ factory.wrapper ];
      # Each flavor's lead instructions, by flavor name.
      leads = lib.listToAttrs (map (flavor: lib.nameValuePair flavor.name flavor.instructions) flavors);
      config = import ./config-check.nix {
        inherit pkgs lib;
        inherit (agents.skills) frontmatter;
        inherit (budget) compare;
        hiddenSkills = lib.attrNames skillOverrides;
        skillNames = agents.skills.names;
        baseProfileSkills = baseProfile.skills;
        inherit agentSources factoryAgentSources;
        inherit wakeSleep;
        flavorSettings = lib.listToAttrs (
          map (flavor: lib.nameValuePair flavor.name flavor.settingsFile) flavors
        );
        flavorInstructions = leads;
        roleSkills = lib.concatMap (role: role.skills) (lib.attrValues agents.roles);
        sizes = [
          # A role counts at its largest, the factory's render.
          (agents.budget.sizes {
            inherit leads;
            roleInstructions = factoryProfile.instructions;
            repoInstructions = ../../CLAUDE.md;
          })
          (budget.sizes {
            inherit flavors;
            agentSources = factoryAgentSources;
          })
        ];
        ceilings = [
          agents.budget.ceilings
          budget.ceilings
        ];
      };
    in
    # linkFarm drops config's passthru: `just skill-budget` builds `.report`.
    (pkgs.linkFarm "claude-config" {
      relay = relayE2e;
      inherit config;
    }).overrideAttrs
      (old: {
        passthru = old.passthru // {
          inherit (config) report;
        };
      });

  inherit (activation) activationScript shellActivationScript;
}
