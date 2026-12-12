# A review run a user starts is strict

A review lead cut its own process short through the hatches the hook laws
leave open: `state override`, `state void`, a hand-recorded spawn and a
piped hand-back. A run a user starts (CI, `/review`, a dry run) has no
caller to catch that. This ADR makes such a run strict: it closes those
hatches, keeps every refusal finishable and bounds each respawn. A child
review inside an engineer or architect run keeps every fallback. Design:
#805.

```text
state init --flow review    principal ByUser  -->  Strict   (hatches closed)
child review of a lead      principal ByRole  -->  Lenient  (every fallback)
```

## Decisions

- **Strict is derived, not a flag.** `strictness :: Start -> Strictness`
  (`State.Run.Strictness`) is `Strict` when the flow is review and the
  principal is `ByUser`. ByRole and ByCaller review runs are `Lenient`.
- **A strict run closes four hatches.** `state override`, `state void`, a
  hand-recorded spawn (`<step>.spawned`, `reviewer spawned`) and a piped
  hand-back, the lead's own `FAILED` included. Each is refused as
  `StrictHatch` with a legal fix line.
- **Refusals live in the commands, not the fold.** The CLI refuses a hatch.
  The fold stays permissive, so old logs replay (ADR 0023).
- **A missed hook costs a respawn, never a pipe.** A dead worker's fix line
  says "end your turn". The Stop hook closes the unseen agent as an attempt,
  and `state next` offers the respawn.
- **Bounded respawn.** A reviewer slot runs 4 attempts (1 + 3 respawns),
  then it is Failed. This holds in every review run. A respawn resumes from
  the earlier attempt's kernel data.
- **A typed regroup.** `triage.regroup` replaces every `override` fix line
  at triage. At its Fuel cap the run stops as a flow failure.
- **Strict gather.** Planning needs one research and one derisk hand-back
  that is READY with a body. Researcher and skeptic share 3 respawns. At the
  cap the run stops.
- **No hook fallback hint.** A strict run's advice drops the "if a hook
  missed" line.

## Laws

| Law | Rule | Test |
|---|---|---|
| No dead ends | every refusal a strict run can hit has a fix line with no hatch | `test/State/Cli/CodeSpec.hs` |
| Hatches | each hatch is refused in a strict run with a legal fix line | `test/State/Cli/Shell/ReviewRunSpec.hs` |
| Lenient children | a child review keeps every hatch | `test/State/Cli/Shell/ChildReviewSpec.hs` |
| Replay | strict rules are command refusals; the fold replays old logs | `test/State/Run/ReplaySpec.hs` |
| Bounded respawn | a slot is spawned at most 4 times, its attempt count never drops and Failed is final | `test/State/Run/Work/ReviewerSpec.hs` |
| Gather | a 4th gather respawn is refused and the run stops; a loop with facts never stops | `test/State/Cli/Shell/ReviewRunSpec.hs` |

Test paths are under `programs/agents/kernel/`.

## Considered options

- **A `--strict` flag on `state init`.** Rejected: the flow and the
  principal already say it.
- **Strict for every review run.** Rejected: it breaks "a missed hook never
  blocks" for engineer child reviews.
- **Pipe the dead worker's text.** Rejected: lossy, and the hatch that let a
  lead cut the process.
- **Refuse, or ask, at the regroup cap.** Rejected: refuse loops between two
  refusals, and a headless run has no one to ask.

## Consequences

- **Departs from ADR 0016**, "best effort, fail open": in a strict run the
  prose names no hand fallback.
- **Departs from ADR 0013**, "a program must not limit the agent": a strict
  run limits the lead on purpose.
- A stopped run exits 3, like a running one. CI resumes it up to its resume
  limit, then the job turns red.
- Child reviews at Max lose 2 attempts per slot: the cap holds in every
  review run.
- Known gaps:
  - A lead that spawns a 5th agent by hand is not stopped. The kernel
    neither advises nor counts it.
  - An agent with no slot stays open after a dead end of the session.

## History

- #805: strict top-level review runs, no dead ends, bounded respawn.
- #838: amended by [ADR 0028](0028-review-core.md): the strict gather
  needs one skeptic hand-back with facts, no separate research one.
