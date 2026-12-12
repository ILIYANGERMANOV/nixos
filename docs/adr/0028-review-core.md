# One review core, and a gather that costs no lead turn

A review run gathered in two research loops, `context` then `risk`. A child
review of an engineer run already holds both: the parent's gather research
and its `derisk` hand-backs. Yet its lead still spent turns recording
`enough` and the notes. A standalone review spawned a context researcher
and a skeptic, and a FAILED hand-back could become a source. This ADR
drops the `context` loop, lets the kernel take an inherited gather and
keeps only research hand-backs as sources. Design: #838.

It amends ADR 0025 and ADR 0026:

| ADR | Text | Now |
|---|---|---|
| 0025 | "**One risk block.** ... a skeptic's pre-mortem first, then researchers, at half the gathering's cap. The engineer adds an interview; the review runs it alone." | the review still shares `risk`, but needs no researcher after the skeptic: a skeptic hand-back with facts is enough |
| 0025 | Considered option: "A separate derisk step after the gather, or one skeptic only. Rejected" | one skeptic only is taken for the review; a separate derisk step stays rejected |
| 0026 | "**Strict gather.** Planning needs one research and one derisk hand-back that is READY with a body." | planning needs one skeptic hand-back with facts after line 1: READY, NEEDS_DECISION or BLOCKED |
| 0026 | Law Gather: "a 4th gather respawn is refused and the run stops" | unchanged, over the `risk` loop alone |
| 0025 | "`state shard add` refuses ... any `--after` on `seams`" | `--after` is gone from `state shard add` in every review: every shard starts with the first reviewers |
| 0025 | "`state shard add <id> --title --why --assign <path>... [--context <path>]... [--after <id>,...]`" | it takes no `--after`. It also takes `--tests` for a shard of tests alone. The single lanes (blockers, regressions, data-model) plant no slot on it ([`planting`](../../programs/agents/kernel/src/State/Run/Work/Reviewer.hs)). `seams` is never tests-only |

```text
before  fuel > gather > context loop > risk loop > review_plan > ...
now     fuel > gather > risk loop > reviewCore
        reviewCore = review_plan > review_group (parallel) > triage > handback
```

## Decisions

- **One review core.** `reviewCore` in
  [`Block.hs`](../../programs/agents/kernel/src/State/Flow/Block.hs) is
  the regroup loop over `review_plan`, the reviewers and triage, then the
  hand-back. `reviewRun` is `fuel > gather > risk > reviewCore`. The
  `context` loop and its states are gone.
- **The kernel takes an inherited gather.** One function over the
  parent's start decides the gather write. A child of an engineer run
  writes both inherited sources, code context and risk, even when empty.
  In the same write it records `risk.enough` and `risk/notes.done`. No
  skeptic spawns and the lead spends no turn. Any other run writes an
  empty code context, and its lead records `risk.enough` as before.
- **Only research is a source.** A hand-back is a source when its token
  is READY, NEEDS_DECISION or BLOCKED and its text is not blank. FAILED
  and AWAIT never are. One predicate decides it, for the sources and for
  whether a skeptic's hand-back counts.
- **A FAILED skeptic is respawned as a skeptic.** The retry cap is
  unchanged.
- **review_plan reads the risk.** Its advice prints the sources in
  `BodyKind` order, filtered by who reads them: the PR body, the risk,
  the repo's rules, the code context, the linked issue and the similar
  PRs. The cap stays. A cut source names the `state sql` that reads it.
  A reviewer's packet holds no similar PRs.
- **No shard waits.** In every review, headless or an engineer's child,
  every shard starts with the first reviewers. `state shard add` takes no
  `--after`, and no advice offers one. An old log whose shards name
  `after` still decodes: the `shard` and `reviewer_planted` events bump
  to v2 per [ADR 0023](0023-append-only-event-store-with-rebuilt-projections.md).

Per the [logic ladder](../../.claude/rules/agents-logic-ladder.md), the
auto `enough` is kernel output the lead reads from `state next`, not a
hook.

## Laws

| Law | Rule | Test |
|---|---|---|
| Sources | no FAILED, AWAIT or blank hand-back is a source; every READY, NEEDS_DECISION or BLOCKED one with text is; the filter distributes over append | `test/State/Run/FoldSpec.hs` |
| Qualifies | a FAILED or AWAIT hand-back never counts as a skeptic's facts | `FoldSpec.hs` |
| No lead turn | a child of an engineer run reaches `review_plan` with no lead record | `test/State/Cli/Shell/ChildReviewSpec.hs` |
| Skeptic only | a standalone review spawns only the skeptic before `review_plan` | `test/State/Cli/Shell/ReviewRunSpec.hs` |
| Old logs | a log that took the `context` loop still decodes | `test/State/Run/ReplaySpec.hs` |
| Readers | the plan lead reads the similar PRs, a reviewer never | `test/State/Review/BodyKindSpec.hs`, `PacketSpec.hs` |

Test paths are under `programs/agents/kernel/`.

## Considered options

- **Keep the `context` loop, auto-close it for children.** Rejected: a
  loop no run needs is dead graph, prose and goldens.
- **A hook records `enough` for a child.** Rejected: the kernel decides it
  from its log, the first rung of the ladder.
- **Exempt the child from the unready-research check.** Rejected: a child
  never records `risk.enough` itself, so there is nothing to exempt.
- **A second source order for the plan.** Rejected: the `BodyKind` order
  is the reading priority for both readers.

## Consequences

- A child review spends no lead turn before `review_plan`.
- A standalone review spawns one agent fewer before planning.
- Known gaps:
  - An old review log that took `context.enough` decodes but fails strict
    replay. Its graph projection rows drop on a rebuild.
  - At the advice cap a long PR body and risk can still cut the code
    context. The cut line says how to read it.

## History

- #838: one review core, the kernel takes an inherited gather, only
  research hand-backs are sources.
- #838: similar PRs reach only the plan lead. A headless review plans no
  `--after` wave.
- #838: a `--tests` shard skips the single lanes.
- #838: the `--after` wave is gone for every review, an engineer's child
  too. 0 of 87 local shards used it. This supersedes the headless-only
  line above.
