{- | The wake: whether a sleeper, armed when the lead's turn ended, wakes the
lead to run @state next@ ("Woke"), or lets it sleep ("Slept"). The VISION
law "no agent stays stuck": a lead whose run logged no event past the
threshold wakes, and so does one a usage limit stopped, on every check
until the limit lifts.

A check that woke the lead restarts its clock, so two sleepers never both
wake it for the same silence; a check that slept never does.

Before its check, a sleeper polls 'childEnded': a lead's hand-back from a
child it spawned starts the lead's next turn, so the sleeper may end early.
-}
module State.Run.Wake (
    WakeInputs (..),
    wake,
    quietFor,
    childEnded,
    usageLimitAt,
    reminder,
) where

import Control.Monad (mfilter)
import Data.List.NonEmpty (NonEmpty)
import Data.List.NonEmpty qualified as NonEmpty
import Data.Maybe (isNothing, listToMaybe)
import Data.Text (Text)
import Data.Time (NominalDiffTime, UTCTime, diffUTCTime)
import State.Run.Event (
    Envelope (..),
    Event (..),
    SpanId,
    SpanStart (..),
    spansOf,
 )
import State.Run.Fold (Pending (..), Standing (..), Waits (..))
import State.Run.Id (Key (..))
import State.Run.Observation (
    ErrorKind (..),
    Observation (..),
    Quiet (..),
    SleepReason (..),
    WakeDecision (..),
    WakeReason (..),
    quietText,
 )
import State.Run.Stall (lastActivity)

-- | What a check reads of the run: where it stands, the questions it waits on, its log.
data WakeInputs = WakeInputs
    { standing :: Standing
    , waitedOn :: [Pending]
    -- ^ The pending questions the run waits on ("State.Protocol.Advice.waitedOn").
    , logged :: NonEmpty Envelope
    }

{- | The decision at @now@, for a run quiet past @after@: a run over sleeps,
then one waiting on an answer from above with nothing left to triage, then
one quiet for no longer than @after@ ('quietFor'). Else the lead wakes, for
the usage limit that stopped it if no event came since ('usageLimitAt').
-}
wake :: UTCTime -> NominalDiffTime -> WakeInputs -> WakeDecision
wake now after inputs = case (inputs.standing, awaited inputs.waitedOn) of
    (RunStopped _, _) -> Slept RunEnded
    (RunFinished, _) -> Slept RunEnded
    (RunActive, True) -> Slept AwaitingUser
    (RunActive, False)
        | quietFor now inputs.logged > after ->
            Woke (maybe Silent (const UsageLimit) (usageLimitAt inputs.logged))
        | otherwise -> Slept Recent

{- | How long the run has been quiet at @now@: since its 'lastActivity', or
since a check last woke the lead, whichever is newer. A check that slept,
and every other observation, leaves it running.
-}
quietFor :: UTCTime -> NonEmpty Envelope -> NominalDiffTime
quietFor now logged =
    diffUTCTime now (maybe active (max active) (listToMaybe lastWoke))
  where
    active = lastActivity logged
    lastWoke =
        [ line.ts
        | line <- NonEmpty.toList (NonEmpty.reverse logged)
        , Observed (WakeChecked (Woke _) _) <- [line.event]
        ]

{- | A span the lead spawned that ended since the newest @wake_armed@, if
any. An agent's own spawn ends to that agent, starting no turn of the
lead's, so it is none; a log never armed has none.
-}
childEnded :: NonEmpty Envelope -> Maybe SpanId
childEnded logged =
    listToMaybe
        [ ended
        | line <- sinceArm
        , SpanEnded ended _ _ _ <- [line.event]
        , ended `elem` leadSpawned
        ]
  where
    sinceArm = case break armed (reverse (NonEmpty.toList logged)) of
        (after, _ : _) -> reverse after
        (_, []) -> []
    armed line = case line.event of
        Observed (WakeArmed _) -> True
        _ -> False
    leadSpawned = [span' | (span', start) <- spansOf logged, isNothing start.parent]

{- | When a usage limit stopped the main agent, if that is the newest such
stop and the run did nothing since: the lead's turn ended on it.
-}
usageLimitAt :: NonEmpty Envelope -> Maybe UTCTime
usageLimitAt logged =
    mfilter (> lastActivity logged) . listToMaybe $
        [ line.ts
        | line <- NonEmpty.toList (NonEmpty.reverse logged)
        , Observed (AgentErrored Main RateLimited _) <- [line.event]
        ]

{- | A question waits on its answer from above (forwarded, or parked) and
none is the run's own to rule on or forward: triage is the lead's work.
-}
awaited :: [Pending] -> Bool
awaited pending = not (null pending) && all fromAbove pending
  where
    fromAbove p = case p.waits of
        ForTriage -> False
        ForAnswer -> True
        ForLater _ -> True

{- | What a woken lead reads, as its hook hands it back: how long the run
was quiet, and for a usage limit, that the next wake retries.
-}
reminder :: Quiet -> WakeReason -> Text
reminder quiet reason =
    "No run event for "
        <> quietText quiet
        <> ". Run state next."
        <> case reason of
            Silent -> ""
            UsageLimit ->
                " A usage limit stopped the last turn; if it stops again, the next wake retries."
