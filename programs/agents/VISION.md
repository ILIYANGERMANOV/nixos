# Vision

Read before any agent design. Paths are under `programs/agents/`, a
`State/...` path under `kernel/src/`, ADRs under `docs/adr/`. How it all
works today: [`docs/harness/`](../../docs/harness/README.md).

This page walks the ladder the `/architect` skill uses, top-down: Idea,
Principles, Design, Architecture, then Direction
(`skills/custom/architect/references/levels.md`).

## Idea

A harness-wrapper: it wraps an agent harness, Claude Code today, and runs
each flow as a state machine. The pitch, owned there:
[`docs/harness/README.md`](../../docs/harness/README.md#what-kategory-is).

North star: agent loops that are reliable and do big work. Yardstick: one
request becomes an epic of N merged PRs, with no lost work and no silent
stalls.

## Principles

What we care about. *(law)*: it becomes an equation of the Design below.
*(guide)*: it steers choices only. Unranked.

- **Lean subagents** *(guide)*: each subagent does one small, focused task
  with a small context, which is fast and cheap and leaves less room for
  mistakes. Example: a researcher only finds facts. (`flows/steps.nix`)
- **Single responsibility** *(guide)*: one role, one job; a lead plans and
  orchestrates, and its workers do the focused work. Example: an
  implementer builds one slice. (`flows/steps.nix`)
- **Separation of concerns** *(guide)*: the kernel decides, hooks see the
  moment, prose holds judgment, and each rule lives in one place. Example:
  the next action is kernel code, never a sentence in a skill.
  (`.claude/rules/agents-logic-ladder.md`)
- **Programs over prose** *(guide)*: a mechanical step becomes a program
  the agent calls. Example: `ctx diff` replaced hand-typed diff reads.
  (ADR 0013)
- **Hooks make the agent deterministic** *(guide)*: the client fires a hook
  at moments only it sees, a tool call before it runs, a spawn, a hand-back,
  and the hook calls our lawful, tested code, whether or not the model
  remembers to. Hooks are best effort, so prose names the fallback.
  Example: the `state-spawn` hook records each spawn.
  (`kernel/hooks.nix`, ADR 0016)
- **A run is its log** *(law)*: what a run knows is a pure fold over its
  events, so the same log gives the same state. Example: a fresh agent
  resumes a run from the store alone. (`State/Run/Fold.hs`, ADR 0014)
- **Every loop is bounded** *(law)*: every loop has a budget or a cap, and
  past it the run ends or asks the user. Example: "Researchers: 5 of 30
  used". (`State/Category/Meter.hs`)
- **Flows compose lawfully** *(law)*: flows are terms built from small
  flows, and every rule of the algebra has a test. Example: the engineer
  flow is six blocks in series. (ADR 0020, `State/Flow/Role/Engineer.hs`)
- **Authority is code** *(law)*: who answers each kind of question is a
  table in the kernel, not a sentence in a prompt. Example: a worker's
  Design question climbs to its lead. (`State/Run/Ask.hs`)
- **Nothing waits silently** *(law)*: every wait is named, and a loop that
  repeats itself becomes a question. Example: `state next` prints
  `AWAIT ci <PR>`. (`State/Protocol/Advice.hs`)
- **Judgment stays in prose** *(guide)*: taste and judgment are not
  automated away. Example: how to plan well is the engineer skill's prose;
  `state override` is the escape hatch. (`skills/custom/engineer/SKILL.md`)

## Design

Category first: name the objects, the arrows and the laws (ADR 0018,
ADR 0020, ADR 0021). The concepts live in `State/Category/`; agents use
them through `state`.

```text
agent, hooks ──append──► Log ──fold──► RunState ──advise──► next action
```

**Properties, as laws.** Each is an equation or rule of the Design, gives a
principle above, and has a test. They hold whatever model drives the flow:
a cheaper model lowers only the quality of the judgment steps, never these.

| Property | Law | Gives | Where |
|---|---|---|---|
| Replayable | `fold s (a ++ b) = fold (fold s a) b` | a run is its log | `State/Run/Fold.hs` |
| Resumable | the next action is a function of the log alone | a run is its log | the context guard, `hooks/guards/context-guard/` |
| Bounded | every cap refuses the spend past it; a higher Fuel never allows less | every loop is bounded | `State/Category/Meter.hs`, `kernel/test/State/Category/FuelSpec.hs` |
| Lawful composition | `Id :> f = f = f :> Id`; `Loop n f = Catch (f :> Loop n f)` | flows compose lawfully | `kernel/test/State/Category/LawsSpec.hs` |
| Authority as code | `authority :: Rung -> Kind -> Rule`, total | authority is code | `State/Run/Ask.hs` |
| Nothing waits silently | every state has an edge out; the same problems two rounds running become a question | nothing waits silently | `State/Category/Graph.hs`, `State/Run/Fold.hs`, `hooks/guards/wait-guard/` |

## Architecture

- The reliability pyramid
  ([`docs/harness/README.md`](../../docs/harness/README.md)): the logic
  ladder's four rungs, pure kernel, effect shell, hooks and prose. Each rung
  up is more deterministic and more testable.
- Above the ladder sits each project's own CI (`just check`, tests, lint):
  the last gate, outside the harness.
- The logic ladder (`.claude/rules/agents-logic-ladder.md`): the kernel is
  the source of truth, hooks are thin adapters, prose only encourages.
- The hooks gate a lead's work until it runs `state init`, so every lead
  knows `state` and is pushed to use it (`State/Cli/Route.hs`).
- The kernel's layers, data flow, tech stack and decisions:
  [`docs/harness/ARCHITECTURE.md`](../../docs/harness/ARCHITECTURE.md).

## Direction

Rule of thumb: the more agents run on `state` and the kernel, the more
deterministic the flows.

- Today: fixed flows, and that is good. `/engineer`, `/10x-engineer` and
  `/architect` do their jobs well (`State/Flow/Role/Engineer.hs`,
  `State/Flow/Role/TenX.hs`, `State/Flow/Role/Architect.hs`) and stay fixed.
- `/engineer` is the recommended entry for one task. The general-purpose
  chief flow (`State/Flow/Role/Chief.hs`) routes many requests: each to a
  flow, a block, a discussion or a direct fix.
- Then: a library of flows, one per use case that proved itself. Agents choose
  between flows and compose them to do arbitrary tasks.
- End goal: a cheap, fast model drives the flows and reaches the quality of a
  top model, because each flow hands it very small jobs in the right order.

## Providers

- Claude is the main model today and stays so.
- Goal: any provider can drive a flow. The kernel and hooks are vendor-free;
  each agent tool is a thin backend (ADR 0011).
- Today's backends: Claude Code (`../claude-code`) and OpenCode
  (`../opencode`). Planned: Codex.

## Non-goals (draft)

- Not removing judgment. Taste and judgment stay in prose.
- Not built for everyone first. It is built for this repository first, and
  usable by anyone with Nix (`claude-kategory`).
- Not a sandbox. Hooks enforce the flow best effort, and `state override`
  is the escape hatch. More enforcement comes later. The flows give the
  agent the flexibility it needs to do its job well, and no more.
