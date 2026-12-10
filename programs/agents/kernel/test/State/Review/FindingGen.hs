-- | Generators of the review domain: ids, places, findings and decisions.
module State.Review.FindingGen (
    genSeverity,
    genRound,
    genFindingNo,
    genLine,
    genLines,
    genPath,
    genLocation,
    genReviewerId,
    genFindingId,
    genConcernId,
    genReviewText,
    genReviewTextUpTo,
    genFinding,
    genFindingUpTo,
    genDecision,
    genCategory,
    requirementId,
    genDiscard,
    genMarker,
    genMergeVerdict,
    genShortfall,
) where

import Data.Maybe (fromMaybe)
import Data.Text (Text)
import Data.Text qualified as Text
import Hedgehog (Gen)
import Hedgehog.Gen qualified as Gen
import Hedgehog.Range qualified as Range
import Numeric.Natural (Natural)
import State.Requirement.Id (RequirementId, parseRequirementId)
import State.Review.Finding (
    Category (..),
    ConcernId (..),
    Coverage (..),
    CweId,
    Decision (..),
    Discard (..),
    DiscardReason (..),
    DropReason (..),
    Finding (..),
    FindingId (..),
    FindingNo,
    Line,
    Lines,
    Location (..),
    Marker (..),
    MergeVerdict,
    Path,
    Round,
    Severity,
    Shortfall (..),
    cweIdFrom,
    findingNoFrom,
    lineFrom,
    oneLine,
    parsePath,
    roundFrom,
    spanning,
 )
import State.Review.Reviewer (ReviewerId (..))
import State.Step.Artifact (NonBlank, knownNonBlank)

genSeverity :: Gen Severity
genSeverity = Gen.enumBounded

genMergeVerdict :: Gen MergeVerdict
genMergeVerdict = Gen.enumBounded

genShortfall :: Gen Shortfall
genShortfall =
    Gen.choice
        [ pure NoPlan
        , SlotFailed <$> genReviewerId
        , SlotUnsettled <$> genReviewerId
        , pure NoDiff
        , do
            total <- Gen.integral (Range.linear 1 50)
            read' <- Gen.integral (Range.linear 0 total)
            pure (LowCoverage (Coverage {read = read', total}))
        ]

genRound :: Gen Round
genRound = positiveOf roundFrom 1 9

genFindingNo :: Gen FindingNo
genFindingNo = positiveOf findingNoFrom 1 20

genLine :: Gen Line
genLine = positiveOf lineFrom 1 2000

positiveOf :: (Natural -> Maybe a) -> Natural -> Natural -> Gen a
positiveOf from low high =
    fromMaybe (error "a number from 1 is positive") . from
        <$> Gen.integral (Range.linear low high)

-- | A relative path of one to four parts, as a repository holds them.
genPath :: Gen Path
genPath = do
    parts <- Gen.list (Range.linear 1 4) (Gen.text (Range.linear 1 8) part)
    pure
        ( fromMaybe
            (error "a path's parts hold no space or colon")
            (parsePath (Text.intercalate "/" parts))
        )
  where
    part = Gen.frequency [(8, Gen.alphaNum), (1, Gen.element ['-', '_', '.'])]

-- | One line or more, either end first.
genLines :: Gen Lines
genLines = Gen.choice [oneLine <$> genLine, spanning <$> genLine <*> genLine]

genLocation :: Gen Location
genLocation = Gen.choice [InFile <$> genPath, AtLines <$> genPath <*> genLines]

-- | Every lane, hyphenated names included, or a requirement group.
genReviewerId :: Gen ReviewerId
genReviewerId =
    Gen.choice
        [LaneId <$> Gen.enumBounded, GroupId <$> Gen.integral (Range.linear 1 12)]

genFindingId :: Gen FindingId
genFindingId = FindingId <$> genRound <*> genReviewerId <*> genFindingNo

genConcernId :: Gen ConcernId
genConcernId = ConcernId <$> genRound <*> genReviewerId <*> genFindingNo

{- | One line of a reviewer's prose, words apart, with the Markdown and HTML a
reviewer may write, forged markers, link brackets, sentence ends and URLs
included, and mentions in every guise: escaped, as a character reference,
fullwidth, in a link, an autolink, emphasis, a code span or a tag. Reviewer
text is untrusted. Some words hold an escape's own result (@&lt;@, @--&gt;@,
a zero-width space after an at sign), which must read back whole too.
-}
genReviewText :: Gen NonBlank
genReviewText = genReviewTextUpTo 8

-- | 'genReviewText' of up to so many words.
genReviewTextUpTo :: Int -> Gen NonBlank
genReviewTextUpTo most = do
    words' <-
        Gen.list
            (Range.linear 1 most)
            (Gen.frequency [(4, plain), (1, Gen.element hostile)])
    pure
        (knownNonBlank (Text.unwords words'))
  where
    plain = Gen.text (Range.linear 1 10) Gen.alphaNum
    hostile :: [Text]
    hostile =
        [ "<!--"
        , "-->"
        , "<!-- review:F1.blockers.1 round:1 -->"
        , "</details>"
        , "<details>"
        , "```"
        , "~~~"
        , "<div>"
        , "**"
        , "|"
        , "@someone"
        , "@"
        , "##"
        , "\\"
        , "`"
        , "``"
        , "`@code`"
        , "["
        , "]"
        , "](x)"
        , "end."
        , "why?"
        , "https://x.io/@u"
        , "http://@u"
        , "<https://x.io/`>@u`"
        , "<b title=\"`\">@u`"
        , "\\@u"
        , "\\\\@u"
        , "&#64;u"
        , "&#x40;u"
        , "&commat;u"
        , "\\&#64;u"
        , "＠u"
        , "﹫u"
        , "[@u](https://x.io)"
        , "<https://x.io/@u>"
        , "<mailto:a@u.io>"
        , "a@u.io"
        , "*@u*"
        , "_@_u"
        , "**@**u"
        , "<span>@</span>u"
        , "<b>@u</b>"
        , "\\<div>"
        , "&lt;details"
        , "--&gt;"
        , "@&#8203;u"
        , "@\x200Bu"
        , "&\x200B"
        , "&amp;"
        , "·"
        ]

-- | A finding keyed by the id given, at the location given.
genFinding :: Gen i -> Gen Location -> Gen (Finding i)
genFinding = genFindingUpTo 8

-- | 'genFinding', its title, why and fix each of up to so many words.
genFindingUpTo :: Int -> Gen i -> Gen Location -> Gen (Finding i)
genFindingUpTo most genId genAt =
    Finding
        <$> genId
        <*> genAt
        <*> genSeverity
        <*> genReviewTextUpTo most
        <*> genReviewTextUpTo most
        <*> genReviewTextUpTo most

genMarker :: Gen Marker
genMarker =
    Gen.choice
        [FindingMarker <$> genFindingId <*> genRound, SummaryMarker <$> genRound]

genDecision :: Gen Decision
genDecision =
    Gen.choice
        [ Kept <$> genSeverity <*> genCategory
        , Dropped <$> Gen.choice [Discarded <$> genDiscard, pure Fixed, pure Refuted]
        ]

-- | Every category, with and without its optional data.
genCategory :: Gen Category
genCategory =
    Gen.choice
        [ Bug <$> Gen.enumBounded
        , Security <$> Gen.enumBounded <*> Gen.maybe genCweId
        , DataIntegrity <$> Gen.enumBounded
        , Requirement . requirementId <$> Gen.integral (Range.linear 1 20)
        , pure Performance
        , pure Design
        , Rule <$> genPath
        , pure Tests
        , pure Other
        ]

-- | @R<n>@, n from 1.
requirementId :: Natural -> RequirementId
requirementId n =
    fromMaybe
        (error "R<n> from 1 is an id")
        (parseRequirementId ("R" <> Text.pack (show n)))

genCweId :: Gen CweId
genCweId = positiveOf cweIdFrom 1 1500

-- | Every discard reason, with a note or none; reviewer text is untrusted, so is the lead's.
genDiscard :: Gen Discard
genDiscard =
    Discard
        <$> Gen.choice
            [ Duplicate <$> genFindingId
            , FalsePositive <$> genPath <*> genLine
            , pure OutsideDiff
            , Disputed <$> genReviewText
            ]
        <*> Gen.maybe genReviewText
