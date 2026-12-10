{- | The review as posted on the PR: a summary, verdict first, and an inline
comment for each finding a diff hunk can anchor. Every finding it shows ends
with its location and its marker, so a later round reads its own threads
back.

Markdown is CommonMark 0.31.2 with GitHub's extensions.
-}
module State.Review.Render (
    Hunk (..),
    Hunks,
    ReviewView (..),
    RunFacts (..),
    Tokens (..),
    RenderedReview (..),
    InlineComment (..),
    Markdown,
    markdownText,
    render,
    verdictOf,
    Kept (..),
    Placement (..),
    placement,
    PostedBullet (..),
    parseBullets,
    parseInline,
    parseHeader,
    Part (..),
    Fold (..),
    fitParts,
    partsText,
    bodyLimit,
    bodyBytes,
) where

import Control.Monad (guard)
import Data.Bifunctor (first)
import Data.ByteString qualified as ByteString
import Data.Char (isSpace, toLower)
import Data.Foldable (toList)
import Data.List (find, partition, sortOn)
import Data.List.NonEmpty qualified as NonEmpty
import Data.Map.Strict (Map)
import Data.Map.Strict qualified as Map
import Data.Maybe (fromMaybe)
import Data.Ord (Down (..))
import Data.Set (Set)
import Data.Set qualified as Set
import Data.Text (Text)
import Data.Text qualified as Text
import Data.Text.Encoding (encodeUtf8)
import Data.Time (NominalDiffTime)
import Network.URI (escapeURIString, isUnreserved, unEscapeString)
import Numeric.Natural (Natural)
import State.Artifact (sha256Of, sha256Text)
import State.Category.Fuel (Fuel, fuelLabel, parseByName)
import State.Requirement.Id (RequirementId, requirementIdText)
import State.Review.Finding (
    Category (..),
    CategoryCase (..),
    Confidence (..),
    Coverage (..),
    Decision (..),
    Discard (..),
    DiscardReason (..),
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
    Severity (..),
    Shortfall (..),
    Verdict (..),
    categoryCase,
    categoryConfidence,
    categoryLabel,
    coveragePercent,
    dropReasonCase,
    dropReasonCaseLabel,
    firstRound,
    judgementVerdict,
    lineNumber,
    lineText,
    linesEnd,
    linesStart,
    linesText,
    locationPath,
    locationText,
    mergeVerdict,
    oneLine,
    origin,
    parseMarker,
    parsePath,
    pathText,
    rangeEnd,
    readLines,
    renderMarker,
    roundText,
    severityText,
    severityVerdict,
    verdictFrom,
 )
import State.Review.Handback (Concern, concernItems)
import State.Review.Reviewer (ReviewerId)
import State.Review.Skip (Skip (..), filterName)
import State.Show (tshow)
import State.Step.Artifact (
    Judgement (..),
    NonBlank,
    Url,
    judgementLabel,
    knownNonBlank,
    nonBlankText,
    parseNonBlank,
    urlText,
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
    , pr :: Url
    -- ^ The PR under review, whose diff the summary's bullets link into.
    , fuel :: Fuel
    , ran :: RunFacts
    , assessment :: Maybe NonBlank
    -- ^ None when the lead handed back without one.
    , findings :: [(Finding FindingId, Decision)]
    , discardedConcerns :: [(Concern, Discard)]
    -- ^ The reviewers' concerns the lead discarded, each with its reason.
    , requirements :: Map RequirementId (Judgement, Maybe NonBlank)
    -- ^ Each requirement's verdict, and the reviewers' reason for it when they gave one.
    , checked :: Map ReviewerId (Set Path)
    -- ^ The diff's files each aspect's reviewers read: none read for context alone.
    , uncovered :: Map ReviewerId (Set Path)
    -- ^ The files each aspect's reviewers were assigned and left unread: no aspect with none.
    , toCover :: Set Path
    -- ^ The diff's files the review's coverage counts, as 'filesRead' does.
    , skipped :: [(Path, Skip)]
    -- ^ The files out of the plan no reviewer read, and why each is.
    , filesRead :: Coverage
    -- ^ How many of the diff's files to review the reviewers read.
    , shortfalls :: [Shortfall]
    -- ^ Each way the review falls short of the data a verdict needs: none when its findings judge it.
    }
    deriving stock (Eq, Show)

{- | How the run went, from its log: each reviewer the lead spawned with the
names of the models its spawns asked for, none when they named none (each
name free text a model wrote, so posted escaped); the time from its first
event to its last; and the reviewers' tokens, none unless every reviewer
span reported both counts. The lead's own tokens are never logged.
-}
data RunFacts = RunFacts
    { reviewers :: Map ReviewerId (Set NonBlank)
    , wallTime :: NominalDiffTime
    , reviewerTokens :: Maybe Tokens
    }
    deriving stock (Eq, Show)

{- | Tokens summed over spans: @input@ includes the cached ones, as
OpenTelemetry's @gen_ai.usage.input_tokens@ does; @cached@ is the part of
it read from a cache (@gen_ai.usage.cache_read.input_tokens@), none unless
every span reported it.
-}
data Tokens = Tokens {input :: Natural, cached :: Maybe Natural, output :: Natural}
    deriving stock (Eq, Show)

data RenderedReview = RenderedReview
    { summary :: Markdown
    , inline :: [InlineComment]
    , fallback :: Markdown
    {- ^ The summary to post alone when GitHub refuses the inline comments:
    each inline finding's bullet holds its comment's why and fix, collapsed.
    -}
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

{- | The summary and the inline comments, each within 'bodyLimit'. Every
kept finding is a summary bullet, a nit in the collapsed Nits; a finding of
this round 'placement' anchors is an inline comment too, unless its body
alone is over the limit. The summary ends with the round's marker, so a
later round counts this one even when it kept no finding. So does the
fallback, whose bullets read back as the summary's do.
-}
render :: Hunks -> ReviewView -> RenderedReview
render hunks view =
    RenderedReview
        { summary = fitted (const Nothing)
        , inline =
            [ comment
            | kept <- keptFindings view
            , Just comment <- [inlineComment hunks view.round kept]
            ]
        , fallback = fitted inlineDetail
        }
  where
    fitted detailOf = Markdown (partsText (fitParts bodyLimit (summaryParts detailOf view)))
    inlineDetail kept = case placement hunks view.round kept of
        Inline _ _ -> Just (collapsed detailTitle (commentDetail kept))
        InlineEnd _ _ -> Just (collapsed detailTitle (commentDetail kept))
        Summary -> Nothing

inlineComment :: Hunks -> Round -> Kept -> Maybe InlineComment
inlineComment hunks current kept = case placement hunks current kept of
    Inline path lines' -> Just (comment path lines')
    InlineEnd path lines' -> Just (comment path (oneLine (linesEnd lines')))
    Summary -> Nothing
  where
    comment path lines' =
        InlineComment {path, lines = lines', body = Markdown (inlineBody current kept)}

keptFindings :: ReviewView -> [Kept]
keptFindings view =
    [ KeptFinding finding severity category
    | (finding, Kept severity category) <- view.findings
    ]

{- | Where the posted review shows a kept finding: over its lines, on its
last line alone, or in the summary.
-}
data Placement = Inline Path Lines | InlineEnd Path Lines | Summary
    deriving stock (Eq, Show)

{- | Where 'anchored' puts a kept finding, or the summary alone when its inline
body is over 'bodyLimit'.
-}
placement :: Hunks -> Round -> Kept -> Placement
placement hunks current kept = case anchored hunks current kept.finding of
    Summary -> Summary
    onDiff
        | bodyBytes (inlineBody current kept) <= bodyLimit -> onDiff
        | otherwise -> Summary

{- | A finding of this round goes inline over its lines when one hunk holds
them all, else on its last line when a hunk holds that one; every other kept
finding is a summary bullet alone, since one bad anchor makes GitHub refuse
the whole review. A range across hunks is never posted whole, as GitHub's
rule for one is unconfirmed.
-}
anchored :: Hunks -> Round -> Finding FindingId -> Placement
anchored hunks current finding = case (origin current finding.id, finding.location) of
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

-- * The summary

-- | The summary bullets show at most this many findings; the rest collapse.
visibleBullets :: Int
visibleBullets = 5

{- | Verdict, impact and counts first, then the findings, then the collapsed
sections, the least needed last, as 'fitParts' drops from the end. Each
bullet ends with its finding's detail, if it has one.
-}
summaryParts :: (Kept -> Maybe Text) -> ReviewView -> [Part]
summaryParts detailOf view =
    [ Stays (verdictHeading verdict)
    , Stays
        ( impactOf
            verdict
            (keptSeverities view.findings)
            (map fst (Map.elems view.requirements))
        )
    ]
        <> [Stays (shortfallList missed) | Incomplete missed <- [verdict]]
        <> [ Stays (countsLine (length findings') (length nits) view.filesRead)
           , section Open shown
           , section (Collapsed (counted (length more) "more finding" "more findings")) more
           , section
                (Collapsed "What this PR does")
                (whatItDoes view.assessment view.requirements)
           , section (Collapsed "Why this verdict") legend
           , section (Collapsed (titled "Files not read" unread)) unread
           , section (Collapsed (titled "Outside the diff · Discarded" discards)) discards
           , section (Collapsed (titled "Nits" nits)) nits
           , section
                (Collapsed "Since last review")
                (sinceLastReview view.round view.findings)
           , section
                (Collapsed "How this review ran")
                (howItRan view.round view.fuel view.ran)
           , Stays (renderMarker (SummaryMarker view.round))
           ]
  where
    verdict = verdictOf view
    (nitsKept, findingsKept) =
        partition ((== Nit) . (.severity)) (sortOn keptOrder (keptFindings view))
    findings' = map detailed findingsKept
    nits = map detailed nitsKept
    detailed kept =
        bullet view.pr view.round kept
            <> foldMap (("\n\n" <>) . indented) (detailOf kept)
    (shown, more) = splitAt visibleBullets findings'
    unread = unreadFiles view.toCover view.checked view.skipped
    discards = discarded view.round view.findings view.discardedConcerns
    titled title items = title <> " (" <> tshow (length items) <> ")"

{- | What the kept findings and the requirement verdicts say about merging,
or none while the review falls short ('verdictFrom').
-}
verdictOf :: ReviewView -> Verdict
verdictOf view =
    verdictFrom
        view.shortfalls
        (mergeVerdict (keptSeverities view.findings) (fst <$> view.requirements))

keptSeverities :: [(Finding FindingId, Decision)] -> [Severity]
keptSeverities findings = [severity | (_, Kept severity _) <- findings]

-- | Worst first, and within one severity bugs before style ('CategoryCase''s order).
keptOrder :: Kept -> (Down Severity, CategoryCase)
keptOrder kept = (Down kept.severity, categoryCase kept.category)

verdictHeading :: Verdict -> Text
verdictHeading = \case
    Judged verdict -> "## " <> verdictEmoji verdict <> " " <> verdictTitle verdict
    Incomplete _ -> "## ❓ Review incomplete"

verdictEmoji :: MergeVerdict -> Text
verdictEmoji = \case
    DontMerge -> "🔴"
    ChangesNeeded -> "🟠"
    Mergeable -> "✅"

verdictTitle :: MergeVerdict -> Text
verdictTitle = \case
    DontMerge -> "Don't merge"
    ChangesNeeded -> "Changes needed"
    Mergeable -> "Mergeable"

{- | One sentence on what the verdict asks of the author, from its counts:
the kept findings' severities and the requirements' verdicts.
-}
impactOf :: Verdict -> [Severity] -> [Judgement] -> Text
impactOf verdict severities judgements = case verdict of
    Judged DontMerge ->
        counted (ofSeverity Blocker) "blocker" "blockers"
            <> " must be fixed before merge."
    Judged ChangesNeeded ->
        Text.intercalate
            ", and "
            ( [ counted (ofSeverity Major) "major finding" "major findings"
                    <> " should be fixed before merge"
              | ofSeverity Major > 0
              ]
                <> [ counted notMet "requirement is" "requirements are" <> " not met"
                   | notMet > 0
                   ]
            )
            <> "."
    Judged Mergeable -> case ofSeverity Minor + ofSeverity Nit of
        0 -> "Nothing to change was found."
        optional ->
            "Nothing blocks merge: "
                <> counted optional "finding is" "findings are"
                <> " optional."
    Incomplete _ -> "This review gives no verdict: it lacks the data one needs."
  where
    ofSeverity severity = length (filter (== severity) severities)
    notMet = length (filter (== NotMet) judgements)

{- | Each way the review fell short, in plain words: reviewers counted, never
named, since a lane id means nothing to the PR's author.
-}
shortfallList :: NonEmpty.NonEmpty Shortfall -> Text
shortfallList missed =
    Text.intercalate
        "\n"
        [ "- " <> shortfallText kind n | (kind, n) <- tally (map missedOf (toList missed))
        ]

-- | A 'Shortfall' without the reviewer it names, so a list counts them.
data Missed
    = Planless
    | FailedSlots
    | UnsettledSlots
    | Diffless
    | TooFewRead Coverage
    deriving stock (Eq, Ord)

missedOf :: Shortfall -> Missed
missedOf = \case
    NoPlan -> Planless
    SlotFailed _ -> FailedSlots
    SlotUnsettled _ -> UnsettledSlots
    NoDiff -> Diffless
    LowCoverage coverage -> TooFewRead coverage

shortfallText :: Missed -> Int -> Text
shortfallText kind n = case kind of
    Planless -> "The review skipped its plan step."
    FailedSlots ->
        counted n "reviewer" "reviewers"
            <> " failed, so "
            <> (if n == 1 then "its" else "their")
            <> " files stay unread."
    UnsettledSlots -> counted n "reviewer" "reviewers" <> " never handed back."
    Diffless -> "No diff was gathered, so no changed file was read."
    TooFewRead coverage ->
        "Read "
            <> readOf coverage
            <> " to review: a verdict needs "
            <> tshow coveragePercent
            <> "%."

-- | @**3 findings** · 1 nit · read 47 of 50 files@: deferred files count in the total.
countsLine :: Int -> Int -> Coverage -> Text
countsLine findings' nits coverage =
    Text.intercalate
        " · "
        ( ["**" <> counted findings' "finding" "findings" <> "**"]
            <> [counted nits "nit" "nits" | nits > 0]
            <> ["read " <> readOf coverage]
        )

-- | @47 of 50 files@.
readOf :: Coverage -> Text
readOf coverage =
    tshow coverage.read
        <> " of "
        <> counted (fromIntegral coverage.total) "file" "files"

{- | A summary bullet: its header, its title linking into the diff, then its
location and marker, each on a line of its own in the list item, so a
reader finds both ('parseBullets').
-}
bullet :: Url -> Round -> Kept -> Text
bullet pr posted kept =
    Text.intercalate
        "\n"
        [ "- " <> header kept.severity kept.category
        , "  ["
            <> linkText kept.finding.title
            <> "]("
            <> diffAnchor pr kept.finding.location
            <> ") · "
            <> tagText (origin posted kept.finding.id)
        , "  " <> locationMarker kept.finding.location
        , "  " <> renderMarker (FindingMarker kept.finding.id posted)
        ]

-- | Whether a kept finding is new this round or raised again.
tagText :: Origin -> Text
tagText = \case
    ThisRound -> fateText New
    Earlier _ -> fateText StillOpen

{- | The finding's place in the PR's Files tab: GitHub anchors a file at the
SHA-256 of its path, and lines of the new side at @R<n>@. Display alone,
never read back.
-}
diffAnchor :: Url -> Location -> Text
diffAnchor pr location =
    urlText pr
        <> "/files#diff-"
        <> sha256Text (sha256Of (encodeUtf8 (pathText (locationPath location))))
        <> case location of
            InFile _ -> ""
            AtLines _ lines' ->
                "R"
                    <> lineText (linesStart lines')
                    <> foldMap (("-R" <>) . lineText) (rangeEnd lines')

whatItDoes ::
    Maybe NonBlank -> Map RequirementId (Judgement, Maybe NonBlank) -> [Text]
whatItDoes assessment requirements =
    map reviewerText (toList assessment)
        <> [ "- "
                <> requirementIdText rid
                <> " "
                <> judgementLabel judgement
                <> foldMap ((": " <>) . reviewerText) why
           | (rid, (judgement, why)) <- Map.toList requirements
           ]

-- | What each severity and a requirement not met say about merging, worst first.
legend :: [Text]
legend =
    [ "- "
        <> severityLabel severity
        <> ": "
        <> Text.toLower (verdictTitle (severityVerdict severity))
    | severity <- reverse [minBound .. maxBound]
    ]
        <> [ "- A requirement not met: "
                <> Text.toLower (verdictTitle (judgementVerdict NotMet))
           , "- "
                <> Text.unwords
                    [ confidenceLabel confidence <> ": " <> confidenceMeaning confidence
                    | confidence <- [minBound .. maxBound]
                    ]
           , "- No verdict while a reviewer failed or the review read under "
                <> tshow coveragePercent
                <> "% of its files."
           ]

{- | The files to review no reviewer read: those the counts line leaves
unread ('toCover' less those read), then those out of the plan, each with
why. A lane given no shard of a plan is assigned no file, so the files read
alone tell what is left.
-}
unreadFiles :: Set Path -> Map ReviewerId (Set Path) -> [(Path, Skip)] -> [Text]
unreadFiles toCover checked skipped =
    [ "- " <> codeSpan (pathText file)
    | file <- Set.toAscList (Set.difference toCover (Set.unions (Map.elems checked)))
    , file `notElem` map fst skipped
    ]
        <> [ "- " <> codeSpan (pathText file) <> " (" <> skipShown why <> ")"
           | (file, why) <- skipped
           ]

-- | This round's findings and the concerns the lead discarded, each with why.
discarded ::
    Round -> [(Finding FindingId, Decision)] -> [(Concern, Discard)] -> [Text]
discarded current findings concerns =
    [ "- **"
        <> discardLabel discard
        <> "**: "
        <> reviewerText finding.title
        <> " "
        <> codeSpan (locationText finding.location)
        <> discardDetail discard
    | (finding, Dropped (Discarded discard)) <- findings
    , origin current finding.id == ThisRound
    ]
        <> [ "- **"
                <> discardLabel discard
                <> "**: a reviewer's note the review could not read"
                <> discardDetail discard
                <> "\n\n"
                <> indented
                    (collapsed "The note" (map (fenced . pingless) (toList (concernItems concern))))
           | (concern, discard) <- concerns
           ]

discardLabel :: Discard -> Text
discardLabel discard = dropReasonCaseLabel (dropReasonCase (Discarded discard))

discardDetail :: Discard -> Text
discardDetail discard =
    reasonDetail <> foldMap (\note -> " (" <> reviewerText note <> ")") discard.note
  where
    reasonDetail = case discard.reason of
        Duplicate _ -> ""
        FalsePositive file line ->
            ": " <> codeSpan (pathText file <> ":" <> lineText line) <> " shows otherwise"
        OutsideDiff -> ""
        Disputed why -> ": " <> reviewerText why

{- | Text as written, in a code fence longer than any backtick run in it, so
nothing in it closes the fence (CommonMark 0.31.2 §4.5). A lone CR ends a
line too (§2.1), so each becomes a line break 'indented' sees.
-}
fenced :: Text -> Text
fenced body =
    Text.intercalate "\n" ([fence] <> lines' <> [fence])
  where
    lines' = Text.lines (Text.replace "\r" "\n" (Text.replace "\r\n" "\n" body))
    fence = Text.replicate (max 3 (longestRun + 1)) "`"
    longestRun =
        maximum (0 : map Text.length (filter ("`" `Text.isPrefixOf`) (Text.group body)))

-- | The fate of each finding since the last round: new, still open, fixed or refuted.
sinceLastReview :: Round -> [(Finding FindingId, Decision)] -> [Text]
sinceLastReview current findings
    | current == firstRound = []
    | otherwise =
        [ "- " <> fateText fate <> ": " <> tshow n
        | (fate, n) <-
            tally
                [ fate
                | (finding, decision) <- findings
                , Just fate <- [fateOf (origin current finding.id) decision]
                ]
        ]

-- | What became of a finding this round, against the last.
data Fate = New | StillOpen | FixedSince | RefutedSince | DiscardedSince
    deriving stock (Eq, Ord)

-- | None for a new finding the lead discarded: the Discarded section lists it.
fateOf :: Origin -> Decision -> Maybe Fate
fateOf raised decision = case (raised, decision) of
    (ThisRound, Kept _ _) -> Just New
    (ThisRound, Dropped _) -> Nothing
    (Earlier _, Kept _ _) -> Just StillOpen
    (Earlier _, Dropped Fixed) -> Just FixedSince
    (Earlier _, Dropped Refuted) -> Just RefutedSince
    (Earlier _, Dropped (Discarded _)) -> Just DiscardedSince

fateText :: Fate -> Text
fateText = \case
    New -> "New"
    StillOpen -> "Still open"
    FixedSince -> "Fixed"
    RefutedSince -> "Refuted"
    DiscardedSince -> "Discarded"

{- | The round, fuel and wall time; how many reviewers ran on each model,
by count alone, as no reviewer id shows outside a marker; and their tokens
when known.
-}
howItRan :: Round -> Fuel -> RunFacts -> [Text]
howItRan round' fuel ran =
    [ Text.intercalate
        " · "
        [ "Round " <> roundText round'
        , "Fuel " <> fuelLabel fuel
        , durationText ran.wallTime
        ]
    , counted (Map.size ran.reviewers) "reviewer" "reviewers"
        <> case tally (concatMap modelsOf (Map.elems ran.reviewers)) of
            [] -> ""
            onModels ->
                ": "
                    <> Text.intercalate
                        " · "
                        [tshow n <> " on " <> reviewerText model | (model, n) <- onModels]
    ]
        <> [ "Reviewer tokens: "
                <> tshow tokens.input
                <> " in"
                <> foldMap (\cached -> " (" <> tshow cached <> " cached)") tokens.cached
                <> " · "
                <> tshow tokens.output
                <> " out"
           | Just tokens <- [ran.reviewerTokens]
           ]
  where
    -- A spawn that named no model ran on its harness's default.
    modelsOf models = case Set.toAscList models of
        [] -> [knownNonBlank "the default model"]
        named -> named

-- | Whole seconds, as @1h 2m 3s@: the hours and minutes from the first not zero.
durationText :: NominalDiffTime -> Text
durationText span' =
    Text.unwords
        [ tshow n <> unit
        | (n, unit) <-
            dropWhile ((== 0) . fst) [(hours, "h"), (minutes, "m")] <> [(seconds, "s")]
        ]
  where
    (minutesTotal, seconds) = (floor span' :: Integer) `divMod` 60
    (hours, minutes) = minutesTotal `divMod` 60

-- | Each value that occurs, in its order, with how often it occurs.
tally :: (Ord a) => [a] -> [(a, Int)]
tally = Map.toList . Map.fromListWith (+) . map (,1)

counted :: Int -> Text -> Text -> Text
counted n one many = tshow n <> " " <> if n == 1 then one else many

-- * Fitting

{- | GitHub's limit on one body, in UTF-8 bytes: it publishes none, and its
API refuses a longer one with "maximum is 65536 characters"
(https://github.com/mshick/add-pr-comment/issues/93). A byte bounds a code
point and a UTF-16 unit alike, so the unknown unit cannot overrun it.
-}
bodyLimit :: Int
bodyLimit = 65000

bodyBytes :: Text -> Int
bodyBytes = ByteString.length . encodeUtf8

{- | A piece of the summary before it is text: fixed, or a section of whole
items that 'fitParts' may drop, with how many it dropped.
-}
data Part
    = Stays Text
    | Section {fold :: Fold, items :: [Text], hidden :: Natural}
    deriving stock (Eq, Show)

-- | A section shown open, or collapsed under its title.
data Fold = Open | Collapsed Text
    deriving stock (Eq, Show)

section :: Fold -> [Text] -> Part
section fold items = Section {fold, items, hidden = 0}

{- | The parts as Markdown, a blank line between each: a section with no
item, shown or dropped, is left out.
-}
partsText :: [Part] -> Text
partsText parts = Text.intercalate "\n\n" (concatMap partText parts)
  where
    partText = \case
        Stays text -> [text]
        Section {items = [], hidden = 0} -> []
        Section {fold, items, hidden} ->
            [folded fold (items <> [tshow hidden <> " more not shown." | hidden > 0])]
    folded = \case
        Open -> Text.intercalate "\n\n"
        Collapsed title -> collapsed title

{- | The parts, with whole items dropped from the last section first until
their text is within the limit. Text is never cut, so no block, comment or
fence is left open. A part that 'Stays' always does.
-}
fitParts :: Int -> [Part] -> [Part]
fitParts limit parts
    | excess <= 0 = parts
    | otherwise = maybe parts (fitParts limit) (dropBytes excess parts)
  where
    excess = bodyBytes (partsText parts) - limit

{- | The parts less the fewest last items whose bytes, each with the blank
line before it, reach the excess; none when no section holds an item. Each
'N more not shown' line costs bytes back, so 'fitParts' measures again.
-}
dropBytes :: Int -> [Part] -> Maybe [Part]
dropBytes excess parts = do
    (item, rest) <- dropLast parts
    let saved = bodyBytes item + Text.length "\n\n"
    pure
        ( if saved >= excess
            then rest
            else fromMaybe rest (dropBytes (excess - saved) rest)
        )

-- | The last item of the last section holding one, and the parts without it.
dropLast :: [Part] -> Maybe (Text, [Part])
dropLast parts = fmap reverse <$> go (reverse parts)
  where
    go = \case
        [] -> Nothing
        part@(Stays _) : rest -> fmap (part :) <$> go rest
        part@Section {items, hidden} : rest -> case reverse items of
            item : kept -> Just (item, part {items = reverse kept, hidden = hidden + 1} : rest)
            [] -> fmap (part :) <$> go rest

{- | A collapsed block. The blank lines after @</summary>@ and before
@</details>@ end the HTML block, so the body between reads as Markdown
(CommonMark 0.31.2 §4.6).
-}
collapsed :: Text -> [Text] -> Text
collapsed title body =
    detailsOpening title
        <> "\n\n"
        <> Text.intercalate "\n\n" body
        <> "\n\n</details>"

{- | Text indented to a list item's content, so it stays in its bullet
(CommonMark 0.31.2 §5.2).
-}
indented :: Text -> Text
indented =
    Text.intercalate "\n"
        . map (\l -> if Text.null l then l else "  " <> l)
        . Text.lines

-- | The line a collapsed block opens with, its title shown.
detailsOpening :: Text -> Text
detailsOpening title = "<details><summary>" <> title <> "</summary>"

-- * The finding header

{- | @🟠 Major · 🐛 Bug · Confirmed@: the severity, the category, and the
confidence of a category that has one. 'parseHeader' reads it back.
-}
header :: Severity -> Category -> Text
header severity category =
    Text.intercalate
        " · "
        ( [severityLabel severity, categoryShown (categoryCase category)]
            <> map confidenceLabel (toList (categoryConfidence category))
        )

-- | 'header' undone, each field by its label exactly.
parseHeader :: Text -> Maybe (Severity, CategoryCase, Maybe Confidence)
parseHeader line = case Text.splitOn " · " line of
    [severity, kind] ->
        (,,)
            <$> parseByName severityLabel severity
            <*> parseByName categoryShown kind
            <*> pure Nothing
    [severity, kind, confidence] ->
        (,,)
            <$> parseByName severityLabel severity
            <*> parseByName categoryShown kind
            <*> (Just <$> parseByName confidenceLabel confidence)
    _ -> Nothing

severityLabel :: Severity -> Text
severityLabel severity = emoji <> " " <> severityText severity
  where
    emoji = case severity of
        Blocker -> "🔴"
        Major -> "🟠"
        Minor -> "🟡"
        Nit -> "⚪"

categoryShown :: CategoryCase -> Text
categoryShown kind = emoji <> " " <> categoryLabel kind
  where
    emoji = case kind of
        BugCase -> "🐛"
        SecurityCase -> "🔒"
        DataIntegrityCase -> "💾"
        RequirementCase -> "📋"
        PerformanceCase -> "⚡"
        DesignCase -> "📐"
        RuleCase -> "📏"
        TestsCase -> "🧪"
        OtherCase -> "💬"

confidenceLabel :: Confidence -> Text
confidenceLabel = \case
    Confirmed -> "Confirmed"
    Potential -> "Potential"

-- | What a confidence claims, as the legend states it: one sentence.
confidenceMeaning :: Confidence -> Text
confidenceMeaning = \case
    Confirmed -> "an input traced, by reading the code, to a wrong result."
    Potential ->
        "the code allows an input that can reach a failure, under a stated assumption."

-- * The inline comment

{- | The header, the title, the why's first sentence as the impact, the fix,
the rest of the why collapsed, then the location and the marker.
-}
inlineBody :: Round -> Kept -> Text
inlineBody posted kept =
    Text.intercalate
        "\n\n"
        ( [ header kept.severity kept.category
          , "**" <> reviewerText kept.finding.title <> "**"
          ]
            <> commentDetail kept
            <> [ locationMarker kept.finding.location
                    <> "\n"
                    <> renderMarker (FindingMarker kept.finding.id posted)
               ]
        )
        <> "\n"

-- | The impact, the fix and the rest of the why collapsed: all a bullet does not show.
commentDetail :: Kept -> [Text]
commentDetail kept =
    [ reviewerText impact
    , "**Fix:** " <> reviewerText kept.finding.fix
    ]
        <> [collapsed whyTitle [reviewerText more] | Just more <- [rest]]
  where
    (impact, rest) = firstSentence kept.finding.why

whyTitle :: Text
whyTitle = "Why this was flagged"

-- | The fallback's title for what an inline comment would have shown.
detailTitle :: Text
detailTitle = "Why and fix"

{- | The text's first sentence, and the rest when there is more: it ends at
the first @.@, @!@ or @?@ a space and more text follow. The two joined by
one space give the text back. A sentence end inside a code span splits it
too: rare, and only its look suffers.
-}
firstSentence :: NonBlank -> (NonBlank, Maybe NonBlank)
firstSentence text = case ends of
    at : _ ->
        ( knownNonBlank (Text.take (at + 1) raw)
        , Just (knownNonBlank (Text.drop (at + 2) raw))
        )
    [] -> (text, Nothing)
  where
    raw = nonBlankText text
    chars = Text.unpack raw
    ends =
        [ at
        | (at, (end, space, next)) <-
            zip [0 ..] (zip3 chars (drop 1 chars) (drop 2 chars))
        , end `elem` ['.', '!', '?']
        , space == ' '
        , not (isSpace next)
        ]

{- | An inline comment's body read back into its finding, at the location
and with the round its markers name: 'inlineBody' undone.
-}
parseInline :: Text -> Maybe (Finding FindingId, Round)
parseInline body = case Text.splitOn "\n\n" (Text.strip body) of
    [heading, bold, impact, fix', markers] -> readBack heading bold impact fix' Nothing markers
    [heading, bold, impact, fix', opened, more, closed, markers]
        | opened == detailsOpening whyTitle
            && closed == "</details>" ->
            readBack heading bold impact fix' (Just more) markers
    _ -> Nothing
  where
    readBack heading bold impact fix' more markers = do
        (severity, _, _) <- parseHeader heading
        (location, fid, posted) <- case Text.lines markers of
            [located, marked] -> do
                location <- parseLocationMarker located
                FindingMarker fid posted <- parseMarker marked
                pure (location, fid, posted)
            _ -> Nothing
        title <-
            unescapeReviewerText =<< (Text.stripPrefix "**" bold >>= Text.stripSuffix "**")
        opening <- unescapeReviewerText impact
        rest <- traverse unescapeReviewerText more
        why <-
            parseNonBlank (nonBlankText opening <> foldMap ((" " <>) . nonBlankText) rest)
        fix <- unescapeReviewerText =<< Text.stripPrefix "**Fix:** " fix'
        pure (Finding {id = fid, location, severity, title, why, fix}, posted)

-- * The location marker

{- | Where a finding sits, hidden: @<!-- review-location: src/a.ts:42-48 -->@.
The path is percent-encoded (RFC 3986 §2.1) past its unreserved characters
and slashes, so neither a @-->@ nor a colon in it ends the comment or the
path early.
-}
locationMarker :: Location -> Text
locationMarker location =
    "<!-- review-location: "
        <> Text.pack
            (escapeURIString unescaped (Text.unpack (pathText (locationPath location))))
        <> case location of
            InFile _ -> ""
            AtLines _ lines' -> ":" <> linesText lines'
        <> " -->"
  where
    unescaped c = isUnreserved c || c == '/'

parseLocationMarker :: Text -> Maybe Location
parseLocationMarker line = do
    inner <-
        Text.stripPrefix "<!-- review-location: " line >>= Text.stripSuffix " -->"
    let (encoded, colonLines) = Text.breakOn ":" inner
    path <- parsePath (Text.pack (unEscapeString (Text.unpack encoded)))
    case Text.stripPrefix ":" colonLines of
        Nothing -> Just (InFile path)
        Just lines' -> AtLines path <$> readLines lines'

-- * Reading a summary back

-- | A summary bullet read back: all a 'bullet' shows of its finding.
data PostedBullet = PostedBullet
    { id :: FindingId
    , posted :: Round
    , severity :: Severity
    , title :: NonBlank
    , location :: Location
    }
    deriving stock (Eq, Show)

{- | Each marker on a line of its own in a posted summary, with the bullet's
three lines above it read back, in order. A bullet that does not read back,
one an older renderer wrote among them, is 'Left' with its lines as posted.
Reviewer text holds no marker, so every marker is a bullet's.
-}
parseBullets :: Text -> [Either Text PostedBullet]
parseBullets summary =
    [ maybe
        (Left (Text.intercalate "\n" (above <> [line])))
        Right
        (parseBullet fid posted above)
    | (at, line) <- zip [0 ..] lines'
    , let above = drop (at - 3) (take at lines')
    , Just (FindingMarker fid posted) <- [parseMarker (Text.strip line)]
    ]
  where
    lines' = Text.lines summary

-- | 'bullet' undone.
parseBullet :: FindingId -> Round -> [Text] -> Maybe PostedBullet
parseBullet fid posted = \case
    [heading, linked, located] -> do
        (severity, _, _) <- parseHeader =<< Text.stripPrefix "- " heading
        (shown, afterText) <- linkEnd . Text.unpack =<< Text.stripPrefix "  [" linked
        -- A diff anchor holds no parenthesis: a URL, @#diff-@ and hex digits.
        let (_, tagged) = Text.breakOn ") · " (Text.pack afterText)
        guard (tagged == ") · " <> tagText (origin posted fid))
        title <- unescapeLinkText (Text.pack shown)
        location <- parseLocationMarker (Text.strip located)
        pure PostedBullet {id = fid, posted, severity, title, location}
    _ -> Nothing

-- | Link text up to its first @]@ no backslash escapes, and what follows it.
linkEnd :: String -> Maybe (String, String)
linkEnd = \case
    '\\' : c : rest -> first (\shown -> '\\' : c : shown) <$> linkEnd rest
    ']' : rest -> Just ("", rest)
    c : rest -> first (c :) <$> linkEnd rest
    [] -> Nothing

-- * Escaping

-- | Why a file is out of the plan, the lead's reason made safe to post.
skipShown :: Skip -> Text
skipShown = \case
    Filtered kind -> filterName kind
    Deferred why -> "deferred: " <> reviewerText why

{- | A path in a code span, safe to post ('pingless'): none holds a backtick
to end the span early, as 'parsePath' refuses one.
-}
codeSpan :: Text -> Text
codeSpan text = "`" <> pingless text <> "`"

{- | Reviewer or lead text, made safe to post: it pings no one ('pingless'),
it can neither open a comment nor close one, so it cannot forge or hide a
marker, nor open or close a collapsed block, and a line it starts can open no
code fence or HTML block that would swallow the rest (CommonMark 0.31.2 §4.5,
§4.6). The text is one line, as 'NonBlank' holds it. Trap: an escaped @<!--@
inside a code span shows as @&lt;!--@.
-}
reviewerText :: NonBlank -> Text
reviewerText = leading . html . pingless . Text.stripStart . nonBlankText
  where
    leading text
        | startsBlockEscaped text = "\\" <> text
        | otherwise = text

{- | 'reviewerText' undone, each step in reverse order: its inverse but for
leading spaces, which it strips.
-}
unescapeReviewerText :: Text -> Maybe NonBlank
unescapeReviewerText = parseNonBlank . unpingless . unhtml . leading
  where
    leading text = case Text.stripPrefix "\\" text of
        Just rest | startsBlockEscaped rest -> rest
        _ -> text

{- | Whether a line starting with the text, its leading backslashes dropped,
opens a block: 'reviewerText' escapes it with one more backslash, so a text
that already starts with one reads back whole.
-}
startsBlockEscaped :: Text -> Bool
startsBlockEscaped = startsBlock . Text.dropWhile (== '\\')

{- | Reviewer text as a link's text: 'reviewerText''s escapes, with every
backslash, backtick and bracket backslash-escaped, so it neither ends the
link text nor opens a code span that would hide its end (CommonMark 0.31.2
§2.4, §6.3).
-}
linkText :: NonBlank -> Text
linkText = brackets . html . pingless . Text.stripStart . nonBlankText
  where
    brackets =
        Text.concatMap
            (\c -> if c `elem` linkSpecial then Text.pack ['\\', c] else Text.singleton c)

-- | 'linkText' undone, as near its inverse as 'unescapeReviewerText' is.
unescapeLinkText :: Text -> Maybe NonBlank
unescapeLinkText = parseNonBlank . unpingless . unhtml . Text.pack . unbracket . Text.unpack
  where
    unbracket = \case
        '\\' : c : rest | c `elem` linkSpecial -> c : unbracket rest
        c : rest -> c : unbracket rest
        [] -> []

linkSpecial :: [Char]
linkSpecial = ['\\', '`', '[', ']']

{- | Model-written text that pings no one, wherever it lands: code span,
fence, URL, HTML tag or plain text. A zero-width space follows every at sign,
the fullwidth and small ones too, and every @&@, so no character reference
(@&#64;@, @&commat;@) can spell one (CommonMark 0.31.2 §2.5). GitHub links a
mention only when a name follows its at sign directly. The space is a raw
character, not Renovate's @&#8203;@: an entity shows as written in code, so
it would have to tell code apart, and a backslash before the @\@@ or a
backtick in an autolink or tag would fool it. The cost: a URL or an email
address with an at sign or @&@ no longer links, and a copied name holds the
space.
-}
pingless :: Text -> Text
pingless =
    Text.concatMap
        ( \c -> if c `elem` spaced then Text.pack [c, zeroWidthSpace] else Text.singleton c
        )

-- | 'pingless' undone: the space after each character it spaced, and only that.
unpingless :: Text -> Text
unpingless = Text.pack . go . Text.unpack
  where
    go = \case
        c : space : rest | c `elem` spaced, space == zeroWidthSpace -> c : go rest
        c : rest -> c : go rest
        [] -> []

-- | The at signs, and @&@, which starts a character reference.
spaced :: [Char]
spaced = ['@', '＠', '﹫', '&']

zeroWidthSpace :: Char
zeroWidthSpace = '\x200B'

-- | No @<!--@, @-->@, @<details@ nor @</details@ left in the text.
html :: Text -> Text
html = Text.replace "-->" "--&gt;" . openers "<" "&lt;"

unhtml :: Text -> Text
unhtml = openers "&lt;" "<" . Text.replace "--&gt;" "-->"

-- | Each @from@ before text that 'opens' a comment or a collapsed block, as @to@.
openers :: Text -> Text -> Text -> Text
openers from to text = case Text.splitOn from text of
    start : rest ->
        start <> foldMap (\part -> (if opens part then to else from) <> part) rest
    [] -> text

-- | Whether a line starting with the text opens a code fence or an HTML block.
startsBlock :: Text -> Bool
startsBlock text = any (`Text.isPrefixOf` text) ["```", "~~~", "<"]

-- | Whether text after a @<@ opens or closes a comment or a collapsed block.
opens :: Text -> Bool
opens part = any (`Text.isPrefixOf` Text.map toLower part) ["!--", "details", "/details"]
