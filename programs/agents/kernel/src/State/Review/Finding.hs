{-# LANGUAGE DerivingVia #-}

{- | A review's findings: where each sits, how bad it is, what the lead
decided, and the merge verdict the kept ones give, or why the review gives none. Also the marker a posted
comment carries, so a later round reads its own threads back.
-}
module State.Review.Finding (
    Severity (..),
    severityText,
    parseSeverity,
    severityName,
    Round,
    roundFrom,
    firstRound,
    nextRound,
    roundNumber,
    roundText,
    parseRound,
    FindingNo,
    findingNoFrom,
    findingNosPast,
    findingNoPast,
    findingNoText,
    parseFindingNo,
    Line,
    lineFrom,
    lineNumber,
    lineText,
    parseLine,
    Path,
    pathText,
    parsePath,
    FileAt (..),
    LineCount (..),
    pastEnd,
    Lines,
    spanning,
    oneLine,
    linesStart,
    linesEnd,
    rangeEnd,
    linesText,
    Location (..),
    atLine,
    locationPath,
    locationText,
    parseLocation,
    readLocation,
    readLines,
    FindingId (..),
    findingIdText,
    parseFindingId,
    ConcernId (..),
    concernIdText,
    parseConcernId,
    Undecided (..),
    undecidedText,
    parseUndecided,
    Origin (..),
    origin,
    Finding (..),
    lane,
    Decision (..),
    DecisionCase (..),
    decisionCase,
    decisionCaseText,
    DropReason (..),
    Discard (..),
    DiscardReason (..),
    DropReasonCase (..),
    dropReasonCase,
    discarding,
    dropReasonCaseText,
    dropReasonCaseLabel,
    NewDecision (..),
    newDecision,
    parseNewDecision,
    Category (..),
    Confidence (..),
    categoryConfidence,
    confidenceText,
    CweId,
    cweIdFrom,
    cweNumber,
    cweIdText,
    parseCweId,
    CategoryCase (..),
    categoryCase,
    categoryCaseText,
    categoryLabel,
    parseCategoryLabel,
    Group (..),
    group,
    MergeVerdict (..),
    severityVerdict,
    judgementVerdict,
    mergeVerdict,
    Verdict (..),
    verdictFrom,
    Shortfall (..),
    Coverage (..),
    enoughCoverage,
    coveragePercent,
    Marker (..),
    markerRound,
    renderMarker,
    parseMarker,
    Fingerprint,
    fingerprintText,
    fingerprint,
) where

import Control.Applicative ((<|>))
import Data.Char (isSpace)
import Data.List.NonEmpty (NonEmpty, nonEmpty)
import Data.Semigroup qualified as Semigroup
import Data.Text (Text)
import Data.Text qualified as Text
import Data.Text.Encoding qualified as Text
import Numeric.Natural (Natural)
import State.Artifact (Sha256, sha256Of, sha256Text)
import State.Category.Fuel (parseByName)
import State.Requirement.Id (RequirementId)
import State.Review.Reviewer (
    ReviewerId,
    parseReviewerId,
    reviewerIdText,
    ruleText,
 )
import State.Show (parsePositive, tshow)
import State.Step.Artifact (Judgement (..), NonBlank, breaksLine, nonBlankText)

-- | Ordered best to worst, like 'MergeVerdict', so the worst is the 'max'.
data Severity = Nit | Minor | Major | Blocker
    deriving stock (Eq, Ord, Show, Enum, Bounded)

-- | As a hand-back and the posted review spell it: @Major@.
severityText :: Severity -> Text
severityText = \case
    Nit -> "Nit"
    Minor -> "Minor"
    Major -> "Major"
    Blocker -> "Blocker"

-- | The exact word in any case: @major@ reads as 'Major', @maj@ as nothing.
parseSeverity :: Text -> Maybe Severity
parseSeverity = parseByName severityName . Text.toLower

-- | As the log and the store spell it, lowercase: @major@.
severityName :: Severity -> Text
severityName = Text.toLower . severityText

-- | A review round of one PR, from 1. Built by 'roundFrom' and 'parseRound' alone.
newtype Round = Round Natural
    deriving stock (Eq, Ord, Show)

roundFrom :: Natural -> Maybe Round
roundFrom = fmap Round . positive

firstRound :: Round
firstRound = Round 1

nextRound :: Round -> Round
nextRound (Round n) = Round (n + 1)

roundNumber :: Round -> Natural
roundNumber (Round n) = n

roundText :: Round -> Text
roundText = tshow . roundNumber

parseRound :: Text -> Maybe Round
parseRound = fmap Round . parsePositive

-- | A finding's number within its reviewer's findings of one round, from 1.
newtype FindingNo = FindingNo Natural
    deriving stock (Eq, Ord, Show)

findingNoFrom :: Natural -> Maybe FindingNo
findingNoFrom = fmap FindingNo . positive

findingNoText :: FindingNo -> Text
findingNoText (FindingNo n) = tshow n

parseFindingNo :: Text -> Maybe FindingNo
parseFindingNo = fmap FindingNo . parsePositive

-- | The numbers past all these, ascending from one past the highest: from 1 when none is.
findingNosPast :: [FindingNo] -> [FindingNo]
findingNosPast taken = map FindingNo [highest ..]
  where
    FindingNo highest = findingNoPast taken

-- | One past the highest of these numbers: 1 when none is.
findingNoPast :: [FindingNo] -> FindingNo
findingNoPast taken = FindingNo (1 + maximum (0 : [n | FindingNo n <- taken]))

{- | A line of a file on the diff's new (right) side, from 1, as a unified
diff's @+start@ counts it.
-}
newtype Line = Line Natural
    deriving stock (Eq, Ord, Show)

lineFrom :: Natural -> Maybe Line
lineFrom = fmap Line . positive

lineNumber :: Line -> Natural
lineNumber (Line n) = n

lineText :: Line -> Text
lineText = tshow . lineNumber

parseLine :: Text -> Maybe Line
parseLine = fmap Line . parsePositive

positive :: Natural -> Maybe Natural
positive n
    | n > 0 = Just n
    | otherwise = Nothing

{- | A file's path in the repository, as a reviewer writes it. No space, so a
hand-back line splits on spaces, and no colon, so @path:line@ reads one way.
No backtick and no @<@, so a path in the posted review's code span can
neither end the span nor open raw HTML that folds or hides the summary.
A path with any of these is rare enough to refuse.
-}
newtype Path = Path Text
    deriving stock (Eq, Ord, Show)

pathText :: Path -> Text
pathText (Path text) = text

parsePath :: Text -> Maybe Path
parsePath raw
    | Text.null raw || Text.any unfit raw = Nothing
    | otherwise = Just (Path raw)
  where
    unfit c = isSpace c || breaksLine c || c `elem` [':', '`', '<']

-- | A path at a commit as git reads it: no file there, or a file of so many lines.
data FileAt = Absent | Present LineCount
    deriving stock (Eq, Show)

-- | How many lines a file holds: a last line with no newline counts, an empty file has none.
newtype LineCount = LineCount Natural
    deriving stock (Eq, Ord, Show)

-- | Whether the line is past the end of a file of so many lines.
pastEnd :: LineCount -> Line -> Bool
pastEnd (LineCount n) (Line line) = line > n

{- | The lines from a start to an end, both in: one line when the two are the
same, as a SARIF region and a GitHub review comment's optional @start_line@
model it. Built by 'spanning' and 'oneLine' alone, so the start is never
past the end.
-}
data Lines = Lines Line Line
    deriving stock (Eq, Show)

-- | The lines between these two, in either order.
spanning :: Line -> Line -> Lines
spanning a b = Lines (min a b) (max a b)

oneLine :: Line -> Lines
oneLine line = Lines line line

linesStart :: Lines -> Line
linesStart (Lines start _) = start

linesEnd :: Lines -> Line
linesEnd (Lines _ end) = end

-- | The end line when the lines are more than one, else nothing.
rangeEnd :: Lines -> Maybe Line
rangeEnd (Lines start end)
    | start < end = Just end
    | otherwise = Nothing

-- | @N@, or @N-M@ for more than one line, with an ASCII hyphen as GNU's error format writes it.
linesText :: Lines -> Text
linesText lines' =
    lineText (linesStart lines') <> foldMap (("-" <>) . lineText) (rangeEnd lines')

-- | Where a finding sits: a whole file, or lines of it.
data Location = InFile Path | AtLines Path Lines
    deriving stock (Eq, Show)

-- | One line of a file.
atLine :: Path -> Line -> Location
atLine path = AtLines path . oneLine

-- | @path@, @path:line@ or @path:start-end@.
locationText :: Location -> Text
locationText = \case
    InFile path -> pathText path
    AtLines path lines' -> pathText path <> ":" <> linesText lines'

-- | The file a finding sits in, whether at lines or not.
locationPath :: Location -> Path
locationPath = \case
    InFile path -> path
    AtLines path _ -> path

{- | Strict, as the log stores a location: @path@ or @path:line@, one line.
'readLocation' reads what a reviewer writes.
-}
parseLocation :: Text -> Maybe Location
parseLocation raw = case Text.breakOnEnd ":" raw of
    ("", _) -> InFile <$> parsePath raw
    (pathColon, line) -> atLine <$> parsePath (Text.dropEnd 1 pathColon) <*> parseLine line

{- | Lenient, as reviewers cite a place: @path:N@, @path:N-M@, @path:N–M@ (an
en dash), GitHub's @path#LN@ and @path#LN-LM@, in backticks or not, the
ends in either order. A path with lines it cannot read, @path:0@ or
@path:12:5@, still reads as the whole file, so a finding is never lost to
its lines: only text with no path reads as nothing.
-}
readLocation :: Text -> Maybe Location
readLocation raw = case Text.breakOn ":" bare of
    (written, "") -> anchored written
    (written, colonLines) -> do
        path <- parsePath written
        pure (maybe (InFile path) (AtLines path) (readLines (Text.drop 1 colonLines)))
  where
    bare = Text.dropAround (== '`') (Text.strip raw)
    -- A @#@ is legal in a path, so only lines GitHub's way after it split one off.
    anchored written = case Text.breakOnEnd "#L" written of
        ("", _) -> InFile <$> parsePath written
        (pathAnchor, anchor) -> case readLines (Text.replace "-L" "-" anchor) of
            Just lines' -> (`AtLines` lines') <$> parsePath (Text.dropEnd 2 pathAnchor)
            Nothing -> InFile <$> parsePath written

-- | @N@, or two ends joined by a hyphen or an en dash, in either order.
readLines :: Text -> Maybe Lines
readLines raw = case Text.split (`elem` ['-', '–']) raw of
    [one] -> oneLine <$> parseLine one
    [a, b] -> spanning <$> parseLine a <*> parseLine b
    _ -> Nothing

{- | A finding's id across the whole review: the round it was raised in, its
reviewer and its number there. Spelled @<round>.<reviewer>.<n>@, @2.blockers.1@.
-}
data FindingId = FindingId {round :: Round, reviewer :: ReviewerId, n :: FindingNo}
    deriving stock (Eq, Ord, Show)

findingIdText :: FindingId -> Text
findingIdText fid =
    Text.intercalate
        "."
        [roundText fid.round, reviewerIdText fid.reviewer, findingNoText fid.n]

-- | A reviewer's id holds no dot, so the parts split one way.
parseFindingId :: Text -> Maybe FindingId
parseFindingId raw = case Text.splitOn "." raw of
    [r, slot, k] -> FindingId <$> parseRound r <*> parseReviewerId slot <*> parseFindingNo k
    _ -> Nothing

{- | A concern's id across the whole review: the round its hand-back came
in, its reviewer, and its number among that reviewer's concerns there.
Spelled @<round>.<reviewer>.c<k>@, @1.blockers.c1@: the @c@ keeps it apart
from a 'FindingId'.
-}
data ConcernId = ConcernId {round :: Round, reviewer :: ReviewerId, n :: FindingNo}
    deriving stock (Eq, Ord, Show)

concernIdText :: ConcernId -> Text
concernIdText cid =
    Text.intercalate
        "."
        [roundText cid.round, reviewerIdText cid.reviewer, "c" <> findingNoText cid.n]

parseConcernId :: Text -> Maybe ConcernId
parseConcernId raw = case Text.splitOn "." raw of
    [r, slot, k] ->
        ConcernId
            <$> parseRound r
            <*> parseReviewerId slot
            <*> (Text.stripPrefix "c" k >>= parseFindingNo)
    _ -> Nothing

-- | What the lead decides before a review settles: a finding, or a reviewer's concern.
data Undecided = OnFinding FindingId | OnConcern ConcernId
    deriving stock (Eq, Show)

undecidedText :: Undecided -> Text
undecidedText = \case
    OnFinding fid -> findingIdText fid
    OnConcern cid -> concernIdText cid

parseUndecided :: Text -> Maybe Undecided
parseUndecided raw =
    OnFinding <$> parseFindingId raw <|> OnConcern <$> parseConcernId raw

-- | Whether a finding was raised in the round under review or an earlier one.
data Origin = ThisRound | Earlier Round
    deriving stock (Eq, Show)

-- | Derived from the id, so it cannot contradict it. The id's round is never past the current one.
origin :: Round -> FindingId -> Origin
origin current fid
    | fid.round == current = ThisRound
    | otherwise = Earlier fid.round

{- | One problem a reviewer raised, with the severity the reviewer gave it.
Keyed by @i@: the @F<k>@ local to a reviewer's hand-back, or the stored
'FindingId' the kernel gives it in its place.
-}
data Finding i = Finding
    { id :: i
    , location :: Location
    , severity :: Severity
    , title :: NonBlank
    , why :: NonBlank
    , fix :: NonBlank
    }
    deriving stock (Eq, Show, Functor)

-- | The reviewer, its lane or group, that raised the finding.
lane :: Finding FindingId -> ReviewerId
lane finding = finding.id.reviewer

{- | The lead's call on one finding, this round's or earlier: kept with a
severity it may change and the kind of problem it is, or dropped.
-}
data Decision = Kept Severity Category | Dropped DropReason
    deriving stock (Eq, Show)

-- | A 'Decision''s case alone, without its data.
data DecisionCase = KeptCase | DroppedCase
    deriving stock (Eq, Show, Enum, Bounded)

decisionCase :: Decision -> DecisionCase
decisionCase = \case
    Kept _ _ -> KeptCase
    Dropped _ -> DroppedCase

-- | As the log's and the store's @decision@ spell it: @kept@.
decisionCaseText :: DecisionCase -> Text
decisionCaseText = \case
    KeptCase -> "kept"
    DroppedCase -> "dropped"

{- | Why a finding is dropped: a new finding the lead discards, or an earlier
thread fixed since or refuted by the author's reply.
-}
data DropReason = Discarded Discard | Fixed | Refuted
    deriving stock (Eq, Show)

{- | A finding or concern the lead sets aside: a reason from a closed list,
and a note the lead may add in its own words.
-}
data Discard = Discard {reason :: DiscardReason, note :: Maybe NonBlank}
    deriving stock (Eq, Show)

-- | Why the lead discards a finding raised this round, with its evidence.
data DiscardReason
    = -- | Another finding, which the lead keeps, says the same.
      Duplicate FindingId
    | -- | This line, at the reviewed head, shows the finding wrong.
      FalsePositive Path Line
    | -- | The finding is about code the diff does not change.
      OutsideDiff
    | -- | A competent engineer would argue it, for this reason.
      Disputed NonBlank
    deriving stock (Eq, Show)

{- | A 'DropReason''s case alone, without its data. Its order is the order
reports list the counts in; the store's CHECK, the CLI's choices and the
parse derive from it.
-}
data DropReasonCase
    = DuplicateCase
    | FalsePositiveCase
    | OutsideDiffCase
    | DisputedCase
    | FixedCase
    | RefutedCase
    deriving stock (Eq, Ord, Show, Enum, Bounded)

dropReasonCase :: DropReason -> DropReasonCase
dropReasonCase = \case
    Discarded discard -> discardReasonCase discard.reason
    Fixed -> FixedCase
    Refuted -> RefutedCase

discardReasonCase :: DiscardReason -> DropReasonCase
discardReasonCase = \case
    Duplicate _ -> DuplicateCase
    FalsePositive _ _ -> FalsePositiveCase
    OutsideDiff -> OutsideDiffCase
    Disputed _ -> DisputedCase

{- | Whether a drop reason discards a finding raised this round, or a
concern: a 'Discard''s, as 'discardReasonCase' gives. Fixed and refuted say
a thread changed since it was raised, so only an earlier round's finding
takes them.
-}
discarding :: DropReasonCase -> Bool
discarding = \case
    DuplicateCase -> True
    FalsePositiveCase -> True
    OutsideDiffCase -> True
    DisputedCase -> True
    FixedCase -> False
    RefutedCase -> False

-- | As the CLI, the log, the store and SARIF properties spell it: @false_positive@.
dropReasonCaseText :: DropReasonCase -> Text
dropReasonCaseText = \case
    DuplicateCase -> "duplicate"
    FalsePositiveCase -> "false_positive"
    OutsideDiffCase -> "outside_diff"
    DisputedCase -> "disputed"
    FixedCase -> "fixed"
    RefutedCase -> "refuted"

-- | As a person reads it, in a review's counts: @False positive@.
dropReasonCaseLabel :: DropReasonCase -> Text
dropReasonCaseLabel = \case
    DuplicateCase -> "Duplicate"
    FalsePositiveCase -> "False positive"
    OutsideDiffCase -> "Outside the diff"
    DisputedCase -> "Disputed"
    FixedCase -> "Fixed"
    RefutedCase -> "Refuted"

{- | The lead's call on a finding raised this round: nothing has changed
since it was raised, so it cannot be fixed or refuted.
-}
data NewDecision = KeepNew Severity Category | Reject Discard
    deriving stock (Eq, Show)

newDecision :: NewDecision -> Decision
newDecision = \case
    KeepNew severity category -> Kept severity category
    Reject discard -> Dropped (Discarded discard)

-- | The decision as one on a finding raised this round, unless it says fixed or refuted.
parseNewDecision :: Decision -> Maybe NewDecision
parseNewDecision = \case
    Kept severity category -> Just (KeepNew severity category)
    Dropped (Discarded discard) -> Just (Reject discard)
    Dropped Fixed -> Nothing
    Dropped Refuted -> Nothing

{- | The kind of problem a kept finding is. A bug, a security hole or a data
integrity problem is proven ('Confirmed') or only reachable ('Potential').
-}
data Category
    = Bug Confidence
    | Security Confidence (Maybe CweId)
    | DataIntegrity Confidence
    | -- | The finding shows this requirement not met.
      Requirement RequirementId
    | Performance
    | Design
    | -- | The repo's written rule, by its file, that the code breaks.
      Rule Path
    | Tests
    | Other
    deriving stock (Eq, Show)

{- | 'Confirmed': an input traced, by reading the code, to a wrong result.
'Potential': the types or data model allow an input that can reach a
failure, under a stated assumption.
-}
data Confidence = Confirmed | Potential
    deriving stock (Eq, Ord, Show, Enum, Bounded)

-- | A category's confidence: none for one that is not proven or reachable.
categoryConfidence :: Category -> Maybe Confidence
categoryConfidence = \case
    Bug confidence -> Just confidence
    Security confidence _ -> Just confidence
    DataIntegrity confidence -> Just confidence
    Requirement _ -> Nothing
    Performance -> Nothing
    Design -> Nothing
    Rule _ -> Nothing
    Tests -> Nothing
    Other -> Nothing

-- | As the CLI, the log and SARIF properties spell it: @potential@.
confidenceText :: Confidence -> Text
confidenceText = \case
    Confirmed -> "confirmed"
    Potential -> "potential"

-- | A CWE weakness by its number, from 1. Built by 'cweIdFrom' and 'parseCweId' alone.
newtype CweId = CweId Natural
    deriving stock (Eq, Ord, Show)

cweIdFrom :: Natural -> Maybe CweId
cweIdFrom = fmap CweId . positive

cweNumber :: CweId -> Natural
cweNumber (CweId n) = n

-- | As MITRE spells it: @CWE-79@.
cweIdText :: CweId -> Text
cweIdText (CweId n) = "CWE-" <> tshow n

parseCweId :: Text -> Maybe CweId
parseCweId raw = CweId <$> (Text.stripPrefix "CWE-" raw >>= parsePositive)

{- | A 'Category''s case alone, without its data. Ordered bugs before style:
within one severity, findings list in this order.
-}
data CategoryCase
    = BugCase
    | SecurityCase
    | DataIntegrityCase
    | RequirementCase
    | PerformanceCase
    | DesignCase
    | RuleCase
    | TestsCase
    | OtherCase
    deriving stock (Eq, Ord, Show, Enum, Bounded)

categoryCase :: Category -> CategoryCase
categoryCase = \case
    Bug _ -> BugCase
    Security _ _ -> SecurityCase
    DataIntegrity _ -> DataIntegrityCase
    Requirement _ -> RequirementCase
    Performance -> PerformanceCase
    Design -> DesignCase
    Rule _ -> RuleCase
    Tests -> TestsCase
    Other -> OtherCase

-- | As the CLI, the log, the store and SARIF properties spell it: @data_integrity@.
categoryCaseText :: CategoryCase -> Text
categoryCaseText = \case
    BugCase -> "bug"
    SecurityCase -> "security"
    DataIntegrityCase -> "data_integrity"
    RequirementCase -> "requirement"
    PerformanceCase -> "performance"
    DesignCase -> "design"
    RuleCase -> "rule"
    TestsCase -> "tests"
    OtherCase -> "other"

-- | As a comment's header shows it: @Data integrity@.
categoryLabel :: CategoryCase -> Text
categoryLabel = \case
    BugCase -> "Bug"
    SecurityCase -> "Security"
    DataIntegrityCase -> "Data integrity"
    RequirementCase -> "Requirement"
    PerformanceCase -> "Performance"
    DesignCase -> "Design"
    RuleCase -> "Rule"
    TestsCase -> "Tests"
    OtherCase -> "Other"

-- | The case whose label is exactly the text, so a posted header reads back.
parseCategoryLabel :: Text -> Maybe CategoryCase
parseCategoryLabel = parseByName categoryLabel

-- | What a finding's category puts at stake: the code's results, its cost, or its future changes.
data Group = Correctness | Efficiency | Evolvability
    deriving stock (Eq, Show, Enum, Bounded)

{- | Derived, never stored. Takes the case, not the 'Category' the design
names: only the case decides the group.
-}
group :: CategoryCase -> Group
group = \case
    BugCase -> Correctness
    SecurityCase -> Correctness
    DataIntegrityCase -> Correctness
    RequirementCase -> Correctness
    PerformanceCase -> Efficiency
    DesignCase -> Evolvability
    RuleCase -> Evolvability
    TestsCase -> Evolvability
    OtherCase -> Evolvability

{- | What the kept findings and the requirement verdicts say about merging,
best to worst. Joining takes the worse, and 'Mergeable' is the identity: no
finding, nothing blocks.
-}
data MergeVerdict = Mergeable | ChangesNeeded | DontMerge
    deriving stock (Eq, Ord, Show, Enum, Bounded)
    deriving (Semigroup, Monoid) via (Semigroup.Max MergeVerdict)

severityVerdict :: Severity -> MergeVerdict
severityVerdict = \case
    Blocker -> DontMerge
    Major -> ChangesNeeded
    Minor -> Mergeable
    Nit -> Mergeable

{- | Only 'NotMet' blocks. 'Unverified' shows no defect: the reviewer could
not settle it and says what would, for the reader to weigh.
-}
judgementVerdict :: Judgement -> MergeVerdict
judgementVerdict = \case
    NotMet -> ChangesNeeded
    Met -> Mergeable
    Unverified -> Mergeable

-- | The worst verdict the kept severities and the requirement verdicts give.
mergeVerdict ::
    (Foldable t, Foldable u) => t Severity -> u Judgement -> MergeVerdict
mergeVerdict kept judged = foldMap severityVerdict kept <> foldMap judgementVerdict judged

{- | What the review says about merging: a verdict its data supports, or
none, with each way the review fell short of the data one needs. No data
never reads as clean.
-}
data Verdict = Judged MergeVerdict | Incomplete (NonEmpty Shortfall)
    deriving stock (Eq, Show)

-- | Judged from the kept severities and the requirement verdicts while the review falls short in no way.
verdictFrom :: [Shortfall] -> MergeVerdict -> Verdict
verdictFrom shortfalls judged = maybe (Judged judged) Incomplete (nonEmpty shortfalls)

-- | A way a review falls short of the data a verdict needs.
data Shortfall
    = -- | No plan step ran: an override went past it.
      NoPlan
    | -- | A reviewer's slot whose retries or successors are spent: its files stay unread.
      SlotFailed ReviewerId
    | -- | A reviewer's slot no worker settled.
      SlotUnsettled ReviewerId
    | -- | No diff was gathered: an override went past gather, so no file counts.
      NoDiff
    | -- | The reviewers read too few of the files to review.
      LowCoverage Coverage
    deriving stock (Eq, Ord, Show)

{- | How many of the diff's files to review the reviewers read: none a
filter marked nor deleted, which no reviewer reads. A file the lead
deferred counts.
-}
data Coverage = Coverage {read :: Natural, total :: Natural}
    deriving stock (Eq, Ord, Show)

{- | The reviewers read at least 'coveragePercent' of the files to review.
A diff with none to review is read whole.
-}
enoughCoverage :: Coverage -> Bool
enoughCoverage coverage = 100 * coverage.read >= coveragePercent * coverage.total

-- | The share of the files to review, in percent, a verdict needs read.
coveragePercent :: Natural
coveragePercent = 90

{- | The tag that closes what a round posted, so a later round reads it back:
a finding, by its id, or the round's summary. Each names the round that
posted it.
-}
data Marker = FindingMarker FindingId Round | SummaryMarker Round
    deriving stock (Eq, Ord, Show)

markerRound :: Marker -> Round
markerRound = \case
    FindingMarker _ posted -> posted
    SummaryMarker posted -> posted

{- | The marker as an HTML comment: @<!-- review:F2.blockers.1 round:3 -->@
or @<!-- review:summary round:3 -->@. No part holds @--@ or @>@, so the
comment is well formed.
-}
renderMarker :: Marker -> Text
renderMarker marker =
    "<!-- review:"
        <> subject
        <> " round:"
        <> roundText (markerRound marker)
        <> " -->"
  where
    subject = case marker of
        FindingMarker fid _ -> "F" <> findingIdText fid
        SummaryMarker _ -> "summary"

{- | The marker on a comment body's last line that is not blank, and nothing
else on it. A marker inside the reviewer's text above it is never read.
-}
parseMarker :: Text -> Maybe Marker
parseMarker body = case reverse (filter (not . Text.all isSpace) (Text.lines body)) of
    final : _ -> do
        inner <- Text.stripPrefix "<!-- review:" final >>= Text.stripSuffix " -->"
        case Text.splitOn " round:" inner of
            [subject, posted] -> do
                round' <- parseRound posted
                case Text.stripPrefix "F" subject of
                    Just fid -> (`FindingMarker` round') <$> parseFindingId fid
                    Nothing
                        | subject == "summary" -> Just (SummaryMarker round')
                        | otherwise -> Nothing
            _ -> Nothing
    [] -> Nothing

{- | A finding's identity across rounds, for a tool that tracks it from one
report to the next: the same file, rule and title give the same print,
whatever its id, round, line, severity, why or fix. Recipe v1, frozen: the
SHA-256 of the UTF-8 bytes of the path, the 'ruleText' and the title
(case-folded, trimmed, inner whitespace one space), joined by NUL. A change
to the recipe is a new version. The title is not NFC-normalised.
-}
newtype Fingerprint = Fingerprint Sha256
    deriving stock (Eq, Show)

-- | 64 lowercase hex digits.
fingerprintText :: Fingerprint -> Text
fingerprintText (Fingerprint digest) = sha256Text digest

fingerprint :: Finding FindingId -> Fingerprint
fingerprint finding =
    Fingerprint
        ( sha256Of
            ( Text.encodeUtf8
                ( Text.intercalate
                    "\NUL"
                    [ pathText (locationPath finding.location)
                    , ruleText (lane finding)
                    , Text.unwords (Text.words (Text.toCaseFold (nonBlankText finding.title)))
                    ]
                )
            )
        )
