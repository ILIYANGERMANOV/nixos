{- | The review projection: the files each reviewer read in each shard of
a run's review (@files_reviewed@), and the findings raised with the lead's
latest call on each (@findings@). Every row is the last state's of the
trace, built from its sets and maps: a file read twice or a finding raised
again is one row, so no append or rebuild meets a key it wrote already.
-}
module Data.Projection.Review (
    projection,
    rows,
    fileReviewedInsert,
    findingInsert,
) where

import Data.List.NonEmpty (NonEmpty (..))
import Data.List.NonEmpty qualified as NonEmpty
import Data.Map.Strict qualified as Map
import Data.Projection (
    Insert,
    Projection (..),
    Table,
    Value (..),
    enumLiteral,
    insertInto,
    integer,
    nullable,
    spellings,
    strictTable,
 )
import Data.Projection.Column (runIdValue)
import Data.Set qualified as Set
import State.Review.Finding (
    Decision (..),
    DecisionCase (..),
    Finding (..),
    Location (..),
    categoryCase,
    categoryCaseText,
    decisionCase,
    decisionCaseText,
    dropReasonCase,
    dropReasonCaseText,
    findingIdText,
    lane,
    lineNumber,
    linesStart,
    pathText,
    roundNumber,
    severityName,
 )
import State.Review.Finding qualified as Review
import State.Review.Log (
    Logged (..),
    Place (..),
    ReviewLog (..),
    ShardRef,
    Triage (..),
    shardRefText,
 )
import State.Review.Reviewer (ReviewerId, aspectText, reviewerIdText)
import State.Review.Slot (Slot (..))
import State.Run.Event (Envelope, RunId)
import State.Run.Fold (RunState (..))
import State.Run.Id (SpanId (..))
import State.Step.Artifact (nonBlankText)

projection :: Projection
projection =
    Projection
        { name = "review"
        , version = 3
        , tables = filesReviewed :| [findings]
        }

-- | The run's rows in every table of this projection, from its trace.
rows :: NonEmpty (Envelope, RunState) -> [Insert]
rows trace =
    [ fileReviewedInsert final.run reviewer shard path
    | (Slot reviewer shard, paths) <- Map.toList review.coverage
    , path <- Set.toList paths
    ]
        <> map (findingInsert final.run) (Map.elems review.found)
  where
    final = snd (NonEmpty.last trace)
    review = final.review

fileReviewedInsert :: RunId -> ReviewerId -> ShardRef -> Review.Path -> Insert
fileReviewedInsert run reviewer shard path =
    insertInto
        "files_reviewed"
        ( ("run_id", runIdValue run)
            :| [ ("reviewer", SqlText (reviewerIdText reviewer))
               , ("shard", SqlText (shardRefText shard))
               , ("path", SqlText (pathText path))
               , ("aspect", SqlText (aspectText reviewer))
               ]
        )

findingInsert :: RunId -> Logged -> Insert
findingInsert run logged =
    insertInto
        "findings"
        ( ("run_id", runIdValue run)
            :| [ ("finding_id", SqlText (findingIdText finding.id))
               , ("reviewer", SqlText (reviewerIdText (lane finding)))
               , ("shard", nullable (SqlText . shardRefText) shard)
               , ("posted", nullable (integer . roundNumber) posted)
               , ("span_id", nullable (integer . (.spanSeq)) span')
               , ("path", SqlText (pathText path))
               , ("line", nullable (integer . lineNumber) line)
               , ("severity", SqlText (severityName finding.severity))
               , ("decision", nullable (SqlText . decisionCaseText . decisionCase) decision)
               , ("triage_severity", nullable (SqlText . severityName . fst) kept)
               , ("category", nullable (SqlText . categoryCaseText . categoryCase . snd) kept)
               ,
                   ( "drop_reason"
                   , nullable (SqlText . dropReasonCaseText . dropReasonCase) dropped
                   )
               , ("title", SqlText (nonBlankText finding.title))
               ]
        )
  where
    finding = logged.finding
    (shard, posted, span') = case logged.place of
        RaisedHere ref raiser -> (Just ref, Nothing, raiser)
        PostedEarlier round' -> (Nothing, Just round', Nothing)
    (path, line) = case finding.location of
        InFile p -> (p, Nothing)
        -- The start line alone: a derived store, and nothing reads a range's end from it.
        AtLines p ls -> (p, Just (linesStart ls))
    (decision, kept, dropped) = case logged.triage of
        Untriaged -> (Nothing, Nothing, Nothing)
        Triaged d@(Kept severity category) -> (Just d, Just (severity, category), Nothing)
        Triaged d@(Dropped reason) -> (Just d, Nothing, Just reason)

filesReviewed :: Table
filesReviewed =
    strictTable
        "files_reviewed"
        [ "  -- A file a reviewer read in a shard of a run's review: what the review covered."
        , ""
        , "  -- The run."
        , "  run_id   TEXT NOT NULL REFERENCES runs (id),"
        , "  -- The reviewer: a lane, such as blockers, or a group of requirements, such as G1."
        , "  reviewer TEXT NOT NULL,"
        , "  -- The shard it read the file in: a shard id, or 'whole diff' when the lead planned none."
        , "  shard    TEXT NOT NULL,"
        , "  -- The file, by its path in the repository."
        , "  path     TEXT NOT NULL,"
        , "  -- What the reviewer looks for, as the posted review counts it."
        , "  aspect   TEXT NOT NULL,"
        , "  PRIMARY KEY (run_id, reviewer, shard, path)"
        ]

findings :: Table
findings =
    strictTable
        "findings"
        [ "  -- A finding a reviewer raised in a run's review, and the lead's latest call on it."
        , ""
        , "  -- The run."
        , "  run_id          TEXT    NOT NULL REFERENCES runs (id),"
        , "  -- The finding: <round>.<reviewer>.<n>, such as 2.blockers.1."
        , "  finding_id      TEXT    NOT NULL,"
        , "  -- The reviewer that raised it: a lane, or a group of requirements."
        , "  reviewer        TEXT    NOT NULL,"
        , "  -- The shard it was raised in this round: a shard id, or 'whole diff' when the lead planned none."
        , "  -- Set only when no earlier round posted it."
        , "  shard           TEXT,"
        , "  -- The latest earlier round that posted it on the PR, from 1. Set only when no shard is."
        , "  posted          INTEGER"
        , "                  CONSTRAINT findings_posted_positive CHECK (posted > 0),"
        , "  -- The span of the reviewer's worker that raised it this round, as spans.id names it."
        , "  -- Optional: none for one the lead raised from a concern, or an earlier round posted."
        , "  span_id         INTEGER,"
        , "  -- The file it sits in."
        , "  path            TEXT    NOT NULL,"
        , "  -- The line on the diff's new side, from 1. Optional: none for a finding on the whole file."
        , "  line            INTEGER"
        , "                  CONSTRAINT findings_line_positive CHECK (line > 0),"
        , "  -- How bad the reviewer said it is."
        , "  severity        TEXT    NOT NULL"
        , "                  CONSTRAINT findings_severity_enum CHECK (severity IN "
            <> spellings severityName
            <> "),"
        , "  -- The lead's latest call: kept or dropped. Optional: none while untriaged."
        , "  decision        TEXT"
        , "                  CONSTRAINT findings_decision_enum CHECK (decision IN "
            <> spellings decisionCaseText
            <> "),"
        , "  -- How bad the lead says it is. Set only when kept."
        , "  triage_severity TEXT"
        , "                  CONSTRAINT findings_triage_severity_enum CHECK (triage_severity IN "
            <> spellings severityName
            <> "),"
        , "  -- The kind of problem the lead says it is. Set only when kept."
        , "  category        TEXT"
        , "                  CONSTRAINT findings_category_enum CHECK (category IN "
            <> spellings categoryCaseText
            <> "),"
        , "  -- Why the lead dropped it. Set only when dropped."
        , "  drop_reason     TEXT"
        , "                  CONSTRAINT findings_drop_reason_enum CHECK (drop_reason IN "
            <> spellings dropReasonCaseText
            <> "),"
        , "  -- What is wrong, in a line."
        , "  title           TEXT    NOT NULL,"
        , "  PRIMARY KEY (run_id, finding_id),"
        , "  FOREIGN KEY (run_id, span_id) REFERENCES spans (run_id, id),"
        , "  CONSTRAINT findings_shard_xor_posted CHECK ((shard IS NULL) = (posted IS NOT NULL)),"
        , "  CONSTRAINT findings_span_only_shard CHECK (span_id IS NULL OR shard IS NOT NULL),"
        , "  CONSTRAINT findings_triage_severity_iff_kept CHECK ((triage_severity IS NOT NULL) = (decision IS "
            <> enumLiteral (decisionCaseText KeptCase)
            <> ")),"
        , "  CONSTRAINT findings_category_iff_kept CHECK ((category IS NOT NULL) = (decision IS "
            <> enumLiteral (decisionCaseText KeptCase)
            <> ")),"
        , "  CONSTRAINT findings_drop_reason_iff_dropped CHECK ((drop_reason IS NOT NULL) = (decision IS "
            <> enumLiteral (decisionCaseText DroppedCase)
            <> "))"
        ]
