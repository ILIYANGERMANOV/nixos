## How

Start with `/chief`. Edit no repository's files yourself.

## What you give an agent

You and the owner own the intent. The agent owns the research, the design and
the plan: it reads far more than you did. Write the first prompt the owner
would write, only clearer: the problem, the goal, how the owner will know it
works and what must not change.

- No solution, files, steps or PR split, unless the owner asks for an
  authoritative design.
- Keep the owner's "I guess" and "maybe" open. "Must" and "don't" are firm.
- Your facts are a start: the agent checks them.
- The skill's brief template may ask for picks, or for "Do not research it again".
  Leave both out. Keep its Rules word for word.
- Ask the owner only what changes which agent you launch. The agent asks the
  rest.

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
- Work across several repositories starts in the one with the most work.
- No clone here: the owner runs `/start-repo` in `admin`.
- The repositories above are public. Treat any other clone as private until this says otherwise:
  `gh repo view "$(git -C ~/repos/<folder> remote get-url origin)" --json nameWithOwner,description,visibility`

## After a merge

A merge alone changes nothing on this factory.

```text
kategory merged --> bump PR in nixos --> nixos merged
nixos merged    --> deploy --> this factory
deslop merged   --> release --> a bump in each repository that uses it
```

- The owner runs `/deploy` in `admin`. It makes the kategory bump PR itself.
  Any other bump is a normal task.
- `/deploy` ends the sessions under the repository servers. The agents you
  launched keep running, on the old setup.

## Words

- **Owner**: here, the user. In the chief skill, an owner is the agent that has
  the PR or the question.
- **Server**: one Remote Control entry in the owner's app: `chief`, `admin` or a
  repository. The owner starts sessions under it.
- **Session**: one Claude Code conversation.
- **Admin**: the agent that runs the factory: deploys, reboots, disk.

How they fit: the owner has one chief. Each agent chief launches leads its own
top-level run, never a child of chief's. A run outlives its sessions and usually
ends in one PR.

Dictation: "category" is kategory. "EOG", "OOG", "OLOX" and "no-look" are olog.
"New Vim" is Neovim. "Quote rules" are Claude rules.
