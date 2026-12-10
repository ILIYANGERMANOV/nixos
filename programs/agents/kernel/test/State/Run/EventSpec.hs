module State.Run.EventSpec (spec) where

import Data.Time (UTCTime (..), addUTCTime, fromGregorian)
import Hedgehog (Gen, assert, forAll)
import Hedgehog.Gen qualified as Gen
import Hedgehog.Range qualified as Range
import State.Run.Event (childDeadline, epochDeadline, parseRunId, runIdText)
import Test.Hspec (Spec, describe, it, shouldBe)
import Test.Hspec.Hedgehog (hedgehog)

spec :: Spec
spec = describe "State.Run.Event" $ do
    it "refuses run id h, whose CLI ids would spell hook ids" $
        parseRunId "h" `shouldBe` Nothing

    it "refuses a run id holding a colon, as h:1 would spell a hook id" $
        parseRunId "h:1" `shouldBe` Nothing

    it "refuses an empty run id" $
        parseRunId "" `shouldBe` Nothing

    it "takes a short random run id as written" $
        runIdText <$> parseRunId "r7f2" `shouldBe` Just "r7f2"

    describe "epochDeadline" $ do
        it "reads whole seconds since the Unix epoch" $
            epochDeadline "1796904000" `shouldBe` Just noon

        it "reads no deadline from text that is not digits alone" $
            map epochDeadline ["", "-5", " 5", "5 ", "1.5", "+5", "12abc", "2026-12-10"]
                `shouldBe` replicate 8 Nothing

    describe "childDeadline" $ do
        it
            "gives a child three quarters of the time from the run's start to its deadline"
            $ childDeadline noon (hoursAfter 4) `shouldBe` hoursAfter 3

        it "lies between the run's start and its deadline" . hedgehog $ do
            deadline <- forAll (genAfter noon)

            let child = childDeadline noon deadline
            assert (noon <= child && child <= deadline)

        it "is never earlier for a later deadline" . hedgehog $ do
            deadline <- forAll (genAfter (hoursAfter (-2)))
            later <- forAll (genAfter deadline)

            assert (childDeadline noon deadline <= childDeadline noon later)
  where
    noon = UTCTime (fromGregorian 2026 12 10) 43200
    hoursAfter hours = addUTCTime (hours * 3600) noon

-- | A time up to a day after this one, at whole milliseconds as a log keeps it.
genAfter :: UTCTime -> Gen UTCTime
genAfter at =
    (\ms -> addUTCTime (fromInteger ms / 1000) at)
        <$> Gen.integral (Range.linear 0 (86400 * 1000))
