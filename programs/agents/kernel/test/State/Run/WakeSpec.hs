-- | The wake: whether a sleeper wakes the lead, or lets it sleep.
module State.Run.WakeSpec (spec) where

import Data.List (sortOn)
import Data.List.NonEmpty (NonEmpty (..))
import Data.Ord (Down (..))
import Data.Time (NominalDiffTime, UTCTime (..), addUTCTime, fromGregorian)
import Hedgehog (Gen, cover, forAll, (===))
import Hedgehog.Gen qualified as Gen
import Hedgehog.Range qualified as Range
import State.Category.Step (StateName (..))
import State.Role (AgentRole (..))
import State.Run.Event (
    Asker (..),
    Asking (..),
    Checkout (..),
    Envelope (..),
    Event (..),
    Harness (..),
    SpanEnding (..),
    SpanId (..),
    SpanStart (..),
    TokenWord (..),
    Told (..),
    unreported,
 )
import State.Run.EventGen (
    genEvent,
    genObservation,
    genOneLine,
    genQuestion,
    genStop,
    genWakeDecision,
    line,
 )
import State.Run.Fold (Pending (..), Standing (..), Waits (..))
import State.Run.Id (AgentId (..), Key (..))
import State.Run.Observation (
    ErrorKind (..),
    Observation (..),
    Quiet (..),
    SleepReason (..),
    WakeDecision (..),
    WakeReason (..),
 )
import State.Run.Stall (lastActivity, stallAfter)
import State.Run.Wake
import Test.Hspec (Spec, describe, it, shouldBe)
import Test.Hspec.Hedgehog (hedgehog)

spec :: Spec
spec = describe "State.Run.Wake" $ do
    describe "wake" $ do
        it "lets a stopped or finished run sleep, however quiet" . hedgehog $ do
            over <- forAll (Gen.choice [pure RunFinished, RunStopped <$> genStop])
            pending <- forAll (Gen.list (Range.linear 0 3) (genPending genWaits))
            logged <- forAll genLog

            wake now stallAfter (WakeInputs over pending logged) === Slept RunEnded

        it "lets a run sleep that waits on an answer from above, with nothing to triage"
            . hedgehog
            $ do
                above <- forAll (Gen.list (Range.linear 1 3) (genPending genAbove))
                logged <- forAll genLog

                wake now stallAfter (WakeInputs RunActive above logged) === Slept AwaitingUser

        it "wakes a quiet run's lead to triage a question, whatever else waits above"
            . hedgehog
            $ do
                pending <- forAll (Gen.list (Range.linear 1 3) (genPending genWaits))
                triage <- forAll (genPending (pure ForTriage))

                wake now stallAfter (WakeInputs RunActive (triage : pending) (quietLog 31))
                    === Woke Silent

        it
            "wakes a live run's lead once it is quiet past the threshold, else lets it sleep"
            . hedgehog
            $ do
                pending <- forAll (Gen.list (Range.linear 0 2) (genPending (pure ForTriage)))
                logged <- forAll (genLogUntil =<< Gen.integral (Range.linear 0 60))
                let decision = wake now stallAfter (WakeInputs RunActive pending logged)
                    quiet = quietFor now logged > stallAfter
                cover 20 "quiet past it" quiet
                cover 20 "not quiet past it" (not quiet)

                (woke decision, decision == Slept Recent) === (quiet, not quiet)

        it "names a usage limit the run logged nothing after, and only that" . hedgehog $ do
            logged <- forAll (genLogUntil 61)
            limitAgo <- forAll (Gen.integral (Range.linear 32 60))
            actedAfter <- forAll Gen.bool
            let limited =
                    append logged (minutesAgo (fromInteger limitAgo)) (Observed (rateLimited Main))
                checked =
                    if actedAfter
                        then append limited (minutesAgo 31) (Extended "acted")
                        else limited
            cover 20 "acted after the limit" actedAfter

            wake now stallAfter (WakeInputs RunActive [] checked)
                === Woke (if actedAfter then Silent else UsageLimit)

        it "names no subagent's usage limit" $
            wake
                now
                stallAfter
                ( WakeInputs
                    RunActive
                    []
                    (append (quietLog 40) (minutesAgo 35) (Observed (rateLimited subagent)))
                )
                `shouldBe` Woke Silent

        it "never wakes the lead twice for one silence: a wake restarts the clock"
            . hedgehog
            $ do
                logged <- forAll genLog
                later <- forAll (Gen.integral (Range.linear 0 (30 * 60)))
                let woken = append logged now (Observed (WakeChecked (Woke Silent) (Quiet 0)))

                wake
                    (addUTCTime (fromInteger later) now)
                    stallAfter
                    (WakeInputs RunActive [] woken)
                    === Slept Recent

        it "wakes the lead again once quiet past the threshold after the last wake" $
            wake
                (addUTCTime (31 * 60) now)
                stallAfter
                ( WakeInputs
                    RunActive
                    []
                    (append (quietLog 40) now (Observed (WakeChecked (Woke Silent) (Quiet 2400))))
                )
                `shouldBe` Woke Silent

    describe "childEnded" $ do
        it "names a span the lead spawned that ended since the newest arm" $
            childEnded (spawnedLog [Nothing] [armed, ended 1])
                `shouldBe` Just (SpanId 1)

        it "names none that ended before the newest arm" $
            ( childEnded (spawnedLog [Nothing] [ended 1, armed])
            , childEnded (spawnedLog [Nothing] [armed, ended 1, armed])
            )
                `shouldBe` (Nothing, Nothing)

        it "names none an agent spawned: its end starts no turn of the lead's" $
            childEnded (spawnedLog [Nothing, Just (SpanId 1)] [armed, ended 2])
                `shouldBe` Nothing

        it "names none in a log never armed" $
            childEnded (spawnedLog [Nothing] [ended 1]) `shouldBe` Nothing

        it "names none for an arm no span_ended follows, whatever else it logs"
            . hedgehog
            $ do
                logged <- forAll genLog
                after <-
                    forAll (Gen.list (Range.linear 0 8) (Gen.filter (not . spanEnded) genEvent))
                let sinceArm = foldl (`append` now) (append logged now armed) after

                childEnded sinceArm === Nothing

    describe "quietFor" $ do
        it "counts from the newer of the run's last event and the last wake" $
            ( quietFor now (quietLog 50)
            , quietFor
                now
                ( append
                    (quietLog 50)
                    (minutesAgo 20)
                    (Observed (WakeChecked (Woke Silent) (Quiet 1800)))
                )
            )
                `shouldBe` (50 * 60, 20 * 60)

        it "keeps running over a check that slept, and every other observation"
            . hedgehog
            $ do
                logged <- forAll genLog
                seen <- forAll (Gen.filter (not . wokeCheck) genObservation)

                quietFor now (append logged now (Observed seen))
                    === quietFor now logged

    describe "lastActivity" $ do
        it "never moves for an observation" . hedgehog $ do
            logged <- forAll genLog
            seen <- forAll genObservation

            lastActivity (append logged now (Observed seen))
                === lastActivity logged

        it "is the newest line that is no observation" $
            lastActivity
                ( append
                    (append (quietLog 50) (minutesAgo 40) (Extended "acted"))
                    (minutesAgo 10)
                    (Observed (rateLimited Main))
                )
                `shouldBe` minutesAgo 40

    describe "reminder" $ do
        it "tells the lead how long the run was quiet, and to run state next" $
            reminder (Quiet 1925) Silent `shouldBe` "No run event for 32m. Run state next."

        it "tells a lead a usage limit stopped that the next wake retries" $
            reminder (Quiet 1860) UsageLimit
                `shouldBe` "No run event for 31m. Run state next. A usage limit stopped the last turn; if it stops again, the next wake retries."
  where
    subagent = AgentKey (AgentId "a1")
    rateLimited agent = AgentErrored agent RateLimited "You've hit your limit"
    woke = \case
        Woke _ -> True
        Slept _ -> False
    wokeCheck = \case
        WakeChecked (Woke _) _ -> True
        _ -> False
    armed = Observed (WakeArmed (Quiet 1800))
    ended n =
        SpanEnded
            (SpanId n)
            (WithHandback (Told ReadyWord) "READY done")
            unreported
            Nothing
    spanEnded = \case
        SpanEnded {} -> True
        _ -> False

{- | A log that spawned a span per parent, at seqs 1 on, then logged these
events.
-}
spawnedLog :: [Maybe SpanId] -> [Event] -> NonEmpty Envelope
spawnedLog parents events =
    foldl
        (`append` now)
        (quietLog 10)
        (map spawned parents <> events)
  where
    spawned parent =
        SpanStarted
            ( SpanStart
                (AgentRole "implementer")
                (AgentRole "implementer")
                (Harness "claude-code")
                "build"
                parent
                Nothing
                Nothing
                NoRepo
            )

now :: UTCTime
now = UTCTime (fromGregorian 2026 12 4) 43200

minutesAgo :: NominalDiffTime -> UTCTime
minutesAgo minutes = addUTCTime (negate (minutes * 60)) now

-- | A log that started this many minutes ago and logged nothing since.
quietLog :: NominalDiffTime -> NonEmpty Envelope
quietLog ago = (line 0 (Extended "started")) {ts = minutesAgo ago} :| []

-- | The log with one more line, at this time.
append :: NonEmpty Envelope -> UTCTime -> Event -> NonEmpty Envelope
append logged at event =
    logged <> ((line (fromIntegral (length logged)) event) {ts = at} :| [])

{- | Any log of a run up to now, oldest line first: its start up to two hours
ago, then events and observations, wake checks among them.
-}
genLog :: Gen (NonEmpty Envelope)
genLog = genLogUntil 0

-- | 'genLog', its newest line at least this many minutes ago.
genLogUntil :: Integer -> Gen (NonEmpty Envelope)
genLogUntil newest = do
    started <- Gen.integral (Range.linear newest (newest + 120))
    minutesBack <-
        Gen.list (Range.linear 0 8) (Gen.integral (Range.linear newest started))
    events <- traverse (const genLine) minutesBack
    pure
        ( foldl
            (\logged (ago, event) -> append logged (minutesAgo (fromInteger ago)) event)
            (quietLog (fromInteger started))
            (zip (sortOn Down minutesBack) events)
        )
  where
    genLine =
        Gen.choice
            [ genEvent
            , Observed <$> genObservation
            , Observed <$> (WakeChecked <$> genWakeDecision <*> pure (Quiet 0))
            ]

genWaits :: Gen Waits
genWaits = Gen.choice [pure ForTriage, genAbove]

-- | Waits on its answer from above: forwarded, or parked.
genAbove :: Gen Waits
genAbove = Gen.choice [pure ForAnswer, ForLater <$> genOneLine]

-- | A question the run asked itself, waiting so.
genPending :: Gen Waits -> Gen Pending
genPending waits =
    Pending
        <$> (Asking <$> genQuestion <*> pure (StateName "plan") <*> pure Itself)
        <*> waits
