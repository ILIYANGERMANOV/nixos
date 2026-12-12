{- | The CLI's and the hand-back protocol's spellings of the run's events:
an event's type, a stop on the wire, a task's state as @state record task@
names it, the task and breakdown files, and a span's token counts, a model
and a watchdog wait, which the hooks and the log spell alike. The log's payload is "Data.Payload.Event"'s.
-}
module State.Run.Codec (
    eventType,
    areaText,
    stopText,
    reasonText,
    handoverReasonText,
    sliceEndingText,
    stopToken,
    stopWire,
    parseStopLine,
    judgementText,
    flowText,
    waitingText,
    tokenWordText,
    tokenWordName,
    shaText,
    urlText,
    taskIdText,
    branchText,
    repoText,
    taskStateName,
    taskStateKind,
    taskStateArgs,
    prStates,
    topicText,
    ijsonNatural,
    instructionKindText,
    usageData,
    usageOf,
    responseData,
    responseOf,
    responseModelOf,
    modelData,
    modelOf,
    watchdogWaitData,
    watchdogWaitOf,
) where

import Data.Aeson (Object, (.:), (.:?), (.=))
import Data.Aeson.Types (Parser, Series)

import Data.List (sortOn)
import Data.Maybe (listToMaybe)
import Data.Text (Text)
import Data.Text qualified as Text
import Numeric.Natural (Natural)
import State.Category.Step (eventText)
import State.Role (flowText)
import State.Run.Event (
    EpicMove (..),
    Event (..),
    HandoverReason (..),
    InstructionKind (..),
    Model (..),
    ModelId (..),
    Provider (..),
    Response (..),
    ReviewerMove (..),
    SliceEnding (..),
    SliceMove (..),
    Stop (..),
    StopReason (..),
    TaskState (..),
    TokenWord (..),
    Url,
    Usage (..),
    Waiting (..),
    namedModel,
    parseModelId,
    tookEvent,
 )
import State.Run.Gap (Closure (..), GapMove (..))
import State.Run.IJson (maxIJsonInteger)
import State.Run.Observation (
    Attempts (..),
    HttpStatus (..),
    WatchdogWait (..),
    observationType,
    parseAttempts,
    parseHttpStatus,
    watchdogWait,
 )
import State.Run.SelfResume (selfResumeType)
import State.Show (parseTimeText, timeText)
import State.Step.Artifact (
    areaText,
    branchText,
    judgementText,
    repoText,
    shaText,
    taskIdText,
    topicText,
    urlText,
 )

eventType :: Event -> Text
eventType = \case
    Started _ -> "started"
    Extended _ -> "extend"
    Gapped _ -> "gap"
    Took scope outcome -> eventText (tookEvent scope outcome)
    Stopped _ -> "stop"
    Reopened _ -> "reopened"
    Overridden _ _ -> "overridden"
    Refused _ -> "refused"
    Asked _ _ -> "asked"
    RetaggedSecurity _ -> "retagged"
    RuledOn _ _ -> "ruled"
    Forwarded _ _ -> "forwarded"
    Answered {} -> "answered"
    QuestionParked _ _ -> "parked"
    Spawning _ -> "spawning"
    Spawned _ -> "spawned"
    Resumed _ _ -> "resumed"
    Gone _ _ -> "gone"
    HandedBack {} -> "handed_back"
    TaskMoved _ _ -> "task"
    Held _ _ -> "held"
    ActedOn _ _ -> "acted"
    TaskAdded _ _ -> "task_added"
    TaskChanged _ _ -> "task_changed"
    TaskDropped _ -> "task_dropped"
    Restarted -> "restarted"
    WorkerHandedBack _ _ -> "worker_handed_back"
    AgentEnded _ -> "agent_ended"
    Voided _ _ -> "voided"
    WorktreeMoved _ _ -> "worktree_moved"
    ArtifactLogged {} -> "artifact"
    Noted {} -> "note"
    Retiered _ _ -> "retiered"
    HandedOver _ -> "handover"
    SessionStarted _ -> "session_started"
    GapMoved _ move -> case move of
        Propose _ -> "gap_fix_proposed"
        Close (Fixed _) -> "gap_fixed"
        Close (WontFix _) -> "gap_wont_fix"
    GapSourced _ _ -> "gap_sourced"
    SpanStarted _ -> "span_started"
    SpanEnded {} -> "span_ended"
    EpicMoved _ move -> case move of
        Opens _ _ -> "epic_opened"
        Readies _ -> "epic_ready"
        Merges -> "epic_merged"
    TaskHead _ _ -> "task_head"
    TaskBaseChanged {} -> "task_base_changed"
    Instructed _ _ -> "instructed"
    UserNeeded _ -> "user_needed"
    UserNeededDone _ _ -> "user_needed_done"
    StopgapSet {} -> "stopgap_set"
    StopgapUnset _ _ -> "stopgap_unset"
    SliceAdded _ -> "slice_added"
    SliceChanged _ -> "slice_changed"
    SliceDropped _ -> "slice_dropped"
    SliceMoved _ move -> case move of
        WorkerSent _ -> "slice_spawned"
        WorkerStopped -> "slice_stopped"
        WorkerEnded _ _ -> "slice_handed_back"
        SliceMerged _ _ -> "slice_merged"
        WorktreeCut _ -> "slice_worktree"
    RequirementAdded _ _ -> "requirement_added"
    RequirementChanged _ _ -> "requirement_changed"
    RequirementDropped _ -> "requirement_dropped"
    FedBack _ _ -> "feedback"
    ReviewerPlanted _ -> "reviewer_planted"
    ReviewerDropped _ -> "reviewer_dropped"
    ReviewerMoved _ move -> case move of
        ReviewerSent -> "reviewer_spawned"
        ReviewerHandedBack _ _ -> "reviewer_handed_back"
    ReviewGathered _ _ -> "gathered"
    CausesListed _ -> "causes_listed"
    CauseOwned _ _ -> "cause_owned"
    ShardPlanned _ -> "shard"
    ShardDropped _ -> "shard_dropped"
    FileDeferred _ _ -> "file_deferred"
    FileReviewed {} -> "file_reviewed"
    FindingRaised {} -> "finding"
    FindingTriaged _ _ -> "triaged"
    ConcernDropped _ _ -> "concern_dropped"
    RequirementJudged {} -> "requirement_judged"
    Observed observation -> observationType observation
    SelfResumed step -> selfResumeType step

-- | An instruction's kind, as @state record instructed@ and the log spell it.
instructionKindText :: InstructionKind -> Text
instructionKindText = \case
    GoalInstruction -> "goal"
    ScopeInstruction -> "scope"
    RuleInstruction -> "rule"
    PermissionInstruction -> "permission"

-- | A hand-back token as line 1 opens with it, on the wire (#360).
tokenWordText :: TokenWord -> Text
tokenWordText = \case
    ReadyWord -> "READY"
    NeedsDecisionWord -> "NEEDS_DECISION"
    AwaitWord -> "AWAIT"
    BlockedWord -> "BLOCKED"
    FailedWord -> "FAILED"

-- | A hand-back token as the log and @state resume@ spell it: its wire word in lowercase.
tokenWordName :: TokenWord -> Text
tokenWordName = Text.toLower . tokenWordText

-- | A hand-over's reason, as the log and the CLI spell it.
handoverReasonText :: HandoverReason -> Text
handoverReasonText = \case
    Context -> "context"
    User -> "user"
    Crash -> "crash"

-- | How a slice's worker handed back, as the log spells it.
sliceEndingText :: SliceEnding -> Text
sliceEndingText = \case
    BriefDone -> "done"
    BriefFailed -> "failed"
    BriefHandedOver -> "handed_over"

{- | A stop on the wire (#360): its hand-back token, and the prefix its why
takes there: the hand-back's spelling of a stop. The log's is
"Data.Payload.Event"'s @reason@ and @detail@.
-}
stopToken :: StopReason -> (TokenWord, Text)
stopToken = \case
    Blocked -> (BlockedWord, "")
    Failed -> (FailedWord, "")
    Replan -> (NeedsDecisionWord, "plan wrong: ")
    OutOfRounds -> (BlockedWord, "out of rounds: ")

-- | A stop's hand-back token and its payload.
stopWire :: Stop -> (Text, Text)
stopWire stop = (tokenWordText word, prefix <> stop.why)
  where
    (word, prefix) = stopToken stop.reason

-- | The stop a hand-back's line 1 says, if it says one.
parseStopLine :: Text -> Maybe Stop
parseStopLine line = parseStop word (Text.drop 1 payload)
  where
    (word, payload) = Text.breakOn " " line

{- | The prefixed reasons are tried first, so @BLOCKED out of rounds: x@ reads as
'OutOfRounds', as the wire cannot tell it from a 'Blocked' whose why says so.
-}
parseStop :: Text -> Text -> Maybe Stop
parseStop token payload =
    listToMaybe
        [ Stop reason why
        | reason <- sortOn (Text.null . snd . stopToken) [minBound .. maxBound]
        , let (word, prefix) = stopToken reason
        , tokenWordText word == token
        , Just why <- [Text.stripPrefix prefix payload]
        ]

-- | The states that name their PR, by the name 'taskStateName' gives each: @state record task@'s.
prStates :: [(Text, Url -> TaskState)]
prStates =
    [ ("ci", InCi)
    , ("review", InReview)
    , ("merged", Merged)
    , ("kept", Kept)
    , ("round", Round)
    , ("delivered", Delivered)
    ]

-- | As @state record task@ names it.
taskStateName :: TaskState -> Text
taskStateName = \case
    InCi _ -> "ci"
    InReview _ -> "review"
    Merged _ -> "merged"
    Kept _ -> "kept"
    Round _ -> "round"
    Parked _ _ -> "parked"
    Delivered _ -> "delivered"

{- | A task state as its status (#552's Appendix B section F) and the log's
@kind@ spell it; @state record task@'s name is 'taskStateName'.
-}
taskStateKind :: TaskState -> Text
taskStateKind = \case
    InCi _ -> "in_ci"
    InReview _ -> "in_review"
    Merged _ -> "merged"
    Kept _ -> "kept"
    Round _ -> "round"
    Parked _ _ -> "parked"
    Delivered _ -> "delivered"

-- | The arguments @state record task@ takes after the task's id for this state.
taskStateArgs :: TaskState -> Text
taskStateArgs moved =
    Text.unwords $
        taskStateName moved : case moved of
            InCi pr -> [urlText pr]
            InReview pr -> [urlText pr]
            Merged pr -> [urlText pr]
            Kept pr -> [urlText pr]
            Round pr -> [urlText pr]
            Parked why pr -> why : maybe [] (\url -> ["--pr", urlText url]) pr
            Delivered pr -> [urlText pr]

-- | #360's @AWAIT <what> <refs>@: what a run hands up to be waited on.
waitingText :: Waiting -> Text
waitingText = \case
    Ci -> "ci"
    Merge -> "merge"

-- | A stop as a person reads it: its reason, then why.
stopText :: Stop -> Text
stopText stop = reasonText stop.reason <> " " <> stop.why

reasonText :: StopReason -> Text
reasonText = \case
    Blocked -> "blocked"
    Failed -> "failed"
    Replan -> "replan"
    OutOfRounds -> "rounds"

{- | An I-JSON integer (RFC 7493 s2.2): under 2^53, so every JSON reader
reads it exactly. One at or above does not fit, so its row reads as
'Unknown'. The bound is sound for a voided seq: @appendTo@
("State.Run.Fold") logs a void only of a seq the run already logged, and no
run logs 2^53 events.
-}
ijsonNatural :: Natural -> Parser Natural
ijsonNatural n
    | toInteger n <= maxIJsonInteger = pure n
    | otherwise = fail (show n <> " is no I-JSON integer: it is 2^53 or more")

{- | A span's token counts, GenAI's @gen_ai.usage.*@: a count not reported is
left out, never 0. GenAI names no context peak, so @context_peak_tokens@ is
our own name, after its usage keys.
-}
usageData :: Usage -> Series
usageData usage =
    foldMap ("input_tokens" .=) usage.inputTokens
        <> foldMap ("output_tokens" .=) usage.outputTokens
        <> foldMap ("cache_read_input_tokens" .=) usage.cacheReadTokens
        <> foldMap ("cache_write_input_tokens" .=) usage.cacheWriteTokens
        <> foldMap ("context_peak_tokens" .=) usage.contextPeakTokens

{- | A span's token counts from the hook's @usage@ or the log's payload: a
count left out is not reported; one that is no I-JSON integer is refused.
-}
usageOf :: Object -> Parser Usage
usageOf obj =
    Usage
        <$> count "input_tokens"
        <*> count "output_tokens"
        <*> count "cache_read_input_tokens"
        <*> count "cache_write_input_tokens"
        <*> count "context_peak_tokens"
  where
    count key = obj .:? key >>= traverse ijsonNatural

{- | What a span's requests got back, flat in the log's payload: its token
counts and @response_model@ (GenAI's @gen_ai.response.model@), each left
out when not reported.
-}
responseData :: Response -> Series
responseData response =
    usageData response.usage
        <> foldMap (\(ModelId name) -> "response_model" .= name) response.responseModel

-- | 'responseData' read back: a line from before models were recorded names none.
responseOf :: Object -> Parser Response
responseOf obj = Response <$> usageOf obj <*> responseModelOf obj

{- | The model that answered, the hook's or the log's @response_model@:
left out or null is none, empty is refused. Optional on the hook too, so an
adapter older than the key still reads.
-}
responseModelOf :: Object -> Parser (Maybe ModelId)
responseModelOf obj =
    obj .:? "response_model"
        >>= traverse (maybe (fail "response_model: empty") pure . parseModelId)

{- | A model by OpenTelemetry's GenAI keys, each left out when unknown:
@request_model@ (@gen_ai.request.model@) and @provider_name@
(@gen_ai.provider.name@), as in
<https://github.com/open-telemetry/semantic-conventions-genai/blob/main/docs/gen-ai/client-invoke-agent.md>.
-}
modelData :: Maybe Model -> Series
modelData = foldMap $ \model ->
    "request_model" .= model.name
        <> foldMap (\(Provider provider) -> "provider_name" .= provider) model.provider

{- | A model from the hook's session start or the log's payload: a key left
out or @null@ is unknown, so a line before providers reads as none. A
provider with no model is refused ('namedModel'), as @agent_hook.py@'s
@parse_model@ does.
-}
modelOf :: Object -> Parser (Maybe Model)
modelOf obj = do
    name <- obj .:? "request_model"
    provider <- obj .:? "provider_name"
    case namedModel name (Provider <$> provider) of
        Right model -> pure model
        Left (Provider alone) ->
            fail ("provider_name " <> show (alone :: Text) <> " names no request_model")

{- | A watchdog wait: its times RFC 3339 UTC to the millisecond ('timeText'),
its status OpenTelemetry's @http.response.status_code@.
-}
watchdogWaitData :: WatchdogWait -> Series
watchdogWaitData wait =
    "start_time" .= timeText wait.start
        <> "end_time" .= timeText wait.end
        <> "attempts" .= wait.attempts.attemptCount
        <> "http_response_status_code" .= wait.status.statusCode

-- | A watchdog wait from the hook's @waits@ or the log's payload.
watchdogWaitOf :: Object -> Parser WatchdogWait
watchdogWaitOf obj = do
    from <- timeAt "start_time"
    to <- timeAt "end_time"
    tries <- countAt "attempts" >>= orFail "no attempt" . parseAttempts
    got <-
        countAt "http_response_status_code"
            >>= orFail "no HTTP status code" . parseHttpStatus
    orFail "a watchdog wait ends before it starts" (watchdogWait from to tries got)
  where
    timeAt key = obj .: key >>= \raw -> orFail ("no time " <> show raw) (parseTimeText raw)
    countAt key = obj .: key >>= ijsonNatural
    orFail why = maybe (fail why) pure
