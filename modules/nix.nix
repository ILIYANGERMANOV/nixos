{
  config,
  lib,
  caches,
  ...
}:
let
  urls = set: map (c: c.url) (lib.attrValues set);
  keys = set: map (c: c.key) (lib.attrValues set);

  # A private cache needs a read token, which only the `cachix-netrc` secret
  # carries. A host without it trusts the keys but never asks those caches,
  # so it gets no 401 warning on every build.
  hasNetrc = config.myConfig.secrets ? cachix-netrc;
in
{
  nixpkgs.config.allowUnfree = true;

  nix.settings = {
    experimental-features = [
      "nix-command"
      "flakes"
    ];
    auto-optimise-store = true;

    # Isolate builds from the host: no access to your files or the network.
    # "relaxed" keeps normal builds sandboxed, but permits derivations that
    # explicitly opt out (__noChroot / darwin sandbox profile) — e.g. dotnet-sdk,
    # pulled in transitively by pre-commit, which needs network to fetch NuGet.
    sandbox = "relaxed";

    # Block Import From Derivation: evaluating a flake can no longer trigger
    # arbitrary builds/code execution before you approve a build (supply-chain).
    allow-import-from-derivation = false;
    extra-substituters = urls caches.public ++ lib.optionals hasNetrc (urls caches.private);
    extra-trusted-public-keys = keys caches.public ++ keys caches.private;
  }
  // lib.optionalAttrs hasNetrc {
    # Read by the root nix-daemon, one `machine <cache>.cachix.org password
    # <token>` line per private cache.
    netrc-file = config.sops.secrets.cachix-netrc.path;
  };
}
