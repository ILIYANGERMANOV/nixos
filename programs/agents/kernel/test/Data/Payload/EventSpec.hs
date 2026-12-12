{- | An envelope as an @events@ row and back, the @runs@ row of a run's
first event, and the payload's JSON: its bytes, its laws and its spellings.
-}
module Data.Payload.EventSpec (spec) where

import Data.Aeson (Object, Value (..), encode, toJSON, withObject, (.:))
import Data.Aeson qualified as Aeson
import Data.Aeson.Key qualified as Key
import Data.Aeson.KeyMap qualified as KeyMap
import Data.Aeson.Types (parseEither)
import Data.Char (isAsciiLower, isDigit)
import Data.Either (isRight)
import Data.Entity.Event (EventRow (..))
import Data.Entity.Event qualified as Row
import Data.Entity.Run (RunRow (..))
import Data.Foldable (for_, toList)
import Data.List.NonEmpty (NonEmpty (..))
import Data.List.NonEmpty qualified as NonEmpty
import Data.Map.Strict qualified as Map
import Data.Maybe (isJust)
import Data.Payload.Event (
    Decoded (..),
    RetiredEvent (..),
    UnknownEvent (..),
    decodeRow,
    dumpLine,
    eventRow,
    questionKindName,
    runRow,
    taskStateKind,
 )
import Data.Payload.Fixtures (retiring)
import Data.Payload.Upcast (shipped)
import Data.Set qualified as Set
import Data.String (fromString)
import Data.Text (Text)
import Data.Text qualified as Text
import Data.Text.Lazy qualified as Lazy
import Data.Text.Lazy.Encoding qualified as Lazy
import Data.Time (UTCTime (..), fromGregorian)
import Hedgehog (
    Gen,
    LabelName,
    annotate,
    assert,
    cover,
    failure,
    forAll,
    label,
    tripping,
    (===),
 )
import Hedgehog.Gen qualified as Gen
import Hedgehog.Range qualified as Range
import State.Artifact (
    Artifact (File),
    FileArtifact (..),
    FileKind (Plan),
    FileRef (..),
    Size (..),
    UrlKind (Pr),
    fileKindText,
    sha256Of,
    urlKindText,
 )
import State.Artifact qualified as Registry (Artifact (Url))
import State.Category.Flow (scopePath, unqualify)
import State.Category.Fuel (Fuel (..), fuelName)
import State.Golden (golden)
import State.LineCounts (LineCounts (..), Lines (..))
import State.Requirement (Version (..))
import State.Review.Cause qualified as Cause
import State.Review.Finding (
    Location (..),
    atLine,
    categoryCaseText,
    confidenceText,
    dropReasonCaseText,
    severityName,
 )
import State.Review.Finding qualified as Review
import State.Review.Fixtures qualified as Review
import State.Review.Handback (Concern (..))
import State.Review.Log (changeCaseText, sourceKindText, sourceOriginText)
import State.Review.Log qualified as Log
import State.Review.Render (Hunk (..))
import State.Review.Reviewer (
    Lane (..),
    LockedReviewer (..),
    Reviewer (..),
    ReviewerId (..),
 )
import State.Review.Seed (Tier (..), Tiered (..), Triviality (..), noFacts)
import State.Review.Skip (Filter (..))
import State.Review.Slot (Placed (..), Slot (..))
import State.Run.Ask (
    Above (..),
    Basis (..),
    ChildTask (..),
    Kind (..),
    Link (..),
    Parent (..),
    Principal (..),
    Proposal (..),
    QId (..),
    Question (..),
    Weight (..),
 )
import State.Run.Codec (
    eventType,
    flowText,
    handoverReasonText,
    reasonText,
    tokenWordName,
    topicText,
    waitingText,
 )
import State.Run.Event (
    AgentGone (..),
    AgentId (..),
    AgentRole (..),
    AnyOutcome,
    Asker (..),
    Asking (..),
    Base (..),
    Branch (..),
    Check (..),
    Checkout (..),
    Child (..),
    Commit (..),
    DepsEdit (..),
    Digest (..),
    DraftPr (..),
    Envelope (..),
    EpicMove (..),
    Event (..),
    EventId (..),
    FlowName (..),
    Handover (..),
    HandoverReason (..),
    Harness (..),
    Instruction (..),
    InstructionKind (..),
    Judgement (..),
    Label (..),
    LedFlow (..),
    Model (..),
    ModelId (..),
    Need (..),
    Note (..),
    Op (..),
    Picks (..),
    PlanCall (..),
    Problem (..),
    Provider (..),
    RefusalCode (..),
    Reply (..),
    Repo (..),
    Response (..),
    ReviewTarget (..),
    ReviewerMove (..),
    RunFlow (..),
    Said (..),
    Session (..),
    Sha (..),
    Shape (..),
    Slice (..),
    SliceJob (..),
    SliceMove (..),
    Source (..),
    SpanEnding (..),
    SpanId (..),
    SpanStart (..),
    Start (..),
    StateName (..),
    Stop (..),
    StopReason (..),
    Task (..),
    TaskId (..),
    TaskRef (..),
    TaskState (..),
    TokenWord (..),
    Told (..),
    Url (..),
    Usage (..),
    VerdictKey (..),
    Waiting (..),
    labelsOf,
    stepTook,
    tookIn,
    unreported,
 )
import State.Run.EventGen (
    aWait,
    absolutePath,
    bareGap,
    causeId,
    corrected,
    epicNamed,
    gapText,
    genEnvelope,
    genItem,
    genJson,
    genObject,
    genPlaced,
    genResponse,
    genShard,
    genTaskState,
    genText,
    ijson,
    line,
    listedOf,
    oneLine,
    plannedShard,
    replacing,
    requirementId,
    runId,
    runLabels,
    shardId,
    sliceId,
    stopgapKey,
    titled,
    unlabelled,
    untiered,
    uri,
    verbatim,
 )
import State.Run.Feedback (Sentiment (..))
import State.Run.Gap (
    Closure (..),
    Evidence (..),
    Gap (..),
    GapArea (..),
    GapKind (Kernel),
    GapMove (..),
    Severity (..),
    gapKindText,
    gapSourceText,
    severityText,
 )
import State.Run.Gap qualified as Gap
import State.Run.HandbackRefusal (Refusal (..), refusalCaseText)
import State.Run.IJson (repeatedKeys)
import State.Run.Id (EventRef (..), Key (..), parseShardId, parseSliceId)
import State.Run.Observation (
    ErrorKind (..),
    Observation (..),
    Quiet (..),
    SessionEndReason (..),
    WakeDecision (..),
    WakeReason (..),
    errorKindText,
    sessionEndReasonText,
 )
import State.Run.RunGen (pickOf, plainTask, securityScope)
import State.Run.SelfResume (
    Launch (..),
    RelayRefusal (..),
    SelfResume (..),
    SpawnRefusal (..),
    Successor (..),
    Tokens (..),
    relayRefusalText,
    spawnRefusalText,
 )
import State.Run.Stopgap (StopgapAt (..))
import State.Run.Tier (Tier (Archive, Core, Useful))
import State.Run.Trigger (StartSource (Startup), Trigger (..))
import State.Run.Trigger qualified as Trigger
import State.Step.Artifact (areaName, judgementName, planName, shellPath)
import State.Step.Artifact qualified as Artifact (Task (..))
import State.Step.Build (Outcome (..))
import State.Step.Catalog (outcome)
import State.Step.Fan (Outcome (..), engineers)
import State.Step.Fuel (Outcome (..))
import State.Step.Gather (Outcome (..))
import State.Step.Plan (Outcome (..))
import State.Step.Review (Outcome (..))
import State.Step.ReviewRun (Outcome (..))
import State.Step.Ship (Outcome (..))
import State.Step.Ticket (Outcome (..))
import Test.Hspec (Spec, describe, it, shouldBe, shouldSatisfy)
import Test.Hspec.Hedgehog (hedgehog, modifyMaxSuccess)

spec :: Spec
spec = describe "Data.Payload.Event" $ do
    -- Enough cases that every event type, about 30, is drawn some 30 times.
    modifyMaxSuccess (const 1000) $ do
        it "envelope_row_round_trips: every event type's row decodes to it" . hedgehog $ do
            e <- forAll genEnvelope
            label (typeOf e)
            tripping e eventRow (known . decodeRow shipped)

        it
            "dump_line_round_trips: state dump's line of a row reads back as its envelope"
            . hedgehog
            $ do
                e <- forAll genEnvelope
                label (typeOf e)
                tripping e encodeLine decodeLine

        it "writes_no_duplicate_key: no object of a payload repeats a key, at any depth"
            . hedgehog
            $ do
                e <- forAll genEnvelope
                label (typeOf e)
                repeatedKeys (eventRow e).payload === Right []

        it "decodes_any_object_under_its_type: as an event of that type, or as unknown"
            . hedgehog
            $ do
                e <- forAll genEnvelope
                label (typeOf e)
                payload <-
                    forAll $
                        Gen.choice
                            [ atSomeObject nearby (payloadValue (eventRow e).payload)
                            , Object <$> genObject
                            ]
                let row = (eventRow e) {Row.payload = jsonText payload}
                case decodeRow shipped row of
                    Known decoded -> do
                        cover 10 "known" True
                        decodeRow shipped (eventRow decoded) === Known decoded
                    Retired _ -> do
                        annotate "a row of a type this kernel writes read as retired"
                        failure
                    Unknown u -> do
                        cover 10 "unknown" True
                        u === unknownOf row

        it
            "ignores_an_extra_key: an event's payload with a key more, at any depth, reads as the event"
            . hedgehog
            $ do
                e <- forAll genEnvelope
                label (typeOf e)
                -- No key the codec reads starts with x_.
                key <- forAll (Key.fromText . ("x_" <>) <$> genText)
                extra <- forAll genJson
                payload <-
                    forAll
                        ( atSomeObject
                            (pure . KeyMap.insert key extra)
                            (payloadValue (eventRow e).payload)
                        )
                decodeRow shipped (eventRow e) {Row.payload = jsonText payload} === Known e

        it
            "reads_no_labels_key_as_none: a payload with its labels left out reads as the event with none"
            . hedgehog
            $ do
                e <- forAll genEnvelope
                cover 1 "labelled" (not (Set.null (labelsOf e.event)))
                let row = eventRow e
                    keyless = case payloadValue row.payload of
                        Object o -> Object (KeyMap.delete "labels" o)
                        other -> other
                decodeRow shipped row {Row.payload = jsonText keyless}
                    === Known e {event = unlabelled e.event}

        it
            "reads_no_tier_key_as_useful: a note or artifact written before tiers reads as useful"
            . hedgehog
            $ do
                item <- forAll genItem
                e <- (\e -> e {event = item}) <$> forAll genEnvelope
                let row = eventRow e
                    keyless = case payloadValue row.payload of
                        Object o -> Object (KeyMap.delete "tier" o)
                        other -> other
                decodeRow shipped row {Row.payload = jsonText keyless}
                    === Known e {event = untiered item}

    it "decode_is_total: any row decodes, its type and data kept when not known"
        . hedgehog
        $ do
            row <- forAll genAnyRow
            -- A known row is rare here: the round trip above covers it.
            case decodeRow retiring row of
                Known e -> e.seq === fromIntegral row.seq
                Retired r -> do
                    cover 5 "retired" True
                    (r.eventType, r.payload) === (row.eventType, row.payload)
                Unknown u -> do
                    cover 50 "unknown" True
                    (u.eventType, u.schemaVersion, u.payload)
                        === (row.eventType, row.schemaVersion, row.payload)

    describe
        "writes each event type's payload as its golden pins, one per case of its unions"
        $ for_ eventGoldens
        $ \events ->
            let name = Text.unpack (eventType (NonEmpty.head events))
             in it name $ golden ("payload/" <> name <> ".json") (payloads events)

    describe "writes each step outcome's payload shape as its golden pins" $
        for_ outcomeGoldens $ \(shape, outcomes) ->
            it shape $
                golden
                    ("payload/outcome-" <> shape <> ".json")
                    (payloads (Took mempty <$> outcomes))

    it "spells every case of each enum the log writes in lowercase snake_case" $
        filter (not . snakeCase) enumSpellings
            `shouldBe` []

    it "spells every task state's kind in lowercase snake_case" . hedgehog $ do
        state <- forAll genTaskState
        label (fromString (Text.unpack (taskStateKind state)))
        assert (snakeCase (taskStateKind state))

    it "writes an envelope's columns, payload version 1" $
        eventRow refused
            `shouldBe` EventRow
                { runId = "00010203"
                , seq = 2
                , schemaVersion = 1
                , eventType = "refused"
                , time = "2026-11-13T00:00:00.000Z"
                , sessionId = Nothing
                , headSha = Nothing
                , hookDigest = Nothing
                , payload = "{\"code\":\"no_edge\",\"message\":\"n\",\"fix\":\"f\"}"
                }

    it "makes a child's runs row from its first event alone" $
        runRow begun
            `shouldBe` Just
                RunRow
                    { id = "0a0b0c0d"
                    , parentRunId = Just "00010203"
                    , flow = "engineer"
                    , notesDir = "/child"
                    , createdAt = "2026-11-13T00:00:00.000Z"
                    }

    it "makes no runs row of an event past the first" $
        runRow refused `shouldBe` Nothing

    describe "span_ended" $ do
        let ended =
                eventRow
                    (line 2 (SpanEnded (SpanId 1) (NoHandback Nothing) unreported Nothing))
            reads' payload =
                either
                    (const False)
                    (const True)
                    (known (decodeRow shipped ended {Row.payload = payload}))
        it
            "reads only ok with a token and its hand-back, or error with its type and neither"
            $ map
                reads'
                [ "{\"span\":1,\"status_code\":\"ok\",\"handback_token\":\"failed\",\"handback\":\"FAILED x\"}"
                , "{\"span\":1,\"status_code\":\"error\",\"error_type\":\"no_handback\"}"
                , "{\"span\":1,\"status_code\":\"ok\",\"handback\":\"READY\"}"
                , "{\"span\":1,\"status_code\":\"ok\",\"handback_token\":\"ready\"}"
                , "{\"span\":1,\"status_code\":\"ok\",\"handback_token\":\"ready\",\"handback\":\"READY\",\"error_type\":\"no_handback\"}"
                , "{\"span\":1,\"status_code\":\"error\",\"error_type\":\"no_handback\",\"handback_token\":\"ready\"}"
                , "{\"span\":1,\"status_code\":\"error\",\"error_type\":\"no_handback\",\"handback\":\"READY\"}"
                , "{\"span\":1,\"status_code\":\"error\"}"
                , "{\"span\":1,\"status_code\":\"unset\"}"
                , "{\"span\":1,\"status_code\":\"ok\",\"handback_token\":\"READY\",\"handback\":\"READY\"}"
                , "{\"span\":1,\"status_code\":\"error\",\"error_type\":\"no_handback\",\"final_message\":\"done\"}"
                , "{\"span\":1,\"status_code\":\"ok\",\"handback_token\":\"ready\",\"handback\":\"READY\",\"final_message\":\"done\"}"
                ]
                `shouldBe` [ True
                           , True
                           , False
                           , False
                           , False
                           , False
                           , False
                           , False
                           , False
                           , False
                           , True
                           , False
                           ]

        let endedAs payload = (.event) <$> known (decodeRow shipped ended {Row.payload = payload})
        it "reads a hand-back written before handback_error as told by its token" $
            endedAs
                "{\"span\":1,\"status_code\":\"ok\",\"handback_token\":\"failed\",\"handback\":\"FAILED x\"}"
                `shouldBe` Right
                    ( SpanEnded
                        (SpanId 1)
                        (WithHandback (Told FailedWord) "FAILED x")
                        unreported
                        Nothing
                    )
        it
            "reads handback_error beside failed as the kernel's rejection, with its reason"
            $ endedAs
                "{\"span\":1,\"status_code\":\"ok\",\"handback_token\":\"failed\",\"handback_error\":\"no Coverage\",\"handback\":\"READY\"}"
                `shouldBe` Right
                    ( SpanEnded
                        (SpanId 1)
                        (WithHandback (Rejected (titled "no Coverage")) "READY")
                        unreported
                        Nothing
                    )
        it "refuses handback_error beside any token but failed, or beside no hand-back" $
            map
                (isRight . endedAs)
                [ "{\"span\":1,\"status_code\":\"ok\",\"handback_token\":\"ready\",\"handback_error\":\"x\",\"handback\":\"READY\"}"
                , "{\"span\":1,\"status_code\":\"ok\",\"handback_token\":\"await\",\"handback_error\":\"x\",\"handback\":\"AWAIT\"}"
                , "{\"span\":1,\"status_code\":\"ok\",\"handback_token\":\"failed\",\"handback_error\":\" \",\"handback\":\"READY\"}"
                , "{\"span\":1,\"status_code\":\"error\",\"error_type\":\"no_handback\",\"handback_error\":\"x\"}"
                ]
                `shouldBe` [False, False, False, False]
        it
            "reads handback_dropped as the bullets the kernel dropped, never beside handback_error"
            $ map
                endedAs
                [ "{\"span\":1,\"status_code\":\"ok\",\"handback_token\":\"ready\",\"handback_dropped\":[\"F2 :3\"],\"handback\":\"READY\"}"
                , "{\"span\":1,\"status_code\":\"ok\",\"handback_token\":\"failed\",\"handback_dropped\":[\"F2 :3\"],\"handback_error\":\"x\",\"handback\":\"READY\"}"
                , "{\"span\":1,\"status_code\":\"ok\",\"handback_token\":\"ready\",\"handback_dropped\":[],\"handback\":\"READY\"}"
                ]
                `shouldSatisfy` \case
                    [ Right
                            (SpanEnded _ (WithHandback (Trimmed ReadyWord ("F2 :3" :| [])) "READY") _ _)
                        , Left _
                        , Left _
                        ] -> True
                    _ -> False
        it
            "reads handback_concern as what the kernel did not read, never empty or beside another"
            $ map
                endedAs
                [ "{\"span\":1,\"status_code\":\"ok\",\"handback_token\":\"blocked\",\"handback_concern\":[\"No `## Coverage` section.\"],\"handback\":\"BLOCKED\"}"
                , "{\"span\":1,\"status_code\":\"ok\",\"handback_token\":\"ready\",\"handback_concern\":[],\"handback\":\"READY\"}"
                , "{\"span\":1,\"status_code\":\"ok\",\"handback_token\":\"ready\",\"handback_concern\":[\"x\"],\"handback_dropped\":[\"F2 :3\"],\"handback\":\"READY\"}"
                , "{\"span\":1,\"status_code\":\"ok\",\"handback_token\":\"failed\",\"handback_concern\":[\"x\"],\"handback_error\":\"x\",\"handback\":\"READY\"}"
                ]
                `shouldSatisfy` \case
                    [ Right
                            ( SpanEnded
                                    _
                                    ( WithHandback
                                            (Concerned BlockedWord (Concern ("No `## Coverage` section." :| [])))
                                            "BLOCKED"
                                        )
                                    _
                                    _
                                )
                        , Left _
                        , Left _
                        , Left _
                        ] -> True
                    _ -> False

        it
            "reads the model that answered, a line from before it none, an empty one refused"
            $ map
                endedAs
                [ "{\"span\":1,\"status_code\":\"error\",\"error_type\":\"no_handback\",\"response_model\":\"claude-opus-4-5\"}"
                , "{\"span\":1,\"status_code\":\"error\",\"error_type\":\"no_handback\"}"
                , "{\"span\":1,\"status_code\":\"error\",\"error_type\":\"no_handback\",\"response_model\":\"\"}"
                ]
                `shouldSatisfy` \case
                    [ Right
                            (SpanEnded _ _ Response {responseModel = Just (ModelId "claude-opus-4-5")} _)
                        , Right (SpanEnded _ _ Response {responseModel = Nothing} _)
                        , Left _
                        ] -> True
                    _ -> False

        it
            "reads the commit its checkout ended at, a line from before it none, a malformed one refused"
            $ map
                endedAs
                [ "{\"span\":1,\"status_code\":\"error\",\"error_type\":\"no_handback\",\"head_revision\":\"0123456789abcdef0123456789abcdef01234567\"}"
                , "{\"span\":1,\"status_code\":\"error\",\"error_type\":\"no_handback\"}"
                , "{\"span\":1,\"status_code\":\"error\",\"error_type\":\"no_handback\",\"head_revision\":\"main\"}"
                ]
                `shouldSatisfy` \case
                    [ Right
                            (SpanEnded _ _ _ (Just (Sha "0123456789abcdef0123456789abcdef01234567")))
                        , Right (SpanEnded _ _ _ Nothing)
                        , Left _
                        ] -> True
                    _ -> False

        it "a_count_or_model_not_reported_is_left_out_never_0" . hedgehog $ do
            response <- forAll genResponse
            let usage = response.usage
                counts =
                    [ key
                    | (key, True) <-
                        [ ("input_tokens", isJust usage.inputTokens)
                        , ("output_tokens", isJust usage.outputTokens)
                        , ("cache_read_input_tokens", isJust usage.cacheReadTokens)
                        , ("cache_write_input_tokens", isJust usage.cacheWriteTokens)
                        , ("context_peak_tokens", isJust usage.contextPeakTokens)
                        , ("response_model", isJust response.responseModel)
                        ]
                    ]
            case payloadValue
                (eventRow (line 2 (SpanEnded (SpanId 1) (NoHandback Nothing) response Nothing))).payload of
                Object obj ->
                    Set.fromList (map Key.toText (KeyMap.keys obj))
                        === Set.fromList (["span", "status_code", "error_type"] <> counts)
                other -> do
                    annotate ("a payload that is no object: " <> show other)
                    failure

    describe "span_started" $ do
        let spawnedIn step checkout =
                SpanStarted
                    ( SpanStart
                        (AgentRole "implementer")
                        (AgentRole "implementer")
                        (Harness "claude-code")
                        "build"
                        Nothing
                        Nothing
                        step
                        checkout
                    )
            spawnedAt step = spawnedIn step NoRepo
            startedAs payload =
                (.event)
                    <$> known
                        ( decodeRow
                            shipped
                            (eventRow (line 1 (spawnedAt Nothing))) {Row.payload = payload}
                        )
        it "reads the step the run was at, and a line from before steps as none" $
            map
                startedAs
                [ "{\"agent_role\":\"implementer\",\"harness\":\"claude-code\",\"brief\":\"build\",\"step\":\"build/implement\"}"
                , "{\"agent_role\":\"implementer\",\"harness\":\"claude-code\",\"brief\":\"build\"}"
                ]
                `shouldBe` [ Right (spawnedAt (Just (StateName "build/implement")))
                           , Right (spawnedAt Nothing)
                           ]
        it
            "reads a worktree with its base revision, a line from before them in no repository, one alone refused"
            $ let spawned =
                    "{\"agent_role\":\"implementer\",\"harness\":\"claude-code\",\"brief\":\"build\""
                  base = "\"base_revision\":\"89abcdef0123456789abcdef0123456789abcdef\""
                  worktree = "\"worktree\":\"/work/p3-parser\""
               in ( map
                        startedAs
                        [spawned <> "," <> worktree <> "," <> base <> "}", spawned <> "}"]
                  , map
                        (isRight . startedAs)
                        [spawned <> "," <> worktree <> "}", spawned <> "," <> base <> "}"]
                  )
                    `shouldBe` (
                                   [ Right
                                        ( spawnedIn
                                            Nothing
                                            ( InRepo
                                                (absolutePath "/work/p3-parser")
                                                (Sha "89abcdef0123456789abcdef0123456789abcdef")
                                            )
                                        )
                                   , Right (spawnedAt Nothing)
                                   ]
                               , [False, False]
                               )

    describe "finding" $ do
        let raised =
                Review.findingAt
                    "1.blockers.1"
                    (atLine (Review.path "src/Main.hs") (Review.line 42))
                    Review.Blocker
            range = Review.spanning (Review.line 42) (Review.line 44)
            row =
                eventRow
                    (line 2 (FindingRaised (Log.At (Log.ThisRound Log.WholeDiff Nothing)) raised))
            decoded payload = (.event) <$> known (decodeRow shipped row {Row.payload = payload})
            fields =
                "\"finding\":\"1.blockers.1\",\"location\":\"src/Main.hs:42\",\"severity\":\"blocker\",\"title\":\"the limiter resets on restart\",\"why\":\"its count lives in memory\",\"fix\":\"keep the count in the store\""
        it
            "reads a finding logged before the posted and from_concern keys as raised this round by a reviewer"
            $ decoded ("{" <> fields <> "}")
                `shouldBe` Right (FindingRaised (Log.At (Log.ThisRound Log.WholeDiff Nothing)) raised)
        it "reads the span of the reviewer that raised a finding this round" $
            decoded ("{" <> fields <> ",\"shard\":\"api\",\"span\":5}")
                `shouldBe` Right
                    ( FindingRaised
                        (Log.At (Log.ThisRound (Log.Planned (shardId "api")) (Just (SpanId 5))))
                        raised
                    )
        it "refuses a span beside a posted round or a concern" $
            map
                (isRight . decoded)
                [ "{" <> fields <> ",\"posted\":3,\"span\":5}"
                , "{" <> fields <> ",\"from_concern\":\"1.blockers.c2\",\"span\":5}"
                ]
                `shouldBe` [False, False]
        it
            "reads the concern a finding was raised from, a shard beside it as the first kernel to write it logged"
            $ map
                decoded
                [ "{" <> fields <> ",\"from_concern\":\"1.blockers.c2\"}"
                , "{" <> fields <> ",\"shard\":\"api\",\"from_concern\":\"1.blockers.c2\"}"
                ]
                `shouldBe` replicate 2 (Right (FindingRaised (Log.FromConcern (Review.no 2)) raised))
        it
            "refuses a concern of another round or reviewer than the finding's, or beside a posted round"
            $ map
                (isRight . decoded)
                [ "{" <> fields <> ",\"from_concern\":\"2.blockers.c2\"}"
                , "{" <> fields <> ",\"from_concern\":\"1.tests.c2\"}"
                , "{" <> fields <> ",\"posted\":3,\"from_concern\":\"1.blockers.c2\"}"
                ]
                `shouldBe` [False, False, False]
        it "reads a posted finding's round" $
            decoded ("{" <> fields <> ",\"posted\":3}")
                `shouldBe` Right (FindingRaised (Log.At (Log.PostedIn (Review.round' 3))) raised)
        it "refuses a posted finding that names a shard, or round 0" $
            map
                (either (const False) (const True) . decoded)
                [ "{" <> fields <> ",\"posted\":3,\"shard\":\"api\"}"
                , "{" <> fields <> ",\"posted\":0}"
                ]
                `shouldBe` [False, False]
        it "writes a range at its start line, with its end as end_line" $
            payloadValue
                ( eventRow
                    ( line
                        2
                        ( FindingRaised
                            (Log.At (Log.ThisRound Log.WholeDiff Nothing))
                            raised {Review.location = AtLines (Review.path "src/Main.hs") range}
                        )
                    )
                ).payload
                `shouldBe` payloadValue (row {Row.payload = "{" <> fields <> ",\"end_line\":44}"}).payload
        it "reads end_line as the range's end" $
            decoded ("{" <> fields <> ",\"end_line\":44}")
                `shouldBe` Right
                    ( FindingRaised
                        (Log.At (Log.ThisRound Log.WholeDiff Nothing))
                        raised {Review.location = AtLines (Review.path "src/Main.hs") range}
                    )
        it "refuses an end_line not past the start, or on a whole file" $
            map
                (isRight . decoded)
                [ "{" <> fields <> ",\"end_line\":42}"
                , "{" <> fields <> ",\"end_line\":7}"
                , "{"
                    <> Text.replace "src/Main.hs:42" "src/Main.hs" fields
                    <> ",\"end_line\":44}"
                ]
                `shouldBe` [False, False, False]

    it
        "reads a slice or shard id that reads as none, as a kernel logged before refusing it"
        $ do
            let ids = ["none", "Nothing", "none.1"]
                decoded event key raw =
                    (.event)
                        <$> known
                            ( decodeRow
                                shipped
                                (eventRow (line 2 event))
                                    { Row.payload = "{\"" <> key <> "\":\"" <> raw <> "\"}"
                                    }
                            )
            concat
                [ [ decoded (SliceDropped (sliceId "s1")) "slice" raw
                  , decoded (ShardDropped (shardId "api")) "shard" raw
                  ]
                | raw <- ids
                ]
                `shouldBe` concat
                    [ [Right (SliceDropped slice), Right (ShardDropped shard)]
                    | raw <- ids
                    , Right slice <- [parseSliceId raw]
                    , Right shard <- [parseShardId raw]
                    ]

    it "reads a row of a newer payload version as unknown" $
        decodeRow shipped (eventRow refused) {Row.schemaVersion = 2}
            `shouldBe` Unknown (unknownOf (eventRow refused) {Row.schemaVersion = 2})

    describe
        "a pick's payload, version 2 since its verdicts are keyed by requirement id"
        $ do
            it "writes a pick at version 2, scoped or not, and a type with no upcaster at 1" $
                map
                    (.schemaVersion)
                    [ eventRow picked
                    , eventRow
                        picked
                            { event =
                                Took (scopePath "security") (outcome (PickFinal (Picks Set.empty Map.empty)))
                            }
                    , eventRow refused
                    ]
                    `shouldBe` [2, 2, 1]

            it
                "reads a version 1 pick's verdicts by text as legacy ones (PickVerdictsByText)"
                $ (.event)
                    <$> known
                        ( decodeRow
                            shipped
                            (eventRow picked)
                                { Row.schemaVersion = 1
                                , Row.payload =
                                    "{\"rows\":[\"A\"],\"verdicts\":[{\"requirement\":\"tests pass\",\"outcome\":\"not_met\"}]}"
                                }
                        )
                    `shouldBe` Right
                        ( stepTook
                            ( PickLoop
                                (Picks (Set.singleton (Label "A")) (Map.singleton (Legacy "tests pass") NotMet))
                            )
                        )

            it "reads a pick of a version past 2 as unknown" $
                decodeRow shipped (eventRow picked) {Row.schemaVersion = 3}
                    `shouldBe` Unknown (unknownOf (eventRow picked) {Row.schemaVersion = 3})

    describe
        "a triage's payload, version 2 since a keep names its category and a discard its closed reason"
        $ do
            let fid = Review.findingId "1.blockers.1"
                triaged =
                    reviewRows {event = FindingTriaged fid (Review.Kept Review.Major Review.Other)}
                -- A row as a version 1 kernel wrote it, after its finding id.
                v1Row fields =
                    (eventRow triaged)
                        { Row.schemaVersion = 1
                        , Row.payload = "{\"finding\":\"1.blockers.1\"," <> fields <> "}"
                        }
                v1Decided = fmap (.event) . known . decodeRow shipped . v1Row
                disputed word =
                    Review.Dropped
                        (Review.Discarded (Review.Discard (Review.Disputed (titled word)) Nothing))
            it "writes a triage at version 2" $
                (eventRow triaged).schemaVersion `shouldBe` 2

            it
                "law: reads every version 1 triage as its version 2 decision (TriagedWithCategory)"
                . hedgehog
                $ do
                    (fields, decision) <-
                        forAll
                            ( Gen.choice
                                [ ( \severity ->
                                        ( "\"decision\":\"kept\",\"severity\":\"" <> severityName severity <> "\""
                                        , Review.Kept severity Review.Other
                                        )
                                  )
                                    <$> Gen.enumBounded
                                , (\(word, d) -> ("\"decision\":\"dropped\",\"reason\":\"" <> word <> "\"", d))
                                    <$> Gen.element
                                        [
                                            ( "out_of_scope"
                                            , Review.Dropped (Review.Discarded (Review.Discard Review.OutsideDiff Nothing))
                                            )
                                        , ("no_rule", disputed "no_rule")
                                        , ("not_reproduced", disputed "not_reproduced")
                                        , ("duplicate", disputed "duplicate")
                                        , ("fixed", Review.Dropped Review.Fixed)
                                        , ("refuted", Review.Dropped Review.Refuted)
                                        ]
                                ]
                            )
                    v1Decided fields === Right (FindingTriaged fid decision)

            it "reads a version 1 triage with a word no kernel wrote as unknown" $
                decodeRow shipped (v1Row "\"decision\":\"dropped\",\"reason\":\"stale\"")
                    `shouldBe` Unknown (unknownOf (v1Row "\"decision\":\"dropped\",\"reason\":\"stale\""))

            it "refuses a version 2 duplicate that names no finding it duplicates" $
                decodeRow
                    shipped
                    (eventRow triaged)
                        { Row.payload =
                            "{\"finding\":\"1.blockers.1\",\"decision\":\"dropped\",\"reason\":\"duplicate\"}"
                        }
                    `shouldSatisfy` \case
                        Unknown _ -> True
                        Known _ -> False
                        Retired _ -> False

    it
        "reads a version 1 diff index's generated flags as the generated filter, or none (FilesFiltered)"
        $ let gatheredDiff files =
                reviewRows
                    { event =
                        ReviewGathered
                            Log.Gathered
                            (Log.DiffIndex (Log.Diff Nothing Nothing Nothing files Nothing))
                    }
              file raw filtered = Log.DiffFile (Review.path raw) Log.Modified filtered []
           in (.event)
                <$> known
                    ( decodeRow
                        shipped
                        (eventRow (gatheredDiff []))
                            { Row.schemaVersion = 1
                            , Row.payload =
                                "{\"source\":\"diff_index\",\"origin\":\"gathered\",\"files\":["
                                    <> "{\"path\":\"a.lock\",\"status\":\"modified\",\"generated\":true,\"hunks\":[]},"
                                    <> "{\"path\":\"src/A.hs\",\"status\":\"modified\",\"generated\":false,\"hunks\":[]}]}"
                            }
                    )
                `shouldBe` Right
                    (gatheredDiff [file "a.lock" (Just Generated), file "src/A.hs" Nothing]).event

    describe "a diff index's line counts" $ do
        let gatheredDiff lines' =
                reviewRows
                    { event =
                        ReviewGathered
                            Log.Gathered
                            (Log.DiffIndex (Log.Diff Nothing Nothing Nothing [] lines'))
                    }
            decodedWith payload =
                decodeRow shipped (eventRow (gatheredDiff Nothing)) {Row.payload = payload}
        it "reads lines added and removed" $
            (.event)
                <$> known
                    ( decodedWith
                        "{\"source\":\"diff_index\",\"origin\":\"gathered\",\"files\":[],\"lines_added\":7,\"lines_removed\":2}"
                    )
                `shouldBe` Right (gatheredDiff (Just (Lines 7 2))).event
        it "reads a diff index an older kernel wrote, with no counts, as none" $
            (.event)
                <$> known
                    (decodedWith "{\"source\":\"diff_index\",\"origin\":\"gathered\",\"files\":[]}")
                `shouldBe` Right (gatheredDiff Nothing).event
        it
            "refuses lines added with no lines removed, and lines removed with no lines added"
            $ map
                decodedWith
                [ "{\"source\":\"diff_index\",\"origin\":\"gathered\",\"files\":[],\"lines_added\":7}"
                , "{\"source\":\"diff_index\",\"origin\":\"gathered\",\"files\":[],\"lines_removed\":2}"
                ]
                `shouldSatisfy` all
                    ( \case
                        Unknown _ -> True
                        Known _ -> False
                        Retired _ -> False
                    )

    describe "a shard's scope" $ do
        let shard scope =
                ShardPlanned
                    ( Log.Shard
                        (shardId "api")
                        (titled "the API")
                        (titled "it changes")
                        (Review.path "src" :| [])
                        []
                        []
                        scope
                    )
            decodedWith keys =
                (.event)
                    <$> known
                        ( decodeRow
                            shipped
                            (eventRow (line 2 (shard Log.Whole)))
                                { Row.payload =
                                    "{\"shard\":\"api\",\"title\":\"the API\",\"why\":\"it changes\",\"assigned\":[\"src\"],\"context\":[]"
                                        <> keys
                                        <> "}"
                                }
                        )
        it
            "reads a shard an older kernel wrote, with no tests key, and one of tests false, as whole"
            $ map decodedWith ["", ",\"tests\":false", ",\"tests\":true"]
                `shouldBe` map (Right . shard) [Log.Whole, Log.Whole, Log.TestsOnly]

    describe
        "a shard's and a planted reviewer's payload, version 2 since their after key is retired"
        $ do
            it "writes a shard and a planted reviewer at version 2" $
                map
                    (\event -> (eventRow (line 2 event)).schemaVersion)
                    [ ShardPlanned (plannedShard (shardId "api"))
                    , ReviewerPlanted (Placed (Locked DataModel) Log.WholeDiff)
                    ]
                    `shouldBe` [2, 2]

            it
                "law: reads every version 1 shard and planted reviewer, whatever its after, as the same event (AfterRetired)"
                . hedgehog
                $ do
                    event <-
                        forAll
                            (Gen.choice [ShardPlanned <$> genShard, ReviewerPlanted <$> genPlaced])
                    after <- forAll (Gen.list (Range.linear 0 3) genText)
                    let row = eventRow (line 2 event)
                        v1Payload =
                            "{\"after\":"
                                <> Lazy.toStrict (Lazy.decodeUtf8 (encode after))
                                <> ","
                                <> Text.drop 1 row.payload
                    fmap
                        (.event)
                        (known (decodeRow shipped row {Row.schemaVersion = 1, Row.payload = v1Payload}))
                        === Right event

    describe "a slice's worktree and size" $ do
        let merged counted = SliceMoved (sliceId "s1") (SliceMerged mergeHead counted)
            mergeHead = Sha "0123456789abcdef0123456789abcdef01234567"
            cut = SliceMoved (sliceId "s1") (WorktreeCut (absolutePath "/work/p3-parser"))
            decodedAs event payload =
                (.event)
                    <$> known
                        (decodeRow shipped (eventRow (line 2 event)) {Row.payload = payload})
            mergedWith keys =
                decodedAs
                    (merged Nothing)
                    ( "{\"slice\":\"s1\",\"head_sha\":\"0123456789abcdef0123456789abcdef01234567\""
                        <> keys
                        <> "}"
                    )
        it "reads a slice's worktree as the lead cut it, and refuses a relative one" $
            ( decodedAs cut "{\"slice\":\"s1\",\"worktree\":\"/work/p3-parser\"}"
            , isRight (decodedAs cut "{\"slice\":\"s1\",\"worktree\":\"p3-parser\"}")
            )
                `shouldBe` (Right cut, False)
        it "reads a merge's files and lines, and one an older kernel wrote as unsized" $
            map
                mergedWith
                [",\"files\":3,\"lines_added\":7,\"lines_removed\":2", ""]
                `shouldBe` [ Right (merged (Just (LineCounts 3 (Lines 7 2))))
                           , Right (merged Nothing)
                           ]
        it "refuses files with no lines, and lines with no files" $
            map
                (isRight . mergedWith)
                [ ",\"files\":3"
                , ",\"lines_added\":7,\"lines_removed\":2"
                , ",\"files\":3,\"lines_added\":7"
                ]
                `shouldBe` [False, False, False]

    describe "a slice's job" $ do
        let added = SliceAdded . Slice (sliceId "s1") [] (titled "build s1")
            withRows keys =
                (.event)
                    <$> known
                        ( decodeRow
                            shipped
                            (eventRow (line 2 (added Builds)))
                                { Row.payload =
                                    "{\"slice\":\"s1\",\"deps\":[],\"brief\":\"build s1\"" <> keys <> "}"
                                }
                        )
        it "reads a slice with no rows key, as written before the key, as building" $
            withRows "" `shouldBe` Right (added Builds)
        it "reads rows as the review rows and unmet requirements a fix slice fixes" $
            withRows
                ",\"rows\":[{\"kind\":\"row\",\"label\":\"A\"},{\"kind\":\"unmet\",\"key\":{\"kind\":\"keyed\",\"requirement\":\"R2\",\"version\":1}}]"
                `shouldBe` Right
                    (added (Fixes (Row (Label "A") :| [Unmet (Keyed (requirementId 2) (Version 1))])))
        it "refuses rows [], which no fix slice has" $
            isRight (withRows ",\"rows\":[]") `shouldBe` False
        it "refuses a failing check in rows: a fix slice fixes what a review pick names" $
            isRight (withRows ",\"rows\":[{\"kind\":\"failing\",\"check\":\"build\"}]")
                `shouldBe` False

    it
        "reads a review plan's sweep hit off docs-only, as a tier before its refusal held it, as dropped"
        $ let plannedTier =
                reviewRows
                    { event = stepTook (ReviewPlanDone (Tiered (Code NotTrivial) noFacts) [])
                    }
           in (.event)
                <$> known
                    ( decodeRow
                        shipped
                        (eventRow plannedTier)
                            { Row.payload =
                                "{\"tier\":\"code\",\"changes_model\":false,\"changes_tests\":false,\"sweep_hit\":true,\"trivial\":false,\"groups\":[]}"
                            }
                    )
                `shouldBe` Right plannedTier.event

    it
        "reads a tier, group or judge row, steps the review run dropped, and a cleanup row, the step the engineer dropped, as retired"
        $ map
            ( \kind ->
                case decodeRow
                    shipped
                    (eventRow reviewRows) {Row.eventType = kind, Row.payload = "{}"} of
                    Retired _ -> True
                    Known _ -> False
                    Unknown _ -> False
            )
            ["tier.done", "group.done", "judge.done", "cleanup.done"]
            `shouldBe` [True, True, True, True]

    it "reads a gap logged before gaps named their source as the harness's" $
        let gap = Gapped (bareGap "slow")
         in (.event)
                <$> known
                    ( decodeRow
                        shipped
                        (eventRow (line 1 gap))
                            { Row.payload =
                                "{\"gap_kind\":\"other\",\"severity\":\"slowdown\",\"area\":\"plan\",\"text\":\"slow\",\"reporter\":\"engineer\",\"evidence\":[]}"
                            }
                    )
                `shouldBe` Right gap

    it "reads a row whose type it does not know as unknown" $
        decodeRow shipped (eventRow refused) {Row.eventType = "no_such_event"}
            `shouldBe` Unknown (unknownOf (eventRow refused) {Row.eventType = "no_such_event"})

    it "reads a row whose payload does not fit its type as unknown" $
        decodeRow shipped (eventRow refused) {Row.payload = "{}"}
            `shouldBe` Unknown (unknownOf (eventRow refused) {Row.payload = "{}"})

    it
        "reads an artifact whose kind fits not its location, or a relative path, as unknown"
        $ let row payload = (eventRow refused) {Row.eventType = "artifact", Row.payload = payload}
              file kind path =
                "{\"artifact_kind\":\""
                    <> kind
                    <> "\",\"location\":{\"kind\":\"file\",\"path\":\""
                    <> path
                    <> "\",\"sha256\":\""
                    <> Text.replicate 64 "a"
                    <> "\",\"size_bytes\":1}}"
              url kind =
                "{\"artifact_kind\":\""
                    <> kind
                    <> "\",\"location\":{\"kind\":\"url\",\"url\":\"https://x.org\"}}"
              misfits = [file "pr" "/a", url "plan", file "plan" "a/b"]
           in map (decodeRow shipped . row) misfits
                `shouldBe` map (Unknown . unknownOf . row) misfits

    it
        "reads a cause_owned row naming a group's slot as unknown: an owner is a lane's"
        $ let row =
                (eventRow refused)
                    { Row.eventType = "cause_owned"
                    , Row.payload = "{\"cause\":\"C1\",\"reviewer\":\"G1\"}"
                    }
           in decodeRow shipped row `shouldBe` Unknown (unknownOf row)

    it "reads a ruling and a READY logged before weights came as routine" $
        [ e.event
        | (kind, payload) <-
            [
                ( "ruled"
                , "{\"qid\":\"c1:3\",\"answer\":\"v2\",\"reason\":\"why\",\"cost\":\"none\",\"basis\":{\"kind\":\"none\"}}"
                )
            ,
                ( "handed_back"
                , "{\"child\":\"c1\",\"kind\":\"finished\",\"summary\":\"READY\"}"
                )
            ]
        , Known e <-
            [ decodeRow
                shipped
                (eventRow refused) {Row.eventType = kind, Row.payload = payload}
            ]
        ]
            `shouldBe` [ RuledOn
                            (QId (runId "c1") 3)
                            (Proposal (oneLine "v2") (oneLine "why") (oneLine "none") Nothing Routine)
                       , HandedBack (runId "c1") Nothing (Finished (oneLine "READY") Routine)
                       ]

    it "reads an aliased type as the type it names" $
        decodeRow retiring (eventRow refused) {Row.eventType = "refusal"}
            `shouldBe` Known refused

    it
        "reads a context_warned row, the hard stop's name before, as hard_stop_crossed"
        $ let crossed = refused {event = SelfResumed (HardStopCrossed (Tokens 600000))}
           in decodeRow shipped (eventRow crossed) {Row.eventType = "context_warned"}
                `shouldBe` Known crossed

    it "reads a row of a retired type as retired, its hook digest kept" $
        decodeRow
            retiring
            (eventRow refused)
                { Row.eventType = "legacy.note"
                , Row.payload = "{\"old\":1}"
                , Row.hookDigest = Just "0123456789abcdef"
                }
            `shouldBe` Retired
                RetiredEvent
                    { eventType = "legacy.note"
                    , payload = "{\"old\":1}"
                    , digest = Just (Digest "0123456789abcdef")
                    }

    it "reads a retired type as unknown to a kernel that never retired it" $
        decodeRow shipped (eventRow refused) {Row.eventType = "legacy.note"}
            `shouldBe` Unknown (unknownOf (eventRow refused) {Row.eventType = "legacy.note"})

    it "dumps a row as one JSON object, null for NULL, data verbatim" $
        dumpLine (eventRow refused) {Row.payload = "{\"b\":1,\"a\":2,\"a\":3}"}
            `shouldBe` "{\"run_id\":\"00010203\",\"seq\":2,\"schema_version\":1,\"type\":\"refused\",\"time\":\"2026-11-13T00:00:00.000Z\",\"session_id\":null,\"head_sha\":null,\"hook_digest\":null,\"data\":{\"b\":1,\"a\":2,\"a\":3}}"

    it "dumps the row #360 documents, its columns in the table's order" $
        encodeLine reviewRows
            `shouldBe` "{\"run_id\":\"r7f2\",\"seq\":12,\"schema_version\":1,\"type\":\"review.rows\",\"time\":\"2026-11-12T10:00:00.000Z\",\"session_id\":null,\"head_sha\":\"0123456789abcdef0123456789abcdef01234567\",\"hook_digest\":null,\"data\":{\"head_sha\":\"abc123\"}}"

    it "reads a row of run h, whose CLI ids read as hook ids, as unknown" $
        decodeLine
            (encodeLine reviewRows `replacing` ("\"run_id\":\"r7f2\"", "\"run_id\":\"h\""))
            `shouldSatisfy` malformed

    it "refuses a parent run h" $
        decodeLine
            ( encodeLine parentRun
                `replacing` ("\"run\":\"r7f2\",\"link\"", "\"run\":\"h\",\"link\"")
            )
            `shouldSatisfy` malformed

    it "reads a step's outcome inside a scope under its qualified type" $
        decodeLine
            ( encodeLine reviewRows
                `replacing` ("\"type\":\"review.rows\"", "\"type\":\"security/review.rows\"")
            )
            `shouldBe` Right reviewRows {event = tookIn securityScope (ReviewRows (Sha "abc123"))}

    it "reads a choice's enough inside a scope under its qualified type" $
        decodeLine
            ( encodeLine reviewRows {event = Took mempty (pickOf "gather" "enough")}
                `replacing` ("\"type\":\"gather.enough\"", "\"type\":\"x/gather.enough\"")
            )
            `shouldBe` Right reviewRows {event = Took (scopePath "x") (pickOf "gather" "enough")}

    it "writes a flow's picks under their choice's and branch's names" $
        map ((.eventType) . eventRow) flowPicks
            `shouldBe` ["architect.prompt", "prompt_kind.10x"]

    it
        "reads a pick no flow draws any more typed, as an old log's architect.issue and architect.engineer"
        $ map
            ( \old ->
                (.eventType) . eventRow
                    <$> decodeLine
                        ( encodeLine reviewRows {event = Took mempty (pickOf "architect" "finalize")}
                            `replacing` ("\"type\":\"architect.finalize\"", "\"type\":\"" <> old <> "\"")
                        )
            )
            ["architect.issue", "architect.engineer"]
            `shouldBe` [Right "architect.issue", Right "architect.engineer"]

    it "refuses a run's event inside a scope: only a step's outcome is named so" $
        decodeLine
            ( encodeLine reviewRows {event = Extended "why"}
                `replacing` ("\"type\":\"extend\"", "\"type\":\"security/extend\"")
            )
            `shouldSatisfy` malformed

    it "refuses a started run whose flow and review target disagree" $
        let started flowKeys =
                decodeLine
                    (encodeLine parentRun `replacing` ("\"flow\":\"engineer\"", flowKeys))
         in map
                started
                [ "\"flow\":\"review\""
                , "\"flow\":\"review\",\"review_pr\":\"https://github.com/o/r/pull/7\",\"review_base\":\"main\""
                , "\"flow\":\"engineer\",\"review_base\":\"main\""
                ]
                `shouldSatisfy` all malformed

    it "refuses a red CI result with no failing check" $
        decodeLine
            ( encodeLine reviewRows
                `replacing` ("review.rows", "await_ci.red")
                `replacing` ("{\"head_sha\":\"abc123\"}", "{\"head_sha\":\"abc123\",\"failing\":[]}")
            )
            `shouldSatisfy` malformed

    it "refuses a session start whose harness is empty" $
        decodeLine
            ( encodeLine
                reviewRows
                    { event =
                        SessionStarted
                            (Session (Harness "opencode") Nothing Nothing (ByHarness Trigger.Resumed) Nothing)
                    }
                `replacing` ("\"harness\":\"opencode\"", "\"harness\":\"\"")
            )
            `shouldSatisfy` malformed

    it "refuses a session start whose provider names no model" $
        decodeLine
            ( encodeLine
                reviewRows
                    { event =
                        SessionStarted
                            ( Session
                                (Harness "opencode")
                                Nothing
                                Nothing
                                (ByHarness Trigger.Resumed)
                                (Just (Model "glm-5" (Just (Provider "zhipuai"))))
                            )
                    }
                `replacing` ("\"request_model\":\"glm-5\",", "")
            )
            `shouldSatisfy` malformed

    it "refuses a handover whose summary or a next step is blank" $
        let handedOver =
                encodeLine
                    reviewRows
                        { event =
                            HandedOver
                                (Handover Context (verbatim "built") (verbatim "ship" :| []))
                        }
         in map
                (decodeLine . replacing handedOver)
                [("\"summary\":\"built\"", "\"summary\":\" \""), ("[\"ship\"]", "[\" \"]")]
                `shouldSatisfy` all malformed

    it "refuses picks naming a row twice" $
        decodeLine
            (encodeLine picked `replacing` ("\"rows\":[\"A\"]", "\"rows\":[\"A\",\"A\"]"))
            `shouldSatisfy` malformed

    it "refuses picks judging a requirement twice" $
        decodeLine
            ( encodeLine picked
                `replacing` ( metR1
                            , metR1
                                <> ",{\"kind\":\"keyed\",\"requirement\":\"R1\",\"version\":1,\"outcome\":\"not_met\"}"
                            )
            )
            `shouldSatisfy` malformed

    it "reads a voided seq of 2^53 - 1, I-JSON's largest integer" $
        (.event) <$> decodeLine (voidingSeq "9007199254740991")
            `shouldBe` Right (Voided 9007199254740991 "r")

    it "reads a voided seq of 2^53, past I-JSON's integers, as unknown" $
        decodeLine (voidingSeq "9007199254740992") `shouldSatisfy` malformed

    it "refuses a ruling whose answer breaks the line" $
        decodeLine
            ( encodeLine
                reviewRows
                    { event =
                        RuledOn
                            (QId (runId "c1") 3)
                            (Proposal (oneLine "v2") (oneLine "why") (oneLine "cost") Nothing Routine)
                    }
                `replacing` ("\"answer\":\"v2\"", "\"answer\":\"v2\\nREADY\"")
            )
            `shouldSatisfy` malformed

    it "refuses an instruction whose words are blank" $
        decodeLine
            ( encodeLine
                reviewRows
                    { event = Instructed (Instruction RuleInstruction (verbatim "x")) Nothing
                    }
                `replacing` ("\"text\":\"x\"", "\"text\":\" \\n \"")
            )
            `shouldSatisfy` malformed

    it "refuses an AWAIT that names nothing it awaits" $
        decodeLine
            ( encodeLine
                reviewRows
                    { event = HandedBack (runId "c1") Nothing (Awaits Merge (oneLine "https://pr/1"))
                    }
                `replacing` (",\"on\":\"merge\"", "")
            )
            `shouldSatisfy` malformed

    it "refuses a retag to any kind but security" $
        decodeLine
            ( encodeLine reviewRows {event = RetaggedSecurity (QId (runId "c1") 3)}
                `replacing` ("\"question_kind\":\"security\"", "\"question_kind\":\"design\"")
            )
            `shouldSatisfy` malformed

    describe "a base change's dependencies" $ do
        let row deps =
                (eventRow refused)
                    { Row.eventType = "task_base_changed"
                    , Row.payload =
                        "{\"task\":\"t1\",\"breakdown\":9,\"base\":{\"kind\":\"on_default\"},\"reason\":\"r\""
                            <> deps
                            <> "}"
                    }
            based deps =
                Known
                    refused
                        { event = TaskBaseChanged (TaskRef (TaskId "t1") 9) OnDefault (titled "r") deps
                        }
        it "reads a row with no deps key, as written before the key, as kept" $
            decodeRow shipped (row "") `shouldBe` based DepsKept
        it "reads deps [] as none, never as kept" $
            decodeRow shipped (row ",\"deps\":[]") `shouldBe` based (DepsSet Set.empty)
        it "reads a repeated dependency once" $
            decodeRow shipped (row ",\"deps\":[\"t2\",\"t2\"]")
                `shouldBe` based (DepsSet (Set.fromList [TaskId "t2"]))
    describe "a reviewer's hand-back" $ do
        let handedBack =
                (eventRow refused)
                    { Row.eventType = "reviewer_handed_back"
                    , Row.payload = "{\"reviewer\":\"G1\",\"handback_token\":\"ready\"}"
                    }
            textless =
                ReviewerMoved
                    (Slot (GroupId 1) Log.WholeDiff)
                    (ReviewerHandedBack (Told ReadyWord) Nothing)
        it
            "reads a row with no handback key, as written before the key, as one with no text"
            $ decodeRow shipped handedBack `shouldBe` Known refused {event = textless}
        it
            "reads handback_error beside failed as the kernel's rejection, and refuses it beside ready"
            $ map
                ( \payload ->
                    either
                        (const Nothing)
                        (Just . (.event))
                        (known (decodeRow shipped handedBack {Row.payload = payload}))
                )
                [ "{\"reviewer\":\"G1\",\"handback_token\":\"failed\",\"handback_error\":\"no Coverage\"}"
                , "{\"reviewer\":\"G1\",\"handback_token\":\"ready\",\"handback_error\":\"no Coverage\"}"
                ]
                `shouldBe` [ Just
                                ( ReviewerMoved
                                    (Slot (GroupId 1) Log.WholeDiff)
                                    (ReviewerHandedBack (Rejected (titled "no Coverage")) Nothing)
                                )
                           , Nothing
                           ]
  where
    refused =
        Envelope
            { source = Cli
            , seq = 2
            , ts = UTCTime (fromGregorian 2026 11 13) 0
            , run = runId "00010203"
            , head = Nothing
            , session = Nothing
            , event = Refused (Note (RefusalCode "no_edge") "n" "f")
            }
    begun =
        refused
            { seq = 1
            , run = runId "0a0b0c0d"
            , event =
                Started
                    Start
                        { flow = Leads Engineer
                        , notes = "/child"
                        , principal =
                            ByRole (Parent (runId "00010203") (InFan (Tasked (TaskId "t1")))) OwnPr minBound
                        , interface = Set.empty
                        , worktree = absolutePath "/work"
                        , repo = Nothing
                        , deadline = Nothing
                        }
            }

-- | The envelope a row decodes to, or why not.
known :: Decoded -> Either Decoded Envelope
known = \case
    Known e -> Right e
    other -> Left other

-- | The row as unknown to this kernel: its type, version and data as stored.
unknownOf :: EventRow -> UnknownEvent
unknownOf row =
    UnknownEvent
        { eventType = row.eventType
        , schemaVersion = row.schemaVersion
        , payload = row.payload
        }

-- | The event's type, out of any scope: one label per type a property draws.
typeOf :: Envelope -> LabelName
typeOf e = fromString (Text.unpack (snd (unqualify (eventType e.event))))

{- | The value with one of its objects, at any depth, changed by @change@:
the codec's objects only, never inside a stopgap's @value@, the user's data.
-}
atSomeObject :: (Object -> Gen Object) -> Value -> Gen Value
atSomeObject change = \case
    Object o ->
        Gen.choice $
            (Object <$> change o)
                : [ Object . (\v' -> KeyMap.insert k v' o) <$> atSomeObject change v
                  | (k, v) <- KeyMap.toList o
                  , k /= "value"
                  , holdsObject v
                  ]
    Array vs ->
        Gen.choice
            [ (\v' -> toJSON (before <> (v' : after))) <$> atSomeObject change v
            | i <- [0 .. length vs - 1]
            , (before, v : after) <- [splitAt i (toList vs)]
            , holdsObject v
            ]
    other -> pure other
  where
    holdsObject = \case
        Object _ -> True
        Array vs -> any holdsObject vs
        _ -> False

-- | An object one change from this one: a key added, its value replaced, or dropped.
nearby :: Object -> Gen Object
nearby o =
    Gen.choice $
        ( KeyMap.insert
            <$> Gen.choice (keyOf : [Gen.element keys | not (null keys)])
            <*> genJson
            <*> pure o
        )
            : [(`KeyMap.delete` o) <$> Gen.element keys | not (null keys)]
  where
    keys = KeyMap.keys o

keyOf :: Gen Key.Key
keyOf = Key.fromText <$> genText

payloadValue :: Text -> Value
payloadValue raw =
    either
        (error . ("a payload that is no JSON: " <>))
        id
        (Aeson.eitherDecodeStrictText raw)

jsonText :: Value -> Text
jsonText = Lazy.toStrict . Lazy.decodeUtf8 . encode

-- | Every case of each nullary enum a payload holds, as the log spells it.
enumSpellings :: [Text]
enumSpellings =
    concat
        [ map questionKindName [minBound ..]
        , map areaName [minBound ..]
        , map judgementName [minBound ..]
        , map planName [minBound ..]
        , map reasonText [minBound ..]
        , map waitingText [minBound ..]
        , map flowText [minBound ..]
        , map fuelName [minBound ..]
        , map topicText [minBound ..]
        , map fileKindText [minBound ..]
        , map urlKindText [minBound ..]
        , map handoverReasonText [minBound ..]
        , map gapKindText [minBound ..]
        , map gapSourceText [minBound ..]
        , map severityText [minBound ..]
        , map tokenWordName [minBound ..]
        , map errorKindText [minBound ..]
        , map sessionEndReasonText [minBound ..]
        , map spawnRefusalText [minBound ..]
        , map relayRefusalText [minBound ..]
        , map refusalCaseText [minBound ..]
        , map sourceOriginText [minBound ..]
        , map sourceKindText [minBound ..]
        , map changeCaseText [minBound ..]
        , map severityName [minBound ..]
        , map dropReasonCaseText [minBound ..]
        , map categoryCaseText [minBound ..]
        , map confidenceText [minBound ..]
        ]

-- | Lowercase snake_case: words of @a-z@ and @0-9@, joined by single underscores.
snakeCase :: Text -> Bool
snakeCase =
    all
        ( \word -> not (Text.null word) && Text.all (\c -> isAsciiLower c || isDigit c) word
        )
        . Text.splitOn "_"

-- | These events' payloads as one JSON array, a payload a line, each verbatim.
payloads :: NonEmpty Event -> Text
payloads events =
    "[\n"
        <> Text.intercalate ",\n" [(eventRow (line 1 e)).payload | e <- toList events]
        <> "\n]\n"

{- | An event of each type but a step's outcome, in each case of the unions
it holds: its golden is @payload/<type>.json@.
-}
eventGoldens :: [NonEmpty Event]
eventGoldens =
    [ Started
        ( Start
            (Leads Engineer)
            "/notes/r7f2"
            (ByUser OwnPr)
            (Set.fromList [minBound ..])
            (absolutePath "/work/r7f2")
            (Just (Repo "o" "r"))
            (Just (UTCTime (fromGregorian 2026 12 10) 43200))
        )
        :| [ Started
                ( Start
                    (Leads Architect)
                    "/n"
                    (ByCaller (RoundOn pr))
                    Set.empty
                    (absolutePath "/w")
                    Nothing
                    Nothing
                )
           , Started
                ( Start
                    (Leads TenX)
                    "/n"
                    (ByRole (Parent parent (InFan (Tasked (TaskId "t1")))) OwnPr ChildConfirms)
                    (Set.singleton Await)
                    (absolutePath "/w")
                    Nothing
                    Nothing
                )
           , Started
                ( Start
                    (Leads Engineer)
                    "/n"
                    (ByRole (Parent parent (InFan Untasked)) (RoundOn pr) ParentDecided)
                    Set.empty
                    (absolutePath "/w")
                    Nothing
                    Nothing
                )
           , Started
                ( Start
                    (Leads Architect)
                    "/n"
                    (ByRole (Parent parent Direct) OwnPr ChildConfirms)
                    Set.empty
                    (absolutePath "/w")
                    Nothing
                    Nothing
                )
           , Started
                ( Start
                    (Reviews (ReviewsPr pr))
                    "/n"
                    (ByUser OwnPr)
                    Set.empty
                    (absolutePath "/w")
                    (Just (Repo "o" "r"))
                    Nothing
                )
           , Started
                ( Start
                    (Reviews (ReviewsFrom (Branch "main")))
                    "/n"
                    (ByRole (Parent parent Direct) OwnPr ChildConfirms)
                    Set.empty
                    (absolutePath "/w")
                    Nothing
                    Nothing
                )
           ]
    , Extended "the plan grew a slice" :| []
    , Reopened "the blocker is fixed" :| []
    , FedBack Negative (titled "the button reads Save, not Submit")
        :| [ FedBack Neutral (titled "the copy is fine")
           , FedBack Positive (titled "fast and clean")
           ]
    , Gapped
        ( Gap
            Gap.Harness
            Kernel
            Blocker
            (GapArea (oneLine "implement"))
            (gapText "no test drives the CLI's --help")
            implementer
            [OfEvent (EventRef parent 4), OfUrl (uri "https://github.com/o/r/issues/9")]
        )
        :| [ Gapped
                ( Gap
                    Gap.Code
                    Gap.Other
                    Slowdown
                    (GapArea (oneLine "plan"))
                    (gapText "slow")
                    (AgentRole "engineer")
                    []
                )
           ]
    , GapMoved 3 (Propose (uri "https://github.com/o/r/pull/8")) :| []
    , GapMoved 3 (Close (Fixed (uri "https://github.com/o/r/pull/8"))) :| []
    , GapMoved 3 (Close (WontFix (oneLine "out of scope"))) :| []
    , GapSourced 3 Gap.Code :| [GapSourced 3 Gap.Setup, GapSourced 3 Gap.Harness]
    , Stopped (Stop Blocked "no access to the repo") :| []
    , Overridden (StateName "review") "the user said so" :| []
    , Refused (Note (RefusalCode "no_edge") "no such step" "run state next") :| []
    , Asked
        (Asking (Question qid Design (oneLine "v1 or v2?")) (StateName "plan") Itself)
        mempty
        :| [ Asked
                ( Asking
                    (Question qid Fact (oneLine "which port?"))
                    (StateName "plan")
                    (Subagent researcher)
                )
                mempty
           , Asked
                ( Asking
                    (Question qid Stuck (oneLine "what now?"))
                    (StateName "plan")
                    (ChildRun child)
                )
                mempty
           , Asked
                (Asking (Question qid Design (oneLine "v1 or v2?")) (StateName "plan") Itself)
                (runLabels ["code", "Design"])
           ]
    , RetaggedSecurity qid :| []
    , ruled Nothing Routine
        :| [ ruled (Just (AnsweredBy (Numbered parent 4))) Routine
           , ruled (Just (AnsweredBy (Hashed (Digest "0123456789abcdef")))) Routine
           , ruled (Just (Obvious (oneLine "the docs say so"))) Routine
           , ruled Nothing Important
           ]
    , Forwarded qid TheUser
        :| [Forwarded qid (ParentRun parent), Forwarded qid TheCaller]
    , Answered qid (Chose "v2") TheUser
        :| [ Answered qid (Other "neither") (ParentRun parent)
           , Answered qid (Chose "v1") TheCaller
           ]
    , QuestionParked qid (oneLine "waits on the user") :| []
    , Spawning t1 :| []
    , Spawned (Child child (Tasked t1) "/wt/t1")
        :| [Spawned (Child child Untasked "/wt/c1")]
    , Resumed child (Just t1) :| [Resumed child Nothing]
    , Gone child (HandoverBy User)
        :| [ Gone child (HandoverBy Context)
           , Gone child (HandoverBy Crash)
           , Gone child (Released (oneLine "its session closed"))
           ]
    , HandedBack
        child
        (Just t1)
        (Finished (oneLine "READY https://github.com/o/r/pull/7") Routine)
        :| [ HandedBack child (Just t1) (AsksUp qid)
           , HandedBack child (Just t1) (Awaits Ci (oneLine "https://github.com/o/r/pull/7"))
           , HandedBack
                child
                (Just t1)
                (Awaits Merge (oneLine "https://github.com/o/r/pull/7"))
           , HandedBack child (Just t1) (Ended (Stop OutOfRounds "three rounds, still red"))
           , HandedBack
                child
                Nothing
                (Finished (oneLine "READY https://github.com/o/r/pull/7") Routine)
           , HandedBack
                child
                (Just t1)
                (Finished (oneLine "READY https://github.com/o/r/pull/7") Important)
           ]
    , TaskMoved t1 (InCi pr)
        :| [ TaskMoved t1 (InReview pr)
           , TaskMoved t1 (Merged pr)
           , TaskMoved t1 (Kept pr)
           , TaskMoved t1 (Round pr)
           , TaskMoved t1 (Parked "waits on a decision" (Just pr))
           , TaskMoved t1 (Parked "waits on a decision" Nothing)
           , TaskMoved t1 (Delivered pr)
           ]
    , Held t1 pr :| []
    , ActedOn t1 pr :| []
    , TaskAdded 9 everyKey
        :| [ TaskAdded 9 (plainTask "t1" []) {Artifact.base = OnEpic (epicNamed "payments")}
           ]
    , Restarted :| []
    , WorkerHandedBack implementer (oneLine "READY abc123") :| []
    , AgentEnded agent :| []
    , Voided 7 "logged in the wrong run" :| []
    , WorktreeMoved (absolutePath "/work/b") (Just (Repo "o" "r"))
        :| [WorktreeMoved (absolutePath "/work/c") Nothing]
    , ArtifactLogged
        ( File
            ( FileArtifact
                Plan
                (FileRef (absolutePath "/notes/r7f2/plan.md") (sha256Of "abc") (Size 3))
            )
        )
        (Just 4)
        (Just (SpanId 9))
        mempty
        Core
        :| [ ArtifactLogged
                (Registry.Url Pr (uri "https://github.com/o/r/pull/7"))
                Nothing
                Nothing
                mempty
                Useful
           , ArtifactLogged
                (Registry.Url Pr (uri "https://github.com/o/r/pull/7"))
                Nothing
                Nothing
                (runLabels ["design", "v2.1_draft-B"])
                Archive
           ]
    , Noted "decisions" "the cap stays at 1 MiB" mempty Core
        :| [Noted "decisions" "the cap stays at 1 MiB" (runLabels ["design"]) Useful]
    , Retiered 12 Core :| [Retiered 12 Useful, Retiered 12 Archive]
    , HandedOver
        ( Handover
            Context
            (verbatim "slice A built")
            (verbatim "build slice B" :| [verbatim "open the PR"])
        )
        :| []
    , SessionStarted
        ( Session
            (Harness "claude-code")
            (Just (absolutePath "/home/u/t.jsonl"))
            (Just (absolutePath "/home/u/repo"))
            (ByHarness Startup)
            (Just (Model "opus" (Just (Provider "anthropic"))))
        )
        :| [ SessionStarted
                (Session (Harness "opencode") Nothing Nothing (ByHarness Trigger.Resumed) Nothing)
           , SessionStarted
                ( Session
                    (Harness "opencode")
                    Nothing
                    Nothing
                    (ByHarness Trigger.Resumed)
                    (Just (Model "glm-5" Nothing))
                )
           ]
    , SpanStarted
        ( SpanStart
            implementer
            implementer
            (Harness "claude-code")
            "Build slice A.\nFuel: Max."
            (Just (SpanId 3))
            (Just (Model "opus" (Just (Provider "anthropic"))))
            (Just (StateName "build/implement"))
            ( InRepo
                (absolutePath "/work/p3-parser")
                (Sha "89abcdef0123456789abcdef0123456789abcdef")
            )
        )
        :| [ SpanStarted
                ( SpanStart
                    (AgentRole "Explore")
                    (AgentRole "Explore")
                    (Harness "opencode")
                    "find the codec"
                    Nothing
                    Nothing
                    Nothing
                    NoRepo
                )
           , SpanStarted
                ( SpanStart
                    (AgentRole "Explore")
                    (AgentRole "Explore")
                    (Harness "opencode")
                    "find the codec"
                    Nothing
                    (Just (Model "deepseek-v4" Nothing))
                    Nothing
                    NoRepo
                )
           ]
    , SpanEnded
        (SpanId 5)
        (WithHandback (Told ReadyWord) "READY built\nTouches: none")
        ( Response
            (Usage (Just 1200) (Just 300) (Just 800) (Just 100) (Just 900))
            (Just (ModelId "claude-opus-4-5"))
        )
        (Just (Sha "0123456789abcdef0123456789abcdef01234567"))
        :| [ SpanEnded
                (SpanId 5)
                (WithHandback (Told BlockedWord) "BLOCKED no access")
                (Response (Usage (Just 10) Nothing Nothing Nothing Nothing) Nothing)
                Nothing
           , SpanEnded
                (SpanId 8)
                (WithHandback (Rejected (titled "no ## Coverage section")) "READY\nOk.")
                unreported
                Nothing
           , SpanEnded
                (SpanId 9)
                ( WithHandback
                    (Trimmed ReadyWord ("F2 :3 Major no path\n   Why.\n   Fix: Fix." :| []))
                    "READY\n## Coverage\nsrc/Main.hs\n## Findings\nF2 :3 Major no path\n   Why.\n   Fix: Fix."
                )
                unreported
                Nothing
           , SpanEnded
                (SpanId 10)
                ( WithHandback
                    ( Concerned
                        BlockedWord
                        (Concern ("Unread above every section: No shell." :| ["No verdict on R1."]))
                    )
                    "BLOCKED no access\nNo shell."
                )
                unreported
                Nothing
           , SpanEnded (SpanId 6) (NoHandback Nothing) unreported Nothing
           , SpanEnded
                (SpanId 7)
                (NoHandback (Just "Built it.\nAll green."))
                (Response (Usage (Just 50) Nothing Nothing Nothing Nothing) Nothing)
                Nothing
           ]
    , EpicMoved payments (Opens (Repo "o" "r") (Branch "epic/payments")) :| []
    , EpicMoved payments (Readies pr) :| []
    , EpicMoved payments Merges :| []
    , TaskHead t1 (Sha "0123456789abcdef0123456789abcdef01234567") :| []
    , TaskBaseChanged t1 OnDefault (titled "t2 merged") DepsKept
        :| [ TaskBaseChanged t1 (OnEpic payments) (titled "restack") DepsKept
           , TaskBaseChanged t1 (OnTask (TaskId "t2")) (titled "restack onto t2") DepsKept
           , TaskBaseChanged
                t1
                (OnTask (TaskId "t3"))
                (titled "restack onto a later task")
                (DepsSet (Set.fromList [TaskId "t3", TaskId "t2"]))
           , TaskBaseChanged
                t1
                OnDefault
                (titled "its dependency dropped")
                (DepsSet Set.empty)
           ]
    , Instructed
        (Instruction GoalInstruction (verbatim "Ship the stopgap rows.\nKeep it small."))
        Nothing
        :| [ Instructed (Instruction ScopeInstruction (verbatim "only the kernel")) (Just 4)
           , Instructed (Instruction RuleInstruction (verbatim "no new verb")) Nothing
           , Instructed
                (Instruction PermissionInstruction (verbatim "you may rebase the epic"))
                Nothing
           ]
    , UserNeeded
        ( Need
            (titled "add the deploy key")
            (Set.fromList [t1, TaskRef (TaskId "t2") 9])
            (Just (uri "https://github.com/o/r/settings/keys"))
        )
        :| [UserNeeded (Need (titled "approve the app") Set.empty Nothing)]
    , UserNeededDone 5 (Just (titled "added it")) :| [UserNeededDone 5 Nothing]
    , StopgapSet
        (StopgapAt Nothing (stopgapKey "deploy.window"))
        (ijson "{\"from\": \"09:00\", \"days\": [1, 2], \"note\": null}")
        (titled "no typed event holds it")
        :| [ StopgapSet
                (StopgapAt (Just t1) (stopgapKey "review.focus_area"))
                (ijson "\"x\"")
                (titled "the reviewer asked")
           ]
    , StopgapUnset
        (StopgapAt Nothing (stopgapKey "deploy.window"))
        (titled "deployed")
        :| [ StopgapUnset
                (StopgapAt (Just t1) (stopgapKey "review.focus_area"))
                (titled "reviewed")
           ]
    , Observed (AgentErrored Main RateLimited "You've hit your limit")
        :| [ Observed (AgentErrored (AgentKey agent) kind "the error text")
           | kind <- [AuthFailed ..]
           ]
    , Observed (SessionEnded EndedByClear (Just 180000))
        :| [Observed (SessionEnded reason Nothing) | reason <- [EndedByResume ..]]
    , Observed (WatchdogWaited waited) :| []
    , Observed (WakeArmed (Quiet 1800)) :| []
    , Observed (WakeChecked (Woke Silent) (Quiet 1925))
        :| [Observed (WakeChecked (Woke UsageLimit) (Quiet 1860))]
        <> [Observed (WakeChecked (Slept reason) (Quiet 300)) | reason <- [minBound ..]]
    , Observed (HandoverContext (Tokens 312480)) :| []
    , Observed (ResumeContext (Tokens 41210)) :| []
    , Observed (ItemLoaded 17 (Tokens 2304)) :| []
    , Observed
        ( HandbackRefused
            (AgentKey agent)
            implementer
            (Just (SpanId 191))
            (NoArea "kernel src")
            "READY fixed"
        )
        :| map
            ( Observed
                . (\refusal -> HandbackRefused Main implementer Nothing refusal "AWAIT a review")
            )
            [ NoToken
            , NoSimplified Nothing
            , NoSimplified (Just (Sha "0123456789abcdef0123456789abcdef01234567"))
            , NotAwaitable "a review" Nothing
            , NotAwaitable "a review" (Just child)
            , Why "the run stopped"
            ]
    , SelfResumed (HardStopCrossed (Tokens 300000)) :| []
    , SelfResumed (DrainStarted (Tokens 400123)) :| []
    , SelfResumed (SpawnRefused (Just (AgentRole "engineer")) Draining)
        :| [ SelfResumed (SpawnRefused Nothing AtCap)
           , SelfResumed (SpawnRefused (Just (AgentRole "reviewer")) SpawnerOnly)
           , SelfResumed (SpawnRefused (Just (AgentRole "researcher")) NotReady)
           ]
    , SelfResumed DrainFinished :| []
    , SelfResumed
        ( SuccessorLaunched
            ( Launch
                (Successor (titled "run-0a1b-2") (titled "run-0a1b") (titled "linux-systemd"))
                2
            )
        )
        :| []
    , SelfResumed (RelayRefused StoppedRun)
        :| map (SelfResumed . RelayRefused) [FinishedRun ..]
    , SelfResumed PredecessorEnded :| []
    , ReviewGathered
        Log.Gathered
        ( Log.DiffIndex
            ( Log.Diff
                (Just (Branch "origin/main"))
                (Just (Sha "0123456789abcdef0123456789abcdef01234567"))
                (Just (Review.round' 2))
                [Log.DiffFile (Review.path "src/new.hs") Log.Added Nothing [Hunk 1 12]]
                (Just (Lines 12 0))
            )
        )
        :| ReviewGathered
            Log.Gathered
            ( Log.DiffIndex . flip (Log.Diff Nothing Nothing Nothing) Nothing $
                [ Log.DiffFile (Review.path "src/new.hs") Log.Added Nothing [Hunk 1 12]
                , Log.DiffFile
                    (Review.path "src/Main.hs")
                    Log.Modified
                    Nothing
                    [Hunk 3 2, Hunk 40 0]
                , Log.DiffFile (Review.path "src/old.hs") Log.Deleted Nothing []
                , Log.DiffFile
                    (Review.path "src/To.hs")
                    (Log.Renamed (Review.path "src/From.hs"))
                    Nothing
                    [Hunk 7 1]
                , Log.DiffFile
                    (Review.path "src/Copy.hs")
                    (Log.Copied (Review.path "src/Main.hs"))
                    Nothing
                    []
                , Log.DiffFile (Review.path "bin/run") Log.TypeChanged Nothing []
                , Log.DiffFile
                    (Review.path "package-lock.json")
                    Log.Modified
                    (Just Generated)
                    [Hunk 1 300]
                , Log.DiffFile (Review.path "vendor/lib.js") Log.Added (Just Vendored) [Hunk 1 80]
                , Log.DiffFile
                    (Review.path "fixtures/big.json")
                    Log.Added
                    (Just Noise)
                    [Hunk 1 900]
                ]
            )
        : [ ReviewGathered origin (Log.Body kind body)
          | (origin, kind, body) <-
                (Log.Inherited, Log.EarlierThreads, "")
                    : [(Log.Gathered, kind, "the text gathered") | kind <- [minBound ..]]
          ]
    , CausesListed
        ( Cause.Listing
            [titled "an empty body drops the request - verified, src/Api.hs:40"]
            1
        )
        :| [CausesListed (Cause.Listing [] 0)]
    , CauseOwned
        (causeId 1)
        (Cause.OwnedBy (Cause.LaneSlot BlockersLane (Log.Planned (shardId "api"))))
        :| [ CauseOwned
                (causeId 2)
                (Cause.OwnedBy (Cause.LaneSlot BlockersLane Log.WholeDiff))
           , CauseOwned
                (causeId 3)
                (Cause.Settled (titled "no lane reads the deploy script"))
           ]
    , ShardPlanned
        ( Log.Shard
            (shardId "api")
            (titled "the HTTP layer")
            (titled "its handlers change together")
            (Review.path "src/Api.hs" :| [Review.path "src/Api/Auth.hs"])
            [Review.path "src/Db.hs"]
            [Review.path "src/OldApi.hs"]
            Log.Whole
        )
        :| [ ShardPlanned
                ( Log.Shard
                    (shardId "specs")
                    (titled "the API's tests")
                    (titled "they pin the handlers")
                    (Review.path "test/Api" :| [])
                    []
                    []
                    Log.TestsOnly
                )
           ]
    , ShardDropped (shardId "api") :| []
    , FileDeferred
        (Review.path "vendor")
        (titled "third-party code, reviewed where it comes from")
        :| []
    , FileReviewed (LaneId BlockersLane) Log.WholeDiff (Review.path "src/Main.hs")
        :| [ FileReviewed
                (GroupId 2)
                (Log.Planned (shardId "api"))
                (Review.path "src/Api.hs")
           ]
    , FindingRaised
        (Log.At (Log.ThisRound Log.WholeDiff Nothing))
        (raisedAt "1.blockers.1" (atLine (Review.path "src/Main.hs") (Review.line 42)))
        :| [ FindingRaised
                (Log.At (Log.ThisRound Log.WholeDiff Nothing))
                ( raisedAt
                    "1.blockers.2"
                    ( AtLines
                        (Review.path "src/Main.hs")
                        (Review.spanning (Review.line 64) (Review.line 72))
                    )
                )
           , FindingRaised
                (Log.At (Log.ThisRound (Log.Planned (shardId "api")) Nothing))
                (raisedAt "2.G1.3" (InFile (Review.path "src/Api.hs")))
           , FindingRaised
                (Log.At (Log.PostedIn (Review.round' 2)))
                (raisedAt "1.tests.1" (InFile (Review.path "src/Api.hs")))
           , FindingRaised
                (Log.FromConcern (Review.no 1))
                (raisedAt "1.blockers.3" (InFile (Review.path "src/Main.hs")))
           ]
    , FindingTriaged
        (Review.findingId "1.blockers.1")
        (Review.Kept Review.Major (Review.Bug Review.Confirmed))
        :| [ FindingTriaged
                (Review.findingId "1.blockers.1")
                (Review.Kept Review.Minor category)
           | category <-
                [ Review.Security Review.Potential (Review.cweIdFrom 79)
                , Review.Security Review.Confirmed Nothing
                , Review.DataIntegrity Review.Potential
                , Review.Requirement (requirementId 2)
                , Review.Performance
                , Review.Design
                , Review.Rule (Review.path ".claude/rules/haskell.md")
                , Review.Tests
                , Review.Other
                ]
           ]
        <> [ FindingTriaged (Review.findingId "1.blockers.1") (Review.Dropped reason)
           | reason <- map Review.Discarded discards <> [Review.Fixed, Review.Refuted]
           ]
    , ConcernDropped
        (Review.concernId "1.blockers.c1")
        ( Review.Discard
            Review.OutsideDiff
            (Just (titled "the concern is about the old handler"))
        )
        :| [ ConcernDropped (Review.concernId "1.blockers.c1") discard | discard <- discards
           ]
    , RequirementJudged
        (Slot (GroupId 1) (Log.Planned (shardId "api")))
        (requirementId 2)
        Met
        (titled "the handler checks the token")
        :| [ RequirementJudged
                (Slot (GroupId 1) Log.WholeDiff)
                (requirementId 3)
                judgement
                (titled "no test reads the expiry")
           | judgement <- [NotMet, Unverified]
           ]
    ]
  where
    raisedAt fid location = Review.findingAt fid location Review.Blocker
    -- Each discard reason, the false positive's with a note.
    discards =
        [ Review.Discard (Review.Duplicate (Review.findingId "1.blockers.2")) Nothing
        , Review.Discard
            (Review.FalsePositive (Review.path "src/Main.hs") (Review.line 40))
            (Just (titled "line 40 resets the count first"))
        , Review.Discard Review.OutsideDiff Nothing
        , Review.Discard
            (Review.Disputed (titled "the limit is per process by design"))
            Nothing
        ]
    qid = QId child 3
    parent = runId "r7f2"
    child = runId "c1"
    t1 = TaskRef (TaskId "t1") 9
    researcher = AgentRole "researcher"
    implementer = AgentRole "implementer"
    agent = AgentId "a1b2"
    waited = aWait (on 36000) (on 36150.25) 5 429
    on = UTCTime (fromGregorian 2026 12 4)
    payments = epicNamed "payments"
    ruled basis =
        RuledOn qid
            . Proposal (oneLine "v2") (oneLine "the docs say so") (oneLine "an hour") basis

{- | A step outcome of each payload shape, named by the shape: its golden
is @payload/outcome-<shape>.json@. Outcomes of one shape write the same keys.
-}
outcomeGoldens :: [(String, NonEmpty AnyOutcome)]
outcomeGoldens =
    [ ("none", outcome NotesDone :| [])
    , ("level", outcome (LevelSet Max) :| [])
    , ("path", outcome (PlanDone "/notes/r7f2/plan.md") :| [])
    ,
        ( "draft"
        , outcome (DraftDone (DraftPr pr (Branch "main") (Branch "feature"))) :| []
        )
    ,
        ( "commit"
        , outcome (ImplementDone (Commit sha (Set.fromList [minBound ..]))) :| []
        )
    , ("head", outcome (ReviewRows sha) :| [])
    ,
        ( "picks"
        , outcome
            ( PickLoop
                ( Picks
                    (Set.fromList [Label "A", Label "B"])
                    ( Map.fromList
                        [ (Keyed (requirementId 1) (Version 1), Met)
                        , (Keyed (requirementId 2) (Version 2), NotMet)
                        , (Legacy "the docs build", Unverified)
                        ]
                    )
                )
            )
            :| [outcome (PickFinal (Picks Set.empty Map.empty))]
        )
    , ("failing", outcome (AwaitCiRed sha (Check "lint" :| [Check "test"])) :| [])
    , ("url", outcome (TicketWritten ticket) :| [])
    ,
        ( "correction"
        , outcome (AdjustDone (corrected "keep the retry, drop the cache")) :| []
        )
    ,
        ( "tasks"
        , outcome (BreakdownDone engineers (listedOf (plainTask "t1" [] :| [everyKey])))
            :| []
        )
    ]
  where
    sha = Sha "0123456789abcdef0123456789abcdef01234567"

pr :: Url
pr = Url "https://github.com/o/r/pull/7"

ticket :: Url
ticket = Url "https://github.com/o/r/issues/3"

-- | A task that writes every key a task has, its tagged shape a round's.
everyKey :: Task
everyKey =
    (plainTask "t2" ["t1"])
        { fuel = Max
        , qa = True
        , heavy = True
        , security = Set.fromList [minBound ..]
        , shape = RoundOn pr
        , plan = ParentDecided
        , repo = Just (Repo "o" "r")
        , worktree = shellPath "/wt/t2"
        , Artifact.flow = TenXFlow
        , Artifact.base = OnTask (TaskId "t1")
        }

-- | #360's example line.
reviewRows :: Envelope
reviewRows =
    Envelope
        { source = Cli
        , seq = 12
        , ts = UTCTime (fromGregorian 2026 11 12) 36000
        , run = runId "r7f2"
        , head = Just (Sha "0123456789abcdef0123456789abcdef01234567")
        , session = Nothing
        , event = stepTook (ReviewRows (Sha "abc123"))
        }

-- | Picks of row A, with R1 met.
picked :: Envelope
picked =
    reviewRows
        { event =
            stepTook
                ( PickLoop
                    ( Picks
                        (Set.singleton (Label "A"))
                        (Map.singleton (Keyed (requirementId 1) (Version 1)) Met)
                    )
                )
        }

metR1 :: Text
metR1 =
    "{\"kind\":\"keyed\",\"requirement\":\"R1\",\"version\":1,\"outcome\":\"met\"}"

-- | The architect's picks of two of its actions.
flowPicks :: [Envelope]
flowPicks =
    [ reviewRows {event = Took mempty (pickOf "architect" "prompt")}
    , reviewRows {event = Took mempty (pickOf "prompt_kind" "10x")}
    ]

-- | A dumped void, reason @r@, of the seq this JSON number spells.
voidingSeq :: Text -> Text
voidingSeq n =
    encodeLine reviewRows {event = Voided 7 "r"}
        `replacing` ("\"seq\":7", "\"seq\":" <> n)

-- | A started line naming parent run r7f2.
parentRun :: Envelope
parentRun =
    reviewRows
        { event =
            Started
                ( Start
                    (Leads Engineer)
                    "notes"
                    ( ByRole
                        (Parent (runId "r7f2") (InFan (Tasked (TaskId "t1"))))
                        OwnPr
                        ChildConfirms
                    )
                    mempty
                    (absolutePath "/work")
                    Nothing
                    Nothing
                )
        }

-- | An envelope's row as @state dump@ prints it.
encodeLine :: Envelope -> Text
encodeLine = dumpLine . eventRow

-- | A dumped row read back: its envelope, or the row this kernel does not read.
decodeLine :: Text -> Either Decoded Envelope
decodeLine raw =
    either (error . ("not a dumped row: " <>)) (known . decodeRow shipped) $
        Aeson.eitherDecodeStrictText raw >>= parseEither (withObject "row" rowOf)
  where
    rowOf o =
        EventRow
            <$> o .: "run_id"
            <*> o .: "seq"
            <*> o .: "schema_version"
            <*> o .: "type"
            <*> o .: "time"
            <*> o .: "session_id"
            <*> o .: "head_sha"
            <*> o .: "hook_digest"
            <*> (jsonText <$> o .: "data")

malformed :: Either Decoded a -> Bool
malformed = \case
    Left (Unknown _) -> True
    Left (Retired _) -> False
    Left (Known _) -> False
    Right _ -> False

-- | A row as any writer could leave it: a real one, any column changed.
genAnyRow :: Gen EventRow
genAnyRow = do
    row <- eventRow <$> genEnvelope
    kind <- Gen.element [row.eventType, "no_such_event", "legacy.note", "refusal"]
    version <- Gen.element [row.schemaVersion, 0, 2, maxBound]
    payload <- Gen.element [row.payload, "{}", "not json", "{\"message\":1}"]
    n <- Gen.element [row.seq, -1, 0]
    time <- Gen.element [row.time, "yesterday"]
    digest <- Gen.element [row.hookDigest, Just "XYZ", Just (Text.replicate 16 "0")]
    pure
        row
            { Row.eventType = kind
            , Row.schemaVersion = version
            , Row.payload = payload
            , Row.seq = n
            , Row.time = time
            , Row.hookDigest = digest
            }
