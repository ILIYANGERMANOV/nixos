-- | The stall report: what logged no event for longer than the wake's interval.
module State.Run.StallSpec (spec) where

import Data.Aeson (Value, object, (.=))
import Data.Aeson qualified as Aeson
import Data.Time (NominalDiffTime, UTCTime (..), addUTCTime, fromGregorian)
import Hedgehog (Gen, cover, forAll, (===))
import Hedgehog.Gen qualified as Gen
import Hedgehog.Range qualified as Range
import State.Category.Flow (AgentRole (..))
import State.Run.EventGen (genRunId, genText, runId)
import State.Run.Stall
import System.Environment (getEnv)
import Test.Hspec (Spec, describe, it, shouldBe)
import Test.Hspec.Hedgehog (hedgehog)

spec :: Spec
spec = describe "State.Run.Stall" $ do
    it
        "waits as long as stall.json, which the wake hook sleeps by (kernel/default.nix)"
        $ do
            stall <- Aeson.decodeFileStrict =<< getEnv "STATE_STALL"
            stall
                `shouldBe` Just (object ["seconds" .= (floor stallAfter :: Integer)] :: Value)

    describe "stalls" $ do
        it
            "names a run whose newest line is older than the interval, quiet since that line"
            $ stalls now stallAfter (quiet (minutesAgo 31))
                `shouldBe` [Stall ThisRun (minutesAgo 31)]

        it "names nothing quiet for exactly the interval" $
            stalls now stallAfter (quiet (minutesAgo 30)) `shouldBe` []

        it "names no open span while the run logs: a subagent's tool calls log nothing" $
            stalls
                now
                stallAfter
                (quiet (minutesAgo 10)) {spans = [implementer (minutesAgo 90)]}
                `shouldBe` []

        it
            "names an open span quiet since the newer of its start and the run's newest line"
            $ stalls
                now
                stallAfter
                (quiet (minutesAgo 40)) {spans = [implementer (minutesAgo 90)]}
                `shouldBe` [ Stall ThisRun (minutesAgo 40)
                           , Stall (Span (AgentRole "implementer") 12) (minutesAgo 40)
                           ]

        it "names a span started under the interval ago by no line of its own" $
            stalls
                now
                stallAfter
                (quiet (minutesAgo 40)) {spans = [implementer (minutesAgo 5)]}
                `shouldBe` [Stall ThisRun (minutesAgo 40)]

        it "names a running child run by its own newest line, whatever its parent's" $
            stalls
                now
                stallAfter
                (quiet (minutesAgo 1)) {children = [(child, minutesAgo 45)]}
                `shouldBe` [Stall (Child child) (minutesAgo 45)]

    describe "stalls over any activity" $ do
        it "names nothing when every line and span start is within the interval" $ hedgehog $ do
            activity <- forAll (genActivity (Range.linear 0 (30 * 60)))

            stalls now stallAfter activity === []

        it "keeps naming what it named at a later now: quiet only grows" $ hedgehog $ do
            activity <- forAll (genActivity (Range.linear 0 (4 * 3600)))
            later <- forAll (Gen.integral (Range.linear 0 (2 * 3600)))
            let atNow = stalls now stallAfter activity
            cover 20 "something stalled now" (not (null atNow))

            filter
                (`notElem` stalls (addUTCTime (fromInteger later) now) stallAfter activity)
                atNow
                === []
  where
    child = runId "r7c1"
    implementer = OpenSpan (AgentRole "implementer") 12

now :: UTCTime
now = UTCTime (fromGregorian 2026 12 4) 43200

minutesAgo :: NominalDiffTime -> UTCTime
minutesAgo minutes = addUTCTime (negate (minutes * 60)) now

-- | A run with no open span and no running child, its newest line at this time.
quiet :: UTCTime -> Activity
quiet at = Activity {lastEvent = at, spans = [], children = []}

-- | Activity whose every time is up to these seconds before 'now'.
genActivity :: Range.Range Integer -> Gen Activity
genActivity ago =
    Activity
        <$> genAt
        <*> Gen.list
            (Range.linear 0 3)
            ( OpenSpan . AgentRole
                <$> genText
                <*> Gen.integral (Range.linear 1 500)
                <*> genAt
            )
        <*> Gen.list (Range.linear 0 3) ((,) <$> genRunId <*> genAt)
  where
    genAt =
        (\seconds -> addUTCTime (negate (fromInteger seconds)) now) <$> Gen.integral ago
