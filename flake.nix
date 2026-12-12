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
      url = "github:nix-community/nixvim/nixos-26.05";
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
      url = "github:nix-community/home-manager/release-26.05";
      inputs.nixpkgs.follows = "nixpkgs";
    };
    lanzaboote = {
      url = "github:nix-community/lanzaboote/v1.0.0";
      inputs.nixpkgs.follows = "nixpkgs";
    };
    nix-darwin = {
      url = "github:nix-darwin/nix-darwin/nix-darwin-26.05";
      inputs.nixpkgs.follows = "nixpkgs";
    };
    # Intentionally NOT following nixpkgs: llm-agents tracks nixpkgs-unstable
    # so we always get the latest claude-code release. flake.lock pins the rev.
    llm-agents.url = "github:numtide/llm-agents.nix";
    # A second nixpkgs, read by adapters/elixir.nix for Expert alone: 26.05
    # ships Expert 0.1.5, and 0.2 is the one whose references and call
    # hierarchy work across an umbrella. nixpkgs-unstable, not
    # nixos-unstable, for the reason ADR 0004 gives: the darwin jobset gates
    # it, so its darwin binaries are cached. Nothing follows it.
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
    # them keeps one nixpkgs and lets the harness build the same derivations
    # it builds in its own repo. adapters/kategory.nix binds its internal paths.
    kategory = {
      url = "github:Ivy-Apps/kategory";
      inputs = {
        nixpkgs.follows = "nixpkgs";
        llm-agents.follows = "llm-agents";
        deslop.follows = "deslop";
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
      formatter = lib.forAllSystems (pkgs: import ./programs/tech-checks/formatter.nix { inherit pkgs; });

      # `nix flake check` (run by `just check` in CI) validates every installed
      # SKILL.md - frontmatter present, name matches the directory, description
      # within the Agent Skills limit - the Claude Code MCP catalog logic, the
      # Neovim TypeScript server routing, the Neovim search config, and the
      # Playwright environment. The `<tech>-<kind>` checks at the end are the
      # groups `just tech <tech>` builds, each with no host evaluation; CI builds
      # this set on aarch64-linux (`check`) and x86_64-linux (`checks-x86_64`).
      checks = lib.forAllSystems (
        pkgs:
        let
          # Every Neovim check shares one build of the real editor.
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
          agents =
            (import ./adapters/agents.nix {
              inherit inputs pkgs;
              root = self;
            }).check;

          # The ~/.claude.json MCP structure and the secret file guard, against
          # synthetic servers and secret paths.
          claude-code = import ./programs/claude-code/check.nix { inherit pkgs; };

          # The real Claude Code configuration: no catalog skill hidden, and
          # every measured size under its committed ceiling.
          claude-config =
            (import ./adapters/claude-code.nix {
              inherit inputs pkgs;
              root = self;
            }).check;

          # That the Playwright environment given to agent sessions resolves
          # `require('playwright')` from an empty directory and finds Chromium,
          # which on Linux it also launches headless.
          playwright = import ./programs/playwright/check.nix { inherit pkgs; };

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

          # Spell check. Pinned to the locked nixpkgs deliberately: typos' dictionary
          # is its product and grows with every release, so a floating version could
          # turn CI red with no change to this repo. Sees only the committed
          # `.typos.toml`, never the private global allowlist.
          typos = (import ./programs/typos { inherit pkgs; }).mkCheck self;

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

          # That the CI jobs which only query substituters list the public
          # caches of lib/caches.nix, or a cache guard reports false misses.
          # They read no token, so the private caches stay out. Lines other
          # than these two are the workflow's own.
          cache-guard-substituters =
            let
              public = builtins.attrValues (import ./lib/caches.nix).public;
              expected = ''
                extra-substituters = ${toString (map (c: c.url) public)}
                extra-trusted-public-keys = ${toString (map (c: c.key) public)}'';
            in
            pkgs.runCommand "cache-guard-substituters" { nativeBuildInputs = [ pkgs.yq-go ]; } ''
              mirrors() {
                got=$(yq '.jobs."'"$2"'".steps[] | select(.uses | test("^cachix/install-nix-action@")) | .with.extra_nix_config' "$1" \
                  | grep -E '^extra-(substituters|trusted-public-keys) ' || true)
                [ "$got" = ${pkgs.lib.escapeShellArg expected} ] || { echo "ERROR: $1 job $2's extra_nix_config differs from lib/caches.nix public caches" >&2; exit 1; }
              }
              mirrors ${./.github/workflows/check.yml} cache-guard-aarch64-darwin
              mirrors ${./.github/workflows/check.yml} cache-guard-x86_64-linux
              mirrors ${./.github/workflows/pr-review.yml} review
              touch "$out"
            '';

          # That a host declaring a secret its sops file lacks fails
          # evaluation, against a fixture sops file.
          secrets-missing-key = import ./modules/secrets-check { inherit pkgs; };

          # That the GHCi scope and slice names agree across three files that
          # build apart: ghcid.sh starts a ghcid-<escaped dir> scope in
          # ghci.slice, the factory's ctl/memory.sh finds and stops it, and the
          # factory's home module defines the slice.
          ghci-scope-names = pkgs.runCommand "ghci-scope-names" { } ''
            has() { grep -qF -- "$2" "$1" || { echo "ERROR: $1 lacks: $2" >&2; exit 1; }; }
            has ${./programs/haskell/ghcid.sh} '--unit="ghcid-$(systemd-escape --path "$PWD")"'
            has ${./programs/haskell/ghcid.sh} '--slice=ghci.slice'
            has ${./programs/software-factory/ctl/memory.sh} 'unit="ghcid-$(systemd-escape --path "$1")"'
            has ${./programs/software-factory/ctl/memory.sh} 'stop ghci.slice'
            has ${./modules/home/factory/claude-factory.nix} 'slices.ghci = {'
            touch "$out"
          '';

          # That the harness vision loads wherever the logic ladder does: its
          # rule is a symlink to VISION.md, VISION.md's `paths:` hold every
          # path of the ladder's rule, and it fits the 40,000-character rule
          # cap (bytes, a stricter bound). Whether a rule loads at all no build
          # can prove: that took a recorded probe (#609).
          agents-vision = pkgs.runCommand "agents-vision" { nativeBuildInputs = [ pkgs.yq-go ]; } ''
            rules=${self}/.claude/rules vision=../../programs/agents/VISION.md
            [ "$(readlink "$rules/agents-vision.md")" = "$vision" ] || { echo "ERROR: .claude/rules/agents-vision.md is not a symlink to $vision" >&2; exit 1; }
            vision=$rules/$vision
            # Plain assignments, not `<(...)`: there a failing yq is swallowed.
            ladder=$(yq --front-matter=extract '.paths[]' "$rules/agents-logic-ladder.md" | sort)
            ours=$(yq --front-matter=extract '.paths[]' "$vision" | sort)
            [ -n "$ladder" ] || { echo "ERROR: the logic ladder's rule has no paths:" >&2; exit 1; }
            missing=$(comm -23 <(echo "$ladder") <(echo "$ours"))
            [ -z "$missing" ] || { echo "ERROR: VISION.md's paths: lack the logic ladder's: $missing" >&2; exit 1; }
            [ "$(wc -c < "$vision")" -lt 40000 ] || { echo "ERROR: VISION.md is over the 40,000-character rule cap" >&2; exit 1; }
            touch "$out"
          '';

          # Static analysis of .github/: pinned actions, token permissions,
          # credential persistence. Offline, against `.github/zizmor.yml`.
          zizmor = import ./programs/zizmor/check.nix {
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
        # claude-kategory builds and guards both logins: see
        # kategory/check.nix. Where `llm-agents` has a Claude Code.
        // pkgs.lib.optionalAttrs (self.packages.${pkgs.stdenv.hostPlatform.system} ? claude-kategory) {
          kategory = import ./programs/claude-code/kategory/check.nix {
            inherit pkgs;
            inherit (self.packages.${pkgs.stdenv.hostPlatform.system}) claude-kategory;
          };
          # harness-dry-run-harness's own PATH finds the fake gh first.
          harness-dry-run =
            (import ./adapters/harness-dry-run.nix {
              inherit inputs pkgs;
              root = self;
            }).check;
        }
        # opencode-kategory run offline against what it promises: see
        # programs/opencode/check.sh. Where `llm-agents` has an OpenCode.
        // pkgs.lib.optionalAttrs (self.packages.${pkgs.stdenv.hostPlatform.system} ? opencode-kategory) {
          opencode =
            (import ./adapters/opencode.nix {
              inherit inputs pkgs;
              root = self;
            }).check;
          # opencode-kategory-headless runs to the end with nobody there: see
          # programs/opencode/check-headless.sh.
          opencode-headless =
            (import ./adapters/opencode.nix {
              inherit inputs pkgs;
              root = self;
            }).checkHeadless;
          # opencode-kategory-review reaches no browser QA: see
          # programs/opencode/default.nix.
          opencode-review-closure =
            (import ./adapters/opencode.nix {
              inherit inputs pkgs;
              root = self;
            }).checkReviewClosure;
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
        # The /qa runtime: the wallet helper against a synthetic dApp with a
        # generated key (EIP-6963 discovery, connect, signatures that verify,
        # the key absent from the page, a receipt wait), a recording transcoded
        # to mp4 with its static lead-in trimmed, the contact sheet, and one
        # session browser shared by probe processes with redacted capture.
        # Linux only, as the Darwin sandbox cannot launch Chromium.
        // pkgs.lib.optionalAttrs pkgs.stdenv.isLinux (
          {
            qa = import ./programs/playwright/qa-check.nix { inherit pkgs; };
          }
          # `<factory>-activation`: that the factory's home activation runs the
          # relink: a farm factory-gc may collect is otherwise never moved off.
          # And the hardening only a host shows: the deploy and Cachix push
          # tokens readable by root alone, the push unit running as root with a
          # 60 s restart backoff, and NoNewPrivileges on the Remote Control
          # units.
          # The only checks that evaluate a host, so `just quick-check` pays for
          # them.
          // pkgs.lib.mapAttrs' (
            host: _:
            let
              inherit (self.nixosConfigurations.${host}) config;
              factory = config.home-manager.users.factory;
            in
            pkgs.lib.nameValuePair "${host}-activation" (
              assert pkgs.lib.hasInfix "factory-relink-skills" factory.home.activation.relinkClaudeSkills.data;
              assert pkgs.lib.assertMsg (pkgs.lib.all (secret: config.sops.secrets.${secret}.owner == "root") [
                "factory-deploy-token"
                "cachix-push-token"
              ]) "${host}: the deploy and Cachix push tokens must be root-only";
              assert pkgs.lib.assertMsg (
                let
                  push = config.systemd.services.cachix-watch-store-agent.serviceConfig;
                in
                !push.DynamicUser && push.RestartSec == 60
              ) "${host}: cachix-watch-store-agent must run as root and restart after 60 s";
              assert pkgs.lib.assertMsg (pkgs.lib.all
                (unit: factory.systemd.user.services.${unit}.Service.NoNewPrivileges)
                [
                  "claude-rc@"
                  "claude-rc-admin"
                ]
              ) "${host}: the Remote Control units must set NoNewPrivileges";
              pkgs.emptyFile
            )
          ) factories
        )
        // import ./programs/tech-checks {
          inherit pkgs;
          # Only its hook adapter, which needs no OpenCode package: python-tests
          # runs it on every system.
          opencode = import ./adapters/opencode.nix {
            inherit inputs pkgs;
            root = self;
          };
          claude = import ./adapters/claude-code.nix {
            inherit pkgs inputs;
            root = self;
            # Synthetic paths, never read, so a wrapper's secret branches are in
            # the text `shell-embedded` lints.
            secrets = {
              figma-token = "/run/secrets/figma-token";
              qa-sepolia-key = "/run/secrets/qa-sepolia-key";
            };
          };
          # Only its fake gh, which needs no Claude Code.
          fakeGh =
            (import ./adapters/harness-dry-run.nix {
              inherit inputs pkgs;
              root = self;
            }).gh;
          inherit
            (import ./adapters/agents.nix {
              inherit inputs pkgs;
              root = self;
            })
            guards
            kernelDev
            state
            ;
          inherit typos;
          softwareFactory = import ./adapters/software-factory.nix { inherit inputs pkgs; };
        }
      );

      # `factories` for the just recipes, which validate a host against it.
      lib = { inherit factories; };

      # The kernel's runners, fastest first: `nix run .#kernel-quick-typecheck`,
      # `kernel-quick-test`, `kernel-build`, `kernel-test`, `kernel-lint` and
      # `kernel-format`. See .claude/rules/haskell.md.
      apps = lib.forAllSystems (
        pkgs:
        (import ./adapters/agents.nix {
          inherit inputs pkgs;
          root = self;
        }).kernelDev.apps
      );

      packages = lib.forAllSystems (
        pkgs:
        let
          inherit (pkgs.stdenv.hostPlatform) system;
          inherit
            (import ./adapters/agents.nix {
              inherit inputs pkgs;
              root = self;
            })
            state
            ;
        in
        {
          # `just mutation-diff` and `just mutation` run it. Not a check: see
          # programs/mutation/default.nix.
          mutation = (import ./programs/mutation { inherit pkgs; }).runner state;
          # The engineer flow's event log, for a machine without the harness,
          # such as a CI job: `nix run github:ILIYANGERMANOV/nixos#state`.
          inherit state;
        }
        # `just probe-agents-hooks` runs it, see its default.nix. Not on
        # x86_64-darwin: `llm-agents` has no package there.
        // pkgs.lib.optionalAttrs (inputs.llm-agents.packages ? ${system}) {
          probe-agents-hooks = import ./programs/claude-code/hooks/contract {
            inherit pkgs;
            inherit (inputs.llm-agents.packages.${system}) claude-code;
          };
          # The factory's harness in ~/.claude-kategory, for anyone with Nix:
          # `nix profile add github:ILIYANGERMANOV/nixos#claude-kategory`.
          claude-kategory =
            (import ./adapters/claude-code.nix {
              inherit inputs pkgs;
              root = self;
            }).kategory;
          # claude-kategory with a fake gh: what `harness-dry-run` builds from
          # the checkout under test.
          harness-dry-run-harness =
            (import ./adapters/harness-dry-run.nix {
              inherit inputs pkgs;
              root = self;
            }).harness;
          # The checkout's own dry-run cli, for a flow the installed one
          # lacks: `nix run .#harness-dry-run -- <flow> <fuel>`.
          harness-dry-run =
            (import ./adapters/harness-dry-run.nix {
              inherit inputs pkgs;
              root = self;
            }).cli;
          # The same harness in OpenCode on DeepSeek, in ~/.opencode-kategory:
          # `nix run github:ILIYANGERMANOV/nixos#opencode-kategory`.
          opencode-kategory =
            (import ./adapters/opencode.nix {
              inherit inputs pkgs;
              root = self;
            }).kategory;
          # The same for a run with nobody there, such as a CI job:
          # `opencode-kategory-headless run --auto "<prompt>" </dev/null`.
          opencode-kategory-headless =
            (import ./adapters/opencode.nix {
              inherit inputs pkgs;
              root = self;
            }).kategoryHeadless;
          # The headless harness for a PR review in CI: no browser QA, and the
          # reviewed repo's own OpenCode config ignored. Its kernel, like
          # every installed one, skips the test suite: `haskell-tests` runs it.
          review =
            (import ./adapters/opencode.nix {
              inherit inputs pkgs;
              root = self;
            }).kategoryReview;
          # The `state` of `review`'s kernel, for pr-review.yml's report: the
          # same package as `state`, under the name the workflow builds.
          review-state = state;
        }
      );

      devShells = lib.forAllSystems (
        pkgs:
        let
          default = import ./shells/default.nix { inherit pkgs inputs; };
          inherit
            (import ./adapters/agents.nix {
              inherit inputs pkgs;
              root = self;
            })
            kernelDev
            state
            ;
        in
        {
          inherit default;
          # The kernel's GHC with its deps, cabal and ghcid: its quick runners'
          # session runs in it.
          kernel = kernelDev.shell;
          # What direnv loads (.envrc): `default` plus the kernel's shell, so an
          # editor's HLS finds a matching `ghc` and cabal. CI keeps the lean
          # `default`. The Python tests' env too, so a plain `pytest` reads
          # what it reads in python-tests.
          dev = pkgs.mkShell (
            (import ./programs/mutation { inherit pkgs; }).testEnv state
            // {
              inputsFrom = [
                default
                kernelDev.shell
              ];
            }
          );
          nixos-install = import ./shells/nixos-install.nix { inherit pkgs inputs self; };
          darwin-install = import ./shells/darwin-install.nix { inherit pkgs inputs self; };
        }
      );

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
