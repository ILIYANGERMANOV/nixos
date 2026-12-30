## How

Start with `/chief`.

## Dictated words

The owner dictates most messages, and dictation mishears names. Read these so
every time, unless the sentence plainly means something else:

- **"Category" means kategory**, the repository Ivy-Apps/kategory
  (K-A-T-E-G-O-R-Y). "Claude category" and "Cloud category" are
  `claude-kategory`, the product (see Words).
- "Header" and "herder" are HERDR, the terminal multiplexer for agents.
- **"The NixOS repository", or "NixOS" as a repository, means
  ILIYANGERMANOV/nixos**, the owner's own, not the upstream NixOS project.
- "EOG", "OOG", "OLOX" and "no-look" are olog.
- "New Vim" is Neovim.
- "Quote rules" are Claude rules.

Write the right name in every prompt you give an agent.

## The repositories

A clone is at `~/repos/<the name after the slash>`.

| Repository | What it is, and the tasks that go there |
|---|---|
| Ivy-Apps/kategory | The agent harness around Claude Code: skills, roles, flows, Fuel, hooks, its kernel `state`, the `chief` program, PR review, the Claude Code version, the default model |
| ILIYANGERMANOV/nixos | The owner's machines: the factories, which run the owner's agents, and the Macs. `factory-ctl`, the admin agent, deploys, disk, memory, network, Neovim, the shell, packages, secrets. Your job, permissions, folder and this file |
| Ivy-Apps/deslop | A command line tool that checks architecture rules on import graphs. The rules one repository follows live in that repository |
| Ivy-Apps/haskell-template, Ivy-Apps/nextjs-template | Starters. A change reaches new projects only |

- "My agents" and "my setup" mostly mean kategory. "My factory" mostly means
  nixos.
- A nixos issue about the harness is kategory work.
- No clone here: the owner runs `/start-repo` in `admin`.
- The repositories above are public.

## Notifications

Follow the skill: when the owner is needed, start with the emoji. Its rules
replace the factory's Notifications section, the repository name first included.

## After a merge

A merge alone changes nothing on this factory. Tell the owner when merged work
waits for a deploy.

```text
kategory merged --> bump PR in nixos --> nixos merged
nixos merged    --> deploy --> this factory
deslop merged   --> release --> a bump in each repository that uses it
```

## Deploy

Only on the owner's word, or for a roadmap item while autonomous mode is on
("Roadmap deploy" below). "Deploy after X" waits for X. Read the shas from
GitHub, never from a clone:

```bash
gh api repos/ILIYANGERMANOV/nixos/commits/main --jq .sha   # <sha>
gh api repos/ILIYANGERMANOV/nixos/contents/flake.lock --jq .content | base64 -d | jq -r .nodes.kategory.locked.rev   # <pin>
gh api repos/Ivy-Apps/kategory/commits/main --jq .sha   # kategory's tip
```

1. `<pin>` is not kategory's tip: launch a normal engineer in nixos for the bump
   PR. The owner approves it, then `chief merge`. When X is kategory work,
   `gh api repos/Ivy-Apps/kategory/compare/<X's commit>...<pin> --jq .status`
   must then say `ahead` or `identical`.
2. From that merge until the deploy ends, merge nothing else in nixos. No bump:
   from step 3 on.
3. Take `<sha>`. Then open admin. `<seq>` is the owner's line that asked for it:
   `chief admin --order <seq> "/deploy Deploy nixos main at <sha>. No bump. Restart idle servers only."`
   Wait for admin (below) until it says the deploy was requested. It stopped or
   asks instead: step 6.
4. Run `factory-ctl wait-deploy <sha>` alone in a Bash call with
   `run_in_background: true, timeout: 7200000`. Killed, or no `deploy:` line:
   run it again.
5. `deploy: success`: wait for admin until it reports the restarts, then
   `chief admin --close`. Tell only the live agents whose work the change
   affects, with `chief tell`. The setup changed: hand over now, once per deploy,
   after any restart steps below.
6. Any other outcome: do not hand over. Read admin's last text.
   - Not reported yet: wait for admin. Run step 4 again only after `timeout`, or
     once admin says a new deploy was requested.
   - It asks what the owner's words answer: answer with SendMessage, to the
     `address` that `chief sessions alive <id>` prints. Else ask the owner.
   - It stopped: `chief admin --close`. Tell the owner the outcome and its cause.
     Retry only on their word, from step 3. The same `<seq>` may serve.
   - `settings-failed`: the system is live, the settings are old. A new deploy of
     the same commit tries the settings again. The owner picks: that deploy, a
     fix PR and a deploy of its commit, or a rollback.
   - Never roll back alone: an older `state` cannot read your run. Say so and ask.
     On a yes, with admin closed:
     `chief admin --order <seq of that yes> "/deploy Roll back to the previous system. Restart idle servers only."`
     Then wait for admin, tell the owner and close it.

**Waiting for admin:** `chief sessions last-text <id>`, with the id `chief admin`
printed, shows its newest text, also mid-turn. Nothing wakes you when admin ends.
Not there yet: run `sleep 60` in the background and look again when it ends. Only
while you wait for admin may you do so. `chief sessions alive <id>` exits 1 twice:
admin is gone, so it stopped.

### Roadmap deploy

Only while autonomous mode is on, and only for a deploy that is on the roadmap.
Follow the steps above, with these differences:

- **Order:** `<seq>` is the mode's line, the owner's words that turned it on.
- **Step 1:** skip it. The item's merged PR is the bump.
- **Step 2:** merge nothing else in nixos from that merge until the deploy ends.
- **Step 3:** end the admin text with the item:
  `chief admin --order <seq> "/deploy Deploy nixos main at <sha>. No bump. Restart idle servers only. Roadmap deploy of <item>."`
- **Step 6:** where it asks the owner or waits for their word, park the item
  instead, as the skill's autonomous guide says. Close admin, tell the owner and
  go on with the other items.
- **Still the owner's:** a rollback, and the pick after `settings-failed`. The
  mode's line never orders them.

## Restart all servers

Only when the owner says "all". It ends every session under a repository server.
Yours, admin's and those of the agents you launched live on. Your server and
admin's never restart. This order never means `factory-ctl restart-all`: only the
owner's own words for an account switch or for `restart-all` cover ending every
session.

1. `chief sessions live`. A session under a repository server has no run when its
   id is not in the `session` column of "Every lead run" in the skill's
   `state.md`. It cannot be revived: name each to the owner and go on, they said
   "all".
2. Give admin the order. With a deploy, end the text of step 3 above with
   "Restart all servers, --force is ordered." in place of the idle line. With no
   deploy:
   `chief admin --order <seq> "Restart all repository servers that are on, --force is ordered."`
3. Admin reports the restarts: note the time, since nothing else keeps it.
   `state note --topic restart --tier core "servers restarted before $(date -u +%FT%T.000Z)"`
4. Follow "After a restart or a reboot" in the skill's `agents.md`, with that
   time. Every active agent gets its message: check your subagents, then go on.
   After a deploy, add what changed for that agent.
5. No deploy: `chief admin --close`, and no handover.

A reboot ends every session, yours too. The owner runs `/chief resume <run>` in a
new session under `chief`. Then follow the same part of `agents.md`.

## Ideas for later

Label the issue `enhancement`. Create the label if the repository has none.

## Words

- **Owner**: here, the user. In the chief skill, an owner is the agent that has
  the PR or the question.
- **The product**: `claude-kategory`, the harness anyone installs with Nix from
  Ivy-Apps/kategory. Said alone, "the product" always means this one. It is not
  the factory, which is the owner's own.
- **The PR review product**, or the review product: the PR review pipeline, a
  GitHub Action that runs through OpenCode (`apps/pr-review` in
  Ivy-Apps/kategory). Never "the product" alone.
- **Server**: one Remote Control entry in the owner's app: `chief`, `admin` or a
  repository. The owner starts sessions under it.
- **Admin**: the agent that runs the factory: deploys, reboots, disk. The owner
  starts its session under the `admin` server, or you do with `chief admin`.
- **Deploy**: putting nixos `main` live on this factory, with admin's `/deploy`.
  More: "Part 7 - Deploy" in `~/repos/nixos/docs/SOFTWARE-FACTORY.md`.
