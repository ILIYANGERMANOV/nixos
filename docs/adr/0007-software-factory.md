# A headless server runs Claude Code agents, driven from a phone

The goal is a "software factory": start Claude Code sessions in any of several
repositories from the Claude app on a phone, have agents work unattended, and
get the results as GitHub pull requests that a person reviews and CI verifies.
Nothing may cost more than the flat Claude Max subscription and the server.

## The shape

`software-factory` is a NixOS host on a small cloud VM (Hetzner CX33: x86_64,
4 shared vCPU, 8 GB, 80 GB; `myConfig.factory.size` also has rows for 4 GB and
16 GB machines). x86_64 rather than ARM because this repo's
nixpkgs pin is tuned for darwin and aarch64-linux has the thinnest binary cache
coverage of the platforms involved; Haskell itself is cached on both.

- **Remote Control is the interface.** Each repository in `~/repos` gets a
  `claude remote-control --spawn worktree` server (`claude-rc@<repo>`, a systemd
  user unit). A server is bound to one directory, so the phone shows one server
  per repository, and every session it opens gets its own git worktree.
  Remote Control connects outbound to Anthropic and needs no inbound port.
- **The admin agent runs the box.** An always-on server (`claude-rc-admin`)
  serves `~/admin`, whose project skills turn repositories on and off, end
  sessions, free disk and request root operations, all through `factory-ctl`.
  It changes runtime state only; anything persistent goes through a pull
  request to this repository and a deploy. See "The admin agent" below.
- **Chief manages the other agents.** A second always-on server
  (`claude-rc-chief`) serves `~/chief`. See "Chief" below.
- **SSH is for the one-time setup and recovery**: the `/login`, the bot's key,
  the break-glass deploy.
- **Built by `lib.mkNixosServer`**, which imports `modules/nixos/server` and none
  of the desktop modules. No other builder imports that directory, and the
  factory's Home Manager profile (`modules/home/factory`) is a separate import
  list, so no other host changes.

## Trust boundaries

Two accounts:

- `factory` runs the agents. No sudo. It holds what the agents need to work:
  the Claude login, the bot account's SSH key and token, the repositories.
- `admin` is in wheel, with sudo behind a password. It exists for the
  break-glass deploy and recovery.

Access, outermost first:

1. **The Anthropic account** steers the agents. It is protected by the account's
   own sign-in and by Trusted Devices, which ties Remote Control to enrolled
   devices.
2. **The tailnet** is the only network path in. The public interface has no
   open port, enforced by the NixOS firewall whatever the cloud firewall says.
   The server joins as `tag:factory`, and the policy
   (`tailscale/policy.hujson`) grants nothing from that tag, so it cannot
   initiate a connection to any other device.
3. **Tailscale SSH** maps the tailnet identity to `factory` only. Convenient
   from a phone: no keys to manage.
4. **OpenSSH on the tailnet interface** is the only way to `admin`, and only with
   hardware-backed keys. Becoming root therefore needs the tailnet identity and
   a physical key.

On the box:

- An nftables rule matched on the `factory` uid rejects traffic to the tailnet,
  private ranges and link-local addresses. Agents keep the open internet,
  because testing what they build requires it.
- Claude Code's managed settings are root-owned, so agents cannot edit them.
  - `forceLoginMethod: "claudeai"` and `allowedProviders: ["anthropic"]` make
    Claude Code refuse to start with an API key, a token or a non-Anthropic
    endpoint. The units also unset those variables.
  - Sessions start in auto mode, where a classifier reviews actions, and bypass
    mode cannot be entered.
  - Deny rules cover pushing to `main` and reading the credentials, the stored
    Claude logins included.
  - An `autoMode.allow` exception lets the classifier pass any force push,
    `--force-with-lease`, `--force`, `-f` or a `+<refspec>`, to a feature
    branch, which rebasing a pull request needs. The classifier still judges
    where the push goes. This replaces the choice of #294, which allowed only
    `--force-with-lease` and denied plain force pushes: GitHub's branch
    protection is the control, not the agent.
  - An allow rule and an `autoMode.allow` exception both pass
    `harness-dry-run`, which the classifier would deny as self-replication.
    It runs the harness on Haiku in a throwaway HOME under `$TMPDIR`. Neither
    covers a plain `claude` launch.
  - An allow rule and an `autoMode.allow` exception both pass `apk-serve`. It
    serves one APK through a transient `systemd-run --user` unit on port 3099,
    inside the tailnet-only range, for 4 h after the last call. Neither covers
    other servers, other ports or persistent units.
  - Deny rules match command text and are not a boundary, so they are a
    backstop to the classifier and to the account's own lack of privilege.
- Nix builds are always sandboxed, and `factory` is an allowed but never a
  trusted user of the daemon.
- The server has its own sops age key. It can decrypt
  `secrets/hosts/software-factory.yaml` and nothing else in `secrets/`.
- Memory is capped per account and oomd kills the heaviest build first, so
  runaway compilation cannot starve the services that keep the box reachable.

## No session waits overnight

Nobody answers a prompt on an unattended run, so sessions stay in auto mode
and never wait on one:

- `permissions.denyInsteadOfPrompting` refuses what would ask. The session
  moves on, and a refusal reaches the agent as a tool error.
- `trust.sh` records the one-time dialogs a session would wait on, auto mode's
  first read outside the working directory among them.
- The `autoMode.allow` entries cover what the classifier blocked in past runs
  though it was the task's own work: a session starts in one worktree and works
  in others, in `~/.10x` and in `/tmp`. `autoMode.environment` describes that
  layout. Both keep `"$defaults"`.
- Three things stay blocked: an agent answering its own question to the user,
  a launch with the real login outside `harness-dry-run` and `claude-relay`,
  and skipping git hooks. Chief alone is excepted from the first two, within
  the limits of its `Chief` entry.
- The managed settings set neither `soft_deny` nor `hard_deny`. Kategory's user
  settings replace the built-in soft denies with one, Secret Values.
  `hard_deny` keeps its defaults.
- The deploy token is readable by root alone. `NoNewPrivileges` on the Remote
  Control units is defence in depth, not a boundary: `systemd-run --user`
  starts processes outside them.

## Billing

The Max subscription is the only way the server can reach Claude. The managed
settings refuse API-key and gateway authentication outright. The subscription's
optional extra usage is turned off in each claude.ai account, so reaching the
plan limit stops the agents instead of billing more. Remote Control cannot run
on a `setup-token` credential, so the server holds a full login.

## Accepted risks

These are deliberate, and recorded so they are not mistaken for oversights.

- **Anything running as `factory` holds its credentials.** A prompt injection
  that gets past the classifier can use the Claude login and the bot's GitHub
  access. That is why the bot is a separate account that cannot merge into
  protected branches on its own, and why nothing of value beyond it lives on
  the server. This covers every stored Claude login, not only the active one:
  any `factory` process can read or revoke one, or start a switch. On
  suspicion: revoke the bot's keys and token, revoke the server's login in each
  Claude account, rebuild.
- **What may merge after an approval is the agents' rule, not GitHub's.** The
  bot merges to `main` only a PR the owner approved. GitHub requires the
  approval and refuses a self-approval, but keeps an approval across later
  pushes.
  - `/10x-engineer` merges at the approved commit.
  - `chief merge` also merges later commits with no new review, when they are
    small changes, fixes or improvements within the owner's intent. Chief
    records why with `--judged`. Malicious commits, a significant change, one
    off that intent, or one that touches auth, secrets, permissions or policy go
    back to the owner's review.
  - While autonomous mode is on, a roadmap PR follows a wider rule: see
    [Chief](#chief).
  - This guards against mistakes. It is not a wall: every session runs as
    `factory` with the bot's token, so any of them could call GitHub directly.
- **The bot can push branches that change CI workflows.** Its SSH key is not
  limited by token scopes. Workflows that run on a pushed branch can therefore
  see whatever secrets a repository exposes to such runs. Keeping secrets out
  of branch-triggered workflows is each repository's job.
- **Tailscale SSH to `factory` depends on the tailnet identity alone.** Losing
  that identity hands out the agent account, but not `admin` or root.
  Tailscale SSH forwarding is disabled (`TS_SSH_DISABLE_FORWARDING`) because
  the October 2026 flaws turned it into a path from `factory` to root.
- **The cloud provider controls the hypervisor.** The disk is not encrypted:
  that would need a person to unlock it after every reboot, and it would not
  protect against the hypervisor anyway.
- **Any `factory` process can trigger the root operations.** polkit tells
  callers apart by uid only, and the admin agent and the repository agents
  share one, so a prompt-injected repository agent could also deploy, roll
  back, reboot, power off or collect garbage. That costs availability, not
  secrets: none of these units reveals the Claude login, the SSH key or a token, and a deploy
  only ever builds the current tip of `main`, never an older commit of it.
  Reboots are refused within 10 minutes of boot so a loop cannot keep the box
  down. Each run is recorded for `factory-ctl status` and in the journal.
- **The server pulls its configuration from GitHub.** Whoever can merge to
  `main` decides what the server runs - which was already true when deploys
  were run by hand from `main`. The deploy token can only read and report this
  repository's deployments, and it is readable by root alone.

## Consequences

- Repositories are turned on and off from the phone through the admin agent,
  with no SSH and no deploy. Public repositories can also be declared in the
  host so a rebuilt server clones them itself; that only bootstraps them, and
  after the first clone the enabled set in
  `~/.local/state/factory/enabled` decides what boot starts.
- The flavor wrapper rewrites shared files under `~/.claude` at launch. Every
  deploy's Home Manager activation and every server start run it once under one
  lock, so they cannot race, and each server starts from the unwrapped binary.
  A failed write fails the activation, after the user units are loaded.
- Workspace trust is written into `~/.claude.json` by the launcher, because a
  server without a terminal cannot ask for it.
- `cache-check-x86_64-linux` runs the cache guard against this host.

## The admin agent

The person's main way into the factory is a Remote Control server like the
others, serving `~/admin` instead of a repository.

- **Same account, on purpose.** A separate user would need its own copy of the
  Claude login, more secrets on disk, plus privileges to manage `factory`'s
  units. As `factory` it holds nothing the repository agents do not already
  hold, and manages their units with `systemctl --user`.
- **Project-scoped skills.** `~/admin/.claude/skills` and `~/admin/CLAUDE.md`
  come from `programs/software-factory/admin`. The flavor wrapper relinks
  `~/.claude/skills` for every agent of the account, so skills placed there
  would reach the repository agents too.
- **One tested CLI.** Every skill calls `factory-ctl`, which is idempotent
  (except a bare `account switch`: repeated, it switches back), refuses with
  exit code 2 whatever would end live sessions, and is exercised by
  `checks.shell-tests`. It also refuses to stop a repository with local work or
  with any agent at work in it, even one in tmux that the stop would not end: the
  clone may be deleted next. A restart keeps local work, so only the live sessions
  of that server refuse it. The skills add judgement - which repository,
  whether to force - and phone-sized output.
  `account switch`, `account new` and `restart-all` are the exceptions: they end
  live sessions without refusing, because the person times them. See
  "Claude accounts" below.
- **Always on.** `claude-rc-admin` is outside the enabled set, restarts
  always, and keeps its memory with `MemoryMin`. A deploy does not restart it
  or any repository server (`X-SwitchMethod = keep-old`), so the session that
  asked for a deploy can report on it.
- **Idle servers are cheap.** An idle Remote Control server was measured at
  about 70 MB of private memory, sharing the Claude binary with the rest, with
  negligible CPU and network. A live session costs about 250 MB. Turning
  repositories off is for keeping the phone's list short and agents quiet, not
  for saving memory.

### Claude accounts

One Claude account is active, and several can be stored. All servers use the
active one.

- **One login, one place.** `factory-ctl account switch` stops every Claude
  process, moves the active login into an owner-only folder, moves the target's
  out of it, and starts the servers again. A login is moved, never copied: its
  refresh token works once. `account new` only puts the active login away, so
  that the person can log in to another account.
- **Every session ends.** A running session could renew the old login over the
  new one. The work runs in a unit of its own, since it stops the server that
  asked for it, and that unit starts the servers even when the swap fails.
- **Only the person starts one**, never an agent and never a usage limit.
- **Rejected: one config directory and server set per account.** It needs no
  switch, but the flavor wrapper, the rules and the lock are fixed to
  `~/.claude`, so it would change much of the factory.

### Root operations

The agent account has no sudo. Four root units do what it needs, each fixed
and taking no input (`modules/nixos/server/ops.nix`):

- `factory-deploy`, on a one-minute timer, deploys the newest GitHub
  deployment of this host that has no status yet. The workflow that creates
  them (`.github/workflows/deploy-factory.yml`, manual dispatch on `main`)
  refuses unless CI passed, but it is a convenience: anyone with write access
  can create a deployment through the API, so the unit checks the commit is on
  `main` before building. It activates with `switch-to-configuration test`, so
  a reboot still boots the old system, and makes the new one the boot default
  only after a health gate (Tailscale running, sshd active, GitHub reachable).
  Otherwise it switches back. A switch that NixOS refuses fails the deploy and
  changes nothing: making that system the boot default would skip the gate. One
  that stops half way goes through the gate too, and fails the deploy even when
  healthy. Last, it starts the agent account's Home Manager unit, which does
  nothing when the settings applied and retries them when they failed. Failed
  again, the deploy reports failure but keeps the new system: it passed the gate,
  and a new deploy of the same commit retries the settings. Pulling rather than
  pushing keeps every credential to the server out of GitHub.
- `factory-rollback`, `factory-reboot`, `factory-poweroff` and `factory-gc`
  may be started by `factory` through one polkit rule. GC keeps the current and previous
  generation of every profile, which is all a rollback reaches. It trims a
  user's profiles as that user, since the paths there are that user's to choose.
  `factory-ctl root-shells` runs daily and roots, in `~/.gcroots/<repo>`, the
  default dev shell and flake inputs of each repository's `origin/main`, one
  generation each, so a GC does not send the next `nix develop` back to the
  binary caches. `nix print-dev-env --profile` builds and roots each shell
  without running its shellHook, which is code from the repository that an
  unattended timer has no reason to execute. Shells of other branches stay
  unrooted. `keep-outputs` is off:
  it roots nothing for a `nix develop` without a profile, and would pin the
  build-time closure of everything else that is live.
  Before collecting it unregisters the result links builds left in `/tmp` or
  a `~/.cache` for two days: Nix registers each as an indirect GC root, and
  forgotten ones once pinned 18 GB that no GC could free. Root removes only
  the registration in `/nix/var/nix/gcroots/auto`, never the link itself,
  since an agent chooses that path and could point it anywhere. Worktree
  roots in `~/.gcroots` and `nix develop --profile` generations are left
  alone. `factory-ctl free-disk` deletes the agent's own such links without
  root, systemd-tmpfiles ages `/tmp` out after three days,
  and an hourly check starts `factory-gc` whenever less than 15% of `/` is
  free, above Nix's `min-free` on every size, so it fires before Nix collects
  mid-build.

## Chief

Chief is one session that manages the owner's other agents: a `/chief` run, or
the successor it hands over to. It starts and ends them, relays answers, decides
on plans and questions when a permission of the owner covers them, merges what
the owner approved, closes issues, and deploys on the owner's word. Its server
copies the admin agent's shape and serves `~/chief`.

- **A standing job, written once.** Managed settings hold a `Chief` auto-mode
  entry with chief's duties and limits. `~/chief/CLAUDE.md` holds the same text.
- **The entry has no scope.** Auto-mode entries are prose and hold for every
  session on the box. The entry says it covers chief alone, and not the agents
  chief starts. `chief` checks that its caller leads a chief run.
- **The allow rules have one.** `~/chief/.claude/settings.json` allows
  `Bash(chief *)` and `Bash(factory-ctl wait-deploy *)`, so only sessions in
  that folder skip the classifier for them. A `/chief` run elsewhere has the
  entry but not the rules.
- **Deploys go through the admin agent.** Chief opens an admin session with
  `chief admin`, which quotes the owner's words, and that session runs
  `/deploy`. Chief itself runs only `factory-ctl wait-deploy`, which reads. It
  hands over once the box runs the commit. Repository servers with live sessions
  are skipped, unless the owner ordered all. That is an order to the admin
  agent, not a block.
- **Autonomous mode widens merges and deploys, for the roadmap only.** It is on
  from the owner's own words, logged by chief, until the owner ends it.
  - Chief may then merge an approved roadmap PR of any size, its own policy
    included, once checks are green, the engineer's review is done and the PR
    mostly fits its issue. It may also run a deploy that is on the roadmap.
  - The reason: the owner approved the designed issue, not the code. The PR is
    an empty draft at approval, so all its code is newer.
  - It never covers an unapproved merge, malicious commits, root for an agent,
    weaker protection of secrets or `main`, a rollback, a reboot or a forced
    restart.
  - Chief checks that the mode is on. Auto mode cannot: it does not see chief's
    log.
  - The cost: code the owner never saw can reach `main` and the factory.
- **The approver is a root-owned file.** `chief merge` counts only the approval
  of the login in `/etc/kategory/approver`, which agents cannot edit.
- **A guard against mistakes, not a wall.** All sessions share one uid, so a
  hostile one could start a chief run of its own or bypass `chief`.
- **Not the way into the box.** Unlike the admin server it has no `MemoryMin`.
  Like it, it always restarts, and a deploy leaves it running.
