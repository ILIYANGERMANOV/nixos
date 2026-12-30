---
paths:
  - "programs/software-factory/**"
  - "adapters/software-factory.nix"
  - "programs/kotlin/**"
  - "programs/lean/**"
  - "modules/nixos/server/**"
  - "modules/home/factory/**"
  - "hosts/software-factory/**"
  - "hosts/software-factory-lenovo/**"
  - "just/software-factory.just"
  - "docs/SOFTWARE-FACTORY.md"
  - "docs/adr/0007-*"
---

## Software factory

**A software factory is a headless server whose agents are driven from a phone
via Claude Code Remote Control. Its configuration must never change another
host.** The factories are `factories` in `flake.nix`, hostname to platform:
`software-factory` (Hetzner CX33) and `software-factory-lenovo` (ThinkPad T15p
Gen 2, lid closed 24/7). See `docs/adr/0007-software-factory.md` (design, trust boundaries,
accepted risks) and `docs/SOFTWARE-FACTORY.md` (runbook).

- `lib.mkNixosServer` imports `modules/nixos/server/`, the host's platform from
  `modules/nixos/server/platforms/` and `modules/admin-keys.nix`, and no desktop
  module; nothing else imports that directory. What every factory shares (bot
  identity, deploy repository, default repositories) is
  `modules/nixos/server/factory-defaults.nix`; a host overrides it by plain
  merging or `lib.mkForce`. The agent account's Home Manager profile
  is `modules/home/factory/`, its own import list - `modules/home/default.nix`
  is untouched by it.
- `programs/software-factory/` holds the logic: managed settings (billing and
  permission policy), the Remote Control launchers, `factory-ctl` (`ctl/`), the
  root deploy and maintenance scripts (`ops/`), the admin agent's project
  (`admin/`), the egress nftables rules and the `factory` agent profile
  (`profile/`: its skills and the prose every factory session adds). What may
  be deleted is decided in `disk_plan.py`, pure functions over read facts
  where unknown means keep, tested by `test_disk_plan.py`; the bash around it
  only removes what it prints, and
  rechecks for a live agent just before removing a worktree or a /qa run.
  It also lists the live agents (`live-agents`), since those decisions read them.
  `checks.shell-tests` (`check.nix`)
  tests them with bats, one suite beside each script (`ctl/disk.bats` for
  `ctl/disk.sh`), plus a named suite for what crosses scripts (`skills.bats`) and
  one helper for the doubles and setup (`test_helper.bash`). A scenario goes
  through `factory-ctl` or an ops script's entry point, never inside a script.
  `checks.<factory>-activation` reads the step that writes the sessions' shared
  setup off each factory's Home Manager config, a lazy partial eval. It also asserts the host hardening: the
  deploy token owned by root, and NoNewPrivileges on the Remote Control units.
  And that kategory's `state-listener` user unit exists and each Remote Control
  unit has `Wants=` and `After=` on it. And what `chief merge` needs: `chief` in
  the agent's profile, and one login in `/etc/kategory/approver`.
- **The admin agent runs the box; `factory-ctl` is its only tool.** Add an
  admin capability as a `factory-ctl` command with a scenario in its suite,
  then a skill in `admin/skills/` that calls it. Skills there are
  project-scoped to `~/admin` on purpose - never add them to the shared skill
  catalog, which every agent of the account loads.
- **Chief manages the owner's other agents; its job is one string.** `chiefJob`
  in `programs/software-factory/default.nix` feeds both the managed `Chief:`
  auto-mode entry and `~/chief/CLAUDE.md`: change it there only. An auto-mode
  entry holds for every session on the box. What only `~/chief` may do is an
  allow rule in its `.claude/settings.json`, which holds `Bash(chief *)` and
  `Bash(factory-ctl wait-deploy *)` alone. The `/chief` skill and the `chief`
  program are kategory's. The rest of `~/chief/CLAUDE.md` is
  `programs/software-factory/chief/guide.md`: its map of the repositories, the
  dictated words, and how to deploy and restart. Whoever adds a public
  repository updates that map. Leave out what chief already loads, such as its
  skill. The guide's `/deploy` and restart orders and the admin agent's
  `CLAUDE.md` and `/deploy` skill must agree: change them together.
- **Deploys are pulled, never pushed.** `factory-deploy` (`modules/nixos/server/ops.nix`)
  polls this repository's GitHub deployments, verifies the commit is the tip
  of `main`, and switches behind a health gate. Root units it adds must set
  `restartIfChanged = false`, and Remote Control units keep
  `X-SwitchMethod = keep-old`, or a deploy kills its own caller.
- **The Android toolchain is global, never per repository.** `programs/kotlin`
  holds it: `workstation` (JDK 17, kotlin-lsp, ktlint, adb) for every host,
  `android` (store SDK, Gradle memory settings, konan's nix-ld libraries) for
  the factory only, wired by `modules/home/factory/android.nix`, the Remote
  Control units' environment and `nix-ld.nix`. The SDK licence is accepted
  there, not in nixpkgs' config. A missing SDK component is added to that SDK.
- **Lean is on the Lenovo only**, behind `myConfig.factory.lean.enable`
  (`modules/nixos/server/lean.nix`, `programs/lean`). The same gate adds taps
  to its Neovim (`programs/nvim/touch.nix`). `lean-play` must never
  reference `toolchain`: CI builds it, and would fetch 11 GB of Mathlib.
- The `claude-factory` flavor is kategory's `factory` flavor, deliberately
  outside `packages` so no other host installs it. Its profile is
  `programs/software-factory/profile/`, bound in
  `modules/home/factory/claude-factory.nix`. The shell checks in `flake.nix`
  bind it too, to lint the same wrapper.
- Each factory has its own sops age key and `.sops.yaml` rule; `secrets/common.yaml`
  is not encrypted to it. A rule whose key is not generated yet holds the marker
  line `# <host>-age-key: not generated yet`, and the host has no secrets file
  until `just factory-secrets <host>` creates it: never a placeholder.
- **This repository is public.** Never commit IP addresses, tailnet names,
  private repository names or anything that maps the server's attack surface
  beyond what the Nix config itself states. Private repositories are added on
  the box with `factory-ctl start` (the admin agent's `/start-repo`).
- Recipes are in `just/software-factory.just`. Each factory recipe takes the
  host first and validates it with `just/scripts/factory-host.sh` against
  `lib.factories`. The deploy workflow's host choice is held to `factories` by
  `checks.factory-deploy-hosts`.
