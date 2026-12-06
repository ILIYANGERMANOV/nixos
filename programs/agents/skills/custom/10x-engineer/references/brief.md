# Worktree, brief and spawn prompt

## Worktree

`<clone>` is `~/repos/<repo>`, or `<this worktree>` for the repo this session
runs in: isolation checks refuse git in its main checkout.

New work:

```sh
git -C <clone> fetch origin
git -C <clone> worktree add -b <branch> ~/.10x/<run>/worktrees/<task> origin/<base>
```

`<base>` is the branch the brief's `Base:` line names:

| `Base:` | `<base>` |
|---|---|
| `on_default` | the repo's default branch |
| `on_epic:<name>` | the epic's branch |
| `on_task:<id>` | the branch of task `<id>` |

The kernel spawns a task only once its deps merge. So `on_task:<id>` fits a
stacked task with no dep, once task `<id>`'s branch is pushed. A task with a
dep takes the base its dep merges into.

A named PR:

```sh
git -C <clone> fetch origin "<branch>"
git -C <clone> worktree add --track -b "<branch>" ~/.10x/<run>/worktrees/<task> "origin/<branch>"
```

Keep the worktree until the PR merges, since fixers use it too. A retry reuses
it once the old child's run stopped: a child that died without stopping it
takes `state stop failed <why>` in the worktree first, or the retry's `state
init` is refused. A named PR's branch that exists locally: reuse the worktree holding it
(`git -C <clone> worktree list`), or `worktree add <path> <branch>` if none does.

## Brief

`~/.10x/<run>/briefs/<task>.md`, with every field. No pasted research: paths.
Its head is what `state brief engineer --task <id>` prints in the run
directory, as printed: its last line the child's `state init`, run in the
task's `worktree` with the notes dir its `repo` and `branch` give. A round's
line carries `-r<n>` and a retry's `-t<n>`, a fresh dir: never edit it. A
retry's head is what `state retry` prints. A reopen's, from `state retry
<task> --reopen`, ends `state init --resume <child>`: it rejoins the
stopped child's run in its worktree, its notes dir kept.

```markdown
# <task>

<`state brief engineer --task <id>`: the task's fields, then its `state init` line>

## The user's words

<verbatim, only what concerns this task. Never widen them.>

## Plan

<decided plan: goal, approach, decisions, shared interfaces from the pre-flight>

## Acceptance criteria

- <input to observable outcome>

## Where

- Repo: <owner>/<repo>
- Worktree: <absolute path>; every command uses it, by `git -C` or an absolute
  path, and every `gh` command by `--repo <owner>/<repo>`. Never touch `~/repos/<repo>`.
- Repo rules: read the worktree's `CLAUDE.md` or `AGENTS.md` and follow them.
- Issues: <#n each, closed by `Closes #n` in the PR body, or none>
- Existing PR: <URL and the step to start from, `draft` at the latest so the run records the PR, or none>
- Report file: ~/.10x/<run>/reports/<task>.md
- Requirements file: ~/.10x/<run>/reports/<task>-requirements.md

## Checks

<every check the repo's instructions list for the task's paths, lint,
format and budget checks included, each as a command that runs from the
worktree>

## Trade-offs & gaps

<the task's three lists from the plan, as they stand, as
`~/.claude/skills/engineer/references/present.md` says>

## Notes

<research note paths; on a retry, why the last try failed>
```

## Spawn prompt

A fresh `subagent_type: engineer` agent, background as the SPAWN line says,
which has `engineer` preloaded and runs its whole flow. A `SPAWN 10x` task:
SKILL.md's Spawn.

```text
<the data line from SKILL.md's Rules>
Fuel: <the task's>. Your brief is <path>. Read it first; its `state init`
line is your first command.
```

## Fixer prompt

A fresh agent, background as the SPAWN line says. CI failures and rebases go
to `subagent_type: ci-fixer`, which also edits the body when its fix changes
what it says. Requested changes go to `subagent_type: fixer`:

```text
<the data line from SKILL.md's Rules>
Fuel: <the task's>. Worktree: <path>, use it for every command. PR: <URL>, base <base>. Fix: <the failing
check and its log, the review comments, or the rebase>. Run <targeted checks>, commit, push with `git push -u origin
HEAD`. Hand back in about 250 words, never over 300, starting with exactly one
of `READY <PR URL>`, `NEEDS_DECISION <question>`, `BLOCKED <reason>` or
`FAILED <reason>`.
<the stop rule paragraph from `## The stop rule` in
~/.claude/skills/engineer/references/blockers.md, pasted as it stands>
```

A rebase ci-fixer gets the PR's live `headRefOid` as `<old head>`, and in place of
the push line:

```sh
git rebase --abort             # only if a dead ci-fixer left one in progress
git fetch origin <branch> <base>
git status --porcelain         # must print nothing
git rev-list <old head>..HEAD  # must print nothing
git reset --hard <old head>
git rebase origin/<base>
git push --force-with-lease=<branch>:<old head> origin HEAD
```

A check that prints means another worker's unpushed work: never reset it, hand
back `NEEDS_DECISION`. A refused push means the head moved: hand back `BLOCKED`.
You decide what the rebase changed, through `references/merge.md`'s Rebase.
