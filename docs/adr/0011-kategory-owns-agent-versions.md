# Kategory owns the agent versions

Claude Code was locked twice: in [kategory](https://github.com/Ivy-Apps/kategory),
which builds the agent harness, and here, through an `llm-agents` input that
kategory was told to follow. So this repository could ship a Claude Code that
kategory had never tested, and each bump needed the hook probes run by hand.
Personal machines also ran four flavors of their own (`claude`, `claude-ts`,
`claude-web-ui`, `claude-all`), beside the `claude-kategory` used day to day.

Now kategory's lock is the only one. `nix flake update kategory` is the only
bump, and kategory probes each Claude Code version before it takes it.

## What each machine gets

| Machine | Agent | From |
|---|---|---|
| Personal (`macos-main`, `macos-work`, `lenovo-old`) | `claude-kategory` and `state` | kategory's `packages`, in `modules/home/agents.nix` |
| Software factory | `claude-factory` | kategory's `lib.claude-code` with our `factory` profile, in `modules/home/factory/claude-factory.nix` |

`flake.nix` has no `llm-agents` input and no `follows` for it. Nix then takes
that entry from kategory's own lock. The other `follows` stay: they keep one
nixpkgs.

The four flavors are gone, and with them the `local` profile, `temp-factory`,
the adapter that bound the profiles and the agent in the install shells. So are
the two `macos-work` secrets only they read: the Figma token and the QA wallet
key.

## What this replaces

The older ADRs stay as history. These parts of them no longer hold:

- [ADR 0004](0004-darwin-tracks-the-darwin-channel.md): the `ai` Dependabot
  group and `llm-agents` as an input here. The groups are now `nixpkgs-core`,
  `kategory` and `ungrouped`.
- [ADR 0005](0005-host-scoped-secrets.md): the Figma example, its MCP catalog
  and `secrets/hosts/macos-work.yaml`. Scopes, declarations and availability
  still hold.
- [ADR 0008](0008-deslop-enforces-the-architecture.md): adapters that pick
  `claude-code` from `llm-agents`. The `adapters/` layer and its rules still
  hold.
- [ADR 0009](0009-tech-checks.md): `shell-embedded` reading an adapter for
  Claude Code, with synthetic secret paths. `flake.nix` now calls kategory's
  `lib.claude-code` itself, with the `factory` profile and no secrets.

## Consequences

- **No Claude Code bump here alone.** A new version waits for kategory to test
  and take it. That is the point.
- **A kategory bump can move Claude Code**, a Dependabot one included.
- **A bad Claude Code is held by one line in `flake.nix`.** It pins
  `llm-agents` inside kategory's `inputs`. Lifting it takes two steps: delete
  the line, then update kategory.
  `.claude/rules/dependency-updates.md` has the steps. On a factory,
  `factory-ctl rollback` is faster.
- **Some tools went with the old flavors:** the Amplitude, Linear and Figma MCP
  servers, two plugins and the extra prose on the Macs. `claude-kategory` never
  had them.
- **A nix profile copy of `claude-kategory` wins over ours.** It comes first on
  `PATH`, so a bump here does not change it. The README says how to check.
- **Old files stay in `~/.claude` on personal machines.** `claude-kategory` has
  its own config directory and never reads them. No script cleans them up.
- **The dropped secrets stay encrypted in git history.** Deleting the file
  retires neither. The token must be revoked, and the wallet never used again.
- **Managed settings and Remote Control are not probed on a new Claude Code**,
  here or in kategory. That was true before as well.
