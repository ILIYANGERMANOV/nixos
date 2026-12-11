# The kernel of the agent flows (#351, plan #360): the Haskell `state` and
# `state-hook`, built with this repo's own haskellPackages so the cache guard
# sees no second GHC. Why Haskell: docs/adr/0018-category-model-haskell-state.md.
#
# The result is the installed command: both binaries wrapped with the step
# table, on PATH beside `ctx`. `passthru.hooks` is the hook module the base
# profile lists (hooks.nix); `passthru.tooling` its dev shell, runners and
# checks (programs/haskell).
#
# Hand-written in cabal2nix's shape rather than callCabal2nix, which imports from
# a derivation, off on hosts and in CI (ADR 0009). So every dependency in
# state.cabal is named here too: one missing fails the build at once. The test
# suite runs in checkPhase of `tooling.test` only, the `haskell-tests` check:
# the binaries the wrapper installs skip it, so a profile never waits on it.
# `steps` is the flows' step table as JSON (programs/agents/flows), which the
# suite holds equal to the kernel's steps. `roles` is each role's family as
# JSON (programs/agents/roles), baked into the wrapper as the table is, so a
# hook, a sandbox or a bare `env -i state` reads it with no caller's help.
# `vocabulary` is the hook contract's names (programs/agents/hooks/vocabulary.json),
# which the suite holds the hook's enums to. `stall.json` is how long a run may
# log no event before its stall report names it and a sleeper wakes its lead:
# the suite holds the kernel's `stallAfter` equal to it, and `passthru.stall`
# hands it to the wake hook.
{
  pkgs,
  # programs/haskell: the dev shell, runners and lint check.
  haskell,
  steps,
  roles,
  vocabulary,
  # hooks/context.json, the context limits the context guard reads too:
  # AGENT_CONTEXT_LIMITS's default, so a session's own value overrides both.
  contextLimits,
  # programs/agents/ctx: the branch diff a review gathers.
  ctx,
}:
let
  inherit (pkgs) lib;
  # What the suite reads from the environment, under the nix build, the cabal
  # runners and the ghcid session alike: the e2e spec runs both executables.
  testEnv = {
    env = {
      STATE_STEPS = steps;
      STATE_ROLES = roles;
      HOOK_VOCABULARY = vocabulary;
      STATE_STALL = ./stall.json;
    };
    bins = {
      STATE_BIN = "state";
      STATE_HOOK_BIN = "state-hook";
    };
  };
  # hspec-hedgehog seeds Hedgehog from hspec's seed: a fixed one makes a red
  # property replay the same on every machine.
  testFlags = [ "--seed=351" ];
  # Through callPackage, not haskellPackages.mkDerivation directly:
  # justStaticExecutables overrides the `mkDerivation` argument.
  package =
    {
      mkDerivation,
      aeson,
      base,
      bytestring,
      containers,
      cryptohash-sha256,
      direct-sqlite,
      directory,
      effectful,
      filepath,
      hedgehog,
      hspec,
      hspec-discover,
      hspec-golden,
      hspec-hedgehog,
      network-uri,
      optparse-applicative,
      process,
      scientific,
      sqlite-simple,
      temporary,
      text,
      time,
      unix,
    }:
    mkDerivation {
      pname = "state";
      version = "0.8.0";
      # The lint configs too, so `haskell-lint` reads the source through `src`.
      src = lib.fileset.toSource {
        root = ./.;
        fileset = lib.fileset.unions [
          ./state.cabal
          ./fourmolu.yaml
          ./.hlint.yaml
          ./app
          ./src
          ./test
        ];
      };
      isLibrary = true;
      isExecutable = true;
      libraryHaskellDepends = [
        aeson
        base
        bytestring
        containers
        cryptohash-sha256
        direct-sqlite
        directory
        effectful
        filepath
        network-uri
        optparse-applicative
        process
        scientific
        sqlite-simple
        text
        time
        unix
      ];
      executableHaskellDepends = [
        base
      ];
      testHaskellDepends = [
        aeson
        base
        bytestring
        containers
        directory
        effectful
        hedgehog
        hspec
        hspec-golden
        hspec-hedgehog
        filepath
        optparse-applicative
        process
        sqlite-simple
        temporary
        text
        time
      ];
      # git for the e2e spec's temp repos (State.E2ESpec), ctx for the
      # review's diff on them (Effects.CtxSpec).
      testToolDepends = [
        hspec-discover
        pkgs.git
        ctx
      ];
      # No doCheck: the Haskell builder runs the suite by default, which the
      # dev shell's test deps and `tooling.test` need. `built` turns it off.
      inherit testFlags;
      # ctx's store in the build's own dir: a darwin build shares the host's
      # /tmp, where /tmp/ctx would end up a build user's.
      preCheck = haskell.checkEnv testEnv + ''
        export CTX_STORE=$TMPDIR/ctx
      '';
      license = lib.licenses.mit;
      mainProgram = "state";
    };
  unwrapped = pkgs.haskellPackages.callPackage package { };
  built = pkgs.haskell.lib.compose.justStaticExecutables (
    pkgs.haskell.lib.compose.dontCheck unwrapped
  );
  # They run the session's own git, gh and ctx, the ones the agent already
  # works with: the gh on PATH is the one logged in, so these only fill in
  # for none.
  fallbackPath = lib.makeBinPath [
    pkgs.gh
    pkgs.git
    ctx
  ];
in
pkgs.runCommand "state"
  {
    nativeBuildInputs = [ pkgs.makeWrapper ];
    meta.mainProgram = "state";
    passthru = {
      hooks = ./hooks.nix;
      stall = ./stall.json;
      # The dev shell, runners and checks (programs/haskell). Not `dev`:
      # stdenv takes a dependency's `dev` attribute as its dev output.
      tooling = haskell.mkPackage {
        name = "kernel";
        package = unwrapped;
        dir = "programs/agents/kernel";
        testSuite = "state-test";
        executables = [
          "state"
          "state-hook"
        ];
        inherit testEnv testFlags;
      };
    };
  }
  ''
    mkdir -p "$out/bin"
    for bin in state state-hook; do
      makeWrapper "${built}/bin/$bin" "$out/bin/$bin" \
        --set STATE_STEPS ${steps} \
        --set STATE_ROLES ${roles} \
        --set-default AGENT_CONTEXT_LIMITS ${contextLimits} \
        --suffix PATH : ${fallbackPath}
    done
  ''
