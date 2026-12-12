-- | Generators of log lines, and builders of a run's log for the fold's specs.
module State.Run.EventGen (
    genEnvelope,
    genEvent,
    genAgentGone,
    genStop,
    genAction,
    genStanding,
    genTier,
    genFacts,
    genInstruction,
    genStopgapEvent,
    genStopgapAt,
    genStopgapKeyText,
    genJson,
    genIJson,
    genObject,
    stopgapKey,
    ijson,
    genOutcomeNamed,
    outcomeNames,
    genPicks,
    genVerdicts,
    genRunId,
    genQId,
    genQuestion,
    genReading,
    genProposal,
    genBasis,
    genReply,
    genText,
    genVerbatim,
    genRunLabel,
    genRunLabels,
    runLabels,
    unlabelled,
    untiered,
    genItem,
    genOneLine,
    bareGap,
    genTasks,
    genTaskAt,
    genTaskId,
    genAgentRole,
    genWorker,
    genTaskRef,
    genSliceId,
    genSlice,
    genFixProblem,
    genShardId,
    genShardRef,
    genRaisedIn,
    Split (..),
    splitPlan,
    genSplitRef,
    genShard,
    genSource,
    genSourceOf,
    genLines,
    genLineCounts,
    genCheckout,
    shardId,
    shardIds,
    plannedShard,
    genRequirementId,
    genRequirement,
    genReviewer,
    genSlot,
    causeId,
    genCauseId,
    genOwner,
    genLaneSlot,
    genPlaced,
    requirementId,
    sliceId,
    sliceOf,
    genDepsEdit,
    genSeq,
    titled,
    corrected,
    verbatim,
    epicNamed,
    genEpicName,
    genEpicMove,
    genSha,
    genSaid,
    genTaskState,
    tasksOf,
    listedOf,
    oneLine,
    gapText,
    runId,
    absolutePath,
    uri,
    replacing,
    run,
    start,
    started,
    fuelSet,
    genStart,
    genPrincipal,
    genShape,
    genRunFlow,
    genArtifact,
    genSpanEnding,
    genTold,
    genUsage,
    genResponse,
    genModel,
    genObservation,
    genWakeDecision,
    aWait,
    genSelfResume,
    genGap,
    genGapLine,
    genGapMove,
    genNonBlank,
    genFileArtifact,
    genAbsPath,
    genUri,
    genRepo,
    genTime,
    line,
    lineOf,
    hookLine,
    logOf,
) where

import Data.Aeson (Object, Value (..), toJSON)
import Data.Aeson.Key qualified as Key
import Data.Aeson.KeyMap qualified as KeyMap
import Data.List (intercalate)
import Data.List.NonEmpty (NonEmpty (..))
import Data.List.NonEmpty qualified as NonEmpty
import Data.Map.Strict qualified as Map
import Data.Maybe (fromMaybe)
import Data.Set (Set)
import Data.Set qualified as Set
import Data.Text (Text)
import Data.Text qualified as Text
import Data.Time (UTCTime (..), addUTCTime, picosecondsToDiffTime)
import Data.Time.Calendar (Day (..))
import Hedgehog (Gen)
import Hedgehog.Gen qualified as Gen
import Hedgehog.Range qualified as Range
import Numeric.Natural (Natural)
import State.Artifact (
    AbsPath,
    Artifact (File),
    FileArtifact (..),
    FileRef (..),
    Size (..),
    Uri,
    absPath,
    parseUri,
    sha256Of,
 )
import State.Artifact qualified as Registry (Artifact (Url))
import State.Category.FlowGen (genScopePath)
import State.Category.Fuel (Fuel (..))
import State.Category.Step (EventName, Outcome, SomeOutcome (..))
import State.LineCounts (LineCounts (..), Lines (..))
import State.Protocol.Advice (Action, Assignment (..), End (..))
import State.Protocol.Advice qualified as Advice
import State.Protocol.Record (Option, commandOption)
import State.Requirement (Version (..))
import State.Requirement qualified as Requirement
import State.Review.Cause qualified as Cause
import State.Review.FindingGen (requirementId)
import State.Review.FindingGen qualified as Review
import State.Review.Fixtures qualified as ReviewFixture
import State.Review.Handback (Concern (..))
import State.Review.Log qualified as Log
import State.Review.Render (Hunk (..))
import State.Review.Reviewer (LockedReviewer (..), Reviewer (..), reviewerId)
import State.Review.Seed (
    DiffFacts (..),
    Tier (..),
    Tiered (..),
    Triviality (NotTrivial),
    noFacts,
 )
import State.Review.Slot (Placed (..), Slot (..))
import State.Role (drawnOutcomes)
import State.Run.Ask (
    Above (..),
    Basis (..),
    Decision (..),
    OneLine,
    Proposal (..),
    QId (..),
    Question (..),
    Reading (..),
    parseOneLine,
 )
import State.Run.Event
import State.Run.Fold (Triaging (..), Worker (..), WorkerNode (OnNoNode))
import State.Run.Gap (
    Closure (..),
    Evidence (..),
    Gap (Gap),
    GapArea (..),
    GapLine (..),
    GapMove (..),
    GapText,
    draft,
    filed,
    gapTextText,
    parseGapText,
 )
import State.Run.HandbackRefusal qualified as HandbackRefusal
import State.Run.IJson (IJson, ijsonOf, parseIJson)
import State.Run.Id (
    EventRef (..),
    Key (..),
    ShardId,
    breaksLine,
    newShardId,
    newSliceId,
    parseEventId,
 )
import State.Run.Lifecycle (Standing (..))
import State.Run.Observation (
    Observation (..),
    Quiet (..),
    WakeDecision (..),
    WatchdogWait,
    parseAttempts,
    parseHttpStatus,
    watchdogWait,
 )
import State.Run.SelfResume (
    Launch (..),
    SelfResume (..),
    Successor (..),
    Tokens (..),
 )
import State.Run.Stopgap (StopgapAt (..), StopgapKey, parseStopgapKey)
import State.Run.Tier qualified as RunTier
import State.Run.Trigger (Trigger (..))
import State.Step.Artifact (
    ShellPath,
    knownNonBlank,
    nonBlankText,
    parseEpicName,
    shellPath,
 )
import State.Step.Build (Outcome (..))
import State.Step.Catalog (AnyOutcome (..), Layer (..), outcome, outcomeEvent)
import State.Step.Fan (Outcome (..), fanOuts)
import State.Step.Fuel (Outcome (..))
import State.Step.Gather (Outcome (..))
import State.Step.Pick qualified as Pick
import State.Step.Plan (Correction, Outcome (..), parseCorrection)
import State.Step.Review (Outcome (..))
import State.Step.ReviewRun (Outcome (..))
import State.Step.Ship (Outcome (..))
import State.Step.Ticket (Outcome (..))

genEnvelope :: Gen Envelope
genEnvelope =
    Envelope
        <$> Gen.choice [pure Cli, Hook <$> genDigest]
        <*> Gen.integral (Range.linear 1 100000)
        <*> genTime
        <*> genRunId
        <*> Gen.maybe genSha
        <*> Gen.maybe (Gen.mapMaybe parseSessionId genText)
        <*> genEvent

genEvent :: Gen Event
genEvent =
    Gen.choice
        [ Started <$> genStart
        , Extended <$> genText
        , Gapped <$> genGap
        , Took <$> genScopePath <*> (Gen.element templates >>= like)
        , Stopped <$> genStop
        , Reopened <$> genText
        , Overridden . StateName <$> genText <*> genText
        , Refused <$> (Note . RefusalCode <$> genText <*> genText <*> genText)
        , Asked
            <$> (Asking <$> genQuestion <*> (StateName <$> genText) <*> genAsker)
            <*> genRunLabels
        , RetaggedSecurity <$> genQId
        , RuledOn <$> genQId <*> genProposal
        , Forwarded <$> genQId <*> genAbove
        , Answered <$> genQId <*> genReply <*> genAbove
        , QuestionParked <$> genQId <*> genOneLine
        , Spawning <$> genTaskRef
        , Spawned
            <$> ( Child
                    <$> genRunId
                    <*> Gen.choice [Tasked <$> genTaskRef, pure Untasked]
                    <*> genPath
                )
        , Resumed <$> genRunId <*> Gen.maybe genTaskRef
        , Gone <$> genRunId <*> genAgentGone
        , HandedBack <$> genRunId <*> Gen.maybe genTaskRef <*> genSaid
        , TaskMoved <$> genTaskRef <*> genTaskState
        , Held <$> genTaskRef <*> (Url <$> genText)
        , ActedOn <$> genTaskRef <*> (Url <$> genText)
        , TaskAdded <$> genSeq <*> (Gen.int (Range.linear 1 6) >>= genTaskAt)
        , TaskChanged <$> genSeq <*> (Gen.int (Range.linear 1 6) >>= genTaskAt)
        , pure Restarted
        , WorkerHandedBack . AgentRole <$> genText <*> genOneLine
        , AgentEnded . AgentId <$> genText
        , Voided <$> genIJsonNatural <*> genText
        , WorktreeMoved <$> genAbsPath <*> Gen.maybe genRepo
        , genItem
        , Retiered <$> genIJsonNatural <*> Gen.enumBounded
        , HandedOver
            <$> ( Handover
                    <$> Gen.enumBounded
                    <*> genVerbatim
                    <*> Gen.nonEmpty (Range.linear 1 3) genVerbatim
                )
        , SessionStarted
            <$> ( Session
                    <$> Gen.mapMaybe parseHarness genText
                    <*> Gen.maybe genAbsPath
                    <*> Gen.maybe genAbsPath
                    <*> Gen.choice [pure ByInit, ByHarness <$> Gen.enumBounded]
                    <*> Gen.maybe genModel
                )
        , GapMoved <$> genIJsonNatural <*> genGapMove
        , GapSourced <$> genIJsonNatural <*> Gen.enumBounded
        , do
            role <- AgentRole <$> genText
            -- Its own family, which the line leaves out, or another's.
            family <- Gen.choice [pure role, AgentRole <$> genText]
            SpanStarted
                <$> ( SpanStart role family
                        <$> Gen.mapMaybe parseHarness genText
                        <*> genText
                        <*> Gen.maybe (SpanId <$> genIJsonNatural)
                        <*> Gen.maybe genModel
                        <*> Gen.maybe (StateName <$> genText)
                        <*> genCheckout
                    )
        , SpanEnded . SpanId
            <$> genIJsonNatural
            <*> genSpanEnding
            <*> genResponse
            <*> Gen.maybe genSha
        , EpicMoved <$> genEpicName <*> genEpicMove
        , TaskHead <$> genTaskRef <*> genSha
        , TaskDropped <$> genTaskRef
        , TaskBaseChanged
            <$> genTaskRef
            <*> (Gen.int (Range.linear 1 6) >>= genBaseAt)
            <*> genNonBlank
            <*> genDepsEdit
        , Instructed <$> genInstruction <*> Gen.maybe genSeq
        , UserNeeded
            <$> ( Need
                    <$> genNonBlank
                    <*> (Set.fromList <$> Gen.list (Range.linear 0 3) genTaskRef)
                    <*> Gen.maybe genUri
                )
        , UserNeededDone <$> genSeq <*> Gen.maybe genNonBlank
        , genStopgapEvent
        , SliceAdded <$> genSlice
        , SliceChanged <$> genSlice
        , SliceDropped <$> genSliceId
        , SliceMoved
            <$> genSliceId
            <*> Gen.choice
                [ WorkerSent <$> genIJsonNatural
                , pure WorkerStopped
                , WorkerEnded
                    <$> genIJsonNatural
                    <*> Gen.enumBounded
                    <*> Gen.set (Range.linear 0 3) Gen.enumBounded
                , SliceMerged <$> genSha <*> Gen.maybe genLineCounts
                , WorktreeCut <$> genAbsPath
                ]
        , RequirementAdded <$> genRequirementId <*> genRequirement
        , RequirementChanged <$> genRequirementId <*> genNonBlank
        , RequirementDropped <$> genRequirementId
        , FedBack <$> Gen.enumBounded <*> genNonBlank
        , ReviewerPlanted <$> genPlaced
        , ReviewerDropped <$> genSlot
        , ReviewerMoved
            <$> genSlot
            <*> Gen.choice
                [ pure ReviewerSent
                , ReviewerHandedBack <$> genTold <*> Gen.maybe genText
                ]
        , ReviewGathered <$> Gen.enumBounded <*> genSource
        , CausesListed
            <$> ( Cause.Listing
                    <$> Gen.list (Range.linear 0 3) genNonBlank
                    <*> Gen.integral (Range.linear 0 2)
                )
        , CauseOwned <$> genCauseId <*> genOwner
        , ShardPlanned <$> genShard
        , ShardDropped <$> genShardId
        , FileDeferred <$> Review.genPath <*> genNonBlank
        , FileReviewed <$> Review.genReviewerId <*> genShardRef <*> Review.genPath
        , FindingRaised
            <$> genRaise
            <*> Review.genFinding Review.genFindingId Review.genLocation
        , FindingTriaged <$> Review.genFindingId <*> Review.genDecision
        , ConcernDropped <$> Review.genConcernId <*> Review.genDiscard
        , RequirementJudged
            <$> genSlot
            <*> genRequirementId
            <*> Gen.enumBounded
            <*> genNonBlank
        , Observed <$> genObservation
        , SelfResumed <$> genSelfResume
        ]

-- | A note or an artifact: a line a tier ranks.
genItem :: Gen Event
genItem =
    Gen.choice
        [ ArtifactLogged
            <$> genArtifact
            <*> Gen.maybe genIJsonNatural
            <*> Gen.maybe (SpanId <$> genIJsonNatural)
            <*> genRunLabels
            <*> Gen.enumBounded
        , Noted <$> genText <*> genText <*> genRunLabels <*> Gen.enumBounded
        ]

-- | Any observation, of every case.
genObservation :: Gen Observation
genObservation =
    Gen.choice
        [ AgentErrored
            <$> genKey
            <*> Gen.enumBounded
            <*> genText
        , SessionEnded <$> Gen.enumBounded <*> Gen.maybe genIJsonNatural
        , WatchdogWaited <$> genWatchdogWait
        , WakeArmed <$> genQuiet
        , WakeChecked <$> genWakeDecision <*> genQuiet
        , HandoverContext <$> genTokens
        , ResumeContext <$> genTokens
        , ItemLoaded <$> genIJsonNatural <*> genTokens
        , HandbackRefused
            <$> genKey
            <*> genAgentRole
            <*> Gen.maybe (SpanId <$> genIJsonNatural)
            <*> genHandbackRefusal
            <*> genText
        ]

-- | The main agent or a subagent.
genKey :: Gen Key
genKey = Gen.choice [pure Main, AgentKey . AgentId <$> genText]

-- | Any hand-back refusal, of every case.
genHandbackRefusal :: Gen HandbackRefusal.Refusal
genHandbackRefusal =
    Gen.choice
        [ pure HandbackRefusal.NoToken
        , HandbackRefusal.NoArea <$> genText
        , HandbackRefusal.NoSimplified <$> Gen.maybe genSha
        , HandbackRefusal.NotAwaitable <$> genText <*> Gen.maybe genRunId
        , HandbackRefusal.Why <$> genText
        ]

-- | Any wake decision, of every case.
genWakeDecision :: Gen WakeDecision
genWakeDecision = Gen.choice [Woke <$> Gen.enumBounded, Slept <$> Gen.enumBounded]

genQuiet :: Gen Quiet
genQuiet = Quiet <$> Gen.integral (Range.linear 0 (24 * 3600))

-- | Any self-resume step, of every case.
genSelfResume :: Gen SelfResume
genSelfResume =
    Gen.choice
        [ HardStopCrossed <$> genTokens
        , DrainStarted <$> genTokens
        , SpawnRefused <$> Gen.maybe (AgentRole <$> genText) <*> Gen.enumBounded
        , pure DrainFinished
        , SuccessorLaunched
            <$> ( Launch
                    <$> (Successor <$> genNonBlank <*> genNonBlank <*> genNonBlank)
                    <*> Gen.integral (Range.linear 1 50)
                )
        , RelayRefused <$> Gen.enumBounded
        , pure PredecessorEnded
        ]

-- | Any context size, up to two million tokens.
genTokens :: Gen Tokens
genTokens = Tokens <$> Gen.integral (Range.linear 0 2000000)

{- | A wait from and to these times, of this many failed attempts, the last
with this HTTP status: a test's own, so a bad one is the test's bug.
-}
aWait :: UTCTime -> UTCTime -> Natural -> Natural -> WatchdogWait
aWait from to tries got = fromMaybe (error "a test's wait is no wait") $ do
    failed <- parseAttempts tries
    status <- parseHttpStatus got
    watchdogWait from to failed status

-- | A wait of whole milliseconds, its end at or after its start.
genWatchdogWait :: Gen WatchdogWait
genWatchdogWait = do
    from <- genTime
    lasted <- Gen.integral (Range.linear 0 (6 * 3600 * 1000))
    tries <- Gen.mapMaybe parseAttempts (Gen.integral (Range.linear 1 1000))
    got <- Gen.mapMaybe parseHttpStatus (Gen.integral (Range.linear 100 599))
    Gen.just
        (pure (watchdogWait from (addUTCTime (fromInteger lasted / 1000) from) tries got))

-- | An instruction of any kind, its words not blank.
genInstruction :: Gen Instruction
genInstruction =
    Instruction <$> Gen.enumBounded <*> genVerbatim

-- | A user's words, not blank.
genVerbatim :: Gen Verbatim
genVerbatim = Gen.mapMaybe parseVerbatim genText

-- | A stopgap set or unset, anywhere, with its reason.
genStopgapEvent :: Gen Event
genStopgapEvent =
    Gen.choice
        [ StopgapSet <$> genStopgapAt <*> genIJson <*> genNonBlank
        , StopgapUnset <$> genStopgapAt <*> genNonBlank
        ]

-- | A stopgap's place: the run's or a task's, under any valid key.
genStopgapAt :: Gen StopgapAt
genStopgapAt = StopgapAt <$> Gen.maybe genTaskRef <*> genStopgapKey

genStopgapKey :: Gen StopgapKey
genStopgapKey = Gen.mapMaybe parseStopgapKey genStopgapKeyText

{- | A key OpenTelemetry's naming allows: a letter, then letters and digits,
then segments each a delimiter and one or more letters and digits.
-}
genStopgapKeyText :: Gen Text
genStopgapKeyText = do
    first <- Gen.lower
    rest <- alnums 0
    segments <-
        Gen.list (Range.linear 0 3) ((<>) <$> Gen.element [".", "_"] <*> alnums 1)
    pure (Text.cons first rest <> mconcat segments)
  where
    alnums least = Gen.text (Range.linear least 5) (Gen.element (['a' .. 'z'] <> ['0' .. '9']))

-- | Any JSON value, its numbers at the edges of I-JSON's integers.
genJson :: Gen Value
genJson = genJsonOf edgeNumbers

-- | Any JSON object, its keys any text.
genObject :: Gen Object
genObject = genObjectOf edgeNumbers

-- | Numbers at the edges of I-JSON's integers, and past them.
edgeNumbers :: Gen Value
edgeNumbers =
    Number
        <$> Gen.element [0, -1, 7, 1.5, 9007199254740991, 9007199254740992, 1e300]

{- | A stopgap's value: I-JSON, its integers within 2^53-1 either way, under
the cap and not null at the top.
-}
genIJson :: Gen IJson
genIJson =
    Gen.mapMaybe
        (either (const Nothing) Just . ijsonOf)
        ( genJsonOf
            ( Number
                <$> Gen.element [0, -1, 7, 1.5, 1e-300, 9007199254740991, -9007199254740991]
            )
        )

-- | Any JSON value, its numbers drawn from these.
genJsonOf :: Gen Value -> Gen Value
genJsonOf numbers =
    Gen.recursive
        Gen.choice
        [pure Null, Bool <$> Gen.bool, numbers, String <$> genText]
        [ toJSON <$> Gen.list (Range.linear 0 3) (genJsonOf numbers)
        , Object <$> genObjectOf numbers
        ]

genObjectOf :: Gen Value -> Gen Object
genObjectOf numbers =
    KeyMap.fromList
        <$> Gen.list
            (Range.linear 0 3)
            ((,) . Key.fromText <$> genText <*> genJsonOf numbers)

-- | Any gap: its evidence of both kinds, none to a few.
genGap :: Gen Gap
genGap =
    Gap
        <$> Gen.enumBounded
        <*> Gen.enumBounded
        <*> Gen.enumBounded
        <*> (GapArea <$> genOneLine)
        <*> Gen.mapMaybe parseGapText genText
        <*> (AgentRole <$> genText)
        <*> Gen.list (Range.linear 0 3) genEvidence

{- | A @Gap:@ line of either form: a malformed one's first word is no gap
source or kind; a well-formed one's text holds no blank word, as a line
reads it back.
-}
genGapLine :: Gen GapLine
genGapLine =
    Gen.choice
        [ WellFormed
            <$> Gen.enumBounded
            <*> Gen.enumBounded
            <*> Gen.enumBounded
            <*> words'
        , Malformed . gapText . ("about " <>) . gapTextText <$> words'
        ]
  where
    words' =
        gapText . Text.unwords
            <$> Gen.list (Range.linear 1 4) (Gen.text (Range.linear 1 8) Gen.alphaNum)

genEvidence :: Gen Evidence
genEvidence =
    Gen.choice
        [OfEvent <$> (EventRef <$> genRunId <*> genIJsonNatural), OfUrl <$> genUri]

-- | A gap with this text and the defaults, met at plan by the engineer.
bareGap :: Text -> Gap
bareGap = filed (GapArea (oneLine "plan")) (AgentRole "engineer") . draft . gapText

-- | Any status event's move: a fix proposed, fixed or not to be fixed.
genGapMove :: Gen GapMove
genGapMove =
    Gen.choice
        [ Propose <$> genUri
        , Close . Fixed <$> genUri
        , Close . WontFix <$> genOneLine
        ]

-- | Each way a span ends: a hand-back of any token, or none with or without a closing message.
genSpanEnding :: Gen SpanEnding
genSpanEnding =
    Gen.choice
        [ WithHandback <$> genTold <*> genText
        , pure (NoHandback Nothing)
        , NoHandback . Just <$> genText
        ]

-- | A hand-back as told: by any token, or rejected with a reason.
genTold :: Gen Told
genTold =
    Gen.choice
        [ Told <$> Gen.enumBounded
        , Concerned
            <$> Gen.enumBounded
            <*> (Concern <$> Gen.nonEmpty (Range.linear 1 3) genText)
        , Rejected <$> genNonBlank
        ]

-- | Token counts, each reported or not, independently.
genUsage :: Gen Usage
genUsage =
    Usage
        <$> Gen.maybe genIJsonNatural
        <*> Gen.maybe genIJsonNatural
        <*> Gen.maybe genIJsonNatural
        <*> Gen.maybe genIJsonNatural
        <*> Gen.maybe genIJsonNatural

-- | Token counts and the model that answered, each reported or not.
genResponse :: Gen Response
genResponse = Response <$> genUsage <*> Gen.maybe (Gen.mapMaybe parseModelId genText)

-- | A model, its provider told or not.
genModel :: Gen Model
genModel = Model <$> genText <*> Gen.maybe (Provider <$> genText)

-- | Any epic move: an open on a repo and branch, a ready with its PR, a merge.
genEpicMove :: Gen EpicMove
genEpicMove =
    Gen.choice
        [ Opens <$> genRepo <*> (Branch <$> genText)
        , Readies . Url <$> genText
        , pure Merges
        ]

-- | A file artifact of any kind, or a URL's: its location's kinds only.
genArtifact :: Gen Artifact
genArtifact =
    Gen.choice
        [ File <$> genFileArtifact
        , Registry.Url <$> Gen.enumBounded <*> genUri
        ]

-- | A file as registered: any kind, path, digest and I-JSON size.
genFileArtifact :: Gen FileArtifact
genFileArtifact =
    FileArtifact
        <$> Gen.enumBounded
        <*> ( FileRef
                <$> genAbsPath
                <*> (sha256Of <$> Gen.bytes (Range.linear 0 32))
                <*> (Size <$> genIJsonNatural)
            )

-- | An absolute, normalised path: segments of any character but @/@, none @.@.
genAbsPath :: Gen AbsPath
genAbsPath =
    Gen.mapMaybe
        (absPath . ('/' :) . intercalate "/")
        ( Gen.list
            (Range.linear 0 4)
            ( Gen.filter
                (/= ".")
                (Gen.string (Range.linear 1 10) (Gen.filter (/= '/') Gen.unicode))
            )
        )

-- | An RFC 3986 absolute URI: a scheme, then unreserved and sub-delimiter characters.
genUri :: Gen Uri
genUri =
    Gen.mapMaybe
        parseUri
        ( (\scheme rest -> scheme <> ":" <> rest)
            <$> Gen.element ["https", "http", "ftp", "urn", "mailto"]
            <*> Gen.text (Range.linear 0 20) (Gen.element ("aZ09-._~/?:@!$&'()*+,;=" :: String))
        )

{- | An I-JSON integer (RFC 7493 s2.2), 0 to 2^53-1, its two edges drawn
often: the log's only payload integer, a voided seq, stays in that range.
-}
genIJsonNatural :: Gen Natural
genIJsonNatural =
    Gen.frequency
        [ (1, pure 0)
        , (1, pure (2 ^ (53 :: Int) - 1))
        , (8, Gen.integral (Range.linear 0 (2 ^ (53 :: Int) - 1)))
        ]

genPath :: Gen FilePath
genPath = Gen.string (Range.linear 1 30) Gen.unicode

genSaid :: Gen Said
genSaid =
    Gen.choice
        [ Finished <$> genOneLine <*> Gen.enumBounded
        , AsksUp <$> genQId
        , Awaits <$> Gen.enumBounded <*> genOneLine
        , Ended <$> (Stop <$> Gen.enumBounded <*> genText)
        ]

genTaskState :: Gen TaskState
genTaskState =
    Gen.choice
        [ InCi . Url <$> genText
        , InReview . Url <$> genText
        , Merged . Url <$> genText
        , Kept . Url <$> genText
        , Round . Url <$> genText
        , Parked <$> genText <*> Gen.maybe (Url <$> genText)
        , Delivered . Url <$> genText
        ]

genTaskId :: Gen TaskId
genTaskId = TaskId <$> Gen.element ["t1", "t2", "t3", "t4", "t5"]

genAgentRole :: Gen AgentRole
genAgentRole =
    AgentRole
        <$> Gen.element ["implementer", "researcher", "fixer", "engineer", "reviewer"]

genWorker :: Gen Worker
genWorker =
    Worker
        <$> genAgentRole
        <*> genAgentRole
        <*> Gen.integral (Range.linear 1 99)
        <*> pure OnNoNode

genSliceId :: Gen SliceId
genSliceId = sliceId <$> Gen.element ["s1", "s2", "s3", "s4", "s5"]

-- | A slice waiting on none to a few others, its brief one line, building or fixing.
genSlice :: Gen Slice
genSlice =
    Slice
        <$> genSliceId
        <*> Gen.list (Range.linear 0 3) genSliceId
        <*> genNonBlank
        <*> Gen.choice
            [pure Builds, Fixes <$> Gen.nonEmpty (Range.linear 1 3) genFixProblem]

-- | A problem a fix slice fixes: a review row or an unmet requirement, never a failing check.
genFixProblem :: Gen Problem
genFixProblem =
    Gen.choice
        [Row . Label <$> Gen.element ["A", "B", "C"], Unmet <$> genVerdictKey]

genShardId :: Gen ShardId
genShardId = Gen.element shardIds

-- | Every id 'genShardId' draws.
shardIds :: [ShardId]
shardIds = map shardId ["api", "ui", "db", "docs"]

-- | A shard planned under the id: one file, after none.
plannedShard :: ShardId -> Log.Shard
plannedShard shard =
    Log.Shard
        shard
        (titled "a part of the diff")
        (titled "its files change together")
        (ReviewFixture.path "src/Main.hs" :| [])
        []
        []
        []
        Log.Whole

shardId :: Text -> ShardId
shardId = either (error . show) id . newShardId

genShardRef :: Gen Log.ShardRef
genShardRef = Gen.choice [pure Log.WholeDiff, Log.Planned <$> genShardId]

genRaisedIn :: Gen Log.RaisedIn
genRaisedIn =
    Gen.choice
        [ Log.ThisRound <$> genShardRef <*> Gen.maybe (SpanId <$> genIJsonNatural)
        , Log.PostedIn <$> Review.genRound
        ]

genRaise :: Gen Log.Raise
genRaise = Gen.choice [Log.At <$> genRaisedIn, Log.FromConcern <$> Review.genFindingNo]

-- | How a review reads the diff: whole, or in the shards the lead plans.
data Split = Whole | Sharded
    deriving stock (Show, Enum, Bounded)

-- | The shards a review of the split plans: none, or every one 'genShardId' draws.
splitPlan :: Split -> [Log.Shard]
splitPlan = \case
    Whole -> []
    Sharded -> map plannedShard shardIds

-- | A shard a review of the split reads a file or raises a finding in.
genSplitRef :: Split -> Gen Log.ShardRef
genSplitRef = \case
    Whole -> pure Log.WholeDiff
    Sharded -> Log.Planned <$> genShardId

-- | A shard of one to three files, reading a few more, porting from none to a few, after none to a few others, of either scope.
genShard :: Gen Log.Shard
genShard =
    Log.Shard
        <$> genShardId
        <*> genNonBlank
        <*> genNonBlank
        <*> Gen.nonEmpty (Range.linear 1 3) Review.genPath
        <*> Gen.list (Range.linear 0 2) Review.genPath
        <*> Gen.list (Range.linear 0 2) Review.genPath
        <*> Gen.list (Range.linear 0 2) genShardId
        <*> Gen.enumBounded

-- | The diff's index of a few files, or a text of any kind, empty too.
genSource :: Gen Log.Source
genSource = Gen.enumBounded >>= genSourceOf

-- | A source of the kind: the diff's index of a few files, or a text, empty too.
genSourceOf :: Log.SourceKind -> Gen Log.Source
genSourceOf = \case
    Log.DiffIndexKind ->
        Log.DiffIndex
            <$> ( Log.Diff
                    <$> Gen.maybe (Branch <$> genText)
                    <*> Gen.maybe genSha
                    <*> Gen.maybe Review.genRound
                    <*> Gen.list (Range.linear 0 3) genDiffFile
                    <*> Gen.maybe genLines
                )
    Log.BodyOf kind -> Log.Body kind <$> genText

genLineCounts :: Gen LineCounts
genLineCounts = LineCounts <$> Gen.integral (Range.linear 0 50) <*> genLines

genCheckout :: Gen Checkout
genCheckout = Gen.choice [pure NoRepo, InRepo <$> genAbsPath <*> genSha]

genLines :: Gen Lines
genLines = Lines <$> count <*> count
  where
    count = Gen.integral (Range.linear 0 5000)

genDiffFile :: Gen Log.DiffFile
genDiffFile =
    Log.DiffFile
        <$> Review.genPath
        <*> Gen.choice
            [ pure Log.Added
            , pure Log.Modified
            , pure Log.Deleted
            , Log.Renamed <$> Review.genPath
            , Log.Copied <$> Review.genPath
            , pure Log.TypeChanged
            ]
        <*> Gen.maybe Gen.enumBounded
        <*> Gen.list (Range.linear 0 3) (Hunk <$> genIJsonNatural <*> genIJsonNatural)

-- | The slice of this id waiting on these, briefed to build it.
sliceOf :: Text -> [Text] -> Slice
sliceOf slice deps = Slice (sliceId slice) (map sliceId deps) (titled ("build " <> slice)) Builds

-- | The slice of this id, which a test spells right.
sliceId :: Text -> SliceId
sliceId = either (error . show) id . newSliceId

genRequirementId :: Gen Requirement.RequirementId
genRequirementId = requirementId <$> Gen.integral (Range.linear 1 50)

-- | A locked reviewer of any lane and depth, or a group of one to three requirements.
genReviewer :: Gen Reviewer
genReviewer =
    Gen.choice
        [ Locked
            <$> Gen.choice
                [ Blockers <$> Gen.enumBounded
                , pure Regressions
                , pure HouseRules
                , pure DataModel
                , pure Scream
                , pure Tests
                ]
        , Grouped
            <$> Gen.integral (Range.linear 1 20)
            <*> Gen.nonEmpty (Range.linear 1 3) genRequirementId
        ]

-- | A reviewer on the whole diff or a planned shard.
genSlot :: Gen Slot
genSlot = Slot . reviewerId <$> genReviewer <*> genShardRef

-- | @C<n>@, n from 1 ('Cause.parseCauseId').
causeId :: Natural -> Cause.CauseId
causeId n =
    fromMaybe
        (error "C<n> from 1 is an id")
        (Cause.parseCauseId ("C" <> Text.pack (show n)))

genCauseId :: Gen Cause.CauseId
genCauseId = causeId <$> Gen.integral (Range.linear 1 6)

-- | A cause's owner: a lane's slot, or settled for a reason.
genOwner :: Gen Cause.Owner
genOwner = Gen.choice [Cause.OwnedBy <$> genLaneSlot, Cause.Settled <$> genNonBlank]

-- | A lane's reviewer on the whole diff or a planned shard.
genLaneSlot :: Gen Cause.LaneSlot
genLaneSlot = Cause.LaneSlot <$> Gen.enumBounded <*> genShardRef

-- | A reviewer planted on a shard, waiting on none to a few slots.
genPlaced :: Gen Placed
genPlaced =
    Placed <$> genReviewer <*> genShardRef <*> Gen.list (Range.linear 0 2) genSlot

-- | A requirement from any source, its text one line.
genRequirement :: Gen Requirement.Requirement
genRequirement = Requirement.Requirement <$> Gen.enumBounded <*> genNonBlank

genTaskRef :: Gen TaskRef
genTaskRef = TaskRef <$> genTaskId <*> genSeq

-- | A base change's dependencies: kept, or set to none to a few, any task of ids t1 to t5.
genDepsEdit :: Gen DepsEdit
genDepsEdit =
    Gen.choice
        [ pure DepsKept
        , DepsSet . Set.fromList <$> Gen.list (Range.linear 0 3) genTaskId
        ]

-- | A seq of the log, an I-JSON integer.
genSeq :: Gen Natural
genSeq = Gen.integral (Range.linear 1 5000)

-- | A line that is not blank: a word, maybe with spaces around.
genNonBlank :: Gen NonBlank
genNonBlank = do
    word <- Gen.text (Range.linear 1 12) Gen.alphaNum
    pad <- Gen.element ["", " "]
    pure (knownNonBlank (pad <> word <> pad))

-- | A title for a test's task, which is not blank.
titled :: Text -> NonBlank
titled = knownNonBlank

-- | A user's correction of a test's plan, which is one line and not blank.
corrected :: Text -> Correction
corrected = fromMaybe (error "a test's correction is one line") . parseCorrection

-- | A user's words for a test's instruction, which are not blank.
verbatim :: Text -> Verbatim
verbatim = fromMaybe (error "a test's instruction is not blank") . parseVerbatim

-- | An epic name for a test, a slug.
epicNamed :: Text -> EpicName
epicNamed = fromMaybe (error "a test's epic name is a slug") . parseEpicName

-- | The event with no labels, as a log written before labels holds it.
unlabelled :: Event -> Event
unlabelled = \case
    Asked asking' _ -> Asked asking' mempty
    ArtifactLogged artifact from by _ tier -> ArtifactLogged artifact from by mempty tier
    Noted topic text _ tier -> Noted topic text mempty tier
    other -> other

-- | The event at the tier a log written before tiers reads it at.
untiered :: Event -> Event
untiered = \case
    ArtifactLogged artifact from by labels _ -> ArtifactLogged artifact from by labels RunTier.Useful
    Noted topic text labels _ -> Noted topic text labels RunTier.Useful
    other -> other

-- | Labels for a test, each a valid one.
runLabels :: [Text] -> Set RunLabel
runLabels =
    Set.fromList . map (fromMaybe (error "a test's label is valid") . parseRunLabel)

-- | A base for the task @ti@: the default, an epic, or one of @t1@ to the one before it.
genBaseAt :: Int -> Gen Base
genBaseAt i =
    Gen.choice
        ( [pure OnDefault, OnEpic <$> genEpicName]
            <> [ OnTask . TaskId . ("t" <>) . Text.pack . show
                    <$> Gen.int (Range.linear 1 (i - 1))
               | i > 1
               ]
        )

genEpicName :: Gen EpicName
genEpicName =
    Gen.text (Range.linear 1 10) Gen.alphaNum
        >>= maybe (error "an alphanumeric word is an epic name") pure . parseEpicName

{- | A breakdown of up to five tasks, @t1@ to @tn@, each depending on some
earlier ones.
-}
genTasks :: Gen Tasks
genTasks = do
    n <- Gen.int (Range.linear 1 5)
    tasks <- traverse genTaskAt [1 .. n]
    pure (tasksOf (NonEmpty.fromList tasks))

-- | The task @ti@, depending on some of @t1@ to the one before it.
genTaskAt :: Int -> Gen Task
genTaskAt i =
    Task (taskNamed i)
        <$> genNonBlank
        <*> Gen.subsequence (map taskNamed [1 .. i - 1])
        <*> genBaseAt i
        <*> (Branch <$> genText)
        <*> Gen.enumBounded
        <*> Gen.bool
        <*> Gen.bool
        <*> genSet Gen.enumBounded
        <*> genShape
        <*> Gen.enumBounded
        <*> Gen.maybe genRepo
        <*> Gen.maybe genWorktree
        <*> Gen.enumBounded
  where
    taskNamed n = TaskId ("t" <> Text.pack (show n))

-- | An @OWNER/REPO@, each side a word.
genRepo :: Gen Repo
genRepo = Repo <$> part <*> part
  where
    part = Gen.text (Range.linear 1 10) (Gen.element ['a', 'Z', '0', '-', '.', '_'])

-- | An absolute path of the characters a shell reads as none of its syntax.
genWorktree :: Gen ShellPath
genWorktree =
    Gen.mapMaybe
        (shellPath . ('/' :))
        (Gen.string (Range.linear 0 20) (Gen.element ("aZ09._/@+-" :: String)))

genShape :: Gen Shape
genShape = Gen.choice [pure OwnPr, RoundOn . Url <$> genText]

-- | A breakdown the test spells, which must be one 'breakdown' accepts.
tasksOf :: NonEmpty Task -> Tasks
tasksOf = either (error . show) id . breakdown

-- | A legacy @breakdown.done@'s tasks, listed in the event itself ('tasksOf').
listedOf :: NonEmpty Task -> BreakdownTasks
listedOf = TasksListed . tasksOf

genAsker :: Gen Asker
genAsker =
    Gen.choice
        [pure Itself, Subagent . AgentRole <$> genText, ChildRun <$> genRunId]

{- | None to a few labels, half the time none, as most events carry: the
shortest and longest a label may be, and its every character, drawn.
-}
genRunLabels :: Gen (Set RunLabel)
genRunLabels =
    Gen.frequency
        [ (1, pure Set.empty)
        , (1, Set.fromList <$> Gen.list (Range.linear 1 3) genRunLabel)
        ]

genRunLabel :: Gen RunLabel
genRunLabel =
    Gen.just
        ( parseRunLabel
            <$> Gen.choice
                [ Text.singleton <$> end
                , (\a middle b -> Text.cons a (Text.snoc middle b))
                    <$> end
                    <*> Gen.text (Range.linear 0 61) (Gen.choice [end, Gen.element ['-', '_', '.']])
                    <*> end
                ]
        )
  where
    end = Gen.choice [Gen.alphaNum, Gen.element ['A', 'Z', 'a', 'z', '0', '9']]

genAbove :: Gen Above
genAbove = Gen.choice [pure TheUser, ParentRun <$> genRunId, pure TheCaller]

genStart :: Gen Start
genStart =
    Start
        <$> genRunFlow
        <*> Gen.string (Range.linear 1 30) Gen.unicode
        <*> genPrincipal
        <*> genSet Gen.enumBounded
        <*> genAbsPath
        <*> Gen.maybe genRepo
        <*> Gen.maybe genTime

-- | Who starts a run: the user, a parent run of any link, or a caller.
genPrincipal :: Gen Principal
genPrincipal =
    Gen.choice
        [ ByUser <$> genShape
        , ByRole
            <$> ( Parent
                    <$> genRunId
                    <*> Gen.choice
                        [InFan <$> Gen.choice [Tasked <$> genTaskId, pure Untasked], pure Direct]
                )
            <*> genShape
            <*> Gen.enumBounded
        , ByCaller <$> genShape
        ]

genRunFlow :: Gen RunFlow
genRunFlow =
    Gen.choice
        [ Leads <$> Gen.enumBounded
        , Reviews
            <$> Gen.choice [ReviewsPr . Url <$> genText, ReviewsFrom . Branch <$> genText]
        ]

-- | An outcome taking this edge, if the edge is one of the engineer flow's.
genOutcomeNamed :: EventName -> Maybe (Gen AnyOutcome)
genOutcomeNamed name = case filter ((== name) . outcomeEvent) templates of
    [] -> Nothing
    named -> Just (Gen.element named >>= like)

-- | The edge every outcome takes.
outcomeNames :: Set EventName
outcomeNames = Set.fromList (map outcomeEvent templates)

-- | One of each outcome; 'like' fills in its data.
templates :: [AnyOutcome]
templates =
    [ outcome (LevelSet Balanced)
    , outcome ResearchSpawned
    , outcome ResearchHandedBack
    , outcome InterviewAsked
    , outcome DeriskResearchSpawned
    , outcome DeriskResearchHandedBack
    , outcome DeriskInterviewAsked
    , outcome DiscussAsked
    , outcome NotesDone
    , outcome (PlanDone "")
    , outcome SimplifyPlanDone
    , outcome GeneralizePlanDone
    , outcome StandardsPlanDone
    , outcome AlignPlanDone
    , outcome PresentDone
    , outcome ConfirmConfirmed
    , outcome ConfirmAdjusted
    , outcome ConfirmQuestions
    , outcome AdoptDone
    , outcome (AdjustDone (corrected "x"))
    , outcome (DraftDone (DraftPr (Url "") (Branch "") (Branch "")))
    , outcome SliceDone
    , outcome ImplementSliceDone
    , outcome (ImplementDone (Commit (Sha "") Set.empty))
    , outcome (RefactorDone (Sha ""))
    , outcome (ReviewClean (Sha ""))
    , outcome (ReviewRows (Sha ""))
    , outcome JudgedDone
    , outcome (PickFinal (Picks Set.empty Map.empty))
    , outcome (PickLoop (Picks Set.empty Map.empty))
    , outcome FixSliceDone
    , outcome (FixDone (Commit (Sha "") Set.empty))
    , outcome (ReReviewClean (Sha ""))
    , outcome (ReReviewRows (Sha ""))
    , outcome (ReviewPlanDone (Tiered (Code NotTrivial) noFacts) [])
    , outcome ReviewGroupDone
    , outcome (TriageDone Map.empty)
    , outcome TriageRegroup
    , outcome (HandBackDone Nothing)
    , outcome (DescribeDone (Sha ""))
    , outcome (VisualDone (Sha ""))
    , outcome (SimplifyPrDone (Sha ""))
    , outcome (AwaitCiGreen (Sha ""))
    , outcome (AwaitCiRed (Sha "") (Check "" :| []))
    , outcome (FixPrDone (Sha ""))
    , outcome (ReadyDone (Url ""))
    , outcome (ReadySkipped (Url ""))
    , outcome GapsDone
    , outcome (TicketWritten (Url ""))
    , outcome ExplainDone
    , outcome (DocWritten "")
    , outcome (BriefWritten "")
    , outcome ReviewCodeSpawned
    , outcome ReviewCodeHandedBack
    ]
        <> concat
            [ [ outcome
                    ( BreakdownDone
                        fan
                        ( listedOf
                            ( Task
                                (TaskId "t1")
                                (titled "t1")
                                []
                                OnDefault
                                (Branch "")
                                Balanced
                                False
                                False
                                Set.empty
                                OwnPr
                                ChildConfirms
                                Nothing
                                Nothing
                                EngineerFlow
                                :| []
                            )
                        )
                    )
              , outcome (BreakdownDone fan TasksAdded)
              , outcome (MergeDone fan (Url ""))
              , outcome (MergeNextRound fan)
              ]
            | fan <- fanOuts
            ]
        <> drawnOutcomes

-- | The same outcome, with generated data: of the same step, by the same leg.
like :: AnyOutcome -> Gen AnyOutcome
like (AnyOutcome layer (SomeOutcome s leg o)) = AnyOutcome layer . SomeOutcome s leg <$> likeIn layer o

likeIn :: Layer k -> Outcome (s :: k) l -> Gen (Outcome s l)
likeIn = \case
    GatherLayer -> \case
        ResearchSpawned -> pure ResearchSpawned
        ResearchHandedBack -> pure ResearchHandedBack
        InterviewAsked -> pure InterviewAsked
        DeriskResearchSpawned -> pure DeriskResearchSpawned
        DeriskResearchHandedBack -> pure DeriskResearchHandedBack
        DeriskInterviewAsked -> pure DeriskInterviewAsked
        DiscussAsked -> pure DiscussAsked
        NotesDone -> pure NotesDone
    PlanLayer -> \case
        PlanDone _ -> PlanDone <$> Gen.string (Range.linear 1 30) Gen.unicode
        SimplifyPlanDone -> pure SimplifyPlanDone
        GeneralizePlanDone -> pure GeneralizePlanDone
        StandardsPlanDone -> pure StandardsPlanDone
        AlignPlanDone -> pure AlignPlanDone
        PresentDone -> pure PresentDone
        ConfirmConfirmed -> pure ConfirmConfirmed
        ConfirmAdjusted -> pure ConfirmAdjusted
        ConfirmQuestions -> pure ConfirmQuestions
        AdoptDone -> pure AdoptDone
        AdjustDone _ -> AdjustDone . corrected . nonBlankText <$> genNonBlank
    BuildLayer -> \case
        DraftDone _ ->
            DraftDone
                <$> (DraftPr . Url <$> genText <*> (Branch <$> genText) <*> (Branch <$> genText))
        SliceDone -> pure SliceDone
        ImplementSliceDone -> pure ImplementSliceDone
        ImplementDone _ -> ImplementDone <$> genCommit
        RefactorDone _ -> RefactorDone <$> genSha
    ReviewLayer -> \case
        ReviewClean _ -> ReviewClean <$> genSha
        ReviewRows _ -> ReviewRows <$> genSha
        JudgedDone -> pure JudgedDone
        PickFinal _ -> PickFinal <$> genPicks
        PickLoop _ -> PickLoop <$> genPicks
        FixSliceDone -> pure FixSliceDone
        FixDone _ -> FixDone <$> genCommit
        ReReviewClean _ -> ReReviewClean <$> genSha
        ReReviewRows _ -> ReReviewRows <$> genSha
    ReviewRunLayer -> \case
        GatherSourcesDone -> pure GatherSourcesDone
        ReviewPlanDone _ _ ->
            ReviewPlanDone
                <$> (Tiered <$> genTier <*> genFacts)
                <*> Gen.list (Range.linear 0 3) (Gen.nonEmpty (Range.linear 1 3) genRequirementId)
        ReviewGroupDone -> pure ReviewGroupDone
        TriageDone _ -> TriageDone <$> genVerdicts
        TriageRegroup -> pure TriageRegroup
        HandBackDone _ -> HandBackDone <$> Gen.maybe genNonBlank
    ShipLayer -> \case
        DescribeDone _ -> DescribeDone <$> genSha
        VisualDone _ -> VisualDone <$> genSha
        SimplifyPrDone _ -> SimplifyPrDone <$> genSha
        AwaitCiGreen _ -> AwaitCiGreen <$> genSha
        AwaitCiRed _ _ ->
            AwaitCiRed
                <$> genSha
                <*> Gen.nonEmpty
                    (Range.linear 1 3)
                    (Check <$> Gen.element ["lint", "test", "build"])
        FixPrDone _ -> FixPrDone <$> genSha
        ReadyDone _ -> ReadyDone . Url <$> genText
        ReadySkipped _ -> ReadySkipped . Url <$> genText
        GapsDone -> pure GapsDone
    TicketLayer -> \case
        TicketWritten _ -> TicketWritten . Url <$> genText
        ExplainDone -> pure ExplainDone
        DocWritten _ -> DocWritten <$> Gen.string (Range.linear 1 30) Gen.unicode
        BriefWritten _ -> BriefWritten <$> Gen.string (Range.linear 1 30) Gen.unicode
        ReviewCodeSpawned -> pure ReviewCodeSpawned
        ReviewCodeHandedBack -> pure ReviewCodeHandedBack
    FanLayer -> \case
        BreakdownDone fan _ -> BreakdownDone fan <$> Gen.choice [pure TasksAdded, TasksListed <$> genTasks]
        MergeDone fan _ -> MergeDone fan . Url <$> genText
        MergeNextRound fan -> pure (MergeNextRound fan)
    PickLayer -> \case
        o@(Pick.Picked _) -> pure o
    FuelLayer -> \case
        LevelSet _ -> LevelSet <$> Gen.enumBounded
        o@(Skipping _) -> pure o
        o@(Running _) -> pure o

-- | Few labels and requirements, so rounds share them often.
genPicks :: Gen Picks
genPicks = Picks <$> genSet (Label <$> Gen.element ["A", "B", "C"]) <*> genVerdicts

genVerdicts :: Gen (Map.Map VerdictKey Judgement)
genVerdicts =
    Map.fromList
        <$> Gen.list (Range.linear 0 2) ((,) <$> genVerdictKey <*> Gen.enumBounded)

-- | Keyed at R1 or R2, v1 or v2, or legacy: a log from before ids holds these.
genVerdictKey :: Gen VerdictKey
genVerdictKey =
    Gen.choice
        [ Keyed . requirementId
            <$> Gen.integral (Range.linear 1 2)
            <*> (Version <$> Gen.integral (Range.linear 1 2))
        , Legacy <$> Gen.element ["R1", "the docs build"]
        ]

genCommit :: Gen Commit
genCommit = Commit <$> genSha <*> genSet Gen.enumBounded

-- | A git object id: SHA-1's 40 or SHA-256's 64 lowercase hex.
genSha :: Gen Sha
genSha = Sha <$> (Gen.element [40, 64] >>= genHex)

-- | A hook record's digest: FNV-1a 64's 16 lowercase hex.
genDigest :: Gen Digest
genDigest = Digest <$> genHex 16

genHex :: Int -> Gen Text
genHex n = Gen.text (Range.singleton n) (Gen.element ("0123456789abcdef" :: String))

-- | Why a child's agent is gone: its own handover, or the lead's release.
genAgentGone :: Gen AgentGone
genAgentGone = Gen.choice [HandoverBy <$> Gen.enumBounded, Released <$> genOneLine]

genStop :: Gen Stop
genStop = Stop <$> Gen.enumBounded <*> genText

-- | An action of any arm 'State.Protocol.Advice.deliver' prints.
genAction :: Gen Action
genAction =
    Gen.choice
        [ Advice.Spawn <$> genAgentRole <*> Gen.maybe genAssignment
        , Advice.Ask <$> Gen.enumBounded <*> genText
        , Advice.Triage
            <$> genQuestion
            <*> Gen.element [RulesOrForwards, RulesOnly, ForwardsOnly]
        , Advice.AwaitAnswer <$> genQuestion
        , Advice.OnHold <$> genQuestion <*> genOneLine
        , Advice.AwaitOn
            <$> Gen.choice
                [ Advice.CiOn . Advice.PrsKnown <$> Gen.nonEmpty (Range.linear 1 3) genUrl
                , pure (Advice.CiOn Advice.PrUnknown)
                , Advice.MergeOf <$> genText
                ]
        , Advice.Resume <$> genRunId <*> genText
        , Advice.TriageStop <$> genRunId <*> Gen.maybe genTaskId <*> genStop
        , Advice.TriageHandback <$> genAgentRole <*> genOneLine
        , Advice.AwaitWorker <$> genWorker
        , Advice.AwaitChildren <$> Gen.nonEmpty (Range.linear 1 3) genTaskId
        , Advice.AwaitMerge
            <$> Gen.nonEmpty (Range.linear 1 3) ((,) <$> genTaskId <*> Gen.maybe genUrl)
        , Advice.Run <$> Gen.nonEmpty (Range.linear 1 3) genOption
        , Advice.Stopped <$> genStop
        , Advice.Done
            <$> Gen.choice
                [ OutputEnd <$> Gen.maybe genUrl
                , ArchitectEnd "/notes.md"
                    <$> Gen.maybe genUrl
                    <*> Gen.list (Range.linear 0 2) genUrl
                , pure (ReviewEnd Nothing)
                ]
        ]
  where
    genAssignment =
        Gen.choice [ForTask <$> genTaskId, ForSlice <$> genSliceId]
    genUrl = Url <$> Gen.element ["https://pr/1", "https://pr/2"]
    -- The kinds of command the kernel offers: a @state@ call, a wait, a shell command.
    genOption :: Gen Option
    genOption =
        commandOption
            <$> Gen.element
                [ "state record plan.done"
                , "state slice drop <id>"
                , "end your turn"
                , "wait for each reviewer"
                , "gh pr checks <n>"
                ]
            <*> genText

genStanding :: Gen Standing
genStanding = Gen.choice [pure RunActive, pure RunFinished, RunStopped <$> genStop]

genText :: Gen Text
genText = Gen.text (Range.linear 0 20) Gen.unicode

genOneLine :: Gen OneLine
genOneLine = Gen.mapMaybe parseOneLine genText

genSet :: (Ord a) => Gen a -> Gen (Set a)
genSet = fmap Set.fromList . Gen.list (Range.linear 0 4)

-- | Any instant the clock stamps: whole milliseconds, 1968 to 2077.
genTime :: Gen UTCTime
genTime =
    UTCTime . ModifiedJulianDay
        <$> Gen.integral (Range.linear 40000 80000)
        <*> ( picosecondsToDiffTime . (* 1000000000)
                <$> Gen.integral (Range.linear 0 (86400 * 1000 - 1))
            )

-- | Any run id the kernel accepts.
genRunId :: Gen RunId
genRunId = Gen.mapMaybe parseRunId genIdText

{- | Raw id text, often with a line break, so a property sees whether the id
parsers refuse one: 'Gen.unicode' alone almost never draws one.
-}
genIdText :: Gen Text
genIdText =
    Gen.text
        (Range.linear 1 8)
        (Gen.frequency [(9, Gen.unicode), (1, Gen.element lineBreaks)])

lineBreaks :: [Char]
lineBreaks = filter breaksLine [minBound .. maxBound]

genQId :: Gen QId
genQId = QId <$> genRunId <*> Gen.integral (Range.linear 0 1000)

genQuestion :: Gen Question
genQuestion = Question <$> genQId <*> Gen.enumBounded <*> genOneLine

{- | Any reading: a kind and a choice. Its ruling's basis names no line, as
the generator knows no log's lines: a basis naming one the run never logged
is refused ('State.Run.Fold' tests that).
-}
genReading :: Gen Reading
genReading =
    Reading <$> Gen.enumBounded <*> Gen.choice [RuleOn <$> unlined, pure PassOn]
  where
    unlined =
        Proposal
            <$> genOneLine
            <*> genOneLine
            <*> genOneLine
            <*> Gen.maybe (Obvious <$> genOneLine)
            <*> Gen.enumBounded

genProposal :: Gen Proposal
genProposal =
    Proposal
        <$> genOneLine
        <*> genOneLine
        <*> genOneLine
        <*> Gen.maybe genBasis
        <*> Gen.enumBounded

genBasis :: Gen Basis
genBasis = Gen.choice [AnsweredBy <$> genEventId, Obvious <$> genOneLine]

genReply :: Gen Reply
genReply = Gen.choice [Chose <$> genText, Other <$> genText]

genEventId :: Gen EventId
genEventId =
    Gen.choice
        [ Numbered <$> genRunId <*> Gen.integral (Range.linear 0 1000)
        , Gen.mapMaybe (parseEventId . ("h:" <>)) genIdText
        ]

-- | A gap's text the test spells, which must be one line and not blank.
gapText :: Text -> GapText
gapText raw = fromMaybe (error ("no gap text: " <> show raw)) (parseGapText raw)

-- | A line the test spells, which must hold no line break.
oneLine :: Text -> OneLine
oneLine raw = fromMaybe (error ("not one line: " <> show raw)) (parseOneLine raw)

{- | Errors when @old@ is absent, so a stale pattern fails its test instead of
quietly checking the unchanged line.
-}
replacing :: Text -> (Text, Text) -> Text
replacing whole (old, new)
    | old `Text.isInfixOf` whole = Text.replace old new whole
    | otherwise = error ("replacing: " <> show old <> " is not in " <> show whole)

-- | A run id the test spells, which must be one the kernel accepts.
runId :: Text -> RunId
runId raw = fromMaybe (error ("not a run id: " <> show raw)) (parseRunId raw)

-- | A path the test spells, which must be absolute and normalised.
absolutePath :: FilePath -> AbsPath
absolutePath raw = fromMaybe (error ("not an absolute path: " <> show raw)) (absPath raw)

-- | A stopgap key the test spells, which must be valid.
stopgapKey :: Text -> StopgapKey
stopgapKey raw = fromMaybe (error ("not a stopgap key: " <> show raw)) (parseStopgapKey raw)

-- | A stopgap value the test spells, which must be I-JSON.
ijson :: Text -> IJson
ijson raw =
    either
        (error . (("not I-JSON: " <> show raw <> " ") <>) . show)
        id
        (parseIJson raw)

-- | A URL the test spells, which must be an absolute URI.
uri :: Text -> Uri
uri raw = fromMaybe (error ("not a URI: " <> show raw)) (parseUri raw)

run :: RunId
run = runId "r7f2"

-- | A user's engineer run, in a session that can ask the user.
start :: Start
start =
    Start
        (Leads Engineer)
        "notes"
        (ByUser OwnPr)
        (Set.fromList [AskUser, Hooks])
        (absolutePath "/work")
        Nothing
        Nothing

started :: Event
started = Started start

-- | A Fuel step's event, as a root's or a request's records it: the run's level from here on.
fuelSet :: Fuel -> Event
fuelSet level = Took mempty (outcome (LevelSet level))

-- | A CLI line of 'run', at its seq.
line :: Natural -> Event -> Envelope
line = lineOf run

-- | A CLI line of this run, at its seq.
lineOf :: RunId -> Natural -> Event -> Envelope
lineOf ofRun n = Envelope Cli n (addUTCTime (fromIntegral n) epoch) ofRun Nothing Nothing
  where
    epoch = UTCTime (ModifiedJulianDay 61000) 0

-- | A hook's line: its id is the digest, whatever its seq.
hookLine :: Text -> Natural -> Event -> Envelope
hookLine digest n event = (line n event) {source = Hook (Digest digest)}

-- | A log of these events, numbered from 0.
logOf :: NonEmpty Event -> NonEmpty Envelope
logOf = NonEmpty.zipWith line (0 :| [1 ..])

-- | Any tier: docs-only, swept clean or hit, or code, trivial or not, or sensitive.
genTier :: Gen Tier
genTier =
    Gen.choice
        [ DocsOnly <$> Gen.enumBounded <*> Gen.enumBounded
        , Code <$> Gen.enumBounded
        , pure Sensitive
        ]

genFacts :: Gen DiffFacts
genFacts = DiffFacts <$> Gen.bool <*> Gen.bool
