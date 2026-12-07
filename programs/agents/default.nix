{
  pkgs,
  lib ? pkgs.lib,
  externalSrcs ? { },
  # The /qa skill's runtime package, put on PATH by the base profile.
  qa,
  # programs/haskell, whose mkPackage gives the kernel its dev tooling. An
  # argument: its scripts' shell-check is not the agent frontend's to reach.
  haskell,
  # programs/shell-check, which builds the agents' own scripts. An argument for
  # the same reason as `haskell`.
  shellCheck,
  # name -> decrypted-file path, for the secrets THIS host provides. Paths only,
  # never values. A server or secret file whose secret is absent is dropped.
  secrets ? { },
  ...
}:

let
  instructionsLib = import ./lib/instructions.nix { inherit pkgs lib; };
  inherit (instructionsLib) mkFragment mkInstructions;
  mcpLib = import ./lib/mcp.nix { inherit pkgs lib; };
  mcpCatalog = import ./mcp { inherit (mcpLib) mkLocal mkRemote; };
  profileLib = import ./lib/profile.nix {
    inherit pkgs lib;
    instructions = instructionsLib;
    skillNames = skills.names;
    selectServers = mcpLib.selectServers mcpCatalog;
    serverNames = lib.attrNames mcpCatalog;
  };
  targets = import ./lib/targets.nix { inherit pkgs lib; };
  hooks = import ./hooks {
    inherit pkgs lib;
    packages = { inherit state guards; };
  };
  # The guards, hook programs the base profile lists (hooks/guards).
  guards = import ./hooks/guards {
    inherit pkgs;
    agentHook = hooks.module;
  };
  dedupLib = import ./lib/passes/dedup.nix {
    inherit pkgs lib;
    instructions = instructionsLib;
  };
  modesLib = import ./lib/passes/modes.nix {
    inherit pkgs lib;
    roots = [
      ./skills/custom
      ./roles
      ./instructions
    ];
    rendered = lib.attrValues fuelSkills;
  };
  # Each Fuel role's SKILL.md or role.md, by its `state render fuel --role`
  # name: the file pastes that role's rows, and kernel/rendered.nix holds them
  # equal.
  # Literal file paths, so deslop can resolve each one.
  fuelSkills = {
    engineer = ./skills/custom/engineer/SKILL.md;
    "10x" = ./skills/custom/10x-engineer/SKILL.md;
    architect = ./skills/custom/architect/SKILL.md;
    review-lead = ./roles/review-lead/role.md;
    researcher = ./roles/researcher/role.md;
    refactorer = ./roles/refactorer/role.md;
  };
  sectionsLib = import ./lib/passes/sections.nix {
    inherit pkgs lib;
    roots = [
      ./roles
      ./skills
      ./instructions
      ./profiles
      ./flows/steps.nix
    ];
    allowed = [
      {
        file = ./skills/custom/10x-engineer/references/brief.md;
        phrase = "the stop rule paragraph from `## The stop rule` in ~/.claude/skills/engineer/references/blockers.md";
        task = "p14";
      }
    ];
  };
  # Each profile's readers may read base's skills and its own. The shared
  # prose runs in every flavor, so it is base's reader: its fragments,
  # topics.engineering's source included, live under these folders.
  skillReadsLib = import ./lib/passes/skill-reads.nix {
    inherit pkgs lib;
    profiles = lib.mapAttrsToList (
      name: profile:
      let
        dirs = map (skill: skills.all.${skill});
        own = lib.subtractLists profiles.base.skills profile.skills;
        inherit (profile.instructions) forAll forLead forRole;
      in
      {
        profile = name;
        installed = profiles.base.skills ++ own;
        readers =
          if name == "base" then
            [
              ./instructions
              ./roles
              ./flows
            ]
            ++ dirs profile.skills
          else
            map (fragment: fragment.file) (forAll ++ forLead ++ forRole) ++ dirs own;
      }
    ) profiles;
  };
  glossaryLib = import ./lib/passes/glossary.nix {
    inherit pkgs lib;
    file = ./instructions/topics/glossary.md;
    # The terms briefs and flows use without saying what they mean.
    seeds = [
      "brief"
      "slice"
      "pick"
      "gather"
      "packet"
      "R0"
      "V0"
      "S0"
      "hand-back"
      "line 1"
      "caller"
      "step"
      "run"
      "lead"
      "finding"
      "tier"
      "profile"
    ];
  };
  ownedLib =
    let
      inherit (guards) limits;
      # Each rule's fingerprint phrases, named once for its rule and its
      # allowlist entries; the guard limits' phrases follow limits.nix.
      phrase = {
        handbackWords = "about 250 words";
        handbackCap = "never over 300";
        checkHandback = "past about ${toString (limits.checkHandbackTokens / 1000)}k tokens";
        longCheck = "over about ${toString limits.longCheckMinutes} minutes";
        gitShow = "`git show <ref>:";
        readCap = "up to ${toString (limits.readBytes / 1024)}KB";
        recordGap = "state record gap";
        ciWait = "`pr-ci-wait <url>`";
        blocksMerge = "blocks the merge";
        fakeProof = "fake proof";
        delegated = "delegated";
        repoRules = "ours fill the gaps";
      };
    in
    import ./lib/passes/owned.nix {
      inherit pkgs lib;
      roots = [
        ./skills/custom
        ./roles
        ./instructions
        ./profiles
      ];
      code = [
        ./kernel/src
        ./kernel/app
      ];
      rules = [
        {
          owner = ./roles/shared/common.md;
          phrases = [
            phrase.handbackWords
            phrase.handbackCap
            phrase.checkHandback
            phrase.longCheck
          ];
        }
        {
          owner = ./instructions/topics/engineering.md;
          phrases = [
            phrase.gitShow
            phrase.readCap
          ];
        }
        {
          owner = ./instructions/topics/state-lead.md;
          phrases = [ phrase.recordGap ];
        }
        {
          owner = ./instructions/lead.md;
          phrases = [ phrase.ciWait ];
        }
        {
          owner = ./instructions/agent.md;
          phrases = [ phrase.repoRules ];
        }
        {
          owner = ./roles/shared/bar.md;
          phrases = [
            phrase.blocksMerge
            phrase.fakeProof
          ];
        }
        {
          # #360's no_delegated_word, law Principal-blind: a flow never
          # branches on who started its run, so neither the kernel nor the
          # text that drives it names a delegated mode.
          owner = null;
          phrases = [ phrase.delegated ];
        }
      ];
      # Restatements in files a later #612 task rewrites; that task drops its
      # entries, and a stale one throws.
      allowed = [
        {
          file = ./skills/custom/10x-engineer/references/brief.md;
          phrases = [
            phrase.handbackWords
            phrase.handbackCap
          ];
          task = "p14";
        }
        {
          file = ./skills/custom/android/SKILL.md;
          phrases = [ phrase.longCheck ];
          task = "p10";
        }
        {
          file = ./skills/custom/architect/SKILL.md;
          phrases = [ phrase.gitShow ];
          task = "p12";
        }
      ];
    };
  budget = import ./lib/passes/budget.nix {
    inherit pkgs lib roles;
    inherit (instructionsLib) renderRole empty;
    skills = skills.all;
  };

  topic =
    file:
    mkFragment {
      layer = "topic";
      inherit file;
    };
  topics = {
    # replaceVars fails the build on a placeholder left over. tests.md is copied
    # alone, else the path would hold the whole repository's source. A string,
    # not the derivation: the checks deepSeq every fragment, and deepSeq on a
    # derivation walks all of nixpkgs.
    engineering = topic "${pkgs.replaceVars ./instructions/topics/engineering.md {
      tests = builtins.path {
        path = ./instructions/topics/engineering/tests.md;
        name = "engineering-tests.md";
      };
    }}";
    fuel = topic ./instructions/topics/fuel.md;
    fuelLead = topic ./instructions/topics/fuel-lead.md;
    glossary = topic ./instructions/topics/glossary.md;
    stateLead = topic ./instructions/topics/state-lead.md;
  };

  skills = import ./skills { inherit pkgs lib externalSrcs; };
  roleLib = import ./lib/role.nix {
    inherit pkgs lib;
    skillNames = skills.names;
  };
  flows = import ./flows { inherit pkgs lib; };
  # A grep -E pattern for a path into the user's ~/.claude: the home directory
  # in any spelling, then `.claude` not followed by a name character, `-` or
  # `.`, so `.claude-kategory`, `.claude.json` and a project's own `.claude/`
  # do not match. Wider than any rewrite of those paths, so a form the rewrite
  # misses still hits.
  homePathPattern = ''(~|HOME\}?|home\(\))[]/", ]{1,5}\.claude([^-.[:alnum:]_]|$)'';
  # A check's shell function: `none <msg> <grep|rg> <args>` fails with <msg>
  # when the search prints a match. grep and rg exit 1 on no match and 2 on
  # an error, which must not pass either.
  noneSh = ''none() { msg=$1; shift; "$@" >&2 && { echo "$msg" >&2; exit 1; }; [ $? -eq 1 ] || exit 2; }'';
  deriveLib = import ./lib/derive.nix {
    inherit pkgs lib;
    inherit (roleLib) capabilities;
  };
  # The instruction fragments a step's `prose` names (flows/steps.nix).
  prose = {
    "shared/bar.md" = mkFragment {
      layer = "role";
      file = ./roles/shared/bar.md;
    };
    "shared/blockers.md" = mkFragment {
      layer = "role";
      file = ./roles/shared/blockers.md;
    };
    "shared/data-model.md" = mkFragment {
      layer = "role";
      file = ./roles/shared/data-model.md;
    };
    "shared/regressions.md" = mkFragment {
      layer = "role";
      file = ./roles/shared/regressions.md;
    };
    "shared/building.md" = mkFragment {
      layer = "role";
      file = ./roles/shared/building.md;
    };
    "shared/researching.md" = mkFragment {
      layer = "role";
      file = ./roles/shared/researching.md;
    };
    "topics/engineering.md" = topics.engineering;
    "topics/fuel.md" = topics.fuel;
    "topics/fuel-lead.md" = topics.fuelLead;
    "topics/glossary.md" = topics.glossary;
    "topics/state-lead.md" = topics.stateLead;
  };
  roles = import ./roles {
    inherit lib mkFragment prose;
    inherit (roleLib) mkRole discover;
    derived = deriveLib.derive flows.table;
  };
  # Each role's family, as the kernel reads it (lib/role.nix's `families`).
  families = roleLib.families roles;
  # `ctx`: the review diff in a cached folder, on PATH in every session.
  ctx = import ./ctx { inherit pkgs; };
  # `state` and `state-hook`: the flows' event log, advice and hooks (the
  # kernel), on PATH beside `ctx`.
  state = import ./kernel {
    inherit pkgs haskell;
    inherit (flows) steps;
    roles = pkgs.writeText "roles.json" (builtins.toJSON families);
    vocabulary = ./hooks/vocabulary.json;
    contextLimits = ./hooks/context.json;
  };
  # `vale-house`: vale with the house style for agent prose, on PATH beside `ctx`.
  vale-house = import ./vale { inherit pkgs; };
  # `pr-ci-wait`: the lead's CI wait on a PR, on PATH beside `ctx`.
  pr-ci-wait = import ./pr-ci-wait { inherit pkgs shellCheck; };
  profiles = import ./profiles {
    inherit (profileLib) mkProfile;
    inherit
      lib
      mkFragment
      mkInstructions
      topics
      qa
      ctx
      state
      vale-house
      pr-ci-wait
      ;
    inherit (pkgs) ast-grep;
  };

  # Law: every role's render holds roles/shared/common.md exactly once, and the
  # lead's render none of it. The base profile is in every setup, and no other
  # profile lists it.
  commonCheck =
    let
      inherit (profiles.base) instructions;
      common = toString ./roles/shared/common.md;
      held = files: lib.count (file: toString file == common) files;
      wrong = lib.filterAttrs (
        _: role: held (instructionsLib.renderRole instructions role.instructions) != 1
      ) roles;
    in
    assert lib.assertMsg (
      wrong == { }
    ) "common: these roles do not hold common.md exactly once: ${toString (lib.attrNames wrong)}";
    assert lib.assertMsg (
      held (instructionsLib.renderLead instructions) == 0
    ) "common: the lead's render holds common.md";
    pkgs.writeText "common-check" "";

  # A folded profile narrowed to what this host can run: servers whose secrets it
  # lacks dropped, secret names resolved to their paths. Its hook files become
  # each event's hooks in the order they run, seeing those secret files.
  forHost =
    profile:
    let
      secretFiles = mcpLib.provided secrets profile.secretFiles;
    in
    profile
    // {
      inherit secretFiles;
      mcp = mcpLib.availableServers secrets profile.mcp;
      hooks = hooks.eval { inherit secretFiles; } profile.hooks;
    };
in
{
  # The profiles, by name: the vendor-free part of each setup. A harness lists
  # the ones a setup gets and folds them with `fold`.
  #
  # Their instructions are only the content, rendered with `renderLead` and
  # `renderRole`. This layer deliberately knows nothing about where any agent
  # expects to find them, because the agents disagree on the file name and its
  # directory. Teaching this file one convention would make the shared layer
  # agent-shaped. Each agent program installs the path its own way instead. See
  # docs/adr/0002-agent-agnostic-configuration.md.
  inherit profiles;
  inherit (instructionsLib) renderLead renderRole;

  # Profiles appended in order, refused if the result still holds a duplicate,
  # then narrowed to this host's secrets: `mcp` and `secretFiles` hold paths,
  # `hooks` each event's hooks in order.
  fold = selected: forHost (dedupLib.dedup (profileLib.fold selected));

  # The skill catalog. Agent-agnostic because SKILL.md is a shared format.
  inherit skills;

  # The `ctx` and `state` commands, the ones the base profile's runtime puts on
  # PATH. The home profile installs `state` too, for any shell.
  inherit ctx state;

  # The kernel's Haskell package, whose build runs its test suite: the haskell
  # tech checks build and lint it.
  kernel = state.package;
  # Its dev shell, runners and lint check: programs/haskell's mkPackage.
  kernelDev = state.tooling;

  # The guards as they deploy, for the tests to run (hooks/guards).
  guards = {
    inherit (guards)
      read
      wait
      secret
      context
      sources
      ;
  };

  # The hooks a folded profile carries, for a backend: the `vocabulary` it maps,
  # the `manifest` its adapter hands the dispatcher, and that dispatcher, the
  # Python `module` agent_hook. See hooks/default.nix.
  hooks = { inherit (hooks) vocabulary manifest module; };

  # The subagent roles, by name, as records. Each agent program renders them its
  # own way.
  inherit roles;

  # What one setup places under $HOME, target path -> store path, combined
  # only through this fold: two sources for one target throw. See
  # lib/targets.nix.
  foldTargets = targets.fold;

  # The size budget every agent program shares: `sizes` to measure and their
  # `ceilings`. See lib/passes/budget.nix.
  inherit budget;

  # A grep -E pattern a path into the user's ~/.claude hits, for a backend
  # whose files live elsewhere to prove none is left: see `homePathPattern`.
  inherit homePathPattern;

  # Every build-time check over shared agent config, wired into `nix flake check`
  # as `checks.agents`.
  check = pkgs.linkFarm "agents-check" [
    {
      name = "skills";
      path = skills.check;
    }
    {
      # This repository's own skills: Claude Code loads them from the checkout,
      # so no install builds them.
      name = "repo-skills";
      path = skills.mkCheck (
        lib.mapAttrs (name: _: ../../.claude/skills + "/${name}") (
          lib.filterAttrs (_: type: type == "directory") (builtins.readDir ../../.claude/skills)
        )
      );
    }
    {
      name = "instructions";
      path = instructionsLib.check;
    }
    {
      name = "profiles";
      # Packages are left out: deepSeq on a derivation walks all of nixpkgs.
      path = builtins.deepSeq (lib.mapAttrs (
        _: profile: removeAttrs profile [ "runtime" ]
      ) profiles) profileLib.check;
    }
    {
      name = "dedup";
      path = dedupLib.check;
    }
    {
      name = "common";
      path = commonCheck;
    }
    {
      name = "modes";
      path = modesLib.check;
    }
    {
      name = "sections";
      path = sectionsLib.check;
    }
    {
      name = "skill-reads";
      path = skillReadsLib.check;
    }
    {
      name = "glossary";
      path = glossaryLib.check;
    }
    {
      name = "owned";
      path = ownedLib.check;
    }
    {
      name = "mcp";
      path = mcpLib.check;
    }
    {
      name = "targets";
      path = targets.check;
    }
    {
      name = "hooks";
      path = hooks.check;
    }
    {
      name = "roles";
      path = builtins.deepSeq roles (roleLib.check ./roles);
    }
    {
      name = "flows";
      path = flows.check;
    }
    {
      name = "vale";
      path = vale-house.check;
    }
    {
      name = "derived-roles";
      path = deriveLib.check {
        inherit (flows) table;
        inherit roles prose;
        golden = import ./roles/golden.nix;
      };
    }
    {
      name = "rendered";
      path = import ./kernel/rendered.nix {
        inherit pkgs state fuelSkills;
        engineer = ./skills/custom/engineer;
        tenX = ./skills/custom/10x-engineer;
        architect = ./skills/custom/architect;
        agent = ./instructions/agent.md;
        flows = ../../docs/harness/FLOWS.md;
      };
    }
    {
      # The families reach `state` with no environment of the caller's, as a
      # hook, a sandbox or a dry run calls it: `state roles` lists each.
      name = "state-roles";
      path = pkgs.runCommand "state-roles" { } ''
        env -i ${state}/bin/state roles > listed
        ${lib.concatStrings (
          lib.mapAttrsToList (name: family: ''
            grep -Fxq ${lib.escapeShellArg "${name} ${family}"} listed \
              || { echo "state roles lacks ${name} ${family}:" >&2; cat listed >&2; exit 1; }
          '') families
        )}
        touch "$out"
      '';
    }
    {
      # The kernel prints no ~/.claude path: what it prints never passes
      # through a backend's relocate.sh. Each fixture line must hit, or must
      # miss, `homePathPattern`. grep exits 1 on no line and 2 on an error,
      # which must not pass.
      name = "home-paths";
      path =
        let
          pattern = lib.escapeShellArg homePathPattern;
          hits = builtins.toFile "home-path-hits" (
            lib.concatLines [
              "read ~/.claude/skills/x/SKILL.md"
              "cat $HOME/.claude/agents/y.md"
              "cat \${HOME}/.claude/skills/x/SKILL.md"
              ''root = Path.home() / ".claude" / "projects"''
              ''root = os.path.join(os.environ["HOME"], ".claude", "projects")''
              "the dir ~/.claude"
            ]
          );
          misses = builtins.toFile "home-path-misses" (
            lib.concatLines [
              "see .claude/rules/x.md"
              "the login in ~/.claude.json"
              "read ~/.claude-kategory/skills/x/SKILL.md"
              "cat $HOME/.claude-kategory/agents/y.md"
              ''root = Path.home() / ".claude-kategory"''
              "a worktree in /repo/.claude/worktrees/w"
            ]
          );
        in
        pkgs.runCommand "home-paths" { } ''
          ${noneSh}
          none "home-paths: the lines above miss the home path pattern" grep -vE ${pattern} ${hits}
          none "home-paths: the lines above hit the home path pattern" grep -E ${pattern} ${misses}
          none "home-paths: the kernel prints the ~/.claude paths above" grep -rnoIE ${pattern} ${flows.steps} ${./kernel/src} ${./kernel/app} ${./kernel/hooks.nix}
          touch "$out"
        '';
    }
    {
      # Every `state note ...` or `state artifact ...` example in a code span
      # passes --tier, so an agent copying it never logs an untiered item. A
      # bare name (`state artifact`, `state note|ask`) has no argument and
      # misses. Multiline (-U), so a span wrapped onto the next line counts.
      name = "tier-examples";
      path = pkgs.runCommand "tier-examples" { nativeBuildInputs = [ pkgs.ripgrep ]; } ''
        ${noneSh}
        none "tier-examples: add --tier to the examples above" \
          rg -nUP '`state (note|artifact)\s(?!show)((?!--tier)[^`])*`' ${./skills} ${./instructions} ${./roles} ${./flows}
        touch "$out"
      '';
    }
  ];
}
