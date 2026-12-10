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
    verdictOf,
    Placement (..),
    placement,
    PostedBullet (..),
    parseBullets,
    parseInline,
) where

import Control.Monad (guard)
import Data.Char (toLower)
import Data.Either (partitionEithers)
import Data.Foldable (toList)
import Data.List (find, sortOn)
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
    Category,
    CategoryCase,
    Coverage (..),
    Decision (..),
    DropReason (..),
    Finding (..),
    FindingId,
    Lines,
    Location (..),
    Marker (..),
    MergeVerdict (..),
    Origin (..),
    Path,
    Round,
    Severity,
    Shortfall (..),
    Verdict (..),
    categoryCase,
    coveragePercent,
    dropReasonCase,
    dropReasonCaseLabel,
    lane,
    lineNumber,
    linesEnd,
    linesStart,
    linesText,
    locationPath,
    locationText,
    mergeVerdict,
    oneLine,
    origin,
    parseMarker,
    pathText,
    rangeEnd,
    readLocation,
    renderMarker,
    roundText,
    severityText,
    verdictFrom,
 )
import State.Review.Reviewer (ReviewerId, aspectText, reviewerIdText)
import State.Review.Skip (Skip (..), filterName)
import State.Show (tshow)
import State.Step.Artifact (
    Judgement (..),
    NonBlank,
    judgementLabel,
    nonBlankText,
    parseNonBlank,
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
    , assessment :: Maybe NonBlank
    -- ^ None when the lead handed back without one.
    , findings :: [(Finding FindingId, Decision)]
    , requirements :: Map RequirementId (Judgement, Maybe NonBlank)
    -- ^ Each requirement's verdict, and the reviewers' reason for it when they gave one.
    , checked :: Map ReviewerId (Set Path)
    -- ^ The diff's files each aspect's reviewers read: none read for context alone.
    , uncovered :: Map ReviewerId (Set Path)
    -- ^ The files each aspect's reviewers were assigned and left unread: no aspect with none.
    , skipped :: [(Path, Skip)]
    -- ^ The files out of the plan no reviewer read, and why each is.
    , filesRead :: Coverage
    -- ^ How many of the diff's files to review the reviewers read.
    , shortfalls :: [Shortfall]
    -- ^ Each way the review falls short of the data a verdict needs: none when its findings judge it.
    }
    deriving stock (Eq, Show)

data RenderedReview = RenderedReview
    { summary :: Markdown
    , inline :: [InlineComment]
    }
    deriving stock (Eq, Show)

{- | A comment on lines of the diff's new (right) side, one hunk holding them
all: GitHub's @start_line@ and @line@.
-}
data InlineComment = InlineComment {path :: Path, lines :: Lines, body :: Markdown}
    deriving stock (Eq, Show)

-- | Text to post as GitHub Markdown, built here alone.
newtype Markdown = Markdown Text
    deriving stock (Eq, Show)

markdownText :: Markdown -> Text
markdownText (Markdown text) = text

-- | A kept finding with the severity and category the lead kept it at.
data Kept = KeptFinding
    {finding :: Finding FindingId, severity :: Severity, category :: Category}

{- | The summary and the inline comments, each kept finding where
'placement' puts it. The summary ends with the round's marker, so a later
round counts this one even when it kept no finding.
-}
render :: Hunks -> ReviewView -> RenderedReview
render hunks view =
    RenderedReview
        { summary = Markdown (summaryOf view (length anchored) listed)
        , inline =
            [ InlineComment
                { path
                , lines = lines'
                , body = Markdown (inlineBody view.round kept)
                }
            | (path, lines', kept) <- anchored
            ]
        }
  where
    (anchored, listed) =
        partitionEithers
            [ case placement hunks view.round finding of
                Inline path lines' -> Left (path, lines', kept)
                InlineEnd path lines' -> Left (path, oneLine (linesEnd lines'), kept)
                Summary -> Right kept
            | (finding, Kept severity category) <- view.findings
            , let kept = KeptFinding finding severity category
            ]

{- | Where the posted review shows a kept finding: over its lines, on its
last line alone, or in the summary.
-}
data Placement = Inline Path Lines | InlineEnd Path Lines | Summary
    deriving stock (Eq, Show)

{- | A finding of this round goes inline over its lines when one hunk holds
them all, else on its last line when a hunk holds that one; every other kept
finding is a summary bullet, since one bad anchor makes GitHub refuse the
whole review. A range across hunks is never posted whole, as GitHub's rule
for one is unconfirmed.
-}
placement :: Hunks -> Round -> Finding FindingId -> Placement
placement hunks current finding = case (origin current finding.id, finding.location) of
    (ThisRound, AtLines path lines') ->
        case find (`holds` linesEnd lines') (Map.findWithDefault [] path hunks) of
            Just hunk
                | holds hunk (linesStart lines') -> Inline path lines'
                | otherwise -> InlineEnd path lines'
            Nothing -> Summary
    (ThisRound, InFile _) -> Summary
    (Earlier _, _) -> Summary
  where
    holds hunk line = hunk.start <= lineNumber line && lineNumber line < hunk.start + hunk.count

-- | The summary bullets show at most this many findings; the rest collapse.
visibleBullets :: Int
visibleBullets = 5

summaryOf :: ReviewView -> Int -> [Kept] -> Text
summaryOf view comments listed =
    Text.intercalate "\n\n" $
        (verdictPart verdict <> map reviewerText (toList view.assessment))
            <> findingsPart
            <> [coverageLine view]
            <> [uncoveredLine view.uncovered | not (Map.null view.uncovered)]
            <> concat
                [ [collapsed "What I checked" (map checkedLine (Map.toList view.checked))]
                , [ collapsed
                        ( "Not checked: "
                            <> counted (length view.skipped) "skipped file" "skipped files"
                        )
                        [ "- " <> codeSpan (pathText path) <> " (" <> skipShown why <> ")"
                        | (path, why) <- view.skipped
                        ]
                  | not (null view.skipped)
                  ]
                , sinceLastReview earlier
                , dropped new
                , requirementsBlock view.requirements
                , [collapsed "How this review ran" [howItRan view]]
                , [renderMarker (SummaryMarker view.round)]
                ]
  where
    verdict = verdictOf view
    kept = keptSeverities view
    (new, earlier) =
        partitionEithers
            [ case origin view.round finding.id of
                ThisRound -> Left decision
                Earlier _ -> Right decision
            | (finding, decision) <- view.findings
            ]
    bullets = map (bullet view.round) (sortOn keptOrder listed)
    (shown, more) = splitAt visibleBullets bullets
    findingsPart = case (kept, comments) of
        ([], _) -> [nothingKept verdict]
        (_, 0) -> bulletList
        (_, _) ->
            ("I left " <> counted comments "comment" "comments" <> " on the diff.")
                : bulletList
    bulletList =
        [Text.intercalate "\n" shown | not (null shown)]
            <> [ collapsed (counted (length more) "more finding" "more findings") more
               | not (null more)
               ]

{- | What the kept findings and the requirement verdicts say about merging,
or none while the review falls short ('verdictFrom').
-}
verdictOf :: ReviewView -> Verdict
verdictOf view =
    verdictFrom
        view.shortfalls
        (mergeVerdict (keptSeverities view) (fst <$> view.requirements))

keptSeverities :: ReviewView -> [Severity]
keptSeverities view = [severity | (_, Kept severity _) <- view.findings]

-- | Worst first, and within one severity bugs before style ('CategoryCase''s order).
keptOrder :: Kept -> (Down Severity, CategoryCase)
keptOrder kept = (Down kept.severity, categoryCase kept.category)

-- | The heading, and under an incomplete review each way it fell short.
verdictPart :: Verdict -> [Text]
verdictPart = \case
    Judged DontMerge -> ["## 🔴 Don't merge"]
    Judged ChangesNeeded -> ["## ⚠️ Changes needed"]
    Judged Mergeable -> ["## ✅ Mergeable"]
    Incomplete shortfalls ->
        [ "## ❓ Review incomplete"
        , Text.intercalate
            "\n"
            ( "This review gives no verdict: it lacks the data one needs."
                : map (("- " <>) . shortfallText) (toList shortfalls)
            )
        ]

shortfallText :: Shortfall -> Text
shortfallText = \case
    NoPlan -> "No plan: the review went past its plan step."
    SlotFailed reviewer ->
        aspectText reviewer
            <> " failed: its retries or successors ran out, and its files stay unread."
    SlotUnsettled reviewer -> aspectText reviewer <> " never handed back."
    NoDiff -> "No diff: the review went past gathering it, so no changed file was read."
    LowCoverage coverage ->
        "Read "
            <> tshow coverage.read
            <> " of "
            <> counted (fromIntegral coverage.total) "file" "files"
            <> " to review: a verdict needs "
            <> tshow coveragePercent
            <> "%."

-- | No kept finding: the review is clean only when judged.
nothingKept :: Verdict -> Text
nothingKept = \case
    Judged _ -> "I found nothing to change."
    Incomplete _ -> "I kept no finding in what I read."

{- | A summary bullet, and its marker on the line below as an HTML block in
the list item, so a reader finds each marker on a line of its own.
-}
bullet :: Round -> Kept -> Text
bullet posted KeptFinding {finding, severity} =
    "- **"
        <> severityText severity
        <> "** - "
        <> again
        <> reviewerText finding.title
        <> " "
        <> codeSpan (locationText finding.location)
        <> "\n  "
        <> renderMarker (FindingMarker finding.id posted)
  where
    again = case origin posted finding.id of
        ThisRound -> ""
        Earlier _ -> "Raised again: "

inlineBody :: Round -> Kept -> Text
inlineBody posted KeptFinding {finding, severity} =
    Text.intercalate
        "\n\n"
        [ "**"
            <> severityText severity
            <> "** - "
            <> reviewerIdText (lane finding)
            <> foldMap (rangeLabel <>) (rangeOf finding.location)
        , "**" <> reviewerText finding.title <> "**"
        , reviewerText finding.why
        , "**Fix:** " <> reviewerText finding.fix
        , renderMarker (FindingMarker finding.id posted)
        ]
        <> "\n"

{- | A range's lines as text, @64-72@, which an inline comment's heading
shows: 'State.Review.Gather' reads a thread's last line alone, so the range
reads back from the text.
-}
rangeOf :: Location -> Maybe Text
rangeOf = \case
    AtLines _ lines' -> linesText lines' <$ rangeEnd lines'
    InFile _ -> Nothing

rangeLabel :: Text
rangeLabel = " - lines "

-- | A summary bullet read back: all a 'bullet' shows of its finding.
data PostedBullet = PostedBullet
    { id :: FindingId
    , posted :: Round
    , severity :: Severity
    , title :: NonBlank
    , location :: Location
    }
    deriving stock (Eq, Show)

{- | Each marker on a line of its own in a posted summary, with the bullet on
the line above it read back, in order. A bullet that does not read back is
'Left' with both lines as posted. Reviewer text holds no marker, so every
marker is a bullet's.
-}
parseBullets :: Text -> [Either Text PostedBullet]
parseBullets summary =
    [ maybe (Left (above <> "\n" <> below)) Right (parseBullet fid posted above)
    | (above, below) <- zip lines' (drop 1 lines')
    , Just (FindingMarker fid posted) <- [parseMarker (Text.strip below)]
    ]
  where
    lines' = Text.lines summary

-- | 'bullet' undone.
parseBullet :: FindingId -> Round -> Text -> Maybe PostedBullet
parseBullet fid posted line = do
    rest <- Text.stripPrefix "- **" line
    let (named, afterSeverity) = Text.breakOn "** - " rest
    severity <- severityNamed named
    shown <- Text.stripPrefix "** - " afterSeverity >>= Text.stripSuffix "`"
    -- A location holds no space nor backtick ('parsePath'), so its span opens at the last " `".
    let (spaced, at) = Text.breakOnEnd " `" shown
    titled <- Text.stripSuffix " `" spaced >>= again
    title <- unescapeReviewerText titled
    location <- readLocation at
    pure PostedBullet {id = fid, posted, severity, title, location}
  where
    again = case origin posted fid of
        ThisRound -> Just
        Earlier _ -> Text.stripPrefix "Raised again: "

{- | An inline comment's body read back into its finding, at the location
the comment sits on or the range its heading shows in that file, with the
round that posted it: 'inlineBody' undone.
-}
parseInline :: Location -> Text -> Maybe (Finding FindingId, Round)
parseInline at body = case Text.splitOn "\n\n" (Text.strip body) of
    [heading, bold, why', fix', marker] -> do
        FindingMarker fid posted <- parseMarker marker
        (named, afterSeverity) <- Text.breakOn "** - " <$> Text.stripPrefix "**" heading
        severity <- severityNamed named
        let (laneShown, ranged) = Text.breakOn rangeLabel afterSeverity
        location <- case Text.stripPrefix rangeLabel ranged of
            Nothing -> Just at
            Just range -> readLocation (pathText (locationPath at) <> ":" <> range)
        title <-
            unescapeReviewerText =<< (Text.stripPrefix "**" bold >>= Text.stripSuffix "**")
        why <- unescapeReviewerText why'
        fix <- unescapeReviewerText =<< Text.stripPrefix "**Fix:** " fix'
        let finding = Finding {id = fid, location, severity, title, why, fix}
        guard (laneShown == "** - " <> reviewerIdText (lane finding))
        pure (finding, posted)
    _ -> Nothing

-- | A severity as 'severityText' spells it, exactly.
severityNamed :: Text -> Maybe Severity
severityNamed named = lookup named [(severityText s, s) | s <- [minBound .. maxBound]]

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
                    <> counted (length skipped) "file" "files"
                    <> " out of the plan"
                    <> "."

-- | @Left unread: 2 files for blockers, 1 file for tests.@
uncoveredLine :: Map ReviewerId (Set Path) -> Text
uncoveredLine uncovered =
    "Left unread: "
        <> Text.intercalate
            ", "
            [ counted (Set.size files) "file" "files" <> " for " <> aspectText aspect
            | (aspect, files) <- Map.toList uncovered
            ]
        <> "."

checkedLine :: (ReviewerId, Set Path) -> Text
checkedLine (aspect, files) =
    "- " <> aspectText aspect <> ": " <> counted (Set.size files) "file" "files"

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
    tallies = [(fateText fate, n) | (fate, n) <- tally (map fateOf decisions)]

-- | What became of an earlier finding this round.
data Fate = RaisedAgain | FixedSince | Withdrawn
    deriving stock (Eq, Ord)

fateOf :: Decision -> Fate
fateOf = \case
    Kept _ _ -> RaisedAgain
    Dropped Fixed -> FixedSince
    Dropped Refuted -> Withdrawn
    Dropped (Discarded _) -> Withdrawn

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
            [ "- " <> dropReasonCaseLabel reason <> ": " <> tshow n
            | (reason, n) <- tally reasons
            ]
        ]
  where
    reasons = [dropReasonCase reason | Dropped reason <- decisions]

requirementsBlock :: Map RequirementId (Judgement, Maybe NonBlank) -> [Text]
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
                <> foldMap ((": " <>) . reviewerText) why
            | (rid, (judgement, why)) <- Map.toList requirements
            ]
        ]
  where
    tallies = tally (map fst (Map.elems requirements))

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

-- | Each value that occurs, in its order, with how often it occurs.
tally :: (Ord a) => [a] -> [(a, Int)]
tally = Map.toList . Map.fromListWith (+) . map (,1)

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

{- | A path or a run id in a code span, as written: neither holds a backtick
to end the span early. 'parsePath' refuses one, and the kernel mints a run id
as hex digits alone.
-}
codeSpan :: Text -> Text
codeSpan text = "`" <> text <> "`"

-- | Why a file is out of the plan, the lead's reason made safe to post.
skipShown :: Skip -> Text
skipShown = \case
    Filtered kind -> filterName kind
    Deferred why -> "deferred: " <> reviewerText why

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
    leading text
        | startsBlock text = "\\" <> text
        | otherwise = text

{- | 'reviewerText' undone, each step in reverse order. Not quite its inverse:
text that held an escape's result as written (@&lt;details@, @--&gt;@, or a
leading @\\<@) or leading spaces reads back changed. Reviewers write neither
in practice, so the cost of a lossless escape is not worth it.
-}
unescapeReviewerText :: Text -> Maybe NonBlank
unescapeReviewerText =
    parseNonBlank . openers . Text.replace "--&gt;" "-->" . leading
  where
    leading text = case Text.stripPrefix "\\" text of
        Just rest | startsBlock rest -> rest
        _ -> text
    openers text = case Text.splitOn "&lt;" text of
        first : rest ->
            first <> foldMap (\part -> (if opens part then "<" else "&lt;") <> part) rest
        [] -> text

-- | Whether a line starting with the text opens a code fence or an HTML block.
startsBlock :: Text -> Bool
startsBlock text = any (`Text.isPrefixOf` text) ["```", "~~~", "<"]

-- | Whether text after a @<@ opens or closes a comment or a collapsed block.
opens :: Text -> Bool
opens part = any (`Text.isPrefixOf` Text.map toLower part) ["!--", "details", "/details"]
