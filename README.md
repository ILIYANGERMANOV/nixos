# My NixOS (experimental toy project)

Personal nix-darwin / NixOS configuration for macOS-first development. Primary machine runs nix-darwin; there is a secondary NixOS host. Everything is managed with Home Manager.

---

> [!WARNING]
> ## SECURITY DISCLAIMER & PERSONAL USE NOTICE
>
> **This repository is my personal, experimental NixOS and NixVim configuration. It is NOT intended for production use, public deployment, or adoption by others.**
>
> - **USE AT YOUR OWN RISK.** This configuration may contain security vulnerabilities, incomplete hardening, experimental settings, or unsafe defaults that are intentionally or unintentionally present for my own convenience during development.
> - **NO WARRANTY.** I make absolutely no guarantees about the correctness, safety, or stability of anything in this repository. Configurations may break your system, expose sensitive data, or behave in unexpected ways.
> - **NOT SECURITY-AUDITED.** SOPS secrets management, disk encryption settings, SSH configuration, and any other security-sensitive components have NOT been independently audited. Do not assume they are safe or correct.
> - **NOT MAINTAINED FOR OTHERS.** This repo evolves for my personal needs. Breaking changes, incomplete states, and half-finished experiments are normal and expected.
> - **DO NOT USE THIS ON PRODUCTION SYSTEMS.** This is a lab/experimentation environment. It is explicitly not designed to be reproducible, secure, or safe outside of my own machines.
>
> If you are looking for a well-maintained, production-safe NixOS configuration, please look elsewhere. See the [LICENSE](./LICENSE) for full liability disclaimers.

---

## Agent harness

The agent harness lives in [Ivy-Apps/kategory](https://github.com/Ivy-Apps/kategory).
This repo consumes it as the `kategory` flake input. A rebuild installs its
`claude-kategory` and `state` on every personal machine. Kategory also picks the
Claude Code version, so `nix flake update kategory` is the only bump. How to use it:
[docs/KATEGORY.md](https://github.com/Ivy-Apps/kategory/blob/main/docs/KATEGORY.md).

To run kategory's latest `main` without a rebuild, also install it in your nix
profile. Keep the quotes: zsh can read `#` as a glob character.

```shell
nix profile add "github:Ivy-Apps/kategory#claude-kategory"
nix profile upgrade --refresh claude-kategory   # update it later
```

**The nix profile copy wins.** It comes first on `PATH`, so a kategory bump here
does not change the `claude-kategory` you run. `type -a claude-kategory` lists
both. To go back to the rebuild's copy, run `nix profile remove claude-kategory`.

---

## Key Programs

**NixVim** - `programs/nvim/`  
Full Neovim config via NixVim. LSP client config lives in `programs/nvim/languages/`; language binaries are installed via `modules/home/languages/`. Supports Haskell, TypeScript, Elixir, Lean, Nix, D2, YAML, and MDC.

**Agent harness** - `inputs.kategory`  
Claude Code and OpenCode flavors, agent instructions, skills and the PR review pipeline come from [Ivy-Apps/kategory](https://github.com/Ivy-Apps/kategory). Change them there, then bump the input here.

**Ghostty** - `modules/home/terminal.nix`  
Terminal with TokyoNight theme, JetBrains Mono Nerd Font, and zsh + Starship + fzf / zoxide / eza / ripgrep.

---

## Directory Structure

```
flake.nix           - outputs: devShells, nixosConfigurations, darwinConfigurations
hosts/              - per-host identity (hostname, user)
  macos-main/       - primary nix-darwin machine
  macos-work/       - secondary nix-darwin machine
  lenovo-old/       - legacy NixOS machine
lib/                - system builder helpers (NixOS, Darwin, dev shells)
modules/
  home/             - Home Manager modules (thin wiring into programs/)
  macos/            - nix-darwin system-level config
  nixos/            - NixOS system-level config
programs/
  nvim/             - NixVim Neovim config (core/, languages/)
shells/             - dev shells for install workflows
docs/               - setup and operations guides
just/               - Justfile recipes
```

---

## Docs

| Doc | Purpose |
|-----|---------|
| [docs/nix-darwin-install.md](docs/nix-darwin-install.md) | Bootstrap nix-darwin on a new Mac (primary path) |
| [docs/nixos-install.md](docs/nixos-install.md) | Bootstrap NixOS on bare metal |
| [docs/SOPS.md](docs/SOPS.md) | Secrets management with SOPS + age |

---

## Common Commands

```shell
# Lint Nix files
just lint

# Format Nix files (nixfmt)
just format

# Lint + format check + flake check
just check

# Mutants no test kills on the lines changed since origin/main (advisory)
just mutation-diff

# Every mutant of the mutated Python (advisory)
just mutation

# Rebuild and switch (macOS)
darwin-rebuild switch --flake ".#macos-main"

# Rebuild and switch (NixOS)
nixos-rebuild switch --flake ".#lenovo-old"
```
