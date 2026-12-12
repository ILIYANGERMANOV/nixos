# A review's shards are reviewer slots on the work graph

A review ran one reviewer per lane over the whole diff. On a big pull
request one reviewer cannot hold the whole diff in context, and nothing
looked at how the parts fit together. This ADR splits a review into
shards, places them on the work graph of ADR 0024 as reviewer slots, and
adds one plain shard, `seams`, for the files where the others meet. It also
gives the review its own rung: a review never asks the user. Design: #774.

```text
review_plan:   shard api    shard ui    shard seams
                   |            |             |
review_group:  lane@api     lane@ui     lane@seams    <- in parallel
```

## Decisions

- **A slot is a reviewer on a shard.** `Slot {reviewer, shard}`, with
  `ShardRef = WholeDiff | Planned ShardId`
  ([`Review/Slot.hs`](../../programs/agents/kernel/src/State/Review/Slot.hs)).
  A review that plans no shard reviews the whole diff. A slot with no
  shard parses as `WholeDiff`, so an old reviewer event decodes with no
  wire change (ADR 0023).
- **Shards ride the reviewer `Kind`, no third kind.** The reviewer kind of
  ADR 0024 keys its nodes by slot
  ([`Run/Work/Reviewer.hs`](../../programs/agents/kernel/src/State/Run/Work/Reviewer.hs)).
  A shard's waits become each of its slots' `after`: its `--after`, or
  none for `seams`
  ([`waitsOn`](../../programs/agents/kernel/src/State/Review/Log.hs)). An edge A -> B
  means "B reads A's findings". Slots with no edge run in parallel, as the
  work graph's antichain.
- **The lead plans shards by context.** At `review_plan` it runs
  `state shard add <id> --title --why --assign <path>... [--context <path>]...
  [--after <id>,...]`, or `state shard drop <id>`. `state shard add`
  refuses a shard covering more than 12 files of the diff
  (`maxShardFiles`), any `--after` on `seams` and `seams` in another
  shard's `--after`
  ([`plannable`](../../programs/agents/kernel/src/State/Review/Log.hs)).
  The kernel checks the plan as `review_plan.done` is recorded. Neither
  check runs in the fold, so every log replays
  ([`planHolds`](../../programs/agents/kernel/src/State/Review/Log.hs)):
  - every file of the diff sits in some shard, and every assigned path
    covers a file (Partition);
  - with two or more shards, shard `seams` is planned, else
    `SeamsMissing` names the shards. Its waits are derived, never stored:
    it waits on none, so it starts with the first reviewers.
- **`seams` is a plain shard with a reserved id**
  ([`Run/Id.hs`](../../programs/agents/kernel/src/State/Run/Id.hs)).
  Every locked lane reviews every shard. A bug lane's slot reads one; a
  house-rules or tests slot reads two named ones adjacent in the plan's
  order, `seams` between them aside, sitting on the first, so slot ids and
  the store stay
  ([`Review/Seed.hs`](../../programs/agents/kernel/src/State/Review/Seed.hs)
  `shardsPerReviewer`). `seams` stays single, and so does a named shard
  left without a partner. Requirement groups go on `seams`,
  or on the only shard. A slot's packet holds its shards, the shard
  map and the findings of the slots it waits on, none for seams
  ([`Review/Packet.hs`](../../programs/agents/kernel/src/State/Review/Packet.hs)).
- **Caps by Fuel bound the cost.** The reviewer kind caps the slots
  (reviewer x shard) one plan may plant, refused at `review_plan.done`,
  and the workers in flight at once, whatever the Fuel. The values are in
  [GUARDRAILS: Fuel and caps](../harness/GUARDRAILS.md#fuel-and-caps).
  Fuel sizes caps and lanes; it never skips a stage.
- **The kernel reads the hand-back.** A reviewer hands back `READY`, then
  its Coverage, Findings and Requirements blocks. The kernel parses them
  into the files it read, its findings and its requirement verdicts
  ([`Review/Handback.hs`](../../programs/agents/kernel/src/State/Review/Handback.hs)).
  A finding's place reads leniently: `path:N`, a range `path:N-M`, a
  GitHub anchor or backticks, and a path whose lines do not read is the
  whole file. A bullet missing its severity, title, why or fix is kept
  with a neutral stand-in triage corrects. Only a bullet whose place holds
  no path is dropped, kept as written on the attempt's end; the others
  stand. A block whose
  structure does not parse fails the attempt, which is retried. Its `Gap:`
  lines are logged however it settles. A slot that left files unread gets
  a successor told which ones.
- **One risk block.** The engineer's `derisk` and the review's gather share
  [`risk`](../../programs/agents/kernel/src/State/Flow/Block.hs): a
  skeptic's pre-mortem first, then researchers, at half the gathering's
  cap. The engineer adds an interview; the review runs it alone.
- **The review flow** is `fuel > gather > review_plan > review_group
  (parallel) > triage > handback`. The verdict and the report are pure
  functions of the log, not steps.
- **A review never asks the user.** The review-lead sits on its own rung,
  `ReviewLead`, which answers every kind of question and forwards none
  ([`Role.hs`](../../programs/agents/kernel/src/State/Role.hs),
  [`Ask.hs`](../../programs/agents/kernel/src/State/Run/Ask.hs)). A review
  runs headless in CI, where no one could answer.
- **House-rules is always locked.** Every review seeds the house-rules
  lane, at any Fuel, tier or facts
  ([`Review/Seed.hs`](../../programs/agents/kernel/src/State/Review/Seed.hs)).

## Laws

| Law | Rule | Test |
|---|---|---|
| Partition | a plan is refused exactly when a file is in no shard, naming each one | `test/State/Review/LogSpec.hs` |
| Seams | two or more shards hold `seams`, which waits on none however the plan is built; dropping any other shard keeps a plan that holds | `LogSpec.hs`, `test/State/Cli/Shell/ReviewRunSpec.hs` |
| Shard size | `state shard add` refuses a shard covering more than 12 files of the diff, filtered and deferred ones aside, or porting from a path neither in the checkout nor deleted by the diff | `LogSpec.hs`, `ReviewRunSpec.hs` |
| Bounded | a plan past the cap at a Fuel is past it at every lower Fuel | `test/State/Run/Work/ReviewerSpec.hs` |
| In flight | never more workers in flight than the in-flight cap | `ReviewerSpec.hs` |
| Locked | no sequence of operations drops a locked reviewer once planted | `ReviewerSpec.hs` |
| Pure packet | the same log gives a seams slot the same packet | golden `test/State/Review/PacketSpec.hs` |
| Verdict | the merge verdict is a join: the worst kept severity sets it, and a Not met requirement makes it at least Changes needed | `test/State/Review/FindingSpec.hs` |
| Partial accept | every finding bullet is kept as a finding or dropped as written, never both, never lost | `test/State/Review/HandbackSpec.hs` |
| Antichain | slots with no edge run at once, seams among them | the end-to-end test in `programs/pr-review/test_post.py` |

Test paths are under `programs/agents/kernel/` unless named in full.

## Considered options

- **Shards by line count.** Rejected: it cuts context, so a reviewer can
  miss what another shard holds.
- **Routing files to lanes by path class.** Rejected: a wrong class
  silently skips a lane.
- **The lead picks the depth in prose.** Rejected: the kernel could not
  check or cap it.
- **A dedicated integration slot for seams.** Rejected: a special case.
  The seams shard is a plain shard with one edge rule.
- **A third work `Kind` for shards.** Rejected: it duplicates the reviewer
  nodes.
- **Reviewers call `state` live per file.** Rejected: one tool call per
  file.
- **The lead logs findings from the hand-backs.** Rejected: it spends the
  lead's tokens and can drift from what was handed back.
- **Refuse the whole hand-back for one bad finding.** Rejected: one bad
  citation lost every finding of the attempt, and its retry redid the
  whole slot.
- **Read hooks as coverage proof.** Rejected for now: a subagent's hooks
  may not fire, and a shell read bypasses them. Coverage is the
  reviewer's claim.
- **A separate derisk step after the gather, or one skeptic only.**
  Rejected: the shared risk block covers both flows.

## Consequences

- A big pull request is reviewed shard by shard, in parallel, the seams
  among them. The work graph needs no new scheduler.
- **Deviation from the design:** #774 says Fuel defaults to Max. The
  reusable workflow
  [`pr-review.yml`](../../.github/workflows/pr-review.yml) defaults its
  `fuel` input to `balanced`, the cheaper run. A caller passes
  `fuel: max` for more lanes and slots. The kernel's own default, for a
  run that never sets its Fuel, stays Max.
- **Deviation from the design:** #774 says "MergeVerdict ignores
  requirement verdicts". A dry run posted Mergeable with a requirement
  Not met, so a Not met requirement now makes the verdict at least
  Changes needed. Don't merge stays Don't merge. Unverified sets nothing.
- Known gaps:
  - Low Fuel's slot cap leaves little room for shards: every locked lane
    reviews every shard, so a big pull request at Low gets few shards.
  - The gather reads the repo's rules from the pull request's head, so a
    pull request can rewrite the rules it is judged by (#793).
  - The end-to-end test proves the kernel lets edge-free slots overlap,
    `seams` among them. It does not prove that a live backend spawns them
    in parallel.

## History

- #774: review shards on the work graph, the seams shard, the risk block
  and the `ReviewLead` rung.
- `seams` waits on every other shard by derivation, not a stored
  `--after`: a lead that planned it first met a refusal whose fix line did
  nothing. Shards are capped at 12 files of the diff.
- #805: `seams` starts with the first reviewers, not after every shard.
  Its packet no longer holds the other shards' findings.
- #838: amended by [ADR 0028](0028-review-core.md): the review's risk
  block needs no researcher after the skeptic, a headless review's
  `--after` is refused, and a `--tests` shard skips the single lanes.
- #838: wave removed, see [ADR 0028](0028-review-core.md).
