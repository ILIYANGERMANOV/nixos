# Glossary

The words the harness's flows, briefs and tools use, one entry per concept.
Write the bold term, never a word under _Avoid_, so the next agent reads one
meaning.

## Runs and flows

**Flow**:
A typed graph of steps the `state` kernel drives, such as `engineer`, `10x`,
`architect` or `review`. The role named after one leads it.
_Avoid_: workflow, pipeline

**Run**:
One execution of a flow: an append-only event log that `state init` starts
and `state next` reads to say what comes next.
_Avoid_: session

**Step**:
One node of a flow, with its runner (the lead itself or a role) and the task
text that runner gets.
_Avoid_: state, state name, row

**Block**:
A small typed sub-flow the named flows compose, such as gather, research or
build.
_Avoid_: for the text `state render` prints, say rendered block

**Gather**:
The engineer flow's opening block, which collects facts before planning:
researchers first, then an interview with the user.

**Outcome**:
A named exit from a step, logged with `state record`. The kernel refuses a
name the step does not list.

**Refusal**:
The kernel's rejection of a command or an outcome, printed with `fix:` lines.

**`fix:` line**:
A refusal's remedy, one shell line that runs as written: a `state` command,
or steps joined by ` && ` that run in order. A trailing `# ...` comment says
when it applies. Fill only its `<...>` placeholders, the values you decide.
Several `fix:` lines are alternatives, the likeliest first: run the one that
fits. A refused handover instead prints one per missing item or agent: run
each whose `#` comment applies. Then
rerun what was refused, unless a fix line already did.

**Packet**:
The text `state resume` prints so a fresh agent can take a run over, by
tier: core in full, each useful item one line with its cost in tokens and
the command that loads it, the archive a count. A BIG item (over 10k tokens)
may have a digest: a summary registered `--from` it with the label `digest`,
not a hash.

**Wake**:
An event that resumes a lead after it ended its turn: a hand-back, a CI
result or the user's message.

**Child run**:
A run that a step of another run starts, such as each task's engineer run
under a 10x lead. The run that started it is its parent.

**Notes dir**:
The run's directory under `/tmp` that holds its plan and notes.

## Agents

**Lead**:
The agent that drives a flow and owns its run: it spawns workers, records
outcomes and answers to its caller or the user.
_Avoid_: main agent, orchestrator

**Orchestrator**:
The rung above a lead: the 10x lead, which drives one engineer run per task.
_Avoid_: for the agent that spawned you, say caller

**Rung**:
One level of the chain a question climbs: worker, lead, orchestrator, then
the user.

**Worker**:
The lowest rung: a subagent that runs one step's task and hands back.

**Subagent**:
An agent another agent spawned with the Agent tool. It cannot ask the user.
_Avoid_: child (that word is for runs)

**Caller**:
The agent that spawned you and reads your hand-back.
_Avoid_: parent, orchestrator

**Role**:
A named subagent type, spawned by `subagent_type`, with its own prose and
tools. One that leads a flow also sits on a rung.
_Avoid_: agent type, `general-purpose`

**Brief**:
The prompt one agent writes to spawn another, always with a `Fuel:` line. A
step's task text is part of it.
_Avoid_: spawn prompt

**Hand-back**:
A subagent's final report to its caller. Ending its turn sends it.
_Avoid_: return, summary

**Line 1**:
The first line of a hand-back, which the kernel parses: one token and its
payload, from the token list every step brief carries. A review-lead's report
opens with its findings table instead.

**Gap**:
A flaw in the harness itself that cost a run: in a flow, its prose or its
tools. Tech debt in the code under change is not one.

**Guard**:
A hook that blocks an accident before it costs context or leaks a secret: a
large read, a foreground wait, a context past its limit, a secret read. Its
message says what to do instead.

## Work

**Task**:
One unit of a 10x breakdown, with an id and dependencies, that one engineer
run delivers as a PR.
_Avoid_: for the text a step gives its runner, say task text

**Slice**:
One unit of an engineer's plan: one implementer's brief, plus the slices whose
merged work it builds on. A fix slice is one fixer's share of a pick's findings
and Not met requirements.

**Epic**:
An integration branch that collects the PRs of a run's tasks.

**Fuel**:
The spend level the user picks: Low, Balanced or Max. It names the tokens
and time the user will spend; your Fuel rows say what each level changes.

**Fuel row**:
One line of a role's Fuel table in its skill, a cell per level. A step that
names its row reads the cell for the level its brief carries.

## Review

**Tier**:
The review-lead's risk class for a diff: docs-only, code or sensitive. The
highest match wins.
_Avoid_: risk level

**Finding**:
One problem a reviewer raises, with one severity: one line of the review
table.
_Avoid_: row, issue

**Round**:
One pass of a loop. In review: a review, then its fix slices.
_Avoid_: iteration

**Pick**:
The engineer's review step that chooses which findings to fix and records the
verdicts; its outcomes end in `.loop` or `.final`. In `architect`, the hub
every action returns to.

**Requirement**:
One line that must hold, with its source. Verdicts key on it.

**Verdict**:
A judgement on one requirement: Met, Not met or Unverified.

**R0, V0, S0**:
The PR body's fixed work items: R0, a pr-describer's, writes its full facts;
V0, a pr-visualizer's, adds its visuals; S0, a pr-simplifier's, shortens it
and ends with `Simplified: <sha>`.

**Touches**:
A fixer's report line naming the interface, data model or auth its fix
changed. It decides whether a full review follows.

**Security topic**:
An area a task flags as security-sensitive: CI, auth, database or secrets.

## Instructions

**Profile**:
The vendor-free part of one agent setup: its skills, instructions, MCP
servers, tools on PATH and hooks. A setup folds several.
_Avoid_: flavor (the launch wrapper that folds them)

**Topic**:
An instruction file loaded at the last layer, after agent, context and role,
such as the engineering or Fuel instructions.
_Avoid_: for a task's sensitive area, say security topic
