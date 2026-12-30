# The Remote Control servers: the admin agent's and chief's, always on, and one
# per enabled repository in ~/repos as instances of the claude-rc@ user unit,
# plus the boot unit that clones the declared repositories and starts the
# enabled ones.
{
  root,
  inputs,
  pkgs,
  lib,
  config,
  osConfig,
  themeConfig,
  secretsConfig,
  ...
}:

let
  claude = inputs.kategory.lib.claude-code {
    inherit pkgs lib;
    profiles.factory = [ factory.profile ];
    theme = themeConfig;
    secrets = secretsConfig;
    # Where `chief admin` starts its session: the admin agent's project.
    adminFolder = "${config.home.homeDirectory}/admin";
  };
  factory = import "${root}/adapters/software-factory.nix" { inherit inputs pkgs; };
  inherit (import "${root}/adapters/kategory.nix" { inherit inputs pkgs; }) playwright;
  kotlin = import "${root}/adapters/kotlin.nix" { inherit inputs pkgs; };
  harnessDryRun = inputs.kategory.lib.harness-dry-run { inherit pkgs; };

  remoteControl = factory.mkRemoteControl {
    claude = claude.factory.wrapper;
    claudeUnwrapped = claude.factory.unwrapped;
    ghToken =
      secretsConfig.gh-token
        or (throw "software-factory: the host must declare myConfig.secrets.gh-token for gh");
    inherit (osConfig.myConfig.factory) label;
  };

  applySetup = factory.mkApplySetup { claude = claude.factory.wrapper; };

  ctl = factory.mkCtl {
    claudeUnwrapped = claude.factory.unwrapped;
    # nixpkgs' wrapper runs the real program under this name.
    claudeProcess = ".claude-wrapped";
    # Read from the unit itself, so a unit that does not exist fails the build.
    settingsUnit = osConfig.systemd.services."home-manager-${config.home.username}".name;
    opsStateDir = "/var/lib/factory-ops";
    deployRepo = osConfig.myConfig.factory.deploy.repo;
    deployWorkflow = "deploy-factory.yml";
    deployHost = osConfig.networking.hostName;
  };

  # A systemd unit's PATH holds only systemd's own directories. Agents need
  # this account's profile and the system's, including setuid wrappers.
  path = lib.concatStringsSep ":" [
    "/etc/profiles/per-user/${config.home.username}/bin"
    "/run/wrappers/bin"
    "/run/current-system/sw/bin"
  ];

  # Git reads these after every config file, so no repository's .git/config
  # can override them. `simple` refuses a bare `git push` to a branch of
  # another name: a hand-set `push.default upstream` once sent pushes from a
  # feature branch to whatever it tracked, and only main is protected.
  gitOverrides = {
    GIT_CONFIG_COUNT = "1";
    GIT_CONFIG_KEY_0 = "push.default";
    GIT_CONFIG_VALUE_0 = "simple";
  };

  # Agents drive a browser and build Android apps from any directory, as the
  # Remote Control harness promises them, so Playwright and the Android SDK
  # come with the session rather than a project.
  serverService = {
    Environment = [
      "PATH=${path}"
      # Nobody watches a session: wait out 429s and usage limits, never end the turn (#473).
      "CLAUDE_CODE_RETRY_WATCHDOG=1"
      # The launcher `state next` names after a context handover: it starts
      # the successor session and ends this one. By name, from the profile.
      "AGENT_RELAY=claude-relay"
    ]
    ++ lib.mapAttrsToList (name: value: "${name}=${value}") (
      playwright.env // kotlin.android.env // gitOverrides
    );
    # Belt and braces with forceLoginMethod in the managed settings: nothing
    # may steer a session towards API billing or another endpoint.
    UnsetEnvironment = [
      "ANTHROPIC_API_KEY"
      "ANTHROPIC_AUTH_TOKEN"
      "ANTHROPIC_BASE_URL"
    ];
    # Defence in depth, not a boundary: a process started through
    # `systemd-run --user` runs outside this unit and outside the flag.
    NoNewPrivileges = true;
  };

  # A deploy must not end the sessions it is running under, the admin
  # session that requested it included. Servers pick up a new configuration
  # when they are next restarted (factory-ctl restart, or a reboot).
  keepOld.X-SwitchMethod = "keep-old";

  # The token-usage listener must be up before a session reports to it.
  serverUnit = keepOld // {
    Wants = [ "state-listener.service" ];
    After = [ "state-listener.service" ];
  };
in
{
  imports = [
    ./admin.nix
    ./chief.nix
    inputs.kategory.homeModules.state-listener
  ];

  services.state-listener.enable = true;

  # The flavor wrapper puts the profile's runtime (listed in kategory's
  # frontend/profiles/base/profile.nix) on PATH, but Remote Control
  # sessions run the unwrapped binary, so the factory installs it in the profile.
  home = {
    packages = [
      claude.factory.wrapper
      claude.factory.relay
      claude.factory.chief
      ctl
      factory.apkServe
      harnessDryRun.cli
    ]
    ++ claude.factory.runtime;

    file = claude.factory.agentFiles;

    # A failure ends the activation, so it comes after the user units load.
    activation.applyClaudeSetup = lib.hm.dag.entryAfter [ "reloadSystemd" ] ''
      run ${lib.getExe applySetup}
    '';
  };

  systemd.user.services = {
    "claude-rc@" = {
      Unit = serverUnit // {
        Description = "Claude Code Remote Control for ~/repos/%i";
      };
      Service = serverService // {
        ExecStart = "${lib.getExe remoteControl.repo} %i";
        Restart = "on-failure";
        RestartSec = 30;
      };
    };

    # The person's way into the box, so it is never off: outside the enabled
    # set factory-ctl manages, and always restarted. MemoryMin keeps its pages
    # from being reclaimed under pressure. oomd kills the heaviest cgroup, which
    # is a build rather than this small server; ManagedOOMPreference would not
    # help, as oomd ignores it on a user unit under a root-owned slice.
    claude-rc-admin = {
      Unit = serverUnit // {
        Description = "Claude Code Remote Control for the factory admin agent";
      };
      Service = serverService // {
        ExecStart = lib.getExe remoteControl.admin;
        Restart = "always";
        RestartSec = 10;
        MemoryMin = "512M";
      };
      Install.WantedBy = [ "default.target" ];
    };

    # Chief's entry on the phone, outside the enabled set and always restarted
    # like admin's. No MemoryMin: it is not the way into the box.
    claude-rc-chief = {
      Unit = serverUnit // {
        Description = "Claude Code Remote Control for chief, which manages the other agents";
      };
      Service = serverService // {
        # Claude Code stops an idle session's background shells under critical
        # memory pressure, and chief waits on one, `chief watch`. Read only from
        # the environment Claude Code starts with, so only this server's own
        # sessions have it: kategory's relay clears it for a handover's successor
        # and for an agent `chief start` starts.
        Environment = serverService.Environment ++ [ "CLAUDE_CODE_DISABLE_BG_SHELL_PRESSURE_REAP=1" ];
        ExecStart = lib.getExe remoteControl.chief;
        Restart = "always";
        RestartSec = 10;
      };
      Install.WantedBy = [ "default.target" ];
    };

    factory-repos = {
      Unit.Description = "Clone the declared repositories and start the enabled Remote Control servers";
      Service = {
        Type = "oneshot";
        RemainAfterExit = true;
        ExecStart = lib.getExe (factory.mkBoot ctl osConfig.myConfig.factory.repos);
        Environment = [ "PATH=${path}" ];
        # A clone fails until the bot's key exists and the network is up.
        Restart = "on-failure";
        RestartSec = 60;
      };
      Install.WantedBy = [ "default.target" ];
    };

    factory-root-shells = {
      Unit = keepOld // {
        Description = "Keep the repositories' main dev shells and flake inputs from GC";
      };
      Service = {
        Type = "oneshot";
        ExecStart = "${lib.getExe ctl} root-shells";
        Environment = [ "PATH=${path}" ];
      };
    };
  };

  systemd.user = {
    # Every GHCi session's scope (kategory's tools/haskell/ghcid.sh, 16G
    # each) lands in this slice, capped together so a few warm sessions cannot
    # starve the box.
    # Past it the kernel kills inside the slice, never claude-rc@. No MemoryHigh:
    # its reclaim stall is the pressure that makes oomd kill a whole unit.
    # checks.ghci-scope-names (flake.nix) pins this name to ghcid.sh and
    # ctl/memory.sh.
    slices.ghci = {
      Unit.Description = "GHCi sessions of the quick typecheck and test runners";
      Slice.MemoryMax = "24G";
    };

    timers.factory-root-shells = {
      Unit.Description = "Root the repositories' main dev shells daily";
      Timer = {
        OnCalendar = "daily";
        Persistent = true;
      };
      Install.WantedBy = [ "timers.target" ];
    };
  };
}
