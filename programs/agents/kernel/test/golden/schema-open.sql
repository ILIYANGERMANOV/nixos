CREATE TABLE runs (
  -- One row per run. A write-once index of the run's first event (started),
  -- inserted in that event's transaction. Never updated, never deleted.

  -- The run's id, as state init made it. An event prints as <id>:<seq>, so an id holds no colon.
  id            TEXT NOT NULL PRIMARY KEY
                CONSTRAINT runs_id_format CHECK (id <> '' AND instr(id, ':') = 0),
  -- The run that started this one. Optional: a top-level run has no parent.
  parent_run_id TEXT REFERENCES runs (id)
                CONSTRAINT runs_parent_run_id_not_self CHECK (parent_run_id IS NOT id),
  -- The flow the run follows: engineer, 10x, architect or chief today.
  -- Open text on purpose: a CHECK here could never change. The codec is its one parser.
  flow          TEXT NOT NULL,
  -- The directory that holds the run's notes, as given to state init. The store finds a run by it.
  notes_dir     TEXT NOT NULL,
  -- The time of the started event: the kernel's clock at append.
  -- RFC 3339 profile: UTC, uppercase T and Z, exactly 3 fraction digits. Text order is time order.
  created_at    TEXT NOT NULL
                CONSTRAINT runs_created_at_format CHECK (
                  length(created_at) = 24
                  AND created_at IS strftime('%Y-%m-%dT%H:%M:%fZ', created_at, '+0 seconds'))
) STRICT;
CREATE INDEX runs_parent_run_id_idx ON runs (parent_run_id);
CREATE INDEX runs_notes_dir_idx ON runs (notes_dir);
CREATE TABLE events (
  -- The log: one row per event, append-only. The only truth.
  -- Every table below blobs is rebuilt from these rows.

  -- The order of appends across all runs. SQLite sets it: the writer never does.
  -- The event-store word is global_position.
  position       INTEGER PRIMARY KEY,
  -- The run this event belongs to. CloudEvents source.
  run_id         TEXT    NOT NULL REFERENCES runs (id),
  -- The event's place inside its run: dense from 1, checked by the writer.
  -- CloudEvents sequence. The event's id is <run_id>:<seq>.
  seq            INTEGER NOT NULL
                 CONSTRAINT events_seq_positive CHECK (seq >= 1),
  -- The version of this event type's payload, from 1. A change of shape bumps it.
  schema_version INTEGER NOT NULL
                 CONSTRAINT events_schema_version_positive CHECK (schema_version >= 1),
  -- What happened. CloudEvents type: a fixed name such as asked, or <step>.<outcome>.
  -- Open text on purpose: flows add steps, and a CHECK here could never change.
  type           TEXT    NOT NULL
                 CONSTRAINT events_type_not_empty CHECK (type <> ''),
  -- CloudEvents time: the kernel's clock at append, for every event.
  -- RFC 3339 profile: UTC, uppercase T and Z, exactly 3 fraction digits. Text order is time order.
  time           TEXT    NOT NULL
                 CONSTRAINT events_time_format CHECK (
                   length(time) = 24
                   AND time IS strftime('%Y-%m-%dT%H:%M:%fZ', time, '+0 seconds')),
  -- The harness session that wrote the event. Optional: a plain shell has no session.
  session_id     TEXT
                 CONSTRAINT events_session_id_not_empty CHECK (session_id IS NOT ''),
  -- The commit the worktree was at. Optional: a repo with no commit yet has none.
  -- A git object id: 40 (SHA-1) or 64 (SHA-256) lowercase hex.
  head_sha       TEXT
                 CONSTRAINT events_head_sha_format CHECK (
                   head_sha IS NULL
                   OR (length(head_sha) IN (40, 64) AND head_sha NOT GLOB '*[^0-9a-f]*')),
  -- The dedupe key of an event a hook wrote: FNV-1a 64, 16 lowercase hex, zero padded.
  -- NULL means a CLI line. A hook that fires twice appends once.
  hook_digest    TEXT
                 CONSTRAINT events_hook_digest_format CHECK (
                   hook_digest IS NULL
                   OR (length(hook_digest) = 16 AND hook_digest NOT GLOB '*[^0-9a-f]*')),
  -- CloudEvents data: the payload, one JSON object (I-JSON). Its keys depend on type.
  -- A union inside it carries one tag key, kind.
  data           TEXT    NOT NULL
                 CONSTRAINT events_data_json_object CHECK (json_valid(data) AND json_type(data) = 'object'),
  UNIQUE (run_id, seq),
  UNIQUE (run_id, hook_digest)
) STRICT;
CREATE INDEX events_type_idx ON events (type);
CREATE INDEX events_session_id_idx ON events (session_id);
CREATE TABLE blobs (
  -- The content of registered files, stored once per content. Append-only.
  -- An artifact event names a file by path and sha256. The file's bytes live here
  -- when the writer snapshots them (files up to 1048576 bytes; the cap lives in the writer).

  -- SHA-256 of content: 64 lowercase hex. The OCI digest without its sha256: prefix.
  sha256     TEXT    NOT NULL PRIMARY KEY
             CONSTRAINT blobs_sha256_format CHECK (length(sha256) = 64 AND sha256 NOT GLOB '*[^0-9a-f]*'),
  -- The length of content in bytes. OCI size. Kept beside content for the OCI mapping.
  size_bytes INTEGER NOT NULL,
  -- The file's bytes, as read once at registration. OCI data.
  content    BLOB    NOT NULL,
  CONSTRAINT blobs_size_bytes_matches_content CHECK (size_bytes = length(content))
) STRICT;
CREATE TRIGGER runs_no_update BEFORE UPDATE ON runs
BEGIN SELECT RAISE(ABORT, 'runs is append-only: a run never changes'); END;
CREATE TRIGGER runs_no_delete BEFORE DELETE ON runs
BEGIN SELECT RAISE(ABORT, 'runs is append-only: a run is never deleted'); END;
CREATE TRIGGER events_no_update BEFORE UPDATE ON events
BEGIN SELECT RAISE(ABORT, 'events is append-only: log a new event'); END;
CREATE TRIGGER events_no_delete BEFORE DELETE ON events
BEGIN SELECT RAISE(ABORT, 'events is append-only: void a line with state void'); END;
CREATE TRIGGER blobs_no_update BEFORE UPDATE ON blobs
BEGIN SELECT RAISE(ABORT, 'blobs is append-only: new content is a new row'); END;
CREATE TRIGGER blobs_no_delete BEFORE DELETE ON blobs
BEGIN SELECT RAISE(ABORT, 'blobs is append-only: content is never deleted'); END;
CREATE TABLE projection_versions (
  -- One row per projection module. Every projection is dropped, recreated and refolded
  -- when any one's DDL text differs from sqlite_schema.sql, or its version here from the kernel's.

  -- The projection module's name, such as tasks or questions.
  name    TEXT    NOT NULL PRIMARY KEY,
  -- The version of the module's rows function, from 1. Bumped by hand when the rows change.
  version INTEGER NOT NULL
          CONSTRAINT projection_versions_version_positive CHECK (version >= 1)
) STRICT;
CREATE TABLE run_states (
  -- Where a run stands now. One row per run.

  -- The run.
  run_id      TEXT NOT NULL PRIMARY KEY REFERENCES runs (id),
  -- active: the flow goes on. stopped: a stop event ended it. finished: the flow reached its end.
  status      TEXT NOT NULL
              CONSTRAINT run_states_status_enum CHECK (status IN ('active', 'stopped', 'finished')),
  -- The flow state the run is at, such as review or gather/researchers. out or exit once finished.
  step        TEXT NOT NULL,
  -- Why the run stopped. Set only when stopped.
  stop_reason TEXT
              CONSTRAINT run_states_stop_reason_enum CHECK (stop_reason IN ('blocked', 'failed', 'replan', 'rounds')),
  -- The stop's own words. Set only when stopped.
  stop_detail TEXT,
  -- The run's Fuel: how many tokens and how much time it may spend. max until a fuel.set event.
  fuel        TEXT NOT NULL
              CONSTRAINT run_states_fuel_enum CHECK (fuel IN ('low', 'balanced', 'max')),
  -- The user's goal, word for word: the newest instructed goal in force. Optional: a run told none has none.
  goal        TEXT,
  -- The git worktree the run works in: an absolute path. The latest worktree_moved event wins.
  worktree    TEXT NOT NULL,
  -- The repository the run works in, as owner/name. Optional: a worktree with no GitHub remote has none.
  repo        TEXT,
  -- The run's own pull request. Optional: none before the draft.
  pr_url      TEXT,
  -- The branch the run's pull request targets. Optional: none before the draft.
  base_branch TEXT,
  -- The branch the run's pull request comes from. Optional: none before the draft.
  head_branch TEXT,
  -- The ticket the run wrote. Optional: most runs write none.
  ticket_url  TEXT,
  CONSTRAINT run_states_stop_reason_iff_stopped CHECK ((stop_reason IS NOT NULL) = (status = 'stopped')),
  CONSTRAINT run_states_stop_detail_iff_stopped CHECK ((stop_detail IS NOT NULL) = (status = 'stopped'))
) STRICT;
CREATE TABLE step_visits (
  -- Each stay of a run at one flow state, in order. A loop visits a state again: a new row.

  -- The run.
  run_id     TEXT    NOT NULL REFERENCES runs (id),
  -- The seq of the event that moved the run into the state.
  id         INTEGER NOT NULL,
  -- The flow state's name, such as plan or gather/notes.
  step       TEXT    NOT NULL,
  -- The time of the event that moved the run in.
  entered_at TEXT    NOT NULL,
  -- The time of the event that moved the run on. NULL: the run is here now.
  left_at    TEXT,
  PRIMARY KEY (run_id, id),
  FOREIGN KEY (run_id, id) REFERENCES events (run_id, seq)
) STRICT;
CREATE TABLE loop_rounds (
  -- Each round of a flow loop a run went through, such as a review round or a CI fix round.

  -- The run.
  run_id  TEXT    NOT NULL REFERENCES runs (id),
  -- The loop's name in the flow: plan, gather, fix, ci or round.
  loop    TEXT    NOT NULL,
  -- The seq of the event that opened this round. One event can open a round of several loops.
  id      INTEGER NOT NULL,
  -- The round's number inside this pass through the loop, from 1.
  ordinal INTEGER NOT NULL,
  PRIMARY KEY (run_id, loop, id),
  FOREIGN KEY (run_id, id) REFERENCES events (run_id, seq)
) STRICT;
CREATE TABLE round_problems (
  -- What was still wrong in a loop round. The same problems two rounds in a row mean the run is stuck.

  -- The run.
  run_id        TEXT    NOT NULL REFERENCES runs (id),
  -- The loop of the round.
  loop          TEXT    NOT NULL,
  -- The round: loop_rounds.id.
  loop_round_id INTEGER NOT NULL,
  -- row: a review finding picked to fix. unmet: a requirement judged not met. failing: a red CI check.
  kind          TEXT    NOT NULL
                CONSTRAINT round_problems_kind_enum CHECK (kind IN ('row', 'unmet', 'failing')),
  -- The finding's label, the requirement's text or the check's name.
  name          TEXT    NOT NULL,
  PRIMARY KEY (run_id, loop, loop_round_id, kind, name),
  FOREIGN KEY (run_id, loop, loop_round_id) REFERENCES loop_rounds (run_id, loop, id)
) STRICT;
CREATE TABLE breakdowns (
  -- Each task list a 10x run recorded. A new breakdown starts a fresh set of tasks:
  -- the newest one is current, older ones stay as history.

  -- The run.
  run_id TEXT    NOT NULL REFERENCES runs (id),
  -- The seq of the breakdown.done event.
  id     INTEGER NOT NULL,
  -- The name of the fan-out the breakdown fills. engineers today.
  fan    TEXT    NOT NULL,
  PRIMARY KEY (run_id, id),
  FOREIGN KEY (run_id, id) REFERENCES events (run_id, seq)
) STRICT;
CREATE TABLE epics (
  -- A shared branch that several task pull requests target, joined to the default branch by one final pull request.

  -- The run.
  run_id TEXT NOT NULL REFERENCES runs (id),
  -- The epic's name, unique in the run.
  name   TEXT NOT NULL,
  -- The repository that holds the branch, as owner/name.
  repo   TEXT NOT NULL,
  -- The shared branch, such as epic/rate-limits.
  branch TEXT NOT NULL,
  -- open: tasks still land on the branch. ready_for_review: its final pull request is up. merged: the user merged it.
  status TEXT NOT NULL
         CONSTRAINT epics_status_enum CHECK (status IN ('open', 'ready_for_review', 'merged')),
  -- The final pull request. Set once ready_for_review, kept when merged.
  pr_url TEXT,
  PRIMARY KEY (run_id, name),
  CONSTRAINT epics_pr_url_iff_ready_or_merged CHECK ((pr_url IS NOT NULL) = (status IN ('ready_for_review', 'merged')))
) STRICT;
CREATE TABLE tasks (
  -- One unit of a breakdown: one deliverable, one pull request, at most one agent at a time.
  -- Fields only a brief reads (fuel, qa, heavy, security, shape, plan, flow, worktree)
  -- stay in the breakdown.done or task_added event.

  -- The run.
  run_id        TEXT    NOT NULL REFERENCES runs (id),
  -- The breakdown the task belongs to. A task id is unique inside one breakdown only.
  breakdown_id  INTEGER NOT NULL,
  -- The task's id as the breakdown names it, such as t4.
  id            TEXT    NOT NULL,
  -- One line that says what the task delivers.
  title         TEXT    NOT NULL,
  -- The repository the task works in, as owner/name. Optional: a breakdown may leave it out.
  repo          TEXT,
  -- What the task's pull request targets.
  -- on_default: the default branch. on_epic: an epic's branch. on_task: another task's branch (stacked).
  base_kind     TEXT    NOT NULL
                CONSTRAINT tasks_base_kind_enum CHECK (base_kind IN ('on_default', 'on_epic', 'on_task')),
  -- The epic the task targets. Set only when on_epic.
  base_epic_name TEXT,
  -- The task this one is stacked on, in the same breakdown. Set only when on_task.
  base_task_id  TEXT,
  -- The branch the task's pull request comes from.
  head_branch   TEXT    NOT NULL,
  -- The task's pull request. Optional: none before the first one is recorded.
  pr_url        TEXT,
  -- The latest commit recorded on the pull request. Optional: none before the first task_head event.
  head_sha      TEXT,
  -- planned: no agent yet. running: an agent has it and no pull request state is recorded.
  -- in_ci: the pull request waits on CI. in_review: it waits on the user's review.
  -- round: more work on the same pull request. merged: done. kept: a round's pull request left open on purpose.
  -- parked: set aside, with a reason. delivered: done as the run's rules define it, its pull request left open.
  status        TEXT    NOT NULL
                CONSTRAINT tasks_status_enum CHECK (
                  status IN ('planned', 'running', 'in_ci', 'in_review', 'round', 'merged', 'kept', 'parked', 'delivered')),
  -- Why the task is parked. Set only when parked.
  parked_reason TEXT,
  -- 1 while an agent works on the task, else 0. Its own fact: a task in_ci can have a fixer at work.
  at_work       INTEGER NOT NULL
                CONSTRAINT tasks_at_work_boolean CHECK (at_work IN (0, 1)),
  PRIMARY KEY (run_id, breakdown_id, id),
  FOREIGN KEY (run_id, breakdown_id) REFERENCES breakdowns (run_id, id),
  FOREIGN KEY (run_id, base_epic_name) REFERENCES epics (run_id, name),
  FOREIGN KEY (run_id, breakdown_id, base_task_id) REFERENCES tasks (run_id, breakdown_id, id),
  CONSTRAINT tasks_base_epic_name_iff_on_epic CHECK ((base_epic_name IS NOT NULL) = (base_kind = 'on_epic')),
  CONSTRAINT tasks_base_task_id_iff_on_task CHECK ((base_task_id IS NOT NULL) = (base_kind = 'on_task')),
  CONSTRAINT tasks_base_task_id_not_self CHECK (base_task_id IS NOT id),
  CONSTRAINT tasks_parked_reason_iff_parked CHECK ((parked_reason IS NOT NULL) = (status = 'parked')),
  CONSTRAINT tasks_pr_url_required_by_status CHECK (
    status NOT IN ('in_ci', 'in_review', 'round', 'merged', 'kept', 'delivered') OR pr_url IS NOT NULL),
  CONSTRAINT tasks_at_work_never_planned_or_parked CHECK (at_work = 0 OR status NOT IN ('planned', 'parked'))
) STRICT;
CREATE TABLE task_dependencies (
  -- An ordering edge: a task starts only after another one of its breakdown is merged.

  -- The run.
  run_id        TEXT    NOT NULL REFERENCES runs (id),
  -- The breakdown both tasks belong to.
  breakdown_id  INTEGER NOT NULL,
  -- The task that waits.
  task_id       TEXT    NOT NULL,
  -- The task it waits for.
  after_task_id TEXT    NOT NULL,
  PRIMARY KEY (run_id, breakdown_id, task_id, after_task_id),
  FOREIGN KEY (run_id, breakdown_id, task_id) REFERENCES tasks (run_id, breakdown_id, id),
  FOREIGN KEY (run_id, breakdown_id, after_task_id) REFERENCES tasks (run_id, breakdown_id, id),
  CONSTRAINT task_dependencies_after_task_id_not_self CHECK (after_task_id <> task_id)
) STRICT;
CREATE TABLE child_runs (
  -- One row per child run that a run's fan-out spawned. A task can have several over time:
  -- the first, one per round, a retry. A child started outside a fan-out has no row here:
  -- runs.parent_run_id links it.

  -- The parent run.
  run_id         TEXT    NOT NULL REFERENCES runs (id),
  -- The seq of the spawned event in the parent's log.
  id             INTEGER NOT NULL,
  -- The child run. Its notes dir is runs.notes_dir, its state is its own run_states row.
  child_run_id   TEXT    NOT NULL REFERENCES runs (id),
  -- The breakdown of the child's task. Optional: an untasked child has none.
  breakdown_id   INTEGER,
  -- The task the child works on. Optional: an untasked child has none.
  task_id        TEXT,
  -- The git worktree the child started in: an absolute path. A later move is in the child's own run_states row.
  worktree       TEXT    NOT NULL,
  -- The token of the child's latest hand-back. NULL: it has not handed back yet,
  -- or it stopped to re-plan or out of rounds, or the run triaged its stop.
  handback_token TEXT
                 CONSTRAINT child_runs_handback_token_enum CHECK (
                   handback_token IN ('ready', 'needs_decision', 'await', 'blocked', 'failed')),
  PRIMARY KEY (run_id, id),
  UNIQUE (run_id, child_run_id),
  FOREIGN KEY (run_id, id) REFERENCES events (run_id, seq),
  FOREIGN KEY (run_id, breakdown_id, task_id) REFERENCES tasks (run_id, breakdown_id, id),
  CONSTRAINT child_runs_task_id_iff_breakdown_id CHECK ((task_id IS NULL) = (breakdown_id IS NULL))
) STRICT;
CREATE TABLE task_holds (
  -- A wake held back while a task's agent was at work: a review, a comment or a check at a URL.
  -- The lead acts on it after the agent hands back.

  -- The run.
  run_id       TEXT    NOT NULL REFERENCES runs (id),
  -- The seq of the held event.
  id           INTEGER NOT NULL,
  -- The breakdown of the task.
  breakdown_id INTEGER NOT NULL,
  -- The task the wake is for.
  task_id      TEXT    NOT NULL,
  -- Where the held finding is. Compared as a plain string.
  url          TEXT    NOT NULL,
  -- open: still held. acted: an acted event named the same task and url.
  status       TEXT    NOT NULL
               CONSTRAINT task_holds_status_enum CHECK (status IN ('open', 'acted')),
  PRIMARY KEY (run_id, id),
  FOREIGN KEY (run_id, id) REFERENCES events (run_id, seq),
  FOREIGN KEY (run_id, breakdown_id, task_id) REFERENCES tasks (run_id, breakdown_id, id)
) STRICT;
CREATE TABLE questions (
  -- One row per question a run has to settle: its own, or one a child run handed up.

  -- The run that holds the question.
  run_id             TEXT    NOT NULL REFERENCES runs (id),
  -- The seq of this run's asked event.
  id                 INTEGER NOT NULL,
  -- The run that first asked the question. This run, for its own question.
  origin_run_id      TEXT    NOT NULL,
  -- The seq of the first asked event, in origin_run_id's log.
  -- The question's one identity, printed as <origin_run_id>:<origin_question_id>.
  origin_question_id INTEGER NOT NULL,
  -- What sort of decision it is. It decides who may answer.
  kind               TEXT    NOT NULL
                     CONSTRAINT questions_kind_enum CHECK (
                       kind IN ('fact', 'pick', 'design', 'scope', 'confirm', 'security', 'stuck')),
  -- The question, one line.
  text               TEXT    NOT NULL,
  -- The flow state the run was at when the question was asked.
  step               TEXT    NOT NULL,
  -- Who put the question to this run. self: its lead. subagent: a worker. child_run: a child run.
  asker_kind         TEXT    NOT NULL
                     CONSTRAINT questions_asker_kind_enum CHECK (asker_kind IN ('self', 'subagent', 'child_run')),
  -- The worker's role. Set only when subagent.
  asker_role         TEXT,
  -- The child run that handed the question up. Set only when child_run.
  asker_run_id       TEXT    REFERENCES runs (id),
  -- in_triage: the run must rule or forward. awaiting_answer: forwarded up, no answer yet.
  -- parked: waits for a later answer. ruled: this run ruled. answered: an answer came down.
  -- A question a stop ended keeps the status it last had.
  status             TEXT    NOT NULL
                     CONSTRAINT questions_status_enum CHECK (
                       status IN ('in_triage', 'awaiting_answer', 'parked', 'ruled', 'answered')),
  -- Why the question is parked. Set only when parked.
  parked_reason      TEXT,
  PRIMARY KEY (run_id, id),
  FOREIGN KEY (run_id, id) REFERENCES events (run_id, seq),
  FOREIGN KEY (origin_run_id, origin_question_id) REFERENCES events (run_id, seq),
  CONSTRAINT questions_asker_role_iff_subagent CHECK ((asker_role IS NOT NULL) = (asker_kind = 'subagent')),
  CONSTRAINT questions_asker_run_id_iff_child_run CHECK ((asker_run_id IS NOT NULL) = (asker_kind = 'child_run')),
  CONSTRAINT questions_parked_reason_iff_parked CHECK ((parked_reason IS NOT NULL) = (status = 'parked'))
) STRICT;
CREATE TABLE rulings (
  -- A run's own decision on a question. At most one per question.

  -- The run that ruled.
  run_id          TEXT    NOT NULL REFERENCES runs (id),
  -- The question: questions.id.
  question_id     INTEGER NOT NULL,
  -- What was decided, one line.
  answer          TEXT    NOT NULL,
  -- Why, one line.
  reason          TEXT    NOT NULL,
  -- What the decision costs, one line.
  cost            TEXT    NOT NULL,
  -- What the ruling rests on. none: nothing named. event: an earlier event. obvious: a stated reason.
  basis_kind      TEXT    NOT NULL
                  CONSTRAINT rulings_basis_kind_enum CHECK (basis_kind IN ('none', 'event', 'obvious')),
  -- The run of the event the ruling rests on. Set only when event.
  -- No foreign key: the lead typed the reference, and the command checks it.
  -- NULL with event: a hook's event no line of the run holds.
  basis_event_run_id TEXT,
  -- The seq of that event. Set only when event.
  basis_event_seq INTEGER,
  -- Why the answer is obvious. Set only when obvious.
  basis_reason    TEXT,
  PRIMARY KEY (run_id, question_id),
  FOREIGN KEY (run_id, question_id) REFERENCES questions (run_id, id),
  CONSTRAINT rulings_basis_event_run_id_only_event CHECK (basis_event_run_id IS NULL OR basis_kind = 'event'),
  CONSTRAINT rulings_basis_event_seq_only_event CHECK (basis_event_seq IS NULL OR basis_kind = 'event'),
  CONSTRAINT rulings_basis_reason_iff_obvious CHECK ((basis_reason IS NOT NULL) = (basis_kind = 'obvious'))
) STRICT;
CREATE TABLE answers (
  -- The answer that came down to a forwarded question. At most one per question.

  -- The run that got the answer.
  run_id          TEXT    NOT NULL REFERENCES runs (id),
  -- The question: questions.id.
  question_id     INTEGER NOT NULL,
  -- The answer's text.
  answer          TEXT    NOT NULL,
  -- chose: one of the offered options. other: the answerer's own words.
  reply_kind      TEXT    NOT NULL
                  CONSTRAINT answers_reply_kind_enum CHECK (reply_kind IN ('chose', 'other')),
  -- Who answered. user: the person. parent_run: the run above. caller: the agent that spawned this lead.
  answerer_kind   TEXT    NOT NULL
                  CONSTRAINT answers_answerer_kind_enum CHECK (answerer_kind IN ('user', 'parent_run', 'caller')),
  -- The run that answered. Set only when parent_run.
  answerer_run_id TEXT    REFERENCES runs (id),
  PRIMARY KEY (run_id, question_id),
  FOREIGN KEY (run_id, question_id) REFERENCES questions (run_id, id),
  CONSTRAINT answers_answerer_run_id_iff_parent_run CHECK ((answerer_run_id IS NOT NULL) = (answerer_kind = 'parent_run'))
) STRICT;
CREATE TABLE user_needs (
  -- What the user must still do by hand for a run: an admin console, a secret value, infrastructure.
  -- A need marked done leaves the table; the run's log keeps both events.

  -- The run.
  run_id TEXT    NOT NULL REFERENCES runs (id),
  -- The seq of the user_needed event.
  id     INTEGER NOT NULL,
  -- What the user must do, one line.
  text   TEXT    NOT NULL,
  -- Where to do it: an absolute URI. Optional: a need may name none.
  url    TEXT,
  PRIMARY KEY (run_id, id),
  FOREIGN KEY (run_id, id) REFERENCES events (run_id, seq)
) STRICT;
CREATE TABLE user_need_blocks (
  -- A task an open user need holds up.

  -- The run.
  run_id       TEXT    NOT NULL REFERENCES runs (id),
  -- The need: user_needs.id.
  user_need_id INTEGER NOT NULL,
  -- The breakdown of the task.
  breakdown_id INTEGER NOT NULL,
  -- The task the need holds up.
  task_id      TEXT    NOT NULL,
  PRIMARY KEY (run_id, user_need_id, breakdown_id, task_id),
  FOREIGN KEY (run_id, user_need_id) REFERENCES user_needs (run_id, id),
  FOREIGN KEY (run_id, breakdown_id, task_id) REFERENCES tasks (run_id, breakdown_id, id)
) STRICT;
CREATE TABLE gaps (
  -- Friction an agent hit with a flow, a skill or state itself.

  -- The run that recorded the gap.
  run_id          TEXT    NOT NULL REFERENCES runs (id),
  -- The seq of the gap event.
  id              INTEGER NOT NULL,
  -- Who owns the fix: the newest source the run named. harness: the agent harness: its flow, prose, tools and hooks. code: the project's own code. setup: the project's tooling, CI and environment.
  source          TEXT    NOT NULL
                  CONSTRAINT gaps_source_enum CHECK (source IN ('harness', 'code', 'setup')),
  -- Which part of the harness the gap is in.
  kind            TEXT    NOT NULL
                  CONSTRAINT gaps_kind_enum CHECK (
                    kind IN ('kernel', 'prose', 'tool', 'permission', 'ci', 'process', 'other')),
  -- How much it hurt. blocker: the run could not go on. slowdown: it cost time or tokens. papercut: an annoyance.
  severity        TEXT    NOT NULL
                  CONSTRAINT gaps_severity_enum CHECK (severity IN ('blocker', 'slowdown', 'papercut')),
  -- The step, skill or command the gap is in.
  area            TEXT    NOT NULL,
  -- What happened, in the reporter's words.
  text            TEXT    NOT NULL,
  -- The role that reported it: the lead's, or the worker whose hand-back held a Gap: line.
  reporter_role   TEXT    NOT NULL,
  -- open: nothing done. fix_proposed: a pull request is up. fixed: it merged. wont_fix: closed with a reason.
  status          TEXT    NOT NULL
                  CONSTRAINT gaps_status_enum CHECK (status IN ('open', 'fix_proposed', 'fixed', 'wont_fix')),
  -- The pull request that fixes the gap. Set only when fix_proposed or fixed.
  fix_pr_url      TEXT,
  -- Why the gap will not be fixed. Set only when wont_fix.
  wont_fix_reason TEXT,
  PRIMARY KEY (run_id, id),
  FOREIGN KEY (run_id, id) REFERENCES events (run_id, seq),
  CONSTRAINT gaps_fix_pr_url_iff_fix_proposed_or_fixed CHECK ((fix_pr_url IS NOT NULL) = (status IN ('fix_proposed', 'fixed'))),
  CONSTRAINT gaps_wont_fix_reason_iff_wont_fix CHECK ((wont_fix_reason IS NOT NULL) = (status = 'wont_fix'))
) STRICT;
CREATE TABLE gap_evidence (
  -- What backs a gap, in the order given: an event of any run, or a URL.
  -- A registered file is an event too: its artifact event.

  -- The run of the gap.
  run_id       TEXT    NOT NULL REFERENCES runs (id),
  -- The gap: gaps.id.
  gap_id       INTEGER NOT NULL,
  -- The place of this piece in the gap's evidence list, from 1.
  ordinal      INTEGER NOT NULL,
  -- event: an event in the store. url: a web address.
  kind         TEXT    NOT NULL
               CONSTRAINT gap_evidence_kind_enum CHECK (kind IN ('event', 'url')),
  -- The run of the event. Set only when event.
  -- No foreign key: the reporter typed the reference, and the command checks it.
  event_run_id TEXT,
  -- The seq of the event. Set only when event.
  event_seq    INTEGER,
  -- The web address. Set only when url.
  url          TEXT,
  PRIMARY KEY (run_id, gap_id, ordinal),
  FOREIGN KEY (run_id, gap_id) REFERENCES gaps (run_id, id),
  CONSTRAINT gap_evidence_event_run_id_iff_event CHECK ((event_run_id IS NOT NULL) = (kind = 'event')),
  CONSTRAINT gap_evidence_event_seq_iff_event CHECK ((event_seq IS NOT NULL) = (kind = 'event')),
  CONSTRAINT gap_evidence_url_iff_url CHECK ((url IS NOT NULL) = (kind = 'url'))
) STRICT;
CREATE TABLE notes (
  -- Free text a lead wants a later session to find, filed under a topic.

  -- The run.
  run_id TEXT    NOT NULL REFERENCES runs (id),
  -- The seq of the note event.
  id     INTEGER NOT NULL,
  -- A short label that groups notes, such as live or traps.
  topic  TEXT    NOT NULL,
  -- The note itself.
  text   TEXT    NOT NULL,
  -- How much it matters to a fresh agent, its latest retiered. One written before tiers reads useful.
  tier   TEXT    NOT NULL
         CONSTRAINT notes_tier_enum CHECK (tier IN ('core', 'useful', 'archive')),
  PRIMARY KEY (run_id, id),
  FOREIGN KEY (run_id, id) REFERENCES events (run_id, seq)
) STRICT;
CREATE INDEX notes_run_id_topic_idx ON notes (run_id, topic);
CREATE TABLE artifacts (
  -- Every file and URL a run registered: its map of context.
  -- A file's content is in blobs when a row there has the same sha256.

  -- The run.
  run_id             TEXT    NOT NULL REFERENCES runs (id),
  -- The seq of the artifact event.
  id                 INTEGER NOT NULL,
  -- What the artifact is for: a file's kind, or a URL's.
  kind               TEXT    NOT NULL
                     CONSTRAINT artifacts_kind_enum CHECK (
                       kind IN ('plan', 'requirements', 'task_list', 'intent', 'brief', 'report', 'notes', 'research', 'review', 'pr_body', 'transcript', 'download', 'other', 'ticket', 'issue', 'pr', 'doc')),
  -- file: a path on this machine. url: a web address.
  location_kind      TEXT    NOT NULL
                     CONSTRAINT artifacts_location_kind_enum CHECK (location_kind IN ('file', 'url')),
  -- The file's absolute path at registration. Set only when file.
  path               TEXT,
  -- SHA-256 of the file as read at registration, 64 lowercase hex. Set only when file.
  sha256             TEXT,
  -- The file's size in bytes at registration. Set only when file.
  size_bytes         INTEGER,
  -- The web address. Set only when url.
  url                TEXT,
  -- The span of the agent that made the artifact. prov:wasGeneratedBy. Optional: the lead or the user made it.
  span_id            INTEGER,
  -- The artifact this one was made from. prov:wasDerivedFrom. Optional: most have no source.
  source_artifact_id INTEGER,
  -- How much it matters to a fresh agent, its latest retiered. One written before tiers reads useful.
  tier               TEXT    NOT NULL
                     CONSTRAINT artifacts_tier_enum CHECK (tier IN ('core', 'useful', 'archive')),
  PRIMARY KEY (run_id, id),
  FOREIGN KEY (run_id, id) REFERENCES events (run_id, seq),
  FOREIGN KEY (run_id, span_id) REFERENCES spans (run_id, id),
  FOREIGN KEY (run_id, source_artifact_id) REFERENCES artifacts (run_id, id),
  CONSTRAINT artifacts_path_iff_file CHECK ((path IS NOT NULL) = (location_kind = 'file')),
  CONSTRAINT artifacts_sha256_iff_file CHECK ((sha256 IS NOT NULL) = (location_kind = 'file')),
  CONSTRAINT artifacts_size_bytes_iff_file CHECK ((size_bytes IS NOT NULL) = (location_kind = 'file')),
  CONSTRAINT artifacts_url_iff_url CHECK ((url IS NOT NULL) = (location_kind = 'url')),
  CONSTRAINT artifacts_source_artifact_id_not_self CHECK (source_artifact_id IS NOT id)
) STRICT;
CREATE INDEX artifacts_run_id_path_idx ON artifacts (run_id, path);
CREATE TABLE handovers (
  -- A session's note to the next session of the same run. The session is the event's session_id.

  -- The run.
  run_id  TEXT    NOT NULL REFERENCES runs (id),
  -- The seq of the handover event.
  id      INTEGER NOT NULL,
  -- Why the session hands over. context: its context is full. user: the user asked. crash: written for a session that died.
  reason  TEXT    NOT NULL
          CONSTRAINT handovers_reason_enum CHECK (reason IN ('context', 'user', 'crash')),
  -- Where the work stands, in the session's words.
  summary TEXT    NOT NULL,
  PRIMARY KEY (run_id, id),
  FOREIGN KEY (run_id, id) REFERENCES events (run_id, seq)
) STRICT;
CREATE TABLE handover_next_steps (
  -- What the next session should do first, in order.

  -- The run.
  run_id      TEXT    NOT NULL REFERENCES runs (id),
  -- The handover: handovers.id.
  handover_id INTEGER NOT NULL,
  -- The place of this step in the list, from 1.
  ordinal     INTEGER NOT NULL,
  -- One thing to do, ideally a command.
  next_step   TEXT    NOT NULL,
  PRIMARY KEY (run_id, handover_id, ordinal),
  FOREIGN KEY (run_id, handover_id) REFERENCES handovers (run_id, id)
) STRICT;
CREATE TABLE stopgaps (
  -- A fact an agent recorded when no typed command fit, by key, for the run or one of its tasks.
  -- One row per stopgap in force, at its newest value. An unset one leaves the table;
  -- the run's log keeps every event. Nothing the kernel decides reads a stopgap.

  -- The run.
  run_id       TEXT    NOT NULL REFERENCES runs (id),
  -- The seq of the stopgap_set event that set this value.
  id           INTEGER NOT NULL,
  -- The breakdown of the task the stopgap is for. NULL: the run's own.
  -- No foreign key to tasks: the log may name a task no breakdown holds.
  breakdown_id INTEGER,
  -- The task the stopgap is for. Set only with breakdown_id.
  task_id      TEXT,
  -- The key, as OpenTelemetry names attributes, such as deploy.window.
  key          TEXT    NOT NULL,
  -- The value: I-JSON (RFC 7493) text.
  value        TEXT    NOT NULL
               CONSTRAINT stopgaps_value_json CHECK (json_valid(value)),
  -- Why it was set.
  reason       TEXT    NOT NULL,
  PRIMARY KEY (run_id, id),
  FOREIGN KEY (run_id, id) REFERENCES events (run_id, seq),
  CONSTRAINT stopgaps_task_id_iff_breakdown_id CHECK ((task_id IS NOT NULL) = (breakdown_id IS NOT NULL))
) STRICT;
CREATE UNIQUE INDEX stopgaps_run_id_scope_key_key ON stopgaps (run_id, coalesce(breakdown_id, -1), coalesce(task_id, ''), key);
CREATE TABLE labels (
  -- A label on a note, question or artifact, which a later session selects by.
  -- Join on event_seq to notes.id, questions.id or artifacts.id.

  -- The run.
  run_id    TEXT    NOT NULL REFERENCES runs (id),
  -- The seq of the note, asked or artifact event that carries the label.
  event_seq INTEGER NOT NULL,
  -- The label: 1 to 63 letters, digits, -, _ or ., a letter or digit at each end.
  -- A Kubernetes label value, never empty. Case counts.
  label     TEXT    NOT NULL,
  PRIMARY KEY (run_id, event_seq, label),
  FOREIGN KEY (run_id, event_seq) REFERENCES events (run_id, seq)
) STRICT;
CREATE INDEX labels_run_id_label_idx ON labels (run_id, label);
CREATE TABLE spans (
  -- One row per subagent a run's lead spawned: from its brief to its hand-back.
  -- OpenTelemetry GenAI invoke_agent span. The lead itself has no span.
  -- NULL in an optional column means the harness did not report it, never 0.

  -- The run. One run is one trace.
  run_id                   TEXT    NOT NULL REFERENCES runs (id),
  -- The seq of the span_started event. Not an OpenTelemetry hex span id.
  id                       INTEGER NOT NULL,
  -- The span of the agent that spawned this one. Optional: the lead spawned it.
  parent_span_id           INTEGER,
  -- gen_ai.operation.name. Always invoke_agent.
  operation_name           TEXT    NOT NULL
                           CONSTRAINT spans_operation_name_enum CHECK (operation_name IN ('invoke_agent')),
  -- The subagent's role, such as researcher or fixer. gen_ai.agent.name.
  agent_role               TEXT    NOT NULL,
  -- The step the run was at when it was spawned, inside its scopes, as step_visits.step spells it.
  -- NULL: logged before spans recorded their step.
  step                     TEXT,
  -- The harness that ran the agent, such as claude-code or opencode.
  harness                  TEXT    NOT NULL,
  -- The id the harness gave this agent. Not unique: a continued agent keeps it in a new span.
  -- Always NULL for now: no event carries it.
  harness_agent_id         TEXT,
  -- gen_ai.provider.name, such as anthropic, as the harness names it. NULL: the harness did not tell it.
  -- https://github.com/open-telemetry/semantic-conventions-genai/blob/main/docs/gen-ai/client-invoke-agent.md
  provider_name            TEXT,
  -- gen_ai.request.model: the model asked for.
  request_model            TEXT,
  -- gen_ai.response.model: the model that answered, the last the agent's requests name.
  -- NULL: the harness did not report it.
  response_model           TEXT,
  -- The time of the span_started event.
  started_at               TEXT    NOT NULL,
  -- The time of the span_ended event. NULL: still running, or its end was never seen.
  ended_at                 TEXT,
  -- ok: the agent handed back, whatever its token. A blocked or failed hand-back is ok.
  -- error: it ended with no hand-back, or the harness reported an error. NULL while running.
  status_code              TEXT
                           CONSTRAINT spans_status_code_enum CHECK (status_code IN ('ok', 'error')),
  -- The first word of the agent's hand-back. NULL while running, and when it ended with no hand-back.
  handback_token           TEXT
                           CONSTRAINT spans_handback_token_enum CHECK (
                             handback_token IN ('ready', 'needs_decision', 'await', 'blocked', 'failed')),
  -- error.type: what kind of error ended the span. Set only when status_code is error.
  error_type               TEXT,
  -- gen_ai.usage.input_tokens: all input tokens, cached ones included.
  input_tokens             INTEGER,
  -- gen_ai.usage.output_tokens.
  output_tokens            INTEGER,
  -- gen_ai.usage.cache_read.input_tokens: the part of input_tokens read from a cache.
  cache_read_input_tokens  INTEGER,
  -- gen_ai.usage.cache_write.input_tokens: the part of input_tokens written to a cache.
  cache_write_input_tokens INTEGER,
  -- The most context one of the agent's requests sent, cached tokens included: how full its context got.
  -- Not a GenAI attribute: GenAI counts each request's input_tokens and names no peak.
  context_peak_tokens      INTEGER,
  -- The top of the git worktree the agent worked in, as it was spawned. NULL: in no repository,
  -- or logged before spans recorded it.
  worktree                 TEXT,
  -- vcs.ref.base.revision: the commit that worktree was at as the agent was spawned. Set only with worktree.
  base_revision            TEXT,
  -- vcs.ref.head.revision: the commit it was at as the agent ended; equal to base_revision, it committed
  -- nothing. NULL: running, in no repository, or its end was not the kernel's to read (died with no hand-back).
  head_revision            TEXT,
  -- The brief the agent was given, in full.
  brief                    TEXT    NOT NULL,
  -- The agent's hand-back text, in full. NULL while running, and when it ended with none.
  -- With none, error_type no_handback, it holds the agent's closing message when it left one.
  handback                 TEXT,
  PRIMARY KEY (run_id, id),
  FOREIGN KEY (run_id, id) REFERENCES events (run_id, seq),
  FOREIGN KEY (run_id, parent_span_id) REFERENCES spans (run_id, id),
  CONSTRAINT spans_parent_span_id_not_self CHECK (parent_span_id IS NOT id),
  CONSTRAINT spans_status_code_iff_ended CHECK ((status_code IS NOT NULL) = (ended_at IS NOT NULL)),
  CONSTRAINT spans_error_type_iff_error CHECK ((error_type IS NOT NULL) = (status_code IS 'error')),
  CONSTRAINT spans_handback_token_only_when_ended CHECK (handback_token IS NULL OR ended_at IS NOT NULL),
  CONSTRAINT spans_handback_only_when_ended CHECK (handback IS NULL OR ended_at IS NOT NULL),
  CONSTRAINT spans_worktree_iff_base CHECK ((worktree IS NULL) = (base_revision IS NULL)),
  CONSTRAINT spans_head_only_when_ended CHECK (head_revision IS NULL OR ended_at IS NOT NULL),
  CONSTRAINT spans_head_only_with_base CHECK (head_revision IS NULL OR base_revision IS NOT NULL)
) STRICT;
CREATE TABLE feedback (
  -- What the user said of a run's work, and where the run stood when they said it.
  -- The time and commit are the event's: events.time and events.head_sha.

  -- The run.
  run_id      TEXT    NOT NULL REFERENCES runs (id),
  -- The seq of the feedback event.
  id          INTEGER NOT NULL,
  -- How the user feels about the work.
  sentiment   TEXT    NOT NULL
              CONSTRAINT feedback_sentiment_enum CHECK (sentiment IN ('negative', 'neutral', 'positive')),
  -- The user's words.
  text        TEXT    NOT NULL,
  -- The flow state the run was at, such as review or gather/researchers.
  step        TEXT    NOT NULL,
  -- The run's own pull request then. Optional: none before the draft.
  pr_url      TEXT,
  -- The branch the run's pull request came from then. Optional: none before the draft.
  head_branch TEXT,
  PRIMARY KEY (run_id, id),
  FOREIGN KEY (run_id, id) REFERENCES events (run_id, seq)
) STRICT;
CREATE TABLE files_reviewed (
  -- A file a reviewer read in a shard of a run's review: what the review covered.

  -- The run.
  run_id   TEXT NOT NULL REFERENCES runs (id),
  -- The reviewer: a lane, such as blockers, or a group of requirements, such as G1.
  reviewer TEXT NOT NULL,
  -- The shard it read the file in: a shard id, or 'whole diff' when the lead planned none.
  shard    TEXT NOT NULL,
  -- The file, by its path in the repository.
  path     TEXT NOT NULL,
  -- What the reviewer looks for, as the posted review counts it.
  aspect   TEXT NOT NULL,
  PRIMARY KEY (run_id, reviewer, shard, path)
) STRICT;
CREATE TABLE findings (
  -- A finding a reviewer raised in a run's review, and the lead's latest call on it.

  -- The run.
  run_id          TEXT    NOT NULL REFERENCES runs (id),
  -- The finding: <round>.<reviewer>.<n>, such as 2.blockers.1.
  finding_id      TEXT    NOT NULL,
  -- The reviewer that raised it: a lane, or a group of requirements.
  reviewer        TEXT    NOT NULL,
  -- The shard it was raised in this round: a shard id, or 'whole diff' when the lead planned none.
  -- Set only when no earlier round posted it.
  shard           TEXT,
  -- The latest earlier round that posted it on the PR, from 1. Set only when no shard is.
  posted          INTEGER
                  CONSTRAINT findings_posted_positive CHECK (posted > 0),
  -- The span of the reviewer's worker that raised it this round, as spans.id names it.
  -- Optional: none for one the lead raised from a concern, or an earlier round posted.
  span_id         INTEGER,
  -- The file it sits in.
  path            TEXT    NOT NULL,
  -- The line on the diff's new side, from 1. Optional: none for a finding on the whole file.
  line            INTEGER
                  CONSTRAINT findings_line_positive CHECK (line > 0),
  -- How bad the reviewer said it is.
  severity        TEXT    NOT NULL
                  CONSTRAINT findings_severity_enum CHECK (severity IN ('nit', 'minor', 'major', 'blocker')),
  -- The lead's latest call: kept or dropped. Optional: none while untriaged.
  decision        TEXT
                  CONSTRAINT findings_decision_enum CHECK (decision IN ('kept', 'dropped')),
  -- How bad the lead says it is. Set only when kept.
  triage_severity TEXT
                  CONSTRAINT findings_triage_severity_enum CHECK (triage_severity IN ('nit', 'minor', 'major', 'blocker')),
  -- The kind of problem the lead says it is. Set only when kept.
  category        TEXT
                  CONSTRAINT findings_category_enum CHECK (category IN ('bug', 'security', 'data_integrity', 'requirement', 'performance', 'design', 'rule', 'tests', 'other')),
  -- Why the lead dropped it. Set only when dropped.
  drop_reason     TEXT
                  CONSTRAINT findings_drop_reason_enum CHECK (drop_reason IN ('duplicate', 'false_positive', 'outside_diff', 'disputed', 'fixed', 'refuted')),
  -- What is wrong, in a line.
  title           TEXT    NOT NULL,
  PRIMARY KEY (run_id, finding_id),
  FOREIGN KEY (run_id, span_id) REFERENCES spans (run_id, id),
  CONSTRAINT findings_shard_xor_posted CHECK ((shard IS NULL) = (posted IS NOT NULL)),
  CONSTRAINT findings_span_only_shard CHECK (span_id IS NULL OR shard IS NOT NULL),
  CONSTRAINT findings_triage_severity_iff_kept CHECK ((triage_severity IS NOT NULL) = (decision IS 'kept')),
  CONSTRAINT findings_category_iff_kept CHECK ((category IS NOT NULL) = (decision IS 'kept')),
  CONSTRAINT findings_drop_reason_iff_dropped CHECK ((drop_reason IS NOT NULL) = (decision IS 'dropped'))
) STRICT;
CREATE VIEW v_sessions AS
-- One row per harness session of a run, from the event envelope. Events with no session are left out.
SELECT
  run_id,                               -- the run
  session_id,                           -- the harness session
  min(time) AS started_at,              -- the time of the session's first event in this run
  max(time) AS last_event_at,           -- the time of its last event in this run
  count(*) AS event_count,              -- how many events it wrote
  sum(type = 'handover') AS handover_count,  -- how many handovers it wrote
  max(CASE WHEN type = 'session_started' THEN data ->> '$.harness' END) AS harness,
                                        -- the harness, from session_started. NULL: no such event
  max(CASE WHEN type = 'session_started' THEN data ->> '$.transcript_path' END) AS transcript_path,
                                        -- the session's transcript file, from session_started
  max(CASE WHEN type = 'session_started' THEN data ->> '$.request_model' END) AS request_model,
                                        -- gen_ai.request.model: the model the lead asked for, from session_started.
                                        -- The lead has no span: this is where its model shows
  max(CASE WHEN type = 'session_started' THEN data ->> '$.provider_name' END) AS provider_name
                                        -- gen_ai.provider.name of that model, from session_started
FROM events
WHERE session_id IS NOT NULL
GROUP BY run_id, session_id;
CREATE VIEW v_signals AS
-- Friction that the log shows by itself: one row per refusal, stop, override, void,
-- extension and stuck question. Voided lines are included.
SELECT
  run_id,                               -- the run
  seq,                                  -- the event's seq
  time,                                 -- the event's time
  session_id,                           -- the session that wrote it, if any
  CASE type WHEN 'asked' THEN 'stuck' ELSE type END AS signal,
                                        -- refused, stop, overridden, voided, extend or stuck
  CASE type
    WHEN 'refused' THEN data ->> '$.code'
    WHEN 'stop' THEN data ->> '$.reason'
    WHEN 'overridden' THEN data ->> '$.to'
  END AS code,                          -- the refusal code, the stop reason or the state an override went to
  coalesce(data ->> '$.message', data ->> '$.detail', data ->> '$.reason', data ->> '$.question') AS detail
                                        -- the words that came with it
FROM events
WHERE type IN ('refused', 'stop', 'overridden', 'voided', 'extend')
   OR (type = 'asked' AND data ->> '$.question_kind' = 'stuck');
CREATE VIEW v_steps AS
-- Each step visit with its length and the agent time inside it.
SELECT
  step_visits.run_id,                   -- the run
  step_visits.id AS step_visit_id,      -- the visit
  step_visits.step,                     -- the flow state
  step_visits.entered_at,               -- when the run moved in
  step_visits.left_at,                  -- when it moved on. NULL: the run is here now
  unixepoch(step_visits.left_at, 'subsec') - unixepoch(step_visits.entered_at, 'subsec') AS duration_seconds,
                                        -- the visit's length. NULL while open
  CASE WHEN step_visits.left_at IS NOT NULL THEN coalesce((
    SELECT sum(
      unixepoch(min(coalesce(spans.ended_at, step_visits.left_at), step_visits.left_at), 'subsec')
      - unixepoch(max(spans.started_at, step_visits.entered_at), 'subsec'))
    FROM spans
    WHERE spans.run_id = step_visits.run_id
      AND spans.started_at < step_visits.left_at
      AND coalesce(spans.ended_at, step_visits.left_at) > step_visits.entered_at
  ), 0) END AS agent_seconds            -- span time inside the visit, summed over parallel agents:
                                        -- it can pass duration_seconds. NULL while open
FROM step_visits;
CREATE VIEW v_spans AS
-- Each subagent span with the conversation it belongs to. The columns of spans, then:
SELECT
  spans.*,
  spans.head_revision = spans.base_revision AS no_op,
                                        -- 1: the agent ended at the commit it started at, so committed nothing.
                                        -- NULL: no head_revision
  events.session_id AS conversation_id  -- gen_ai.conversation.id: the run's root harness session.
                                        -- NULL: the line that started it named no session
FROM spans
JOIN events ON events.run_id = spans.run_id AND events.seq = spans.id;
CREATE VIEW v_coverage AS
-- What a run's review covered: one row per file a reviewer read in a shard.
SELECT
  run_id,                               -- the run
  path,                                 -- the file read
  aspect,                               -- what the reviewer looks for, as the posted review counts it
  reviewer,                             -- the reviewer: a lane such as blockers, or a group such as G1
  shard                                 -- the shard it read the file in: a shard id, or 'whole diff'
FROM files_reviewed;
CREATE VIEW v_findings AS
-- The findings of a run's review, each with the lead's latest call on it.
SELECT
  run_id,                               -- the run
  finding_id,                           -- <round>.<reviewer>.<n>, such as 2.blockers.1
  reviewer,                             -- the reviewer that raised it
  shard,                                -- the shard it was raised in this round: a shard id, or 'whole diff'
  posted,                               -- the latest earlier round that posted it. NULL: raised this round
  span_id,                              -- the span of the reviewer's worker that raised it, as v_spans.id.
                                        -- NULL: the lead raised it from a concern, or an earlier round posted it
  path,                                 -- the file it sits in
  line,                                 -- the line on the diff's new side. NULL: the whole file
  severity,                             -- how bad the reviewer said it is
  decision,                             -- kept or dropped. NULL: untriaged
  triage_severity,                      -- how bad the lead says it is. Set only when kept
  category,                             -- the kind of problem the lead says it is. Set only when kept
  drop_reason,                          -- why the lead dropped it. Set only when dropped
  title                                 -- what is wrong, in a line
FROM findings;
CREATE VIEW v_reviews AS
-- One row per review run: what it reviews, and the size of the diff its gather read.
SELECT
  started.run_id,                       -- the run
  started.data ->> '$.review_pr' AS review_pr,
                                        -- the PR's URL. NULL: a review of a diff with no PR
  substr(started.data ->> '$.review_pr', instr(started.data ->> '$.review_pr', '/pull/') + 6) AS change_id,
                                        -- vcs.change.id: the PR's number. NULL: no PR
  started.data ->> '$.review_base' AS review_base,
                                        -- the base a diff with no PR runs from. NULL: a PR's review
  diff.data ->> '$.lines_added' AS lines_added,
                                        -- lines the diff adds, from its base to its head, lockfiles and binaries
                                        -- not counted. NULL: no gather yet, or git could not count them
  diff.data ->> '$.lines_removed' AS lines_removed
                                        -- lines it removes, counted alike
FROM events AS started
LEFT JOIN events AS diff ON diff.run_id = started.run_id AND diff.seq = (
  SELECT max(seq) FROM events
  WHERE run_id = started.run_id AND type = 'gathered'
    AND data ->> '$.source' = 'diff_index' AND data ->> '$.origin' = 'gathered'
)
WHERE started.type = 'started'
  AND (started.data ->> '$.review_pr' IS NOT NULL OR started.data ->> '$.review_base' IS NOT NULL);
CREATE VIEW v_slice_merges AS
-- One row per slice merged into the PR branch, and what its workers changed.
SELECT
  run_id,                               -- the run
  seq,                                  -- the slice_merged event's seq
  time,                                 -- when the lead recorded the merge
  data ->> '$.slice' AS slice,          -- the slice's id
  data ->> '$.head_sha' AS head_sha,    -- the PR branch's commit after the merge
  data ->> '$.files' AS files,          -- files changed from the slice's first worker's base_revision to its
                                        -- last one's head_revision. NULL: no worker's commits were recorded
  data ->> '$.lines_added' AS lines_added,
                                        -- lines added in that range, lockfiles and binaries not counted
  data ->> '$.lines_removed' AS lines_removed
                                        -- lines removed, counted alike
FROM events
WHERE type = 'slice_merged';
