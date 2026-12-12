{- | The views over the projections and the log (#552 Appendix A): the read
API an agent queries with @state sql@. Each is its @CREATE VIEW@ statement
exactly as SQLite stores it in @sqlite_schema.sql@, comments kept and no
@;@, so the open that checks the projections' DDL checks the views too, and
a changed view is made anew by the same rebuild. View text is DDL: it lives
beside the tables' DDL in "Data.Projection", and the store only runs it.
-}
module Data.Projection.Views (views) where

import Data.Text (Text)
import Data.Text qualified as Text

-- | Every view, each after the views and tables it reads.
views :: [Text]
views = [sessions, signals, steps, spans, coverage, findings, reviews, sliceMerges]

statement :: [Text] -> Text
statement = Text.intercalate "\n"

coverage :: Text
coverage =
    statement
        [ "CREATE VIEW v_coverage AS"
        , "-- What a run's review covered: one row per file a reviewer read in a shard."
        , "SELECT"
        , "  run_id,                               -- the run"
        , "  path,                                 -- the file read"
        , "  aspect,                               -- what the reviewer looks for, as the posted review counts it"
        , "  reviewer,                             -- the reviewer: a lane such as blockers, or a group such as G1"
        , "  shard                                 -- the shard it read the file in: a shard id, or 'whole diff'"
        , "FROM files_reviewed"
        ]

findings :: Text
findings =
    statement
        [ "CREATE VIEW v_findings AS"
        , "-- The findings of a run's review, each with the lead's latest call on it."
        , "SELECT"
        , "  run_id,                               -- the run"
        , "  finding_id,                           -- <round>.<reviewer>.<n>, such as 2.blockers.1"
        , "  reviewer,                             -- the reviewer that raised it"
        , "  shard,                                -- the shard it was raised in this round: a shard id, or 'whole diff'"
        , "  posted,                               -- the latest earlier round that posted it. NULL: raised this round"
        , "  span_id,                              -- the span of the reviewer's worker that raised it, as v_spans.id."
        , "                                        -- NULL: the lead raised it from a concern, or an earlier round posted it"
        , "  path,                                 -- the file it sits in"
        , "  line,                                 -- the line on the diff's new side. NULL: the whole file"
        , "  severity,                             -- how bad the reviewer said it is"
        , "  decision,                             -- kept or dropped. NULL: untriaged"
        , "  triage_severity,                      -- how bad the lead says it is. Set only when kept"
        , "  category,                             -- the kind of problem the lead says it is. Set only when kept"
        , "  drop_reason,                          -- why the lead dropped it. Set only when dropped"
        , "  title                                 -- what is wrong, in a line"
        , "FROM findings"
        ]

{- | vcs.change.id is derived from the stored PR URL, never stored again: a
review's PR URL is @https://github.com/<owner>/<repo>/pull/<n>@ by its codec.
-}
reviews :: Text
reviews =
    statement
        [ "CREATE VIEW v_reviews AS"
        , "-- One row per review run: what it reviews, and the size of the diff its gather read."
        , "SELECT"
        , "  started.run_id,                       -- the run"
        , "  started.data ->> '$.review_pr' AS review_pr,"
        , "                                        -- the PR's URL. NULL: a review of a diff with no PR"
        , "  substr(started.data ->> '$.review_pr', instr(started.data ->> '$.review_pr', '/pull/') + 6) AS change_id,"
        , "                                        -- vcs.change.id: the PR's number. NULL: no PR"
        , "  started.data ->> '$.review_base' AS review_base,"
        , "                                        -- the base a diff with no PR runs from. NULL: a PR's review"
        , "  diff.data ->> '$.lines_added' AS lines_added,"
        , "                                        -- lines the diff adds, from its base to its head, lockfiles and binaries"
        , "                                        -- not counted. NULL: no gather yet, or git could not count them"
        , "  diff.data ->> '$.lines_removed' AS lines_removed"
        , "                                        -- lines it removes, counted alike"
        , "FROM events AS started"
        , "LEFT JOIN events AS diff ON diff.run_id = started.run_id AND diff.seq = ("
        , "  SELECT max(seq) FROM events"
        , "  WHERE run_id = started.run_id AND type = 'gathered'"
        , "    AND data ->> '$.source' = 'diff_index' AND data ->> '$.origin' = 'gathered'"
        , ")"
        , "WHERE started.type = 'started'"
        , "  AND (started.data ->> '$.review_pr' IS NOT NULL OR started.data ->> '$.review_base' IS NOT NULL)"
        ]

sessions :: Text
sessions =
    statement
        [ "CREATE VIEW v_sessions AS"
        , "-- One row per harness session of a run, from the event envelope. Events with no session are left out."
        , "SELECT"
        , "  run_id,                               -- the run"
        , "  session_id,                           -- the harness session"
        , "  min(time) AS started_at,              -- the time of the session's first event in this run"
        , "  max(time) AS last_event_at,           -- the time of its last event in this run"
        , "  count(*) AS event_count,              -- how many events it wrote"
        , "  sum(type = 'handover') AS handover_count,  -- how many handovers it wrote"
        , "  max(CASE WHEN type = 'session_started' THEN data ->> '$.harness' END) AS harness,"
        , "                                        -- the harness, from session_started. NULL: no such event"
        , "  max(CASE WHEN type = 'session_started' THEN data ->> '$.transcript_path' END) AS transcript_path,"
        , "                                        -- the session's transcript file, from session_started"
        , "  max(CASE WHEN type = 'session_started' THEN data ->> '$.request_model' END) AS request_model,"
        , "                                        -- gen_ai.request.model: the model the lead asked for, from session_started."
        , "                                        -- The lead has no span: this is where its model shows"
        , "  max(CASE WHEN type = 'session_started' THEN data ->> '$.provider_name' END) AS provider_name"
        , "                                        -- gen_ai.provider.name of that model, from session_started"
        , "FROM events"
        , "WHERE session_id IS NOT NULL"
        , "GROUP BY run_id, session_id"
        ]

signals :: Text
signals =
    statement
        [ "CREATE VIEW v_signals AS"
        , "-- Friction that the log shows by itself: one row per refusal, stop, override, void,"
        , "-- extension and stuck question. Voided lines are included."
        , "SELECT"
        , "  run_id,                               -- the run"
        , "  seq,                                  -- the event's seq"
        , "  time,                                 -- the event's time"
        , "  session_id,                           -- the session that wrote it, if any"
        , "  CASE type WHEN 'asked' THEN 'stuck' ELSE type END AS signal,"
        , "                                        -- refused, stop, overridden, voided, extend or stuck"
        , "  CASE type"
        , "    WHEN 'refused' THEN data ->> '$.code'"
        , "    WHEN 'stop' THEN data ->> '$.reason'"
        , "    WHEN 'overridden' THEN data ->> '$.to'"
        , "  END AS code,                          -- the refusal code, the stop reason or the state an override went to"
        , "  coalesce(data ->> '$.message', data ->> '$.detail', data ->> '$.reason', data ->> '$.question') AS detail"
        , "                                        -- the words that came with it"
        , "FROM events"
        , "WHERE type IN ('refused', 'stop', 'overridden', 'voided', 'extend')"
        , "   OR (type = 'asked' AND data ->> '$.question_kind' = 'stuck')"
        ]

{- | gen_ai.conversation.id is read from the log, not stored on the span:
the hook's session stamps the span_started line, and the run is one
conversation, so it is the lead's root session for every span, a span the
spawner started included.
-}
spans :: Text
spans =
    statement
        [ "CREATE VIEW v_spans AS"
        , "-- Each subagent span with the conversation it belongs to. The columns of spans, then:"
        , "SELECT"
        , "  spans.*,"
        , "  spans.head_revision = spans.base_revision AS no_op,"
        , "                                        -- 1: the agent ended at the commit it started at, so committed nothing."
        , "                                        -- NULL: no head_revision"
        , "  events.session_id AS conversation_id  -- gen_ai.conversation.id: the run's root harness session."
        , "                                        -- NULL: the line that started it named no session"
        , "FROM spans"
        , "JOIN events ON events.run_id = spans.run_id AND events.seq = spans.id"
        ]

steps :: Text
steps =
    statement
        [ "CREATE VIEW v_steps AS"
        , "-- Each step visit with its length and the agent time inside it."
        , "SELECT"
        , "  step_visits.run_id,                   -- the run"
        , "  step_visits.id AS step_visit_id,      -- the visit"
        , "  step_visits.step,                     -- the flow state"
        , "  step_visits.entered_at,               -- when the run moved in"
        , "  step_visits.left_at,                  -- when it moved on. NULL: the run is here now"
        , "  unixepoch(step_visits.left_at, 'subsec') - unixepoch(step_visits.entered_at, 'subsec') AS duration_seconds,"
        , "                                        -- the visit's length. NULL while open"
        , "  CASE WHEN step_visits.left_at IS NOT NULL THEN coalesce(("
        , "    SELECT sum("
        , "      unixepoch(min(coalesce(spans.ended_at, step_visits.left_at), step_visits.left_at), 'subsec')"
        , "      - unixepoch(max(spans.started_at, step_visits.entered_at), 'subsec'))"
        , "    FROM spans"
        , "    WHERE spans.run_id = step_visits.run_id"
        , "      AND spans.started_at < step_visits.left_at"
        , "      AND coalesce(spans.ended_at, step_visits.left_at) > step_visits.entered_at"
        , "  ), 0) END AS agent_seconds            -- span time inside the visit, summed over parallel agents:"
        , "                                        -- it can pass duration_seconds. NULL while open"
        , "FROM step_visits"
        ]

{- | A slice's size is the slice_merged line's, read from its workers'
commits as the lead recorded the merge ('State.Run.Event.SliceMerged').
-}
sliceMerges :: Text
sliceMerges =
    statement
        [ "CREATE VIEW v_slice_merges AS"
        , "-- One row per slice merged into the PR branch, and what its workers changed."
        , "SELECT"
        , "  run_id,                               -- the run"
        , "  seq,                                  -- the slice_merged event's seq"
        , "  time,                                 -- when the lead recorded the merge"
        , "  data ->> '$.slice' AS slice,          -- the slice's id"
        , "  data ->> '$.head_sha' AS head_sha,    -- the PR branch's commit after the merge"
        , "  data ->> '$.files' AS files,          -- files changed from the slice's first worker's base_revision to its"
        , "                                        -- last one's head_revision. NULL: no worker's commits were recorded"
        , "  data ->> '$.lines_added' AS lines_added,"
        , "                                        -- lines added in that range, lockfiles and binaries not counted"
        , "  data ->> '$.lines_removed' AS lines_removed"
        , "                                        -- lines removed, counted alike"
        , "FROM events"
        , "WHERE type = 'slice_merged'"
        ]
