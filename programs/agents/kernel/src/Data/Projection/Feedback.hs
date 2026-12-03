{- | The feedback projection: each @feedback@ line of a run (@feedback@),
its sentiment and words, and where the run stood at that line, from the
run's state there. The line's time and commit are the event's own, the
run's flow is the run's, and its task is its spawn's: a report joins them.
-}
module Data.Projection.Feedback (
    projection,
    rows,
    FeedbackRow (..),
    feedbackInsert,
) where

import Data.Foldable (toList)
import Data.List.NonEmpty (NonEmpty (..))
import Data.Projection (
    Insert,
    Projection (..),
    Table,
    Value (..),
    insertInto,
    integer,
    nullable,
    spellings,
    strictTable,
 )
import Data.Projection.Column (runIdValue)
import Data.Text (Text)
import Numeric.Natural (Natural)
import State.Category.Step (stateNameText)
import State.Run.Codec (branchText, urlText)
import State.Run.Event (DraftPr (..), Envelope (..), Event (..), RunId)
import State.Run.Feedback (Sentiment, sentimentText)
import State.Run.Fold (RunState (..), nodeName, recordedPr)
import State.Step.Artifact (nonBlankText)

projection :: Projection
projection =
    Projection
        { name = "feedback"
        , version = 1
        , tables = feedback :| []
        }

-- | The run's rows in this projection, from its trace.
rows :: NonEmpty (Envelope, RunState) -> [Insert]
rows trace =
    [ feedbackInsert
        ( FeedbackRow
            { runId = e.run
            , id = e.seq
            , sentiment
            , text = nonBlankText words'
            , step = stateNameText (nodeName state.at)
            , prUrl = urlText <$> recordedPr state
            , headBranch = branchText . (.branch) <$> state.drafted
            }
        )
    | (e, state) <- toList trace
    , FedBack sentiment words' <- [e.event]
    ]

-- | A feedback line, by its seq, and where the run stood at it.
data FeedbackRow = FeedbackRow
    { runId :: RunId
    , id :: Natural
    , sentiment :: Sentiment
    , text :: Text
    , step :: Text
    , prUrl :: Maybe Text
    , headBranch :: Maybe Text
    }
    deriving stock (Eq, Show)

feedbackInsert :: FeedbackRow -> Insert
feedbackInsert row =
    insertInto
        "feedback"
        ( ("run_id", runIdValue row.runId)
            :| [ ("id", integer row.id)
               , ("sentiment", SqlText (sentimentText row.sentiment))
               , ("text", SqlText row.text)
               , ("step", SqlText row.step)
               , ("pr_url", nullable SqlText row.prUrl)
               , ("head_branch", nullable SqlText row.headBranch)
               ]
        )

feedback :: Table
feedback =
    strictTable
        "feedback"
        [ "  -- What the user said of a run's work, and where the run stood when they said it."
        , "  -- The time and commit are the event's: events.time and events.head_sha."
        , ""
        , "  -- The run."
        , "  run_id      TEXT    NOT NULL REFERENCES runs (id),"
        , "  -- The seq of the feedback event."
        , "  id          INTEGER NOT NULL,"
        , "  -- How the user feels about the work."
        , "  sentiment   TEXT    NOT NULL"
        , "              CONSTRAINT feedback_sentiment_enum CHECK (sentiment IN "
            <> spellings sentimentText
            <> "),"
        , "  -- The user's words."
        , "  text        TEXT    NOT NULL,"
        , "  -- The flow state the run was at, such as review or gather/researchers."
        , "  step        TEXT    NOT NULL,"
        , "  -- The run's own pull request then. Optional: none before the draft."
        , "  pr_url      TEXT,"
        , "  -- The branch the run's pull request came from then. Optional: none before the draft."
        , "  head_branch TEXT,"
        , "  PRIMARY KEY (run_id, id),"
        , "  FOREIGN KEY (run_id, id) REFERENCES events (run_id, seq)"
        ]
