# One OpenCode flavor, `name`: the profiles it folds in OpenCode's format, on
# DeepSeek, with OpenCode's own data, state and cache under ~/.<name>.
# `permission` holds the rules it adds to the shared ones; a rule both set is
# an eval error. `env` holds the variables it adds to the wrapper's
# environment. `gh` is the gh its agents and kernel run: a check passes a fake.
# `snapshots` keeps OpenCode's per-step snapshots, which /undo and revert need.
#
# codegen/ renders the profiles into one read-only config dir in the store,
# which the wrapper hands OpenCode as OPENCODE_CONFIG_DIR. So there is no
# link/ or load/: nothing in $HOME is written, and nothing there can go stale.
# No budget/ either: the agnostic ceilings in agents.budget hold, and OpenCode
# adds no size worth its own ceiling yet.
{
  pkgs,
  lib ? pkgs.lib,
  opencode,
  agents,
}:
{
  name,
  profiles,
  permission ? { },
  env ? { },
  gh ? pkgs.gh,
  snapshots ? true,
}:

let
  shellCheck = import ../shell-check { inherit pkgs; };
  skillMd = import ./codegen/skill-md.nix { inherit lib; };
  tools = import ./codegen/tools.nix;
  adapter = import ./hooks/adapter.nix {
    inherit pkgs tools;
    agentHook = agents.hooks.module;
  };

  profile = agents.fold profiles;
  # The adapter running this flavor's hooks, the tool table it reads and the
  # hooks it runs: each flavor runs its own profile's.
  hookAdapter = {
    inherit (adapter) bin toolsFile;
    manifest = agents.hooks.manifest profile.hooks;
  };

  # The lead and each role tier, as provider/model. The lead's is in
  # leadConfig, so a project's opencode.json or `--model` wins over it.
  models = {
    lead = "deepseek/deepseek-v4-pro";
    small = "deepseek/deepseek-flash";
    medium = "deepseek/deepseek-flash";
    large = "deepseek/deepseek-v4-pro";
  };

  # The XDG base dirs OpenCode gets under ~/.<name>.
  movedXdg = {
    XDG_DATA_HOME = "data";
    XDG_STATE_HOME = "state";
    XDG_CACHE_HOME = "cache";
  };
  # The ones every shell gets back as the user's, each with the default an
  # unset one means (XDG Base Directory 0.8, section 3). Not XDG_STATE_HOME:
  # `state` keeps OpenCode's own run store under the moved one.
  userXdgDefaults = {
    XDG_CONFIG_HOME = ".config";
    XDG_DATA_HOME = ".local/share";
    XDG_CACHE_HOME = ".cache";
  };
  # OpenCode's XDG_CONFIG_HOME: an empty, read-only opencode/ in the store.
  # OpenCode runs `npm install @opencode-ai/plugin` in every config dir it can
  # write, its global one too: a few seconds online, about 70 offline, on every
  # first launch, which in a CI runner is every launch. It skips a read-only
  # one. The harness config is the store dir OPENCODE_CONFIG_DIR names.
  configHome = pkgs.runCommand "${name}-config-home" { } ''
    mkdir -p "$out/opencode"
    cp ${gitignore} "$out/opencode/.gitignore"
  '';
  # OpenCode writes a .gitignore into each config dir that lacks one. It skips
  # only a denied write, so in a read-only store dir one ships instead.
  gitignore = pkgs.writeText "${name}-gitignore" "*\n";
  # Where the wrapper saves them, as one JSON object.
  userXdgVar = "OPENCODE_KATEGORY_USER_XDG";
  # The lead's instructions, by their path in the config dir.
  leadFile = "lead.md";

  # The rules every agent, the lead too, ends with.
  shared = {
    # Where an agent may reach outside the project without asking, which a
    # headless `opencode run` would refuse: the flows' notes in /tmp and
    # ~/.10x, and the store, read-only, where this config dir and the paths
    # the instructions name live.
    external_directory = {
      "/tmp/**" = "allow";
      "~/.10x/**" = "allow";
      "${builtins.storeDir}/**" = "allow";
    };
    # A skill that keeps the model from invoking it runs only as its command.
    skill = lib.genAttrs (lib.filter (
      skill: skillMd.manualOnly "${agents.skills.all.${skill}}/SKILL.md"
    ) profile.skills) (_: "deny");
  };

  renderRoles = import ./codegen/role.nix {
    inherit
      pkgs
      lib
      shared
      leadRoles
      ;
    inherit (agents) renderRole;
    skillSources = agents.skills.all;
    models = removeAttrs models [ "lead" ];
  };
  roleSources = renderRoles agents.roles profile.instructions;
  # Each role's rung, `lead` or `worker`, for launch.sh's model overlay:
  # KATEGORY_LEAD_MODEL sets the leads', KATEGORY_WORKER_MODEL the rest's.
  leadRoles = lib.attrValues agents.leads;
  roleRungs = builtins.toJSON (
    lib.mapAttrs (role: _: if lib.elem role leadRoles then "lead" else "worker") agents.roles
  );

  # The lead's model, as the OPENCODE_CONFIG file. OpenCode 1.19.5 merges that
  # file before a project's opencode.json and .opencode/ dirs, and
  # OPENCODE_CONFIG_DIR's opencode.json after them all, so only this one
  # yields to the project.
  leadConfig = pkgs.writeText "${name}-lead.json" (
    builtins.toJSON {
      "$schema" = "https://opencode.ai/config.json";
      model = models.lead;
    }
  );

  # opencode.json without the glossary, which lives beside it: the build
  # below puts its store path first.
  config = pkgs.writeText "${name}-opencode.json" (
    builtins.toJSON {
      "$schema" = "https://opencode.ai/config.json";
      # The deepest chain the flows spawn: lead -> engineer -> review-lead ->
      # reviewer. OpenCode's default, 1, keeps a subagent from spawning.
      subagent_depth = 3;
      # Nix pins the version, so the update check would only nag.
      autoupdate = false;
      # A project's own CLAUDE.md, which OPENCODE_DISABLE_CLAUDE_CODE would
      # skip. Found searching up to the worktree root, beside its AGENTS.md.
      instructions = [ "CLAUDE.md" ];
      permission = shared // permission;
      inherit snapshots;
    }
  );

  # The config dir's files, folded so one path with two sources is an eval
  # error.
  links = pkgs.linkFarm "${name}-links" (
    agents.foldTargets (
      [
        {
          # Every session's: opencode.json's instructions name it.
          "AGENTS.md" = import ./codegen/glossary.nix { inherit pkgs lib; };
          # The lead's alone: the plugin puts it in a root session's system
          # prompt, where instructions would reach every subagent too.
          ${leadFile} = pkgs.concatText "${name}-lead.md" (agents.renderLead profile.instructions);
          "plugin/kategory.js" = pkgs.replaceVars ./plugin/kategory.js {
            inherit userXdgVar leadFile;
            inherit (tools.delegate) spawner;
            # The task tool's id, which the spawner's children's envelopes name.
            taskTool = lib.head tools.delegate.tools;
            # The profile's hooks, which the plugin runs through the adapter.
            hookAdapter = lib.getExe' adapter.bin "agent-hook-opencode";
            hookTools = adapter.toolsFile;
            hookManifest = hookAdapter.manifest;
            shellTools = toString tools.shell.tools;
          };
          ".gitignore" = gitignore;
        }
      ]
      ++ map (skill: { "skills/${skill}" = agents.skills.all.${skill}; }) profile.skills
      ++ lib.mapAttrsToList (role: source: { "agents/${role}.md" = source; }) roleSources
    )
  );

  # The config dir: the files relocated, every link resolved and every
  # ~/.claude path in their text pointed at this dir, then opencode.json.
  configDir = pkgs.runCommand "${name}-config" { nativeBuildInputs = [ pkgs.jq ]; } ''
    bash ${./relocate.sh} ${links} "$out" ${lib.escapeShellArg agents.homePathPattern}
    jq --arg glossary "$out/AGENTS.md" '.instructions = [$glossary] + .instructions' ${config} >"$out/opencode.json"
  '';
in
# The profile's hooks run through plugin/kategory.js and the adapter. What a
# backend could drop silently fails here instead.
assert lib.assertMsg (
  profile.secretFiles == { }
) "${name}: secret files have no OpenCode wiring: ${toString (lib.attrNames profile.secretFiles)}";
assert lib.assertMsg (
  profile.mcp == { }
) "${name}: MCP servers have no OpenCode wiring: ${toString (lib.attrNames profile.mcp)}";
assert lib.assertMsg (lib.intersectAttrs shared permission == { })
  "${name}: permission rules set twice: ${toString (lib.attrNames (lib.intersectAttrs shared permission))}";
{
  inherit profile renderRoles leadRoles;
  kategory = shellCheck.writeShellApplication {
    inherit name;
    runtimeInputs = profile.runtime ++ [
      opencode
      gh
      pkgs.git
      pkgs.jq
      pkgs.ripgrep
      pkgs.coreutils
      pkgs.python3
    ];
    runtimeEnv = {
      OPENCODE_CONFIG_DIR = configDir;
      OPENCODE_CONFIG = leadConfig;
      # Neither ~/.claude nor ~/.agents: the harness brings its own skills and
      # instructions, and a project's CLAUDE.md comes back through
      # opencode.json's `instructions`.
      OPENCODE_DISABLE_CLAUDE_CODE = "1";
      OPENCODE_DISABLE_EXTERNAL_SKILLS = "1";
      # The flows spawn subagents in the background.
      OPENCODE_EXPERIMENTAL_BACKGROUND_SUBAGENTS = "true";
    }
    // env;
    text = lib.concatLines [
      (lib.toShellVars {
        kategory_dir = ".${name}";
        config_home = configHome;
        moved_xdg = movedXdg;
        user_xdg_defaults = userXdgDefaults;
        user_xdg_var = userXdgVar;
        role_rungs = roleRungs;
      })
      (shellCheck.fragment ./launch.sh)
    ];
    passthru = {
      inherit configDir userXdgVar;
      # The XDG dirs every shell gets back as the user's, for the hook
      # adapter's own spawns.
      restoredXdg = lib.attrNames userXdgDefaults;
    };
  };

  # For `python-tests`: none of it needs the OpenCode package.
  inherit hookAdapter;
}
