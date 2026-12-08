-- | The review domain's laws: the merge verdict's join and the text codecs' round trips.
module State.Review.FindingSpec (spec) where

import Data.Text qualified as Text
import Hedgehog (assert, forAll, tripping, (===))
import Hedgehog.Gen qualified as Gen
import Hedgehog.Range qualified as Range
import State.Review.Finding (
    FindingId (..),
    MergeVerdict (..),
    Origin (..),
    Severity (..),
    findingIdText,
    locationText,
    mergeVerdict,
    origin,
    parseFindingId,
    parseFindingNo,
    parseLine,
    parseLocation,
    parseMarker,
    parsePath,
    parseRound,
    parseSeverity,
    pathText,
    renderMarker,
    roundFrom,
    roundText,
    severityText,
 )
import State.Review.FindingGen (
    genFindingId,
    genLocation,
    genMergeVerdict,
    genReviewText,
    genRound,
    genSeverity,
 )
import State.Review.Fixtures (findingId, no, round')
import State.Review.Reviewer (Lane (..), ReviewerId (..))
import State.Step.Artifact (nonBlankText)
import Test.Hspec (Spec, describe, it, shouldBe)
import Test.Hspec.Hedgehog (hedgehog)

spec :: Spec
spec = describe "State.Review.Finding" $ do
    describe "MergeVerdict" $ do
        it "joins associatively" . hedgehog $ do
            (a, b, c) <-
                forAll ((,,) <$> genMergeVerdict <*> genMergeVerdict <*> genMergeVerdict)
            (a <> b) <> c === a <> (b <> c)

        it "joins commutatively and idempotently" . hedgehog $ do
            (a, b) <- forAll ((,) <$> genMergeVerdict <*> genMergeVerdict)
            a <> b === b <> a
            a <> a === a

        it "has Mergeable as its identity" . hedgehog $ do
            a <- forAll genMergeVerdict
            (Mergeable <> a, a <> Mergeable) === (a, a)

        it "is Mergeable with nothing kept" $
            mergeVerdict [] `shouldBe` Mergeable

        it "is the worst kept severity's verdict" $
            map (\severity -> mergeVerdict [severity]) [Nit, Minor, Major, Blocker]
                `shouldBe` [Mergeable, Mergeable, ChangesNeeded, DontMerge]

        it "never gets better when a finding is kept" . hedgehog $ do
            kept <- forAll (Gen.list (Range.linear 0 8) genSeverity)
            added <- forAll genSeverity
            assert (mergeVerdict (added : kept) >= mergeVerdict kept)

        it "never gets worse when a finding is dropped or demoted" . hedgehog $ do
            before <- forAll (Gen.list (Range.linear 0 4) genSeverity)
            changed <- forAll genSeverity
            after <- forAll (Gen.list (Range.linear 0 4) genSeverity)
            lower <- forAll (Gen.element [minBound .. changed])
            let kept = before <> [changed] <> after
            assert (mergeVerdict (before <> after) <= mergeVerdict kept)
            assert (mergeVerdict (before <> [lower] <> after) <= mergeVerdict kept)

    describe "codecs" $ do
        it "reads a severity back in any case" . hedgehog $ do
            severity <- forAll genSeverity
            let word = severityText severity
            spelled <- forAll (Gen.element [word, Text.toLower word, Text.toUpper word])
            parseSeverity spelled === Just severity

        it "reads no severity from a part of the word" $
            parseSeverity "maj" `shouldBe` Nothing

        it "reads a round back" . hedgehog $ do
            r <- forAll genRound
            tripping r roundText parseRound

        it "refuses round 0 and a leading zero" $ do
            roundFrom 0 `shouldBe` Nothing
            map parseRound ["0", "01", "", "-1"]
                `shouldBe` [Nothing, Nothing, Nothing, Nothing]
            map parseFindingNo ["0", "01"] `shouldBe` [Nothing, Nothing]
            map parseLine ["0", "01"] `shouldBe` [Nothing, Nothing]

        it "reads a location back" . hedgehog $ do
            location <- forAll genLocation
            tripping location locationText parseLocation

        it "reads a path with no line as the whole file" $
            fmap locationText (parseLocation "src/a.ts") `shouldBe` Just "src/a.ts"

        it "refuses a path that is empty or holds a space or a colon" $
            map (fmap pathText . parsePath) ["", "a b", "a:b", "a\x2028"]
                `shouldBe` [Nothing, Nothing, Nothing, Nothing]

        it "refuses a path that could end a code span or open HTML in the posted review" $
            map (fmap pathText . parsePath) ["a`<details>", "a`b", "a<b"]
                `shouldBe` [Nothing, Nothing, Nothing]

        it "refuses a location whose line is not a number from 1" $
            map parseLocation ["a.ts:0", "a.ts:x", ":3", "a.ts:"]
                `shouldBe` [Nothing, Nothing, Nothing, Nothing]

        it "reads a finding id back, hyphenated lanes and groups included" . hedgehog $ do
            fid <- forAll genFindingId
            tripping fid findingIdText parseFindingId

        it "spells a finding id as round, reviewer and number" $
            fmap findingIdText (parseFindingId "2.house-rules.3")
                `shouldBe` Just "2.house-rules.3"

        it "refuses a finding id with an unknown reviewer or a part missing" $
            map parseFindingId ["2.nobody.1", "2.blockers", "2.G0.1", "2.blockers.1.4"]
                `shouldBe` [Nothing, Nothing, Nothing, Nothing]

    describe "marker" $ do
        it "reads its id and round back" . hedgehog $ do
            (fid, posted) <- forAll ((,) <$> genFindingId <*> genRound)
            parseMarker (renderMarker fid posted) === Just (fid, posted)

        it "is spelled as the posted review carries it" $
            renderMarker (findingId "2.blockers.1") round2
                `shouldBe` "<!-- review:F2.blockers.1 round:2 -->"

        it "reads only the body's trailing marker, whatever the reviewer wrote above it"
            . hedgehog
            $ do
                (fid, posted) <- forAll ((,) <$> genFindingId <*> genRound)
                above <- forAll (Gen.list (Range.linear 0 4) genReviewText)
                let body = Text.unlines (map nonBlankText above <> ["", renderMarker fid posted, ""])
                parseMarker body === Just (fid, posted)

        it "reads no marker that is not on the last line" $
            parseMarker "<!-- review:F1.blockers.1 round:1 -->\nThe reviewer's last word."
                `shouldBe` Nothing

        it "reads no marker with text around it on its line" $
            parseMarker "See <!-- review:F1.blockers.1 round:1 -->" `shouldBe` Nothing

    describe "origin" $ do
        it "is this round for an id raised in it, else the round that raised it" $ do
            let raisedIn r = FindingId {round = r, reviewer = LaneId TestsLane, n = no 1}
            (origin round2 (raisedIn round2), origin round2 (raisedIn round1))
                `shouldBe` (ThisRound, Earlier round1)
  where
    round1 = round' 1
    round2 = round' 2
