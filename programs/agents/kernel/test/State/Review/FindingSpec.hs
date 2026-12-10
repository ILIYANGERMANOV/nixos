-- | The review domain's laws: the merge verdict's join and the text codecs' round trips.
module State.Review.FindingSpec (spec) where

import Data.Maybe (isNothing)
import Data.Text qualified as Text
import Hedgehog (Gen, assert, forAll, tripping, (===))
import Hedgehog.Gen qualified as Gen
import Hedgehog.Range qualified as Range
import State.Review.Finding (
    Finding (..),
    FindingId (..),
    Group (..),
    Location (..),
    Marker (..),
    MergeVerdict (..),
    Origin (..),
    Path,
    Severity (..),
    atLine,
    categoryLabel,
    cweIdFrom,
    cweIdText,
    findingIdText,
    fingerprint,
    fingerprintText,
    group,
    lineText,
    linesEnd,
    linesStart,
    locationPath,
    locationText,
    mergeVerdict,
    origin,
    parseCategoryLabel,
    parseCweId,
    parseFindingId,
    parseFindingNo,
    parseLine,
    parseLocation,
    parseMarker,
    parsePath,
    parseRound,
    parseSeverity,
    pathText,
    rangeEnd,
    readLocation,
    renderMarker,
    roundFrom,
    roundText,
    severityText,
    spanning,
 )
import State.Review.FindingGen (
    genFinding,
    genFindingId,
    genLine,
    genLocation,
    genMarker,
    genMergeVerdict,
    genPath,
    genReviewText,
    genReviewerId,
    genRound,
    genSeverity,
 )
import State.Review.Fixtures (
    findingAt,
    findingId,
    line,
    no,
    path,
    round',
    text,
 )
import State.Review.Reviewer (Lane (..), ReviewerId (..), ruleText)
import State.Step.Artifact (Judgement (..), NonBlank, nonBlankText)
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

        it "is Mergeable with nothing kept and nothing judged" $
            mergeVerdict [] [] `shouldBe` Mergeable

        it "is the worst kept severity's verdict" $
            map (\severity -> mergeVerdict [severity] []) [Nit, Minor, Major, Blocker]
                `shouldBe` [Mergeable, Mergeable, ChangesNeeded, DontMerge]

        it "is at least Changes needed with a requirement Not met" $
            map
                (\severity -> mergeVerdict [severity] [Met, NotMet])
                [Nit, Minor, Major, Blocker]
                `shouldBe` [ChangesNeeded, ChangesNeeded, ChangesNeeded, DontMerge]

        it "takes no verdict from a requirement Met or Unverified" . hedgehog $ do
            kept <- forAll (Gen.list (Range.linear 0 8) genSeverity)
            judged <- forAll (Gen.list (Range.linear 0 4) (Gen.element [Met, Unverified]))
            mergeVerdict kept judged === mergeVerdict kept []

        it "never gets better when a finding is kept" . hedgehog $ do
            kept <- forAll (Gen.list (Range.linear 0 8) genSeverity)
            judged <- forAll genJudgements
            added <- forAll genSeverity
            assert (mergeVerdict (added : kept) judged >= mergeVerdict kept judged)

        it "never gets better when a requirement is judged" . hedgehog $ do
            kept <- forAll (Gen.list (Range.linear 0 8) genSeverity)
            judged <- forAll genJudgements
            added <- forAll Gen.enumBounded
            assert (mergeVerdict kept (added : judged) >= mergeVerdict kept judged)

        it "never gets worse when a finding is dropped or demoted" . hedgehog $ do
            before <- forAll (Gen.list (Range.linear 0 4) genSeverity)
            changed <- forAll genSeverity
            after <- forAll (Gen.list (Range.linear 0 4) genSeverity)
            lower <- forAll (Gen.element [minBound .. changed])
            judged <- forAll genJudgements
            let verdict kept = mergeVerdict kept judged
            assert (verdict (before <> after) <= verdict (before <> [changed] <> after))
            assert
                ( verdict (before <> [lower] <> after)
                    <= verdict (before <> [changed] <> after)
                )

    describe "Category" $ do
        it "groups correctness, efficiency and evolvability by the category's case" $
            map group [minBound .. maxBound]
                `shouldBe` [ Correctness
                           , Correctness
                           , Correctness
                           , Correctness
                           , Efficiency
                           , Evolvability
                           , Evolvability
                           , Evolvability
                           , Evolvability
                           ]

        it "reads a category's label back as its case" . hedgehog $ do
            category <- forAll Gen.enumBounded
            parseCategoryLabel (categoryLabel category) === Just category

        it "reads no category from a label in another case" $
            parseCategoryLabel "data integrity" `shouldBe` Nothing

        it "reads a CWE id back" . hedgehog $ do
            n <- forAll (Gen.integral (Range.linear 1 2000))
            fmap cweIdText (cweIdFrom n) === Just ("CWE-" <> Text.pack (show n))
            (cweIdFrom n >>= parseCweId . cweIdText) === cweIdFrom n

        it "refuses CWE 0, a leading zero and a bare number" $
            map parseCweId ["CWE-0", "CWE-079", "79"] `shouldBe` [Nothing, Nothing, Nothing]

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

        it "reads a location back leniently, a range included" . hedgehog $ do
            location <- forAll genLocation
            tripping location locationText readLocation

        it "reads a location of one line or none back strictly" . hedgehog $ do
            location <- forAll (Gen.filter oneLineAtMost genLocation)
            tripping location locationText parseLocation

        it "reads a path with no line as the whole file" $
            fmap locationText (parseLocation "src/a.ts") `shouldBe` Just "src/a.ts"

        it "spans the same lines whichever end comes first" . hedgehog $ do
            (a, b) <- forAll ((,) <$> genLine <*> genLine)
            spanning a b === spanning b a

        it "reads each way a reviewer spells a place as the one it means" . hedgehog $ do
            location <- forAll genLocation
            spelled <- forAll (Gen.element (spellings location))
            readLocation spelled === Just location

        it "reads a reviewer's place leniently" $
            map
                (fmap locationText . readLocation)
                [ "a.ts:64-72"
                , "a.ts:72-64"
                , "a.ts:4-4"
                , "a.ts:64–72"
                , "a.ts#L64-L72"
                , "a.ts#L64-72"
                , "a.ts#L7"
                , "`a.ts:7`"
                , "a#b.ts"
                , "a.ts:0"
                , "a.ts:x"
                , "a.ts:12:5"
                , "a.ts:3-"
                , "a.ts:"
                ]
                `shouldBe` map
                    Just
                    [ "a.ts:64-72"
                    , "a.ts:64-72"
                    , "a.ts:4"
                    , "a.ts:64-72"
                    , "a.ts:64-72"
                    , "a.ts:64-72"
                    , "a.ts:7"
                    , "a.ts:7"
                    , "a#b.ts"
                    , "a.ts"
                    , "a.ts"
                    , "a.ts"
                    , "a.ts"
                    , "a.ts"
                    ]

        it "reads no place from text with no path" $
            map readLocation [":3", "", "``", "#L3", "a b:3"]
                `shouldBe` [Nothing, Nothing, Nothing, Nothing, Nothing]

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
        it "reads a finding's or a summary's marker back" . hedgehog $ do
            marker <- forAll genMarker
            parseMarker (renderMarker marker) === Just marker

        it "is spelled as the posted review carries it" $
            map
                renderMarker
                [FindingMarker (findingId "2.blockers.1") round2, SummaryMarker round2]
                `shouldBe` [ "<!-- review:F2.blockers.1 round:2 -->"
                           , "<!-- review:summary round:2 -->"
                           ]

        it "reads only the body's trailing marker, whatever the reviewer wrote above it"
            . hedgehog
            $ do
                marker <- forAll genMarker
                above <- forAll (Gen.list (Range.linear 0 4) genReviewText)
                let body = Text.unlines (map nonBlankText above <> ["", renderMarker marker, ""])
                parseMarker body === Just marker

        it "reads no marker that is not on the last line" $
            parseMarker "<!-- review:F1.blockers.1 round:1 -->\nThe reviewer's last word."
                `shouldBe` Nothing

        it "reads no marker with text around it on its line" $
            parseMarker "See <!-- review:F1.blockers.1 round:1 -->" `shouldBe` Nothing

        it "reads no marker of an unknown subject" $
            map
                parseMarker
                ["<!-- review:Summary round:1 -->", "<!-- review:summary round:0 -->"]
                `shouldBe` [Nothing, Nothing]

    describe "fingerprint" $ do
        it "is the same across rounds whatever the id, line, severity, why or fix"
            . hedgehog
            $ do
                finding <- forAll (genFinding genFindingId genLocation)
                other <- forAll (genFinding genFindingId genLocation)
                reviewer <- forAll (sameRule finding.id.reviewer)
                title <- forAll (respelled finding.title)
                let again =
                        other
                            { id = other.id {reviewer}
                            , location = atPath (locationPath finding.location) other.location
                            , title
                            }
                fingerprint again === fingerprint finding

        it "differs when the path, the rule or the title differs" . hedgehog $ do
            finding <- forAll (genFinding genFindingId genLocation)
            path' <- forAll (Gen.filter (/= locationPath finding.location) genPath)
            reviewer <- forAll (otherRule finding.id.reviewer)
            let moved = finding {location = atPath path' finding.location}
                ruled = finding {id = finding.id {reviewer}}
                retitled = finding {title = text (nonBlankText finding.title <> " also")}
            assert (all ((/= fingerprint finding) . fingerprint) [moved, ruled, retitled])

        it "is the SHA-256 of path, rule and folded title joined by NUL, frozen as v1" $
            fingerprintText
                ( fingerprint
                    (findingAt "2.G3.1" (atLine (path "src/a.ts") (line 4)) Major)
                        { title = text "  Leaks   the KEY "
                        }
                )
                -- printf 'src/a.ts\0requirements\0leaks the key' | sha256sum
                `shouldBe` "179db7f084faf9fb7285330019382de87911456b893e77d247c6f1dfda8421bd"

    describe "origin" $ do
        it "is this round for an id raised in it, else the round that raised it" $ do
            let raisedIn r = FindingId {round = r, reviewer = LaneId TestsLane, n = no 1}
            (origin round2 (raisedIn round2), origin round2 (raisedIn round1))
                `shouldBe` (ThisRound, Earlier round1)
  where
    round1 = round' 1
    round2 = round' 2

genJudgements :: Gen [Judgement]
genJudgements = Gen.list (Range.linear 0 4) Gen.enumBounded

-- | Another reviewer of the same rule: the lane itself, or any group.
sameRule :: ReviewerId -> Gen ReviewerId
sameRule = \case
    LaneId lane -> pure (LaneId lane)
    GroupId _ -> GroupId <$> Gen.integral (Range.linear 1 12)

-- | A reviewer of another rule.
otherRule :: ReviewerId -> Gen ReviewerId
otherRule reviewer = Gen.filter ((/= ruleText reviewer) . ruleText) genReviewerId

-- | The same title in other case and spacing: each word upper or lower, any run of blanks around it.
respelled :: NonBlank -> Gen NonBlank
respelled title = do
    words' <- traverse cased (Text.words (nonBlankText title))
    gaps <- traverse (const blanks) (() : map (const ()) words')
    pure (text (mconcat (zipWith (<>) gaps (words' <> [""]))))
  where
    cased word = Gen.element [word, Text.toUpper word, Text.toLower word]
    blanks = Gen.text (Range.linear 1 3) (Gen.element [' ', '\t'])

atPath :: Path -> Location -> Location
atPath to = \case
    InFile _ -> InFile to
    AtLines _ lines' -> AtLines to lines'

-- | A whole file, or one line of it: what the strict reader takes.
oneLineAtMost :: Location -> Bool
oneLineAtMost = \case
    InFile _ -> True
    AtLines _ lines' -> isNothing (rangeEnd lines')

{- | The ways a reviewer writes a place: as the kernel spells it, in
backticks, with an en dash, the ends swapped, or as a GitHub anchor.
-}
spellings :: Location -> [Text.Text]
spellings location = case location of
    InFile path' -> [pathText path', "`" <> pathText path' <> "`"]
    AtLines path' lines' ->
        [ locationText location
        , "`" <> locationText location <> "`"
        , pathText path' <> ":" <> joined "–" start end
        , pathText path' <> ":" <> joined "-" end start
        , pathText path' <> "#L" <> joined "-L" start end
        ]
      where
        start = lineText (linesStart lines')
        end = lineText (linesEnd lines')
        joined dash a b
            | a == b = a
            | otherwise = a <> dash <> b
