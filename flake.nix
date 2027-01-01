{
  description = "NixOS & dev-shell configuration";

  inputs = {
    # Tracks the *darwin* channel branch, not nixos-26.05. Both fast-forward
    # along release-26.05, but different Hydra jobsets advance them: the
    # NixOS/Linux one advances nixos-26.05, the darwin one advances
    # nixpkgs-26.05-darwin. A rev on nixos-26.05 is only guaranteed to have
    # *Linux* binaries in cache.nixos.org; darwin coverage is incidental, and a
    # miss means building Swift and .NET from source for hours.
    # See docs/adr/0004-darwin-tracks-the-darwin-channel.md before repointing
    # this, and docs/NON-DARWIN-NIXOS-ISSUES.md for what it costs lenovo-old.
    nixpkgs.url = "github:NixOS/nixpkgs/nixpkgs-26.05-darwin";
    nixvim = {
      url = "github:nix-community/nixvim/nixos-26.11";
      inputs.nixpkgs.follows = "nixpkgs";
    };
    disko = {
      url = "github:nix-community/disko";
      inputs.nixpkgs.follows = "nixpkgs";
    };
    sops-nix = {
      url = "github:Mic92/sops-nix";
      inputs.nixpkgs.follows = "nixpkgs";
    };
    home-manager = {
      url = "github:nix-community/home-manager/release-26.11";
      inputs.nixpkgs.follows = "nixpkgs";
    };
    lanzaboote = {
      url = "github:nix-community/lanzaboote/v1.0.0";
      inputs.nixpkgs.follows = "nixpkgs";
    };
    nix-darwin = {
      url = "github:nix-darwin/nix-darwin/nix-darwin-26.11";
      inputs.nixpkgs.follows = "nixpkgs";
    };
    # A second nixpkgs, read by adapters/elixir.nix for Expert and
    # adapters/lean.nix for Lean, and by nothing else. 26.05 ships Expert
    # 0.1.5, and 0.2 is the one whose references and call hierarchy work across
    # an umbrella. The Mathlib of 26.05 is not in cache.nixos.org.
    # nixpkgs-unstable, not nixos-unstable, for the reason ADR 0004 gives: the
    # darwin jobset gates it, so its darwin binaries are cached. Nothing
    # follows it.
    nixpkgs-unstable.url = "github:NixOS/nixpkgs/nixpkgs-unstable";
    herdr = {
      url = "github:ogulcancelik/herdr";
      inputs.nixpkgs.follows = "nixpkgs";
    };
    # Deslop, the architecture linter `just check` runs. Its own flake packages
    # the prebuilt release binaries. See
    # docs/adr/0008-deslop-enforces-the-architecture.md.
    deslop = {
      url = "github:Ivy-Apps/deslop";
      inputs.nixpkgs.follows = "nixpkgs";
    };
    # Kategory, the agent harness: the agents, Claude Code and OpenCode
    # configs and their helpers. It shares these three inputs, so following
    # them keeps one nixpkgs. Its other inputs stay on its own lock, which picks
    # the Claude Code version kategory tested. adapters/kategory.nix binds its
    # internal paths.
    kategory = {
      url = "github:Ivy-Apps/kategory";
      inputs = {
        nixpkgs.follows = "nixpkgs";
        deslop.follows = "deslop";
        home-manager.follows = "home-manager";
      };
    };
  };

  outputs =
    { self, ... }@inputs:
    let
      lib = import ./lib {
        inherit inputs;
        root = self;
      };

      # Every software factory, by hostname, with the platform it runs on
      # (lib.mkNixosServer). The deploy workflow's host choice is the only
      # other list of them, held to this one by checks.factory-deploy-hosts.
      factories = {
        software-factory = "hetzner";
        software-factory-lenovo = "thinkpad-t15p";
      };
    in
    {
      # `nix fmt` - treefmt, the one door to every formatter.
      formatter = lib.forAllSystems (
        pkgs: (import ./adapters/kategory.nix { inherit inputs pkgs; }).formatter
      );

      # `nix flake check` (run by `just check` in CI) validates this repository's
      # SKILL.md files, the Neovim TypeScript server routing and search config,
      # and the hosts' factory hardening. The `<tech>-<kind>` checks at the end
      # are the groups `just tech <tech>` builds, each with no host evaluation;
      # CI builds this set on aarch64-linux (`check`) and x86_64-linux
      # (`checks-x86_64`). The harness's own checks run in kategory.
      checks = lib.forAllSystems (
        pkgs:
        let
          k = import ./adapters/kategory.nix { inherit inputs pkgs; };
          agents = inputs.kategory.lib.agents { inherit pkgs; };
          # Every Neovim check shares one build of the real editor. nvim-lean
          # adds a second one, with touch.nix.
          nvimChecks = import ./programs/nvim/check.nix {
            inherit pkgs inputs;
            root = self;
            expert =
              (import ./adapters/elixir.nix {
                inherit inputs pkgs;
                root = self;
              }).lsp;
            kotlinLsp = (import ./adapters/kotlin.nix { inherit inputs pkgs; }).lsp;
            inherit typos;
          };
          typos = import ./adapters/typos.nix { inherit inputs pkgs; };
        in
        {
          # This repository's .claude/skills: frontmatter present, name matches
          # the directory, description within the Agent Skills limit.
          skills = agents.skills.mkCheck (
            pkgs.lib.mapAttrs (name: _: ./.claude/skills + "/${name}") (
              pkgs.lib.filterAttrs (_: type: type == "directory") (builtins.readDir ./.claude/skills)
            )
          );

          # Which TypeScript language server claims a project root - vtsls for
          # the tsserver era, `tsc --lsp` for TypeScript 7 - against fixture
          # roots in a real headless Neovim.
          nvim-typescript = nvimChecks.typescript;

          # That the snacks.picker grep config survives nixvim's freeform
          # `settings` into Lua, and that every content-search key dispatches
          # to it. `plugins.snacks.settings` types no picker options, so a
          # misspelled key would otherwise ship silently.
          nvim-search = nvimChecks.search;

          # That a .py file gets basedpyright and ruff running nixpkgs' binaries,
          # ruff's hover and basedpyright's organize imports off, ruff as its
          # formatter, and that <leader>tt runs `pytest <file>`.
          nvim-python = nvimChecks.python;

          # That a .lean file keeps its infoview below the code at every size,
          # types symbols, indents, quits like any other file and shares one
          # server with the Nix store, driven by keys in a real terminal UI
          # against a fake server. And that with touch.nix a tap applies a
          # completion item or a "Try this", and edits nothing anywhere else.
          nvim-lean = nvimChecks.lean;

          # Spell check. Pinned to the locked nixpkgs deliberately: typos' dictionary
          # is its product and grows with every release, so a floating version could
          # turn CI red with no change to this repo. Sees only the committed
          # `.typos.toml`, never the private global allowlist.
          typos = typos.mkCheck self;

          # That the deploy workflow's host options (`all`, then every factory)
          # and its FACTORIES list are `factories` above.
          factory-deploy-hosts =
            pkgs.runCommand "factory-deploy-hosts" { nativeBuildInputs = [ pkgs.yq-go ]; }
              ''
                workflow=${./.github/workflows/deploy-factory.yml}
                options=$(yq -o=json -I=0 '.on.workflow_dispatch.inputs.host.options' "$workflow")
                all=$(yq '.jobs.request.env.FACTORIES' "$workflow")
                [ "$options" = '${
                  builtins.toJSON ([ "all" ] ++ builtins.attrNames factories)
                }' ] && [ "$all" = '${toString (builtins.attrNames factories)}' ] || { echo "ERROR: deploy-factory.yml's host options or FACTORIES differ from factories in flake.nix" >&2; exit 1; }
                touch "$out"
              '';

          # That the CI jobs which only query substituters list the caches of
          # lib/caches.nix, or a cache guard reports false misses. Lines other
          # than these two are the workflow's own.
          cache-guard-substituters =
            let
              caches = builtins.attrValues (import ./lib/caches.nix);
              expected = ''
                extra-substituters = ${toString (map (c: c.url) caches)}
                extra-trusted-public-keys = ${toString (map (c: c.key) caches)}'';
            in
            pkgs.runCommand "cache-guard-substituters" { nativeBuildInputs = [ pkgs.yq-go ]; } ''
              mirrors() {
                got=$(yq '.jobs."'"$2"'".steps[] | select(.uses | test("^cachix/install-nix-action@")) | .with.extra_nix_config' "$1" \
                  | grep -E '^extra-(substituters|trusted-public-keys) ' || true)
                [ "$got" = ${pkgs.lib.escapeShellArg expected} ] || { echo "ERROR: $1 job $2's extra_nix_config differs from lib/caches.nix" >&2; exit 1; }
              }
              mirrors ${./.github/workflows/check.yml} cache-guard-aarch64-darwin
              mirrors ${./.github/workflows/check.yml} cache-guard-x86_64-linux
              touch "$out"
            '';

          # That a host declaring a secret its sops file lacks fails
          # evaluation, against a fixture sops file.
          secrets-missing-key = import ./modules/secrets-check { inherit pkgs; };

          # That the GHCi scope and slice names agree across three files that
          # build apart: kategory's ghcid.sh starts a ghcid-<escaped dir> scope
          # in ghci.slice, the factory's ctl/memory.sh finds and stops it, and
          # the factory's home module defines the slice.
          ghci-scope-names = pkgs.runCommand "ghci-scope-names" { } ''
            has() { grep -qF -- "$2" "$1" || { echo "ERROR: $1 lacks: $2" >&2; exit 1; }; }
            has ${k.ghcidScript} '--unit="ghcid-$(systemd-escape --path "$PWD")"'
            has ${k.ghcidScript} '--slice=ghci.slice'
            has ${./programs/software-factory/ctl/memory.sh} 'unit="ghcid-$(systemd-escape --path "$1")"'
            has ${./programs/software-factory/ctl/memory.sh} 'stop ghci.slice'
            has ${./modules/home/factory/claude-factory.nix} 'slices.ghci = {'
            touch "$out"
          '';

          # Static analysis of .github/: pinned actions, token permissions,
          # credential persistence. Offline, against `.github/zizmor.yml`.
          zizmor = k.zizmorCheck {
            inherit pkgs;
            src = self;
          };

          # Markdown links to a missing file or #anchor fail the build.
          # --offline: local links only, so the sandbox needs no network.
          # --include-fragments: #anchor targets must exist.
          # --hidden: scan .claude/ and .github/ too.
          # cacert: lychee builds its HTTP client even offline, and that needs
          # CA certificates.
          links =
            pkgs.runCommand "links-check"
              {
                nativeBuildInputs = [
                  pkgs.lychee
                  pkgs.cacert
                ];
              }
              ''
                cd ${self}
                lychee --offline --include-fragments --hidden .
                touch "$out"
              '';
        }
        # That a .kt file gets kotlin_lsp running the binary programs/kotlin
        # packages, ktlint as its formatter, and that <leader>tt runs
        # `./gradlew test` in a Gradle project. Only where a kotlin-lsp release
        # is pinned.
        // pkgs.lib.optionalAttrs (nvimChecks ? kotlin) { nvim-kotlin = nvimChecks.kotlin; }
        # That an Elixir file gets Expert running the binary adapters/elixir.nix
        # picks, rooted at the umbrella, that <leader>gd and references resolve
        # across umbrella apps against the real server, and the navigation
        # keys. aarch64-darwin only.
        // pkgs.lib.optionalAttrs (nvimChecks ? elixir) { nvim-elixir = nvimChecks.elixir; }
        # `<factory>-activation`: that the factory's home activation writes the
        # shared setup, or a deploy leaves the sessions on the old one.
        # And the hardening only a host shows: the deploy token readable by
        # root alone, and NoNewPrivileges on the Remote Control units. And the
        # token-usage listener: its unit exists, and each Remote Control unit
        # wants it and starts after it. And what `chief merge` needs: `chief` in
        # the agent's profile and one login in the approver file.
        # The only checks that evaluate a host, so `just quick-check` pays for
        # them.
        // pkgs.lib.optionalAttrs pkgs.stdenv.isLinux (
          pkgs.lib.mapAttrs' (
            host: _:
            let
              inherit (self.nixosConfigurations.${host}) config;
              factory = config.home-manager.users.factory;
              rcUnits = [
                "claude-rc@"
                "claude-rc-admin"
                "claude-rc-chief"
              ];
              listener = "state-listener.service";
            in
            pkgs.lib.nameValuePair "${host}-activation" (
              assert pkgs.lib.hasInfix "factory-apply-setup" factory.home.activation.applyClaudeSetup.data;
              assert pkgs.lib.assertMsg (
                config.sops.secrets.factory-deploy-token.owner == "root"
              ) "${host}: the deploy token must be root-only";
              assert pkgs.lib.assertMsg (pkgs.lib.all (
                unit: factory.systemd.user.services.${unit}.Service.NoNewPrivileges
              ) rcUnits) "${host}: the Remote Control units must set NoNewPrivileges";
              assert pkgs.lib.assertMsg (
                factory.systemd.user.services ? state-listener
              ) "${host}: the factory must run the state-listener user unit";
              assert pkgs.lib.assertMsg (pkgs.lib.all (
                unit:
                let
                  inherit (factory.systemd.user.services.${unit}) Unit;
                in
                pkgs.lib.elem listener (Unit.Wants or [ ]) && pkgs.lib.elem listener (Unit.After or [ ])
              ) rcUnits) "${host}: the Remote Control units must want and start after ${listener}";
              assert pkgs.lib.assertMsg (pkgs.lib.any (
                package: pkgs.lib.getName package == "chief"
              ) factory.home.packages) "${host}: chief must be on the agent's PATH";
              assert pkgs.lib.assertMsg (
                builtins.match "[[:alnum:]-]+\n" config.environment.etc."kategory/approver".text != null
              ) "${host}: /etc/kategory/approver must hold one GitHub login";
              pkgs.emptyFile
            )
          ) factories
        )
        # The tech-check groups: kategory's shell and python groups over this
        # repository, and its own lua group. They still build harness pieces
        # from kategory: shell-embedded lints the Claude flavors, python-tests
        # runs with the harness env kategory's python.nix sets.
        // (
          let
            softwareFactory = import ./adapters/software-factory.nix { inherit inputs pkgs; };
            claude = inputs.kategory.lib.claude-code {
              inherit pkgs;
              profiles.factory = [ softwareFactory.profile ];
            };
            harnessDryRun = inputs.kategory.lib.harness-dry-run { inherit pkgs; };
            yubikey = import ./adapters/yubikey-touch-sound.nix {
              inherit inputs pkgs;
              inherit (pkgs) lib;
              noTouchSigning = true;
            };
            shell = k.shellChecks {
              inherit pkgs claude harnessDryRun;
              inherit (agents) state;
              # A path literal, not `self`: fileset refuses a store path string.
              root = ./.;
              # yubikey's private scripts are reached through references, which
              # is why those build for real.
              extraEmbedded = [
                (import ./adapters/handy.nix { inherit inputs pkgs; }).apply
                yubikey.ssh
                yubikey.sshKeygen
              ]
              # Needs systemd.
              ++
                pkgs.lib.optional pkgs.stdenv.isLinux
                  (import ./adapters/lean.nix { inherit inputs pkgs; }).lean-play;
              ownSuites = [ ./programs/software-factory ];
            };
          in
          shell
          # Linux only, as kategory's shell-script-tests is.
          // pkgs.lib.optionalAttrs pkgs.stdenv.isLinux {
            # handy's apply.bats runs the real keyed-json-update, which lives
            # in kategory, so no file of this repository can reach it.
            shell-script-tests = shell.shell-script-tests.overrideAttrs (old: {
              nativeBuildInputs = old.nativeBuildInputs ++ [ k.keyedJsonUpdate ];
            });
            # The software factory's Claude policy (billing and permission
            # mode), its scripts through their bats suites against a real git,
            # and its egress rules through `nft --check`. It evaluates no host.
            # Linux only, like the factory: darwin's procps has no pgrep, which
            # factory-ctl needs.
            shell-tests = softwareFactory.shellTests;
          }
          // k.pythonChecks {
            inherit pkgs claude;
            inherit (agents) guards state;
            # Only its hook adapter, which needs no OpenCode package.
            opencode = inputs.kategory.lib.opencode { inherit pkgs; };
            # Only its fake gh, which needs no Claude Code.
            fakeGh = harnessDryRun.gh;
            root = ./.;
            # test_cache_check.py runs the real denylist.
            extraFiles = [ ./just/cache-check/expensive-builds.deny ];
          }
          // import ./programs/tech-checks/lua.nix {
            inherit pkgs typos;
            nvimModules = [
              ./programs/nvim
              ./programs/nvim/touch.nix
            ];
          }
        )
      );

      # `factories` for the just recipes, which validate a host against it.
      lib = { inherit factories; };

      devShells = lib.forAllSystems (pkgs: {
        default = import ./shells/default.nix { inherit pkgs inputs; };
        nixos-install = import ./shells/nixos-install.nix { inherit pkgs inputs self; };
        darwin-install = import ./shells/darwin-install.nix { inherit pkgs inputs self; };
      });

      nixosConfigurations = {
        lenovo-old = lib.mkNixosSystem "lenovo-old" "x86_64-linux" { hardware = "thinkpad-t15p"; };
        # next-host = lib.mkNixosSystem "next-host" "x86_64-linux" { };
      }
      // builtins.mapAttrs (
        host: platform: lib.mkNixosServer host "x86_64-linux" { inherit platform; }
      ) factories;

      darwinConfigurations = {
        macos-main = lib.mkDarwinSystem "macos-main" "aarch64-darwin" { };
        macos-work = lib.mkDarwinSystem "macos-work" "aarch64-darwin" { };
      };
    };
}
