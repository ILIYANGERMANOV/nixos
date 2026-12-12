# The run loop

## The loop

```mermaid
sequenceDiagram
  participant Lead as Lead agent
  participant State as state (kernel)
  participant Log as Run store
  participant Worker as Subagent
  Lead->>State: state init --notes notes-dir
  State->>Log: append started
  loop until DONE, STOP or HANDBACK
    Lead->>State: state next
    State->>Log: read the run's log
    State->>State: replay the log, record what GitHub and Fuel already decide, advise
    State-->>Lead: one line, e.g. SPAWN implementer --slice S1 background: no
    alt the step is a subagent's
      Lead->>Worker: spawn (a hook records it)
      Worker-->>Lead: hand-back (a hook records its outcome)
    else the step is the lead's
      Lead->>Lead: do the step
      Lead->>State: state record plan.done
    end
    State->>State: is this an arrow out of the current state?
    State->>Log: append the event, or refuse it
  end
```

Every run moves the same way: the lead asks `state` what to do, does it,
records what happened, and asks again. `state` keeps one event log per run
and decides the next step from that log alone. Five things make the loop
safe:

- **One step at a time.** `state next` prints one action. The lead never
  decides the order of steps; the flow's graph does.
- **Recording is checked.** `state record <step>.<outcome>` is refused (exit
  2, with a `fix:` line) unless that outcome is an arrow out of the state the
  run is in and no cap refuses it. A refused step is not stored; the refusal
  is logged as a `Refused` event, so the next read warns about it.
- **Subagent steps are recorded by a hook.** When a worker hands back, the
  `state-handback` hook records its outcome. If no line was recorded, the
  lead pipes the hand-back into `state handback <role>`.
- **Each subagent is a span.** The spawn hook logs `span_started` with the
  brief in full; the hand-back, or a stop with none, logs `span_ended` with
  the hand-back text. A spawn whose child is a run (a review-lead under an
  engineer, an engineer under a 10x, a delegate) opens a span that is
  telemetry only: the spawned lead's own hooks end it, and the child run's
  hand-back never does. The parent's await counts the child runs alone.
  The spans follow OpenTelemetry's GenAI agent spans:
  - The hook contract's `call` is the harness's tool call id
    (`gen_ai.tool.call.id`). It links a spawn to the agent it started.
  - `status_code` `ok` deviates: OpenTelemetry leaves a success Unset, and
    an export maps `ok` to Unset. A `BLOCKED` hand-back is `ok` too: the
    agent finished.
  - A span's tokens are its own requests only, never its subagents'.
    A count the harness does not report is left out, never 0.
  - `span_started` names the `step` the run was at when it spawned.
    `span_ended` names the `response_model` (`gen_ai.response.model`) when
    the harness reports the model that answered, beside the
    `request_model` (`gen_ai.request.model`) the spawn asked for.
- **Outside facts enter as events.** Before it advises, `state next`
  records what is already decided: the draft PR or its readiness seen on
  GitHub, a skip the Fuel makes, a plan settled by a parent. [`due`][due]
  names the next such event, and [`settledAdvice`][settled] records them
  until none is left. A due event the fold refuses is told
  (`PR sync refused`), not stored.
- **Advice is pure.** [`advise`][advise] reads the run's state and the
  facts, nothing else. [`heldBy`][heldby] holds a hand-back while a worker
  is still at work. Only [`deliver`][deliver] turns the advice into the line
  its reader needs.

```text
state next = load the log -> settledAdvice (record due events) -> advise -> heldBy -> deliver
```

## What `state next` prints

| Line | Means | The lead then |
|---|---|---|
| `SPAWN <role> [--task <id>\|--slice <id>\|--reviewer <id>] background: yes\|no` | the step is a subagent's; a 10x names the task, an engineer the slice, a review the reviewer | spawns that role with `state brief`'s text |
| `ASK <Kind> <question>` | the run must ask a question of its own | asks it with `state ask --kind <Kind>` |
| `ASK <question> - <how>` | a forwarded question waits on the user | asks the user, then records `state answer` |
| `RUN state rule <qid> ... \| state forward <qid> - <question>` | a question from a worker or child waits on this run | rules on it, or forwards it up |
| `RUN state retry <task> ... \| state retry <task> --reopen ... \| state ask ... --from <who> ...` | a stopped child or a worker's hand-back waits on triage | retries the task with a new child, reopens the stopped child, or asks about it |
| `RUN <command>` | one command to run | runs it |
| `RUN one option below` | several options, listed below | picks one |
| `PARKED <qid> <why>` | the run's own question is parked above it | waits for the answer |
| `AWAIT <ci\|merge\|worker\|children> <refs>` | the run waits on something outside it | ends its turn; a hook or the parent wakes it |
| `RESUME <child> <with>` | a child run can go on: its answer came, or its CI | resumes that child |
| `STOP <reason> <why>` | the run stopped (`blocked`, `failed`, `replan`, `rounds`): a stop freezes it, for a reopen | reports it |
| `DONE <refs>` | the run reached its end | reports what it names (a PR url, notes) |
| `HANDBACK <line>` | a run with a caller: its own form of ASK, AWAIT, STOP or DONE | hands back to its caller with `<line>` |

The first line of `state next` is one action; its first word says what
kind. Each kind is a case of [`Action`][action], printed by
[`deliver`][deliver]. Lines below it give where the run is (`at <state>:`),
the options or outcomes, the Fuel, the meters and the step's task.

A run that has a caller cannot talk to the user: a child run of a 10x or
an architect, an engineer's child review run, or a run a spawning agent started. Wherever a top-level run would
print `ASK`, `AWAIT`, `STOP` or `DONE`, such a run prints `HANDBACK` and
the hand-back token its caller reads: `READY`, `NEEDS_DECISION <Kind>`,
`AWAIT`, `BLOCKED` or `FAILED` ([`TokenWord`][tokenword], [`upTo`][upto]).
An `AWAIT` also becomes `HANDBACK AWAIT` when the run cannot be woken.
A lead whose worker is still at work never hands back: it is told to wait
for the worker first ([`heldBy`][heldby]).

## The run store

```mermaid
erDiagram
  runs ||--o{ events : "has"
  runs |o--o{ runs : "parent of"
  runs {
    text id PK
    text parent_run_id FK
    text flow
    text notes_dir
    text created_at
  }
  events {
    integer position PK
    text run_id FK
    integer seq
    integer schema_version
    text type
    text time
    text session_id
    text head_sha
    text hook_digest
    text data "one JSON object"
  }
  blobs {
    text sha256 PK
    integer size_bytes
    blob content
  }
```

All runs of a machine user live in one SQLite database,
`$XDG_STATE_HOME/state/kernel-v2.db` (else
`~/.local/state/state/kernel-v2.db`; [`runStore`][runstore]). An older
`kernel.db` beside it is never opened. `events` is the only truth. `runs`
indexes each run's first event. `blobs` holds file content by sha256
([ADR 0023](../adr/0023-append-only-event-store-with-rebuilt-projections.md)).

| Property | How | Code |
|---|---|---|
| Many readers, one writer | WAL mode; a writer waits up to 5 s for another | [`Connection.hs`][connection] |
| Our file only | open reads `application_id` and `user_version` before it writes; another app's file or a newer schema is refused | [`Connection.hs`][connection] |
| No two events share a number | each write is `BEGIN IMMEDIATE`: read, decide, append under one lock; a misnumbered batch throws | [`Events.hs`][events] |
| Append-only | triggers abort every UPDATE and DELETE on the three tables. A line logged in error gets a `Voided` reversal line; replay drops both | [`appendOnly`][appendonly], [`unvoided`][unvoided] |
| Hook records are idempotent | a hook can fire twice; its record is keyed on a hash of the run, agent and message (`hook_digest`), and a second copy is a no-op | [`Source`][source], [`append`][append] |
| Parent and child runs | the first event of a run adds its `runs` row with its parent, in the same transaction; a 10x's engineers, an architect's delegates and an engineer's review run are children | [`Events.hs`][events] |
| The envelope is columns | `seq`, `time` (UTC, 3 fraction digits), `session_id`, `head_sha` and `hook_digest` are columns; `data` is the payload, one JSON object | [`Codec.hs`][codec] |
| Every line stays readable | each event type has its own `schema_version`. A line this binary cannot read decodes to `Unknown`: dump reads it, while append refuses, naming its seq and type | [`Codec.hs`][codec] |
| Schema migrations | `PRAGMA user_version` counts the migrations applied | [`Migration.hs`][migration] |

To look inside a run, or keep what a fresh agent needs:

| Command | Does |
|---|---|
| `state show` | prints where the run is and what it holds: step, facts, questions, rulings, gaps |
| `state dump <run>` | prints the run's raw rows, as JSON Lines: one object per `events` row, every column but `position` (store-internal append order) a key, `data` as stored |
| `state pending` | prints the questions awaiting an answer |
| `state tasks` | prints each request's card, then each child run, with resume advice for a stopped one |
| `state render mermaid --flow <f>` | prints the flow's graph (the flow, not one run's walk through it) |
| `state init --goal "<goal>"` | logs `started` with the git top as `worktree` and `origin`'s GitHub `owner/name` as `repo`, then the goal word for word as an `instructed` goal |
| `state init --resume <run> [--reopen "<why>"]` | takes the run over from any worktree. While the worktree the run is placed at still is one, the run stays there and the output prints `cd <it>`: only `state move` moves it. A run whose worktree was removed moves to this one and logs `worktree_moved`; a child whose own worktree was removed is refused, naming the `git worktree add` that brings it back. It restores the registered files its notes dir lost, binds the session and prints the resume packet. A stopped run is refused unless `--reopen` names why: then `reopened` is logged first, in the same transaction, and the run goes on where it stopped. A live run given `--reopen`, or a finished run, is refused |
| `state move <dir>` | logs `worktree_moved`: the run now lives in that worktree |
| `state artifact <path\|url> --kind <k> --tier core\|useful\|archive [--span <seq>]` | logs `artifact` at that tier, made by that span when `--span` names one. With no `--tier` it exits 2, logs nothing and prints one `fix:` line per tier. The kernel tiers its own: a plan `core`, a transcript `archive`, a snapshot its source's. A file's bytes are a snapshot in `blobs` (up to 1 MiB, never a transcript's); a handover and the run's end snapshot each registered file that changed |
| `state artifact show <run:seq>` | prints an artifact's stored bytes or its URL; exit 3 when its bytes were not stored, 4 when the line is no artifact |
| `state note --topic <t> --tier core\|useful\|archive "<text>"` | logs `note`, context for a fresh agent, at that tier: `core` a fresh agent must read, `useful` it reads when it helps, `archive` kept for the record only. With no `--tier` it exits 2, logs nothing and prints one `fix:` line per tier |
| `state retier <seq> --tier core\|useful\|archive` | logs `retiered`: the note or artifact at that seq moves to that tier, and the latest retier wins. A seq that is no live note or artifact is refused. A log with no tier on a note or artifact reads it as `useful` |
| `state handover --reason context\|user\|crash --summary "<s>" --next "<step>"... [--reviewed]` | logs `handover`, after a fresh snapshot of each changed file; names each file it could not read, then prints `resume with: state init --resume <run>`. A run the user started with no goal, or a written plan not registered, is refused with one `fix:` line per missing item, and nothing is logged. A context handover without `--reviewed` is refused last, exit 2, nothing logged: it prints the tiered index the successor will load, so the agent can `state retier` first, and its one `fix:` line is the same command with `--reviewed`. A user or crash handover ignores `--reviewed` |
| `state epic open <name> --repo <owner/name> --branch <b>`, `state epic ready <name> --pr <url>`, `state epic merged <name>` | logs `epic_opened`, `epic_ready`, `epic_merged`: an epic opens, its final PR opens, it merges. `ready` again names a replacement final PR; `merged` again succeeds, as the goal holds. Every other move is refused |
| `state task add <id> <title> --base <base> --branch <b> --fuel <f> [...]` | logs `task_added`: at the breakdown step it drafts the plan, past it the task joins the plan. An id the run ever used, dropped included, is refused, and so is an unknown dep or a cycle (`task_cycle`). `state task add --help` lists the flags |
| `state task change <id> [--base <base>] [--after <task>,...\|none] [...]` | logs `task_changed`: each flag given replaces its field, at any step; a cycle is refused `task_cycle` |
| `state task drop <id>` | logs `task_dropped`: the task leaves the breakdown. Refused while its child runs, or while a live task depends on it or takes it as its `on_task` base |
| `state record breakdown.done` | closes the breakdown over the tasks added; refused with none added |
| `state slice add <id> [--after <id>,...\|none] <brief>`, `state slice change <id> [...]`, `state slice drop <id>` | an engineer's slice graph, edited at any step. A change once a worker was sent makes the brief's next version. A used id, an unknown dep or a cycle is refused. A drop is refused while an implementer runs on the slice or a live slice waits on it |
| `state slice worktree <id> <path>` | logs `slice_worktree`: the slice's worktree, an absolute path, recorded after `git worktree add` and before its implementer's spawn. Each worker's span then records that worktree with its `base_revision` at spawn and its `head_revision` at end. With none recorded, a `Worktree:` line in the prompt names it, else the run's own worktree. A missing directory records no checkout |
| `state slice merged <id> <sha>` | the slice's branch merged into the PR branch at that commit. Slices that wait on it can start. The merge that settles the last live slice ends the `implementers` await. It stores the slice's `files`, `lines_added` and `lines_removed`, counted from its first worker's base to its last worker's head; with no recorded commits it stores none |
| `state slice spawned\|stopped <id>`, `state reviewer spawned <id>` | the lead's record of a worker's spawn or stop, when the hook missed it |
| `state requirement add --source <source> <text>`, `state requirement change <id> <text>`, `state requirement drop <id>` | a requirement `R<n>`, edited at any step. A change makes its next version; a dropped id is never used again |
| `state requirements` | prints the run's requirements; a review child's are its parent's |
| `state reviewer drop <id>` | drops a requirement group's reviewer `G<n>`: its id is never used again |
| `state concern raise <id> < <file>` | at triage, logs a `finding` for each finding block on stdin, written as a reviewer's `## Findings`, under the concern's reviewer and shard, each naming the concern as `from_concern`: that settles it. Empty stdin, a block that does not read, an unknown concern or one raised or dropped already is refused, and nothing is logged. `--decide <id>=dropped:<reason>`, with an optional `--note <id>=<text>`, on `triage.done` drops one instead, as `concern_dropped` |
| `state reviewers --fuel <f> --tier <t> [...]` | prints the locked reviewers a review spawns, by the rule a review run seeds them with |
| `state init --flow review --pr <url>\|--base <ref> [--parent <run>]` | starts a review run of a PR or of the diff from a base: standalone, or as a child of `--parent` |
| `state record task head <id> <sha>`, `state record task <id> delivered <pr>` | logs `task_head` and `task`: the task's branch is at that commit, its work is done and its PR is left open for the user |
| `state record instructed <goal\|scope\|rule\|permission> '<words>' [--replaces <seq>]` | logs `instructed`: the user's instruction word for word; `--replaces` retires an earlier one. `goal` only when the user changes the goal. `state record --help` glosses each kind and says which row holds which fact |
| `state record user_needed '<text>' [--blocks t3,t4] [--url <u>]`, `state record user_needed <run:seq> --done [--note <n>]` | logs `user_needed` the moment the user must do something by hand, and `user_needed_done` in the need's own run once it is done. It tells no one: still ask or hand back |
| `state record stopgap <key> <json>\|--unset [--task <id>] --reason <r>` | logs `stopgap_set` or `stopgap_unset`: a keyed value read back later, `--unset` when it ends. Last resort: only when no typed command fits; prose context is a `note`. Never a secret. The value is I-JSON (RFC 7493), at most 1024 bytes; the kernel never reads it |
| `state resume [<run>] [--until <seq>]` | prints the packet a fresh agent resumes from, by tier. Its first line says the context size prints right below it; then the take-over command (with `--reopen` for a stopped run). `core [1.0]` prints in full with its cost in tokens (bytes / 4): the goal (a spawned lead's is its brief), the user's instructions, the last handover's summary and next steps, what moved since it, where the run works, owed work (with what the user must do by hand), epics, tasks with their base, PR and head (a replaced breakdown's too, as they stood), questions, every decision oldest first, open workers, blocker gaps, stopgaps, labels, child runs and sessions, then each core note's text and core file's stored bytes. Past core's soft budget (~10k tokens) it names the notes and files to demote, largest first, each with its `state retier <seq> --tier useful`. `useful [0.5]` lists each note, file, URL and span (one that ended after the last handover, all of them before one) on a line with its cost and the command that loads it. `archive [0.0]` is a count with its cost and `state dump <run>`. An item over 10k tokens is marked BIG. It ends with the loading rule. With no run named, the run `STATE_SESSION` is bound to, else the live run the run store places at this worktree. The harness's adapter sets `STATE_SESSION` for each shell. `--until <seq>` prints it as it was after that line. A line it cannot read refuses it |

To read every run at once, and never to decide (`state next`, `show`,
`tasks` and `resume` read the fold):

| Command | Does |
|---|---|
| `state report <runs\|steps\|signals\|gaps\|waits> [--since <RFC 3339>] [--run <id>]` | prints a fixed report as TSV, header first: one row per run, step visit, signal, gap, or run and step. `--since` keeps rows at or after that time, by each row's own time: a run's is its last event. `--run` keeps the rows of that run's tree: the run and every run below it. A gap's row names its source: who owns the fix |
| `state report review --pr <url> [--json\|--markdown]` | prints the report of the review run started last on that PR: status, head sha, verdict and counts; the verdict is `incomplete` when the review lacks the data one needs (no plan, a failed or unsettled reviewer, under 90% of the files read); `--json` the versioned report ([`review-report.v2.schema.json`](../../programs/agents/kernel/schema/review-report.v2.schema.json), SARIF-shaped findings, its `shortfalls` and `coverage`); `--markdown` the summary the review posts. Exit 0 once the run finished. An active or stopped run still prints its report, with the reason on stderr, exit 3; no review run of the PR prints nothing, exit 3. Run it with the store the review ran in: the launcher sets `XDG_STATE_HOME` |
| `state sql "<select>"` | runs one read-only SELECT on a second, read-only connection and prints its rows as TSV (PostgreSQL COPY text: NULL is `\N`). A write, ATTACH, PRAGMA or recursive CTE is refused as `sql_not_read_only`, a second statement as `sql_not_one_statement` |

The `v_` views are the read API:

- `v_steps`: each step visit, its length and the agent time in it.
- `v_signals`: each refusal, stop, override, void, extension and stuck
  question.
- `v_sessions`: each harness session of a run, with the lead's
  `request_model` and `provider_name` from its `session_started`.
- `v_spans`: each subagent span with its `conversation_id`
  (`gen_ai.conversation.id`): the run's root session, the lead's, for
  every span, one the spawner started included.
- `v_coverage`: each file a reviewer read in a shard of a run's review,
  with its aspect.
- `v_findings`: each finding of a run's review, with its reviewer, its
  severity and the lead's latest call: decision, triage severity or drop
  reason.
- `v_reviews`: each review run, with its PR and the PR's number
  (`change_id`, `vcs.change.id`) or its base, and its diff's
  `lines_added` and `lines_removed`.

Query them before the projection tables, whose shape may change.
`state sql "SELECT sql FROM sqlite_schema"` prints every table and view with
its column comments.

## Replay is a fold

```text
replay g (started :| rest) = the state after every line, less voided lines
fold g s (a <> b)         = fold g s a >>= \s' -> fold g s' b
```

A run's state is never stored. It is rebuilt on each call by applying the
log's events in turn, from the first: a fold. A step event moves the run
along one arrow of the flow's graph, so a log the fold accepts is a valid
walk through the flow ([`Fold.hs`][foldhs]).

- [`replay`][replay] reads a whole log from its `started` line, less each
  void and the line it names.
- [`fold`][fold] continues from a state with more events, so reading a log
  in two parts gives the same state as reading it whole.
- The fold can refuse a line (`Either Refusal`): a log that breaks the graph
  is reported, not silently repaired.

So the same log always gives the same state, on any machine, at any time.
The formal statement is in [CATEGORY-THEORY](CATEGORY-THEORY.md).

## Resume after a crash or a lost context

```mermaid
sequenceDiagram
  participant Old as Old agent
  participant Hook as state-resume hook
  participant New as New agent
  participant State as state (kernel)
  Old-xOld: crash, or context past its warn limit
  Note over Old: context guard: commit, push, state note, state handover
  New->>Hook: session starts
  Hook->>State: record restarted, if agents were at work
  Hook-->>New: state show and state next, as context
  New->>State: state next
  State-->>New: the same next action, e.g. SPAWN implementer --slice S1 background: no
```

The state is the log, so a new agent rebuilds it by replay and goes on
from the same state.

- **A crash or a new session.** At session start the
  [`state-resume`][resumehook] hook prints the run's `state show` and
  `state next`. A fresh or resumed session has lost the agents the lead had
  at work, so the hook records `Restarted` and the advice sends them again;
  a compacted session lost none and records nothing
  ([`restartOf`][restartof]). With no binding yet, the hook takes the live
  run the run store places at the session's worktree. No pointer file holds
  it: the store places each run at its start's worktree, then its last
  `worktree_moved`. `state init --resume <run>` binds a new session to
  the run from any worktree, and leaves the run where it is while that
  worktree exists. Its bind logs
  `session_started` (trigger `init`), so the take-over is in the log. The
  old session's next `state` call is denied: it stops.
- **The user's request.** A typed `/<role> <request>` is logged as the
  run's goal when the session binds; `/<role> resume <run>` never is. A
  lead spawned in the background gets its brief as its goal.
- **A context past its warn limit.** The context guard tells the agent
  to hand over ([what it says](GUARDRAILS.md#guards)). A `state` lead
  enters handover mode there, and may run past the limit while its agents
  hand back. A top-level lead's hard stop lies far beyond, and is no dead
  stop: it is told again to hand over and relay. A `state` lead runs
  `state note --tier core|useful|archive` and `state handover`, which refuses while a run the user started has no
  goal, or a written plan is not registered. A subagent's caller then spawns a fresh one; for a top-level
  lead, a successor session takes the run on, or with none the user runs
  `/<role> resume <run>` in a fresh session, whose first command is
  `state init --resume <run>`.
- **A child run.** A 10x or an architect wakes a child that waits with `RESUME
  <child>`; the parent's log records `Resumed`. A stopped child takes no
  `Resumed` this way: `state record resumed <child>` is refused, and its
  `fix:` names the reopen (A stopped child, below).
- **A stopped run.** A stop freezes the run: its questions (pending,
  forwarded, parked), tasks and place stay as they were. After a stop the
  run still logs a refusal, feedback, what the harness saw, a self-resume's
  step, a gap and its moves, a need's status, a void, an answer coming
  down, a note or an artifact. It logs what the hooks record on their own
  too: a session's start and its restart, a span's start and end, an agent
  ended with no hand-back. Any other event is refused `after_stop`.
  `state init --resume <run> --reopen "<why>"` logs `reopened` and takes the
  run over: `state next` gives the action at the step where it stopped. Any
  stop reason reopens. A finished run never does: it takes only those logged
  facts, and anything else is refused `after_finish`. Reopening a lead
  leaves its children stopped: the lead reopens each itself (next). One
  table decides all this ([`Lifecycle.hs`][lifecycle], drawn in
  [CATEGORY-THEORY](CATEGORY-THEORY.md#fold-the-log-acts-on-run-states)).
- **A stopped child.** Its lead reopens it under the same id, in the lead's
  worktree: `state retry <task> --reopen --why "<w>"`. It is a retry, so
  it triages the stop as a Stuck question and rules it `reopen`.
  - It takes only the task's latest child, once the lead heard its stop,
    even after the lead asked that stop as a question (`state ask
    --from`). A stop the lead never heard is piped in first with `state
    handback <role>`.
  - It spends a retry, as a new child would: `tries` counts children and
    reopens. With no retry left it is refused, and its `fix:` forwards a
    Stuck question to the user.
  - It writes the child's log first, `reopened`, then the lead's: the
    question, its ruling and `Resumed`. The child's `reopened` is keyed by
    a hook digest of the lead, the child and the seq of the child's stop,
    so a second copy is a no-op. The lead's three are one transaction
    under its lock. A crash between the two logs is finished by the same
    command run again: the child's copy is a no-op, and the lead's three
    are written. Once both are written, the lead's log shows the child
    reopened, so a rerun writes nothing and prints the brief again.
  - It prints the task's brief. Its init line, `state init --resume
    <child>`, rejoins the child in its worktree, where it stopped. The
    lead's `state next` prints `RESUME <child> reopened`.

What the agent remembers is a convenience; what the log says is the truth.
The limits that end a run on purpose are in [GUARDRAILS](GUARDRAILS.md).

## Decisions

[ADR 0014](../adr/0014-pure-core-event-sourced-flow.md) (a run is a pure
fold over an event log in one SQLite store),
[ADR 0016](../adr/0016-hooks-drive-the-state-record.md) (hooks drive the
record; PR state comes from GitHub) and
[ADR 0023](../adr/0023-append-only-event-store-with-rebuilt-projections.md)
(an append-only event store with rebuilt projections). All ADRs:
[ARCHITECTURE](ARCHITECTURE.md#the-adrs). The flows themselves are in
[FLOWS](FLOWS.md).

[due]: https://github.com/ILIYANGERMANOV/nixos/blob/1d114af7f556b904900b6aea70b733cabfd3ab32/programs/agents/kernel/src/State/Protocol/Advice.hs#L360
[settled]: https://github.com/ILIYANGERMANOV/nixos/blob/1d114af7f556b904900b6aea70b733cabfd3ab32/programs/agents/kernel/src/State/Cli/Shell.hs#L1536
[advise]: https://github.com/ILIYANGERMANOV/nixos/blob/1d114af7f556b904900b6aea70b733cabfd3ab32/programs/agents/kernel/src/State/Protocol/Advice.hs#L455
[heldby]: https://github.com/ILIYANGERMANOV/nixos/blob/1d114af7f556b904900b6aea70b733cabfd3ab32/programs/agents/kernel/src/State/Protocol/Advice.hs#L1158
[deliver]: https://github.com/ILIYANGERMANOV/nixos/blob/1d114af7f556b904900b6aea70b733cabfd3ab32/programs/agents/kernel/src/State/Protocol/Advice.hs#L1186
[action]: https://github.com/ILIYANGERMANOV/nixos/blob/1d114af7f556b904900b6aea70b733cabfd3ab32/programs/agents/kernel/src/State/Protocol/Advice.hs#L312
[upto]: https://github.com/ILIYANGERMANOV/nixos/blob/1d114af7f556b904900b6aea70b733cabfd3ab32/programs/agents/kernel/src/State/Protocol/Advice.hs#L1259
[tokenword]: https://github.com/ILIYANGERMANOV/nixos/blob/1d114af7f556b904900b6aea70b733cabfd3ab32/programs/agents/kernel/src/State/Protocol/Handback.hs#L146
[runstore]: https://github.com/ILIYANGERMANOV/nixos/blob/1d114af7f556b904900b6aea70b733cabfd3ab32/programs/agents/kernel/src/State/Protocol/Binding.hs#L94
[connection]: ../../programs/agents/kernel/src/Effects/Store/Connection.hs
[events]: ../../programs/agents/kernel/src/Effects/Store/Events.hs
[migration]: ../../programs/agents/kernel/src/Effects/Store/Migration.hs
[appendonly]: ../../programs/agents/kernel/src/Data/Table.hs
[unvoided]: https://github.com/ILIYANGERMANOV/nixos/blob/1d114af7f556b904900b6aea70b733cabfd3ab32/programs/agents/kernel/src/State/Run/Fold.hs#L462
[source]: https://github.com/ILIYANGERMANOV/nixos/blob/1d114af7f556b904900b6aea70b733cabfd3ab32/programs/agents/kernel/src/State/Run/Event.hs#L145
[append]: https://github.com/ILIYANGERMANOV/nixos/blob/1d114af7f556b904900b6aea70b733cabfd3ab32/programs/agents/kernel/src/State/Run/Fold.hs#L495
[codec]: ../../programs/agents/kernel/src/State/Run/Codec.hs
[foldhs]: ../../programs/agents/kernel/src/State/Run/Fold.hs
[replay]: https://github.com/ILIYANGERMANOV/nixos/blob/1d114af7f556b904900b6aea70b733cabfd3ab32/programs/agents/kernel/src/State/Run/Fold.hs#L434
[fold]: https://github.com/ILIYANGERMANOV/nixos/blob/1d114af7f556b904900b6aea70b733cabfd3ab32/programs/agents/kernel/src/State/Run/Fold.hs#L486
[resumehook]: https://github.com/ILIYANGERMANOV/nixos/blob/1d114af7f556b904900b6aea70b733cabfd3ab32/programs/agents/kernel/hooks.nix#L13
[restartof]: https://github.com/ILIYANGERMANOV/nixos/blob/1d114af7f556b904900b6aea70b733cabfd3ab32/programs/agents/kernel/src/State/Protocol/Hook.hs#L676
[lifecycle]: ../../programs/agents/kernel/src/State/Run/Lifecycle.hs
