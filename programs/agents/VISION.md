---
# Loaded in full, as the rule `.claude/rules/agents-vision.md` (a symlink to
# this file), when an agent reads a harness file. Holds every path of
# `.claude/rules/agents-logic-ladder.md`; the `agents-vision` flake check
# guards that.
paths:
  - "programs/agents/**"
  - "adapters/agents.nix"
  - "programs/claude-code/**"
  - "programs/opencode/**"
  - "programs/codex/**"
  - "adapters/claude-code.nix"
  - "docs/harness/**"
---

# Vision

Kategory exists so that an engineer can hand big software work to agent loops and trust the result.
It serves its author today, and engineers and companies that ship fast tomorrow.
It owns exactly one thing: running agent work as deterministic, resumable, observable flows.

Read before any agent design.
A fresh agent should predict the author's answer to a harness question from this page alone.
Paths are under `programs/agents/`, a `State/...` path under `kernel/src/`, ADRs under `docs/adr/`.
How it all works today: [`docs/harness/`](../../docs/harness/README.md).

This page walks the ladder the `/architect` skill uses, top-down: Idea, Principles, Design, Architecture, then Direction (`skills/custom/architect/references/levels.md`).
Providers and Scope close it.

## Idea

A harness-wrapper: it wraps an agent harness, Claude Code today, and runs each flow as a state machine.
The pitch, owned there: [`docs/harness/README.md`](../../docs/harness/README.md#what-kategory-is).

North star: agentic engineering.
The user owns the idea, the principles and a high-level design, and gives a direction, often imprecise.
The 10x engineer interviews the user and researches until the direction is precise.
Once the plan is confirmed, the user lets go, and the harness moves the work from point A to point B through PRs, on its own.
The ideal path is the diagonal from A to B.
Real runs zigzag, because agents and users make mistakes.
The harness keeps agents on the path: the more of the flow the kernel decides, the fewer wrong turns, even for weaker models.
Yardstick: one very large task reaches B unattended, as an epic of N merged PRs, with no lost work and no silent stalls.

## Principles

What we care about.
*(law)*: it becomes an equation of the Design below.
*(guide)*: it steers choices only.
Unranked, save the first: easy work through tools is the core principle, and the rest serve it.

- **Easy work through tools** *(guide)*: agents do their work well when we hand them the right tools and processes.
  We cannot control an agent; we control that it uses the right flows.
  The `state` kernel is the core tool; a new tool comes when it pays off.
  Example: `state next` tells an agent its next action, so it never works it out. (`State/Protocol/Advice.hs`)
- **Small, deep API surface** *(guide)*: a tool has few commands, and each fits many tasks.
  We generalize until one command covers a family of uses, after the Unix file API, Haskell and category theory.
  A new command that repeats an old one is a duplicate.
  Example: `state record` takes every step's outcome through one command. (`State/Cli/Command.hs`)
- **Correct flows, nothing more** *(guide)*: the kernel guarantees deterministic execution and correct flows.
  The kernel blocks only what it is certain must be blocked, so legitimate work always runs: a force push of a rebased branch, an `rm -rf` the task needs.
  Example: past agent-added hooks that restricted `git push` and merges hurt and protected nothing.
- **Lean subagents** *(guide)*: each subagent does one small, focused task with a small context, which is fast and cheap and leaves less room for mistakes.
  Example: a researcher only finds facts. (`flows/steps.nix`)
- **Single responsibility** *(guide)*: one role, one job; a lead plans and orchestrates, and its workers do the focused work.
  More single-responsibility steps give better quality, even on weaker models.
  Example: an implementer builds one slice. (`flows/steps.nix`)
- **Separation of concerns** *(guide)*: the kernel decides, hooks see the moment, prose holds judgment, and each rule lives in one place.
  Example: the next action is kernel code, never a sentence in a skill. (`.claude/rules/agents-logic-ladder.md`)
- **Programs over prose** *(guide)*: a mechanical step becomes a program the agent calls.
  Everything that can be a deterministic check is one, in CI where it can be, never an agent's judgment.
  A repo's setup is part of quality: CI, tooling, tests and agent rules.
  Templates give popular stacks such a setup, and the harness's own repo has an excellent one.
  Example: `ctx diff` replaced hand-typed diff reads, and a CI link check replaced reviewers reading links. (ADR 0013)
- **Hooks make the agent deterministic** *(guide)*: the client fires a hook at moments only it sees, a tool call before it runs, a spawn, a hand-back, and the hook calls our lawful, tested code, whether or not the model remembers to.
  Guarantees rest only on the hooks that fire reliably: PreToolUse, SessionStart and Stop.
  Every other hook is best effort, so prose names the fallback.
  Example: the `state-spawn` hook records each spawn. (`kernel/hooks.nix`, ADR 0016)
- **A missed hook never blocks** *(law)*: a hook blocks or gates work only when it provably fires; a best-effort hook that misfires or never fires must not block an agent or strand a run.
  Where a hook is best effort, the instructions say so and name the fallback: the lead records what the hook did not.
  The hook's record and the lead's are the same event, so recording twice equals recording once.
  One carve-out: a review run a user starts is strict and closes override, void, hand spawns and piped hand-backs; there a missed hook costs a respawn, never a pipe. Child reviews keep every fallback (ADR 0026).
  Example: when `state next` does not count a spawned worker as running, the lead runs `state record <step>.spawned`. (`.claude/rules/agents-logic-ladder.md`)
- **Handover by design** *(guide)*: a long run moves to a fresh agent through a kernel handover, the only way it outlives a context window.
  Agents record important facts while they work, by design and by process.
  Asked to hand over, an agent fills the last gaps, and the kernel refuses an incomplete handover.
  A successor starts small and focused and loads big files on demand; a handover never fills most of its context.
  Example: a handover that lacks the run's goal or plan is refused. (`State/Cli/Resume.hs`)
- **A limit never kills a run** *(law)*: a vendor limit pauses a run, never ends it: every pause ends in a resume or a handover.
  A vendor limit is the context window, which our context guard watches, or a 5-hour or weekly usage limit.
  The goal: at the guard the lead starts nothing new, lets in-flight work finish and records a handover; a successor then resumes from it in fresh context.
  The goal: a usage limit waits for its reset, then the run resumes the same way.
  A Fuel cap is not a vendor limit: it still ends the run or asks the user (Every loop is bounded).
- **Necessary and sufficient context** *(guide)*: an agent gets all the high-value context that applies to its task, and nothing of zero value.
  Context is chosen by ROI: a built-in for a tool or a platform the task never touches costs tokens and gives nothing.
  The goal: loading is lazy but deterministic, so the same task loads the same context.
  The goal: we own the mechanism, agent- and vendor-agnostic and reliable, and it reads the setups repos already have (Claude rules, Cursor rules, `AGENTS.md`).
  Its exact design is open; today the mechanism is Claude Code's native rules.
  Example: this page loads only when an agent reads a harness file (`.claude/rules/agents-vision.md`).
- **Clear output first** *(guide)*: `state` prints the most informative, easiest-to-understand text, clear even to smaller, cheaper agents; within that, the context stays small.
  Example: an advice's first line is the action, and each indented line is one fact in words, never a bare code. (`State/Protocol/Advice.hs`)
- **Three resources** *(guide)*: a flow spends tokens and time to buy quality, and the goal is to measure all three.
  Today we measure the time per step and the tokens per subagent span, cache reads and cache creation among them (OpenTelemetry GenAI's `cache_read` and `cache_creation`); a cache miss is expensive.
  Tokens: the goal is to see where the context went in each step.
  Time: from the request to a PR ready for review, minus the time the run waits on the user.
  Quality: the user's verdict, a score from 1 to 10 plus optional free text.
  The goal: the harness asks for it once a PR is ready for review and stores it with its tokens and time.
  The verdicts feed the harness's future self-improvement.
  Review-finding counts are not quality: agents should find and fix findings, and the count depends on the work.
  A flow change aims for the same quality or better at a lower cost.
  A change whose effect is uncertain is an experiment: a dry run, the harness run unmerged, or merge, test and revert; it stays only when the user's verdicts show it better.
- **Speed over quota** *(guide)*: a confirmed run takes the fastest efficient path from A to B and ignores quota.
  Running out of quota is the user's call.
  The goal: it runs independent tasks in parallel from the dependency graph, at most 10 engineers at once.
- **Ask, never guess** *(guide)*: before the plan is confirmed, an open decision goes to the user, never to a guess.
  Planning is always driven: an interview and a plan the user confirms.
- **Never block after confirm** *(guide)*: after the plan is confirmed, the run decides alone and logs each decision.
  It is one simple rule, easy for a weak model to follow.
  The goal: work outside the scope becomes a follow-up issue.
  A dangerous decision is still made: an irreversible data or stored-format change, auth, secrets or a deploy.
  The goal: it is flagged IMPORTANT, in bold in its PR body, and never blocks a merge.
  The goal: the end report lists all decisions, IMPORTANT first.
  The user may check in and correct a decision; nobody has to watch.
  The goal: each decision is visible in the PR body and in `state`.
  A Fuel cap still applies (Every loop is bounded).
- **House rules first** *(guide)*: in a foreign repo, its written rules win over ours on each point they cover, and security and data safety never yield.
  Where the repo is silent, unclear or unset, our engineering rules apply, and the harness suggests the missing setup.
  A consistent, well-thought unwritten pattern fills only the gaps ours leave and never overrides ours; on such a clash an agent that can ask asks, else it follows ours and logs it.
  The one statement of the rule: `instructions/agent.md`, Repo rules.
  Our PR format maps onto the repo's PR template.
  Success in a foreign repo: its reviewers like the PR, without it mimicking past PRs.
- **Focused logs** *(guide)*: we store our own focused log of questions, answers and events.
  Example: `state report` reads the run's events. (`State/Cli/Query.hs`)
- **A run is its log** *(law)*: what a run knows is a pure fold over its events, so the same log gives the same state.
  Replay rebuilds and inspects a run with maximum reproducibility and shows its bottlenecks.
  Example: a fresh agent of any role resumes a run from the store alone. (`State/Run/Fold.hs`, ADR 0014)
- **A run is observable** *(law)*: every run logs enough events to tell roughly what happened and where the bottlenecks were.
  An observation-only event is part of the log and folds to a no-op: it never changes what the run knows.
  Example: an agent's error, a session's end, a watchdog wait and a wake decision are observations. (`State/Run/Observation.hs`)
- **Every loop is bounded** *(law)*: every loop has a budget or a cap, and past it the run ends or asks the user.
  Example: "Researchers: 5 of 30 used". (`State/Category/Meter.hs`)
- **Flows compose lawfully** *(law)*: flows are terms built from small flows, and every rule of the algebra has a test.
  Example: the engineer flow is six blocks in series. (ADR 0020, `State/Flow/Role/Engineer.hs`)
- **Authority is code** *(law)*: who answers each kind of question is a table in the kernel, not a sentence in a prompt.
  Example: a worker's Design question climbs to its lead. (`State/Run/Ask.hs`)
- **Nothing waits silently** *(law)*: every wait is named, and a loop that repeats itself becomes a question.
  Example: `state next` prints `AWAIT ci <PR>`. (`State/Protocol/Advice.hs`)
- **No agent stays stuck** *(law)*: a lead that falls silent is woken within 30 minutes and runs `state next`.
  The goal: it then continues or hands over to a successor, and the same timer keeps the 1-hour prompt cache warm.
  A wake with nothing to do is a no-op, so a healthy run never notices it.
  It covers a stalled worker and a CI event that never arrives.
- **Judgment stays in prose** *(guide)*: taste and judgment live in prose, where the model weighs each case.
  Example: how to plan well is the engineer skill's prose; `state override` is the escape hatch, except in a strict review run. (`skills/custom/engineer/SKILL.md`)

## Design

Category first: name the objects, the arrows and the laws (ADR 0018, ADR 0020, ADR 0021).
The concepts live in `State/Category/`; agents use them through `state`.

```text
agent, hooks ──append──► Log ──fold──► RunState ──advise──► next action
```

**Properties, as laws.**
Each is an equation or rule of the Design, gives a principle above, and has a test.
They hold whatever model drives the flow: a cheaper model lowers only the quality of the judgment steps, never these.

| Property | Law | Gives | Where |
|---|---|---|---|
| Replayable | `fold s (a ++ b) = fold (fold s a) b` | a run is its log | `State/Run/Fold.hs` |
| Resumable | the next action is a function of the log alone | a run is its log | `State/Cli/Resume.hs`, `state handover` |
| Observable | an observation folds to a no-op in any run state: `fold s [Observed o] = s` | a run is observable | `State/Run/Fold.hs`, `kernel/test/State/Run/FoldSpec.hs` |
| Bounded | every cap refuses the spend past it; a higher Fuel never allows less | every loop is bounded | `State/Category/Meter.hs`, `kernel/test/State/Category/FuelSpec.hs` |
| Lawful composition | `Id :> f = f = f :> Id`; `Loop n f = Catch (f :> Loop n f)` | flows compose lawfully | `kernel/test/State/Category/LawsSpec.hs` |
| Authority as code | `authority :: Rung -> Kind -> Rule`, total | authority is code | `State/Run/Ask.hs` |
| Nothing waits silently | every state has an edge out; the same problems two rounds running become a question | nothing waits silently | `State/Category/Graph.hs`, `State/Run/Fold.hs`, `hooks/guards/wait-guard/` |

## Architecture

- The logic ladder (`.claude/rules/agents-logic-ladder.md`), drawn as the reliability pyramid ([`docs/harness/README.md`](../../docs/harness/README.md)): four rungs, pure kernel, effect shell, hooks and prose.
  Each rung up is more deterministic and more testable.
  The kernel is the source of truth, hooks are thin adapters, prose only encourages.
- Above the ladder sits each project's own CI (`just check`, tests, lint): the last gate, outside the harness.
- The hooks gate a lead's work until it runs `state init`, so every lead knows `state` and is pushed to use it (`State/Cli/Route.hs`).
- The kernel's layers, data flow, tech stack and decisions: [`docs/harness/ARCHITECTURE.md`](../../docs/harness/ARCHITECTURE.md).

## Direction

Rule of thumb: the more agents run on `state` and the kernel, the more deterministic the flows.
First we make the harness really good and robust: context, replay, handover and the rest, so a big task can be handed over with confidence.

- Today: fixed flows, and that is good.
  `/engineer`, `/10x-engineer` and `/architect` do their jobs well (`State/Flow/Role/Engineer.hs`, `State/Flow/Role/TenX.hs`, `State/Flow/Role/Architect.hs`) and stay fixed.
- `/engineer` is the recommended entry for one task.
- Models today: frontier only, while the harness is made robust.
  Long flows make a frontier model slow and expensive; that is the cost of robustness now.
- Next: one very large task runs unattended from A to B: graceful self-resume, no agent stuck over 30 min, its progress and decisions visible in `state`.
- Then: cheap, fast models on the steps that are safe for them.
  An experiment runs cheap models everywhere, judged by the user's verdicts.
- Then: a library of flows, one per use case that proved itself.
  Agents choose between flows and compose them to do arbitrary tasks.
- End goal: a cheap, fast model drives the flows and reaches the quality of a top model, because each flow hands it very small jobs in the right order and the right tools.
- Audience, in order.
  Next: the harness moves to its own public repo, for free CI and an easy beta; a private repo only once there are real customers.
  Then: it proves its need, with ten engineers who depend on it.
  Then: Kategory becomes a product for engineers and companies that ship fast: packaging, delivery, marketing and support for any repo.
  Then: a paid kernel, licensed through a licensing server.
- Far future: the kernel and its Haskell flow code become a library, so a company builds its own roles and flows, such as its own engineer or a PR review pipeline.
  Code is written generically for that, and names no company.

## Providers

- Claude Code is tier 0: the main harness and the first to get each feature.
- Goal: any provider can drive a flow.
  The kernel and hooks are vendor-free; each agent tool is a thin backend (ADR 0011).
- Today's backends: Claude Code (`../claude-code`) and OpenCode (`../opencode`).
  Others follow when they pay off.
- A vendor-specific feature is fine when it pays off.
  Example: trimming Claude Code's built-ins (`--system-prompt`, `--tools`) is a high-risk experiment worth trying with heavy probing.
- Security for a product: a good Claude Code or OpenCode configuration first; our own security system only for gaps they leave that are unsupported or mission critical.

## Scope

Kategory is built for this repository and its author first, and usable by anyone with Nix (`claude-kategory`, `opencode-kategory`).

- Not a sandbox.
  Security is the job of the OS sandbox and the owner's own setup.
  Hooks enforce the flow best effort, and `state override` is the escape hatch, except in a review run a user starts (ADR 0026).
  The flows give the agent the flexibility it needs to do its job well, and no more.
- Not our own agent loop: we wrap existing harnesses (see [Providers](#providers)).
  Our own loop is a huge undertaking, loses what the wrapped harness gives, and leaves subscription plans, which work only through the vendor's harness; API pricing would kill the product.
  Only a strong reason with a financial case reopens this.
- No compaction.
  We turn vendor compaction off, or push its threshold to the limit; nothing configures it yet.
- No step re-runs.
  Re-running a step with another model is a far-future maybe.
- No transcripts.
  They stay with the wrapped harness: they are too long for an agent to analyze and may hold secrets or personal data.
- Not removing judgment.
- No 100-command `state` and no duplicate commands.

A change aligns when it makes a flow more deterministic, resumable or observable, moves a rule down the logic ladder, spends fewer tokens or less time at the same or better quality by the user's verdict, or keeps the user in control of every decision.
A change should be resisted when it blocks legitimate work, compacts or drops context the run needs, stores transcripts, adds a command a general one already covers, loads zero-value context, builds our own agent loop, or guesses where it should ask.
