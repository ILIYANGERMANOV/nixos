# Flows

Which skill to run: [README, Where to start](README.md#where-to-start).
This page draws each flow: [Engineer](#engineer), [10x](#10x),
[Architect](#architect), [Review](#review),
[The chief routes requests](#the-chief-routes-requests) and [Chief](#chief).

A flow is the path one run walks: a state machine. Its states are steps
(plan, implement, review, ...); its arrows are the outcomes a step can end
in.

The diagrams are not drawn by hand. Each is the output of
`state render mermaid --flow <flow>`, and a Nix check fails when the page and
the kernel disagree ([Keeping this page true](#keeping-this-page-true)).

Three kinds of state stand out. Every other state keeps the plain look.

| Look | Meaning | Examples |
|---|---|---|
| Blue fill, blue border | Scheduler: a fork or await that starts the ready items of a work graph as their dependencies finish | implementer slices (`implementers`), reviewers (`review_agents`) |
| Dashed purple border | Sub-flow: a fork or await whose workers are child runs, each a whole flow | review under engineer (`review`), delegates (`delegates`) |
| Blue fill, dashed purple border | Both: a scheduler whose workers are child runs | 10x tasks, each an engineer run (`engineers`) |
| Amber fill | Join: the kernel passes it by itself once its await is done | `implement`, `judged` |

## Engineer

The recommended flow for one task. From a task to a ready pull request:

1. Set the Fuel.
2. **Agree** on a plan: gather facts, interview the user, plan, refine,
   present, confirm.
3. **Build**: draft PR, slice, implement, refactor. At `slice` the lead
   draws the plan as a graph of slices (`state slice add|change|drop`, at
   any step). One implementer starts per ready slice, in its own worktree,
   once the slices it waits on are merged. `implement` passes by itself
   once every live slice is merged or dropped.
4. **Review**: one child review run, led by a review-lead. It judges each
   requirement (`R1`, `R2`, ...) the lead recorded at confirm. If it finds
   rows: pick, fix, re-review, in a loop. `pick.final` is refused while a
   requirement is not met and a re-review is left.
5. **Describe** the PR: describe, add visuals, simplify the text.
6. **Ship**: wait for CI, fix it, mark the PR ready.

Source: [`Engineer.hs`](https://github.com/ILIYANGERMANOV/nixos/blob/1d114af7f556b904900b6aea70b733cabfd3ab32/programs/agents/kernel/src/State/Flow/Role/Engineer.hs#L21),
built from the blocks in [`Block.hs`](https://github.com/ILIYANGERMANOV/nixos/blob/1d114af7f556b904900b6aea70b733cabfd3ab32/programs/agents/kernel/src/State/Flow/Block.hs#L64).

```mermaid

stateDiagram-v2
  direction TB
  state "gather/researchers" as gather__researchers
  state "gather/notes" as gather__notes
  state "gather/research" as gather__research
  [*] --> fuel
  fuel --> gather: set
  gather --> gather__researchers: enough
  gather --> interview: interview
  gather --> gather__research: research
  gather__researchers --> gather__notes: done
  gather__researchers --> gather__researchers: handed_back
  gather__notes --> plan: done
  gather__research --> gather: spawned
  interview --> gather: asked
  plan --> skip_refine: done
  skip_refine --> simplify_plan: run
  skip_refine --> present: skip
  simplify_plan --> standards_plan: done
  standards_plan --> align_plan: done
  align_plan --> present: done
  present --> confirm: done
  confirm --> adjust: adjusted
  confirm --> draft: confirmed
  confirm --> present: questions
  adjust --> gather: done
  draft --> slice: done
  slice --> implement_slice: done
  implement_slice --> implementers: each_done
  implement_slice --> implement_slice: spawned
  implementers --> implement: done
  implementers --> implementers: handed_back
  implement --> skip_refactor: done
  skip_refactor --> refactor: run
  skip_refactor --> spawn_review: skip
  refactor --> spawn_review: done
  spawn_review --> review: spawned
  review --> judged: done
  review --> review: handed_back
  judged --> pick: done
  pick --> describe: final
  pick --> fix: loop
  fix --> re_review: done
  re_review --> describe: clean
  re_review --> pick: rows
  describe --> visual: done
  visual --> simplify_pr: done
  simplify_pr --> await_ci: done
  await_ci --> ready: green
  await_ci --> fix_pr: red
  fix_pr --> await_ci: done
  ready --> [*]: done
  ready --> [*]: skipped
  classDef scheduler fill:#dbeafe,stroke:#2563eb,stroke-width:2px,color:#1e3a8a
  classDef subflow stroke:#9333ea,stroke-width:3px,stroke-dasharray:6 4
  classDef join fill:#fde68a,stroke:#b45309,stroke-width:2px,color:#451a03
  class implement_slice,implementers scheduler
  class spawn_review,review subflow
  class implement,judged join

```

Read it as: each box is a state, each arrow is labelled with the outcome
the run records to take it (`state record pick.loop`). `skip_refine`
and `skip_refactor` are where Fuel decides (see [Fuel skips](#where-fuel-skips-a-step)).
Three kinds of state go on with no record. The
[legend at the top](#flows) styles those that schedule work, start child
runs or join:

- a fork goes on at once: `slice.done` lands the run on the
  `implementers` await;
- an await ends by itself once all it waits on is settled: every
  researcher, slice, reviewer or child run;
- a join (`implement`, `judged`) passes at once after its await.

The user's feedback, at any state past `implement`, a finished run's
included, is `state feedback '<the user's words>'`. It adds a requirement
of source feedback and moves the run back to `slice` off the edges, so no
arrow draws it. Slice, implement, refactor, a fresh child review, describe
and ready follow on the drawn edges. It is refused at the review's await
while the child works. Its cap is the Fuel table's "Feedback re-entries";
at the cap the user says whether to go on (`state record extend`).

## 10x

Many engineers in parallel:

1. Agree on a plan, like the engineer.
2. Break it into tasks: a dependency graph (`state task add --after`).
   Tasks change or drop at any step. An id is never reused, and a cycle is
   refused.
3. Start one engineer child run per ready task: a task whose dependencies
   are merged. The `engineers` await ends by itself once every live task
   is settled; then merge their PRs.
4. `merge.next_round` loops back to plan the next round in the same run.

Source: [`TenX.hs`](https://github.com/ILIYANGERMANOV/nixos/blob/1d114af7f556b904900b6aea70b733cabfd3ab32/programs/agents/kernel/src/State/Flow/Role/TenX.hs#L29).

```mermaid

stateDiagram-v2
  direction TB
  state "gather/researchers" as gather__researchers
  state "gather/notes" as gather__notes
  state "gather/research" as gather__research
  [*] --> fuel
  fuel --> gather: set
  gather --> gather__researchers: enough
  gather --> interview: interview
  gather --> gather__research: research
  gather__researchers --> gather__notes: done
  gather__researchers --> gather__researchers: handed_back
  gather__notes --> plan: done
  gather__research --> gather: spawned
  interview --> gather: asked
  plan --> skip_refine: done
  skip_refine --> simplify_plan: run
  skip_refine --> present: skip
  simplify_plan --> standards_plan: done
  standards_plan --> align_plan: done
  align_plan --> present: done
  present --> confirm: done
  confirm --> adjust: adjusted
  confirm --> breakdown: confirmed
  confirm --> present: questions
  adjust --> gather: done
  breakdown --> spawn_engineers: done
  spawn_engineers --> engineers: each_done
  spawn_engineers --> spawn_engineers: spawned
  engineers --> merge: done
  engineers --> engineers: handed_back
  merge --> [*]: done
  merge --> gather: next_round
  classDef schedsub fill:#dbeafe,color:#1e3a8a,stroke:#9333ea,stroke-width:3px,stroke-dasharray:6 4
  class spawn_engineers,engineers schedsub

```

Each child is a full engineer run of its own, with its own log, linked to the
10x run as its parent (see [RUN-LOOP](RUN-LOOP.md#the-run-store)).

## Architect

A talk with the user about a design, on the levels Idea > Principles >
Design > Architecture > Code. Each round the agent picks one:

- explain, at the level the question needs, noting each finding with its
  level as a label;
- ask the user design questions;
- spawn a researcher on a fact gap, or a review-lead on code, in the
  background;
- write or edit an issue, or a markdown doc in the repo or its notes;
- brief one child engineer, which starts once the user confirms the brief.

`enough` waits for every researcher and merges their notes, then waits for
every review-lead and the child engineer. The end names the notes, the
issue and the child's PR.
Source: [`Architect.hs`](../../programs/agents/kernel/src/State/Flow/Role/Architect.hs).

```mermaid

stateDiagram-v2
  direction TB
  state "architect/researchers" as architect__researchers
  state "architect/notes" as architect__notes
  state "architect/research" as architect__research
  state "review/review_code" as review__review_code
  state "review/reviewers" as review__reviewers
  [*] --> fuel
  fuel --> architect: set
  architect --> discuss: discuss
  architect --> doc: doc
  architect --> brief: engineer
  architect --> architect__researchers: enough
  architect --> explain: explain
  architect --> ticket: issue
  architect --> architect__research: research
  architect --> review__review_code: review
  architect__researchers --> architect__notes: done
  architect__researchers --> architect__researchers: handed_back
  architect__notes --> review__reviewers: done
  architect__research --> architect: spawned
  discuss --> architect: asked
  explain --> architect: done
  review__review_code --> architect: spawned
  ticket --> architect: written
  doc --> architect: written
  brief --> architect: adjusted
  brief --> spawn_delegates: confirmed
  spawn_delegates --> architect: spawned
  review__reviewers --> delegates: done
  review__reviewers --> review__reviewers: handed_back
  delegates --> [*]: done
  delegates --> delegates: handed_back
  classDef subflow stroke:#9333ea,stroke-width:3px,stroke-dasharray:6 4
  class spawn_delegates,delegates subflow

```

## Review

One review of a PR, or of the diff from a base, led by the review-lead:

1. Set the Fuel.
2. **Tier** the diff and record its facts: the kernel seeds the locked
   reviewers from them by one rule.
3. **Group** the requirements (`R1`, `R2`, ...), one reviewer per group.
   A child run reads its parent's. A standalone run adds them first, with
   `state requirement add`.
4. **Fork** a reviewer per locked lane and per group. Their await goes on
   by itself once every reviewer is done.
5. **Judge** their findings, a verdict per requirement.
6. **Hand back** once.

Source: [`Review.hs`](../../programs/agents/kernel/src/State/Flow/Role/Review.hs),
the seed rule in [`Seed.hs`](../../programs/agents/kernel/src/State/Review/Seed.hs).
It runs three ways:

- standalone: `state init --flow review --pr <url>` or `--base <ref>`;
- as a child run: the same with `--parent <run>`, as the engineer's
  `spawn_review` starts it;
- as a worker: a review-lead spawned with no run runs no review run, and
  `state reviewers` prints the same rule's set for it.

[`pragmatic-review`](../../programs/agents/skills/custom/pragmatic-review/SKILL.md)
says when it leads a run.

```mermaid

stateDiagram-v2
  direction TB
  [*] --> fuel
  fuel --> tier: set
  tier --> group: done
  group --> review_group: done
  review_group --> review_agents: each_done
  review_group --> review_group: spawned
  review_agents --> judge: done
  review_agents --> review_agents: handed_back
  judge --> handback: done
  handback --> [*]: done
  classDef scheduler fill:#dbeafe,stroke:#2563eb,stroke-width:2px,color:#1e3a8a
  class review_group,review_agents scheduler

```

## The chief routes requests

```mermaid
flowchart TD
  start(["request"]) --> fuel["fuel"]
  fuel --> route{"route"}
  route -->|"engineer"| engineer["engineer flow"]
  route -->|"10x"| tenx["10x flow"]
  route -->|"architect"| architect["architect flow"]
  route -->|"blocks"| block["one block"]
  route -->|"discussion"| discussion["discussion"]
  route -->|"other"| direct["direct"]
  route -->|"delegate"| child["engineer or 10x child run, in the background"]
  engineer --> next{"next"}
  tenx --> next
  architect --> next
  block --> next
  discussion --> next
  direct --> next
  child --> next
  next -->|"request"| fuel
  next -->|"done"| delegates["await delegates"]
  delegates --> done(["end"])
```

The chief is a router. It takes requests one at a time in one session,
sets each one's Fuel, and routes it once. The sketch above is drawn by
hand; the full render is [at the end](#chief).

| Route | What runs | Where |
|---|---|---|
| `engineer`, `10x`, `architect` | the whole flow, inline in the chief's run | above |
| `blocks` | one part of the engineer flow, alone | [Blocks](#blocks) |
| `discussion` | a talk with researchers | the shared `discuss` block the architect's talk also uses, with no other action |
| `other` | a request no flow fits: the chief does it itself (`direct`) | - |
| `delegate` | an engineer or a 10x as a background child run | the chief takes the next request at once and waits for it at the end |

What only the chief does:

- **A loop of requests.** Up to 50, 200 or 1000 by Fuel; then it asks
  whether to go on ([GUARDRAILS](GUARDRAILS.md#fuel-and-caps)).
- **Focus.** One request is in focus. `state focus --summary <where it
  stands>` parks it at any state and opens a new one; `state focus rK`
  turns back to parked request `rK`.
- **Resume.** `/chief resume` picks the newest chief run back up in a
  fresh session. A lead out of context hands its run over instead, and the
  context guard asks the user for `/<role> resume <run>`.

A request's states sit under its route's name (`engineer/plan`,
`10x/merge`), so two requests never share a state. The routes are in
[`Chief.hs`](https://github.com/ILIYANGERMANOV/nixos/blob/1d114af7f556b904900b6aea70b733cabfd3ab32/programs/agents/kernel/src/State/Flow/Role/Chief.hs#L72).

## Blocks

| Block | Runs | Starts from |
|---|---|---|
| `researching` | researchers on fact gaps, then notes | context |
| `gathering` | gather (research, interview) | context |
| `agreeing` | gather, plan, refine, present, confirm | context |
| `proposing` | plan, refine, present, confirm | context |
| `building` | draft, slice, implement, refactor | a plan (`open_plan`) |
| `reviewing` | a child review run, pick, fix, re-review | a branch (`open_branch`) |
| `describing` | describe, visual, simplify the PR | a branch (`open_branch`) |
| `shipping` | await CI, fix CI, ready | a PR (`open_pr`) |

A block is one part of the engineer flow that the chief runs alone, when a
request needs only that part. A block that starts past the task's context
first opens its input from the issue, branch or PR the request names.

Source: [`blocks` in `Chief.hs`](https://github.com/ILIYANGERMANOV/nixos/blob/1d114af7f556b904900b6aea70b733cabfd3ab32/programs/agents/kernel/src/State/Flow/Role/Chief.hs#L136).

## Who runs each state

| Runner | States | What it does |
|---|---|---|
| lead (`you` in `state render states`) | `fuel`, `gather`, `interview`, `plan`, `present`, `confirm`, `draft`, `slice`, `pick`, `await_ci`, `ready`, `breakdown`, `merge`, `tier`, `group`, `judge`, `handback`, `route`, `next`, ... | decides, asks the user, records outcomes |
| `researcher` | `research`, `simplify_plan`, `standards_plan` | finds facts; reports where a plan could be simpler or follow a standard |
| `reviewer` | `align_plan`, `review_group` | reports where a plan breaks the engineering instructions; reviews one locked lane or one requirement group |
| `implementer` | `implement_slice` | builds one slice of the plan |
| `refactorer` | `refactor` | one refactor pass |
| `review-lead` | `re_review` | one review pass of the fix; round 1 is a child review run, which a review-lead leads |
| `fixer` | `fix`, `describe`, `visual`, `simplify_pr`, `fix_pr` | fixes rows, writes the PR text and its visuals, fixes red CI |
| await | `*/researchers`, `implementers`, `review`, `review_agents`, `engineers`, `delegates` | waits for every worker or child run to hand back. An await over child runs (`review`, `engineers`, `delegates`) counts only the child runs: the span the spawn hook opens for each is telemetry |
| join | `implement`, `judged` | passes at once after its await: no one records it |
| fan-out | `spawn_engineers`, `spawn_delegates`, `spawn_review` | starts one child run per task, or one child review run |

The lead is the agent that ran the flow's skill (`/engineer`,
`/10x-engineer`, `/architect`, `/chief`), or the review-lead that leads a
review run (`/pragmatic-review`); every other runner is a subagent
with a narrow role. Each step's runner is one row of
[`flows/steps.nix`](../../programs/agents/flows/steps.nix),
and each role's tools are derived from the rows it runs
([`lib/derive.nix`](../../programs/agents/lib/derive.nix);
see [ARCHITECTURE](ARCHITECTURE.md)).

## Where Fuel skips a step

| Step | Low | Balanced | Max | Also skipped when |
|---|---|---|---|---|
| `refine` (`simplify_plan`, `standards_plan`, `align_plan`) | agent's call, on a trivial task | runs | runs | the plan is settled without the user (`present` is skipped too): a parent run decided it, or it is feedback with no Design or Scope question open |
| `refactor` | agent's call, on a trivial task | skipped at 100 changed lines or fewer | runs | - |
| `describe`, `visual`, `simplify_pr`, `ready` | never skipped | never skipped | never skipped | - |

Fuel, the run's effort level ([GUARDRAILS](GUARDRAILS.md#fuel-and-caps)),
sizes every cap ([The caps](#the-caps)) and decides two skips. At a `skip_*` state
the kernel records `run` or `skip` itself when the Fuel or the facts decide;
the agent decides only where the table says "agent's call".

Sources: [`propose`](https://github.com/ILIYANGERMANOV/nixos/blob/1d114af7f556b904900b6aea70b733cabfd3ab32/programs/agents/kernel/src/State/Flow/Block.hs#L169) and
[`refine`](https://github.com/ILIYANGERMANOV/nixos/blob/1d114af7f556b904900b6aea70b733cabfd3ab32/programs/agents/kernel/src/State/Flow/Block.hs#L180) for
the `refine` block; [`build`](https://github.com/ILIYANGERMANOV/nixos/blob/1d114af7f556b904900b6aea70b733cabfd3ab32/programs/agents/kernel/src/State/Flow/Block.hs#L190)
for `refactor`; [`settledSkips`](https://github.com/ILIYANGERMANOV/nixos/blob/1d114af7f556b904900b6aea70b733cabfd3ab32/programs/agents/kernel/src/State/Run/Fold.hs#L1171)
for the settled plan; the kernel takes the skip in
[`due`](https://github.com/ILIYANGERMANOV/nixos/blob/1d114af7f556b904900b6aea70b733cabfd3ab32/programs/agents/kernel/src/State/Protocol/Advice.hs#L360).
A run that never set its Fuel counts as Balanced.

## The caps

Every loop in a flow holds a capped step, so no run loops forever. Each cap
counts one thing (a meter) and is sized by the run's Fuel. The meters, the
work graph's caps (slices, reviewers, requirement groups), their limits and
what happens at each cap are in
[GUARDRAILS: Fuel and caps](GUARDRAILS.md#fuel-and-caps).

## Chief

The whole chief flow, as the kernel renders it: every route above, with each
whole flow and block inlined under its route's name.

<details>
<summary>Full chief render</summary>

```mermaid

stateDiagram-v2
  direction TB
  state "architect/fuel" as architect__fuel
  state "architect/architect" as architect__architect
  state "architect/architect/researchers" as architect__architect__researchers
  state "architect/architect/notes" as architect__architect__notes
  state "architect/architect/research" as architect__architect__research
  state "architect/discuss" as architect__discuss
  state "architect/explain" as architect__explain
  state "architect/review/review_code" as architect__review__review_code
  state "architect/ticket" as architect__ticket
  state "architect/doc" as architect__doc
  state "architect/brief" as architect__brief
  state "architect/spawn_delegates" as architect__spawn_delegates
  state "architect/review/reviewers" as architect__review__reviewers
  state "architect/delegates" as architect__delegates
  state "engineer/fuel" as engineer__fuel
  state "engineer/gather" as engineer__gather
  state "engineer/gather/researchers" as engineer__gather__researchers
  state "engineer/gather/notes" as engineer__gather__notes
  state "engineer/gather/research" as engineer__gather__research
  state "engineer/interview" as engineer__interview
  state "engineer/plan" as engineer__plan
  state "engineer/skip_refine" as engineer__skip_refine
  state "engineer/simplify_plan" as engineer__simplify_plan
  state "engineer/standards_plan" as engineer__standards_plan
  state "engineer/align_plan" as engineer__align_plan
  state "engineer/present" as engineer__present
  state "engineer/confirm" as engineer__confirm
  state "engineer/adjust" as engineer__adjust
  state "engineer/draft" as engineer__draft
  state "engineer/slice" as engineer__slice
  state "engineer/implement_slice" as engineer__implement_slice
  state "engineer/implementers" as engineer__implementers
  state "engineer/implement" as engineer__implement
  state "engineer/skip_refactor" as engineer__skip_refactor
  state "engineer/refactor" as engineer__refactor
  state "engineer/spawn_review" as engineer__spawn_review
  state "engineer/review" as engineer__review
  state "engineer/judged" as engineer__judged
  state "engineer/pick" as engineer__pick
  state "engineer/fix" as engineer__fix
  state "engineer/re_review" as engineer__re_review
  state "engineer/describe" as engineer__describe
  state "engineer/visual" as engineer__visual
  state "engineer/simplify_pr" as engineer__simplify_pr
  state "engineer/await_ci" as engineer__await_ci
  state "engineer/fix_pr" as engineer__fix_pr
  state "engineer/ready" as engineer__ready
  state "10x/fuel" as 10x__fuel
  state "10x/gather" as 10x__gather
  state "10x/gather/researchers" as 10x__gather__researchers
  state "10x/gather/notes" as 10x__gather__notes
  state "10x/gather/research" as 10x__gather__research
  state "10x/interview" as 10x__interview
  state "10x/plan" as 10x__plan
  state "10x/skip_refine" as 10x__skip_refine
  state "10x/simplify_plan" as 10x__simplify_plan
  state "10x/standards_plan" as 10x__standards_plan
  state "10x/align_plan" as 10x__align_plan
  state "10x/present" as 10x__present
  state "10x/confirm" as 10x__confirm
  state "10x/adjust" as 10x__adjust
  state "10x/breakdown" as 10x__breakdown
  state "10x/spawn_engineers" as 10x__spawn_engineers
  state "10x/engineers" as 10x__engineers
  state "10x/merge" as 10x__merge
  state "researching/exploring" as researching__exploring
  state "researching/exploring/researchers" as researching__exploring__researchers
  state "researching/exploring/notes" as researching__exploring__notes
  state "researching/exploring/research" as researching__exploring__research
  state "gathering/gather" as gathering__gather
  state "gathering/gather/researchers" as gathering__gather__researchers
  state "gathering/gather/notes" as gathering__gather__notes
  state "gathering/gather/research" as gathering__gather__research
  state "gathering/interview" as gathering__interview
  state "agreeing/gather" as agreeing__gather
  state "agreeing/gather/researchers" as agreeing__gather__researchers
  state "agreeing/gather/notes" as agreeing__gather__notes
  state "agreeing/gather/research" as agreeing__gather__research
  state "agreeing/interview" as agreeing__interview
  state "agreeing/plan" as agreeing__plan
  state "agreeing/skip_refine" as agreeing__skip_refine
  state "agreeing/simplify_plan" as agreeing__simplify_plan
  state "agreeing/standards_plan" as agreeing__standards_plan
  state "agreeing/align_plan" as agreeing__align_plan
  state "agreeing/present" as agreeing__present
  state "agreeing/confirm" as agreeing__confirm
  state "agreeing/adjust" as agreeing__adjust
  state "proposing/plan" as proposing__plan
  state "proposing/skip_refine" as proposing__skip_refine
  state "proposing/simplify_plan" as proposing__simplify_plan
  state "proposing/standards_plan" as proposing__standards_plan
  state "proposing/align_plan" as proposing__align_plan
  state "proposing/present" as proposing__present
  state "proposing/confirm" as proposing__confirm
  state "proposing/adjust" as proposing__adjust
  state "building/open_plan" as building__open_plan
  state "building/draft" as building__draft
  state "building/slice" as building__slice
  state "building/implement_slice" as building__implement_slice
  state "building/implementers" as building__implementers
  state "building/implement" as building__implement
  state "building/skip_refactor" as building__skip_refactor
  state "building/refactor" as building__refactor
  state "reviewing/open_branch" as reviewing__open_branch
  state "reviewing/spawn_review" as reviewing__spawn_review
  state "reviewing/review" as reviewing__review
  state "reviewing/judged" as reviewing__judged
  state "reviewing/pick" as reviewing__pick
  state "reviewing/fix" as reviewing__fix
  state "reviewing/re_review" as reviewing__re_review
  state "describing/open_branch" as describing__open_branch
  state "describing/describe" as describing__describe
  state "describing/visual" as describing__visual
  state "describing/simplify_pr" as describing__simplify_pr
  state "shipping/open_pr" as shipping__open_pr
  state "shipping/await_ci" as shipping__await_ci
  state "shipping/fix_pr" as shipping__fix_pr
  state "shipping/ready" as shipping__ready
  state "discussion/discussing" as discussion__discussing
  state "discussion/discussing/researchers" as discussion__discussing__researchers
  state "discussion/discussing/notes" as discussion__discussing__notes
  state "discussion/discussing/research" as discussion__discussing__research
  state "discussion/discuss" as discussion__discuss
  [*] --> fuel
  fuel --> route: set
  route --> 10x__fuel: 10x
  route --> architect__fuel: architect
  route --> block: blocks
  route --> spawn_delegates: delegate
  route --> discussion__discussing: discussion
  route --> engineer__fuel: engineer
  route --> direct: other
  architect__fuel --> architect__architect: set
  architect__architect --> architect__discuss: discuss
  architect__architect --> architect__doc: doc
  architect__architect --> architect__brief: engineer
  architect__architect --> architect__architect__researchers: enough
  architect__architect --> architect__explain: explain
  architect__architect --> architect__ticket: issue
  architect__architect --> architect__architect__research: research
  architect__architect --> architect__review__review_code: review
  architect__architect__researchers --> architect__architect__notes: done
  architect__architect__researchers --> architect__architect__researchers: handed_back
  architect__architect__notes --> architect__review__reviewers: done
  architect__architect__research --> architect__architect: spawned
  architect__discuss --> architect__architect: asked
  architect__explain --> architect__architect: done
  architect__review__review_code --> architect__architect: spawned
  architect__ticket --> architect__architect: written
  architect__doc --> architect__architect: written
  architect__brief --> architect__architect: adjusted
  architect__brief --> architect__spawn_delegates: confirmed
  architect__spawn_delegates --> architect__architect: spawned
  architect__review__reviewers --> architect__delegates: done
  architect__review__reviewers --> architect__review__reviewers: handed_back
  architect__delegates --> next: done
  architect__delegates --> architect__delegates: handed_back
  engineer__fuel --> engineer__gather: set
  engineer__gather --> engineer__gather__researchers: enough
  engineer__gather --> engineer__interview: interview
  engineer__gather --> engineer__gather__research: research
  engineer__gather__researchers --> engineer__gather__notes: done
  engineer__gather__researchers --> engineer__gather__researchers: handed_back
  engineer__gather__notes --> engineer__plan: done
  engineer__gather__research --> engineer__gather: spawned
  engineer__interview --> engineer__gather: asked
  engineer__plan --> engineer__skip_refine: done
  engineer__skip_refine --> engineer__simplify_plan: run
  engineer__skip_refine --> engineer__present: skip
  engineer__simplify_plan --> engineer__standards_plan: done
  engineer__standards_plan --> engineer__align_plan: done
  engineer__align_plan --> engineer__present: done
  engineer__present --> engineer__confirm: done
  engineer__confirm --> engineer__adjust: adjusted
  engineer__confirm --> engineer__draft: confirmed
  engineer__confirm --> engineer__present: questions
  engineer__adjust --> engineer__gather: done
  engineer__draft --> engineer__slice: done
  engineer__slice --> engineer__implement_slice: done
  engineer__implement_slice --> engineer__implementers: each_done
  engineer__implement_slice --> engineer__implement_slice: spawned
  engineer__implementers --> engineer__implement: done
  engineer__implementers --> engineer__implementers: handed_back
  engineer__implement --> engineer__skip_refactor: done
  engineer__skip_refactor --> engineer__refactor: run
  engineer__skip_refactor --> engineer__spawn_review: skip
  engineer__refactor --> engineer__spawn_review: done
  engineer__spawn_review --> engineer__review: spawned
  engineer__review --> engineer__judged: done
  engineer__review --> engineer__review: handed_back
  engineer__judged --> engineer__pick: done
  engineer__pick --> engineer__describe: final
  engineer__pick --> engineer__fix: loop
  engineer__fix --> engineer__re_review: done
  engineer__re_review --> engineer__describe: clean
  engineer__re_review --> engineer__pick: rows
  engineer__describe --> engineer__visual: done
  engineer__visual --> engineer__simplify_pr: done
  engineer__simplify_pr --> engineer__await_ci: done
  engineer__await_ci --> engineer__ready: green
  engineer__await_ci --> engineer__fix_pr: red
  engineer__fix_pr --> engineer__await_ci: done
  engineer__ready --> next: done
  engineer__ready --> next: skipped
  10x__fuel --> 10x__gather: set
  10x__gather --> 10x__gather__researchers: enough
  10x__gather --> 10x__interview: interview
  10x__gather --> 10x__gather__research: research
  10x__gather__researchers --> 10x__gather__notes: done
  10x__gather__researchers --> 10x__gather__researchers: handed_back
  10x__gather__notes --> 10x__plan: done
  10x__gather__research --> 10x__gather: spawned
  10x__interview --> 10x__gather: asked
  10x__plan --> 10x__skip_refine: done
  10x__skip_refine --> 10x__simplify_plan: run
  10x__skip_refine --> 10x__present: skip
  10x__simplify_plan --> 10x__standards_plan: done
  10x__standards_plan --> 10x__align_plan: done
  10x__align_plan --> 10x__present: done
  10x__present --> 10x__confirm: done
  10x__confirm --> 10x__adjust: adjusted
  10x__confirm --> 10x__breakdown: confirmed
  10x__confirm --> 10x__present: questions
  10x__adjust --> 10x__gather: done
  10x__breakdown --> 10x__spawn_engineers: done
  10x__spawn_engineers --> 10x__engineers: each_done
  10x__spawn_engineers --> 10x__spawn_engineers: spawned
  10x__engineers --> 10x__merge: done
  10x__engineers --> 10x__engineers: handed_back
  10x__merge --> next: done
  10x__merge --> 10x__gather: next_round
  block --> agreeing__gather: agreeing
  block --> building__open_plan: building
  block --> describing__open_branch: describing
  block --> gathering__gather: gathering
  block --> proposing__plan: proposing
  block --> researching__exploring: researching
  block --> reviewing__open_branch: reviewing
  block --> shipping__open_pr: shipping
  researching__exploring --> researching__exploring__researchers: enough
  researching__exploring --> researching__exploring__research: research
  researching__exploring__researchers --> researching__exploring__notes: done
  researching__exploring__researchers --> researching__exploring__researchers: handed_back
  researching__exploring__notes --> next: done
  researching__exploring__research --> researching__exploring: spawned
  gathering__gather --> gathering__gather__researchers: enough
  gathering__gather --> gathering__interview: interview
  gathering__gather --> gathering__gather__research: research
  gathering__gather__researchers --> gathering__gather__notes: done
  gathering__gather__researchers --> gathering__gather__researchers: handed_back
  gathering__gather__notes --> next: done
  gathering__gather__research --> gathering__gather: spawned
  gathering__interview --> gathering__gather: asked
  agreeing__gather --> agreeing__gather__researchers: enough
  agreeing__gather --> agreeing__interview: interview
  agreeing__gather --> agreeing__gather__research: research
  agreeing__gather__researchers --> agreeing__gather__notes: done
  agreeing__gather__researchers --> agreeing__gather__researchers: handed_back
  agreeing__gather__notes --> agreeing__plan: done
  agreeing__gather__research --> agreeing__gather: spawned
  agreeing__interview --> agreeing__gather: asked
  agreeing__plan --> agreeing__skip_refine: done
  agreeing__skip_refine --> agreeing__simplify_plan: run
  agreeing__skip_refine --> agreeing__present: skip
  agreeing__simplify_plan --> agreeing__standards_plan: done
  agreeing__standards_plan --> agreeing__align_plan: done
  agreeing__align_plan --> agreeing__present: done
  agreeing__present --> agreeing__confirm: done
  agreeing__confirm --> agreeing__adjust: adjusted
  agreeing__confirm --> next: confirmed
  agreeing__confirm --> agreeing__present: questions
  agreeing__adjust --> agreeing__gather: done
  proposing__plan --> proposing__skip_refine: done
  proposing__skip_refine --> proposing__simplify_plan: run
  proposing__skip_refine --> proposing__present: skip
  proposing__simplify_plan --> proposing__standards_plan: done
  proposing__standards_plan --> proposing__align_plan: done
  proposing__align_plan --> proposing__present: done
  proposing__present --> proposing__confirm: done
  proposing__confirm --> proposing__adjust: adjusted
  proposing__confirm --> next: confirmed
  proposing__confirm --> proposing__present: questions
  proposing__adjust --> proposing__plan: done
  building__open_plan --> building__draft: done
  building__draft --> building__slice: done
  building__slice --> building__implement_slice: done
  building__implement_slice --> building__implementers: each_done
  building__implement_slice --> building__implement_slice: spawned
  building__implementers --> building__implement: done
  building__implementers --> building__implementers: handed_back
  building__implement --> building__skip_refactor: done
  building__skip_refactor --> building__refactor: run
  building__skip_refactor --> next: skip
  building__refactor --> next: done
  reviewing__open_branch --> reviewing__spawn_review: done
  reviewing__spawn_review --> reviewing__review: spawned
  reviewing__review --> reviewing__judged: done
  reviewing__review --> reviewing__review: handed_back
  reviewing__judged --> reviewing__pick: done
  reviewing__pick --> next: final
  reviewing__pick --> reviewing__fix: loop
  reviewing__fix --> reviewing__re_review: done
  reviewing__re_review --> next: clean
  reviewing__re_review --> reviewing__pick: rows
  describing__open_branch --> describing__describe: done
  describing__describe --> describing__visual: done
  describing__visual --> describing__simplify_pr: done
  describing__simplify_pr --> next: done
  shipping__open_pr --> shipping__await_ci: done
  shipping__await_ci --> shipping__ready: green
  shipping__await_ci --> shipping__fix_pr: red
  shipping__fix_pr --> shipping__await_ci: done
  shipping__ready --> next: done
  shipping__ready --> next: skipped
  discussion__discussing --> discussion__discuss: discuss
  discussion__discussing --> discussion__discussing__researchers: enough
  discussion__discussing --> discussion__discussing__research: research
  discussion__discussing__researchers --> discussion__discussing__notes: done
  discussion__discussing__researchers --> discussion__discussing__researchers: handed_back
  discussion__discussing__notes --> next: done
  discussion__discussing__research --> discussion__discussing: spawned
  discussion__discuss --> discussion__discussing: asked
  direct --> next: done
  spawn_delegates --> next: spawned
  next --> delegates: done
  next --> fuel: request
  delegates --> [*]: done
  delegates --> delegates: handed_back
  classDef scheduler fill:#dbeafe,stroke:#2563eb,stroke-width:2px,color:#1e3a8a
  classDef subflow stroke:#9333ea,stroke-width:3px,stroke-dasharray:6 4
  classDef schedsub fill:#dbeafe,color:#1e3a8a,stroke:#9333ea,stroke-width:3px,stroke-dasharray:6 4
  classDef join fill:#fde68a,stroke:#b45309,stroke-width:2px,color:#451a03
  class engineer__implement_slice,engineer__implementers,building__implement_slice,building__implementers scheduler
  class architect__spawn_delegates,architect__delegates,engineer__spawn_review,engineer__review,reviewing__spawn_review,reviewing__review,spawn_delegates,delegates subflow
  class 10x__spawn_engineers,10x__engineers schedsub
  class engineer__implement,engineer__judged,building__implement,reviewing__judged join

```

</details>

## Keeping this page true

The five state diagrams above are checked, not trusted. The Nix check
`rendered` ([`kernel/rendered.nix`](../../programs/agents/kernel/rendered.nix), part of
`checks.<system>.agents`) runs `state render mermaid --flow <flow>` for each
flow and fails when this page does not hold the output exactly, as a whole
block between blank lines. To update the page after a flow change, paste
what the check prints.

## Decisions

The flow core is in [ADR 0020](../adr/0020-flow-core-from-sums-and-elgot.md)
and its effects in [ADR 0021](../adr/0021-flow-effects.md); the work graph
that schedules tasks, slices and reviewers in
[ADR 0024](../adr/0024-work-graph-folded-from-edits.md); how a run moves
through one is in [RUN-LOOP](RUN-LOOP.md); the caps and who answers what are
in [GUARDRAILS](GUARDRAILS.md).
