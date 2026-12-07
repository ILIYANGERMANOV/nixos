module State.Protocol.RelaySpec (spec) where

import Control.Applicative ((<|>))
import Data.Foldable (for_)
import Data.List.NonEmpty (NonEmpty (..))
import Data.List.NonEmpty qualified as NonEmpty
import Data.Map.Strict qualified as Map
import Data.Maybe (isJust, isNothing, mapMaybe)
import Data.Text (Text)
import Data.Text qualified as Text
import Hedgehog (Gen, annotateShow, assert, cover, failure, forAll, (===))
import Hedgehog.Gen qualified as Gen
import Hedgehog.Range qualified as Range
import Numeric.Natural (Natural)
import State.Artifact (AbsPath)
import State.Category.Flow (AgentRole (..))
import State.Protocol.Relay
import State.Run.Event (
    Envelope (..),
    Event (..),
    Handover (..),
    Harness (..),
    Session (..),
    SessionId (..),
    SpanStart (..),
    TaskRef (..),
 )
import State.Run.EventGen (
    absolutePath,
    genAbsPath,
    genEvent,
    genSelfResume,
    genStanding,
    genStop,
    genTaskId,
    genTaskRef,
    genText,
    genVerbatim,
    genWorker,
    line,
 )
import State.Run.Fold (Standing (..))
import State.Run.SelfResume (
    RelayRefusal (..),
    SelfResume (..),
    SpawnRefusal (..),
    Successor (..),
    Tokens (..),
 )
import State.Run.Trigger (Trigger (..))
import State.Step.Artifact (parseNonBlank)
import Test.Hspec (Spec, describe, it, shouldBe)
import Test.Hspec.Hedgehog (hedgehog)

spec :: Spec
spec = describe "State.Protocol.Relay" $ do
    describe "relay" $ do
        it "never relays a stopped or finished run: state stop is the kill switch"
            . hedgehog
            $ do
                over <- forAll (Gen.choice [pure RunFinished, RunStopped <$> genStop])
                drain <- forAll genDrain
                events <- forAll genLog
                assert (relay over drain events `elem` [Refuse StoppedRun, Refuse FinishedRun])

        it "never relays while an agent is at work" . hedgehog $ do
            standing <- forAll genStanding
            events <- forAll genLog
            agents <- forAll genAtWork
            assert (not (granted (relay standing (Busy agents) events)))

        it "never relays a run past its 50th handover" . hedgehog $ do
            standing <- forAll genStanding
            drain <- forAll genDrain
            events <- forAll genLog
            cover 5 "past the cap" (restarts events > maxRestarts)
            assert
                (restarts events <= maxRestarts || not (granted (relay standing drain events)))

        it "starts the 50th successor and refuses the 51st" . hedgehog $ do
            handover <- forAll genHandover
            let handedOver n = replicate n handover
            ( relay RunActive Drained (handedOver 50)
                , relay RunActive Drained (handedOver 51)
                )
                === (Relay 50, Refuse RestartCap)

        it
            "relays a fresh handover of a drained, active run under the cap, as its restart"
            . hedgehog
            $ do
                events <- forAll genLog
                handover <- forAll genHandover
                let handedOver = events <> [handover]
                cover 5 "past an earlier launch" (any launched events)
                relay RunActive Drained handedOver
                    === if restarts handedOver <= maxRestarts
                        then Relay (restarts handedOver)
                        else Refuse RestartCap

        it "relays one successor per handover" . hedgehog $ do
            events <- forAll genLog
            handover <- forAll genHandover
            successor <- forAll genSuccessor
            let handedOver = events <> [handover]
                logged = relayLogged successor (relay RunActive Drained handedOver) handedOver
                after = handedOver <> map SelfResumed logged
            cover 5 "granted" (any isLaunch logged)
            assert (not (granted (relay RunActive Drained after)))

        it "logs a refusal once per handover however often it is asked" . hedgehog $ do
            events <- forAll genLog
            handover <- forAll genHandover
            successor <- forAll genSuccessor
            agents <- forAll genAtWork
            let busy = events <> [handover]
                first = relayLogged successor (relay RunActive (Busy agents) busy) busy
                again = busy <> map SelfResumed first
            relayLogged successor (relay RunActive (Busy agents) again) again === []

        it "relays nothing before any handover" $
            relay RunActive Drained [] `shouldBe` NothingToRelay

    describe "origin" $ do
        it "is first-wins over the log: origin (a <> b) = origin a <|> origin b"
            . hedgehog
            $ do
                a <- forAll genSessions
                b <- forAll genSessions
                cover 5 "a names an origin" (isJust (origin a))
                cover 5 "only b names an origin" (isNothing (origin a) && isJust (origin b))
                origin (a <> b) === (origin a <|> origin b)

        it "keeps where the run's lead was first launched over a resumed session's" $
            origin [startedIn (Just repo), Restarted, startedIn (Just tenX)]
                `shouldBe` Just repo

        it "names none for a run whose sessions name no launch dir" $
            origin [startedIn Nothing, Restarted, startedIn Nothing] `shouldBe` Nothing

    describe "draining" $ do
        it "drains from a drain_started until the next handover" . hedgehog $ do
            events <- forAll genLog
            tokens <- forAll (Tokens <$> Gen.integral (Range.linear 0 1000000))
            handover <- forAll genHandover
            let started = events <> [SelfResumed (DrainStarted tokens)]
            assert (draining started)
            assert (not (draining (started <> [handover])))

    describe "handover mode" $ do
        it "drains, then stays handed over in the session that drained until it ends"
            . hedgehog
            $ do
                events <- forAll genLog
                handover <- forAll genHandover
                let drain = events <> [SelfResumed (DrainStarted (Tokens 1))]
                    drained = numbered drain
                    handedOver = numbered (drain <> [handover])
                    by session = map (\envelope -> envelope {session = Just session})
                modeOf Nothing drained === HandsOver Drains
                modeOf (Just predecessor) (by predecessor handedOver) === HandsOver HandedOn
                modeOf (Just successorSession) (by predecessor handedOver) === Leads
                modeOf Nothing (by predecessor handedOver) === Leads

        it "leaves a later session leading after a drain with no handover"
            . hedgehog
            $ do
                events <- forAll genLog
                let drained = events <> [SelfResumed (DrainStarted (Tokens 1))]
                    by session = map (\envelope -> envelope {session = Just session})
                modeOf (Just predecessor) (by predecessor (numbered drained))
                    === HandsOver Drains
                modeOf (Just successorSession) (by predecessor (numbered drained))
                    === Leads

        it "starts at the warn limit and lasts past the hard stop" . hedgehog $ do
            events <- forAll genLog
            tokens <- forAll (Tokens <$> Gen.integral (Range.linear 0 1000000))
            let logged = map (SelfResumed . crossedStep tokens)
                warned = events <> logged [WarnCrossed]
            modeOf Nothing (numbered warned) === HandsOver Drains
            modeOf Nothing (numbered (warned <> logged [StopCrossed]))
                === HandsOver Drains

        it "allows a researcher and refuses every other role in handover mode"
            . hedgehog
            $ do
                handing <- forAll (Gen.element [Drains, HandedOn])
                leadsAtWork <- forAll (Gen.integral (Range.linear 0 20))
                role <- forAll (Gen.maybe genRole)
                cover 10 "a researcher" (role == Just researcher)
                spawnRefusal (HandsOver handing) OwesNone leadsAtWork role
                    === if role == Just researcher then Nothing else Just Draining

        it "lets a drain that owes a spawn spawn any role, below the cap" . hedgehog $ do
            leadsAtWork <- forAll (Gen.integral (Range.linear 0 9))
            role <- forAll (Gen.maybe genRole)
            owed <- forAll (Owes <$> Gen.nonEmpty (Range.linear 1 3) genTaskId)
            spawnRefusal (HandsOver Drains) owed leadsAtWork role === Nothing
            spawnRefusal (HandsOver HandedOn) owed leadsAtWork role
                === if role == Just researcher then Nothing else Just Draining

    describe "owing" $ do
        it
            "owes a spawn per task recorded spawning before the drain, oldest first, less the lead's spawns, never one recorded since"
            . hedgehog
            $ do
                events <- forAll genLog
                recorded <- forAll (Gen.list (Range.linear 0 4) genTaskRef)
                spawnedBefore <- forAll (Gen.int (Range.linear 0 4))
                recordedSince <- forAll (Gen.int (Range.linear 0 4))
                spawnedSince <- forAll (Gen.int (Range.linear 0 4))
                task <- forAll genTaskRef
                role <- forAll (Gen.filter (/= researcher) genRole)
                let drain = SelfResumed (DrainStarted (Tokens 1))
                    records = map Spawning
                    spawns n = replicate n (leadSpawn role)
                    logged =
                        events
                            <> records recorded
                            <> spawns spawnedBefore
                            <> [drain]
                            <> records (replicate recordedSince task)
                            <> spawns spawnedSince
                    unpaid = drop (spawnedBefore + spawnedSince) (map (.task) recorded)
                cover 10 "owes" (not (null unpaid))
                owing Nothing (numbered logged)
                    === maybe OwesNone Owes (NonEmpty.nonEmpty unpaid)

        it "still owes a spawn after a researcher's spawn: it pays no debt" . hedgehog $ do
            events <- forAll genLog
            task <- forAll genTaskRef
            let drain = SelfResumed (DrainStarted (Tokens 1))
            owing
                Nothing
                (numbered (events <> [Spawning task, drain, leadSpawn researcher]))
                === Owes (task.task :| [])

        it "owes nothing once a restart freed the tasks" . hedgehog $ do
            events <- forAll genLog
            task <- forAll genTaskRef
            let drain = SelfResumed (DrainStarted (Tokens 1))
            owing Nothing (numbered (events <> [Spawning task, Restarted, drain]))
                === OwesNone

    describe "the 10x cap" $ do
        it "refuses a child lead past 10 at work, and no other role" . hedgehog $ do
            leadsAtWork <- forAll (Gen.integral (Range.linear 0 20))
            role <- forAll genRole
            owed <-
                forAll
                    (Gen.choice [Owes <$> Gen.nonEmpty (Range.linear 1 3) genTaskId, pure OwesNone])
            let refused = spawnRefusal Leads owed leadsAtWork (Just role)
            cover 10 "at the cap" (leadsAtWork >= maxChildLeads)
            refused
                === if role == AgentRole "engineer" && leadsAtWork >= maxChildLeads
                    then Just AtCap
                    else Nothing

    describe "crossings" $ do
        let limits = Limits (Tokens 100) (Tokens 200)
            -- The context of each call in turn, each crossing logged as the hook logs it.
            calls session = foldl (call session) ([], [])
            call session (said, logged) now =
                let crossed = crossings limits (Tokens now) (Just session) logged
                    by = map (\envelope -> envelope {session = Just session})
                 in ( said <> [crossed]
                    , logged
                        <> by
                            ( zipWith
                                line
                                [fromIntegral (length logged) + 1 ..]
                                (map (SelfResumed . crossedStep (Tokens now)) crossed)
                            )
                    )
        it "crosses each limit once, at the first call at or past it" $
            fst (calls predecessor [90, 150, 180, 210, 260])
                `shouldBe` [[], [WarnCrossed], [], [StopCrossed], []]
        it "crosses both limits in one jump" $
            fst (calls predecessor [250]) `shouldBe` [[WarnCrossed, StopCrossed]]
        it "logs each limit the context reached once, whatever calls the hook saw"
            . hedgehog
            $ do
                sizes <-
                    forAll (Gen.list (Range.linear 1 10) (Gen.integral (Range.linear 0 300)))
                let said = concat (fst (calls predecessor sizes))
                    top = maximum sizes
                said === [WarnCrossed | top >= 100] <> [StopCrossed | top >= 200]
        it "lets a successor session cross a limit its predecessor crossed" $ do
            let (_, logged) = calls predecessor [150]
            crossings limits (Tokens 150) (Just successorSession) logged
                `shouldBe` [WarnCrossed]
        it "takes a role's limits, else other's, and the main session's for no role" $ do
            let own = Limits (Tokens 1) (Tokens 2)
                other = Limits (Tokens 3) (Tokens 4)
                main = Limits (Tokens 5) (Tokens 6)
                table = ContextLimits main (Map.fromList [("engineer", own)]) other
            for_
                [ (Nothing, main)
                , (Just (AgentRole "engineer"), own)
                , (Just (AgentRole "reviewer"), other)
                ]
                $ \(role, expected) -> limitsFor table role `shouldBe` expected
    describe "contextLine" $ do
        it "shows a context below the warn limit and its room" $
            contextLine (Tokens 400000) (Tokens 189000)
                `shouldBe` "context 189k · stop 400k · room 211k\n"
        it "shows no room past the hard stop" $
            contextLine (Tokens 300000) (Tokens 312400)
                `shouldBe` "context 312k · stop 300k · room 0k\n"
        it "floors each number to whole k, so the three add up" $
            contextLine (Tokens 350999) (Tokens 189999)
                `shouldBe` "context 189k · stop 350k · room 161k\n"
        it
            "shows each size within 1k below it, and room that fills the context up to the stop"
            . hedgehog
            $ do
                stop <- forAll (Gen.integral (Range.linear 0 700000))
                context <- forAll (Gen.integral (Range.linear 0 700000))
                case shownK (contextLine (Tokens stop) (Tokens context)) of
                    [contextK, stopK, room] -> do
                        cover 10 "past the stop" (stopK <= contextK)
                        assert (contextK * 1000 <= context && context < contextK * 1000 + 1000)
                        assert (stopK * 1000 <= stop && stop < stopK * 1000 + 1000)
                        contextK + room === max stopK contextK
                    shown -> annotateShow shown >> failure
  where
    -- The numbers a context line shows, in order, each in k.
    shownK :: Text -> [Natural]
    shownK = mapMaybe (fmap (read . Text.unpack) . Text.stripSuffix "k") . Text.words
    granted = \case
        Relay _ -> True
        Refuse _ -> False
        NothingToRelay -> False
    launched event = not (null [() | SelfResumed (SuccessorLaunched _) <- [event]])
    isLaunch step = not (null [() | SuccessorLaunched _ <- [step]])

-- | A log of sessions, some naming where they were launched, among other events.
genSessions :: Gen [Event]
genSessions =
    Gen.list
        (Range.linear 0 6)
        (Gen.frequency [(3, startedIn <$> Gen.maybe genAbsPath), (1, genEvent)])

-- | A Claude Code session started by @state init@, launched here.
startedIn :: Maybe AbsPath -> Event
startedIn dir = SessionStarted (Session (Harness "claude-code") Nothing dir ByInit Nothing)

repo :: AbsPath
repo = absolutePath "/home/u/repo"

tenX :: AbsPath
tenX = absolutePath "/home/u/.10x/r1"

{- | A log of what a relay reads, among the restarts a session start logs;
a quarter open with 40 to 60 handovers, about the cap.
-}
genLog :: Gen [Event]
genLog = do
    bulk <- Gen.frequency [(3, pure 0), (1, Gen.int (Range.linear 40 60))]
    (<>)
        <$> Gen.list (Range.singleton bulk) genHandover
        <*> Gen.list
            (Range.linear 0 40)
            ( Gen.frequency
                [ (2, genHandover)
                , (3, SelfResumed <$> genSelfResume)
                , (1, pure Restarted)
                ]
            )

-- | The lead's own spawn of this role: its span under no other.
leadSpawn :: AgentRole -> Event
leadSpawn role =
    SpanStarted
        SpanStart
            { role
            , family = role
            , harness = Harness "claude-code"
            , brief = "Work."
            , parent = Nothing
            , model = Nothing
            }

genHandover :: Gen Event
genHandover =
    HandedOver
        <$> ( Handover
                <$> Gen.enumBounded
                <*> genVerbatim
                <*> Gen.nonEmpty (Range.linear 1 2) genVerbatim
            )

genDrain :: Gen Drain
genDrain = Gen.choice [pure Drained, Busy <$> genAtWork]

genAtWork :: Gen (NonEmpty AtWork)
genAtWork =
    Gen.nonEmpty
        (Range.linear 1 3)
        (Gen.choice [WorkerAtWork <$> genWorker, ChildLeadAtWork <$> genTaskId])

genRole :: Gen AgentRole
genRole =
    AgentRole
        <$> Gen.element
            [ "engineer"
            , "implementer"
            , "fixer"
            , "reviewer"
            , "review-lead"
            , "refactorer"
            , "checker"
            , "qa-runner"
            , "researcher"
            ]

researcher :: AgentRole
researcher = AgentRole "researcher"

-- | The lines of these events, from seq 1.
numbered :: [Event] -> [Envelope]
numbered = zipWith line [1 ..]

predecessor, successorSession :: SessionId
predecessor = SessionId "predecessor"
successorSession = SessionId "successor"

genSuccessor :: Gen Successor
genSuccessor = Successor <$> nonBlank <*> nonBlank <*> nonBlank
  where
    nonBlank = Gen.mapMaybe parseNonBlank genText
