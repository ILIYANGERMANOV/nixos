---
paths:
  - "flake.nix"
  - "flake.lock"
  - "modules/nix.nix"
  - "just/cache-check/**"
  - ".github/dependabot.yml"
  - ".github/workflows/**"
  - "docs/adr/0004-*"
  - "docs/NON-DARWIN-NIXOS-ISSUES.md"
---

## Dependency Updates

**`nixpkgs` tracks `nixpkgs-26.05-darwin`, not `nixos-26.05`. That is deliberate - do not "fix" it.**

Both branches fast-forward along `release-26.05`, but different Hydra jobsets advance them, so they land on different revisions. A rev from `nixos-26.05` is guaranteed to have *Linux* binaries in `cache.nixos.org`; darwin coverage is incidental. One such rev cost hours of Swift and .NET compilation and had to be reverted (`987b09a` → `58f2f8e`). See `docs/adr/0004-darwin-tracks-the-darwin-channel.md`; `lenovo-old`'s side of that trade is tracked in `docs/NON-DARWIN-NIXOS-ISSUES.md`.

`just cache-check-aarch64-darwin` dry-runs the `macos-main` closure and fails if anything in `just/cache-check/expensive-builds.deny` would be built locally. Run it before pulling a dependency bump; CI runs it on every PR in the `cache-guard-aarch64-darwin` job. `just cache-check-x86_64-linux` does the same for every factory closure (`factories` in `flake.nix`) in the `cache-guard-x86_64-linux` job, which also gates the deploy, and first asks `cache.nixos.org` for the prebuilt Mathlib that `adapters/lean.nix` picks from `nixpkgs-unstable`, which the denylist cannot express (ADR 0004 says why). The darwin guard runs on Linux because `--dry-run` only queries substituters and never needs a darwin builder, but the substituter list in the workflow must list the caches of `lib/caches.nix`, or it reports false misses. The flake check `cache-guard-substituters` enforces it.

The denylist is a plain pattern-per-line file, edited by hand. Anchor every pattern with `^`: unanchored, `go-1\.` also matches car`go-1.9`6.1-aarch64-apple-darwin, which herdr's rust-overlay toolchain builds every time. `test_cache_check.py` runs the real denylist over synthetic plans on every PR, and the guard refuses a plan it cannot parse, because both of its failure modes report a bad plan as clean.

Dependabot splits nix inputs into `nixpkgs-core` (guard-gated), `kategory` (the agent harness alone) and `ungrouped` (a catch-all matching everything else), so a nixpkgs rev the guard rejects does not also hold back kategory or herdr, and an input nobody classified still gets updates instead of silently freezing. `ungrouped` restates the other two memberships in `exclude-patterns` because dependabot has no group-reference syntax; keep them in step.

**Kategory's own lock picks the Claude Code version, and `nix flake update kategory` is the only bump.** Kategory probes each Claude Code version before it takes it, so nothing is probed here. A Dependabot kategory PR can move Claude Code too. See `docs/adr/0011-kategory-owns-agent-versions.md`.

This lists the last locks, newest first, as commit, rev and Claude Code version. It reads the `llm-agents` node: `llm-agents-opencode` beside it is OpenCode's.

```shell
git log --format=%h -8 -- flake.lock | while read -r c; do
  r=$(git show "$c:flake.lock" | jq -r '.nodes["llm-agents"].locked.rev')
  v=$(gh api "repos/numtide/llm-agents.nix/contents/packages/claude-code/hashes.json?ref=$r" -q .content | base64 -d | jq -r .version)
  echo "$c $r $v"
done
```

To hold back a bad Claude Code:

1. Find the last good rev in that list.
2. In `flake.nix`, add one line to `kategory`'s `inputs`: `llm-agents.url = "github:numtide/llm-agents.nix/<rev>";`.
3. Run `nix flake lock`. Kategory bumps now leave Claude Code alone. A bare `nix flake lock --override-input` does not hold: the next kategory bump silently undoes it.

To lift the hold, delete the line, then run `nix flake update kategory`. Deleting the line alone keeps the held version, with no warning.

On a factory, `factory-ctl rollback` is the fast way out: it returns to the previous system generation.
