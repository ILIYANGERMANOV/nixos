# A work graph folded from edits, one block for every kind of work

The 10x fanned its tasks out through `State/Run/Fan.hs`: a ready set over
task dependencies, built for one kind of work. Slices and reviewers need
the same block: nodes, "after" edges, a status per node, workers sent to
the ready ones, and an await that ends once all are settled. This ADR
makes that block one pure module with a `Kind` record, and the 10x task
its first kind. Design: #548.

```text
edits   ──fold──► graph P
records ──join──► status σ
(P, σ)  ──ready──► the nodes to send a worker to
(P, σ)  ──settled──► the await may end
```

## Decisions

- **A plan is a finite poset.** Series `:>` is its chain case, `parallel`
  its antichain case. The work graph is the general case: an N-shaped plan
  is not series-parallel, so it needs a ready-set scheduler. The flow core
  (ADR 0020) does not change.
- **One module, two files.** `State/Run/Work.hs` is generic and pure.
  `State/Run/Work/Task.hs` is the 10x task: its `Kind` value, its status
  rules and its 10x-only views (PRs, heads, CI waits, rounds). It is not
  named Graph: `State/Category/Graph.hs` is the flow's graph.
  `Run/Fan.hs` is gone, not kept beside it.
- **What varies by kind is a `Kind` record.**

  | Field | What it is | Task |
  |---|---|---|
  | `noun` | what one node is called | `task` |
  | `worker` | the role sent to a node | engineer |
  | `runsAs` | `AsSpan` or `AsChildRun` | `AsChildRun` |
  | `key`, `after`, `buildsOn`, `withAfter` | a node's id, the nodes it waits on, the ones it builds on | id, deps, base |
  | `childNode` | the node a child run took | from `spawned` |
  | `enables` | E: the statuses that free dependents | Merged |
  | `settles` | S: when a status ends the await | see below |
  | `seed` | the nodes every plan starts with | none |
  | `retries` | workers after the first one stopped, per Fuel | 1 at every Fuel |

- **Settled is a `Settling`, not a plain set S.** Whether a status ends the
  await can hang on its workers, so `settles :: s -> Settling`:

  | Case | Settled when | Task status |
  |---|---|---|
  | `Aside` | always; a new worker clears it | Parked |
  | `OnceIdle` | no worker of it runs | in review, merged, kept, delivered |
  | `Open` | never: the lead still has work on it | a round |
  | `Awaited` | never; no new worker is sent while its latest child is finished | in CI |

- **The graph is a fold of its edits.** `Edit` is `Add`, `Change`, `Drop`
  or `Depend`, and `edit` returns the new graph or a `Refusal`. A cycle
  (`Data.Graph` SCCs), an unknown node, a duplicate id or a dropped id is
  refused. Each refusal prints `fix:` with the command to run.
  Today's events keep their wire form (ADR 0023), so no edit has an
  event of its own yet. In the task kind, `Add` rides `task_added`, and
  `Change` rides `task_base_changed` and a `task` move to a round.
  `Depend` and `Drop` have no event.
- **Tombstones.** A dropped node's id stays in `dropped`, so it is never
  reused. A node is not dropped while a worker is at work on it or a live
  node builds on it.
- **Status is a join keyed by (node, revision).** `record` writes a
  `Mark` with the event's seq as its `Stamp`; the later stamp wins. This
  is a last-writer-wins register, a standard state-based CRDT join. So a
  record twice equals once, and a hook's record and the lead's are one.
  The 10x task's revision is its round. A strict status order was
  rejected: it would refuse moves the 10x makes today, such as a parked
  task reset on respawn. Merged is still absorbing: a later move is a
  refused edit, not a join rule.
- **Ready and settled are pure.** `ready` is the live nodes not settled,
  not `Awaited` past a finished child, free of a worker, and each node
  they wait on in E (GitHub Actions' `needs`).
  `settled` holds when every live node is settled. Neither does IO.

## Laws

Each is a hedgehog property in
`programs/agents/kernel/test/State/Run/WorkSpec.hs`.

| Law | Rule |
|---|---|
| Replay | edits fold to the nodes and refusals a plain model of nodes, edges and tombstones gives; records joined in any order give one status |
| Idempotent | `σ ⊔ r ⊔ r = σ ⊔ r` |
| Ready | a live node is ready exactly when it is not settled, is not `Awaited` while its latest child is finished, has no worker (none at work, no child running, its last stop triaged, no question open) and each node it waits on is in E. So an `Open` node with no worker is ready, and an `Awaited` one is ready again once its stopped child is triaged |
| Join | the await ends exactly when every live node is settled |
| Antichain | with no edges, every live node that may start is ready at once, as `parallel` |
| Acyclic | no edit sequence stores a cycle; an edit is refused exactly when it would close one |

Partition, totality and bounded (#548) come with slices and the review
run.

## Considered options

- **A new core constructor for DAGs.** Rejected: `parallel` plus run data
  already covers any poset.
- **One noun ("task" or "node") everywhere.** Rejected: "task" clashes
  with 10x tasks, "node" is too abstract for small models. Each kind
  names its own.
- **A strict status order as the join.** Rejected: it changes what the
  10x does today. Last writer wins by seq keeps every golden.
- **Keep `Fan` for differential tests.** Rejected: it keeps legacy code.
  The goldens, an in-flight 10x replay among them, prove behaviour kept.

## Consequences

- Slices and reviewers are new `Kind` values, not new schedulers.
- Every golden stays byte-identical; an old 10x log replays to the same
  state.
- A new edit needs its event and command before agents can make it.

## History

- #548: the work graph replaces `Run/Fan.hs`; the 10x task is its first
  kind.
