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

`just cache-check-aarch64-darwin` dry-runs the `macos-main` closure and fails if anything in `just/cache-check/expensive-builds.deny` would be built locally. Run it before pulling a dependency bump; CI runs it on every PR in the `cache-guard-aarch64-darwin` job. `just cache-check-x86_64-linux` does the same for every factory closure (`factories` in `flake.nix`) in the `cache-guard-x86_64-linux` job, which also gates the deploy, and first asks `cache.nixos.org` for the prebuilt Mathlib that `adapters/lean.nix` picks from `nixpkgs-unstable`: the denylist cannot express it, since the unpacked Mathlib has the same name and always builds locally. The darwin guard runs on Linux because `--dry-run` only queries substituters and never needs a darwin builder, but the substituter list in the workflow must list the caches of `lib/caches.nix`, or it reports false misses. The flake check `cache-guard-substituters` enforces it.

The denylist is a plain pattern-per-line file, edited by hand. Anchor every pattern with `^`: unanchored, `go-1\.` also matches car`go-1.9`6.1-aarch64-apple-darwin, which herdr's rust-overlay toolchain builds every time. `test_cache_check.py` runs the real denylist over synthetic plans on every PR, and the guard refuses a plan it cannot parse, because both of its failure modes report a bad plan as clean.

Dependabot splits nix inputs into `nixpkgs-core` (guard-gated), `ai` (agent tooling and skill sources) and `ungrouped` (a catch-all matching everything else), so a nixpkgs rev the guard rejects does not also hold back herdr, llm-agents and the skills, and an input nobody classified still gets updates instead of silently freezing. `ungrouped` restates the other two memberships in `exclude-patterns` because dependabot has no group-reference syntax; keep them in step.

After a Claude Code bump (`llm-agents`, in the `ai` group) or any other agent update, run both hook probes. `just probe-agents-hooks` drives the pinned `claude` against a scripted local model and diffs the hook contract our hooks rely on against `programs/claude-code/hooks/contract/snapshot.json`. `just probe-agents-hooks --live` runs it on haiku with your login, in auto mode, and checks the subagent, skill and deny surface the `state` hooks rely on (`live.py`); it costs a few haiku turns. Paste each summary line (`probe-agents-hooks: claude-code <version> PASS|FAIL`, `probe-agents-hooks --live: ...`) into the bump PR body, with the live table, and on a FAIL the snapshot diff too. A diff the hooks do not care about is accepted with `just probe-agents-hooks --update`; one they do is fixed in the hooks first. On a software factory the offline probe says REFUSED, since its managed settings allow only Anthropic's API: run `--live` there, and both on a machine without that policy. It probes Claude Code only for now.

Dependabot's `npm` ecosystem updates `programs/playwright/pnpm-lock.yaml`, except `playwright`, which stays at nixpkgs' version. It cannot update `pnpmDeps.hash`, so `.github/workflows/pnpm-hash.yml` computes it with the base commit's flake, commits it to the Dependabot branch and dispatches `check.yml` there, because a push with `GITHUB_TOKEN` starts no CI.
