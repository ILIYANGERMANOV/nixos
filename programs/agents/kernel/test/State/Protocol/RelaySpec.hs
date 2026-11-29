{- | The relay's laws, its spec (#473): never a clear while the main session is
busy, a clear only once it handed over or was nudged, one nudge a generation,
spawns refused only for a warned main session, and a session start idle.
-}
module State.Protocol.RelaySpec (spec) where

import Data.List.NonEmpty (NonEmpty (..))
import Data.Maybe (isJust)
import Data.Time (UTCTime (..), fromGregorian)
import Hedgehog (Gen, assert, forAll, (===))
import Hedgehog.Gen qualified as Gen
import Hedgehog.Range qualified as Range
import State.Protocol.Binding (AgentId (..), Key (..))
import State.Protocol.Relay (
    Drain (..),
    Relay (..),
    relay,
    spawnRefusal,
    warning,
 )
import State.Run.Event (
    Envelope (..),
    Event (..),
    Handover (..),
    HandoverReason (..),
    Harness (..),
    RunId,
    Session (..),
    Source (Cli),
    parseRunId,
 )
import State.Run.EventGen (genRunId)
import State.Run.Fold (generation)
import Test.Hspec (Spec, describe, it, shouldBe)
import Test.Hspec.Hedgehog (hedgehog)

spec :: Spec
spec = describe "State.Protocol.Relay" $ do
    describe "generation" $ do
        it "is the events after the latest session start, voided lines dropped" $
            generation
                ( lines'
                    [started, ContextWarned, started, Noted "t" "x", Nudged, Voided 4 "wrong run"]
                )
                `shouldBe` [Nudged]

        it "is the whole log when no session started" $
            generation (lines' [ContextWarned, Nudged])
                `shouldBe` [ContextWarned, Nudged]

    describe "warning" $ do
        it "is recorded once a generation" $
            (warning [Noted "t" "x"], warning [ContextWarned, Nudged])
                `shouldBe` (Just ContextWarned, Nothing)

    describe "relay, the spec" $ do
        it "never_clears_while_an_agent_is_at_work_or_a_question_open" . hedgehog $ do
            run <- forAll genRunId
            events <- forAll genGeneration

            relay run Busy events === RelayIdle

        it "clears_only_with_a_handover_or_a_nudge_in_the_generation" . hedgehog $ do
            run <- forAll genRunId
            events <- forAll genGeneration

            case relay run Drained events of
                RelayClear _ -> assert (any handsOver events)
                RelayNudge _ -> assert (ContextWarned `elem` events)
                RelayIdle -> assert (ContextWarned `notElem` events)

        it "nudges_at_most_once_a_generation" . hedgehog $ do
            run <- forAll genRunId
            turns <- forAll (Gen.list (Range.linear 1 12) genTurn)

            let nudges = driven run turns
            assert (all (<= 1) nudges)

        it "is_idle_in_the_generation_a_session_start_begins" . hedgehog $ do
            run <- forAll genRunId
            drain <- forAll (Gen.element [Drained, Busy])
            events <- forAll genGeneration

            relay run drain (generation (lines' (events <> [started]))) === RelayIdle

        it "refuses_a_spawn_iff_the_main_session_spawns_in_a_warned_generation"
            . hedgehog
            $ do
                key <- forAll (Gen.element [Main, AgentKey (AgentId "a1")])
                events <- forAll genGeneration

                isJust (spawnRefusal key events)
                    === (key == Main && ContextWarned `elem` events)
  where
    handsOver = \case
        HandedOver _ -> True
        Nudged -> True
        _ -> False

{- | A driver's turns over one log: each appends its events, then takes the
relay, recording 'Nudged' when it nudges, as @state relay@ does. The nudges of
each generation, in order.
-}
driven :: RunId -> [([Event], Drain)] -> [Int]
driven run = go [] 0 []
  where
    go logged n done = \case
        [] -> reverse (n : done)
        (events, drain) : rest ->
            let (n', done') = foldl restart (n, done) events
                after = logged <> events
             in case relay run drain (generation (lines' after)) of
                    RelayNudge _ -> go (after <> [Nudged]) (n' + 1) done' rest
                    RelayClear _ -> go after n' done' rest
                    RelayIdle -> go after n' done' rest
    -- A session start closes the generation: its nudges are counted apart.
    restart (n, done) = \case
        SessionStarted _ -> (0, n : done)
        _ -> (n, done)

genTurn :: Gen ([Event], Drain)
genTurn = (,) <$> Gen.list (Range.linear 0 3) genEvent <*> Gen.element [Drained, Busy]

-- | A generation's events: none starts a session.
genGeneration :: Gen [Event]
genGeneration = Gen.list (Range.linear 0 8) (Gen.filter (not . isStart) genEvent)
  where
    isStart = \case
        SessionStarted _ -> True
        _ -> False

-- | The events the relay reads, and others it does not.
genEvent :: Gen Event
genEvent =
    Gen.element
        [ ContextWarned
        , Nudged
        , HandedOver (Handover Context "half done" ("state next" :| []))
        , started
        , Noted "traps" "cold cache"
        , Restarted
        ]

started :: Event
started = SessionStarted (Session (Harness "claude-code") Nothing "clear" Nothing)

lines' :: [Event] -> [Envelope]
lines' = zipWith lineAt [1 ..]

-- | An event as the log's line of this seq.
lineAt :: Integer -> Event -> Envelope
lineAt n event =
    Envelope
        { source = Cli
        , seq = fromInteger n
        , ts = UTCTime (fromGregorian 2026 11 29) 0
        , run = logRun
        , head = Nothing
        , session = Nothing
        , event
        }

logRun :: RunId
logRun = case parseRunId "00010203" of
    Just run -> run
    Nothing -> error "no run id"
