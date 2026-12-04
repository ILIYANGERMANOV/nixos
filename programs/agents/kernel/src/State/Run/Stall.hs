{- | The stall report: what logged no event for longer than the wake's
interval. A quiet run, span or child run is a fact, never a verdict: a long
healthy subagent logs no event, as its tool calls log none.
-}
module State.Run.Stall (
    stallAfter,
    lastActivity,
    Activity (..),
    OpenSpan (..),
    Stall (..),
    Subject (..),
    stalls,
) where

import Data.Foldable (find)
import Data.List.NonEmpty (NonEmpty)
import Data.List.NonEmpty qualified as NonEmpty
import Data.Time (NominalDiffTime, UTCTime, diffUTCTime)
import Numeric.Natural (Natural)
import State.Category.Flow (AgentRole)
import State.Run.Event (Envelope (..), Event (..))
import State.Run.Id (RunId)

{- | How long a run, span or child run may log no event before the report
names it: 30 minutes, the VISION law "no agent stays stuck"'s wake. The
suite holds it equal to @stall.json@, which the wake hook sleeps by.
-}
stallAfter :: NominalDiffTime
stallAfter = 30 * 60

{- | When the run last did something: its newest line that is not an
observation, as an observation changes nothing the run knows. A log opens
with its start, never an observation, so one is always found.
-}
lastActivity :: NonEmpty Envelope -> UTCTime
lastActivity logged =
    maybe (NonEmpty.head logged).ts (.ts) (find acts (NonEmpty.reverse logged))
  where
    acts line = case line.event of
        Observed _ -> False
        _ -> True

-- | What a live run's log and its running children's logs say of when each last logged.
data Activity = Activity
    { lastEvent :: UTCTime
    -- ^ The run's newest line that is not an observation ('lastActivity').
    , spans :: [OpenSpan]
    -- ^ Each span the run opened and has not ended.
    , children :: [(RunId, UTCTime)]
    -- ^ Each running child run not over, and its 'lastActivity'.
    }
    deriving stock (Eq, Show)

-- | An open span: its agent's role, the seq of its @span_started@ line and that line's time.
data OpenSpan = OpenSpan {role :: AgentRole, spanSeq :: Natural, startedAt :: UTCTime}
    deriving stock (Eq, Show)

-- | What logged no event, and since when.
data Stall = Stall {subject :: Subject, quietSince :: UTCTime}
    deriving stock (Eq, Show)

data Subject = ThisRun | Span AgentRole Natural | Child RunId
    deriving stock (Eq, Show)

{- | Each subject quiet for longer than this at @now@: the run by its newest
line, a child run by its own, and an open span once both its start and the
run's newest line are that old, as its agent's tool calls log nothing. None
is quiet for exactly the interval.
-}
stalls :: UTCTime -> NominalDiffTime -> Activity -> [Stall]
stalls now after activity =
    filter
        ((> after) . diffUTCTime now . (.quietSince))
        ( Stall ThisRun activity.lastEvent
            : [ Stall (Span open.role open.spanSeq) (max open.startedAt activity.lastEvent)
              | open <- activity.spans
              ]
                <> [Stall (Child run) at | (run, at) <- activity.children]
        )
