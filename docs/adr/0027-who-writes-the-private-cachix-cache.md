# Who writes the private Cachix cache

CI rebuilt the same repo-local derivations on every run. A binary cache
stops that. But a cache is also a trust path: every host trusts its signing
key as root. So this ADR fixes who may write the cache, which token each
reader holds and what that costs. Design: #847.

```text
push to main   --env cachix, CACHIX_WRITE-->  nixos-personal  (read + push)
factory hosts  --sops cachix-push-token--->  nixos-personal  (push, watch-store)
PR, same repo  --CACHIX_READ-------------->  nixos-personal  (read only)
fork, Dependabot ------------------------->  no cache        (build cold)
factory hosts  --sops netrc cachix-netrc-->  nixos-personal, kategory (read)
other hosts    -------------------------->  keys only, no private URL
```

## Decisions

- **Two private caches.** `nixos-personal` holds this repo's builds.
  `kategory` is for a future project. Both live in one Cachix account. The
  one list of caches, URLs and keys is `lib/caches.nix`.
- **Main and the factories write.** CI pushes to `nixos-personal` only on a
  run of `main`. Every other CI run reads it and skips the push. The two
  factory hosts push what they build or fetch, so CI and the other hosts
  substitute it.
- **The CI control is the environment, not the workflow.** `CACHIX_WRITE` is
  a secret of the GitHub environment `cachix`. That environment has a branch
  policy: `main` only. The workflow expression only picks the environment
  name. Any branch can edit that expression, so it guards nothing by
  itself. The branch policy is what keeps the write token off other
  branches.
- **The factories push with `cachix watch-store`, as root.** The nixpkgs
  module `services.cachix-watch-store` runs the unit
  `cachix-watch-store-agent` (`modules/nixos/server/nix.nix`). It pushes every
  new store path and its closure. Upstream runs it as a dynamic user. The
  factories' `allowed-users` admits no such user to the daemon, so it runs as
  root. Its restart backoff is 60 s, not 1 s, so a bad token does not spin.
  A failing unit cannot break a deploy: the deploy ignores unit failures.
- **Every token is per cache, and three can write.** Cachix signs whatever a
  write-capable token pushes. Every host trusts that key as root. So a
  write-capable token in the wrong hands poisons every host. Hence:
  - `CACHIX_WRITE` is a write token for `nixos-personal` only.
  - Each factory has its own write token for `nixos-personal` only, the sops
    secret `cachix-push-token`, readable by root alone. One box can be
    revoked alone.
  - `CACHIX_READ` is a read-only token for `nixos-personal`.
  - The factory netrc holds two read-only tokens, one per cache.
  - No personal token is used anywhere.
- **The caches are private.** Builds hold this repo's own code and config.
  A private cache keeps them off the public internet. It also means every
  reader needs a token.
- **Fork and Dependabot runs build cold.** They get no Actions secret. An
  empty token fails the job on a private cache, so the Cachix step is
  skipped for them.
- **Factories read, other hosts only trust.** The two factory hosts read
  both caches through the sops secret `cachix-netrc`, a root-owned netrc.
  Every host trusts both keys. Hosts without the netrc list no private URL,
  so they print no 401 noise.

## Considered options

- **A public cache.** Rejected: it would publish this repo's builds. Free
  public storage is also small.
- **Push from PRs, or from a `workflow_dispatch` on any branch.** Rejected
  (ruling 65): PR code is not reviewed yet. A write token on any branch
  lets unreviewed code sign paths every host trusts as root.
- **One personal token.** Rejected: it grants full access to the whole
  account, every cache and its admin. One leak would cover everything.
- **A factory `post-build-hook` that runs `cachix push`.** Rejected: the hook
  runs synchronously and blocks every other build while it uploads. If it
  fails, no further builds run. It also misses substituted paths.
- **watch-store as its dynamic user, added to `allowed-users`.** Rejected
  (ruling 179): untested. Running it as root was ruled instead.

## Consequences

- **Accepted risk: a factory can poison the cache.** A compromised factory
  root, or any build an agent runs there, is pushed and signed with the key
  every host trusts. The user accepted this for the speed-up. The limit:
  agents are not trusted-users, so they cannot claim another derivation's
  output path. Poisoning a path that `main` builds needs root or a sandbox
  escape on the factory. On suspicion: revoke that factory's push token.
- **Factory pushes use quota.** Agent builds, unreviewed outputs and junk
  land in `nixos-personal` and count against the storage limit.
- **Private code lands in the private cache.** Sources and outputs of the
  private repositories that agents build are pushed too.
- **Admins can bypass the branch policy.** The environment allows admin
  bypass. The policy stops mistakes and agent branches, not an admin.
- **Tokens are long-lived.** Record each token's expiry when you make it.
  Renewal is manual. An expired token breaks CI, the factory reads and the
  factory pushes without warning.
- **Storage is shared.** Over the plan's limit, Cachix garbage-collects the
  least recently used paths across both caches. A big push to
  `nixos-personal` can evict `kategory` paths.
- **Darwin is not cached.** CI has no darwin builder. `macos-work` runs
  Determinate Nix and ignores `nix.settings`.
- **A main run that writes is first seen after merge.** PR runs only read,
  so the push path's size and time are unknown until then.
- Known gaps:
  - `lenovo-old` and `macos-main` trust the keys but read no private cache:
    they have no netrc.
  - `mutation.yml`, `explore.yml` and `pnpm-hash.yml` use no cache yet.

## History

- #847: private Cachix cache `nixos-personal` for CI and hosts, and the
  factories push to it.
