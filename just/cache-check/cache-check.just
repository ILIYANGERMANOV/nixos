# ─── Cache Guard ─────────────────────────────────────────────────────────────
# Refuses a dependency bump whose build plan contains something too expensive to
# build locally. Run it before pulling a bump; CI runs it on every PR.
# See docs/adr/0004-darwin-tracks-the-darwin-channel.md for why this exists.
#
# A binary cache is keyed per Nix system (CPU + OS), so each recipe is named by
# the system it checks. --dry-run only queries substituters, so any system's
# plan evaluates on a Linux CI runner, with no builder for that system.

# macos-main and macos-work share every module and differ only in hostname,
# user and nix.enable, so one host covers both.
#
# Fail if rebuilding macos-main would build anything on the expensive-builds denylist.
cache-check-aarch64-darwin: (_cache-check "cache-check-aarch64-darwin" ".#darwinConfigurations.macos-main.system")

# Every factory in `factories` (flake.nix) is x86_64-linux.
#
# Mathlib is asked for by name, not on the denylist: its prebuilt archive shares
# a derivation name with the unpacked copy, which is always built locally. The
# archive's closure holds the Lean toolchain too. No --json, which exits 0 on a
# miss, and --refresh, because Nix remembers a miss for an hour.
#
# Fail if a software factory would compile Mathlib, Lean or anything on the expensive-builds denylist.
cache-check-x86_64-linux:
    #!/usr/bin/env bash
    set -euo pipefail
    archive=$(nix eval --impure --raw --expr 'let inherit (builtins.getFlake (toString ./.)) inputs; in
      (import ./adapters/lean.nix { inherit inputs; pkgs = inputs.nixpkgs.legacyPackages.x86_64-linux; }).mathlib-archive')
    nix path-info --refresh --recursive --store https://cache.nixos.org "$archive" >/dev/null || {
      echo "cache-check-x86_64-linux: could not confirm that cache.nixos.org has the prebuilt Mathlib and Lean (a miss or a network error, see above): $archive" >&2
      exit 1
    }
    # Not in the `for` line, where `set -e` ignores a failed eval.
    hosts=$(nix eval --raw .#lib.factories --apply 'f: toString (builtins.attrNames f)')
    for host in $hosts; do
      {{ just_executable() }} _cache-check "cache-check-x86_64-linux $host" ".#nixosConfigurations.$host.config.system.build.toplevel"
    done

# The guard itself, for any host: `$label` names the calling recipe in its
# output, `$installable` is the system to plan. The denylist is
# platform-agnostic, only the flake attribute differs. Python comes pinned
# through flake.lock: a fresh machine or a CI runner has none of its own to
# trust. The logic and its tests are cache_check.py, beside this file.
[private]
_cache-check $label $installable:
    @nix run --inputs-from . nixpkgs#python3 -- just/cache-check/cache_check.py "$label" "$installable" just/cache-check/expensive-builds.deny
