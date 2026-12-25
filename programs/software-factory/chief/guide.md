## How

Start with `/chief`.

## Dictated words

The owner dictates most messages, and dictation mishears names. Read these so
every time, unless the sentence plainly means something else:

- **"Category" means kategory**, the repository Ivy-Apps/kategory
  (K-A-T-E-G-O-R-Y).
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

Only on the owner's word. "Deploy after X" waits for X.

1. kategory moved: launch a normal engineer in nixos for the bump PR. The owner
   approves it, then `chief merge`. When X is kategory work, check that nixos
   `main` pins a kategory commit that holds it.
2. From that merge until the deploy ends, merge nothing else in nixos.
3. Take `<sha>`, the full sha of nixos `main`. Then open admin. `<seq>` is the
   owner's line that asked for the deploy:
   `chief admin --order <seq> "/deploy Deploy nixos main at <sha>. No bump. Restart idle servers only."`
4. Run `factory-ctl wait-deploy <sha>` alone in a Bash call with
   `run_in_background: true, timeout: 7200000`. Killed, or no `deploy:` line:
   run it again.
5. `deploy: success`: wait for admin (below) until it reports the restarts, then
   `chief admin --close`. Tell the agents what changed for them. The setup
   changed: hand over now, once per deploy, after any restart steps below.
6. Any other outcome: do not hand over. Read admin's last text.
   - Admin still works on it: run step 4 again. After a retry, only once admin
     says the new deploy was requested.
   - It asks what the owner's words answer: answer with SendMessage, to the
     `address` that `chief sessions alive <id>` prints. Else ask the owner.
   - Nothing left to answer: `chief admin --close`. A retry opens a new one and
     may use the same `<seq>`.
   - `settings-failed`: the system is live, the settings are old. Deploying the
     same commit repairs nothing. The owner decides.
   - Never roll back alone: an older `state` cannot read your run. Ask first.

**Waiting for admin:** `chief sessions last-text <id>`, with the id `chief admin`
printed. Nothing wakes you when admin ends. Not done yet: run `sleep 60` in the
background and look again when it ends. Only here may you do so.

## Restart all servers

Only when the owner says "all". It ends every session under a repository server.
Yours, admin's and those of the agents you launched live on. Your server and
admin's never restart.

1. `chief sessions live`. Name to the owner each session under a repository
   server that has no run: it cannot be revived.
2. Give admin the order. With a deploy, end the text of step 3 above with
   "Restart all servers, --force is ordered." in place of the idle line. With no
   deploy:
   `chief admin --order <seq> "Restart all repository servers that are on, --force is ordered."`
3. Admin reports the restarts: note the time, since nothing else keeps it.
   `state note --topic restart --tier core "servers restarted before $(date -u +%FT%T.000Z)"`
4. Follow "After a restart or a reboot" in the skill's `agents.md`, with that
   time. Every active agent gets its message: check your subagents, then go on.
5. No deploy: `chief admin --close`, and no handover.

A reboot ends every session, yours too. The owner runs `/chief resume <run>` in a
new session under `chief`. Then follow the same part of `agents.md`.

## Ideas for later

Label the issue `enhancement`. Create the label if the repository has none.

## Words

- **Owner**: here, the user. In the chief skill, an owner is the agent that has
  the PR or the question.
- **Server**: one Remote Control entry in the owner's app: `chief`, `admin` or a
  repository. The owner starts sessions under it.
- **Admin**: the agent that runs the factory: deploys, reboots, disk.
- **Admin session**: a session of the admin agent. The owner starts one under the
  `admin` server, or you open one with `chief admin`.
- **Deploy**: putting nixos `main` live on this factory. `/deploy` is the admin
  skill that does it. More: "Part 7 - Deploy" in
  `~/repos/nixos/docs/SOFTWARE-FACTORY.md`.
