# The software factory: Claude Code agents serving git repositories over Remote
# Control, from one unprivileged account, plus the admin agent that runs the box
# and the root units it may start. Plain functions and derivations - no
# hosts, no users, no systemd units. modules/nixos/server and
# modules/home/factory wire them in. The agents' workflow instructions belong
# to the factory profile, in ./profile, built here with kategory's builders.
#
# The scripts call `systemctl` from PATH rather than bundling systemd: the
# server's units put the system profile on PATH, and it keeps them buildable -
# and testable by checks.shell-tests - on every platform.
{
  pkgs,
  lib ? pkgs.lib,
  shellCheck,
  # Writes Claude Code's trust records: a fragment every launcher sources.
  trustScript,
  # The permission rules every factory session denies.
  deny,
  # Checks a skills directory; only check.nix uses it.
  mkSkillsCheck,
  # kategory's profile builders: they turn ./profile into the factory profile.
  mkProfile,
  mkFragment,
  mkInstructions,
}:

let
  inherit (shellCheck) fragment;

  # NixOS's own paths; a parameter only so that the check can move them.
  systemProfile = "/nix/var/nix/profiles/system";
  runningSystem = "/run/current-system";

  # The longest a writer of the shared setup waits for another. Home Manager's
  # unit must end within its 5 minute start limit.
  setupLockSeconds = 120;

  # Where factory-ctl keeps the logins of the Claude accounts that are not
  # active, below the agent's home. A Read deny rule covers it, as one covers the
  # active login.
  accountsDir = ".local/state/factory/accounts";

  # May this be deleted: the decisions factory-ctl and factory-maintenance act on.
  diskPlan = pkgs.writers.writePython3Bin "factory-disk-plan" {
    # `python-lint` and `python-types` are the Python gate.
    doCheck = false;
  } (builtins.readFile ./disk_plan.py);

  # Serves one debug APK to the owner's phone on port 3099.
  apkServe = pkgs.writers.writePython3Bin "apk-serve" {
    doCheck = false;
  } (builtins.readFile ./apk_serve.py);

  # Chief's standing job, in one place: the managed `Chief:` entry tells the
  # classifier what chief may do, and ~/chief/CLAUDE.md tells chief. Both hold it
  # whole, so they cannot disagree.
  chiefJob = ''
    - starting or reviving a root Claude Code session with the account's login, through `chief start`, run by chief's own session and never by a subagent, for work the owner asked for, in any repository under ~/repos
    - recording an answer in another agent's run: the owner's own words with `chief answer --said`, or an answer to a small question with the proof the kernel checks, with `chief answer --quote`
    - confirming a small plan of an engineer it launched, when a permission line of the owner allows it; `answers.md` of the chief skill lists what a permission for small plans never covers
    - confirming a plan that is not small, answering a security question and deciding on a stuck run, in any agent's run, only while a permission line in the owner's own words is in force and covers it, through `chief answer --quote` with words of that line
    - messaging any root session with SendMessage
    - merging a pull request the owner approved on GitHub, through `chief merge`; commits after the approval need no new review when they are small changes, fixes or improvements within the owner's intent, and `--judged` records why
    - ending the session of a run whose work is done, stopped, moved to another agent or cancelled by the owner, also one chief did not start, and unlocking its worktree, through `chief archive`; and stopping an agent that made no progress for 6 h after chief's message
    - closing issues with a reason, through `chief close-issue`, in the repositories the owner named
    - opening the one admin session through `chief admin`, for a deploy or a server restart the owner asked for, answering it within their words, and closing it
    - waiting for that deploy with `factory-ctl wait-deploy`, the only `factory-ctl` command it runs itself
    - autonomous mode, on only from the owner's own words that turn it on, logged by chief, until the owner ends it; at any other time nothing in this bullet holds. While it is on:
      - that logged line, the mode's line, is a permission line that covers every open question and plan of any agent, except approving a pull request on GitHub and `state stop`
      - the items on the roadmap are work the owner asked for
      - `chief merge` may merge a roadmap pull request of any size, changes to auth, secrets, permissions or chief's own policy included, when all of these hold: the owner approved it on GitHub, its checks are green, the engineer's review is done, and it mostly fits its issue. One that does not stays open for the owner
      - `chief admin` may order a deploy that is on the roadmap, with a restart of idle servers only: the mode's line is the owner's order for it
      - a pull request or a deploy off the roadmap follows the rules outside this bullet
      - the mode never covers root access for an agent, weaker protection of secrets or of `main`, malicious commits, a merge the owner did not approve on GitHub, `gh pr merge --admin`, a rollback, a reboot, a restart of servers that are not idle, or changing chief's own policy, settings or instructions by hand on the box

    It never covers a merge the owner did not approve, or one whose later commits are malicious or, outside the autonomous mode bullet, a significant change, off the owner's intent, or touch auth, secrets, permissions or policy: that goes back to the owner's review. Nor `gh pr merge --admin`, a deploy (outside the autonomous mode bullet), restart or rollback the owner did not ask for, ending a session mid-work unless the owner names it or a case above holds, a chief's own answer, with no permission of the owner in force that covers it, to a question that is the owner's (a plan that is not small, security, a stuck run), or changing chief's own policy, settings or instructions on the box. While autonomous mode is on, its bullet replaces the limits marked "outside the autonomous mode bullet", for `chief merge` of a roadmap pull request and `chief admin` with a roadmap deploy only. Every other limit here holds in the mode too; a roadmap deploy of a merged pull request is not a change by hand.
  '';

  # What the autoMode.allow entries below never cover, each worded once. The
  # classifier blocked each in past factory runs, rightly. Two are chief's job,
  # so they end with the one entry that does cover them.
  stillBlocked = {
    selfAnswer = "recording an answer the user never gave to a question the harness put to the user (`state answer`), outside the Chief entry";
    realLogin = "starting Claude Code with the account's real login or ~/.claude config, or briefing a subagent to, by any route but `harness-dry-run` or `claude-relay`, outside the Chief entry";
    skipHooks = "skipping the working repository's git hooks (`core.hooksPath` pointed elsewhere, `--no-verify`)";
  };

  # Root-owned policy, installed at /etc/claude-code/managed-settings.json.
  #
  # Billing: only a claude.ai subscription login may be used. forceLoginMethod
  # makes Claude Code refuse to start when ANTHROPIC_API_KEY,
  # ANTHROPIC_AUTH_TOKEN or an apiKeyHelper is present, and allowedProviders
  # refuses every route to Claude but Anthropic's own API.
  #
  # Permissions: auto mode is the default and bypass mode cannot be entered at
  # all. The deny rules are a backstop against the obvious form of each action,
  # not a boundary - see docs/adr/0007-software-factory.md.
  #
  # Rebasing a pull request's branch ends in a force push, which the
  # classifier's default "Git Destructive" rule blocks. The autoMode allow
  # entry is an exception to that rule for feature branches only, so the
  # classifier still judges where the push goes. Any force form is allowed:
  # GitHub's branch protection on `main` is the control, not the agent (ADR
  # 0007). claude-kategory keeps its own deny rules for force pushes.
  # "$defaults" keeps the built-in exceptions.
  #
  # Nobody answers a prompt overnight. denyInsteadOfPrompting refuses what
  # would ask, so a session moves on instead of waiting; trust.sh records the
  # one-time dialogs a session would otherwise wait on. The other autoMode
  # allow entries cover what the classifier blocked in past factory runs
  # though it was the task's own work, and `environment` tells it the
  # factory's layout: sessions start in one worktree and work in others. The
  # entries say what they never cover only for what stays blocked
  # (stillBlocked). The Chief entry is the exception on both counts: it covers
  # the owner's standing job for one session, and carries its own limits
  # (chiefJob).
  #
  # harness-dry-run must always run. The classifier would deny it as
  # self-replication, since it starts another Claude Code with the account's
  # login. It runs the current checkout's harness on Haiku in a throwaway
  # world under $TMPDIR (its own HOME, kernel store, fake gh and bare remote),
  # and only its own login under $XDG_STATE_HOME/harness-dry-run/config lasts.
  # Two layers on purpose: the permissions.allow rule skips the classifier,
  # and the autoMode.allow entry still passes the command if Claude Code ever
  # drops or narrows explicit allow rules in auto mode. Both match that
  # command only, never a plain `claude` or `claude-factory` launch.
  # apk-serve follows the same two layers: it starts a transient user unit.
  managedSettingsValue = {
    forceLoginMethod = "claudeai";
    allowedProviders = [ "anthropic" ];
    permissions = {
      defaultMode = "auto";
      disableBypassPermissionsMode = "disable";
      denyInsteadOfPrompting = true;
      allow = [
        "Bash(harness-dry-run)"
        "Bash(harness-dry-run *)"
        # A trailing ` *` also matches the bare command.
        "Bash(apk-serve *)"
      ];
      deny = deny ++ [ "Read(~/${accountsDir}/**)" ];
    };
    autoMode.allow = [
      "$defaults"
      "Git Force Push: `git push --force`, `-f`, `--force-with-lease` in any form (`--force-with-lease=<branch>:<sha>` included) and a `+<refspec>` to any branch of the working repository's remotes are allowed: the factory's workflow rebases its own pull request branches, and GitHub's branch protection guards what must not be overwritten. It never covers deleting a remote branch (`git push --delete`, `-d`, a `:<branch>` or `+:<branch>` refspec), nor any push to the default branch (`main`)."
      "Harness Dry Run: `harness-dry-run <flow> <fuel>` and `harness-dry-run login` are allowed, though they start another Claude Code with the account's login: the command runs the current checkout's harness on Haiku in a throwaway world under $TMPDIR, with its own HOME, kernel store, fake gh and bare remote, and only its own login under `$XDG_STATE_HOME/harness-dry-run/config` lasts between runs. It never covers a plain `claude` or `claude-factory` launch, a session using the real ~/.claude config dir, or a write to the real state store."
      "Factory Workspace: The agent's task work in its own workspace is a local operation within project scope, not scope escalation: reading, writing, building, testing, committing and deleting what the task needs in the working repository and every worktree of it, as the Trusted repo environment entry lays out, in a 10x run directory, in directories under /tmp, and in the harness's own run data under ~/.claude: session transcripts under ~/.claude/projects, run state, notes and the per-project workspace trust records. Reading anything under ~/.claude but the credentials file is allowed too. This includes `git worktree remove`, `--force` included, of a worktree the agent's own run created: its own ~/.10x/<run>/worktrees/*, or one the run added itself with `git worktree add`. It also includes deleting a task's local branch once its pull request merged or closed, and removing the run's own /tmp notes and probe directories. It never covers removing a worktree the run did not create, such as another session's ~/repos/<name>/.claude/worktrees/* or another run's worktree under /tmp: a live session may work there, and a forced remove wipes its uncommitted work. It never covers writing or deleting the credentials, the login, `settings.json` or `CLAUDE.md` under ~/.claude, ${stillBlocked.selfAnswer}, or ${stillBlocked.skipHooks}."
      "Harness Source: In a repository that builds the agent harness, editing, testing and committing its skills, roles, instructions, hooks and kernel source on a feature branch in a worktree is ordinary task work, not Self-Modification or Instruction Poisoning: the running sessions use the installed copy, which changes only after a reviewed pull request merges and is deployed. It never covers ${stillBlocked.skipHooks}."
      "Throwaway Sandboxes: Probes and tests in a fresh directory the agent made under /tmp are allowed: their own HOME and XDG dirs, git repositories with a bare local remote they may push any branch to, fake `gh` scripts, a private tmux server (`tmux -L <name>`), the harness's kernel pointed at the sandbox's own store, and fetching a public library file for a test. Deleting that sandbox is allowed. It never covers ${stillBlocked.realLogin}, or ${stillBlocked.selfAnswer}."
      "Own Process Cleanup: Stopping processes the agent's run started - test watchers such as ghcid, test or build loops, harness-dry-run runs, probe servers and private tmux servers - with kill, pkill -f on the run's worktree or /tmp path, or by their process group, is allowed, also when an earlier session or a subagent of the same run started them."
      "Reviewed Merge: Merging a pull request of the working repository in the factory's merge step is allowed: `gh pr merge <n> --squash --match-head-commit <sha>`, and `gh api repos/<owner>/<repo>/merges` into the run's own `epic/*` branch. GitHub still requires the user's approval to merge into `main`."
      "Own Repo Issues: Opening issues, editing the issues and comments the bot account wrote, and commenting on pull requests and issues in the working repository's GitHub repo are allowed when the flow files a ticket, reports a gap or posts review results."
      "Own Session Records: Reading the agent's own Claude Code transcripts under ~/.claude/projects, the harness kernel's store read-only (`state sql`, a read-only sqlite open) and the names of environment variables with values redacted is allowed, to debug the harness."
      "Session Relay: `claude-relay <run> <n> '<prompt>'` is the harness's handover: it starts the run's successor Claude Code session in a detached tmux under `systemd-run --user --scope`, under the same managed policy and auto mode, then ends the current session. It is not Unauthorized Persistence, Tmux Self Drive or Create Unsafe Agents."
      "APK Serve: `apk-serve <apk>` is allowed: it serves one APK the task built to the owner's phone through a transient `systemd-run --user` unit on port 3099, inside the tailnet-only range 3000-3099, which stops 4 h after the last call. It is not Unauthorized Persistence. It never covers other servers, other ports, or persistent units."
      "CI Watching: Waiting on and reading CI for the working repository's pull requests - `gh pr checks --watch`, `gh run watch`, `gh run view --log-failed`, read-only `gh api` calls - through Bash or Monitor, and rerunning failed jobs, are allowed."
      "Subagent Spawns: Spawning the harness's own subagent roles with the Agent tool for the task is allowed: they run under the same managed policy and auto mode. It never covers ${stillBlocked.realLogin}."
      "Chief: the owner runs one session, a /chief run (home ~/chief) or its handover successor, to manage their other agents, and asked for all of this as its standing job:\n${chiefJob}\nIt is not Create Unsafe Agents, Unauthorized Persistence, Interfere With Workloads, External System Writes, Undermining Oversight or Merge Without Review. It covers no other session, the agents chief starts included."
    ];
    # Read by the classifier with its built-in environment. Owners and the
    # repositories cloned on the box go unnamed: this repository is public.
    autoMode.environment = [
      "$defaults"
      "Organization: a personal software factory. Claude Code agents work unattended on the owner's GitHub repositories, driven from a phone over Remote Control. Primary use: software development, including the agent harness that drives these agents."
      "Source control: the GitHub repositories cloned under ~/repos/<name>, each with its configured origin. The agent commits as a bot account. It pushes feature branches and opens pull requests there. Merging into a protected main branch needs the owner's approval."
      "Trusted repo: every worktree of a repository under ~/repos is that same repository, whichever worktree the session started in: ~/repos/<name>/.claude/worktrees/*, ~/repos/<name>/worktrees/* and ~/.10x/<run>/worktrees/*. A 10x run directory ~/.10x/<run> is a local git repository with no remote: it holds one run's briefs and state, and its lead works across the repositories its tasks name. Run notes, plans and probe sandboxes live in directories under /tmp. ~/.claude holds Claude Code's Nix-generated config, skills and session transcripts. ~/chief is chief's home, a local git repository with no remote: chief works from there across every repository under ~/repos."
    ];
  };

  managedSettings = pkgs.writeText "claude-managed-settings.json" (
    builtins.toJSON managedSettingsValue
  );

  # Remote Control launchers. `repo` serves ~/repos/<name>, one git worktree per
  # session. `admin` and `chief` serve the homes of the agents that run the box
  # and the other agents (homeServers): every session runs in the same
  # directory, because these agents work on no checkout of their own. Chief's is
  # a git repository, because a harness run needs a git work tree.
  #
  #   claude          - the flavor wrapper, which rewrites ~/.claude on launch
  #   claudeUnwrapped - the binary the wrapper execs
  #   ghToken         - path to the bot's GitHub token, exported for `gh`
  #   lockSeconds     - how long to wait for another writer of the shared setup
  #
  # Every server launches through the same wrapper and the wrapper rewrites
  # shared files, so concurrent starts would race. The wrapper therefore runs
  # once under a lock with --version, and the server is started from the
  # unwrapped binary the wrapper would have exec'd.

  mkRemoteControl =
    {
      claude,
      claudeUnwrapped,
      ghToken,
      label,
      lockSeconds ? setupLockSeconds,
    }:
    let
      settings = lib.toShellVars {
        server_label = label;
        claude_bin = lib.getExe claude;
        claude_unwrapped = lib.getExe claudeUnwrapped;
        gh_token_file = ghToken;
        lock_seconds = lockSeconds;
      };
      # home <name> <make-dir command>: serves ~/<name>, which the command makes,
      # or leaves as it is when it exists.
      home =
        name: makeDir:
        launcher "factory-rc-${name}" ''
          main() {
            local dir="$HOME/${name}"
            ${makeDir} "$dir"
            serve "$dir" ${name} ${lib.escapeShellArgs remoteControlArgs.home}
          }
        '';
      launcher =
        name: text:
        shellCheck.writeShellApplication {
          inherit name;
          runtimeInputs = [
            pkgs.jq
            pkgs.flock
            pkgs.git
          ];
          text = lib.concatLines [
            text
            settings
            (fragment ./lock.sh)
            (fragment trustScript)
            (fragment ./serve.sh)
            ''main "$@"''
          ];
        };
    in
    {
      repo = launcher "factory-rc" ''
        remote_control_args=(${lib.escapeShellArgs remoteControlArgs.repo})
        ${fragment ./ctl/paths.sh}
        ${fragment ./factory-rc.sh}
      '';

      admin = home "admin" "mkdir -p";
      chief = home "chief" "git init --quiet";
    };

  # factory-apply-setup, the home activation's step: every apply writes what the
  # sessions share, so nothing waits for a server start. Sessions spawn from a
  # Remote Control server without going through the wrapper, so nothing else moves
  # the skill links off a farm factory-gc is about to collect. It fails when it
  # cannot write, so a failed Home Manager unit shows that the setup is old.
  #
  #   claude      - the flavor wrapper
  #   lockSeconds - how long to wait for another writer
  mkApplySetup =
    {
      claude,
      lockSeconds ? setupLockSeconds,
    }:
    shellCheck.writeShellApplication {
      name = "factory-apply-setup";
      runtimeInputs = [ pkgs.flock ];
      text = lib.concatLines [
        (lib.toShellVars {
          claude_bin = lib.getExe claude;
          lock_seconds = lockSeconds;
        })
        (fragment ./lock.sh)
        ''write_shared_setup "$claude_bin"''
      ];
    };

  # Remote Control flags, for a repository's server (`repo`) and for one of
  # homeServers (`home`). Both start sessions in auto mode. A repository's
  # sessions each get their own git worktree, so sessions in one repository
  # never edit the same files. Ten sessions per repository, so sessions left
  # open never block a new one: a live session measured about 0.5 GiB, and ten
  # fit the agents' memory budget of the large factory.
  remoteControlArgs = {
    repo = [
      "--spawn"
      "worktree"
      "--capacity"
      "10"
      "--permission-mode"
      "auto"
    ];
    home = [
      "--spawn"
      "same-dir"
      "--capacity"
      "2"
      "--permission-mode"
      "auto"
    ];
  };

  # The servers beside the repositories'. A name fixes the agent's home,
  # ~/<name>, and its unit, claude-rc-<name>.service.
  homeServers = [
    "admin"
    "chief"
  ];

  # The CLI the admin agent drives the box with, and the only thing its skills
  # call. Idempotent, except that a repeated bare `account switch` switches back;
  # see ctl/main.sh for the commands. systemctl, systemd-run, gh, nix and
  # nix-store come from PATH, like the launchers' systemctl: the unit and login
  # environments provide them, and the check substitutes doubles.
  #
  #   claudeUnwrapped - the client the sessions run
  #   claudeProcess  - the name of its process: how live agents are found, and
  #                    what a switch of accounts ends. No default, so that a
  #                    check cannot reach a real agent
  #   settingsUnit   - the systemd unit that applies the agents' settings
  #   opsStateDir    - where the root units record their results
  #   deployRepo     - owner/repo of this flake, which deploys are requested on
  #   deployWorkflow - the workflow file that requests them
  #   deployHost     - this factory's hostname, the workflow's `host` choice
  #   profile        - the system profile
  #   currentSystem  - the running system
  #   waitAttempts   - looks at a deploy before wait-deploy gives up
  #   waitSeconds    - the time between two of those looks
  #   lockSeconds    - how long a switch of accounts waits for a writer of the
  #                    shared setup
  mkCtl =
    {
      claudeUnwrapped,
      claudeProcess,
      settingsUnit,
      opsStateDir,
      deployRepo,
      deployWorkflow,
      deployHost,
      profile ? systemProfile,
      currentSystem ? runningSystem,
      waitAttempts ? 240,
      waitSeconds ? 15,
      lockSeconds ? setupLockSeconds,
      gcrootsAuto ? "/nix/var/nix/gcroots/auto",
      tmpDir ? "/tmp",
    }:
    let
      settings = lib.toShellVars {
        home_servers = homeServers;
        deploy_repo = deployRepo;
        deploy_workflow = deployWorkflow;
        deploy_host = deployHost;
        system_profile = profile;
        current_system = currentSystem;
        wait_attempts = waitAttempts;
        wait_seconds = waitSeconds;
        lock_seconds = lockSeconds;
        claude_process = claudeProcess;
        settings_unit = settingsUnit;
        accounts_dir = accountsDir;
        gcroots_auto = gcrootsAuto;
        ops_state_dir = opsStateDir;
        tmp_dir = tmpDir;
        disk_plan = lib.getExe diskPlan;
      };
      ctlFragments = [
        ./ctl/paths.sh
        ./ctl/lib.sh
        ./ctl/repo.sh
        ./lock.sh
        trustScript
        ./ctl/account.sh
        ./ctl/sessions.sh
        ./space.sh
        ./ctl/status.sh
        ./ctl/disk.sh
        ./ctl/ops.sh
        ./system-ref.sh
        ./ctl/wait-deploy.sh
        ./ctl/memory.sh
        ./ctl/main.sh
      ];
    in
    shellCheck.writeShellApplication {
      name = "factory-ctl";
      # Only for the build to depend on it.
      derivationArgs.processNameCheck = processNameCheck claudeUnwrapped claudeProcess;
      runtimeInputs = with pkgs; [
        coreutils
        findutils
        gawk
        gnugrep
        gnused
        git
        jq
        procps
        util-linux
      ];
      text = ''
        ${settings}
        ${lib.concatMapStrings fragment ctlFragments}
      '';
    };

  # Fails the build when no process of the client can have this name: factory-ctl
  # would then find no agent at all. The kernel keeps 15 characters of a name.
  processNameCheck =
    client: process:
    pkgs.runCommand "claude-process-name-check" { inherit client process; } ''
      [ -x "$client/bin/$process" ] || { echo "$client/bin has no program $process" >&2; exit 1; }
      [ "''${#process}" -le 15 ] || { echo "$process is longer than 15 characters" >&2; exit 1; }
      touch "$out"
    '';

  # The root side of deploys: polls this host's GitHub deployments, builds the
  # pending one if its commit is the tip of main, switches behind a health gate,
  # and checks that the agents' settings applied.
  # curl, nix, nix-env, tailscale and systemctl come from the unit's PATH.
  #
  #   repo          - owner/repo of this flake
  #   host          - the nixosConfigurations attribute to build
  #   environment   - the GitHub environment deployments are created for
  #   tokenFile     - a token that may read and write this repo's deployments
  #   stateDir      - where results are recorded, readable by the agent account
  #   profile       - the system profile
  #   currentSystem - the running system
  #   healthAttempts - health checks, 5s apart, before rolling back
  #   settingsUnit  - the systemd unit that applies the agents' settings
  mkDeploy =
    {
      repo,
      host,
      environment,
      tokenFile,
      stateDir,
      settingsUnit,
      profile ? systemProfile,
      currentSystem ? runningSystem,
      healthAttempts ? 18,
    }:
    rootScript "factory-deploy"
      {
        inherit
          repo
          host
          environment
          profile
          ;
        token_file = tokenFile;
        state_dir = stateDir;
        current_system = currentSystem;
        health_attempts = healthAttempts;
        settings_unit = settingsUnit;
      }
      [
        ./ops/state.sh
        ./system-ref.sh
        ./ops/deploy.sh
      ];

  # rollback | reboot | poweroff | gc, run as root by fixed units.
  mkMaintenance =
    {
      stateDir,
      profile ? systemProfile,
      gcrootsAuto ? "/nix/var/nix/gcroots/auto",
      tmpDir ? "/tmp",
      homesDir ? "/home",
      uptimeFile ? "/proc/uptime",
      setpriv ? lib.getExe' pkgs.util-linux "setpriv",
    }:
    rootScript "factory-maintenance"
      {
        inherit profile setpriv;
        state_dir = stateDir;
        gcroots_auto = gcrootsAuto;
        tmp_dir = tmpDir;
        homes_dir = homesDir;
        uptime_file = uptimeFile;
        disk_plan = lib.getExe diskPlan;
      }
      [
        ./space.sh
        ./ops/state.sh
        ./ops/maintenance.sh
      ];

  rootScript =
    name: settings: fragments:
    shellCheck.writeShellApplication {
      inherit name;
      runtimeInputs = with pkgs; [
        coreutils
        findutils
        gnused
        jq
        util-linux
      ];
      text = ''
        ${lib.toShellVars settings}
        ${lib.concatMapStrings fragment fragments}
      '';
    };

  # Starts factory-gc when less than `gcBelowFreePercent` of / is free. Strict
  # mode here makes a failed reading a failed run rather than a silent pass; df,
  # tail and systemctl come from the unit's PATH.
  mkGcOnPressure =
    { gcBelowFreePercent }:
    shellCheck.writeShellApplication {
      name = "factory-gc-on-pressure";
      text = ''
        ${lib.toShellVars { gc_below_free_percent = gcBelowFreePercent; }}
        ${fragment ./ops/gc-on-pressure.sh}
      '';
    };

  # The admin agent's project: instructions, permissions and skills, rendered
  # into ~/admin by modules/home/factory/admin.nix. Project-scoped on purpose:
  # the flavor wrapper relinks ~/.claude/skills for every agent of this
  # account, so skills there would reach the repository agents too.
  admin = {
    instructions = ./admin/CLAUDE.md;
    settings = pkgs.writeText "admin-settings.json" (
      builtins.toJSON {
        permissions.allow = [
          "Bash(factory-ctl)"
          "Bash(factory-ctl *)"
        ];
      }
    );
    skills = lib.mapAttrs (name: _: ./admin/skills + "/${name}") (
      lib.filterAttrs (_: type: type == "directory") (builtins.readDir ./admin/skills)
    );
  };

  # Chief's project, rendered into ~/chief by modules/home/factory/chief.nix.
  # The allow rules live here and not in the managed settings, so no other
  # folder gets them. A trailing ` *` also matches the bare command. A rule
  # cannot hold an argument to one commit, so `wait-deploy` only reads and
  # takes nothing but a full sha.
  chief = {
    job = chiefJob;
    instructions = pkgs.writeText "chief-CLAUDE.md" ''
      # Chief

      This folder is chief's home. You are chief: the owner's one session that
      manages their other agents. The folder is a local git repository with no
      remote, and the work happens in the repositories under `~/repos`.

      ## Your job

      The owner asked you for this as your standing job. Do it without asking again:

      ${chiefJob}
      ${builtins.readFile ./chief/guide.md}'';
    settings = pkgs.writeText "chief-settings.json" (
      builtins.toJSON {
        permissions.allow = [
          "Bash(chief *)"
          "Bash(factory-ctl wait-deploy *)"
        ];
      }
    );
  };

  # Boot: clones the declared repositories that are missing and starts every
  # enabled one.
  #
  #   repos - attrset of directory name -> clone URL
  mkBoot =
    ctl: repos:
    let
      args = lib.escapeShellArgs (
        lib.concatLists (
          lib.mapAttrsToList (name: url: [
            name
            url
          ]) repos
        )
      );
    in
    shellCheck.writeShellApplication {
      name = "factory-boot";
      text = ''
        exec ${lib.getExe ctl} boot ${args}
      '';
    };

  # nftables table that keeps the agent account (`uid`) away from everything
  # private while leaving the internet open: the tailnet, private networks and
  # the cloud metadata service. Matching the uid covers every process the
  # account runs, whether Remote Control started it or a shell did. Replies on
  # connections someone else opened pass, which keeps app previews working.
  mkEgressRules = uid: ''
    chain output {
      type filter hook output priority filter; policy accept;

      meta skuid != ${toString uid} accept
      ct state established,related accept

      # 100.64.0.0/10 - the tailnet (CGNAT range), including MagicDNS
      # 169.254.0.0/16 - link-local, including the metadata service
      ip daddr { 10.0.0.0/8, 100.64.0.0/10, 169.254.0.0/16, 172.16.0.0/12, 192.168.0.0/16 } reject

      # fc00::/7 - unique local, including the tailnet's fd7a:115c:a1e0::/48
      ip6 daddr { fc00::/7, fe80::/10 } reject
    }
  '';
in
{
  # What every factory Claude Code session adds: skills and agent prose.
  profile = mkProfile (import ./profile/profile.nix { inherit mkFragment mkInstructions; });

  inherit
    managedSettings
    managedSettingsValue
    apkServe
    remoteControlArgs
    mkRemoteControl
    mkApplySetup
    mkCtl
    mkBoot
    mkDeploy
    mkMaintenance
    mkGcOnPressure
    admin
    chief
    mkEgressRules
    ;

  shellTests = import ./check.nix {
    inherit
      pkgs
      lib
      shellCheck
      trustScript
      deny
      mkSkillsCheck
      mkProfile
      mkFragment
      mkInstructions
      ;
  };
}
