{- | A review run as @state report review@ states it: the run, its PR, the
commit and round it reviewed, and once the run finished, its review. Each
finding is stated in SARIF 2.1.0's terms: how it stands against the earlier
rounds, how bad it is, and where the posted review shows it, or that the
lead suppressed it. The JSON is 'schemaName''s.
-}
module State.Review.Report (
    ReviewReport (..),
    Outcome (..),
    Unfinished (..),
    reviewReport,
    runFacts,
    statusOf,
    Format (..),
    printed,
    BaselineState (..),
    Level (..),
    level,
    Shown (..),
    Reported (..),
    reported,
    schemaName,
) where

import Data.Aeson (Value, object, (.=))
import Data.Aeson qualified as Aeson
import Data.Foldable (toList)
import Data.List.NonEmpty (NonEmpty)
import Data.Map.Strict (Map)
import Data.Map.Strict qualified as Map
import Data.Set (Set)
import Data.Set qualified as Set
import Data.Text (Text)
import Data.Text qualified as Text
import Data.Time (diffUTCTime)
import State.Requirement.Id (RequirementId, requirementIdText)
import State.Review.Finding (
    Category (..),
    Coverage (..),
    Decision (..),
    Discard (..),
    DiscardReason (..),
    DropReason (..),
    Finding (..),
    FindingId,
    Line,
    Location (..),
    MergeVerdict (..),
    Origin (..),
    Path,
    Round,
    Severity (..),
    Shortfall (..),
    Verdict (..),
    categoryCase,
    categoryCaseText,
    confidenceText,
    cweNumber,
    dropReasonCase,
    dropReasonCaseLabel,
    dropReasonCaseText,
    findingIdText,
    fingerprint,
    fingerprintText,
    lane,
    lineNumber,
    linesEnd,
    linesStart,
    origin,
    pathText,
    rangeEnd,
    roundNumber,
    roundText,
    severityName,
 )
import State.Review.Log qualified as Log
import State.Review.Render (
    Hunks,
    InlineComment (..),
    Kept (..),
    Placement (..),
    RenderedReview (..),
    ReviewView (..),
    RunFacts (..),
    Tokens (..),
    markdownText,
    placement,
    render,
    verdictOf,
 )
import State.Review.Reviewer (ReviewerId, aspectText, reviewerIdText, ruleText)
import State.Review.Slot (Slot (..))
import State.Run.Event (
    Envelope (..),
    Event (SpanEnded),
    Model (..),
    Response (..),
    SpanStart (..),
    Usage (..),
    spansOf,
 )
import State.Run.Fold (RunState (..), Standing (..), fuelOf, standingOf)
import State.Run.Id (RunId, runIdText)
import State.Run.Lifecycle (StatusCase (..), statusName)
import State.Run.Work.Reviewer qualified as Reviewer
import State.Show (jsonText, tshow)
import State.Step.Artifact (
    Judgement,
    NonBlank,
    Picks (..),
    Sha,
    Url,
    VerdictKey (..),
    breaksLine,
    judgementName,
    nonBlankText,
    parseNonBlank,
    shaText,
    urlText,
 )

data ReviewReport = ReviewReport
    { run :: RunId
    , pr :: Url
    , headSha :: Maybe Sha
    -- ^ None before gather read the diff, and in a log an older kernel wrote.
    , round :: Round
    , outcome :: Outcome
    }
    deriving stock (Eq, Show)

{- | A review is final once its run finished: then the review it posts, from
the diff's hunks and the view.
-}
data Outcome = Unfinished Unfinished | Finished Hunks ReviewView
    deriving stock (Eq, Show)

-- | A run that has not finished: it goes on, or a stop ended it.
data Unfinished = Going | Stopped
    deriving stock (Eq, Show)

{- | The report of the run, on this PR. Refused, as 'Log.reviewView' is,
when a finished run holds a finding or concern with no decision, which its
hand-back rules out: only @handback.done@ finishes a review, an override
never does, and a void that reopens one breaks the replay.
-}
reviewReport ::
    Url -> NonEmpty Envelope -> RunState -> Either Log.Refusal ReviewReport
reviewReport pr events state =
    ReviewReport
        state.run
        pr
        ((.headSha) =<< Log.diffOf state.review)
        (Log.currentRound state.review)
        <$> case standingOf state of
            RunActive -> Right (Unfinished Going)
            RunStopped _ -> Right (Unfinished Stopped)
            RunFinished ->
                Finished (Log.hunks state.review)
                    <$> Log.reviewView
                        pr
                        (fuelOf state)
                        (runFacts events)
                        state.assessment
                        verdicts
                        Log.Staffing
                            { tiered = state.tiered
                            , live =
                                [ (slot, standing slot)
                                | slot <- Reviewer.liveSlots state.reviewers
                                ]
                            }
                        state.review
  where
    standing slot
        | Reviewer.failed (fuelOf state) state.reviewers slot = Log.LiveFailed
        | slot `elem` Reviewer.unsettled (fuelOf state) state.reviewers =
            Log.LiveUnsettled
        | otherwise = Log.LiveSettled
    verdicts =
        Map.fromList
            [ (rid, judgement)
            | Just picks <- [state.judgement]
            , (Keyed rid _, judgement) <- Map.toList picks.verdicts
            ]

{- | How the run went, from its whole log. A reviewer span is one whose
brief names a slot ('Reviewer.briefSlot'). Its tokens are known when its
end reported both counts; the sum is known when every reviewer span's is,
and there is one. Its cached part likewise, when every end reported it.
-}
runFacts :: NonEmpty Envelope -> RunFacts
runFacts events =
    RunFacts
        { reviewers =
            Map.fromListWith
                Set.union
                [ (slot.reviewer, foldMap Set.singleton (modelName =<< start.model))
                | (_, start, slot) <- spans
                ]
        , wallTime = diffUTCTime (maximum stamps) (minimum stamps)
        , reviewerTokens =
            traverse (\(span', _, _) -> Map.lookup span' usages) spans >>= \case
                [] -> Nothing
                used -> do
                    inputs <- traverse (.inputTokens) used
                    outputs <- traverse (.outputTokens) used
                    pure
                        ( Tokens
                            (sum inputs)
                            (sum <$> traverse (.cacheReadTokens) used)
                            (sum outputs)
                        )
        }
  where
    spans =
        [ (span', start, slot)
        | (span', start) <- spansOf events
        , Just slot <- [Reviewer.briefSlot start.family start.brief]
        ]
    usages =
        Map.fromList
            [ (ended, response.usage)
            | SpanEnded ended _ response _ <- map (.event) (toList events)
            ]
    stamps = fmap (.ts) events
    -- Free text a spawn named: its line breaks as spaces, and a blank one names none.
    modelName model =
        parseNonBlank (Text.map (\c -> if breaksLine c then ' ' else c) model.name)

-- | The run's status, as the store's @run_states.status@ spells it.
statusOf :: Outcome -> StatusCase
statusOf = \case
    Unfinished Going -> ActiveCase
    Unfinished Stopped -> StoppedCase
    Finished _ _ -> FinishedCase

{- | How the report prints: a few lines for people, the versioned JSON, or
the summary the review posts, which an unfinished run has none of.
-}
data Format = PlainText | Json | MarkdownSummary
    deriving stock (Eq, Show)

printed :: Format -> ReviewReport -> Text
printed = \case
    PlainText -> plainText
    Json -> (<> "\n") . jsonText . json
    MarkdownSummary -> \report -> case report.outcome of
        Unfinished _ -> ""
        Finished hunks view -> markdownText (render hunks view).summary <> "\n"

plainText :: ReviewReport -> Text
plainText report =
    Text.unlines $
        [ "review run "
            <> runIdText report.run
            <> ": "
            <> statusName (statusOf report.outcome)
        , "pr: " <> urlText report.pr
        , "head: " <> maybe "unknown" shaText report.headSha
        , "round: " <> roundText report.round
        ]
            <> case report.outcome of
                Unfinished _ -> []
                Finished _ view ->
                    [ "verdict: " <> verdictName (verdictOf view)
                    , "findings: "
                        <> tshow (length [() | (_, Kept _ _) <- view.findings])
                        <> " kept, "
                        <> tshow (length [() | (_, Dropped _) <- view.findings])
                        <> " dropped"
                    ]

-- | The JSON's version: a change of a field's meaning makes the next, in a new schema file.
reportVersion :: Int
reportVersion = 2

-- | The schema the JSON follows, in @programs/agents/kernel/schema/@.
schemaName :: Text
schemaName = "review-report.v" <> tshow reportVersion <> ".schema.json"

{- | The report as 'schemaName' states it. A finished run adds its review:
the verdict, or why it has none, the lead's assessment, the requirements,
the files read and left unread, what the review posts, the summary alone
it posts when GitHub refuses the review's anchors, each inline finding's why
and fix in its bullet, and each finding.
-}
json :: ReviewReport -> Value
json report =
    object $
        [ "version" .= reportVersion
        , "run"
            .= object
                [ "id" .= runIdText report.run
                , "status" .= statusName (statusOf report.outcome)
                ]
        , "pr" .= urlText report.pr
        , "headSha" .= fmap shaText report.headSha
        , "round" .= roundNumber report.round
        ]
            <> case report.outcome of
                Unfinished _ -> []
                Finished hunks view -> reviewJson hunks view

reviewJson :: Hunks -> ReviewView -> [(Aeson.Key, Value)]
reviewJson hunks view =
    [ "verdict" .= verdictName (verdictOf view)
    , "shortfalls" .= map shortfallJson view.shortfalls
    , "coverage"
        .= object ["read" .= view.filesRead.read, "total" .= view.filesRead.total]
    , "assessment" .= fmap nonBlankText view.assessment
    , "requirements" .= map requirementJson (Map.toList view.requirements)
    , "uncovered" .= uncoveredJson view.uncovered
    , "rendered"
        .= object
            [ "summary" .= markdownText rendered.summary
            , "inline" .= map inlineJson rendered.inline
            , "fallback" .= markdownText rendered.fallback
            ]
    , "findings"
        .= [ findingJson finding (reported hunks view.round (finding, decision))
           | (finding, decision) <- view.findings
           ]
    ]
  where
    rendered = render hunks view

requirementJson :: (RequirementId, (Judgement, Maybe NonBlank)) -> Value
requirementJson (rid, (judgement, reason)) =
    object $
        [ "id" .= requirementIdText rid
        , "verdict" .= judgementName judgement
        ]
            <> foldMap (\why -> ["reason" .= nonBlankText why]) reason

{- | Each aspect's unread files by its rule id, written even when none is
left, so an absent field means only an older kernel wrote the report.
-}
uncoveredJson :: Map ReviewerId (Set Path) -> Map Text [Text]
uncoveredJson =
    fmap (map pathText . Set.toAscList) . Map.mapKeysWith Set.union ruleText

{- | GitHub's review comment fields by their names: @line@ the last line,
@startLine@ the first only when the comment spans more than one.
-}
inlineJson :: InlineComment -> Value
inlineJson comment =
    object
        ( [ "path" .= pathText comment.path
          , "line" .= lineNumber (linesEnd comment.lines)
          , "body" .= markdownText comment.body
          ]
            <> [ "startLine" .= lineNumber (linesStart comment.lines)
               | Just _ <- [rangeEnd comment.lines]
               ]
        )

-- | A SARIF @result@, by its names; what SARIF has no name for is a property.
findingJson :: Finding FindingId -> Reported -> Value
findingJson finding stated =
    object $
        [ "ruleId" .= ruleText (lane finding)
        , "level" .= levelName (level stated.severity)
        , "message" .= object ["text" .= nonBlankText finding.title]
        , "locations" .= [locationJson finding.location]
        , "partialFingerprints"
            .= object ["reviewFinding/v1" .= fingerprintText (fingerprint finding)]
        , "baselineState" .= baselineName stated.baseline
        , "suppressions" .= suppressions stated.shown
        , "properties"
            .= object
                ( [ "findingId" .= findingIdText finding.id
                  , "severity" .= severityName stated.severity
                  , "reviewer" .= aspectText (lane finding)
                  , "placement" .= placementName stated.shown
                  ]
                    <> shownProperties stated.shown
                )
        ]
            <> taxa stated.shown

{- | What the lead decided, as properties: a kept finding's category and its
data, a dropped one's reason and evidence. Keys camelCase (SARIF §3.8.1),
values the log's wire names.
-}
shownProperties :: Shown -> [(Aeson.Key, Value)]
shownProperties = \case
    Posted category _ ->
        ("category" .= categoryCaseText (categoryCase category)) : case category of
            Bug confidence -> [confidenceJson confidence]
            Security confidence _ -> [confidenceJson confidence]
            DataIntegrity confidence -> [confidenceJson confidence]
            Requirement rid -> ["requirement" .= requirementIdText rid]
            Performance -> []
            Design -> []
            Rule path -> ["rulePath" .= pathText path]
            Tests -> []
            Other -> []
    Suppressed reason ->
        ("discardReason" .= dropReasonCaseText (dropReasonCase reason)) : case reason of
            Discarded discard -> case discard.reason of
                Duplicate fid -> ["duplicateOf" .= findingIdText fid]
                FalsePositive path line ->
                    ["evidence" .= physicalLocationJson path [lineRegion line line]]
                OutsideDiff -> []
                Disputed _ -> []
            Fixed -> []
            Refuted -> []
  where
    confidenceJson confidence = "confidence" .= confidenceText confidence

{- | A Security finding's CWE as a taxon reference (SARIF §3.27.8), into
the CWE taxonomy by its name, the id the CWE's number.
-}
taxa :: Shown -> [(Aeson.Key, Value)]
taxa = \case
    Posted category _ -> case category of
        Security _ (Just cwe) ->
            [ "taxa"
                .= [ object
                        [ "id" .= tshow (cweNumber cwe)
                        , "toolComponent" .= object ["name" .= ("CWE" :: Text)]
                        ]
                   ]
            ]
        Security _ Nothing -> []
        Bug _ -> []
        DataIntegrity _ -> []
        Requirement _ -> []
        Performance -> []
        Design -> []
        Rule _ -> []
        Tests -> []
        Other -> []
    Suppressed _ -> []

locationJson :: Location -> Value
locationJson location =
    object
        [ "physicalLocation" .= case location of
            InFile file -> physicalLocationJson file []
            AtLines file lines' ->
                physicalLocationJson file [lineRegion (linesStart lines') (linesEnd lines')]
        ]

-- | A SARIF @physicalLocation@: the file, and the region in it, if any.
physicalLocationJson :: Path -> [(Aeson.Key, Value)] -> Value
physicalLocationJson path region =
    object (("artifactLocation" .= object ["uri" .= pathText path]) : region)

lineRegion :: Line -> Line -> (Aeson.Key, Value)
lineRegion start end =
    "region"
        .= object ["startLine" .= lineNumber start, "endLine" .= lineNumber end]

-- | A suppressed finding's one suppression: the lead's drop, with its reason.
suppressions :: Shown -> [Value]
suppressions = \case
    Posted _ _ -> []
    Suppressed reason ->
        [ object
            [ "kind" .= ("external" :: Text)
            , "status" .= ("accepted" :: Text)
            , "justification" .= justification reason
            ]
        ]

{- | Why the lead dropped it, in the lead's words where it gave some: the
note, else the dispute, else the reason's label.
-}
justification :: DropReason -> Text
justification reason = case reason of
    Discarded discard -> case discard.note of
        Just note -> nonBlankText note
        Nothing -> case discard.reason of
            Disputed why -> nonBlankText why
            Duplicate _ -> label
            FalsePositive _ _ -> label
            OutsideDiff -> label
    Fixed -> label
    Refuted -> label
  where
    label = dropReasonCaseLabel (dropReasonCase reason)

placementName :: Shown -> Text
placementName = \case
    Posted _ (Inline _ _) -> "inline"
    Posted _ (InlineEnd _ _) -> "inline"
    Posted _ Summary -> "summary"
    Suppressed _ -> "unposted"

verdictName :: Verdict -> Text
verdictName = \case
    Judged Mergeable -> "mergeable"
    Judged ChangesNeeded -> "changes_needed"
    Judged DontMerge -> "dont_merge"
    Incomplete _ -> "incomplete"

-- | A shortfall by its @kind@, with the id of the reviewer whose slot it names.
shortfallJson :: Shortfall -> Value
shortfallJson = \case
    NoPlan -> object ["kind" .= ("no_plan" :: Text)]
    SlotFailed reviewer -> slotJson "slot_failed" reviewer
    SlotUnsettled reviewer -> slotJson "slot_unsettled" reviewer
    NoDiff -> object ["kind" .= ("no_diff" :: Text)]
    LowCoverage _ -> object ["kind" .= ("low_coverage" :: Text)]
  where
    slotJson kind reviewer =
        object ["kind" .= (kind :: Text), "reviewer" .= reviewerIdText reviewer]

baselineName :: BaselineState -> Text
baselineName = \case
    New -> "new"
    Unchanged -> "unchanged"
    Updated -> "updated"
    Absent -> "absent"

levelName :: Level -> Text
levelName = \case
    Error -> "error"
    Warning -> "warning"
    Note -> "note"

{- | SARIF's @baselineState@: a finding raised this round is new; an
earlier one kept at its posted severity is unchanged, at another updated;
one fixed since is absent; one refuted or rejected still stands as posted.
-}
data BaselineState = New | Unchanged | Updated | Absent
    deriving stock (Eq, Show, Enum, Bounded)

-- | SARIF's @level@ (§3.27.10), never its @kind@: every finding is a problem.
data Level = Error | Warning | Note
    deriving stock (Eq, Show, Enum, Bounded)

level :: Severity -> Level
level = \case
    Blocker -> Error
    Major -> Error
    Minor -> Warning
    Nit -> Note

{- | Where the report shows a finding: kept in its category and posted where
'placement' put it, or suppressed by the lead's drop, with its reason, and
posted nowhere.
-}
data Shown = Posted Category Placement | Suppressed DropReason
    deriving stock (Eq, Show)

{- | A finding as the report states it. The severity is the one its level
derives from: the kept one, else the one it was raised or posted at.
-}
data Reported = Reported {baseline :: BaselineState, severity :: Severity, shown :: Shown}
    deriving stock (Eq, Show)

reported :: Hunks -> Round -> (Finding FindingId, Decision) -> Reported
reported hunks current (finding, decision) = case (origin current finding.id, decision) of
    (ThisRound, Kept kept category) -> Reported New kept (posted kept category)
    (ThisRound, Dropped reason) -> Reported New finding.severity (Suppressed reason)
    (Earlier _, Kept kept category)
        | kept == finding.severity -> Reported Unchanged kept (posted kept category)
        | otherwise -> Reported Updated kept (posted kept category)
    (Earlier _, Dropped Fixed) -> Reported Absent finding.severity (Suppressed Fixed)
    (Earlier _, Dropped Refuted) -> Reported Unchanged finding.severity (Suppressed Refuted)
    (Earlier _, Dropped reason@(Discarded _)) ->
        Reported Unchanged finding.severity (Suppressed reason)
  where
    posted kept category =
        Posted category (placement hunks current (KeptFinding finding kept category))
