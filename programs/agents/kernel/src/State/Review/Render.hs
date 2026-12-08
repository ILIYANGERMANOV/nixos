{- | The review as posted on the PR: a summary, verdict first, and an inline
comment for each finding a diff hunk can anchor. Every finding it shows ends
with its marker, so a later round reads its own threads back.

Markdown is CommonMark 0.31.2 with GitHub's extensions.
-}
module State.Review.Render (
    Hunk (..),
    Hunks,
    ReviewView (..),
    RenderedReview (..),
    InlineComment (..),
    Markdown,
    markdownText,
    render,
) where

import Data.Char (toLower)
import Data.Either (partitionEithers)
import Data.List (sortOn)
import Data.Map.Strict (Map)
import Data.Map.Strict qualified as Map
import Data.Ord (Down (..))
import Data.Set (Set)
import Data.Set qualified as Set
import Data.Text (Text)
import Data.Text qualified as Text
import Numeric.Natural (Natural)
import State.Category.Fuel (Fuel, fuelLabel)
import State.Requirement.Id (RequirementId, requirementIdText)
import State.Review.Finding (
    Decision (..),
    DropReason (..),
    Finding (..),
    FindingId,
    Line,
    Location (..),
    MergeVerdict (..),
    NewReason (..),
    Origin (..),
    Path,
    Round,
    Severity,
    lane,
    lineNumber,
    locationText,
    mergeVerdict,
    origin,
    pathText,
    renderMarker,
    roundText,
    severityText,
 )
import State.Review.Reviewer (ReviewerId, reviewerIdText)
import State.Show (tshow)
import State.Step.Artifact (
    Judgement (..),
    NonBlank,
    judgementLabel,
    nonBlankText,
 )

{- | One hunk's new (right) side, from its @\@\@ -a,b +start,count \@\@@
header in the GNU diffutils unified format: lines @start@ to
@start + count - 1@. A count of 0, a deletion alone, holds no line.
-}
data Hunk = Hunk {start :: Natural, count :: Natural}
    deriving stock (Eq, Show)

-- | The diff's hunks by file. A file with none, or not in the map, anchors no comment.
type Hunks = Map Path [Hunk]

{- | What the posted review shows, and nothing more: the run's facts, the
lead's assessment and the findings of this round and earlier ones, each
with the lead's decision. The counts the summary shows derive from these.
-}
data ReviewView = ReviewView
    { round :: Round
    , fuel :: Fuel
    , run :: Text
    , shards :: Natural
    , reviewers :: Natural
    , assessment :: NonBlank
    , findings :: [(Finding FindingId, Decision)]
    , requirements :: Map RequirementId (Judgement, NonBlank)
    , checked :: Map ReviewerId (Set Path)
    -- ^ The files each aspect's reviewers read.
    , skipped :: [Path]
    -- ^ The generated files no reviewer read.
    }
    deriving stock (Eq, Show)

data RenderedReview = RenderedReview
    { summary :: Markdown
    , inline :: [InlineComment]
    }
    deriving stock (Eq, Show)

-- | A comment on one line of the diff's new (right) side.
data InlineComment = InlineComment {path :: Path, line :: Line, body :: Markdown}
    deriving stock (Eq, Show)

-- | Text to post as GitHub Markdown, built here alone.
newtype Markdown = Markdown Text
    deriving stock (Eq, Show)

markdownText :: Markdown -> Text
markdownText (Markdown text) = text

-- | A kept finding with the severity the lead kept it at.
type Kept = (Finding FindingId, Severity)

{- | The summary and the inline comments. A kept finding of this round on a
line inside a hunk becomes an inline comment; every other kept finding is a
summary bullet, since one bad anchor makes GitHub refuse the whole review.
-}
render :: Hunks -> ReviewView -> RenderedReview
render hunks view =
    RenderedReview
        { summary = Markdown (summaryOf view (length anchored) listed)
        , inline =
            [ InlineComment {path, line, body = Markdown (inlineBody view.round kept)}
            | (path, line, kept) <- anchored
            ]
        }
  where
    (anchored, listed) =
        partitionEithers
            [ place (finding, severity)
            | (finding, Kept severity) <- view.findings
            ]
    place kept@(finding, _) = case (origin view.round finding.id, finding.location) of
        (ThisRound, AtLine path line)
            | inHunks hunks path line -> Left (path, line, kept)
        _ -> Right kept

inHunks :: Hunks -> Path -> Line -> Bool
inHunks hunks path line = any holds (Map.findWithDefault [] path hunks)
  where
    holds hunk = hunk.start <= at && at < hunk.start + hunk.count
    at = lineNumber line

-- | The summary bullets show at most this many findings; the rest collapse.
visibleBullets :: Int
visibleBullets = 5

summaryOf :: ReviewView -> Int -> [Kept] -> Text
summaryOf view comments listed =
    Text.intercalate "\n\n" $
        [verdictHeading verdict, reviewerText view.assessment]
            <> findingsPart
            <> [coverageLine view]
            <> concat
                [ [collapsed "What I checked" (map checkedLine (Map.toList view.checked))]
                , [ collapsed
                        ( "Not checked: "
                            <> counted (length view.skipped) "generated file" "generated files"
                        )
                        ["- " <> codeSpan (pathText path) | path <- view.skipped]
                  | not (null view.skipped)
                  ]
                , sinceLastReview earlier
                , dropped new
                , requirementsBlock view.requirements
                , [collapsed "How this review ran" [howItRan view]]
                ]
  where
    verdict = mergeVerdict (kept <> map snd listed)
    kept = [severity | (_, Kept severity) <- view.findings]
    (new, earlier) =
        partitionEithers
            [ case origin view.round finding.id of
                ThisRound -> Left decision
                Earlier _ -> Right decision
            | (finding, decision) <- view.findings
            ]
    bullets = map (bullet view.round) (sortOn (Down . snd) listed)
    (shown, more) = splitAt visibleBullets bullets
    findingsPart = case (kept, comments) of
        ([], _) -> ["I found nothing to change."]
        (_, 0) -> bulletList
        (_, _) ->
            ("I left " <> counted comments "comment" "comments" <> " on the diff.")
                : bulletList
    bulletList =
        [Text.intercalate "\n" shown | not (null shown)]
            <> [ collapsed (counted (length more) "more finding" "more findings") more
               | not (null more)
               ]

verdictHeading :: MergeVerdict -> Text
verdictHeading = \case
    DontMerge -> "## 🔴 Don't merge"
    ChangesNeeded -> "## ⚠️ Changes needed"
    Mergeable -> "## ✅ Mergeable"

{- | A summary bullet, and its marker on the line below as an HTML block in
the list item, so a reader finds each marker on a line of its own.
-}
bullet :: Round -> Kept -> Text
bullet posted (finding, severity) =
    "- **"
        <> severityText severity
        <> "** - "
        <> again
        <> reviewerText finding.title
        <> " "
        <> codeSpan (locationText finding.location)
        <> "\n  "
        <> renderMarker finding.id posted
  where
    again = case origin posted finding.id of
        ThisRound -> ""
        Earlier _ -> "Raised again: "

inlineBody :: Round -> Kept -> Text
inlineBody posted (finding, severity) =
    Text.intercalate
        "\n\n"
        [ "**" <> severityText severity <> "** - " <> reviewerIdText (lane finding)
        , "**" <> reviewerText finding.title <> "**"
        , reviewerText finding.why
        , "**Fix:** " <> reviewerText finding.fix
        , renderMarker finding.id posted
        ]
        <> "\n"

coverageLine :: ReviewView -> Text
coverageLine view =
    "Read "
        <> counted
            (Set.size (Set.unions (Map.elems view.checked)))
            "changed file"
            "changed files"
        <> " for "
        <> counted (Map.size view.checked) "aspect" "aspects"
        <> "."
        <> case view.skipped of
            [] -> ""
            skipped ->
                " Skipped "
                    <> counted (length skipped) "generated file" "generated files"
                    <> "."

checkedLine :: (ReviewerId, Set Path) -> Text
checkedLine (aspect, files) =
    "- " <> reviewerIdText aspect <> ": " <> counted (Set.size files) "file" "files"

-- | The earlier findings' fate this round: raised again, fixed or withdrawn.
sinceLastReview :: [Decision] -> [Text]
sinceLastReview decisions = case tallies of
    [] -> []
    _ ->
        [ collapsed
            ( "Since last review: "
                <> Text.intercalate ", " [tshow n <> " " <> label | (label, n) <- tallies]
            )
            ["- " <> sentenceCase label <> ": " <> tshow n | (label, n) <- tallies]
        ]
  where
    fates = map fateOf decisions
    tallies =
        nonZero
            [ (fateText fate, length (filter (== fate) fates))
            | fate <- [minBound .. maxBound]
            ]

-- | What became of an earlier finding this round.
data Fate = RaisedAgain | FixedSince | Withdrawn
    deriving stock (Eq, Enum, Bounded)

fateOf :: Decision -> Fate
fateOf = \case
    Kept _ -> RaisedAgain
    Dropped Fixed -> FixedSince
    Dropped Refuted -> Withdrawn
    Dropped (Rejected _) -> Withdrawn

fateText :: Fate -> Text
fateText = \case
    RaisedAgain -> "raised again"
    FixedSince -> "fixed"
    Withdrawn -> "withdrawn"

-- | This round's findings the lead dropped, counted by reason.
dropped :: [Decision] -> [Text]
dropped decisions = case reasons of
    [] -> []
    _ ->
        [ collapsed
            ("Dropped: " <> counted (length reasons) "finding" "findings")
            [ "- " <> dropReasonText reason <> ": " <> tshow n
            | (reason, n) <-
                nonZero [(reason, length (filter (== reason) reasons)) | reason <- allReasons]
            ]
        ]
  where
    reasons = [reason | Dropped reason <- decisions]
    allReasons = map Rejected [minBound .. maxBound] <> [Fixed, Refuted]

dropReasonText :: DropReason -> Text
dropReasonText = \case
    Rejected NotReproduced -> "Not reproduced"
    Rejected Duplicate -> "Duplicate"
    Rejected OutOfScope -> "Out of scope"
    Rejected NoRule -> "No rule behind it"
    Fixed -> "Fixed"
    Refuted -> "Refuted"

requirementsBlock :: Map RequirementId (Judgement, NonBlank) -> [Text]
requirementsBlock requirements
    | Map.null requirements = []
    | otherwise =
        [ collapsed
            ( "Requirements: "
                <> Text.intercalate
                    ", "
                    [tshow n <> " " <> Text.toLower (judgementLabel j) | (j, n) <- tallies]
            )
            [ "- "
                <> requirementIdText rid
                <> " "
                <> judgementLabel judgement
                <> ": "
                <> reviewerText why
            | (rid, (judgement, why)) <- Map.toList requirements
            ]
        ]
  where
    judgements = map fst (Map.elems requirements)
    tallies =
        nonZero [(j, length (filter (== j) judgements)) | j <- [minBound .. maxBound]]

howItRan :: ReviewView -> Text
howItRan view =
    Text.intercalate
        " · "
        [ "Round " <> roundText view.round
        , "Fuel " <> fuelLabel view.fuel
        , counted' view.shards "shard" "shards"
        , counted' view.reviewers "reviewer" "reviewers"
        , "run " <> codeSpan view.run
        ]
  where
    counted' n = counted (fromIntegral n)

sentenceCase :: Text -> Text
sentenceCase label = Text.toUpper (Text.take 1 label) <> Text.drop 1 label

nonZero :: [(a, Int)] -> [(a, Int)]
nonZero = filter ((> 0) . snd)

counted :: Int -> Text -> Text -> Text
counted n one many = tshow n <> " " <> if n == 1 then one else many

{- | A collapsed block. The blank lines after @</summary>@ and before
@</details>@ end the HTML block, so the body between reads as Markdown
(CommonMark 0.31.2 §4.6).
-}
collapsed :: Text -> [Text] -> Text
collapsed title body =
    "<details><summary>"
        <> title
        <> "</summary>\n\n"
        <> Text.intercalate "\n" body
        <> "\n\n</details>"

{- | A path or a run id in a code span. Trap: one holding a backtick would end
the span early; a repository path or run id with one is rare enough to skip.
-}
codeSpan :: Text -> Text
codeSpan text = "`" <> text <> "`"

{- | Reviewer or lead text, made safe to post: it can neither open a comment
nor close one, so it cannot forge or hide a marker, nor open or close a
collapsed block, and a line it starts can open no code fence or HTML block
that would swallow the rest (CommonMark 0.31.2 §4.5, §4.6). The text is one
line, as 'NonBlank' holds it. Trap: an escaped @<!--@ inside a code span
shows as @&lt;!--@. Mentions are posted as written.
-}
reviewerText :: NonBlank -> Text
reviewerText =
    leading . Text.replace "-->" "--&gt;" . openers . Text.stripStart . nonBlankText
  where
    openers text = case Text.splitOn "<" text of
        first : rest ->
            first <> foldMap (\part -> (if opens part then "&lt;" else "<") <> part) rest
        [] -> text
    opens part = any (`Text.isPrefixOf` Text.map toLower part) ["!--", "details", "/details"]
    leading text
        | any (`Text.isPrefixOf` text) ["```", "~~~", "<"] = "\\" <> text
        | otherwise = text
