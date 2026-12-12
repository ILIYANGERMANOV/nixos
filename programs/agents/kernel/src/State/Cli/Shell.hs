{- | The effect shell of @state@: read the worktree, git and GitHub, decide
in pure code, then append to the log and print. Every decision is the
kernel's; this module moves data between them and the effects, whose IO
interpreters 'runShellIO' runs.
-}
module State.Cli.Shell (
    Shell,
    main,
    hook,
    runArgvIO,
    storeDurability,
    recordedEvent,
    AtGather (..),
    gatherAt,
    gatherSources,
    childJudgement,
) where

import Control.Applicative (liftA3, (<|>))
import Control.Exception (Exception, IOException)
import Control.Monad ((<=<))
import Control.Monad qualified as Monad
import Data.Aeson qualified as Aeson
import Data.Bifunctor (bimap)
import Data.Bifunctor qualified as Bifunctor
import Data.ByteString (ByteString)
import Data.ByteString qualified as BS
import Data.ByteString.Lazy qualified as LBS
import Data.Containers.ListUtils (nubOrd)
import Data.Either (fromRight, partitionEithers)
import Data.Foldable (for_, toList, traverse_)
import Data.Functor (($>), (<&>))
import Data.List (find, genericLength)
import Data.List.NonEmpty (NonEmpty (..), nonEmpty)
import Data.List.NonEmpty qualified as NonEmpty
import Data.Map.Strict (Map)
import Data.Map.Strict qualified as Map
import Data.Maybe (catMaybes, fromMaybe, isJust, listToMaybe, maybeToList)
import Data.Set (Set)
import Data.Set qualified as Set
import Data.Text (Text)
import Data.Text qualified as Text
import Data.Text.Encoding (
    decodeUtf8,
    decodeUtf8',
    decodeUtf8Lenient,
    encodeUtf8,
 )
import Data.Text.IO qualified as TextIO
import Data.Time (UTCTime)
import Effectful (Eff, IOE, runEff, (:>))
import Effectful.Error.Static (Error, catchError, runErrorNoCallStack)
import Effectful.Exception (Handler (..), catches, throwIO, try, tryJust)
import Effects.Clock (Clock, runClockIO)
import Effects.Clock qualified as Clock
import Effects.Console (Console, runConsoleIO)
import Effects.Console qualified as Console
import Effects.Ctx (Ctx, runCtxIO)
import Effects.Ctx qualified as Ctx
import Effects.Environment (Environment, lookupEnv, runEnvironmentIO)
import Effects.FileSystem (RoFileSystem, WrFileSystem, runFileSystemIO)
import Effects.FileSystem qualified as FileSystem
import Effects.Gh (Gh, runGhIO)
import Effects.Gh qualified as Gh
import Effects.Git (Git, runGitIO)
import Effects.Git qualified as Git
import Effects.Log (Appending (..), Log, eventsOnly, runLogIO, shipped)
import Effects.Log qualified as Log
import Effects.Random (Random, randomBytes, runRandomIO)
import Effects.Store.Connection (
    Durability (..),
    Foreign (..),
    OpenRefusal (..),
 )
import Effects.Store.Migration (applicationId)
import GHC.IO.Encoding (setFileSystemEncoding, setLocaleEncoding)
import Numeric (showHex)
import Numeric.Natural (Natural)
import Options.Applicative qualified as Optparse
import State.Artifact (
    AbsPath,
    Artifact (..),
    Blob (..),
    Contents (..),
    FileArtifact (..),
    FileKind (Transcript),
    FileRef (..),
    Sha256,
    Size (..),
    Snapshot (..),
    absPath,
    absPathText,
    blobsByKey,
    blobsOf,
    digestText,
    fileKindText,
    keepsContent,
    newest,
    originRepo,
    register,
    resnapshot,
    snapshotted,
    uriText,
    urlKindText,
 )
import State.Category.Flow (ScopePath)
import State.Category.Fuel (Area, Fuel, unrecorded)
import State.Category.Graph (Node (..), OpenGraph (..), Place (..), atStepOf)
import State.Category.Step (StateName, stateNameText, stepName)
import State.Cli.Command (
    Block (..),
    BriefPart (..),
    Command (..),
    CommandRefusal (..),
    Exit (..),
    Failure (..),
    InitArgs (..),
    Location (..),
    NextFormat (..),
    Origin (..),
    Raise (..),
    Retrying (..),
    Review (..),
    RunCommand (..),
    Until (..),
    Usage (..),
    WakeStep (..),
    Worked (..),
    answeredQid,
    anyEvent,
    argvText,
    explain,
    explainRefusal,
    failureText,
    hatchOf,
    help,
    initFix,
    initLineOf,
    noReviewedHead,
    notOpenYet,
    notStarted,
    noteLines,
    openQid,
    optparseText,
    outsideRunTree,
    parseCommand,
    parseHook,
    pathWord,
    refusalCode,
    refusedNote,
    reopenInit,
    reopenedAlready,
    rerunWith,
    resumeInit,
    retryOf,
    reviewInitFix,
    roleFamilies,
    sqlRefused,
    unknownEvent,
    untargetedReview,
 )
import State.Cli.Packet qualified as Packet
import State.Cli.Render qualified as Render
import State.Cli.Render.Mermaid (mermaid)
import State.Cli.Resume (Missing (..), missingFix, missingOf)
import State.Cli.Resume qualified as Resume
import State.Cli.Route (
    Lead (..),
    StateCall (..),
    Target (..),
    cdThen,
    leadOf,
    route,
    stateCalls,
 )
import State.Cli.Route qualified as Route
import State.Cli.View (
    BriefRefusal (..),
    Holding (..),
    WorkerBegin (..),
    beginText,
    briefCommand,
    briefPart,
    epicRow,
    jobsAt,
    pendingLines,
    rejoinBrief,
    showRun,
    taskBrief,
    workerBegin,
 )
import State.Cli.View qualified as View
import State.FlowName (defaultLed, fixedFuel, ledOf)
import State.LineCounts (LineCounts (..), changed)
import State.Protocol.Advice (
    Action (AwaitAnswer, AwaitOn, Triage),
    Advice (..),
    Awaited (CiOn),
    Facts (..),
    PrRef (BranchPr),
    PullRequest (..),
    SpawnerTool (..),
    advise,
    deliver,
    deliverMore,
    deliverPrompt,
    due,
    explained,
    handsBack,
    handsBackOn,
    nothingRead,
    ownAsk,
    prRef,
    pullRequestOf,
    skippable,
 )
import State.Protocol.Advice qualified as Advice
import State.Protocol.Attempt qualified as Attempt
import State.Protocol.Binding (
    AgentId (..),
    Key (..),
    Lookup (..),
    Slot,
    SpanLink (..),
    bindingFile,
    bindingIn,
    goalFile,
    leadFile,
    ledFile,
    modelFile,
    modelIn,
    renderBinding,
    renderModel,
    renderSpanLink,
    resolve,
    sessionDir,
    slotOf,
    slottedAgents,
    spanFile,
    spanLinkIn,
    stashFile,
    stateHome,
    stopFile,
    storeRoot,
 )
import State.Protocol.Handback (
    Handback (..),
    Refusal (..),
    Typed (..),
    areaNames,
    handbackEnding,
    handbackWord,
    parseHandback,
    refusalText,
    typeDirectHandback,
    typeHandback,
 )
import State.Protocol.Handback qualified as Handback
import State.Protocol.Hook (
    Bind (..),
    Call (..),
    Called (..),
    Delivery (..),
    End (..),
    Gate (..),
    HookName (..),
    Job (..),
    LeadSkill (..),
    Reply (..),
    Spawn (..),
    StartSource (..),
    ToolCallId,
    Want (..),
    aboutKnown,
    aboutRun,
    callOf,
    delivery,
    drainOf,
    encodeReply,
    flowSkill,
    followedAt,
    handbackRefusedSource,
    hookName,
    hookSources,
    initSession,
    keyOf,
    latestClaim,
    leadSkill,
    leadSkillName,
    loggedAlready,
    observedSource,
    offAdvice,
    parseHookEvent,
    replyOf,
    restartOf,
    selfResumeSource,
    sessionOf,
    silent,
    sliceSentSource,
    sliceStoppedSource,
    spanEndedSource,
    spanOfCall,
    spanReplacedSource,
    spanStartOf,
    spanStartedSource,
    spawnedAt,
    toldOf,
    wants,
 )
import State.Protocol.Hook qualified as Hook
import State.Protocol.Ready qualified as Ready
import State.Protocol.Record (
    Option (..),
    Recording (..),
    commented,
    concernRaiseCommand,
    failedHandback,
    failedPipe,
    recordGone,
    reviewPlanDone,
 )
import State.Protocol.Relay (ContextLimits)
import State.Protocol.Relay qualified as Relay
import State.Requirement (Requirements)
import State.Requirement qualified as Requirement
import State.Review.Cause qualified as Cause
import State.Review.Finding (ConcernId, concernIdText)
import State.Review.Finding qualified as Finding
import State.Review.Gather qualified as Gather
import State.Review.Handback (exampleBlock, findingBlocks, renderBlock)
import State.Review.Log qualified as ReviewLog
import State.Review.Report qualified as Review
import State.Review.Seed (Tiered (..), lockedNames, lockedReviewers)
import State.Review.Slot (slotText)
import State.Review.Slot qualified as Review
import State.Role (RoleDef (..), graphOf)
import State.Role qualified as Role
import State.Run.Ask (
    Above (ParentRun),
    ChildTask (..),
    Link (..),
    OneLine,
    Parent (..),
    Principal (..),
    Proposal (..),
    QId (..),
    Question (..),
    kindName,
    oneLineText,
    qidText,
 )
import State.Run.Ask qualified as Ask
import State.Run.Codec (
    eventType,
    stopText,
    taskIdText,
 )
import State.Run.Codec qualified as Codec
import State.Run.Event (
    AgentRole (..),
    Asker (..),
    Asking (..),
    Base (OnEpic),
    Checkout (..),
    Child (..),
    DraftPr (..),
    Envelope (..),
    EpicMove (..),
    EpicName,
    Event (..),
    FlowName (..),
    Handover,
    Instruction (..),
    InstructionKind (GoalInstruction),
    Label (..),
    Model,
    NonBlank,
    Picks (..),
    Problem (Row, Unmet),
    RefusalCode (..),
    Repo,
    ReviewerMove (..),
    RunFlow (..),
    RunId,
    RunLabel,
    Session (..),
    SessionId (..),
    Sha,
    SliceId,
    SliceMove (..),
    Source (..),
    SpanEnding (NoHandback, WithHandback),
    SpanId (..),
    Start (..),
    Task (..),
    TaskId,
    Verbatim,
    artifactsOf,
    epochDeadline,
    parseRunId,
    parseSessionId,
    parseVerbatim,
    placeOf,
    roleText,
    runFlowName,
    runIdText,
    spansOf,
    verbatimText,
 )
import State.Run.Event qualified as Event
import State.Run.Fold (
    Append (..),
    Pending (asking, waits),
    RequirementsAt (..),
    RunState (..),
    Waits (..),
    askedAt,
    goalOf,
    replay,
 )
import State.Run.Fold qualified as Fold
import State.Run.Gap (Evidence (..))
import State.Run.Gap qualified as Gap
import State.Run.Id (
    EventRef (..),
    digestOf,
    eventRefText,
    numberedText,
    shardIdText,
 )
import State.Run.Job (Found (..))
import State.Run.Job qualified as Job
import State.Run.Lifecycle (statusName)
import State.Run.Observation qualified as Observation
import State.Run.Place (
    Relocation (Moves, Stays),
    relocate,
 )
import State.Run.Place qualified as Place
import State.Run.SelfResume (
    RelayRefusal (..),
    SelfResume (..),
    SpawnRefusal,
    Successor,
 )
import State.Run.Stall (
    Activity (..),
    OpenSpan (..),
    lastActivity,
    stallAfter,
    stalls,
 )
import State.Run.Strictness (Hatch, Strictness (..), spawning, strictness)
import State.Run.Tier (Tier (..), tierChoice)
import State.Run.Wake qualified as Wake
import State.Run.Work qualified as Work
import State.Run.Work.Reviewer qualified as Reviewer
import State.Run.Work.Slice qualified as Slice
import State.Run.Work.Task qualified as Task
import State.Show (jsonText, tshow)
import State.Step.Artifact (
    PlanCall (ChildConfirms, ParentDecided),
    PrAddress (..),
    ReviewTarget (..),
    Shape (..),
    epicNameText,
    prAddress,
    shellPathText,
    shellWord,
    urlText,
 )
import State.Step.Artifact qualified as Artifact
import State.Step.Catalog (outcome)
import State.Step.Fan (fanNamed)
import State.Step.Fuel (Outcome (LevelSet))
import State.Step.ReviewRun qualified as ReviewRun
import State.Table (Steps, familyOf, parseRoles, parseSteps)
import System.Exit (ExitCode (..), exitWith)
import System.FilePath (equalFilePath, takeDirectory, (</>))
import System.IO (hSetEncoding, mkTextEncoding, stderr, stdout)
import System.IO qualified as IO
import System.IO.Error (isDoesNotExistError)
import System.Posix.Env.ByteString qualified as Posix

{- | Every effect the shell runs on. A run store it cannot open is an
'OpenRefusal' it tells as a failure.
-}
type Shell es =
    ( Clock :> es
    , Console :> es
    , Ctx :> es
    , Environment :> es
    , Error OpenRefusal :> es
    , Gh :> es
    , Git :> es
    , Log :> es
    , Random :> es
    , RoFileSystem :> es
    , WrFileSystem :> es
    )

{- | One process of @state@ or @state-hook@, its program run on its argv:
UTF-8 whatever the locale, and argv decoded before any read or write.
Pipes to git and gh and file Text IO take the locale encoding, paths and
a child's arguments the file system's; stdin is read as bytes.
-}
runArgvIO :: (forall es. (Shell es) => [Text] -> Eff es ExitCode) -> IO ()
runArgvIO program = do
    setLocaleEncoding IO.utf8
    -- ROUNDTRIP keeps a path's bytes that are not UTF-8, as GHC's default one does (PEP 383).
    setFileSystemEncoding =<< mkTextEncoding "UTF-8//ROUNDTRIP"
    -- The standard handles took the locale's encoding when they opened.
    traverse_ (`hSetEncoding` IO.utf8) [stdout, stderr]
    argv <- argvText <$> Posix.getArgs
    exitWith =<< case argv of
        Left failure -> TextIO.hPutStr stderr (failureText "argv" failure) $> exitOf failure.exit
        Right decoded ->
            let (durability, rest) = storeDurability decoded
             in runShellIO durability (program rest)

-- | A shell program against the real world: the process, its files, git, ctx and GitHub.
runShellIO ::
    Durability ->
    Eff
        '[ Random
         , Log
         , Error OpenRefusal
         , Git
         , Gh
         , Ctx
         , WrFileSystem
         , RoFileSystem
         , Environment
         , Console
         , Clock
         , IOE
         ]
        a ->
    IO a
runShellIO durability =
    either told pure
        <=< runEff
            . runClockIO
            . runConsoleIO
            . runEnvironmentIO
            . runFileSystemIO
            . runCtxIO
            . runGhIO
            . runGitIO
            . runErrorNoCallStack
            . runLogIO shipped durability
            . runRandomIO
  where
    -- 'main' and 'hook' tell each refusal themselves: one past them is a bug.
    told refusal = ioError (userError ("an untold store refusal: " <> show refusal))

{- | The run store's durability and the rest of argv: 'Unsynced' when argv
opens with the hidden @--store-durability unsynced@, which only the test
suite passes, for its throwaway stores; 'Full' otherwise.
-}
storeDurability :: [Text] -> (Durability, [Text])
storeDurability = \case
    "--store-durability" : "unsynced" : argv -> (Unsynced, argv)
    argv -> (Full, argv)

{- | What a command ends with: text for stdout, or a wake check's own
outcomes ("State.Run.Wake"), which are no failures.
-}
data Told
    = Said Text
    | -- | Wake the lead, exit 2: what to tell it, on stderr, as its hook hands it back.
      Woken Text
    | {- | No live run to arm a sleeper for or to check, no child ended since
      the arm, or a wake that failed, exit 1: why, on stderr.
      -}
      Unwatched Text
    | {- | A review run's report, on stdout, while the run has not finished,
      exit 3: why, on stderr. A gate tells it from an error, exit 1.
      -}
      Unfinished Text Text

-- | A command's text, said.
saying :: (Functor f) => f (Either Failure Text) -> f (Either Failure Told)
saying = fmap (fmap Said)

-- | Run one command from argv; a failure goes to stderr with its exit code.
main :: (Shell es) => [Text] -> Eff es ExitCode
main argv =
    loadSteps >>= \case
        Left failure -> failed "steps" failure
        Right steps -> case parseCommand steps argv of
            Left said -> usageOut "state" said
            Right (sub, parsed) ->
                either
                    (pure . Left)
                    (noRunAware argv . outageAware . refusalAware . execute steps)
                    parsed
                    >>= \case
                        Right (Said out) -> Console.out out $> ExitSuccess
                        Right (Woken reminder) -> Console.err reminder $> ExitFailure 2
                        Right (Unwatched why) -> Console.err why $> ExitFailure 1
                        Right (Unfinished out why) -> Console.out out *> Console.err why $> ExitFailure 3
                        Left failure -> failed sub failure
  where
    failed sub failure = Console.err (failureText sub failure) $> exitOf failure.exit

-- | A failure's exit code.
exitOf :: Exit -> ExitCode
exitOf = \case
    BadInput -> ExitFailure 2
    Outage -> ExitFailure 1
    NotStored -> ExitFailure 3
    NotAnArtifact -> ExitFailure 4

-- | Help asked for goes to stdout, exit 0; a usage error to stderr, exit 2.
usageOut :: (Console :> es) => String -> Usage -> Eff es ExitCode
usageOut program (Usage failure) = case Optparse.renderFailure failure program of
    (text, ExitSuccess) -> Console.out (optparseText text) $> ExitSuccess
    (text, ExitFailure _) -> Console.err (optparseText text) $> ExitFailure 2

{- | @state-hook <name>@: one hook event on stdin, its reply on stdout. Bad
usage or stdin exits 2; past that it never fails the agent: a worktree with no
run it reads is silence, a refusal or an error is context (fail open and tell).
-}
hook :: (Shell es) => [Text] -> Eff es ExitCode
hook argv = case parseHook argv of
    Left said -> usageOut "state-hook" said
    Right name -> do
        input <- Console.readStdin
        case parseHookEvent (LBS.fromStrict input) of
            Left why -> usage ("state-hook " <> hookName name <> ": " <> why)
            Right event ->
                loadSteps >>= \case
                    Left failure ->
                        Console.err (failureText ("hook " <> hookName name) failure) $> ExitFailure 1
                    Right steps -> case wants steps name event of
                        Left why -> usage why
                        Right Nothing -> pure ExitSuccess
                        Right (Just job) -> do
                            said <-
                                try
                                    ( refusalAware (Right <$> jobReply steps name input (callOf event) job)
                                        <&> either (toldOf job . failureText ("hook " <> hookName name)) id
                                    )
                            -- aeson encodes UTF-8, so the reply decodes whole.
                            traverse_ (Console.out . decodeUtf8 . LBS.toStrict) . encodeReply $ case said of
                                Right reply -> reply
                                Left e -> toldOf job (hookError name e)
                            pure ExitSuccess
  where
    usage line = Console.err (line <> "\n") $> ExitFailure 2

{- | Why the caller's calls are denied, its bound run taken over by another
session ('Route.takenOver'). A caller with no session, or a log that does
not read, is not told so: the route goes on as before.
-}
takenOverOf ::
    (Log :> es) => Call -> RunId -> [StateCall] -> Eff es (Maybe Text)
takenOverOf call run calls = case call.session of
    Nothing -> pure Nothing
    Just session ->
        Log.readUntil run Nothing <&> \case
            Right logged ->
                Route.takenOver run session (latestClaim logged.events) calls
            Left _ -> Nothing

{- | A hook's reply to its job: how work begins needs no run, a lead skill
marking its agent a lead; a route denies a @state@ call at another run than
the caller's, a @state init@ with a command after it and an unbound lead's write; the rest is what the caller's run says. A disk or git error is context naming the run once one is
known: the bound one, then the one found. One before either, such as reading
the caller's binding, names none, as no run is known yet.
-}
jobReply ::
    (Shell es) => Steps -> HookName -> BS.ByteString -> Call -> Job -> Eff es Reply
jobReply steps name input call job = case job of
    Begins begin -> do
        (marked, run) <- case begin of
            Hook.TypedSkill skill typed ->
                (,Nothing) <$> ((<>) <$> markLead call skill <*> stashGoal call typed)
            Hook.CalledSkill skill -> (,Nothing) <$> markLead call skill
            Hook.SpawnedLead -> pure ("", Nothing)
            Hook.SpawnedWorker role -> ("",) <$> workerStarted steps call role
        pure (replyOf job (beginText steps run begin <> marked))
    -- A subagent's parentless init is told first: its fix is a new init line.
    Routes (RunsShell command)
        | Just why <-
            (call.agent *> Route.parentlessInit steps command)
                <|> Route.initNotLast command ->
            pure (Deny why)
    Routes gate ->
        callerBinding call >>= \(slot, bound) -> case bound of
            Just run -> case gate of
                RunsShell command -> case stateCalls steps call.cwd command of
                    [] -> pure Quiet
                    calls ->
                        standingRun run >>= \case
                            Just at ->
                                takenOverOf call run calls >>= \case
                                    Just why -> pure (Deny why)
                                    Nothing ->
                                        maybe Quiet Deny . route run at
                                            <$> traverse (\c -> (c,) <$> targetAt c.dir) calls
                            -- A removed worktree's run is done: no call strays from it.
                            Nothing -> pure Quiet
                Edits _ -> pure Quiet
                Writes _ -> pure Quiet
                Spawns spawned toolCall ->
                    maybe Quiet Deny <$> spawnHeld call.session run spawned toolCall
            Nothing -> maybe Quiet Deny <$> unboundGate call slot gate
    Asks want ->
        callerBinding call >>= \(slot, bound) -> do
            said <- telling name bound (wantAnswer steps name input call want slot bound)
            -- Asked after the spawn's own write: what it logged decides the deny.
            unadmitted <- case spawnCallOf want of
                Just toolCall ->
                    boundOrHere call bound >>= maybe (pure Nothing) (`spawnUnadmitted` toolCall)
                Nothing -> pure Nothing
            pure (maybe (replyOf job said) Deny unadmitted)
    Binds bind ->
        callerBinding call >>= \(slot, bound) ->
            replyOf job
                <$> telling name bound (bindAnswer steps name call bind slot bound)
    Ends end -> replyOf job <$> agentsEnded steps input call end

{- | Why the gate denies a call of a caller bound to no run ('Route.gate'):
none for an agent that leads nothing.
-}
unboundGate :: (Shell es) => Call -> Maybe Slot -> Gate -> Eff es (Maybe Text)
unboundGate call slot gate = do
    began <- skillBegun slot
    let lead = leadOf call.caller began
    resumable <- case lead of
        SkillLead _ -> liveHere call.cwd
        RoleLead -> pure Nothing
        RootLead _ -> pure Nothing
        NotLead -> pure Nothing
    pure (Route.gate lead resumable gate)

-- | The lead skill the slot's agent began, if any ('markLead').
skillBegun :: (RoFileSystem :> es) => Maybe Slot -> Eff es (Maybe LeadSkill)
skillBegun =
    maybe
        (pure Nothing)
        (fmap (leadSkill . Text.strip =<<) . FileSystem.readText . leadFile)

{- | The context limits @AGENT_CONTEXT_LIMITS@ names (@hooks/context.json@):
none when it names no file, so the hook records nothing. A file that does not
read is told.
-}
contextLimits ::
    (Environment :> es, RoFileSystem :> es) =>
    Eff es (Either Text (Maybe ContextLimits))
contextLimits =
    lookupEnv "AGENT_CONTEXT_LIMITS" >>= \case
        Nothing -> pure (Right Nothing)
        Just path ->
            FileSystem.readText path <&> \case
                Nothing -> Left (unread path "no such file")
                Just text ->
                    bimap
                        (unread path . Text.pack)
                        Just
                        (Aeson.eitherDecodeStrict (encodeUtf8 text))
  where
    unread path why =
        "state hook context: AGENT_CONTEXT_LIMITS "
            <> Text.pack path
            <> ": "
            <> why
            <> "\n"

{- | Why the run holds its lead's spawn of this role ("State.Protocol.Relay"),
naming the run: none for a run whose log does not read.
-}
spawnHeld ::
    (Shell es) =>
    Maybe SessionId ->
    RunId ->
    Maybe AgentRole ->
    Maybe ToolCallId ->
    Eff es (Maybe Text)
spawnHeld session run spawned toolCall = do
    launcher <- relayLauncher
    onLog (\_ loaded -> ([], Right (heldText launcher loaded))) run
        <&> either (const Nothing) (fmap (aboutRun run))
  where
    heldText launcher loaded =
        Relay.spawnHeldText
            (strictness loaded.state.start)
            (Relay.modeOf session (keptLines loaded))
            (relayEnding launcher loaded.state (keptEvents loaded))
            <$> spawnRefusalIn session loaded spawned toolCall

{- | Why the spawn hook denies this call of the lead's: the ready list's
refusal its own write logged for it ('runAnswer'), naming the run. A relay's
refusal is the route hook's to tell ('spawnHeld'); a log that does not read
denies nothing.
-}
spawnUnadmitted :: (Log :> es) => RunId -> ToolCallId -> Eff es (Maybe Text)
spawnUnadmitted run toolCall =
    Log.readUntil run Nothing <&> \case
        Right logged ->
            aboutRun run
                <$> listToMaybe
                    [ told
                    | envelope <- toList logged.events
                    , SelfResumed step@(SpawnRefused _ why) <- [envelope.event]
                    , envelope.source == selfResumeSource run (Just toolCall) step
                    , Just told <- [Relay.unadmittedText why]
                    ]
        Left _ -> Nothing

-- | The call of a lead's spawn, when it names one: the spawn hook may deny it.
spawnCallOf :: Want -> Maybe ToolCallId
spawnCallOf = \case
    SpawnRole _ spawn _ -> (.toolCall) <$> spawn
    ResumeRun _ -> Nothing
    StartsSpan _ -> Nothing
    Hook.HandedBack {} -> Nothing
    SpanHandback {} -> Nothing
    ContextGrew {} -> Nothing

{- | The deadline @REVIEW_DEADLINE@ gives the run: none when unset. A
value that is no deadline is refused, never read as none: a run would
then outlive its job.
-}
runDeadline :: (Environment :> es) => Eff es (Either Failure (Maybe UTCTime))
runDeadline =
    lookupEnv "REVIEW_DEADLINE" <&> \case
        Nothing -> Right Nothing
        Just raw -> case epochDeadline (Text.pack raw) of
            Just deadline -> Right (Just deadline)
            Nothing ->
                Left
                    ( Failure
                        BadInput
                        ("REVIEW_DEADLINE " <> Text.pack raw)
                        "it is no whole number of seconds since the Unix epoch"
                        ( pure
                            "unset REVIEW_DEADLINE  # a run with no deadline; else export it as epoch seconds"
                        )
                    )

{- | 'Spawner' when the harness names its spawner tool in @STATE_SPAWNER@:
the tool's name, which only the harness knows, is read where it is
printed.
-}
spawnerOffered :: (Environment :> es) => Eff es (Set Ask.Op)
spawnerOffered = maybe Set.empty (const (Set.singleton Ask.Spawner)) <$> spawnerTool

-- | The spawner tool @STATE_SPAWNER@ names: none when unset or empty.
spawnerTool :: (Environment :> es) => Eff es (Maybe SpawnerTool)
spawnerTool =
    lookupEnv "STATE_SPAWNER" <&> \case
        Just name@(_ : _) -> Just (SpawnerTool (Text.pack name))
        _ -> Nothing

-- | The launcher @AGENT_RELAY@ names, which starts a successor session: none when unset or empty.
relayLauncher :: (Shell es) => Eff es (Maybe Text)
relayLauncher =
    fmap Text.pack . Monad.mfilter (not . null) <$> lookupEnv "AGENT_RELAY"

{- | Why the run refuses this session's spawn of this role, by this call:
none once the run is over. The spawn and route hooks both ask, in either
order, so the call's own span, which the spawn hook logs, is left out.
-}
spawnRefusalIn ::
    Maybe SessionId ->
    Loaded ->
    Maybe AgentRole ->
    Maybe ToolCallId ->
    Maybe SpawnRefusal
spawnRefusalIn session run spawned toolCall
    | Fold.over run.state = Nothing
    | otherwise =
        Relay.spawnRefusal
            (Relay.modeOf session logged)
            (Relay.owing session (filter (not . ownSpan) logged))
            (Relay.childLeadsAtWork run.state)
            spawned
  where
    logged = keptLines run
    ownSpan envelope =
        Just envelope.source == (spanStartedSource run.state.run <$> toolCall)

-- | Marks the caller a lead of the skill it began; a disk error is told, the skill begins regardless.
markLead :: (Shell es) => Call -> LeadSkill -> Eff es Text
markLead call skill =
    slotFor call.session (keyOf call.agent) >>= \case
        Just slot ->
            telling
                BeginHook
                Nothing
                ("" <$ writeWhole (leadFile slot) (leadSkillName skill <> "\n"))
        Nothing -> pure ""

{- | Keeps the goal typed with a lead skill in the caller's slot, for the
bind of its @state init@ to log ('sessionBound'). A take-over, or no words,
removes an older one, so a stale goal never reaches a run. A disk error is
told.
-}
stashGoal :: (Shell es) => Call -> Maybe Hook.Typed -> Eff es Text
stashGoal call typed =
    slotFor call.session (keyOf call.agent) >>= \case
        Just slot ->
            telling BeginHook Nothing . ("" <$) $ case typed of
                Just (Hook.Goal goal) -> writeWhole (goalFile slot) (verbatimText goal)
                Just Hook.Resume -> FileSystem.removeFile (goalFile slot)
                Nothing -> FileSystem.removeFile (goalFile slot)
        Nothing -> pure ""

{- | Keeps the model a session started with in the caller's slot, for the
bind of its @state init@ to log ('sessionBound'): the session starts before
its run does. A start that names none removes an older one. A disk error is
told.
-}
stashModel :: (Shell es) => HookName -> Call -> Maybe Model -> Eff es Text
stashModel name call model =
    slotFor call.session (keyOf call.agent) >>= \case
        Just slot ->
            telling name Nothing . ("" <$) $ case model of
                Just named -> writeWhole (modelFile slot) (renderModel named)
                Nothing -> FileSystem.removeFile (modelFile slot)
        Nothing -> pure ""

-- | What an act says; a disk or git error is its text too, naming the run when one is known.
telling :: HookName -> Maybe RunId -> Eff es Text -> Eff es Text
telling name run act = try act <&> either (aboutKnown run . hookError name) id

-- | A disk or git error a hook tells as context: it never fails the agent.
hookError :: HookName -> IOException -> Text
hookError name e = "state hook " <> hookName name <> ": " <> tshow e

-- | The caller's slot in the session's bindings, and the binding it holds.
callerBinding ::
    (Environment :> es, RoFileSystem :> es) =>
    Call -> Eff es (Maybe Slot, Maybe RunId)
callerBinding call = do
    slot <- slotFor call.session (keyOf call.agent)
    (slot,) <$> slotBinding slot

-- | The binding a slot holds, if any.
slotBinding :: (RoFileSystem :> es) => Maybe Slot -> Eff es (Maybe RunId)
slotBinding = maybe (pure Nothing) (readBinding . bindingFile)

{- | The top of the worktree the store places the run at ('Log.placeOf'),
while it stands: git finds none there once it is removed, its run done.
-}
standingRun ::
    (Git :> es, Log :> es, RoFileSystem :> es) => RunId -> Eff es (Maybe FilePath)
standingRun run =
    Log.placeOf run >>= \case
        Nothing -> pure Nothing
        Just top -> (top <$) <$> toplevelAt top

-- | The top of the git worktree a directory is in, as 'gitAt' reads it.
toplevelAt ::
    (Git :> es, RoFileSystem :> es) => FilePath -> Eff es (Maybe FilePath)
toplevelAt dir = gitAt dir (either (const Nothing) Just <$> Git.toplevel)

{- | What git reads in a directory; none for one in no worktree, or no
directory. Only entering the directory may fail as gone: git failing to
start throws too, a missing binary as does-not-exist, so it is caught apart
and rethrown, a fault to tell, never a removed worktree.
-}
gitAt ::
    (Git :> es, RoFileSystem :> es) =>
    FilePath -> Eff es (Maybe a) -> Eff es (Maybe a)
gitAt dir read' =
    tryJust
        (Monad.guard . isDoesNotExistError)
        (FileSystem.inDirectory dir (try read'))
        >>= \case
            Right (Right found) -> pure found
            Right (Left (e :: IOException)) -> throwIO e
            Left () -> pure Nothing

{- | The checkout a directory is in, as 'gitAt' reads it: its worktree's top
and HEAD, or none in no worktree, or one with no commit yet.
-}
checkoutAt :: (Git :> es, RoFileSystem :> es) => FilePath -> Eff es Checkout
checkoutAt dir =
    fromMaybe NoRepo
        <$> gitAt
            dir
            ( (\top head' -> InRepo <$> either (const Nothing) absPath top <*> head')
                <$> Git.toplevel
                <*> Git.headSha
            )

{- | Where a spawned agent works ('Work.workDir'), read before its span is
logged: its slice's worktree in the run replayed, else the @Worktree:@ its
prompt names, else the run's own, the directory 'atRun' runs a hook in.
-}
spawnCheckout :: (Shell es) => Steps -> RunId -> Spawn -> Eff es Checkout
spawnCheckout steps run spawn = do
    replayedState <- replayedRun run
    let sliceTree = case replayedState of
            Right state ->
                Slice.sliceWorked state.slices (familyOf steps spawn.role) spawn.brief
                    >>= Slice.worktreeOf state.slices
            Left _ -> Nothing
    checkoutAt (Work.workDir sliceTree spawn.brief ".")

{- | The commit the span's checkout is at now, read before its end is
logged: none for a span in no repository, or whose worktree is gone.
-}
spanHead :: (Shell es) => SpanLink -> Eff es (Maybe Sha)
spanHead link =
    Log.readUntil link.run Nothing >>= \case
        Left _ -> pure Nothing
        Right logged -> case (.checkout) <$> lookup link.spanId (Event.spansOf logged.events) of
            Just (InRepo worktree _) -> gitAt (absPathText worktree) Git.headSha
            Just NoRepo -> pure Nothing
            Nothing -> pure Nothing

{- | The worktree a directory is in, with the parent of the run the store
places there ('runAt'); none for a directory in no worktree.
-}
targetAt :: (Shell es) => FilePath -> Eff es (Maybe Target)
targetAt dir =
    toplevelAt dir
        >>= traverse (\top -> Target top <$> (maybe (pure Nothing) parentOf =<< runAt top))
  where
    parentOf run = (>>= parentRun . (.principal)) <$> startedAs run

-- | The run that started a run, if a run did.
parentRun :: Principal -> Maybe RunId
parentRun = \case
    ByRole parent _ _ -> Just parent.run
    ByUser _ -> Nothing
    ByCaller _ -> Nothing

-- | How the run started, by its log's first line: none for a run the store lacks, or whose first line this state cannot read or is no start.
startedAs :: (Log :> es) => RunId -> Eff es (Maybe Start)
startedAs run =
    Log.firstEvent run <&> \case
        Just (Right first) -> Fold.runStart first.event
        Just (Left _) -> Nothing
        Nothing -> Nothing

-- | What a want says at the run its caller is bound to ("State.Protocol.Binding"), or where it waits ('delivery').
wantAnswer ::
    (Shell es) =>
    Steps ->
    HookName ->
    BS.ByteString ->
    Call ->
    Want ->
    Maybe Slot ->
    Maybe RunId ->
    Eff es Text
wantAnswer steps name input call want slot bound = do
    linked <- slotSpan slot
    case delivery want (keyOf call.agent) slot bound linked of
        Stash at -> do
            -- Stashed before the binding and span are read again, as the spawner's hook links
            -- them before it reads the stash: whichever runs second sees the other's file.
            writeWhole (stashFile at) (decodeUtf8Lenient input)
            boundNow <- readBinding (bindingFile at)
            relinked <- slotSpan (Just at)
            case delivery want (keyOf call.agent) slot boundNow relinked of
                Stash _ -> pure ""
                ToRun -> replayStash steps name at
        ToRun -> wantAt steps name call want bound linked

{- | A want where it goes: a subagent's hand-back off the flow to the span it
ends, every other to the caller's run.
-}
wantAt ::
    (Shell es) =>
    Steps ->
    HookName ->
    Call ->
    Want ->
    Maybe RunId ->
    Maybe SpanLink ->
    Eff es Text
wantAt steps name call want bound linked = case want of
    SpanHandback message usage ->
        maybe (pure "") (endLinked call.session (endingOf message) usage) linked
    Hook.HandedBack {} -> atRun steps name call want bound
    ResumeRun opened ->
        (<>)
            <$> stashModel name call opened.model
            <*> atRun steps name call want bound
    -- The route hook denies an unbound lead's spawn: no agent runs, so its run records none.
    SpawnRole role spawn _ -> case bound of
        Just _ -> atRun steps name call want bound
        Nothing ->
            slotFor call.session (keyOf call.agent)
                >>= \slot ->
                    unboundGate call slot (Spawns role ((.toolCall) <$> spawn)) >>= \case
                        Just _ -> pure ""
                        Nothing -> atRun steps name call want bound
    StartsSpan _ -> atRun steps name call want bound
    ContextGrew {} -> atRun steps name call want bound

-- | How a hand-back of this text ends its agent's span: by the token its line 1 opens with, if any.
endingOf :: Text -> SpanEnding
endingOf message = handbackEnding (tokenOf message) message

-- | The token a hand-back of this text opens line 1 with, if any.
tokenOf :: Text -> Maybe Handback.Token
tokenOf message = either (const Nothing) (.token) (parseHandback message)

{- | A reviewer's hand-back the lead pipes in when the hook missed it: it
ends that reviewer's worker as the kernel settles it ('reviewerTold'), with
the events its block adds first, and keeps the text on the event. One the
hook or the lead recorded already logs nothing.
-}
reviewerHandback :: Stamp -> Loaded -> AgentRole -> Review.Slot -> Text -> Plan
reviewerHandback stamp run role reviewer message
    | Reviewer.holds (Fold.fuelOf run.state) reviewer move run.state.reviewers =
        reviewerAlready run.state.review.rejected reviewer move
    | otherwise =
        Plan
            (added <> [ReviewerMoved reviewer move])
            (\_ new -> printed (recordedLines new))
  where
    -- Piped in by hand, it names no span: its findings name none ('Log.RaisedIn').
    (added, told') = reviewerTold stamp run role reviewer Nothing message
    move = ReviewerHandedBack told' (Just message)

{- | What a reviewer's hand-back tells, and the events it adds, which the run
takes ('Attempt.settleAttempt'), raised by its worker's span when known:
its block's as far as it reads, the told keeping what did not read as its
concern; none when the run refuses its
events, so rejected. Its @Gap:@ lines log however it settles,
met at the step the run is at. A slot the plan lacks is told by its token,
as any hand-back is: the work graph refuses or ignores its end.
-}
reviewerTold ::
    Stamp ->
    Loaded ->
    AgentRole ->
    Review.Slot ->
    Maybe SpanId ->
    Text ->
    ([Event], Event.Told)
reviewerTold stamp run role reviewer by message =
    case Attempt.attemptCtx run.state.review run.state.reviewers reviewer by of
        Nothing -> ([], Event.Told (handbackWord (tokenOf message)))
        Just ctx -> case Attempt.settleAttempt ctx here role refusal message of
            (gaps, Attempt.Accepted added word concern) ->
                (added <> gaps, maybe (Event.Told word) (Event.Concerned word) concern)
            (gaps, Attempt.Refused why) -> (gaps, Event.Rejected why)
  where
    here = Handback.stepArea (askedAt run.state)
    refusal added = case commit stamp run (map (Cli,) added) of
        Right _ -> Nothing
        Left refused' ->
            let failure = explainIn run.g run.state refused'
             in Just (failure.what <> " - " <> failure.why)

-- | The span ended with a hand-back in this log.
endedWithHandback :: [Envelope] -> SpanId -> Bool
endedWithHandback logged span' =
    or
        [ended == span' | SpanEnded ended (WithHandback _ _) _ _ <- map (.event) logged]

{- | Ends the span so, logged once ('spanEndedSource') and only while it is
open ('Fold.endSpan'): what was recorded, or why not.
-}
endLinked ::
    (Shell es) =>
    Maybe SessionId -> SpanEnding -> Event.Response -> SpanLink -> Eff es Text
endLinked = endLinkedWith (\_ _ -> [])

{- | 'endLinked', with what else its end records in the same write, given
the run as the span ends: nothing for a span that ended already.
-}
endLinkedWith ::
    (Shell es) =>
    (RunState -> SpanLink -> [(Source, Event)]) ->
    Maybe SessionId ->
    SpanEnding ->
    Event.Response ->
    SpanLink ->
    Eff es Text
endLinkedWith also session spanEnding usage link = do
    head' <- spanHead link
    either (aboutRun link.run . failureText "span") (.text)
        <$> onLog (end head') link.run
  where
    end head' stamp run =
        let more = case spanEnd run.state link.spanId spanEnding usage head' of
                Just ended -> ended : also run.state link
                Nothing -> []
         in record
                (Stamp stamp.ts stamp.head session)
                run
                (map fst more)
                ( Right
                    ( Plan
                        (map snd more)
                        (\_ written -> printed (aboutRun link.run (recordedLines written)))
                    )
                )

{- | The span's end so, with its id, when 'Fold.endSpan' takes it: logged
once ('spanEndedSource'), and once more for a real hand-back replacing the
hand-back-less end it had ('spanReplacedSource').
-}
spanEnd ::
    RunState ->
    SpanId ->
    SpanEnding ->
    Event.Response ->
    Maybe Sha ->
    Maybe (Source, Event)
spanEnd state span' spanEnding usage head' =
    (endSource,) <$> Fold.endSpan state span' spanEnding usage head'
  where
    endSource
        | Fold.spanOpen state span' = spanEndedSource state.run span'
        | otherwise = spanReplacedSource state.run span'

{- | A slice's worker stopped with its span, as @state slice stopped@
records it: none when the span works no slice of the plan, so a brief
naming another never keeps its span open, or a stop the lead recorded
holds already ('Slice.holds'). A run that is over moves no slice: only its
span ends.
-}
sliceHalted :: RunState -> SpanLink -> [(Source, Event)]
sliceHalted state link =
    [ (sliceStoppedSource link.run link.spanId, SliceMoved slice WorkerStopped)
    | not (Fold.over state)
    , Just slice <- [Fold.spanSlice state link.spanId]
    , not (Slice.holds (Fold.fuelOf state) slice WorkerStopped state.slices)
    , Right _ <- [Work.known Slice.kind slice state.slices]
    ]

-- | The span a slot's agent is linked to, if any.
slotSpan :: (RoFileSystem :> es) => Maybe Slot -> Eff es (Maybe SpanLink)
slotSpan = maybe (pure Nothing) (fmap (>>= spanLinkIn) . FileSystem.readText . spanFile)

-- | The span of the caller, if it is a subagent linked to one.
callerSpan ::
    (Environment :> es, RoFileSystem :> es) => Call -> Eff es (Maybe SpanLink)
callerSpan call = slotSpan =<< slotFor call.session (keyOf call.agent)

-- | A bind: the caller to the run its init printed, or a worker it spawned to the caller's run.
bindAnswer ::
    (Shell es) =>
    Steps -> HookName -> Call -> Bind -> Maybe Slot -> Maybe RunId -> Eff es Text
bindAnswer steps name call bind slot bound = case bind of
    BindSelf run -> telling name (Just run) $ do
        traverse_ (bindSelf run) slot
        typed <-
            maybe
                (pure Nothing)
                (fmap (>>= parseVerbatim) . FileSystem.readText . goalFile)
                slot
        briefed <- maybe (spawnBrief slot) (pure . Right . Just) typed
        model <-
            maybe
                (pure Nothing)
                (fmap (>>= modelIn) . FileSystem.readText . modelFile)
                slot
        let (told, goal) = either (\failure -> (failureText "bind" failure, Nothing)) ("",) briefed
        sessionBound steps call model goal run >>= \case
            Right () -> told <$ traverse_ (FileSystem.removeFile . goalFile) slot
            Left failure -> pure (told <> failureText "bind" failure)
    BindSpawned child toolCall worker -> do
        spawner <- boundOrHere call bound
        -- A removed worktree's run is done: it takes no worker.
        placed <- maybe (pure Nothing) (\run -> (run <$) <$> standingRun run) spawner
        childSlot <- slotFor call.session (AgentKey child)
        case (placed, childSlot) of
            (Just run, Just at) -> telling name (Just run) $ do
                -- Linked, then bound, before a stashed hand-back or stop replays, so it ends the span.
                linked <- maybe (pure "") (linkSpan run at) toolCall
                traverse_ (\_ -> writeBinding (bindingFile at) run) worker
                stashed <- replayStash steps name at
                pure
                    ( aboutRun
                        run
                        ( foldMap
                            ( \role ->
                                "state: "
                                    <> roleText role
                                    <> " "
                                    <> child.agentIdText
                                    <> " works in this run\n"
                            )
                            worker
                        )
                        <> linked
                        <> stashed
                    )
            (Nothing, _) -> pure ""
            (_, Nothing) -> pure ""

{- | The subagent's span, the one this call started in the run, linked in its
slot; nothing when the call started none. Its failure to read is told.
-}
linkSpan :: (Shell es) => RunId -> Slot -> ToolCallId -> Eff es Text
linkSpan run at toolCall =
    onLog (\_ loaded -> ([], Right (spanOfCall run toolCall loaded.logged))) run >>= \case
        Right (Just started) -> "" <$ linkTo (SpanLink run started) at
        Right Nothing -> pure ""
        Left failure -> pure (aboutRun run (failureText "bind" failure))

{- | The brief a spawned lead was spawned with, when its slot links it to its
span ('linkSpan'): its run's goal, as no typed goal reaches a subagent. None
for an unlinked agent: a foreground spawn links its agent only once it ended.
-}
spawnBrief ::
    (Shell es) => Maybe Slot -> Eff es (Either Failure (Maybe Verbatim))
spawnBrief slot =
    slotSpan slot >>= \case
        Nothing -> pure (Right Nothing)
        Just link ->
            onLog (\_ loaded -> ([], Right (briefOf link.spanId loaded.logged))) link.run
  where
    briefOf spanId logged =
        listToMaybe
            [ given
            | (started, spawn) <- spansOf logged
            , started == spanId
            , Just given <- [parseVerbatim spawn.brief]
            ]

{- | The caller's session started on the run its @state init@ bound it to,
logged once, by the session's own facts and the model its start asked for
('stashModel', 'initSession'). A new session lost
every agent the run had at work, as a fresh start does ('restartOf'): a resume
from a session whose start hook read another worktree's run still sends them
again. The goal the caller typed with its lead skill ('stashGoal'), else the
brief it was spawned with ('spawnBrief'), is the run's instructed goal, as
@init --goal@ logs it, unless the run has one: a goal given to init, or a
resumed run's own, wins.
-}
sessionBound ::
    (Shell es) =>
    Steps ->
    Call ->
    Maybe Model ->
    Maybe Verbatim ->
    RunId ->
    Eff es (Either Failure ())
sessionBound steps call model typed run = Monad.void <$> onLog start run
  where
    start stamp loaded =
        let events = started loaded <> goal loaded
         in record
                (Stamp stamp.ts stamp.head call.session)
                loaded
                (Cli <$ events)
                (Right (Plan events (\_ _ -> mempty)))
    started loaded = case initSession call model loaded.logged of
        Just session ->
            SessionStarted session
                : maybeToList (restartOf steps Startup loaded.state)
        Nothing -> []
    goal loaded = case (typed, goalOf loaded.state) of
        (Just text, Nothing) -> [Instructed (Instruction GoalInstruction text) Nothing]
        (Just _, Just _) -> []
        (Nothing, _) -> []

-- | The agent bound to the run its own init printed, and marked its lead ('ledFile').
bindSelf :: (WrFileSystem :> es) => RunId -> Slot -> Eff es ()
bindSelf run slot = do
    writeBinding (bindingFile slot) run
    writeWhole (ledFile slot) (runIdText run <> "\n")

-- | The caller's run: its binding's, else the run of the worktree a lead runs in, as the lead may be unbound.
boundOrHere :: (Shell es) => Call -> Maybe RunId -> Eff es (Maybe RunId)
boundOrHere call bound = maybe (pure Nothing) lookedUp (resolve (keyOf call.agent) bound call.cwd)

-- | The run a hook's lookup finds: the bound one, or the one the store places at the directory's worktree ('runAt').
lookedUp :: (Shell es) => Lookup -> Eff es (Maybe RunId)
lookedUp = \case
    BoundRun run -> pure (Just run)
    RunAt dir -> maybe (pure Nothing) runAt =<< toplevelAt dir

{- | What an agent's stop ends: the stopped agent's span, unless its
hand-back ended it, and its child run ('agentEnded'), and the stopper's
children not running on. A stopper waits on its foreground children, so a
child of its run absent from the agents running ended unseen, as a lead's
stop of its child tells nothing at the child. Each is told only when its log
refuses or does not read.
-}
agentsEnded ::
    (Shell es) => Steps -> BS.ByteString -> Call -> End -> Eff es Text
agentsEnded steps input call = \case
    -- The lead stopped it: a slice's worker it was is stopped too.
    StopsAgent agent -> stopped sliceHalted (const True) agent
    Stops key running usage message waits -> do
        waited <-
            maybe
                (pure "")
                (observedInSession input call.session . fmap Observation.WatchdogWaited)
                (NonEmpty.nonEmpty waits)
        own <- ownEnded key usage message
        stopper <- boundOrHere call . snd =<< callerBinding call
        unseen <- case stopper of
            Nothing -> pure []
            Just run -> do
                agents <- sessionAgents call.session
                traverse
                    (stopped (\_ _ -> []) (== run))
                    [agent | agent <- agents, agent `notElem` running, AgentKey agent /= key]
        pure (waited <> own <> Text.concat unseen)
    -- Ends as a stop with no closing message would; the harness sends no running list, so no other agent ends.
    Fails key kind detail -> do
        observed <-
            observedInSession
                input
                call.session
                (pure (Observation.AgentErrored key kind detail))
        own <- ownEnded key Event.unreported Nothing
        pure (observed <> own)
    EndsSession reason peak ->
        observedInSession
            input
            call.session
            (pure (Observation.SessionEnded reason peak))
  where
    stopped also under agent =
        (<>)
            <$> spanStopped also call.session under agent
            <*> agentEnded steps call.session under agent
    -- A subagent's own end: its span and child run. The lead's ends neither.
    ownEnded key usage message = case key of
        AgentKey agent ->
            (<>)
                <$> ownStop agent usage message
                <*> agentEnded steps call.session (const True) agent
        Main -> pure ""
    -- A foreground agent stops before its spawner's hook links its span: its stop waits for it.
    ownStop agent usage message =
        slotFor call.session (AgentKey agent) >>= \case
            Nothing -> pure ""
            Just at ->
                slotSpan (Just at) >>= \case
                    Just link -> endLinked call.session (NoHandback message) usage link
                    Nothing -> do
                        writeWhole (stopFile at) (decodeUtf8Lenient input)
                        slotSpan (Just at) >>= maybe (pure "") (const (replayStash steps StopHook at))

{- | The observations the hook's input told, logged in every run the session
is bound to, by its lead or any of its agents, in any state: a run that
stopped too. Each is keyed on the input and its place in it, so a hook fired
twice logs nothing new. Each run whose log refuses or does not read is told.
-}
observedInSession ::
    (Shell es) =>
    BS.ByteString ->
    Maybe SessionId ->
    NonEmpty Observation.Observation ->
    Eff es Text
observedInSession input session seen =
    sessionRuns session >>= fmap Text.concat . traverse observedIn
  where
    observedIn run =
        either (aboutRun run . failureText "stop") (const "")
            <$> onLog
                ( \stamp loaded ->
                    record
                        (Stamp stamp.ts stamp.head session)
                        loaded
                        sources
                        (Right (Plan events (\_ _ -> mempty)))
                )
                run
    events = Observed <$> toList seen
    sources =
        [ Hook (digestOf [decodeUtf8Lenient input, tshow n, "observed"])
        | n <- [0 :: Int ..]
        ]

-- | The runs the session's bindings name, each once: its lead's and its agents'.
sessionRuns ::
    (Environment :> es, RoFileSystem :> es) => Maybe SessionId -> Eff es [RunId]
sessionRuns session = do
    agents <- sessionAgents session
    slots <- catMaybes <$> traverse (slotFor session) (Main : map AgentKey agents)
    Set.toList . Set.fromList . catMaybes
        <$> traverse (readBinding . bindingFile) slots

{- | The agent's span ended with no hand-back, when it is linked to one in a
run this takes and still open, with what else its end records
('endLinkedWith'). Seen from another agent's hook, its tokens are unknown.
-}
spanStopped ::
    (Shell es) =>
    (RunState -> SpanLink -> [(Source, Event)]) ->
    Maybe SessionId ->
    (RunId -> Bool) ->
    AgentId ->
    Eff es Text
spanStopped also session under agent =
    (slotSpan =<< slotFor session (AgentKey agent)) >>= \case
        Just link
            | under link.run ->
                endLinkedWith also session (NoHandback Nothing) Event.unreported link
        _ -> pure ""

-- | The subagents with a slot in the session's bindings.
sessionAgents ::
    (Environment :> es, RoFileSystem :> es) => Maybe SessionId -> Eff es [AgentId]
sessionAgents session =
    maybe (pure []) (fmap slottedAgents . FileSystem.listDirectory . sessionDir)
        =<< slotFor session Main

{- | An agent ended with no hand-back, logged once: 'AgentEnded' in the child
run it leads ('ledRun'), when a parent the test takes started it, then in
that parent the child's stop, when the child is untasked
('Fold.agentEndedIn'). An agent leading no child run, a plain worker or one
in a child run, records nothing: a return would fake its hand-back. Nor does
a child run whose @state next@ hands back now: one over, asking up or
awaiting made its hand-back, or makes it once resumed. The run's own
worktree goes when the run is over ('leaving'): its lead runs no more there.
-}
agentEnded ::
    (Shell es) =>
    Steps -> Maybe SessionId -> (RunId -> Bool) -> AgentId -> Eff es Text
agentEnded steps session under agent =
    slotFor session (AgentKey agent) >>= maybe (pure Nothing) ledRun >>= \case
        Nothing -> pure ""
        Just run ->
            onRunLog end run >>= \case
                NoRun -> pure ""
                Ran (Left failure) -> pure (failureText "stop" failure)
                Ran (Right (parent, gone)) -> do
                    told <-
                        maybe
                            (pure "")
                            (fmap (either (failureText "stop") (const "")) . onLog (stopping run))
                            parent
                    (told <>) <$> maybe (pure "") ownWorktreeRemoved gone
  where
    sessioned stamp = Stamp stamp.ts stamp.head session
    noted = Right . (`Plan` (\_ _ -> mempty))
    end stamp run =
        let (new, result) = ended stamp run
         in (new, (,leaving Place.LeadEnded run new) <$> result)
    ended stamp run = case run.state.start.principal of
        ByRole parent _ _
            | under parent.run && not (handsBackNow steps stamp run) ->
                fmap
                    (Just parent.run <$)
                    ( record
                        (sessioned stamp)
                        run
                        [Hook (digestOf [runIdText run.state.run, agent.agentIdText, "agent_ended"])]
                        (noted [AgentEnded agent])
                    )
        ByRole {} -> ([], Right Nothing)
        ByUser _ -> ([], Right Nothing)
        ByCaller _ -> ([], Right Nothing)
    stopping child stamp run =
        record
            (sessioned stamp)
            run
            [Hook (digestOf [runIdText run.state.run, agent.agentIdText, "agent_returned"])]
            (noted (maybeToList (Fold.agentEndedIn run.state child agent)))

{- | The run the slot's agent leads: the one it is bound to, when its own init
bound it there. A worker bound to its spawner's run, or a session from before
the marker, leads none.
-}
ledRun :: (RoFileSystem :> es) => Slot -> Eff es (Maybe RunId)
ledRun slot = do
    bound <- readBinding (bindingFile slot)
    led <- (>>= parseRunId . Text.strip) <$> FileSystem.readText (ledFile slot)
    pure (Monad.mfilter (`elem` led) bound)

-- | Whether the run's @state next@ hands it back now, read with no GitHub facts: what it delivers ('handsBack').
handsBackNow :: Steps -> Stamp -> Loaded -> Bool
handsBackNow steps stamp run = handsBackOn settled.state.start advice.action
  where
    (_, settled, _, advice) = settledAdvice steps nothingRead stamp run

{- | The hand-back, then the stop, stashed in a subagent's slot, recorded
where its binding and span are now, each then removed; nothing when none is.
Recorded twice when two hooks replay them at once, each is logged once
('loggedAlready', 'spanEndedSource'), and a stop after its hand-back ends no
span.
-}
replayStash :: (Shell es) => Steps -> HookName -> Slot -> Eff es Text
replayStash steps name slot = do
    bound <- readBinding (bindingFile slot)
    linked <- slotSpan (Just slot)
    let told what file =
            aboutKnown
                (bound <|> ((.run) <$> linked))
                ( "state: the "
                    <> what
                    <> " stashed at "
                    <> Text.pack file
                    <> " is no "
                    <> what
                    <> "; removed\n"
                )
    handedBack <- replayFile (stashFile slot) (told "hand-back") $ \event -> case wants steps HandbackHook event of
        Right (Just (Asks want)) -> Just (wantAt steps name (callOf event) want bound linked)
        _ -> Nothing
    stoppedSo <- replayFile (stopFile slot) (told "stop") $ \case
        Hook.AgentStop call _ usage message _ ->
            Just
                (maybe (pure "") (endLinked call.session (NoHandback message) usage) linked)
        -- A failed agent's stashed error ends its span as a stop with no message.
        Hook.AgentError call _ _ ->
            Just
                ( maybe
                    (pure "")
                    (endLinked call.session (NoHandback Nothing) Event.unreported)
                    linked
                )
        _ -> Nothing
    pure (handedBack <> stoppedSo)

-- | The hook event stashed in this file, recorded by this act, then removed; one the act takes not is told.
replayFile ::
    (Shell es) =>
    FilePath ->
    (FilePath -> Text) ->
    (Hook.HookEvent -> Maybe (Eff es Text)) ->
    Eff es Text
replayFile file told act =
    FileSystem.readText file >>= \case
        Nothing -> pure ""
        Just stash -> do
            said <- case act
                =<< either (const Nothing) Just (parseHookEvent (LBS.fromStrict (encodeUtf8 stash))) of
                Just recording -> recording
                Nothing -> pure (told file)
            FileSystem.removeFile file
            pure said

{- | What the caller's run says to a want, in the worktree the store places
it at; nothing when it has none, or its worktree was removed.
-}
atRun ::
    (Shell es) => Steps -> HookName -> Call -> Want -> Maybe RunId -> Eff es Text
atRun steps name call want bound =
    boundOrHere call bound >>= \case
        Nothing -> pure ""
        Just run ->
            standingRun run >>= \case
                Just top -> FileSystem.inDirectory top (hookAnswer steps name call want run)
                Nothing -> pure ""

-- | A key's slot in the session's bindings; none without a session or a store root.
slotFor :: (Environment :> es) => Maybe SessionId -> Key -> Eff es (Maybe Slot)
slotFor session key =
    (\root -> do at <- root; named <- session; slotOf at named key) <$> bindingsRoot

bindingsRoot :: (Environment :> es) => Eff es (Maybe FilePath)
bindingsRoot = storeRoot <$> lookupEnv "XDG_STATE_HOME" <*> lookupEnv "HOME"

-- | A binding file's binding; a file that holds none is no binding.
readBinding :: (RoFileSystem :> es) => FilePath -> Eff es (Maybe RunId)
readBinding path = (>>= bindingIn) <$> FileSystem.readText path

writeBinding :: (WrFileSystem :> es) => FilePath -> RunId -> Eff es ()
writeBinding path run = writeWhole path (renderBinding run <> "\n")

-- | A file of the bindings' store, whole, as hooks of one session may run at once.
writeWhole :: (WrFileSystem :> es) => FilePath -> Text -> Eff es ()
writeWhole path text = do
    FileSystem.createDirectory (takeDirectory path)
    FileSystem.writeTextAtomic path text

{- | The live run the store places at the worktree a directory is in
('liveAt'); none outside a worktree.
-}
liveHere :: (Shell es) => FilePath -> Eff es (Maybe RunId)
liveHere dir = maybe (pure Nothing) liveAt =<< toplevelAt dir

{- | A spawned worker's start at its run ('workerBegin'), if one reads. One
linked already reads its span's run and is never moved. An unlinked one
reads the worktree's run under its lock and is linked to the job it takes
and bound to that run, as its spawner's bind would ('BindSpawned'), which
later links it by the spawn's own call and so wins. The spans other agents
hold are read before the lock: two agents of one role starting at once
with one open span between them could both take it, as no file is written
under the lock.
-}
workerStarted ::
    (Shell es) =>
    Steps ->
    Call ->
    AgentRole ->
    Eff es (Maybe (OpenGraph, RunState, AbsPath, WorkerBegin))
workerStarted steps call role = do
    slot <- slotFor call.session (keyOf call.agent)
    slotSpan slot >>= \case
        Just link ->
            either (const Nothing) Just
                <$> onLog (\_ run -> ([], Right (begun run (Linked link.spanId)))) link.run
        Nothing -> do
            others <- otherLinks call
            onRun
                (\_ run -> ([], Right (begun run (Unlinked (spansIn run.state.run others)))))
                >>= \case
                    Ran (Right found@(_, state, _, Takes job)) ->
                        Just found <$ traverse_ (bindTo (SpanLink state.run job.spanId)) slot
                    Ran (Right found) -> pure (Just found)
                    Ran (Left _) -> pure Nothing
                    NoRun -> pure Nothing
  where
    begun run holding =
        ( run.g
        , run.state
        , worktreeOf run.state.start (keptLines run)
        , workerBegin steps run.g run.state role holding
        )
    spansIn run links = Set.fromList [link.spanId | link <- links, link.run == run]

-- | The spans the session's other subagents are linked to.
otherLinks ::
    (Environment :> es, RoFileSystem :> es) => Call -> Eff es [SpanLink]
otherLinks call = do
    agents <- sessionAgents call.session
    catMaybes
        <$> traverse
            (\agent -> slotSpan =<< slotFor call.session (AgentKey agent))
            [agent | agent <- agents, AgentKey agent /= keyOf call.agent]

-- | The slot's agent linked to the span and bound to its run, so its hooks act there.
bindTo :: (WrFileSystem :> es) => SpanLink -> Slot -> Eff es ()
bindTo link at = do
    linkTo link at
    writeBinding (bindingFile at) link.run

-- | The slot's agent linked to the span: its hand-back and stop end it.
linkTo :: (WrFileSystem :> es) => SpanLink -> Slot -> Eff es ()
linkTo link at = writeWhole (spanFile at) (renderSpanLink link <> "\n")

{- | What the worktree's run says to a hook's want, naming it, a disk or git
error too. A log holding a row this state cannot read, as a newer one wrote
it, the hook records nothing in: a spawn or hand-back hook names the
fallbacks (#475), as that record is lost, and the others stay silent (#360).
-}
hookAnswer ::
    (Shell es) => Steps -> HookName -> Call -> Want -> RunId -> Eff es Text
hookAnswer steps name call want run =
    Log.firstEvent run >>= \case
        Nothing -> pure ""
        Just (Left unread) -> pure (unreadByHook name unread)
        Just (Right _) -> telling name (Just run) (runAnswer steps call run want)

-- | A log this state cannot read: the hook records nothing, so a spawn or hand-back is recorded by hand.
unreadByHook :: HookName -> Log.Unread -> Text
unreadByHook name unread = case name of
    SpawnHook -> byHand
    HandbackHook -> byHand
    ResumeHook -> ""
    BindHook -> ""
    RouteHook -> ""
    BeginHook -> ""
    StopHook -> ""
    ContextHook -> ""
  where
    byHand =
        "state hook "
            <> hookName name
            <> ": the run has an event this state cannot read, "
            <> unreadText unread
            <> ", so the hook records nothing\nfix: with the state that wrote the log, state record <step>.spawned, or pipe the hand-back into state handback <role>\n"

-- | What the run found says to a hook's want, recording what it must; empty when silent, a failure as its text.
runAnswer :: (Shell es) => Steps -> Call -> RunId -> Want -> Eff es Text
runAnswer steps call found want = case want of
    -- A hook reads no registered file, so a flow its advice ends re-snapshots none (a known gap).
    ResumeRun opened -> do
        -- Read before the lock, as @state next@ does: GitHub may take its whole timeout.
        (facts, told) <- readFacts
        tool <- spawnerTool
        onHook facts.pr $ \stamp run -> case commit
            stamp
            run
            ( (Cli, SessionStarted (sessionOf call opened))
                : [(Cli, event) | event <- maybeToList (restartOf steps opened.source run.state)]
            ) of
            Left refusal ->
                ( []
                , failureText
                    "resume"
                    (explainIn run.g run.state refusal)
                )
            Right (restart, after) ->
                let (new, _, out) = adviceOf steps facts told Nothing tool stamp after
                 in ( map (.envelope) restart <> new
                    , recordedLines restart
                        <> showRun steps after.g after.state (keptLines after)
                        <> out.text
                    )
    SpawnRole spawned spawn origin -> do
        parent <- callerSpan call
        (facts, told) <- readFacts
        tool <- spawnerTool
        checked <-
            traverse (\started -> (started,) <$> spawnCheckout steps found started) spawn
        let spawnLogged stamp run =
                -- At a fork, or a choice with one pick into it, the spawn of its worker opens a child; elsewhere it records nothing.
                let opening =
                        [ (Cli, event)
                        | Just role <- [spawned]
                        , event <- spawnedAt steps run.g run.state.at role
                        ]
                    spanAlone refusal =
                        ( either
                            (const [])
                            (map (.envelope) . fst)
                            (commit stamp run (spanStarted run parent checked))
                        , failureText "spawn" (explainIn run.g run.state refusal)
                        )
                 in case ( reviewerSpent run spawn
                         , reviewerUnplanned run spawn
                         , commit
                            stamp
                            run
                            (opening <> spanStarted run parent checked <> sliceSent run spawn)
                         ) of
                        (Just refusal, _, _) -> ([], failureText "spawn" (explainIn run.g run.state refusal))
                        {- A refused opening (a budget used up), slice's worker or
                        reviewer's slot still records its span: the agent runs either way. -}
                        (Nothing, Just refusal, _) -> spanAlone refusal
                        (Nothing, Nothing, Left refusal) -> spanAlone refusal
                        (Nothing, Nothing, Right (written, after)) ->
                            let opened = take (length opening) written
                                (new, advice, out) = adviceOf steps facts told Nothing tool stamp after
                                warning = case (advice.action, spawned) of
                                    (Advice.Spawn advised _, Just role) -> offAdvice steps after.state.at advised role
                                    _ -> Nothing
                                {- A recorded spawn tells its child's budget, and a spawn at a
                                fan-out's await what it recorded, instead of the advice:
                                parallel spawns would each repeat it. Its events are still written. -}
                                shown = case (opened, atFanOut after.state.at) of
                                    ([], False) -> out.text
                                    ([], True) -> recordedLines written
                                    (_ : _, _) ->
                                        (childrenTold after.g (const (printed . recordedLines)) after.state opened).text
                             in ( map (.envelope) written <> new
                                , shown <> foldMap (<> "\n") warning
                                )
            {- The ready list before this spawn admits it, read under the lock its span
            is logged under, so two starts of one slot never both pass. A hook fired
            again for a spawn it admitted finds that spawn's own span: admitted. -}
            unadmitted stamp run
                | any
                    (\started -> isJust (spanOfCall run.state.run started.toolCall run.logged))
                    spawn =
                    Nothing
                | otherwise =
                    let (_, settled, _, advice) = settledAdvice steps facts stamp run
                     in Ready.admit
                            (spawning run.state.start)
                            (Ready.listed settled.g (keptLines settled) settled.state advice)
                            origin
                            ( ( \started -> Ready.askedOf (familyOf steps started.role) started.role started.brief
                              )
                                <$> spawn
                            )
        onHook facts.pr $ \stamp run -> case spawnRefusalIn stamp.session run spawned ((.toolCall) <$> spawn)
            <|> unadmitted stamp run of
            {- The route hook denies a relay's refusal, the spawn hook the ready list's
            ('spawnUnadmitted'): the refusal is logged in place of a span, as no agent runs. -}
            Just why ->
                either
                    (\refusal -> ([], failureText "spawn" (explainIn run.g run.state refusal)))
                    (\(written, _) -> (map (.envelope) written, recordedLines written))
                    ( commit
                        stamp
                        run
                        [ ( selfResumeSource run.state.run ((.toolCall) <$> spawn) refusal
                          , SelfResumed refusal
                          )
                        | let refusal = SpawnRefused spawned why
                        ]
                    )
            Nothing -> spawnLogged stamp run
    StartsSpan spawn -> do
        parent <- callerSpan call
        checkout <- spawnCheckout steps found spawn
        -- A subagent's spawn is no step of the flow, so GitHub is not asked.
        onHook Nothing $ \stamp run -> case commit stamp run (spanStarted run parent (Just (spawn, checkout))) of
            Left refusal ->
                ( []
                , failureText "spawn" (explainIn run.g run.state refusal)
                )
            Right (written, _) -> (map (.envelope) written, "")
    Hook.HandedBack message agent role usage -> do
        linked <- callerSpan call
        head' <- maybe (pure Nothing) spanHead linked
        runPr >>= \pr -> onHook pr $ \stamp run ->
            let sources = hookSources run.state.run agent role message
                said = either (failureText "handback") (.text)
                -- A slice worker's slice is the one its span's brief names, if its job takes it.
                ownLink = Monad.mfilter (\link -> link.run == run.state.run) linked
                slice = ownLink >>= Fold.spanSlice run.state . (.spanId)
                -- A reviewer's hand-back is settled first ('reviewerTold'), any other's told by its token.
                reviewing =
                    (\link -> (link.spanId,) <$> Fold.spanReviewer run.state link.spanId)
                        =<< ownLink
                (added, spanEnding) = case reviewing of
                    Just (by, slot) ->
                        (`WithHandback` message) <$> reviewerTold stamp run role slot (Just by) message
                    Nothing -> ([], endingOf message)
                -- Its span ends with its hand-back, in one write: a refused hand-back ends none.
                ended =
                    [ end
                    | Just link <- [ownLink]
                    , Just end <- [spanEnd run.state link.spanId spanEnding usage head']
                    ]
                -- Its block's events only when its end moves the reviewer: the lead's pipe may have logged them.
                blockEvents = case commit stamp run ended of
                    Right (_, after) | after.state.reviewers /= run.state.reviewers -> added
                    _ -> []
                told plan =
                    record
                        stamp
                        run
                        (take (length plan.events + length blockEvents) sources <> map fst ended)
                        ( Right
                            plan
                                { events = plan.events <> blockEvents <> map snd ended
                                , say = childrenTold run.g plan.say
                                }
                        )
                -- The lead piped this hand-back in first, ending the span with it: the hook's is held.
                pipedFirst = any (endedWithHandback (keptLines run) . (.spanId)) ownLink
                {- A reviewer never comes here: its family is spawned beside the advice, and the run
                awaits it at review_agents, never at its own forked review_group. So its unreadable
                hand-back still ends its span, rejected, through 'reviewerTold' above. -}
                handedBackOf child =
                    either
                        (refusedWith child)
                        (fmap said . told)
                        ( handbackPlan
                            steps
                            stamp.head
                            run.g
                            run.state
                            (nextAsk run)
                            role
                            agent.agentId
                            child
                            slice
                            message
                        )
                {- A refused hand-back records nothing the flow reads: an observation keeps
                it, so @state sql@ shows what the stop then ends with no hand-back. -}
                refusedWith child refusal =
                    let failure = failureText "handback" (handbackFailure run.state role child refusal)
                        seen =
                            Observation.HandbackRefused
                                (maybe Main AgentKey agent.agentId)
                                role
                                ((.spanId) <$> ownLink)
                                refusal
                                message
                     in case commit
                            stamp
                            run
                            [ (handbackRefusedSource run.state.run agent.agentId role message, Observed seen)
                            ] of
                            Right (written, _) -> (map (.envelope) written, failure)
                            Left refusal' ->
                                ([], failure <> failureText "handback" (explainIn run.g run.state refusal'))
             in case ( loggedAlready run.logged sources || pipedFirst
                     , Fold.childRunsAwaited run.g run.state (familyOf steps role)
                     , followedAt steps run.g run.state role
                     , -- A worker beside the advice returns whatever its report says: one with no token reads as ready.
                       Fold.returnOf run.state role agent.agentId Nothing (endingOf message)
                     ) of
                    (True, _, _, _) -> ([], "")
                    {- A child run's lead, at the await of its run: its hand-back ends its span,
                    and settles the child first when the child's own never came. -}
                    (False, Just (child : _), _, _) -> handedBackOf (Just child)
                    (False, Just [], _, _) -> said <$> told (Plan [] (\_ _ -> mempty))
                    (False, Nothing, True, _) -> handedBackOf Nothing
                    -- A worker beside the advice returns, its report its spawner's alone: silent.
                    (False, Nothing, False, back) -> said <$> told (Plan (maybeToList back) (\_ _ -> mempty))
    -- Recorded at its span alone ('wantAt'): no run's flow reads it.
    SpanHandback _ _ -> pure ""
    {- The log is read only for a call that may tell of the context
    ('Resume.contextCalls'), or once the context reached a limit: the hook
    runs after every tool. What a call tells is logged with no limits set.
    The lead sees its context under a @state@ call, and at each crossing
    before its notice. That line comes first, before any failure to log what
    the call told.
    -}
    ContextGrew toolCall called tokens ->
        contextLimits >>= \case
            Left why -> (why <>) <$> grownAt toolCall called tokens Nothing
            Right Nothing -> grownAt toolCall called tokens Nothing
            Right (Just limits) ->
                let own = Relay.limitsFor limits ((.role) =<< call.agent)
                    line = Relay.contextLine own tokens
                    shown = if calledState called then line else ""
                 in case Relay.reached own tokens of
                        [] -> (shown <>) <$> grownAt toolCall called tokens Nothing
                        -- The run says something only at a crossing: its notice or refusal follows the line.
                        _ ->
                            (\said -> (if Text.null said then shown else line) <> said)
                                <$> grownAt toolCall called tokens (Just own)
  where
    -- One write, so one failure to read the log is told once.
    grownAt toolCall called tokens reached = case (Resume.contextCalls steps called, reached) of
        ([], Nothing) -> pure ""
        _ -> onHook Nothing (contextAt toolCall called tokens reached)
    {- What the lead's call told of its context, then the limits it crossed,
    each logged once in its own run (a seq is per run), and what the
    crossings tell it.
    -}
    contextAt toolCall called tokens reached stamp run =
        let seen =
                [ (observedSource run.state.run toolCall o, Observed o)
                | o <-
                    Resume.contextObserved
                        steps
                        call.session
                        run.state
                        (keptLines run)
                        called
                        tokens
                ]
            crossed =
                foldMap
                    (\own -> Relay.crossings own tokens call.session (keptLines run))
                    reached
            logged =
                [ (selfResumeSource run.state.run toolCall step, SelfResumed step)
                | step <- Relay.crossedStep tokens <$> crossed
                ]
            written = do
                (observed, after) <- commit stamp run seen
                (\(selfResumed, _) -> (observed, selfResumed)) <$> commit stamp after logged
         in case written of
                Left refusal -> ([], failureText "context" (explainIn run.g run.state refusal))
                Right (observed, selfResumed) ->
                    ( map (.envelope) (observed <> selfResumed)
                    , recordedLines selfResumed <> foldMap Relay.crossingText crossed
                    )
    calledState = \case
        CalledShell command -> Route.callsState command
        CalledRead _ -> False
        CalledTool _ -> False
    {- A worker briefed for a slice its job takes is the slice's worker
    sent, at the version its brief names, as @state slice spawned@ records
    it: a spawn the lead recorded too holds already ('Slice.holds'), so it
    logs once.
    -}
    sliceSent run spawn =
        [ (sliceSentSource run.state.run started.toolCall, SliceMoved slice sent)
        | Just started <- [spawn]
        , Just slice <-
            [Slice.sliceWorked run.state.slices (familyOf steps started.role) started.brief]
        , let sent =
                WorkerSent
                    ( fromMaybe
                        (Slice.liveVersion run.state.slices slice)
                        (Slice.briefVersion started.brief)
                    )
        , not (Slice.holds (Fold.fuelOf run.state) slice sent run.state.slices)
        ]
    {- A reviewer briefed for a slot the run's plan lacks, refused as it is
    recorded: the fold skips such a span, so the lead would never learn its
    brief names no slot. -}
    reviewerUnplanned run spawn =
        listToMaybe
            [ Fold.ReviewerRefused refusal
            | Just slot <- [spawnSlot spawn]
            , Just refusal <- [Reviewer.unplanned slot run.state.reviewers]
            ]
    {- A reviewer's worker its slot takes no more, as one past its cap of
    workers, refused as it starts and never logged: the fold skips such a
    span ('Reviewer.spanned'), so an older log written under looser caps
    replays. -}
    reviewerSpent run spawn =
        listToMaybe
            [ Fold.ReviewerRefused refusal
            | Just slot <- [spawnSlot spawn]
            , Left refusal <- [Reviewer.sent (Fold.fuelOf run.state) slot run.state.reviewers]
            ]
    spawnSlot spawn = do
        started <- spawn
        Reviewer.briefSlot (familyOf steps started.role) started.brief
    {- The caller's own span is the parent only in this run: a span names none
    of another. Its step is the run's before the batch: the step that
    spawned it, not one the spawn's own events move to. -}
    spanStarted run parent checked =
        [ ( spanStartedSource run.state.run started.toolCall
          , SpanStarted
                (spanStartOf steps call.harness parentIn (askedAt run.state) checkout started)
          )
        | Just (started, checkout) <- [checked]
        ]
      where
        parentIn = case parent of
            Just link | link.run == run.state.run -> Just link.spanId
            _ -> Nothing
    -- A run that is over, bound to another branch or whose PR is merged or closed is
    -- silent; the hook's session stamps its lines, and its text names the run.
    onHook pr act = do
        branch <- Git.headBranch
        result <- flip onLog found $ \stamp run ->
            if silent branch ((.readiness) <$> pr) run.logged run.state
                then ([], Right "")
                else
                    Right . aboutRun run.state.run
                        <$> act (Stamp stamp.ts stamp.head call.session) run
        pure (either (aboutKnown (Just found) . failureText "hook") id result)
    -- GitHub unread is no PR: the hook speaks.
    runPr = fromRight Nothing . pullRequestOf <$> (Gh.prView =<< runPrRef)

-- | Whether the run waits at a fan-out's await, such as the 10x's @engineers@.
atFanOut :: Node -> Bool
atFanOut = \case
    At place -> isJust (fanNamed place.name)
    Out -> False
    Exit -> False

-- | A store that is not this kernel's, or a newer kernel's, is bad input: the user moves or upgrades.
refusalAware ::
    (Error OpenRefusal :> es) =>
    Eff es (Either Failure a) -> Eff es (Either Failure a)
refusalAware act = catchError act (\_ refusal -> pure (Left (refused refusal)))
  where
    refused = \case
        NotAStateStore path found ->
            Failure
                BadInput
                (Text.pack path)
                ( "not a state store ("
                    <> ( case found of
                            ApplicationId app -> "application_id " <> tshow app
                            NotSQLite -> "not an SQLite database"
                       )
                    <> ", expected application_id "
                    <> tshow applicationId
                    <> ")"
                )
                (pure "move the file aside: state makes a fresh store in its place")
        NewerSchema path found known ->
            Failure
                BadInput
                (Text.pack path)
                ( "schema version "
                    <> tshow found
                    <> ", newer than this state ("
                    <> tshow known
                    <> ")"
                )
                (pure "upgrade state")

-- | A disk or process error is the outage exit, never a crash.
outageAware :: Eff es (Either Failure a) -> Eff es (Either Failure a)
outageAware act =
    try act >>= \case
        Right result -> pure result
        Left (e :: IOException) ->
            pure
                ( Left
                    ( Failure
                        Outage
                        "a disk or git failure"
                        (tshow e)
                        (pure "retry once the disk and git work")
                    )
                )

{- | The flows' step table and the roles' families, which the installed
@state@ names in @STATE_STEPS@ and @STATE_ROLES@: its wrapper sets both, so
a hook, a sandbox or a bare @env -i@ call reads them as any other.
-}
loadSteps ::
    (Environment :> es, RoFileSystem :> es) => Eff es (Either Failure Steps)
loadSteps = do
    roles <- table "STATE_ROLES" "the roles' families" parseRoles
    either
        (pure . Left)
        (table "STATE_STEPS" "the flows' step table" . parseSteps)
        roles
  where
    table ::
        (Environment :> es, RoFileSystem :> es) =>
        Text -> Text -> (LBS.ByteString -> Either [Text] a) -> Eff es (Either Failure a)
    table name what parse =
        lookupEnv (Text.unpack name) >>= \case
            Nothing ->
                pure
                    ( Left
                        ( Failure
                            Outage
                            (name <> " is not set")
                            ("it names " <> what)
                            (pure "run the installed state, which sets it")
                        )
                    )
            Just path -> do
                raw <- FileSystem.readBytes path
                pure $ case parse (LBS.fromStrict raw) of
                    Right parsed -> Right parsed
                    Left whys ->
                        Left
                            ( Failure
                                Outage
                                (what <> " " <> Text.pack path)
                                (Text.intercalate "; " whys)
                                (pure "rebuild the installed state")
                            )

execute :: (Shell es) => Steps -> Command -> Eff es (Either Failure Told)
execute steps = \case
    -- Its exit 2 wakes the lead, so a failure, a 'BadInput' one too, exits 1.
    Wake step ->
        Right . either (Unwatched . failureText "wake") id
            <$> outageAware (refusalAware (wake step))
    Help -> saying $ pure (Right (help steps))
    ListRoles -> saying $ pure (Right (roleFamilies steps))
    Render block flow -> saying $ pure (Right (rendered steps block flow))
    RenderFuel fuelRole -> saying $ pure (Right (Render.fuel fuelRole))
    Reviewers fuel tiered groups ->
        saying . pure . Right $
            "locked reviewers: "
                <> lockedNames (lockedReviewers fuel tiered.tier tiered.facts groups)
    Init args ->
        saying $ inWorktree (`initRun` args)
    InitResume run reopen -> saying $ inWorktree (takeOverRun run reopen)
    Move target -> saying $ inWorktree (`moveRun` target)
    Tasks -> saying tasks
    HandOver handover review -> saying $ handOver steps handover review
    RelaySuccessor successor -> saying $ relaySuccessor steps successor
    RelayEnded -> saying relayEnded
    ShowArtifact ref -> saying $ showArtifact ref
    ChangeGap ref change -> saying $ changeGap ref change
    OnRun (Record (NeedDone ref note)) -> saying $ closeNeed ref note
    Register location from by labels tier -> saying $ registerArtifact location from by labels tier
    Dump run -> saying $ dump run
    Report kind window -> saying $ Right <$> Log.report kind window
    ReportReview pr format -> reportReview pr format
    Sql statement -> saying $ Bifunctor.first sqlRefused <$> Log.sql statement
    Resume run k -> saying $ resumePacket run k
    Next format -> saying $ do
        -- Read before the lock: GitHub may take its whole timeout.
        (facts, told) <- readFacts
        top <- either (const Nothing) Just <$> Git.toplevel
        tool <- spawnerTool
        -- Next reads no registered file: what it decides comes from the fold.
        gatheredHere >>= \case
            Left failure -> pure (Left failure)
            Right (gathered, gatherTold) ->
                orNoRun
                    <$> handingBack
                        steps
                        ( \stamp run -> case untaken stamp run of
                            Just failure -> (eventsOnly [], Left failure)
                            Nothing -> case commit stamp run (map (Cli,) (stillAtGather run.state gathered)) of
                                Left refusal -> (eventsOnly [], Left (explainIn run.g run.state refusal))
                                Right (written, after) -> case format of
                                    NextLines ->
                                        let (new, advice, out) = adviceOf steps facts (told <> gatherTold) top tool stamp after
                                         in ( eventsOnly (map (.envelope) written <> new)
                                            , Right
                                                ( printed (recordedLines written)
                                                    <> out
                                                    <> printed (gatheredText advice.gathered)
                                                )
                                            )
                                    ReadyList ->
                                        let (new, ready) = readyOf steps facts stamp after
                                         in ( eventsOnly (map (.envelope) written <> new)
                                            , printed . (<> "\n") . jsonText <$> ready
                                            )
                        )
    HandbackOf role child worked -> saying $ do
        input <- stdinText "the hand-back"
        case input of
            Left failure -> pure (Left failure)
            Right message -> do
                again <- rereadable
                appendingOn
                    ( endedBy $ \stamp run ->
                        let workerHandback slice =
                                Bifunctor.first
                                    (handbackFailure run.state role child)
                                    ( handbackPlan
                                        steps
                                        stamp.head
                                        run.g
                                        run.state
                                        (nextAsk run)
                                        role
                                        Nothing
                                        child
                                        slice
                                        message
                                    )
                         in ending
                                again
                                []
                                stamp
                                run
                                ( maybe
                                    (Right ())
                                    (Left . Refusing . StrictHatch)
                                    (strictHatch run.state.start (HandbackOf role child worked))
                                    *> unlogged
                                        ( case worked of
                                            Just (WorkedReviewer reviewer) ->
                                                Right (reviewerHandback stamp run role reviewer message)
                                            Just (WorkedSlice slice) -> workerHandback (Just slice)
                                            Nothing -> workerHandback Nothing
                                        )
                                )
                    )
                    >>= \case
                        NoRun -> pure (Left noRun)
                        Ran (Left failure) -> pure (Left failure)
                        Ran (Right (out, ended)) ->
                            Right . (out.text <>) <$> maybe (pure "") ownWorktreeRemoved ended
    ConcernRaise cid ->
        saying $
            stdinText "the findings"
                >>= either (pure . Left) (onRunCommand . RaiseFrom cid)
    MergeSlice slice sha ->
        saying $ do
            (counted, warned) <- sliceCounts slice
            fmap (warned <>)
                <$> onRunCommand (Record (MovesSlice slice (const (SliceMerged sha counted))))
    -- The child's reopened first, then the lead's records of it.
    OnRun command@(Retry task Reopen why) ->
        saying $
            reopenedFirst task why >>= \case
                Left failure -> pure (Left failure)
                Right () -> onRunCommand command
    OnRun command -> saying $ onRunCommand command
  where
    onRunCommand command =
        -- Read before the lock, as GitHub is: the requirements a review run under a parent reviews.
        liftA3 (,,)
            <$> reviewingHere
            <*> childJudgedHere command
            <*> linesAtHeadHere command
            >>= \case
                Left failure -> pure (Left failure)
                Right (reviewing, judged, atHead) -> do
                    -- And the file the command names, and the run's files.
                    file <- traverse readAt (fileOf command)
                    unknown <- Monad.filterM unstored (evidenceOf command)
                    absent <- portsAbsent command
                    again <- rereadable
                    handingBack
                        steps
                        ( \stamp run -> case heldFor command stamp run of
                            Just failure -> (eventsOnly [], Left failure)
                            Nothing ->
                                let (owed, asked) = dueBefore command stamp run
                                 in ending
                                        again
                                        (readBytes (toList file))
                                        stamp
                                        run
                                        ( settledFirst owed
                                            <$> planOf
                                                steps
                                                stamp.head
                                                file
                                                atHead
                                                unknown
                                                absent
                                                reviewing
                                                judged
                                                asked.g
                                                asked.state
                                                (keptLines asked)
                                                (Relay.modeOf stamp.session (keptLines asked))
                                                (nextAsk asked)
                                                command
                                        )
                        )
                        <&> \case
                            -- With no run, nothing says where the run is: every event is named.
                            NoRun | RecordUnknown name <- command -> Left (anyEvent name)
                            NoRun -> Left noRun
                            Ran result -> result
    fileOf = \case
        Record recording -> case recording of
            NamesFile _ path _ -> Just path
            AddsTask _ -> Nothing
            ChangesTask _ _ -> Nothing
            Plain _ -> Nothing
            AtHead _ -> Nothing
            Filing _ -> Nothing
            OnTask _ _ -> Nothing
            OnChild _ _ -> Nothing
            HeadOf _ _ -> Nothing
            OnTasks _ _ -> Nothing
            NeedDone _ _ -> Nothing
            MovesTask _ _ -> Nothing
            AddsSlice {} -> Nothing
            ChangesSlice {} -> Nothing
            MovesSlice _ _ -> Nothing
            AddsRequirement _ -> Nothing
            Judging _ _ -> Nothing
            JoinsFix _ -> Nothing
            Triaging {} -> Nothing
            Picking {} -> Nothing
        RecordUnknown _ -> Nothing
        Brief _ _ -> Nothing
        BriefSelf -> Nothing
        ShowRun -> Nothing
        Override _ _ -> Nothing
        Void _ _ -> Nothing
        AskOwn {} -> Nothing
        AskFrom {} -> Nothing
        RuleOn {} -> Nothing
        Retry {} -> Nothing
        Forward _ _ -> Nothing
        Answer {} -> Nothing
        Park _ _ -> Nothing
        StopRun _ -> Nothing
        Pending -> Nothing
        ListRequirements -> Nothing
        RaiseFrom _ _ -> Nothing
        NoteOn {} -> Nothing
        MoveEpic _ _ -> Nothing

-- | Stdin as text, or the refusal naming what it was to hold.
stdinText :: (Console :> es) => Text -> Eff es (Either Failure Text)
stdinText what =
    Console.readStdin
        <&> Bifunctor.first
            (const (Failure BadInput what "stdin is not UTF-8" (pure "state help")))
            . decodeUtf8'

{- | Where the run here keeps the requirements its review is checked
against ('Fold.requirementsAt'), a parent's read from the parent's log with
the scope the review holds the diff to. Read without the lock: a parent's
edit after the read is seen by the next command. With no run here none is
read, and the command says there is none.
-}
reviewingHere ::
    (Git :> es, Log :> es) => Eff es (Either Failure (RequirementsAt ParentReview))
reviewingHere =
    (runHere >>= maybe (pure Nothing) startedAs) >>= \case
        Just start ->
            sequenceA <$> traverse parentReview (Fold.requirementsAt start)
        -- No run here, or a log that does not start, reads no further: the command refuses it.
        Nothing -> pure (Right OwnLog)
  where
    parentReview parent =
        (>>= \logged -> reviewOf logged . snd <$> replayed parent logged)
            <$> wholeLog parent
    reviewOf logged state =
        ParentReview
            { requirements = state.requirements
            , scope = Resume.plannedScope state logged
            }

{- | What a child review reads of its parent run: the requirements it is
checked against, and the scope it holds the diff to ('Resume.plannedScope'),
which heads its requirements file.
-}
data ParentReview = ParentReview {requirements :: Requirements, scope :: [Text]}

{- | For a pick, the judgement of the latest child review run of the run
here ('childJudgement'), read without the lock as 'reviewingHere' reads; for
any other command, none is read.
-}
childJudgedHere ::
    (Git :> es, Log :> es) => RunCommand -> Eff es (Either Failure (Maybe Picks))
childJudgedHere = \case
    Record (Picking {}) ->
        runHere >>= \case
            Nothing -> pure (Right Nothing)
            Just run -> childJudgement run
    _ -> pure (Right Nothing)

{- | For a triage, each false positive's line beside its file at the
reviewed head, read with git before the lock, the run read without it as
'reviewingHere' reads; any other command reads none. A git failure but a
missing file throws ('Git.fileAt').
-}
linesAtHeadHere ::
    (Git :> es, Log :> es) =>
    RunCommand -> Eff es (Either Failure [ReviewLog.LineAtHead])
linesAtHeadHere = \case
    Record (Triaging findings concerns _ _)
        | pointed@(_ : _) <-
            ReviewLog.falsePositives (ReviewLog.discards findings concerns) ->
            runHere >>= \case
                Nothing -> pure (Right [])
                Just run ->
                    replayedRun run >>= \case
                        Left failure -> pure (Left failure)
                        Right state -> case ReviewLog.reviewedHead state.review of
                            Nothing -> pure (Left (noReviewedHead state.at))
                            Just sha ->
                                Right
                                    <$> traverse
                                        ( \(target, path, line) ->
                                            ReviewLog.LineAtHead target path line <$> Git.fileAt sha path
                                        )
                                        pointed
    _ -> pure (Right [])

-- | The requirements the run's review is checked against, where it keeps them.
reviewRequirements :: RequirementsAt ParentReview -> RunState -> Requirements
reviewRequirements at state = case at of
    OwnLog -> state.requirements
    ParentLog parent -> parent.requirements

{- | The run's requirements file: a child review's opens with its parent's
scope, then a blank line, when the parent has one.
-}
requirementsFile :: RequirementsAt ParentReview -> Requirements -> Text
requirementsFile at reviewed = head' <> Requirement.markdown reviewed
  where
    head' = case at of
        OwnLog -> ""
        ParentLog parent -> case parent.scope of
            [] -> ""
            scope -> Text.unlines scope <> "\n"

{- | The judgement the parent's latest child review run derived at
@triage@, read from the child's log: none with no child review, or before
the latest one judged.
-}
childJudgement :: (Log :> es) => RunId -> Eff es (Either Failure (Maybe Picks))
childJudgement parent = do
    -- The store lists a run's children oldest first.
    oldestFirst <- Monad.filterM reviews =<< Log.children parent
    case reverse oldestFirst of
        [] -> pure (Right Nothing)
        latest : _ -> fmap (.judgement) <$> replayedRun latest
  where
    reviews child = maybe False (isReview . (.flow)) <$> startedAs child
    isReview = \case
        Reviews _ -> True
        Leads _ -> False

{- | @state report review@: the report of the review run started last on
the PR. One that has not finished prints its report all the same and says
why on stderr, exit 3: a gate tells it from an error. No review run of the
PR is 'NotStored', exit 3 too.
-}
reportReview ::
    (Log :> es) => Artifact.Url -> Review.Format -> Eff es (Either Failure Told)
reportReview pr format =
    Log.latestReviewOf pr >>= \case
        Nothing ->
            pure
                ( Left
                    ( Failure
                        NotStored
                        ("--pr " <> urlText pr)
                        "no review run of this PR is in the run store"
                        (pure reviewInitFix)
                    )
                )
        Just run -> (>>= reportOf run) <$> wholeLog run
  where
    reportOf run events = told run events . snd =<< replayed run events
    told run events state = case Review.reviewReport pr events state of
        Left refusal ->
            Left
                ( Failure
                    Outage
                    ("run " <> runIdText run)
                    ("its finished review does not settle: " <> tshow refusal)
                    (pure ("state dump " <> runIdText run))
                )
        Right report -> Right $ case report.outcome of
            Review.Finished _ _ -> Said (Review.printed format report)
            Review.Unfinished _ ->
                Unfinished
                    (Review.printed format report)
                    ( "state report review: run "
                        <> runIdText run
                        <> " is "
                        <> statusName (Review.statusOf report.outcome)
                        <> " - its review is final once the run finishes\n"
                    )

-- | The run's log replayed, read without the lock.
replayedRun :: (Log :> es) => RunId -> Eff es (Either Failure RunState)
replayedRun run = (>>= fmap snd . replayed run) <$> wholeLog run

-- | The run's whole log, read without the lock: one that does not read, or holds nothing, refuses.
wholeLog :: (Log :> es) => RunId -> Eff es (Either Failure (NonEmpty Envelope))
wholeLog run =
    Log.readUntil run Nothing <&> \case
        Left unread -> Left (unreadRefusal run unread)
        Right Log.Logged {events = []} -> Left (noSuchRun run)
        Right Log.Logged {events = first : rest} -> Right (first :| rest)

{- | The paths a shard the command plans ports from that are not in the
checkout, read before the lock: each, with no checkout here.
-}
portsAbsent ::
    (Git :> es, RoFileSystem :> es) => RunCommand -> Eff es [Finding.Path]
portsAbsent command = case [port | Record (Plain (ShardPlanned shard)) <- [command], port <- shard.ports] of
    [] -> pure []
    ports ->
        Git.toplevel >>= \case
            Left _ -> pure ports
            Right top ->
                Monad.filterM
                    (fmap not . FileSystem.exists . (top </>) . Text.unpack . Finding.pathText)
                    ports

-- | The lines a gap's evidence names: each must be stored, in any run.
evidenceOf :: RunCommand -> [EventRef]
evidenceOf command = [ref | Record (Filing gap) <- [command], OfEvent ref <- gap.evidence]

{- | Whether no run stores the line: no such run, or no line of that seq. A
row this state cannot read is stored all the same.
-}
unstored :: (Log :> es) => EventRef -> Eff es Bool
unstored ref =
    storedLine ref <&> \case
        Left _ -> False
        Right NoSuchRun -> True
        Right NoSuchLine -> True
        Right (StoredLine _) -> False

-- | What a run's line is, looked up by its ref.
data Stored = NoSuchRun | NoSuchLine | StoredLine Envelope

{- | A line of any run as stored, read without the lock and cut at its seq,
so a later line this state cannot read refuses nothing.
-}
storedLine :: (Log :> es) => EventRef -> Eff es (Either Log.Unread Stored)
storedLine ref =
    fmap stored <$> Log.readUntil ref.run (Just (max 1 ref.seq))
  where
    stored logged = case logged.events of
        [] -> NoSuchRun
        events -> maybe NoSuchLine StoredLine (find ((== ref.seq) . (.seq)) events)

{- | @state gap proposed|fixed|wontfix|source <run:seq>@: the gap's status
or source event, appended to the gap's own run under its lock, in any state
the run is in, and in a run the flow's graph has changed under since too,
replayed leniently ('replayedLeniently'). A seq that is no gap, or a gap
closed already, is refused there and logged; a run the store lacks is only
told.
-}
changeGap ::
    (Shell es) => EventRef -> Gap.GapChange -> Eff es (Either Failure Text)
changeGap ref change =
    inRunOf
        replayedLeniently
        ref
        ( case change of
            Gap.Moves move -> GapMoved ref.seq move
            Gap.Sources source -> GapSourced ref.seq source
        )
        (Fold.UnknownGap ref.seq change [])
        ("state resume" `commented` "it names the open gaps, each as run:seq")

{- | @state record user_needed <run:seq> --done@: the need's close,
appended to the need's own run as a gap move is ('inRunOf'), when that run
shares the caller's run tree: the same root run ('rootRun'). The caller's
run is the one 'resumedRun' finds. A run outside that tree, the store lacking
it too, is refused before any append, and only told.
-}
closeNeed ::
    (Shell es) => EventRef -> Maybe NonBlank -> Eff es (Either Failure Text)
closeNeed ref note =
    resumedRun >>= \case
        Left failure -> pure (Left failure)
        Right Nothing -> pure (Left noRun)
        Right (Just caller) ->
            ((==) <$> rootRun caller <*> rootRun ref.run) >>= \case
                False ->
                    replayedRun caller
                        <&> Left . either id (outsideRunTree ref caller . Fold.openNeeds)
                True ->
                    inRunOf
                        replayed
                        ref
                        (UserNeededDone ref.seq note)
                        (Fold.NoOpenNeed ref.seq [])
                        ("state resume" `commented` "it lists what is owed to the user, each as run:seq")

{- | The run a run's tree grows from: its parent's root, else itself. A run
the store lacks, or whose first line this state cannot read, is its own root.
-}
rootRun :: (Log :> es) => RunId -> Eff es RunId
rootRun run =
    startedAs run
        >>= maybe (pure run) rootRun . (>>= parentRun . (.principal))

{- | The event for the line @ref@ names, appended to that line's run under
its lock, as this replays it, whichever run the worktree holds: refused
there and logged as any event is. A run the store lacks is only told, with
the code of @unknown@, what the run would refuse, and @fix@.
-}
inRunOf ::
    (Shell es) =>
    (RunId -> NonEmpty Envelope -> Either Failure (OpenGraph, RunState)) ->
    EventRef ->
    Event ->
    Fold.Refusal ->
    Text ->
    Eff es (Either Failure Text)
inRunOf replaying ref event unknown fix = do
    stamp <- now
    Log.appending
        ref.run
        ( loadedBy
            replaying
            ref.run
            ( \run ->
                Bifunctor.first
                    eventsOnly
                    (record stamp run (repeat Cli) (Right (Plan [event] (const recorded))))
            )
        )
        <&> \case
            NoRun ->
                Left
                    ( Failure
                        BadInput
                        ((refusalCode (FoldRefused unknown)).codeText <> " " <> eventRefText ref)
                        "no such run in the run store"
                        (pure fix)
                    )
            Ran result -> (.text) <$> result

readAt :: (RoFileSystem :> es) => FilePath -> Eff es (AbsPath, Contents)
readAt raw = FileSystem.absolute raw >>= \path -> (path,) <$> FileSystem.readContents path

-- | A file read before the lock, or the refusal logged for one that may not be read.
readable :: (AbsPath, Contents) -> Either Unplanned (AbsPath, ByteString)
readable (path, contents) = case contents of
    Readable bytes -> Right (path, bytes)
    Unreadable -> Left (Refusing (FileUnreadable path))

pathText :: AbsPath -> Text
pathText = Text.pack . absPathText

{- | @state artifact <path|url> --kind <k> [--from <seq>] [--span <seq>]
[--label <l>]... --tier <tier>@: the worktree's run registers a file or a URL. A file is read once, before
the lock, and its digest and blob come from those bytes, in the append that
logs it; a file that may not be read logs a refusal.
-}
registerArtifact ::
    (Shell es) =>
    Location FilePath ->
    Maybe Natural ->
    Maybe SpanId ->
    Set RunLabel ->
    Tier ->
    Eff es (Either Failure Text)
registerArtifact location from by labels tier = do
    named <- traverse readAt location
    fmap (.text) . orNoRun
        <$> appendingOn
            ( \stamp run ->
                withBlobs
                    (readBytes (toList named))
                    ( record
                        stamp
                        run
                        (repeat Cli)
                        ( traverse readable named >>= \found -> unlogged (registerPlan run found from by labels tier)
                        )
                    )
            )

{- | The artifact a location read gives, derived from the run's artifact of
this seq and made by the agent of this span, if any, under these labels, at this tier. A span is any the run
started, open or ended: a lead often registers a report after its hand-back.
-}
registerPlan ::
    Loaded ->
    Location (AbsPath, ByteString) ->
    Maybe Natural ->
    Maybe SpanId ->
    Set RunLabel ->
    Tier ->
    Either Failure Plan
registerPlan run found from by labels tier = do
    for_ from derivable
    for_ by spanned
    Right
        ( Plan
            [ArtifactLogged artifact from by labels tier]
            ( \_ written ->
                printed
                    ( foldMap
                        ( \(n, logged) ->
                            artifactLine run.state.run n logged
                                <> "show: state artifact show "
                                <> numberedText run.state.run n
                                <> "\n"
                        )
                        (artifactsWritten written)
                    )
            )
        )
  where
    artifact = case found of
        AtUrl kind uri -> Url kind uri
        AtPath kind (path, bytes) -> File (register kind path bytes).file
    derivable n
        | n `elem` map fst (artifactsOf run.logged) = Right ()
        | otherwise =
            Left
                ( Failure
                    BadInput
                    ("--from " <> tshow n)
                    ("line " <> tshow n <> " of run " <> runIdText run.state.run <> " is no artifact")
                    ( pure
                        ( "state artifact <path|url> --kind <k> "
                            <> tierChoice
                            <> " --from <the seq state artifact printed>"
                        )
                    )
                )
    spanned span'
        | span' `elem` map fst (spansOf run.logged) = Right ()
        | otherwise =
            Left
                ( Failure
                    BadInput
                    ("--span " <> tshow span'.spanSeq)
                    ( "line "
                        <> tshow span'.spanSeq
                        <> " of run "
                        <> runIdText run.state.run
                        <> " starts no span"
                    )
                    ( pure
                        ( "state artifact <path|url> --kind <k> "
                            <> tierChoice
                            <> " --span <the seq of the agent's span_started>"
                        )
                    )
                )

{- | @artifact 7f3a:14 plan sha256:3b9c... 14212 bytes, content stored@, or
@path only@ when its bytes are not kept; a URL's names the URL instead.
-}
artifactLine :: RunId -> Natural -> Artifact -> Text
artifactLine run n artifact =
    "artifact " <> numberedText run n <> " " <> case artifact of
        File file ->
            fileKindText file.kind
                <> " "
                <> digestText file.ref.sha256
                <> " "
                <> tshow file.ref.size.bytes
                <> " bytes, "
                <> (if snapshotted file.kind file.ref.size then "content stored" else "path only")
                <> "\n"
        Url kind uri -> urlKindText kind <> " " <> uriText uri <> "\n"

-- | The artifacts these lines log, each with its seq.
artifactsWritten :: [Written] -> [(Natural, Artifact)]
artifactsWritten written = artifactsOf [w.envelope | w <- written]

{- | The append of these lines and the blobs of the files they register,
from the bytes read before the lock: a refusal registers none.
-}
withBlobs :: [ByteString] -> ([Envelope], a) -> (Appending, a)
withBlobs bytesRead (new, result) =
    (Appending new (blobsOf bytesRead (map snd (artifactsOf new))), result)

{- | What the one re-snapshot step reads before the lock: the files the run
registered, to register again, and the session transcripts it has yet to
register once.
-}
data Reread = Reread
    { files :: [(FileArtifact, Contents)]
    , transcripts :: [(AbsPath, Contents)]
    }

{- | The newest file of each path the worktree's run registered, of a kind
that keeps its bytes, and each 'unregistered' transcript, each read now:
before the lock, as GitHub is. A run that does not load reads none: the
command's own load tells why.
-}
rereadable :: (Shell es) => Eff es Reread
rereadable =
    onRun
        ( \_ run ->
            ( []
            , Right
                ( keptFiles run.logged
                , unregistered run
                )
            )
        )
        >>= \case
            Ran (Right (files, transcripts)) ->
                Reread
                    <$> traverse (\file -> (file,) <$> FileSystem.readContents file.ref.path) files
                    <*> traverse (\path -> (path,) <$> FileSystem.readContents path) transcripts
            Ran (Left _) -> pure (Reread [] [])
            NoRun -> pure (Reread [] [])

-- | The newest file of each path these lines registered, of a kind that keeps its bytes.
keptFiles :: (Foldable t) => t Envelope -> [FileArtifact]
keptFiles logged =
    [ file
    | (_, file) <- Map.elems (newest (artifactsOf logged))
    , keepsContent file.kind
    ]

{- | The transcripts the run's sessions name that no artifact of the run
names yet: each is registered once, the first time it is read (S9).
-}
unregistered :: Loaded -> [AbsPath]
unregistered run =
    Set.toList
        ( Set.fromList
            [ path
            | line <- toList run.logged
            , SessionStarted session <- [line.event]
            , Just path <- [session.transcript]
            , Map.notMember path (newest (artifactsOf run.logged))
            ]
        )

{- | The files to register again, from those read before the lock: each whose
bytes changed, derived from the newest artifact of its path, and the paths
that could not be read, skipped; and each transcript read that is still
'unregistered', by path and digest alone. A file registered again since it
was read waits for the next handover or end (#552 ruling 5). A transcript
not yet readable is no skip: it waits for the next one.
-}
resnapshotOf :: Loaded -> Reread -> ([Event], [AbsPath])
resnapshotOf run again =
    ( [ ArtifactLogged
            (File fresh.file)
            (Just from)
            Nothing
            (labelsAt from)
            (tierAt from)
      | fresh <- snapshots
      , Just (from, _) <- [Map.lookup fresh.file.ref.path latest]
      ]
        <> [ ArtifactLogged
                (File (register Transcript path bytes).file)
                Nothing
                Nothing
                mempty
                Archive
           | (path, Readable bytes) <- again.transcripts
           , path `elem` unregistered run
           ]
    , skipped
    )
  where
    latest = newest (artifactsOf run.logged)
    source n = filter ((== n) . (.seq)) (toList run.logged)
    -- A snapshot keeps the labels of the one it derives from.
    labelsAt n = foldMap (Event.labelsOf . (.event)) (source n)
    {- And its tier: the latest the run gave it, else, as a voided source
    has none in the run's state, the one it was logged at. -}
    tierAt n =
        fromMaybe
            Useful
            ( Map.lookup n run.state.tiers
                <|> listToMaybe
                    [tier | line <- source n, ArtifactLogged _ _ _ _ tier <- [line.event]]
            )
    (snapshots, skipped) =
        resnapshot
            [ (file, contents)
            | (file, contents) <- again.files
            , (snd <$> Map.lookup file.ref.path latest) == Just file
            ]

-- | The bytes of the files read that could be read.
readBytes :: [(a, Contents)] -> [ByteString]
readBytes files = [bytes | (_, Readable bytes) <- files]

{- | 'record' with the blobs of the files it registers, its plan
'resnapshotting' first, from the files read before the lock.
-}
ending ::
    Reread ->
    [ByteString] ->
    Stamp ->
    Loaded ->
    Either Unplanned Plan ->
    (Appending, Either Failure Output)
ending again bytesRead stamp run plan =
    recordedWithBlobs
        again
        bytesRead
        stamp
        run
        (resnapshotted stamp again run <$> plan)

-- | 'record' with the blobs of the files it registers, from the files read before the lock.
recordedWithBlobs ::
    Reread ->
    [ByteString] ->
    Stamp ->
    Loaded ->
    Either Unplanned Plan ->
    (Appending, Either Failure Output)
recordedWithBlobs again bytesRead stamp run =
    withBlobs (bytesRead <> readBytes again.files) . record stamp run (repeat Cli)

-- | The plan, its events 'resnapshotting' first, saying the files skipped first.
resnapshotted :: Stamp -> Reread -> Loaded -> Plan -> Plan
resnapshotted stamp again run planned =
    let (events, skipped) = resnapshotting stamp again run planned.events
     in Plan events (\after written -> printed skipped <> planned.say after written)

{- | The events a command writes, the run's changed files registered again,
and its sessions' new transcripts registered, ahead of them when they hand the run over or end it, as it leaves its flow
or stops (R8); and the lines naming the files skipped. 'ArtifactLogged'
moves no run, so whether the events end it does not depend on them. Only
the writes an agent asks for run it: @state next@, a hook and 'handedUp'
read no file, so a flow they end re-snapshots none (a known gap).
-}
resnapshotting ::
    Stamp -> Reread -> Loaded -> [Event] -> ([Event], Text)
resnapshotting stamp again run events
    | handsOver || ends =
        let (snapshots, skipped) = resnapshotOf run again
         in (snapshots <> events, foldMap skippedLine skipped)
    | otherwise = (events, "")
  where
    handsOver = not (null [() | HandedOver _ <- events])
    ends = case commit stamp run (map (Cli,) events) of
        Right (_, after) -> not (Fold.over run.state) && Fold.over after.state
        Left _ -> False
    skippedLine path =
        "skipped " <> pathText path <> ": gone or unreadable, its last snapshot kept\n"

{- | @state handover@: the worktree's run handed over to a fresh agent. Each
registered file whose bytes changed is registered again first, in the same
append; one gone or unreadable is skipped and named, and never refuses the
handover (R7). A packet that lacks what a fresh agent needs ('missingOf') is
refused first, one fix line per item. A context handover not yet reviewed is
refused last, showing the index its successor would load ('unreviewed').
-}
handOver ::
    (Shell es) => Steps -> Handover -> Review -> Eff es (Either Failure Text)
handOver steps handover review = do
    again <- rereadable
    (beside, rows) <- besideHere
    launcher <- relayLauncher
    appendingOn
        ( \stamp run ->
            goneAlong run handover.reason $
                let said after written =
                        foldMap (uncurry (artifactLine run.state.run)) (artifactsWritten written)
                            <> foldMap
                                (\w -> "handover " <> numberedText run.state.run w.envelope.seq <> "\n")
                                [w | w <- written, HandedOver _ <- [w.envelope.event]]
                            <> handedOverAdvice
                                after.run
                                after.start
                                ( relayEnding
                                    launcher
                                    after
                                    (keptEvents run <> map (.envelope.event) written)
                                )
                                handover.reason
                    drain = drainOf steps run.state
                    draining = Relay.draining (keptEvents run)
                    -- The drain finished only once no agent is at work, whatever the reason.
                    drained =
                        [ SelfResumed DrainFinished
                        | draining
                        , Relay.Drained <- [drain]
                        ]
                    -- Computed once: the review shows the log these events make, and the accept appends them.
                    plan =
                        resnapshotted
                            stamp
                            again
                            run
                            ( Plan
                                (drained <> [HandedOver handover])
                                (\after written -> printed (said after written))
                            )
                 in case (missingOf run.state run.logged, handover.reason, drain, draining, review) of
                        -- A fresh session would lose the agents at work: the run drains first (#649).
                        ([], Event.Context, Relay.Busy agents, True, _) ->
                            (eventsOnly [], Left (drainsWhileAtWork run.state agents))
                        -- Called before the warn limit: no drain to finish, the lead leads on.
                        ([], Event.Context, Relay.Busy agents, False, _) ->
                            (eventsOnly [], Left (leadsWhileAtWork agents))
                        -- No Refused event, as for 'incomplete'. A handover the fold
                        -- refuses is refused as the accept does, logged.
                        ([], Event.Context, _, _, Unreviewed fix)
                            | Right (written, after) <- commit stamp run (map (Cli,) plan.events) ->
                                ( eventsOnly []
                                , Left
                                    ( unreviewed
                                        (reviewIndex beside rows (readBytes again.files) written after)
                                        fix
                                    )
                                )
                        ([], _, _, _, _) -> recordedWithBlobs again [] stamp run (Right plan)
                        -- No Refused event: the check guards no edge of the run's flow,
                        -- so the log has nothing to warn of; the agent fills and reruns.
                        (missing : more, _, _, _, _) -> (eventsOnly [], Left (incomplete (missing :| more)))
        )
        >>= \case
            NoRun -> pure (Left noRun)
            Ran (Left failure) -> pure (Left failure)
            Ran (Right (text, gone)) -> Right . (text <>) <$> maybe (pure "") goneUp gone

{- | A handover's output, and the parent it tells the run's agent is gone:
only a tasked child's parent counts its agent at work, and no child's
handover starts a successor, so its parent resumes it whatever the reason.
-}
goneAlong ::
    Loaded ->
    Event.HandoverReason ->
    (Appending, Either Failure Output) ->
    (Appending, Either Failure (Text, Maybe GoneUp))
goneAlong run reason (new, result) =
    (new, (\out -> (out.text, goneUpOf =<< handoverSeq)) <$> result)
  where
    handoverSeq = listToMaybe [e.seq | e <- new.events, HandedOver _ <- [e.event]]
    goneUpOf at = case run.state.start.principal of
        ByRole parent _ _ -> case parent.link of
            InFan (Tasked _) -> Just (GoneUp parent.run run.state.run at reason)
            InFan Untasked -> Nothing
            Direct -> Nothing
        ByUser _ -> Nothing
        ByCaller _ -> Nothing

-- | A tasked child's handover on its way up: its parent, the child, its handover's line and reason.
data GoneUp = GoneUp
    { parent :: RunId
    , child :: RunId
    , at :: Natural
    , reason :: Event.HandoverReason
    }

{- | The child's agent gone, appended to its parent's log under the parent's
lock by an id hashed from the child's run and its handover's line: the same
handover is appended once. A refusal or an outage does not fail the
handover; the child prints the lead's fix, as nothing in the parent would
notice the agent gone.
-}
goneUp :: (Shell es) => GoneUp -> Eff es Text
goneUp up =
    try (onLog append up.parent) <&> \case
        Right (Right ()) -> handback
        Right (Left failure) -> handback <> told (failure.what <> " - " <> failure.why)
        Left (e :: IOException) -> handback <> told (tshow e)
  where
    handback =
        "hand back these lines as written: your parent resumes the task with a fresh agent\n"
            <> Handback.handoverHandback up.child up.reason
    source = Hook (digestOf [runIdText up.child, tshow up.at, "gone"])
    append stamp run
        | loggedAlready run.logged [source] = ([], Right ())
        | otherwise =
            case record
                stamp
                run
                [source]
                (Right (Plan [Gone up.child (Event.HandoverBy up.reason)] mempty)) of
                -- The child tells its refusal; the parent's log does not keep it.
                (_, Left failure) -> ([], Left failure)
                (written, Right _) -> (written, Right ())
    told why =
        "parent: "
            <> why
            <> "\nfix: hand back the lines above, with this line for your lead to run: "
            <> recordGone up.child
            <> "\n"

{- | The index a context handover shows before it is taken: the packet's
tiers over the log with the handover's own events written, from what was
read before the lock, so it is what the successor loads. A file registered
again prints the bytes just read.
-}
reviewIndex :: Beside -> [Text] -> [ByteString] -> [Written] -> Loaded -> Text
reviewIndex beside rows bytesRead written after =
    Text.unlines
        ( Resume.tieredIndex
            ( packetInput
                (Beside beside.notesDirs (beside.blobs <> blobsByKey bytesRead))
                (rows <> map (Log.dumpedRow . (.envelope)) written)
                after.state
                after.logged
            )
        )

{- | A context handover refused until its caller saw the index its successor
loads, shown above the fix: exit 2. The fix is its own command line, with
@--reviewed@. The first line says the run is not handed over yet: the index
holds a @handover <ref>@ line, which a lead that read no further took for
the handover itself.
-}
unreviewed :: Text -> Text -> Failure
unreviewed index fix =
    Showing
        { exit = BadInput
        , what =
            "not handed over yet: review the index below, which your successor loads, then run the fix line, with --reviewed"
        , why =
            "promote what it must read and demote what went stale, with state retier <seq> --tier <tier>, then hand over"
        , shown = index
        , fixes = pure fix
        }

{- | What a handover says to run next. A context handover whose launcher
starts the successor ends with the launch line @state next@ prints, so the
lead runs it with no second call: a lead under @-p@ skipped that call (live
run 11). Without a launcher it ends with 'nextLine', not a @resume with:@
line: that misled a predecessor into taking its own run over. A user's handover
leaves the session leading, so it names the init a fresh agent runs.
-}
handedOverAdvice ::
    RunId -> Start -> Relay.Ending -> Event.HandoverReason -> Text
handedOverAdvice run start ending' = \case
    Event.Context -> case ending' of
        Relay.Launches _ -> deliver Nothing start (Advice.handedOn ending') <> "\n"
        Relay.UserResumes _ -> nextLine
        Relay.EndsByHand -> nextLine
    Event.User -> resumeLine
    Event.Crash -> resumeLine
  where
    resumeLine = "resume with: " <> resumeInit run <> "\n"

{- | A context handover refused in handover mode while agents are at work:
exit 2. The lead spawns only what its drain owes ('Relay.drainRule') and
hands over once they hand back, or releases each agent that ended without a
hand-back: a worker's no hook recorded, a child's.
-}
drainsWhileAtWork :: RunState -> NonEmpty Relay.AtWork -> Failure
drainsWhileAtWork state agents =
    stillAtWork
        "a fresh session would lose them, so the run drains first"
        ( "you are in handover mode: "
            <> Relay.drainRule
            <> "; rerun state handover once these agents hand back: "
            <> agentsNamed agents
        )
        (concatMap released agents)
  where
    released = \case
        Relay.WorkerAtWork worker ->
            [ failedHandback
                (strictness state.start)
                (failedPipe (Advice.workerHandback worker))
            ]
        Relay.ChildLeadAtWork task ->
            [ recordGone child.child.run
            | Just child <- [Work.runningOn Task.kind task (Fold.taskFan state task)]
            ]

{- | A context handover refused before the context guard's warning, while
agents are at work: exit 2. Nothing drains yet, so the lead leads on.
-}
leadsWhileAtWork :: NonEmpty Relay.AtWork -> Failure
leadsWhileAtWork agents =
    stillAtWork
        "a fresh session would lose them, and the context is under its handover limit"
        ( "hand over only at the context guard's warning; keep leading. At work: "
            <> agentsNamed agents
        )
        []

-- | A context handover refused while agents are at work, why so, the @state next@ its fix runs first, then these.
stillAtWork :: Text -> Text -> [Text] -> Failure
stillAtWork why prose more =
    Showing
        { exit = BadInput
        , what = "agents are at work"
        , why = why
        , shown = ""
        , fixes = ("state next" `commented` prose) :| more
        }

agentsNamed :: NonEmpty Relay.AtWork -> Text
agentsNamed = Text.intercalate ", " . map Advice.atWorkName . toList

{- | @state relay successor@: whether a successor session may take the
worktree's run on ("State.Protocol.Relay"), and the launch or refusal
logged. A refusal exits 2, as does a run with no handover left to relay.
A launch names the directory the successor starts in ('successorDir').
-}
relaySuccessor ::
    (Shell es) => Steps -> Successor -> Eff es (Either Failure Text)
relaySuccessor steps successor = do
    ran <-
        onRun
            ( \stamp run ->
                let events = keptEvents run
                    decided = Relay.relay (Fold.standingOf run.state) (drainOf steps run.state) events
                 in case commit
                        stamp
                        run
                        [(Cli, SelfResumed step) | step <- Relay.relayLogged successor decided events] of
                        Left refusal -> ([], Left (explainIn run.g run.state refusal))
                        Right (written, _) ->
                            ( map (.envelope) written
                            , (,) (Relay.origin events, worktreeOf run.state.start run.logged)
                                <$> relayOutcome run.state.run decided
                            )
            )
    case orNoRun ran of
        Left failure -> pure (Left failure)
        Right ((origin, worktree), text) ->
            Right . (text <>) . successorDirLine <$> successorDir origin worktree
  where
    successorDirLine dir = "successor dir: " <> pathText dir <> "\n"

{- | The directory a successor starts in: the run's origin, where its lead
was launched, while it is a worktree; else the run's worktree, as for a run
that names no origin or one whose origin was removed.
-}
successorDir ::
    (Git :> es, RoFileSystem :> es) => Maybe AbsPath -> AbsPath -> Eff es AbsPath
successorDir origin worktree = case origin of
    Nothing -> pure worktree
    Just dir -> isWorktree dir <&> \standing -> if standing then dir else worktree

-- | What @state relay successor@ prints, or why it refuses.
relayOutcome :: RunId -> Relay.Relay -> Either Failure Text
relayOutcome run = \case
    Relay.Relay n ->
        Right
            ( "relay: restart "
                <> tshow n
                <> " of run "
                <> runIdText run
                <> "\nresume with: "
                <> resumeInit run
                <> "\n"
            )
    Relay.NothingToRelay ->
        Left
            ( Failure
                BadInput
                ("no handover to relay in run " <> runIdText run)
                "a successor starts once per handover"
                ( pure
                    "state handover --reason context --summary \"<s>\" --next \"<step>\", then rerun"
                )
            )
    Relay.Refuse why ->
        Left
            ( uncurry
                (Failure BadInput ("no successor for run " <> runIdText run))
                (refusalOf why)
            )
  where
    refusalOf = \case
        StoppedRun ->
            ( "the run is stopped (state stop)"
            , pure ("the user resumes it by hand, if at all: " <> reopenInit run "\"<why>\"")
            )
        FinishedRun -> ("the run finished", pure "nothing to resume")
        AgentsAtWork ->
            ( "agents are at work: a fresh session would lose them"
            , pure "wait for their hand-backs, record them, then rerun"
            )
        RestartCap ->
            ( "the run restarted " <> tshow Relay.maxRestarts <> " times, the most it relays"
            , pure ("ask the user: they resume it by hand with " <> resumeInit run)
            )

-- | @state relay ended@: the predecessor session ended, logged once per successor launched.
relayEnded :: (Shell es) => Eff es (Either Failure Text)
relayEnded =
    orNoRun
        <$> onRun
            ( \stamp run ->
                case commit
                    stamp
                    run
                    [ (Cli, SelfResumed step)
                    | step <- Relay.predecessorEnded (keptEvents run)
                    ] of
                    Left refusal -> ([], Left (explainIn run.g run.state refusal))
                    Right ([], _) ->
                        ( []
                        , Right
                            "no successor launched since the last predecessor ended: nothing recorded\n"
                        )
                    Right (written, _) -> (map (.envelope) written, Right (recordedLines written))
            )

{- | @state wake arm|ended|check@, on the run 'resumedRun' names: the
session's, else the worktree's. Arming logs @wake_armed@ in a live run; a run
over, or none, needs no sleeper and logs nothing. @ended@ logs nothing, as a
sleeper polls it: it names the span 'Wake.childEnded' finds, else exits 1. A
check logs its @wake_checked@ in any run, and wakes the lead when 'Wake.wake'
says so.
-}
wake :: (Shell es) => WakeStep -> Eff es (Either Failure Told)
wake step =
    resumedRun >>= \case
        Left failure -> pure (Left failure)
        Right Nothing -> pure (Right (Unwatched "no run here: no lead to wake\n"))
        Right (Just found) ->
            onRunLog act found <&> \case
                NoRun ->
                    Right
                        (Unwatched ("run " <> runIdText found <> " logged nothing: no lead to wake\n"))
                Ran result -> result
  where
    act stamp run = case step of
        Arm -> case Fold.standingOf run.state of
            Fold.RunActive -> logged stamp run (Observation.WakeArmed (quietOf stallAfter)) Said
            Fold.RunStopped _ -> ([], Right (Unwatched (ended run "is stopped")))
            Fold.RunFinished -> ([], Right (Unwatched (ended run "finished")))
        Poll ->
            ( []
            , Right $ case Wake.childEnded run.logged of
                Just (SpanId spanSeq) ->
                    Said ("span " <> tshow spanSeq <> " ended since the wake armed\n")
                Nothing ->
                    Unwatched
                        ( "run "
                            <> runIdText run.state.run
                            <> ": no span the lead spawned ended since the wake armed\n"
                        )
            )
        Check ->
            let quiet = quietOf (Wake.quietFor stamp.ts run.logged)
                decision =
                    Wake.wake
                        stamp.ts
                        stallAfter
                        ( Wake.WakeInputs
                            (Fold.standingOf run.state)
                            (Advice.waitedOn run.state)
                            run.logged
                        )
             in logged stamp run (Observation.WakeChecked decision quiet) $ \line ->
                    case decision of
                        Observation.Woke reason -> Woken (Wake.reminder quiet reason <> "\n")
                        Observation.Slept _ -> Said line
    logged stamp run observation told =
        case commit stamp run [(Cli, Observed observation)] of
            Left refusal -> ([], Left (explainIn run.g run.state refusal))
            Right (written, _) ->
                ( map (.envelope) written
                , Right (told (Observation.observationLine observation <> "\n"))
                )
    ended run how = "run " <> runIdText run.state.run <> " " <> how <> ": no lead to wake\n"
    quietOf = Observation.Quiet . floor

-- | A handover refused for what its packet lacks: exit 2, a fix line per item.
incomplete :: NonEmpty Missing -> Failure
incomplete missing =
    Showing
        { exit = BadInput
        , what =
            "the packet lacks "
                <> Text.intercalate " and " (toList (missingName <$> missing))
        , why = "a fresh agent resumes from the packet alone"
        , shown = ""
        , fixes = missingFix <$> missing
        }
  where
    missingName = \case
        NoGoal -> "the run's goal"
        NoPlan _ -> "the plan file"

{- | @state artifact show <run:seq>@: the stored bytes of a file artifact,
once the store checked they hash to its key, or a URL artifact's URL. A file
whose bytes were not stored exits 3 and a line that is no artifact 4
(#552's Appendix B E). The bytes go out as stored, in no encoding.
-}
showArtifact :: (Shell es) => EventRef -> Eff es (Either Failure Text)
showArtifact ref =
    storedLine ref
        >>= \case
            Left unread -> pure (Left (unreadRefusal ref.run unread))
            Right NoSuchRun -> pure (Left (noArtifact "no such run in the run store"))
            Right NoSuchLine -> pure (Left (noArtifact "the run has no such line"))
            Right (StoredLine line) -> case [artifact | ArtifactLogged artifact _ _ _ _ <- [line.event]] of
                [] -> pure (Left (noArtifact ("it is a " <> eventType line.event <> " line")))
                artifact : _ -> case artifact of
                    Url _ uri -> pure (Right (uriText uri <> "\n"))
                    File file ->
                        Log.blob file.ref.sha256 >>= \case
                            Just (Blob bytes) -> Console.outBytes bytes $> Right ""
                            Nothing ->
                                pure
                                    ( Left
                                        ( Failure
                                            NotStored
                                            (pathText file.ref.path)
                                            ( digestText file.ref.sha256
                                                <> ", its bytes not stored: a transcript, or over the cap"
                                            )
                                            (pure ("read the file at " <> pathText file.ref.path))
                                        )
                                    )
  where
    noArtifact why =
        Failure
            NotAnArtifact
            ("artifact " <> eventRefText ref)
            why
            (pure "state resume")

{- | @state tasks@: the worktree's run's reviewers, then a line per child
run in the store, with how long ago it last logged an event. Only a child
whose agent ended with no hand-back gets resume advice: the store links no
other's agent to its run.
-}
tasks :: (Shell es) => Eff es (Either Failure Text)
tasks = do
    time <- Clock.now
    onRun (\_ run -> ([], Right run.state)) >>= \case
        NoRun -> pure (Left noRun)
        Ran (Left failure) -> pure (Left failure)
        Ran (Right state) -> do
            children <- Log.children state.run
            lines' <- traverse (childLine time state.start) children
            pure
                ( Right
                    ( Text.unlines
                        ( ("notes " <> Text.pack state.start.notes)
                            : map ("reviewer " <>) (View.reviewerLines state)
                                <> lines'
                        )
                    )
                )
  where
    childLine time start child =
        either (\failure -> "child " <> runIdText child <> ": " <> failure.why) id
            <$> onLog
                ( \_ run ->
                    ( []
                    , Right
                        (childText start (View.minutesSince time (NonEmpty.last run.logged).ts) run.state)
                    )
                )
                child
    childText start since child =
        let at = stateNameText (askedAt child) <> ", last event " <> since <> " ago"
            line =
                "child "
                    <> runIdText child.run
                    <> " "
                    <> Codec.flowText (runFlowName child.start.flow)
         in case (Fold.over child, child.agentEnded) of
                (True, _) -> line <> " over at " <> at
                (False, Nothing) -> line <> " at " <> at
                (False, Just _) ->
                    line
                        <> " stopped, no hand-back at "
                        <> at
                        <> "\n  "
                        <> deliver
                            Nothing
                            start
                            ( Advice.resumeFresh
                                child.run
                                "stopped, no hand-back"
                                (Role.role (runFlowName child.start.flow)).name
                                ("from its notes " <> Text.pack child.start.notes)
                            )

{- | @state dump <run>@: the run's rows as stored, one JSON Lines line each in
seq order, read in one statement without the lock. A row of any type or
version prints, so dump never fails on a row.
-}
dump :: (Log :> es) => RunId -> Eff es (Either Failure Text)
dump run =
    Log.rows run <&> \case
        [] -> Left (noSuchRun run)
        lines' -> Right (dumpText lines')

-- | The rows as @state dump@ prints them: one line each.
dumpText :: [Text] -> Text
dumpText = foldMap (<> "\n")

noSuchRun :: RunId -> Failure
noSuchRun run =
    Failure
        BadInput
        ("run " <> runIdText run)
        "no such run in the run store"
        (pure "state show names the worktree's run")

{- | @state resume [<run>] [--until <seq>]@: the packet a fresh agent takes
the run up from ("State.Cli.Resume"), of the run named, else the run the
session (@STATE_SESSION@) is bound to, else the worktree's. Read in one
statement without the lock, and cut at @--until@ before any line is read: a
line this state cannot read refuses the packet only when the cut keeps it.
Each child run's notes dir is read from its first line alone, so a child's
unreadable line refuses nothing here.
-}
resumePacket ::
    (Shell es) => Maybe RunId -> Maybe Until -> Eff es (Either Failure Text)
resumePacket named k =
    maybe resumedRun (pure . Right . Just) named >>= \case
        Left failure -> pure (Left failure)
        Right Nothing -> pure (Left noRun)
        Right (Just run) ->
            Log.readUntil run ((.seq) <$> k) >>= \case
                Left unread -> pure (Left (unreadRefusal run unread))
                Right Log.Logged {events = []} -> pure (Left (noSuchRun run))
                Right Log.Logged {events = first : rest} -> case replayed run (first :| rest) of
                    Left failure -> pure (Left failure)
                    Right (_, state) -> do
                        let logged = first :| rest
                        beside <- besideOf state logged
                        dumped <- maybe id (take . fromIntegral . (.seq)) k <$> Log.rows run
                        pure (Right (Resume.packet (packetInput beside dumped state logged)))

{- | What a packet reads beside its log: each child run's notes dir, from its
first line, and the stored bytes of the core files, under their keys.
-}
data Beside = Beside {notesDirs :: Map RunId FilePath, blobs :: Map Sha256 Blob}

besideOf :: (Shell es) => RunState -> NonEmpty Envelope -> Eff es Beside
besideOf state logged = do
    notesDirs <-
        found
            (\child -> fmap ((child,) . (.notes)) <$> startedAs child)
            [c.child.run | fan <- Map.elems state.fans, c <- fan.children]
    blobs <-
        found
            (\(_, file) -> fmap (file.ref.sha256,) <$> Log.blob file.ref.sha256)
            (Resume.coreFiles state logged)
    pure Beside {notesDirs, blobs}
  where
    found read' = fmap (Map.fromList . catMaybes) . traverse read'

{- | 'besideOf' the worktree's run, and its rows as @state dump@ prints them,
read before the lock: none with no run, whose handover the lock refuses.
-}
besideHere :: (Shell es) => Eff es (Beside, [Text])
besideHere =
    onRun (\_ run -> ([], Right run)) >>= \case
        Ran (Right run) ->
            (,) <$> besideOf run.state run.logged <*> Log.rows run.state.run
        Ran (Left _) -> pure (Beside mempty mempty, [])
        NoRun -> pure (Beside mempty mempty, [])

{- | The packet's input over this log and these rows: each core file prints
the bytes stored under its key, if read.
-}
packetInput :: Beside -> [Text] -> RunState -> NonEmpty Envelope -> Resume.Input
packetInput beside rows state logged =
    Resume.Input
        { state
        , logged
        , notesDirs = beside.notesDirs
        , bodies =
            Map.fromList
                [ (n, blob)
                | (n, file) <- Resume.coreFiles state logged
                , Just blob <- [Map.lookup file.ref.sha256 beside.blobs]
                ]
        , logBytes = Packet.utf8Bytes (dumpText rows)
        }

-- | The run the session is bound to, else the worktree's run, if any.
resumedRun :: (Shell es) => Eff es (Either Failure (Maybe RunId))
resumedRun =
    stateSession
        >>= (`slotFor` Main)
        >>= slotBinding
        >>= \case
            Just run -> pure (Right (Just run))
            Nothing -> worktreeHere >>= traverse runAt

-- | What a command appends, and what it prints from the state reached and the lines written.
data Plan = Plan {events :: [Event], say :: RunState -> [Written] -> Output}

-- | What a command prints, the hand-back it delivers, and the answer it writes down, if any.
data Output = Output {text :: Text, handback :: Maybe Text, down :: Maybe Down}

instance Semigroup Output where
    Output a first firstDown <> Output b second secondDown = Output (a <> b) (first <|> second) (firstDown <|> secondDown)

instance Monoid Output where
    mempty = Output "" Nothing Nothing

-- | Text that delivers no hand-back.
printed :: Text -> Output
printed text = Output text Nothing Nothing

-- | The line naming the question a command asked.
askedLine :: Question -> Output
askedLine question = printed ("asked " <> qidText question.qid <> "\n")

{- | The answer to the question, written down to the child that asked it, if
one did: the asker read before the answer closed it, the answer after.
-}
writtenDown :: RunState -> RunState -> QId -> Output
writtenDown before after qid = Output "" Nothing (downOf before after qid)

-- | A line per event written, then the command to run next, delivering no hand-back.
recorded :: [Written] -> Output
recorded written = printed (recordedLines written <> nextLine)

{- | An epic's row once it moved, then what comes next: an epic opened
comes before the breakdown that builds on it; one made ready lists its
tasks, as its PR holds their work.
-}
epicMoved :: RunState -> EpicName -> EpicMove -> Text
epicMoved after epic move =
    foldMap
        (\found -> "epic " <> epicRow epic found <> "\n")
        (Map.lookup epic after.epics)
        <> case move of
            Opens _ _ ->
                "next: state task add <id> <title> --base on_epic:"
                    <> epicNameText epic
                    <> " --branch <branch> --fuel <fuel>, once per task built on it\n"
            Readies _ -> "tasks on it: " <> onIt <> "\n" <> nextLine
            Merges -> nextLine
  where
    onIt = case [ taskIdText task.id
                | fan <- Map.elems after.fans
                , task <- Work.nodesOf Task.kind fan
                , task.base == OnEpic epic
                ] of
        [] -> "none"
        ids -> Text.unwords ids

{- | What a recording prints: a task's head as its row, @task t4 head
<sha>@; a requirement's edit, where the requirement stands after it, then
a line per event it wrote; any other, a line per event it wrote. Then the
command to run next.
-}
recordedAs :: RunState -> Recording -> [Written] -> Output
recordedAs after recording written = case recording of
    HeadOf task sha ->
        printed
            ("task " <> taskIdText task <> " head " <> Codec.shaText sha <> "\n" <> nextLine)
    Plain _ -> requirementsEdited after written <> recorded written
    AddsRequirement _ -> requirementsEdited after written <> recorded written
    Judging _ _ -> recorded written
    JoinsFix _ -> recorded written
    Triaging {} -> recorded written
    Picking {} -> recorded written
    AtHead _ -> recorded written
    NamesFile {} -> recorded written
    Filing _ -> recorded written
    OnTask _ _ -> recorded written
    OnChild _ _ -> recorded written
    AddsTask _ -> recorded written
    ChangesTask _ _ -> recorded written
    OnTasks _ _ -> recorded written
    NeedDone _ _ -> recorded written
    MovesTask _ _ -> recorded written
    AddsSlice {} -> recorded written
    ChangesSlice {} -> recorded written
    MovesSlice _ _ -> recorded written

{- | Each requirement these lines edit, as it stands after them: @R1 (v2):
<text>@ or @R1 dropped@, so the lead learns the id an add took.
-}
requirementsEdited :: RunState -> [Written] -> Output
requirementsEdited after written =
    printed
        ( foldMap
            (foldMap (<> "\n") . Requirement.statusLine after.requirements)
            ( concat
                [ [rid | RequirementAdded rid _ <- [event]]
                    <> [rid | RequirementChanged rid _ <- [event]]
                    <> [rid | RequirementDropped rid <- [event]]
                | event <- map (.envelope.event) written
                ]
            )
        )

-- | What every write that prints no advice of its own says to run next.
nextLine :: Text
nextLine = "next: state next\n"

-- | A slice's move that holds already, recorded by the hook and the lead both: it logs nothing.
sliceAlready :: SliceId -> SliceMove -> Plan
sliceAlready slice move = heldAlready (Slice.sliceText slice <> " " <> sliceMoveText move)

-- | A move, spelled so, that holds already: nothing is logged, and the lead runs @state next@.
heldAlready :: Text -> Plan
heldAlready move =
    Plan [] (\_ _ -> printed (move <> " already: nothing written\n" <> nextLine))

{- | A reviewer's move that holds already, recorded by a hook and the lead
both: it logs nothing. A hand-back holds once no worker runs: the recorded
one's word may differ from this one's, so it names neither. When the
recorded one was rejected, its reason is given (the slot's latest, from
'ReviewLog.rejected'), and the lead's way on is the retry @state next@ names.
-}
reviewerAlready ::
    Map Review.Slot NonBlank -> Review.Slot -> ReviewerMove -> Plan
reviewerAlready rejected reviewer move = case (move, Map.lookup reviewer rejected) of
    (ReviewerSent, _) -> heldAlready (named "spawned")
    (ReviewerHandedBack _ _, Nothing) -> heldAlready (named "has no worker running, its hand-back recorded")
    (ReviewerHandedBack _ _, Just why) ->
        Plan
            []
            ( \_ _ ->
                printed
                    ( named "has no worker running, its last hand-back rejected: "
                        <> Artifact.nonBlankText why
                        <> "\nspawn the retry state next names, never pipe it again: nothing written\n"
                        <> nextLine
                    )
            )
  where
    named what = "reviewer " <> slotText reviewer <> " " <> what

{- | The findings the lead raises from a concern, read strictly
('findingBlocks'), each naming it, as 'ReviewLog.raiseFrom' places them.
Refused, writing nothing, for blocks that do not all read, and as
'ReviewLog.raiseFrom' refuses.
-}
raisedFrom :: ReviewLog.ReviewLog -> ConcernId -> Text -> Either Unplanned Plan
raisedFrom review cid input = case findingBlocks diffPaths input of
    Left why ->
        Left
            ( Told
                ( Failure
                    BadInput
                    ("the findings of " <> concernIdText cid)
                    why
                    (pure (concernRaiseCommand (concernIdText cid)))
                )
            )
    Right findings -> case ReviewLog.raiseFrom cid findings review of
        Left refusal -> Left (Refusing (FoldRefused (Fold.ReviewRefused refusal)))
        Right raises -> Right (Plan (map (uncurry FindingRaised) raises) (const recorded))
  where
    diffPaths = Set.fromList (map (.path) (ReviewLog.diffFiles review))

{- | Why a @review_plan.done@ planting these reviewers is refused: its plan
of shards breaks a law ('ReviewLog.planHolds'), a review with no parent
has no live requirement to judge, its plants leave more live reviewers
than the cap at the run's Fuel, or a skeptic's cause has no reviewer to
answer for it among the slots planted so far and these plants.
-}
planRefusal ::
    RequirementsAt a -> RunState -> Fold.Plants -> Maybe CommandRefusal
planRefusal reviewing state plants = case ReviewLog.planHolds state.review of
    Left broken -> Just (FoldRefused (Fold.ReviewRefused broken))
    Right ()
        | OwnLog <- reviewing
        , null (Requirement.live state.requirements) ->
            Just NoRequirement
        | otherwise ->
            ( (`ReviewersPastCap` plants.shardsFit)
                <$> Reviewer.pastCap (Fold.fuelOf state) plants.events state.reviewers
            )
                <|> ( UnownedCauses
                        <$> nonEmpty
                            ( Cause.unownedCauses
                                (Cause.causes state.review.causes)
                                state.review.owners
                                planted
                            )
                    )
  where
    planted =
        Set.fromList
            ( Reviewer.liveSlots state.reviewers
                <> [Review.placedSlot placed | ReviewerPlanted placed <- plants.events]
            )

-- | A slice's move as @state slice@ spells it, its version after a spawn.
sliceMoveText :: SliceMove -> Text
sliceMoveText = \case
    WorkerSent version -> "spawned v" <> tshow version
    WorkerStopped -> "stopped"
    WorkerEnded version end _ ->
        "handed back v" <> tshow version <> " " <> Codec.sliceEndingText end
    SliceMerged sha _ -> "merged " <> Codec.shaText sha
    WorktreeCut worktree -> "worktree " <> Text.pack (absPathText worktree)

{- | The file a recording reads, read beforehand, which it registers as an
artifact of its kind, and 'nextAsk', the qid of a question the plan asks.
-}
planOf ::
    Steps ->
    Maybe Sha ->
    Maybe (AbsPath, Contents) ->
    -- | A triage's false positives, each beside its file at the reviewed head.
    [ReviewLog.LineAtHead] ->
    [EventRef] ->
    -- | The paths a shard the command plans ports from that the checkout lacks ('portsAbsent').
    [Finding.Path] ->
    -- | Where the run keeps the requirements its review is checked against.
    RequirementsAt ParentReview ->
    -- | For a pick, the latest child review run's judgement.
    Maybe Picks ->
    OpenGraph ->
    RunState ->
    -- | The run's log, voided lines left out.
    [Envelope] ->
    -- | The caller session's place in a handover.
    Relay.Mode ->
    QId ->
    RunCommand ->
    Either Unplanned Plan
planOf steps worktreeHead file atHead unstoredEvidence absent reviewing judged g state kept mode next = \case
    -- A strict run moves by its hooks and edges alone: no hatch, whatever the hook logged before.
    command
        | Just hatch <- strictHatch state.start (OnRun command) ->
            Left (Refusing (StrictHatch hatch))
    Record (Triaging findings concerns _ _)
        | Just refusal <-
            ReviewLog.triageRefusal
                (map fst (Requirement.live reviewed))
                state.review
                findings
                concerns
                atHead ->
            Left (Refusing (TriageRefused refusal))
    -- A review run under a parent reviews the parent's requirements: it edits none of its own.
    Record (AddsRequirement _) | ParentLog _ <- reviewing -> Left (Told parentsRequirements)
    Record (Plain (RequirementChanged _ _))
        | ParentLog _ <- reviewing -> Left (Told parentsRequirements)
    Record (Plain (RequirementDropped _))
        | ParentLog _ <- reviewing -> Left (Told parentsRequirements)
    -- A cause's owner is named at the plan step, whose end checks it against the plants.
    Record (Plain (CauseOwned _ _))
        | not (atStepOf reviewPlanDone state.at) -> Left (Refusing OwnerOutsidePlan)
    -- A review's shards are planned at its plan step, before their reviewers are planted.
    Record (Plain (ShardPlanned _))
        | not (atStepOf reviewPlanDone state.at) -> Left (Refusing ShardOutsidePlan)
    Record (Plain (ShardPlanned shard))
        | Left refusal <- ReviewLog.plannable (`notElem` absent) shard state.review ->
            Left (Refusing (FoldRefused (Fold.ReviewRefused refusal)))
    Record (Plain (ShardDropped _))
        | not (atStepOf reviewPlanDone state.at) -> Left (Refusing ShardOutsidePlan)
    Record (Plain (ShardDropped shard))
        | Map.notMember shard state.review.plan ->
            Right (heldAlready ("shard " <> shardIdText shard <> " dropped"))
    Record (Plain (FileDeferred _ _))
        | not (atStepOf reviewPlanDone state.at) -> Left (Refusing ShardOutsidePlan)
    Record (Plain (FileDeferred path _))
        | Left refusal <- ReviewLog.deferrable path state.review ->
            Left (Refusing (FoldRefused (Fold.ReviewRefused refusal)))
    -- The same merge again: its goal holds, so nothing is logged and voiding the merge undoes it.
    Record (MovesTask task moved)
        | Fold.holdsAlready state task moved ->
            Right
                ( Plan
                    []
                    ( \_ _ ->
                        printed
                            ( "task "
                                <> taskIdText task
                                <> " "
                                <> Codec.taskStateArgs moved
                                <> " already: nothing written\n"
                                <> nextLine
                            )
                    )
                )
    -- A worker's spawn or stop, or a merge, recorded by the hook and the lead both: logged once.
    Record (MovesSlice slice move)
        | let moved = move (Slice.liveVersion state.slices slice)
        , Slice.holds (Fold.fuelOf state) slice moved state.slices ->
            Right (sliceAlready slice moved)
    Record (Plain (ReviewerMoved reviewer move))
        | Reviewer.holds (Fold.fuelOf state) reviewer move state.reviewers ->
            Right (reviewerAlready state.review.rejected reviewer move)
    -- A requirement's edit whose goal holds, so it leaves the requirements as they are: logged never.
    Record (Plain (RequirementChanged rid text))
        | Requirement.changed rid text state.requirements == Right state.requirements ->
            Right
                ( heldAlready
                    ("requirement " <> Requirement.requirementIdText rid <> " at this text")
                )
    Record (Plain (RequirementDropped rid))
        | Requirement.dropped rid state.requirements == Right state.requirements ->
            Right
                (heldAlready ("requirement " <> Requirement.requirementIdText rid <> " dropped"))
    Record recording -> do
        case unstoredEvidence of
            ref : _ -> Left (Refusing (UnknownEvent ref))
            [] -> Right ()
        let (registered, unread) = fileRead recording file
            -- The event's seq: the next, after the file's registration.
            QId _ first = next
            n = first + genericLength registered
        event <-
            unlogged
                ( recordedEvent
                    g
                    state
                    reviewed
                    judged
                    (Fold.touchedSince (Fold.roundOpened g state) kept)
                    worktreeHead
                    n
                    recording
                )
        unlogged (heldInHandover (strictness state.start) mode event)
        -- A strict review plans on research: a loop's enough waits for a READY researcher with facts.
        case (strictness state.start, Fold.unreadyResearch kept event) of
            (Strict, Just loop) -> Left (Refusing (UnreadyResearch loop))
            (Strict, Nothing) -> Right ()
            (Lenient, _) -> Right ()
        -- A review's gather that spent its misses spawns no researcher again: the run stops.
        maybe
            (Right ())
            (Left . Refusing . ResearchSpent)
            (Fold.spentResearch kept event)
        Bifunctor.first (Refusing . FoldRefused) (Fold.skipRefused state n event)
        Bifunctor.first (Refusing . FoldRefused) (Fold.reviewerRefused state event)
        -- The fold checks a run's own requirements as it appends; a parent's, the shell here.
        case reviewing of
            OwnLog -> Right ()
            ParentLog parent ->
                Bifunctor.first
                    (Refusing . FoldRefused)
                    (Fold.reviewHolds parent.requirements state n event)
        maybe (Right ()) (Left . Refusing . SliceJobFixed) (Fold.jobChanged state event)
        -- The groups' cap is the command's: the fold takes any count, so a log under a looser cap replays.
        Bifunctor.first
            (Refusing . FoldRefused)
            (Fold.groupsWithinCap reviewed state n event)
        {- Only a pick the fold takes: the fold refuses, and logs, one
        lacking a verdict. -}
        case ( Fold.reviewHolds reviewed state n event
             , Fold.unmetWithReReviewLeft g state event
             , Fold.fixSlicing g state event
             ) of
            (Right (), rid : more, _) -> Left (Refusing (ReReviewLeft (rid :| more)))
            (Right (), [], Just unfit) -> Left (Refusing (FixSliceRefused unfit))
            (Right (), [], Nothing) -> Right ()
            (Left _, _, _) -> Right ()
        let plants = Fold.plantedBy g state n event
            planted = maybe [] (.events) plants
        -- The plan's laws and cap are the command's: the fold takes any plan, so every log replays.
        maybe (Right ()) (Left . Refusing) (planRefusal reviewing state =<< plants)
        {- The file registered first, then the reviewers the outcome plants,
        then the outcome that names the file: the reviewers' await it leads
        to finds them, or it would pass at once. Only @review_plan.done@
        plants, and its event reads no seq, so @n@ stays the file's next. A
        review's research loop's notes log its researchers' hand-backs as a
        source first, so the gather's end finds it. A triage logs each
        decision first, so the outcome finds every finding decided.
        -}
        Right
            ( Plan
                ( registered
                    <> planted
                    <> Fold.gatheredBy state.review.sources kept n event
                    <> decisionsOf recording
                    <> [event]
                )
                (\after written -> printed unread <> recordedAs after recording written)
            )
    NoteOn topic text labels tier ->
        Right
            ( Plan
                [Noted topic text labels tier]
                ( \_ written ->
                    printed
                        ( foldMap
                            (\w -> "note " <> numberedText state.run w.envelope.seq <> " " <> topic <> "\n")
                            written
                            <> nextLine
                        )
                )
            )
    MoveEpic epic move ->
        Right
            (Plan [EpicMoved epic move] (\after _ -> printed (epicMoved after epic move)))
    RaiseFrom cid findings -> raisedFrom state.review cid findings
    Override target why -> Right (Plan [Overridden target why] (const recorded))
    Void n why -> Right (Plan [Voided n why] (const recorded))
    AskOwn kind how text labels -> do
        unlogged (notOpenYet state Itself text)
        (question, events, line) <-
            Bifunctor.first (Told . notSent kind) (ownAsk state next how kind text labels)
        Right (Plan events (\after _ -> askedLine question <> delivered after line))
    AskFrom kind from text labels ->
        unlogged (notOpenYet state from text) >> do
            let question = Question next kind text
                asking = Asking question (askedAt state) from
            Right
                ( Plan
                    [Asked asking labels]
                    ( \after _ ->
                        askedLine question
                            <> delivered
                                after
                                (deliver Nothing after.start (Triage question (Fold.triaging after asking)))
                    )
                )
    RecordUnknown name -> Left (Told (unknownEvent g state name))
    RuleOn raw raise proposal ->
        open raw >>= \qid ->
            Right
                ( Plan
                    (raised raise qid <> [RuledOn qid proposal])
                    ( \after _ -> printed ("ruled " <> qidText qid <> "\n") <> writtenDown state after qid
                    )
                )
    Retry task retrying why -> unlogged (retryPlan state next task retrying why)
    Forward raw raise ->
        open raw >>= \qid ->
            forwardable state qid
                >> Right
                    ( Plan (raised raise qid <> [Forwarded qid (Ask.deliver state.start.principal)]) $
                        \after _ ->
                            printed ("forwarded " <> qidText qid <> "\n")
                                <> mconcat
                                    [ delivered after (deliver Nothing after.start (AwaitAnswer p.asking.question))
                                    | p <- after.pending
                                    , p.asking.question.qid == qid
                                    ]
                    )
    Answer raw reply by ->
        unlogged (answeredQid state raw) >>= \qid ->
            answerEvents state qid reply by <&> \events ->
                Plan
                    events
                    ( \after _ ->
                        printed ("answered " <> qidText qid <> "\n" <> otherNote after qid)
                            <> writtenDown state after qid
                    )
    Park raw why ->
        open raw >>= \qid ->
            forwardedFirst state qid <&> \forward ->
                Plan
                    (forward <> [QuestionParked qid why])
                    ( \after _ -> printed ("parked " <> qidText qid <> "\n") <> writtenDown state after qid
                    )
    StopRun stop ->
        Right
            ( Plan
                [Event.Stopped stop]
                ( \after _ ->
                    printed "stopped\n"
                        <> delivered after (deliver Nothing after.start (Advice.Stopped stop))
                )
            )
    ShowRun -> Right (Plan [] (\_ _ -> printed (showRun steps g state kept)))
    Pending -> Right (Plan [] (\_ _ -> printed (Text.unlines (pendingLines state))))
    ListRequirements -> Right (Plan [] (\_ _ -> printed (requirementsFile reviewing reviewed)))
    Brief role part -> briefPrinted role part
    BriefSelf -> case Job.briefed (jobsAt steps g state) of
        OneJob (role, part) -> briefPrinted role part
        NoJob -> Left (Told noJob)
        Jobs first second rest ->
            Left
                ( Told
                    ( Failure
                        BadInput
                        "brief --self"
                        ( tshow (2 + length rest)
                            <> " workers of this run are open: the id your prompt names picks yours"
                        )
                        (fmap (uncurry briefCommand) (first :| second : rest))
                    )
                )
  where
    reviewed = reviewRequirements reviewing state
    parentsRequirements =
        Failure
            BadInput
            "a requirement's edit"
            "a review run under a parent run reviews the parent's requirements: it keeps none of its own"
            (pure "state requirement add|change|drop in the parent run's worktree")
    sectionsText = \case
        [] -> "the role runs no step"
        names ->
            "the role's sections are " <> Text.intercalate ", " (map stateNameText names)
    briefPrinted role part = case briefPart steps g state (worktreeOf state.start kept) role part of
        Right text -> Right (Plan [] (\_ _ -> printed text))
        Left refusal -> Left (Told (briefRefused role refusal))
    briefRefused role = \case
        NoTask unknown ->
            Failure
                BadInput
                ("task " <> taskIdText unknown)
                "the breakdown has no such task"
                (pure "state show")
        NoNode refusal -> explainIn g state refusal
        NoSuchSection name names ->
            Failure
                BadInput
                ("section " <> stateNameText name)
                (sectionsText names)
                (pure ("state brief " <> roleText role <> " --section <step>"))
        NoStepHere [] ->
            Failure
                BadInput
                ("brief " <> roleText role)
                "the role runs no step: its spawner's prompt is its brief"
                (pure "state show")
        NoStepHere (name : names) ->
            Failure
                BadInput
                ("brief " <> roleText role)
                "the run is at no step the role runs: name the step its prompt works"
                (fmap (briefCommand role . Section) (name :| names))
    noJob =
        Failure
            BadInput
            "brief --self"
            "no open worker in this run has a brief to print: your prompt holds your brief"
            (pure "follow your prompt")
    open = unlogged . openQid state
    raised raise qid = case raise of
        AsAsked -> []
        ToSecurity -> [RetaggedSecurity qid]
    otherNote after qid =
        Text.unlines
            [ note
            | answer <- after.answers
            , answer.about.qid == qid
            , Just note <- [Ask.otherNote answer.about.kind answer.given]
            ]
    notSent kind refusal =
        Failure
            BadInput
            ("--to user on a " <> kindName kind <> " question")
            (explainIn g state (Fold.NotAllowed refusal)).why
            ( pure
                ( "state ask --kind "
                    <> kindName kind
                    <> " <question>, without --to: the run answers it"
                )
            )

{- | A retry triages the task's stopped child as Stuck and rules it, then
sends a new child (its brief's init line), or reopens that child under its
id: the lead resumes it, and the brief's line rejoins it. A reopen that
already holds logs nothing and prints the brief that rejoins that child.
-}
retryPlan ::
    RunState -> QId -> TaskId -> Retrying -> OneLine -> Either Failure Plan
retryPlan state next task retrying why = case (retrying, retryOf retrying state task) of
    (Afresh, found) -> ruled "retry" "another child run on the task" [] <$> found
    (Reopen, Right found@(_, child, _)) ->
        Right
            ( ruled
                "reopen"
                "the stopped child run again, under its id"
                [Event.Resumed child.run (Fold.childRefIn state child.run)]
                found
            )
    (Reopen, Left failure) -> case reopenedAlready state task of
        Just (found, child) -> Right (Plan [] (\_ _ -> printed (rejoinBrief state.epics found child)))
        Nothing -> Left failure
  where
    ruled answer cost after (found, child, stop) =
        let question =
                Question
                    next
                    Ask.Stuck
                    ( Ask.flattened
                        ( "retry task "
                            <> taskIdText task
                            <> "? child "
                            <> runIdText child.run
                            <> ": "
                            <> Handback.stopLine stop
                        )
                    )
         in Plan
                ( [ Asked (Asking question (askedAt state) (ChildRun child.run)) mempty
                  , RuledOn
                        question.qid
                        (Proposal (Ask.flattened answer) why (Ask.flattened cost) Nothing Ask.Routine)
                  ]
                    <> after
                )
                ( \later _ ->
                    askedLine question
                        <> printed
                            ( "ruled "
                                <> qidText question.qid
                                <> " "
                                <> answer
                                <> "\n\n"
                                <> taskBrief later (Fold.taskFan later found.id) found
                            )
                )

{- | What a recording takes from the file it names, read before the lock:
the artifact it registers and the line naming a file it may not read. The
file is registered when it can be, and refuses nothing.
-}
fileRead :: Recording -> Maybe (AbsPath, Contents) -> ([Event], Text)
fileRead recording file = case recording of
    NamesFile kind _ _ -> case file of
        Just (path, Unreadable) ->
            ( []
            , "file_unreadable "
                <> pathText path
                <> ": gone or unreadable, no artifact logged\n"
            )
        -- Only @plan.done@ names a file, and a fresh agent must read its plan: core.
        Just (path, Readable bytes) ->
            (
                [ ArtifactLogged
                    (File (register kind path bytes).file)
                    Nothing
                    Nothing
                    mempty
                    Core
                ]
            , ""
            )
        Nothing -> ([], "")
    Plain _ -> ([], "")
    AtHead _ -> ([], "")
    Filing _ -> ([], "")
    OnTask _ _ -> ([], "")
    AddsTask _ -> ([], "")
    ChangesTask _ _ -> ([], "")
    OnChild _ _ -> ([], "")
    HeadOf _ _ -> ([], "")
    OnTasks _ _ -> ([], "")
    NeedDone _ _ -> ([], "")
    MovesTask _ _ -> ([], "")
    AddsSlice {} -> ([], "")
    ChangesSlice {} -> ([], "")
    MovesSlice _ _ -> ([], "")
    AddsRequirement _ -> ([], "")
    Judging _ _ -> ([], "")
    JoinsFix _ -> ([], "")
    Triaging {} -> ([], "")
    Picking {} -> ([], "")

{- | The decisions a triage logs before its outcome, each its own event, in
the order given: the findings', then the concerns' drops.
-}
decisionsOf :: Recording -> [Event]
decisionsOf = \case
    Triaging decisions drops _ _ ->
        map (uncurry FindingTriaged) decisions <> map (uncurry ConcernDropped) drops
    Plain _ -> []
    AtHead _ -> []
    NamesFile {} -> []
    Filing _ -> []
    OnTask _ _ -> []
    AddsTask _ -> []
    ChangesTask _ _ -> []
    OnChild _ _ -> []
    HeadOf _ _ -> []
    OnTasks _ _ -> []
    NeedDone _ _ -> []
    MovesTask _ _ -> []
    AddsSlice {} -> []
    ChangesSlice {} -> []
    MovesSlice _ _ -> []
    AddsRequirement _ -> []
    Judging _ _ -> []
    JoinsFix _ -> []
    Picking {} -> []

-- | The events of an answer: forwarded first if still in triage, so one command takes it from triage to closed.
answerEvents ::
    RunState -> QId -> Ask.Reply -> Maybe Above -> Either Unplanned [Event]
answerEvents state qid reply by = do
    above <- unlogged (answeredBy state.start.principal qid by)
    forward <- forwardedFirst state qid
    Right (forward <> [Answered qid reply above])

{- | Who an answer is from: whoever @--by@ names, else whoever relays it to
the run's agent, the user or the caller. A parent run writes its answer down
itself, so the agent of a run under one gives none: it would close here a
question the parent still holds open.
-}
answeredBy :: Principal -> QId -> Maybe Above -> Either Failure Above
answeredBy principal qid = \case
    Just above -> Right above
    Nothing -> case Ask.deliver principal of
        Ask.TheUser -> Right Ask.TheUser
        Ask.TheCaller -> Right Ask.TheCaller
        ParentRun parent ->
            Left
                ( Failure
                    BadInput
                    ("the answer to " <> qidText qid)
                    ("the parent run " <> runIdText parent <> " answers it")
                    ( pure
                        "hand it back as state next prints; the parent's answer comes down to this run"
                    )
                )

{- | A question still in triage is forwarded first, to whoever answers it,
before this run answers or parks it. A row that must answer it itself
refuses the forward ('Ask.passOn'), and so does a confirmed run one bound
for the user ('forwardable').
-}
forwardedFirst :: RunState -> QId -> Either Unplanned [Event]
forwardedFirst state qid = case (.waits) <$> Fold.pendingAt state qid of
    Just ForTriage ->
        [Forwarded qid (Ask.deliver state.start.principal)] <$ forwardable state qid
    Just ForAnswer -> Right []
    Just (ForLater _) -> Right []
    Nothing -> Right []

{- | The shell's refusal of a forward the fold would replay: once the run's
plan is confirmed, the run rules on a question bound for the user.
-}
forwardable :: RunState -> QId -> Either Unplanned ()
forwardable state = Bifunctor.first (Refusing . FoldRefused) . Fold.forwardRefused state

{- | The event @state record@ appends at seq @n@: the one its recording
names, placed in the scope the run is in.
-}
recordedEvent ::
    OpenGraph ->
    RunState ->
    -- | The requirements the run's review is checked against, which a verdict judges.
    Requirements ->
    -- | For a pick, the latest child review run's judgement.
    Maybe Picks ->
    -- | The areas this round's fixers touched, which the fix's join keeps.
    Set Area ->
    Maybe Sha ->
    Natural ->
    Recording ->
    Either Failure Event
recordedEvent g state reviewed judged touched worktreeHead n recording =
    Fold.inScope g state
        <$> namedEvent g state reviewed judged touched worktreeHead n recording

{- | The event a recording names, from HEAD;
a gap met at the step the run is at, by the role its flow runs; and from
the run, the breakdown of the task it names: a task unknown to the run is
refused as its event would be.
-}
namedEvent ::
    OpenGraph ->
    RunState ->
    Requirements ->
    Maybe Picks ->
    Set Area ->
    Maybe Sha ->
    Natural ->
    Recording ->
    Either Failure Event
namedEvent g state reviewed judged touched worktreeHead n = \case
    Plain event -> Right event
    JoinsFix event -> Right (event touched)
    Filing gap ->
        Right
            ( Gapped
                ( Gap.filed
                    (Handback.stepArea (askedAt state))
                    (Role.role (runFlowName state.start.flow)).name
                    gap
                )
            )
    AtHead event -> case worktreeHead of
        Just sha -> Right (event sha)
        Nothing ->
            Left
                ( Failure
                    BadInput
                    "no commit"
                    "the event records HEAD and the worktree has none"
                    (pure "git commit")
                )
    NamesFile _ _ event -> Right event
    OnTask task event -> onTask task event
    -- A stopped child is resumed only by a reopen, which writes its own log's reopened first.
    OnChild child event -> case Fold.childRefIn state child of
        Just ref
            | Just (Event.Ended _) <-
                Work.latest =<< Work.lookupChild (Fold.taskFan state ref.task) child ->
                Left
                    ( Failure
                        BadInput
                        ("resuming child " <> runIdText child)
                        "it stopped: only a reopen resumes it, and writes its own log too"
                        (pure (Advice.reopenRetry ref.task))
                    )
        ref -> Right (event ref)
    AddsTask task -> Right (TaskAdded (Fold.addedTo state n) task)
    ChangesTask task edit ->
        (\(ref, found) -> TaskChanged ref.breakdown (edit found))
            <$> refusedAs (Fold.taskIn state task)
    HeadOf task sha -> onTask task (`TaskHead` sha)
    OnTasks ids event -> event <$> traverse taskRef ids
    -- Never met: the shell appends a need's done in the need's own run first ('closeNeed').
    NeedDone ref note -> Right (UserNeededDone ref.seq note)
    MovesTask task moved ->
        onTask task (`TaskMoved` moved)
    AddsSlice rows rids slice -> SliceAdded . slice <$> fixes rows rids
    ChangesSlice slice rows rids edit ->
        (\typed found -> SliceChanged (edit typed found))
            <$> fixes rows rids
            <*> refusedAs
                ( Bifunctor.first
                    (Fold.SliceRefused . Work.SpanGraph)
                    (Work.known Slice.kind slice state.slices)
                )
    MovesSlice slice move ->
        Right (SliceMoved slice (move (Slice.liveVersion state.slices slice)))
    AddsRequirement requirement ->
        Right (RequirementAdded (Requirement.nextId state.requirements) requirement)
    Judging verdicts event -> event <$> keyed verdicts
    Triaging _ _ verdicts event -> event <$> keyed verdicts
    Picking rows verdicts event ->
        event <$> case childPick of
            Just picks -> childPicked picks rows verdicts
            Nothing -> Picks rows <$> keyed verdicts
  where
    keyed verdicts =
        Map.fromList
            <$> traverse (\(rid, judgement) -> (,judgement) <$> keyedAt rid) verdicts
    keyedAt rid =
        refusedAs
            (Bifunctor.first Fold.RequirementRefused (Requirement.verdictKey rid reviewed))
    -- A fix slice's problems in the order typed, each once: none when no flag was typed.
    fixes rows rids =
        nonEmpty . nubOrd . (map Row rows <>) . map Unmet <$> traverse keyedAt rids
    {- Right after its child review run, the pick's verdicts are the child's:
    a typed one may only repeat it. Its rows are the child's, or the subset
    typed. -}
    childPick = if Fold.inFirstRound g state then judged else Nothing
    childPicked picks rows verdicts = do
        found <- Bifunctor.first unjudgedBy (Requirement.judgedAgainst reviewed picks)
        _ <- keyed verdicts
        case ( [ (rid, typed, theirs)
               | (rid, typed) <- verdicts
               , Just theirs <- [Map.lookup rid found.verdicts]
               , typed /= theirs
               ]
             , Set.toList (rows `Set.difference` found.rows)
             ) of
            (overruled : _, _) -> Left (overrules overruled)
            ([], unfound : _) -> Left (unfoundRow found.rows unfound)
            ([], []) ->
                Picks (if Set.null rows then found.rows else rows)
                    <$> keyed (Map.toList found.verdicts)
    childRefusal why fix = Failure BadInput "the child review's judgement" why (pure fix)
    unjudgedBy unjudged =
        childRefusal
            ( "it has no verdict on "
                <> Text.intercalate ", " (map Requirement.requirementIdText (toList unjudged))
            )
            "state requirement drop R<number> for each"
    overrules (rid, typed, theirs) =
        childRefusal
            ( "it judged "
                <> Requirement.requirementIdText rid
                <> " "
                <> Codec.judgementText theirs
                <> ", not "
                <> Codec.judgementText typed
                <> ": the first pick's verdicts are the child's"
            )
            "record the pick with no --verdict"
    unfoundRow theirs (Label label) =
        childRefusal
            ( "it found no row "
                <> label
                <> ": the first pick keeps a subset of the child's rows"
            )
            ( "--row only for the child's rows ("
                <> case Set.toList theirs of
                    [] -> "none"
                    labels -> Text.unwords [l | Label l <- labels]
                <> "), or no --row to keep them all"
            )
    onTask task event = event <$> taskRef task
    taskRef = refusedAs . Fold.taskRefIn state
    refusedAs :: Either Fold.Refusal a -> Either Failure a
    refusedAs = Bifunctor.first (explainIn g state)

{- | A worker's hand-back as the run records it, or why it records nothing
('handbackFailure' tells it). One with no kind on its question, or a
worker's BLOCKED or FAILED, is the run's to triage.
-}
handbackPlan ::
    Steps ->
    Maybe Sha ->
    OpenGraph ->
    RunState ->
    QId ->
    AgentRole ->
    Maybe AgentId ->
    Maybe RunId ->
    Maybe SliceId ->
    Text ->
    Either Handback.Refusal Plan
-- A tasked child's AWAIT of its own handover, which already told this run its agent is gone.
handbackPlan _ _ _ state _ _ _ child _ message
    | Right parsed <- parseHandback message
    , Just (Handback.AwaitHandover _) <- parsed.token
    , Just gone <- find (Handback.childGone state) (parsed.run <|> child) =
        Right (heldAlready ("child " <> runIdText gone <> "'s agent gone"))
handbackPlan steps worktreeHead g state next role agent child slice message = do
    parsed <- parseHandback message
    let run = parsed.run <|> child
    typed <-
        typeHandback
            steps
            g
            state
            worktreeHead
            next
            role
            agent
            slice
            message
            parsed {Handback.run = run}
    let from = maybe (roleText role) runIdText run
        triage line =
            "triage: "
                <> oneLineText line
                <> "\nfix: state ask --kind <kind> --from "
                <> from
                <> " <question>\n"
        -- A malformed Gap: line is logged with the defaults, never refused: say how it reads.
        untyped =
            [ "gap logged as "
                <> Gap.gapSourceText defaults.source
                <> " "
                <> Gap.gapKindText defaults.kind
                <> " "
                <> Gap.severityText defaults.severity
                <> ", its words not "
                <> Gap.gapLineRule
                <> "\n"
            | defaults <- take 1 [Gap.draft text | Gap.Malformed text <- parsed.gaps]
            ]
    -- The hook and the lead both record one hand-back: the second finds its slice's end held.
    Right $ case [ (slice', move)
                 | SliceMoved slice' move <- typed.events
                 , Slice.holds (Fold.fuelOf state) slice' move state.slices
                 ] of
        (held, move) : _ -> sliceAlready held move
        -- The child's own hand-back or stop came first: the lead's fallback finds it held.
        []
            | null typed.events
            , Just over <- run
            , Handback.childOver state over ->
                heldAlready ("child " <> runIdText over <> " handed back")
        [] ->
            Plan
                typed.events
                ( \_ new ->
                    printed
                        (recordedLines new <> foldMap triage typed.untriaged <> Text.concat untyped)
                )

-- | Why this role's hand-back records nothing, with its fix: the hook and @state handback@ both tell it.
handbackFailure ::
    RunState -> AgentRole -> Maybe RunId -> Handback.Refusal -> Failure
handbackFailure state role child refusal =
    Failure BadInput "the hand-back" (refusalText refusal) (pure (fixOf refusal))
  where
    fixOf = \case
        NoToken -> again "a token added as line 1"
        NoArea _ -> again ("its Touches: line bare names only, comma-separated: " <> areaNames)
        -- The shape the simplify_pr row's task asks for (flows/steps.nix), the sha
        -- filled in. A Shell MainSpec test fails when the two differ.
        NoSimplified head' ->
            again
                ( "READY on line 1, then a blank line, then Simplified: "
                    <> maybe "<head sha>" Codec.shaText head'
                    <> " as the last line"
                )
        {- A tasked child awaits only CI or a merge: an AWAIT of anything else
        (its own handover) reads as its agent gone. An untasked child's hand-back ends it. -}
        NotAwaitable _ named ->
            maybe
                "state help"
                recordGone
                (find (isJust . Fold.childRefIn state) (named <|> child))
        Why _ -> "state help"
    -- The hook calls this too: a strict run's fix pipes nothing in.
    again what =
        failedHandback
            (strictness state.start)
            ( "state handback "
                <> roleText role
                <> foldMap ((" --child " <>) . runIdText) child
                <> " < <the hand-back, "
                <> what
                <> ">"
            )

{- | What @state next@ records and prints, and the advice's action: what GitHub
and the run's Fuel already decide is recorded first, then the advice: its line,
the commands its parent runs ('parentRuns', given the worktree's top when the
command runs in it), the last refusal until the next event, its facts indented, the step's lead and
task text. The advice leads, so a refusal never reads as the next action;
under it, where the run is and each option, one per line.
-}
adviceOf ::
    Steps ->
    Facts ->
    [Text] ->
    Maybe FilePath ->
    Maybe SpawnerTool ->
    Stamp ->
    Loaded ->
    ([Envelope], Advice, Output)
adviceOf steps facts told top tool stamp run = (map (.envelope) new, advice, out)
  where
    (new, settled, unsynced, advice) = settledAdvice steps facts stamp run
    out =
        printed (recordedLines new)
            <> delivered settled.state (deliver tool settled.state.start advice.action)
            <> printed
                ( parentRuns top settled.state.start advice
                    <> foldMap (<> "\n") (deliverMore tool settled.state.start advice)
                    <> foldMap (foldMap (<> "\n") . noteLines) settled.state.refused
                    <> Text.concat
                        [ "  " <> line <> "\n"
                        | line <-
                            explained tool settled.state.start advice
                                <> told
                                <> unsynced
                                <> advice.facts
                                <> foldMap (pure . View.limitLine) (Wake.usageLimitAt run.logged)
                                <> stallLines stamp.ts facts.lastLogged run
                                <> skippable settled.state
                        ]
                    <> ( if Text.null advice.prompt
                            then ""
                            else "\n" <> deliverPrompt settled.state.start advice <> "\n"
                       )
                )

{- | What @state next --json@ records and prints: what 'adviceOf' records,
then the ready list of the same advice ('Ready.readyJson'), each spawn with
the brief @state brief@ prints for it.
-}
readyOf ::
    Steps -> Facts -> Stamp -> Loaded -> ([Envelope], Either Failure Aeson.Value)
readyOf steps facts stamp run =
    ( map (.envelope) new
    , Ready.readyJson start (NonEmpty.head settled.logged).ts
        <$> traverse
            briefed
            (Ready.listed settled.g kept settled.state advice)
    )
  where
    (new, settled, _, advice) = settledAdvice steps facts stamp run
    start = settled.state.start
    kept = keptLines settled
    briefed listed =
        let (role, part) = case listed of
                Ready.OnAssignment r assignment -> (r, assignmentPart assignment)
                Ready.OfStep r _ -> (r, Whole Nothing)
         in either
                (Left . unbriefed role)
                (Right . (listed,))
                (briefPart steps settled.g settled.state (worktreeOf start kept) role part)
    assignmentPart = \case
        Advice.ForTask task -> Whole (Just task)
        Advice.ForSlice slice -> OfSlice slice
        Advice.ForReviewer slot -> OfReviewer slot
    -- A spawn the kernel lists is one it briefs: a refusal here is the kernel's fault.
    unbriefed role refusal =
        Failure
            Outage
            ("the ready list's " <> roleText role)
            ("the kernel lists a spawn it cannot brief: " <> tshow refusal)
            (pure "state next")

{- | The sources the advice carries ('Advice.gathered'), after a blank line:
@state next@ prints them last, below its prompt. A hook never does: a
harness caps what a hook prints.
-}
gatheredText :: [Text] -> Text
gatheredText = \case
    [] -> ""
    lines' -> Text.unlines ("" : lines')

{- | The stall report of a live run as it was loaded, before this command
wrote: one line per run, open span or running child run quiet past
'stallAfter'. None for a run over, which logs no more.
-}
stallLines :: UTCTime -> [(RunId, UTCTime)] -> Loaded -> [Text]
stallLines at children run = case Fold.over run.state of
    True -> []
    False -> map (View.stallLine at) (stalls at stallAfter activity)
  where
    activity =
        Activity
            { lastEvent = lastActivity run.logged
            , spans =
                [ OpenSpan worker.role worker.spawnedAt line.ts
                | worker <- run.state.workers
                , line <- toList run.logged
                , line.seq == worker.spawnedAt
                ]
            , children
            }

{- | Under a child's hand-back of its awaited CI, the commands its parent
runs from its own worktree to record the result in the child's run: each
outcome after a @cd@ to the child's worktree, whose top is given when the
command runs in it. The route hook lets a parent's record reach its child's
run (#479).
-}
parentRuns :: Maybe FilePath -> Start -> Advice -> Text
parentRuns top start advice =
    Text.concat
        [ "Parent runs: " <> cdThen at option.command <> "\n"
        | Just at <- [top]
        , ByRole {} <- [start.principal]
        , AwaitOn (CiOn _) <- [advice.action]
        , option <- advice.leads
        ]

{- | The run once what GitHub and its Fuel already decide is recorded ('due'):
the lines written, the run, what was due but refused (told, not stored), and
the advice there. It reads only the fold: a due outcome that ends the run
re-snapshots no file (a known gap).
-}
settledAdvice ::
    Steps -> Facts -> Stamp -> Loaded -> ([Written], Loaded, [Text], Advice)
settledAdvice steps facts stamp run =
    ( new
    , settled
    , unsynced
    , drainedIf
        ( Advice.heldBy
            settled.state.start
            -- A child run's lead holds the run by its child run alone: its span is telemetry.
            ( filter
                (not . Fold.leadsChildRuns settled.g . (.family))
                (Hook.atWork steps settled.state)
            )
            (researchStoppedIf (advise steps settled.g facts settled.state))
        )
    )
  where
    (new, settled, unsynced) = settledRun facts stamp run
    researchStoppedIf advice =
        case ( Fold.researchStops (keptLines settled) settled.state
             , strictness settled.state.start
             , Fold.unreadyAt (keptLines settled) settled.state
             ) of
            (True, _, _) -> Advice.researchStopped advice
            -- A strict review refuses the enough of a loop with no research to plan on.
            (False, Strict, Just loop) -> Advice.unreadyDropped loop advice
            (False, Strict, Nothing) -> advice
            (False, Lenient, _) -> advice
    -- A lead in handover mode starts no new work ("State.Protocol.Relay").
    drainedIf advice = case Relay.modeOf stamp.session (keptLines settled) of
        Relay.Leads -> advice
        Relay.HandsOver handing ->
            Advice.drained
                (relayEnding facts.launcher settled.state (keptEvents settled))
                handing
                (Relay.owing stamp.session (keptLines settled))
                (Hook.atWork steps settled.state)
                settled.state.fans
                advice

{- | The run once every outcome 'due' names is committed, one by one: the
lines written, the run, and what was due but refused (told, not stored).
-}
settledRun :: Facts -> Stamp -> Loaded -> ([Written], Loaded, [Text])
settledRun facts stamp current = case due facts current.state of
    Nothing -> ([], current, [])
    Just event -> case commit stamp current [(Cli, event)] of
        -- Nobody asked for it, so it is told and not stored.
        Left refusal ->
            ( []
            , current
            ,
                [ "PR sync refused: "
                    <> (explainIn current.g current.state refusal).why
                ]
            )
        Right (lines', after) ->
            let (more, final, notes) = settledRun facts stamp after
             in (lines' <> more, final, notes)

{- | What an ask commits first: the outcomes 'due' names, as @state next@
would, and the run they leave. An architect's @adopt.done@ is one, so no
ask meets its talk's design still confirmed. Read with no GitHub facts, as
the ask reads none; another command commits nothing first.
-}
dueBefore :: RunCommand -> Stamp -> Loaded -> ([Event], Loaded)
dueBefore command stamp run = case command of
    AskOwn {} -> settledEvents
    AskFrom {} -> settledEvents
    Record _ -> none
    RecordUnknown _ -> none
    Brief _ _ -> none
    BriefSelf -> none
    ShowRun -> none
    Override _ _ -> none
    Void _ _ -> none
    RuleOn {} -> none
    Forward _ _ -> none
    Retry {} -> none
    Answer {} -> none
    Park _ _ -> none
    StopRun _ -> none
    Pending -> none
    ListRequirements -> none
    NoteOn {} -> none
    MoveEpic _ _ -> none
    RaiseFrom _ _ -> none
  where
    none = ([], run)
    settledEvents =
        let (written, settled, _) = settledRun nothingRead stamp run
         in (map (.envelope.event) written, settled)

-- | The plan with the due events ahead of its own, each printed as @state next@ prints it.
settledFirst :: [Event] -> Plan -> Plan
settledFirst owed planned =
    Plan
        (owed <> planned.events)
        ( \after written ->
            printed (recordedLines [w | w <- written, w.envelope.event `elem` owed])
                <> planned.say after written
        )

{- | How the session ends once it handed its run over: the launcher starts
the successor of a run the user started, under the skill its flow begins
with; a spawned lead's caller resumes it, and with no launcher the user does.
The events are the run's kept log, which counts its restarts.
-}
relayEnding :: Maybe Text -> RunState -> [Event] -> Relay.Ending
relayEnding launcher state events =
    case ( launcher
         , Ask.deliver state.start.principal
         , ledOf (runFlowName state.start.flow)
         ) of
        (Just command, Ask.TheUser, Just flow) ->
            Relay.Launches
                ( Relay.launchLine
                    command
                    id'
                    (Relay.restarts events)
                    (resumePrompt flow)
                )
        (Nothing, Ask.TheUser, Just flow) -> Relay.UserResumes (resumePrompt flow)
        _ -> Relay.EndsByHand
  where
    id' = runIdText state.run
    resumePrompt flow = "/" <> leadSkillName (flowSkill flow) <> " resume " <> id'

{- | A hand-back line under a parent carries the run, a line per task ruled
IMPORTANT and its rulings (law Audit), and is delivered.
-}
delivered :: RunState -> Text -> Output
delivered state line
    | handsBack line =
        let handback =
                Ask.handback
                    line
                    state.run
                    (foldMap Task.importantLines state.fans)
                    state.rulings
         in Output handback (Just handback) Nothing
    | otherwise = printed (line <> "\n")

{- | What a hook tells of the lines it wrote: a child's spawn or hand-back by
its line and its budget ('Advice.childBudget'), then what the rest say, each
line under @state: @.
-}
childrenTold ::
    OpenGraph ->
    (RunState -> [Written] -> Output) ->
    RunState ->
    [Written] ->
    Output
childrenTold g say state new = printed (foldMap childText children) <> underState (say state others)
  where
    (others, children) =
        partitionEithers
            [ maybe (Left w) (Right . (w,)) (Advice.childBudget g state w.envelope.event)
            | w <- new
            ]
    childText (w, budget) = Text.unlines ("recorded event " <> movedLine w : map ("  " <>) budget)
    underState (Output text handback down) = Output (Text.unlines (map ("state: " <>) (Text.lines text))) handback down

-- | A line per event written, each with where that event left the run.
recordedLines :: [Written] -> Text
recordedLines = foldMap (\w -> "recorded " <> movedLine w <> "\n")

-- | @3 research.spawned -> gather@: the event's number and name, and where it left the run.
movedLine :: Written -> Text
movedLine w =
    tshow w.envelope.seq
        <> " "
        <> eventType w.envelope.event
        <> " -> "
        <> stateNameText w.reached

-- | A line written, and where the run is just after it.
data Written = Written {envelope :: Envelope, reached :: StateName}

-- | The time, commit and session every line written now carries.
data Stamp = Stamp {ts :: UTCTime, head :: Maybe Sha, session :: Maybe SessionId}

{- | The run as replayed under the lock, its log's lines, and its count of
rows, those this command wrote included: a retired row is counted, never
replayed.
-}
data Loaded = Loaded
    { g :: OpenGraph
    , state :: RunState
    , logged :: NonEmpty Envelope
    , rows :: Natural
    }

-- | The events of 'keptLines', as a self-resume reads them ("State.Protocol.Relay").
keptEvents :: Loaded -> [Event]
keptEvents = map (.event) . keptLines

-- | The run's log, voided lines left out: what @show@ lists.
keptLines :: Loaded -> [Envelope]
keptLines run = fst (Fold.unvoided (toList run.logged))

{- | The lines for these events, each written by its source, in order, and the
run they reach, or the first refusal. An id already logged appends nothing.
-}
commit ::
    Stamp -> Loaded -> [(Source, Event)] -> Either Fold.Refusal ([Written], Loaded)
commit stamp = go []
  where
    go written run = \case
        [] -> Right (reverse written, run)
        (source, event) : rest -> do
            let envelope = stamped stamp source run.state.run (nextSeq run) event
            Fold.appendTo run.g run.state run.logged envelope >>= \case
                Appended next ->
                    go
                        (Written envelope (askedAt next) : written)
                        run {state = next, logged = run.logged <> pure envelope, rows = run.rows + 1}
                        rest
                AlreadyLogged -> go written run rest

-- | The plan written by these sources, or its refusal logged so the next read warns of it.
record ::
    Stamp ->
    Loaded ->
    [Source] ->
    Either Unplanned Plan ->
    ([Envelope], Either Failure Output)
record stamp run sources = \case
    Left (Told failure) -> ([], Left failure)
    Left (Refusing refusal) -> refuse refusal
    Right plan -> case commit stamp run (zip sources plan.events) of
        Right (new, after) -> (map (.envelope) new, Right (plan.say after.state new))
        Left refusal -> refuse (FoldRefused refusal)
  where
    refuse refusal =
        (
            [ stamped
                stamp
                Cli
                run.state.run
                (nextSeq run)
                (Refused (refusedNote g strict fuel at refusal))
            ]
        , Left (explainRefusal g strict fuel at refusal)
        )
    g = run.g
    strict = strictness run.state.start
    fuel = Fold.fuelOf run.state
    at = run.state.at

-- | The hatch a command is ('hatchOf'), in a strict run alone: every other run keeps its hatches.
strictHatch :: Start -> Command -> Maybe Hatch
strictHatch start command = case strictness start of
    Strict -> hatchOf command
    Lenient -> Nothing

-- | Why the fold refused, told from where the run is and at its Fuel.
explainIn :: OpenGraph -> RunState -> Fold.Refusal -> Failure
explainIn g state = explain g (strictness state.start) (Fold.fuelOf state) state.at

{- | A task's @spawning@ is refused in handover mode: the spawn hook refuses
that spawn, so the record would hold the drain on an agent never sent.
The successor session spawns the task.
-}
heldInHandover :: Strictness -> Relay.Mode -> Event -> Either Failure ()
heldInHandover strict mode event = case (mode, event) of
    (Relay.HandsOver _, Spawning ref) ->
        Left
            ( Failure
                BadInput
                ("spawning " <> taskIdText ref.task)
                "the lead hands its run over, its context past its handover limit: it spawns no new task"
                (pure (Relay.drainFix strict))
            )
    (Relay.HandsOver _, _) -> Right ()
    (Relay.Leads, _) -> Right ()

{- | Why the command waits for the caller to take the run over ('untaken'):
a @state record@ moves the run on as its lead. Every other command, a read
or the run's own question, goes on.
-}
heldFor :: RunCommand -> Stamp -> Loaded -> Maybe Failure
heldFor command stamp run = case command of
    Record _ -> untaken stamp run
    RecordUnknown _ -> Nothing
    Brief _ _ -> Nothing
    BriefSelf -> Nothing
    ShowRun -> Nothing
    Override _ _ -> Nothing
    Void _ _ -> Nothing
    AskOwn {} -> Nothing
    AskFrom {} -> Nothing
    RuleOn {} -> Nothing
    Forward _ _ -> Nothing
    Retry {} -> Nothing
    Answer {} -> Nothing
    Park _ _ -> Nothing
    StopRun _ -> Nothing
    Pending -> Nothing
    ListRequirements -> Nothing
    NoteOn {} -> Nothing
    MoveEpic _ _ -> Nothing
    RaiseFrom _ _ -> untaken stamp run

{- | A session that never took the run over, after its lead handed it over
('Hook.awaitsTakeOver'), neither advances nor records it: its @state init
--resume@ logs the restart that tells the advice the lead's agents are gone,
so a RESUME names a fresh agent, never a message to one that ended. Nothing
is logged.
-}
untaken :: Stamp -> Loaded -> Maybe Failure
untaken stamp run =
    if Hook.awaitsTakeOver stamp.session (keptLines run)
        then
            Just
                ( Failure
                    BadInput
                    ("run " <> runIdText run.state.run <> " waits for this session to take it over")
                    "its lead handed the run over, and only the session that takes it over leads it"
                    ( pure
                        ( resumeInit run.state.run
                            <> ", run alone, takes the run over and binds this session; then `state next`"
                        )
                    )
                )
        else Nothing

{- | Why a command plans no events: a failure it only tells, or a refusal it
also logs as @refused@.
-}
data Unplanned = Told Failure | Refusing CommandRefusal

-- | A failure that logs nothing.
unlogged :: Either Failure a -> Either Unplanned a
unlogged = Bifunctor.first Told

-- | Rows are numbered from 1 in the order written, @started@ first.
nextSeq :: Loaded -> Natural
nextSeq run = run.rows + 1

{- | The qid of a question the next line asks: that line's id, as CloudEvents'
@id@ names its event. A plan puts its question's line first, or counts on
from this. No line of a plan is skipped alone: a plan already logged drops
whole, so its seqs hold.
-}
nextAsk :: Loaded -> QId
nextAsk run = QId run.state.run (nextSeq run)

stamped :: Stamp -> Source -> RunId -> Natural -> Event -> Envelope
stamped stamp source run n event =
    Envelope
        { source
        , seq = n
        , ts = stamp.ts
        , run
        , head = stamp.head
        , session = stamp.session
        , event
        }

{- | 'onRun' for a command that may hand back or answer. A hand-back it
delivers under a parent is recorded in the parent's run too, and an answer
it gives is written down to the child that asked, once this run's lock is
released, as init's spawn is ('spawnedIn').
-}
handingBack ::
    (Shell es) =>
    Steps ->
    (Stamp -> Loaded -> (Appending, Either Failure Output)) ->
    Eff es (Ran Text)
handingBack steps act =
    appendingOn
        ( \stamp run ->
            let (new, result) = endedBy act stamp run
             in ( new
                , ( \(out, ended) -> (out.text, upOf run new.events =<< out.handback, out.down, ended)
                  )
                    <$> result
                )
        )
        >>= \case
            NoRun -> pure NoRun
            Ran (Left failure) -> pure (Ran (Left failure))
            Ran (Right (text, up, down, ended)) -> do
                above <- maybe (pure "") (handedUp steps) up
                below <- maybe (pure "") answeredDown down
                -- Last: it may remove the directory this command runs in.
                gone <- maybe (pure "") ownWorktreeRemoved ended
                pure (Ran (Right (text <> above <> below <> gone)))

{- | The command, also telling its run when its own worktree goes
('leaving'): when it hands the run back.
-}
endedBy ::
    (Stamp -> Loaded -> (Appending, Either Failure Output)) ->
    Stamp ->
    Loaded ->
    (Appending, Either Failure (Output, Maybe RunId))
endedBy act stamp run =
    let (new, result) = act stamp run
        lead out = maybe Place.LeadWorks (const Place.LeadHandsBack) out.handback
     in (new, (\out -> (out, leaving (lead out) run new.events)) <$> result)

{- | The run, when its own worktree goes once these events are in, by what
its lead did ('Place.ownWorktreeGoes'): the one decision of every path that
ends a run, each of which then removes it ('ownWorktreeRemoved').
-}
leaving :: Place.Lead -> Loaded -> [Envelope] -> Maybe RunId
leaving lead run new = case replay run.g (NonEmpty.appendList run.logged new) of
    Right after | Place.ownWorktreeGoes lead (Fold.standingOf after) -> Just run.state.run
    _ -> Nothing

{- | A child run's hand-back to its parent: the parent, the child's run, its
role, what makes the hand-back one, and the text.
-}
data Up = Up
    { parent :: Parent
    , child :: RunId
    , role :: AgentRole
    , once :: Text
    , text :: Text
    }

{- | A question is handed up once, whatever the child's log grew by since,
as @state next@ delivers it again until its answer comes; any other
hand-back once per line of the child's log, so a CI awaited again after a
resume is news.
-}
upOf :: Loaded -> [Envelope] -> Text -> Maybe Up
upOf run new text = case run.state.start.principal of
    ByUser _ -> Nothing
    -- Its caller holds no run to record the hand-back in: the agent reads it from the reply.
    ByCaller _ -> Nothing
    ByRole parent _ _ ->
        Just
            ( Up
                parent
                run.state.run
                (Role.role (runFlowName run.state.start.flow)).name
                once
                text
            )
  where
    once =
        maybe
            (tshow (nextSeq run - 1 + fromIntegral (length new)))
            qidText
            (asks =<< either (const Nothing) (.token) (parseHandback text))
    asks = \case
        Handback.NeedsDecision (Handback.Asks question) -> Just question.qid
        Handback.NeedsDecision (Handback.StuckOn _) -> Nothing
        Handback.NeedsDecision (Handback.PlanWrong _) -> Nothing
        Handback.NeedsDecision (Handback.Untyped _) -> Nothing
        Handback.Ready _ -> Nothing
        Handback.Await _ _ -> Nothing
        Handback.AwaitHandover _ -> Nothing
        Handback.Blocked _ -> Nothing
        Handback.Failed _ -> Nothing

{- | The child's hand-back, appended to its parent's log under the parent's
lock by ids hashed from the child's run and what makes the hand-back one: a
repeated command appends it once. The ids alone skip only events typed alike: typed again
against a parent that moved on, a repeat would refuse or add others. A refusal or an outage does not fail the child's command,
which tells it; the parent's @state next@ names a child that ended unrecorded.
The parent's registered files are not read, so a parent this ends
re-snapshots none (a known gap).
-}
handedUp :: (Shell es) => Steps -> Up -> Eff es Text
handedUp steps up =
    try (onLog append up.parent.run) <&> \case
        Right (Right ()) -> ""
        Right (Left failure) -> told (failure.what <> " - " <> failure.why)
        Left (e :: IOException) -> told (tshow e)
  where
    sources = [Hook (digestOf [runIdText up.child, up.once, tshow n]) | n <- [0 :: Int ..]]
    append stamp run
        | loggedAlready run.logged sources = ([], Right ())
        | otherwise = case record stamp run sources (unlogged (planned stamp run)) of
            -- The child tells its refusal; the parent's log does not keep it.
            (_, Left failure) -> ([], Left failure)
            (new, Right _) -> (new, Right ())
    told why =
        "parent: "
            <> why
            <> "\nfix: hand back as printed; the parent's state next catches it\n"
    planned stamp run = case up.parent.link of
        InFan _ ->
            Bifunctor.first
                (handbackFailure run.state up.role (Just up.child))
                ( handbackPlan
                    steps
                    stamp.head
                    run.g
                    run.state
                    (nextAsk run)
                    up.role
                    Nothing
                    (Just up.child)
                    Nothing
                    up.text
                )
        Direct -> directPlan run.state up.child up.text

-- | A direct child's hand-back as its parent records it: its question, if it asks one.
directPlan :: RunState -> RunId -> Text -> Either Failure Plan
directPlan state child message = do
    typed <-
        Bifunctor.first
            unread
            (typeDirectHandback state child =<< parseHandback message)
    Right (Plan typed.events (\_ new -> recorded new))
  where
    unread refusal = Failure BadInput "the hand-back" (refusalText refusal) (pure "state help")

{- | An answer on its way down: the run that holds it, the child that asked
it of that run, the question and its answer.
-}
data Down = Down {above :: RunId, child :: RunId, qid :: QId, sent :: Sent}

-- | What goes down: the answer, or why the question is parked.
data Sent = Replied Ask.Reply | ParkedFor OneLine

-- | The event that writes it in the child's log, and the command that writes it there by hand.
sentEvent :: Down -> (Event, Text)
sentEvent down = case down.sent of
    Replied reply ->
        ( Answered down.qid reply (ParentRun down.above)
        , "state answer "
            <> qidText down.qid
            <> otherFlag reply
            <> shellWord (Ask.replyWords reply)
            <> " --by "
            <> runIdText down.above
        )
    ParkedFor why ->
        ( QuestionParked down.qid why
        , "state answer " <> qidText down.qid <> " --park " <> shellWord (oneLineText why)
        )
  where
    otherFlag = \case
        Ask.Chose _ -> " "
        Ask.Other _ -> " --other "

{- | The answer the run holds to the question, or why it parked it, for the
child that asked it: a fan-out's live child that asked it, in any of its
hand-backs, wherever the run's step is, else the direct child it came up
from. A fan-out's child that stopped, its stop asked here, is neither.
-}
downOf :: RunState -> RunState -> QId -> Maybe Down
downOf before after qid = do
    asker <-
        listToMaybe
            [(.child.run) found | fan <- fans, Just found <- [Work.askerOf fan qid]]
            <|> listToMaybe
                [ run
                | open <- maybeToList (Fold.pendingAt before qid)
                , ChildRun run <- [open.asking.from]
                , run `notElem` [childRun.child.run | fan <- fans, childRun <- fan.children]
                ]
    sent <-
        listToMaybe
            [Replied reply | (answered, _, reply) <- Fold.given after, answered == qid]
            <|> (ParkedFor <$> Fold.parkedFor after qid)
    Just (Down after.run asker qid sent)
  where
    fans = Map.elems before.fans

{- | The answer, appended to the asking child's log under its lock by ids
hashed from both runs and the question, so a retry appends it once; then on
down from that child, to the run that asked it first. A refusal or an
outage below does not fail the answer, which tells it with the command that
writes it there by hand: from the child's worktree, which the route hook
lets its parent's answer reach.
-}
answeredDown :: (Shell es) => Down -> Eff es Text
answeredDown down =
    try (onLog write down.child) >>= \case
        Right (Right (before, below)) -> maybe (pure "") answeredDown (downOf before below down.qid)
        Right (Left failure) -> told (failure.what <> " - " <> failure.why) <$> Log.placeOf down.child
        Left (e :: IOException) -> told (tshow e) <$> Log.placeOf down.child
  where
    (event, byHand) = sentEvent down
    -- An answer keeps the ids it always had; a park's add its reason, so a later park or the answer is new.
    source =
        Hook
            ( digestOf
                ([runIdText down.above, qidText down.qid, runIdText down.child] <> parkKey)
            )
    parkKey = case down.sent of
        Replied _ -> []
        ParkedFor why -> ["parked", oneLineText why]
    write stamp run = case commit stamp run [(source, event)] of
        Right (new, after) -> (map (.envelope) new, Right (run.state, after.state))
        -- The answering run tells the refusal; the child's log does not keep it.
        Left refusal -> ([], Left (explainIn run.g run.state refusal))
    -- Not the fan's stored worktree: @state move@ leaves it stale.
    told why top =
        "child "
            <> runIdText down.child
            <> ": "
            <> why
            <> "\nfix: "
            <> maybe
                (byHand <> ", in run " <> runIdText down.child <> "'s worktree")
                (`cdThen` byHand)
                top
            <> "\n"

-- | The worktree's run, locked for one command.
onRun ::
    (Clock :> es, Environment :> es, Git :> es, Log :> es, RoFileSystem :> es) =>
    (Stamp -> Loaded -> ([Envelope], Either Failure a)) -> Eff es (Ran a)
onRun act = appendingOn (\stamp run -> Bifunctor.first eventsOnly (act stamp run))

-- | 'onRun' for a command that appends blobs beside its events.
appendingOn ::
    (Clock :> es, Environment :> es, Git :> es, Log :> es, RoFileSystem :> es) =>
    (Stamp -> Loaded -> (Appending, Either Failure a)) -> Eff es (Ran a)
appendingOn act =
    worktreeHere >>= \case
        Left failure -> pure (Ran (Left failure))
        Right top -> runAt top >>= maybe (pure NoRun) (appendingLog act)

-- | The run, locked for one command.
onLog ::
    (Clock :> es, Environment :> es, Git :> es, Log :> es) =>
    (Stamp -> Loaded -> ([Envelope], Either Failure a)) ->
    RunId ->
    Eff es (Either Failure a)
onLog act run = orNoRun <$> onRunLog act run

onRunLog ::
    (Clock :> es, Environment :> es, Git :> es, Log :> es) =>
    (Stamp -> Loaded -> ([Envelope], Either Failure a)) -> RunId -> Eff es (Ran a)
onRunLog act = appendingLog (\stamp loaded -> Bifunctor.first eventsOnly (act stamp loaded))

-- | 'onRunLog' for a command that appends blobs beside its events.
appendingLog ::
    (Clock :> es, Environment :> es, Git :> es, Log :> es) =>
    (Stamp -> Loaded -> (Appending, Either Failure a)) -> RunId -> Eff es (Ran a)
appendingLog act run = do
    stamp <- now
    Log.appending run (loadedThen run (act stamp))

{- | 'onRunLog', the command also given the live runs the store places at
this worktree, read under the same lock ('Log.appendingAt').
-}
onLogAt ::
    (Clock :> es, Environment :> es, Git :> es, Log :> es) =>
    AbsPath ->
    ([Place.Held] -> Stamp -> Loaded -> ([Envelope], Either Failure a)) ->
    RunId ->
    Eff es (Ran a)
onLogAt top act run = do
    stamp <- now
    Log.appendingAt (absPathText top) run $ \others ->
        loadedThen run (Bifunctor.first eventsOnly . act (heldIn others) stamp)

-- | A decision over the run's log, loaded and replayed; a log that does not read or replay decides nothing.
loadedThen ::
    RunId ->
    (Loaded -> (Appending, Either Failure a)) ->
    Either Log.Unread Log.Logged ->
    (Appending, Ran a)
loadedThen = loadedBy replayed

-- | 'loadedThen', the log replayed so.
loadedBy ::
    (RunId -> NonEmpty Envelope -> Either Failure (OpenGraph, RunState)) ->
    RunId ->
    (Loaded -> (Appending, Either Failure a)) ->
    Either Log.Unread Log.Logged ->
    (Appending, Ran a)
loadedBy replaying run act = \case
    Left unread -> (eventsOnly [], Ran (Left (unreadRefusal run unread)))
    Right logged -> case logged.events of
        [] -> (eventsOnly [], NoRun)
        first : rest -> case replaying run (first :| rest) of
            Left failure -> (eventsOnly [], Ran (Left failure))
            Right (g, state) ->
                Ran
                    <$> act
                        (Loaded g state {seen = state.seen <> logged.seen} (first :| rest) logged.rows)

{- | The live runs among these logs, with their notes: one that does not read
or replay holds no worktree, as a dead run must never block one.
-}
heldIn :: [(RunId, Either Log.Unread Log.Logged)] -> [Place.Held]
heldIn logs =
    [ Place.Held state.run state.start.notes
    | (state, Fold.RunActive, _) <- placedStates logs
    ]

{- | The run here: the live run the store places at this worktree's top,
else the run it placed there last, which ended.
-}
runAt :: (Log :> es) => FilePath -> Eff es (Maybe RunId)
runAt top = liveAt top >>= maybe (Log.lastAt top) (pure . Just)

-- | The run of the worktree here ('runAt'): none in no worktree.
runHere :: (Git :> es, Log :> es) => Eff es (Maybe RunId)
runHere = worktreeHere >>= either (const (pure Nothing)) runAt

-- | The live run the store places at this worktree's top ('heldIn'), read without the lock.
liveAt :: (Log :> es) => FilePath -> Eff es (Maybe RunId)
liveAt top = fmap (.run) . listToMaybe . heldIn <$> (logsOf =<< Log.activeAt top)

-- | Each run's log, read without the lock.
logsOf ::
    (Log :> es) => [RunId] -> Eff es [(RunId, Either Log.Unread Log.Logged)]
logsOf = traverse (\run -> (run,) <$> Log.readUntil run Nothing)

-- | A run command's outcome: no run to command, or the command's own.
data Ran a = NoRun | Ran (Either Failure a)

orNoRun :: Ran a -> Either Failure a
orNoRun = \case
    NoRun -> Left noRun
    Ran result -> result

noRun :: Failure
noRun =
    Failure
        BadInput
        "no run in this worktree"
        "no state init ran here"
        (pure initFix)

{- | A command that found no run here ('noRun') fixed by what the session
@STATE_SESSION@ names: its bound run's worktree, else the init its lead skill
begins. Only @main@ knows the command line, so the fix is named there.
-}
noRunAware ::
    (Shell es) => [Text] -> Eff es (Either Failure a) -> Eff es (Either Failure a)
noRunAware argv act =
    act >>= \case
        Left failure
            | failure == noRun ->
                Left . (\unbound -> failure {fixes = Route.initFixes unbound})
                    <$> unboundHere (rerunWith [] argv)
        result -> pure result

-- | What the session knows with no run here, for this command ('Route.Unbound').
unboundHere :: (Shell es) => Text -> Eff es Route.Unbound
unboundHere command = do
    slot <- stateSession >>= (`slotFor` Main)
    slotBinding slot >>= \case
        Just run -> maybe (Route.BoundGone run) (`Route.BoundAt` command) <$> standingRun run
        Nothing -> Route.NewRun . fromMaybe EngineerSkill <$> skillBegun slot

{- | A log replayed under the flow its first line starts, with the graph
that replays it, which its appends then walk: the flow's current graph. A log
it refuses tells why.
-}
replayed :: RunId -> NonEmpty Envelope -> Either Failure (OpenGraph, RunState)
replayed = replayedBy replay

{- | 'replayed', each line the flow's graph has no edge for dropped
('Fold.replayLenient'): only a line that needs no edge, as a gap's status or
source does, may be appended to the run it reaches.
-}
replayedLeniently ::
    RunId -> NonEmpty Envelope -> Either Failure (OpenGraph, RunState)
replayedLeniently = replayedBy Fold.replayLenient

replayedBy ::
    (OpenGraph -> NonEmpty Envelope -> Either Fold.Refusal RunState) ->
    RunId ->
    NonEmpty Envelope ->
    Either Failure (OpenGraph, RunState)
replayedBy replaying run logged@(first :| _) = case Fold.runStart first.event of
    Nothing -> Left (unreplayed run notStarted)
    Just start ->
        let current = graphOf (runFlowName start.flow)
         in case replaying current logged of
                Right state -> Right (current, state)
                -- Any Fuel: only what and why are read.
                Left refusal ->
                    Left
                        (unreplayed run (explain current (strictness start) unrecorded Out refusal))

{- | @state init@: idempotent, as a retried brief runs it again: the live
run in these notes at this worktree, or at its own ('Place.childWorktree'),
resumes. A child names its parent's run, which must exist before this one
starts. A worktree holds one live run: init places one beside another
('Place.place') in a worktree of its own, or refuses it, deciding under the
store's write lock over the live runs it reads there, so two inits at once
never both start.

On success it prints two lines, the second the interface a hook parses,
the run's binding ('renderBinding'), then, for a run in a worktree of its
own, the @cd@ to it, where every later command runs:

> started <id>            (or: resumed <id>)
> run <id>
> cd <its worktree>
-}
initRun :: (Shell es) => FilePath -> InitArgs -> Eff es (Either Failure Text)
initRun here args = do
    -- Every read before the first write, the first refusal told.
    inThese <- placedStates <$> (logsOf =<< Log.inNotes notes)
    began <- startOf args
    repo <- originRepoHere
    home <- stateHomeHere
    budget <- runDeadline
    offered <- spawnerOffered
    case (,,) <$> topPath here <*> began <*> budget of
        Left failure -> pure (Left failure)
        Right (worktree, Begin {principal, flow, fuel}, deadline) -> case notesHeld home worktree inThese of
            Left failure -> pure (Left failure)
            -- A retry after the parent's spawned or the worktree's add failed does it now.
            Right (Just (run, at)) -> do
                FileSystem.createDirectory notes
                stamp <- now
                opened home principal "resumed" run at stamp.head
            Right Nothing -> do
                FileSystem.createDirectory notes
                stamp <- now
                fresh <- newRunId
                let own = ownWorktree home fresh
                    start at =
                        Start
                            { flow
                            , notes = notes
                            , principal
                            , interface = interfaceOf principal <> offered
                            , worktree = at
                            , repo
                            , deadline
                            }
                    -- The goal is the user's first instruction. The run starts at
                    -- its root's Fuel step: a Fuel given takes it at once.
                    begun at =
                        concat
                            [ [Started (start at)]
                            , [ Instructed (Instruction GoalInstruction text) Nothing | text <- toList args.goal
                              ]
                            , [Took mempty (outcome (LevelSet level)) | level <- toList fuel]
                            ]
                result <- Log.appendingAt here fresh $ \others -> \case
                    Right Log.Logged {rows = 0} ->
                        case placed principal worktree own (Place.heldBy fresh (heldIn others)) of
                            Right at -> (eventsOnly (zipWith (stamped stamp Cli fresh) [1 ..] (begun at)), Right at)
                            Left failure -> (eventsOnly [], Left failure)
                    -- Eight random hex digits may meet a run of the same id.
                    _ ->
                        ( eventsOnly []
                        , Left
                            ( Failure
                                Outage
                                ("run id " <> runIdText fresh)
                                "another run in the store has it"
                                (pure "retry the same state init")
                            )
                        )
                either
                    (pure . Left)
                    (\at -> opened home principal "started" fresh at stamp.head)
                    result
  where
    -- Its own worktree added before the parent takes the child, as the parent's spawned names it.
    opened home principal verb run at sha = do
        next <-
            if Just at == ownWorktree home run
                then fmap (const (cdLine at)) <$> ownWorktreeAdded at sha
                else pure (Right nextLine)
        case next of
            Left failure -> pure (Left failure)
            Right line ->
                fmap (const (runLines verb run <> line))
                    <$> takenBy principal run at
    -- The run line only once the parent took the child: a refused child binds nothing.
    takenBy principal run at = case principal of
        ByRole parent _ _ -> case parent.link of
            InFan task -> (() <$) <$> spawnedIn parent.run run task (absPathText at)
            -- No fan-out to tell: the store's runs.parent links it.
            Direct -> pure (Right ())
        ByUser _ -> pure (Right ())
        ByCaller _ -> pure (Right ())
    notes = shellPathText args.notes
    -- A subagent has no wakes, notifications or background of its own (#351 s4). Hooks
    -- run in it, but a child's hand-back is its own state's to record in the parent.
    interfaceOf = \case
        ByUser _ -> Set.fromList [Ask.AskUser, Ask.Await, Ask.Notify, Ask.Hooks, Ask.Background]
        ByRole {} -> Set.empty
        ByCaller _ -> Set.empty
    -- Where the new run starts, by 'Place.place': its own worktree needs the kernel's directory.
    placed principal worktree own held = case Place.place principal held of
        Place.Here -> Right worktree
        Place.Own -> maybe (Left noStateHome) Right own
        Place.Refuse holder -> Left (initRefused principal ("--notes " <> Text.pack notes) holder)
    notesHeld home worktree runs =
        case ( [ (state, at)
               | (state, Fold.RunActive, at) <- runs
               , at == worktree || Just at == ownWorktree home state.run
               ]
             , [(state, at) | (state, Fold.RunActive, at) <- runs, at /= worktree]
             , [ (state, refusal)
               | (state, standing, at) <- runs
               , at == worktree || Just at == ownWorktree home state.run
               , Just refusal <- [Place.ended state.run standing]
               ]
             ) of
            ((state, at) : _, _, _) -> Right (Just (state.run, at))
            -- Live elsewhere: init --resume takes it over, in its worktree while that is one, else here.
            ([], (state, at) : _, _) ->
                Left
                    ( Failure
                        BadInput
                        ("--notes " <> Text.pack notes)
                        ("unfinished run " <> runIdText state.run <> " keeps them in " <> pathText at)
                        (pure (resumeInit state.run))
                    )
            -- One that ended leaves its notes to no other start here: a 10x's next round gives its engineer a fresh dir.
            ([], [], (state, refusal) : _) ->
                Left
                    ( placeRefused
                        ("--notes " <> Text.pack notes <> ", run " <> runIdText state.run)
                        refusal
                    )
            ([], [], []) -> Right Nothing

{- | The kernel's directory ('stateHome'), its symlinks resolved, as a child
run's own worktree is named under it ('Place.StateHome'); none where neither
@XDG_STATE_HOME@ nor @HOME@ is absolute.
-}
stateHomeHere ::
    (Environment :> es, RoFileSystem :> es) => Eff es (Maybe Place.StateHome)
stateHomeHere =
    (stateHome <$> lookupEnv "XDG_STATE_HOME" <*> lookupEnv "HOME")
        >>= traverse (fmap Place.StateHome . FileSystem.resolved)

-- | The run's own worktree, were it a child placed in one ('Place.childWorktree').
ownWorktree :: Maybe Place.StateHome -> RunId -> Maybe AbsPath
ownWorktree home run = (`Place.childWorktree` run) =<< home

noStateHome :: Failure
noStateHome =
    Failure
        Outage
        "the child's own worktree"
        "neither XDG_STATE_HOME nor HOME is an absolute path, so it has no place"
        (pure "export HOME, then retry the same state init")

{- | The next line of a run in a worktree of its own, its @cd@ in the
command: a lead that chains its next calls behind init in the parent's
directory would hit the parent run with a bare @cd@ line.
-}
cdLine :: AbsPath -> Text
cdLine at = "next: cd " <> pathWord (absPathText at) <> " && state next\n"

{- | A child run's own worktree at its path, detached at HEAD, where git
has none: a retry finds the one it added. A worktree removed by hand, which
git still records, is pruned first, as git refuses its path.
-}
ownWorktreeAdded ::
    (Git :> es, RoFileSystem :> es) =>
    AbsPath -> Maybe Sha -> Eff es (Either Failure ())
ownWorktreeAdded at sha =
    isWorktree at >>= \case
        True -> pure (Right ())
        False -> case sha of
            Nothing ->
                pure
                    ( Left
                        ( refused
                            "HEAD names no commit to start it at"
                            (pure "commit, then retry the same state init")
                        )
                    )
            Just commit' ->
                Git.worktreePrune >>= \case
                    Left why -> pure (Left (gitRefused why))
                    Right () -> Bifunctor.first gitRefused <$> Git.worktreeAdd (absPathText at) commit'
  where
    gitRefused why = refused why (pure "retry the same state init")
    refused = Failure Outage ("the child's own worktree " <> pathText at)

{- | The run's own worktree removed once it is over, its changes with it:
nothing for a run that has none, or one already gone. It stays while
another live run works there ('Place.heldBy'), as one resumed or started
in it after this run ended does. That and what git refused are told, never
failing the command that ended the run. Run it last, as it may remove the
directory the command runs in.

The live runs are read without the lock: a run taking the worktree over
during the removal is a race too rare to lock git's removal for.
-}
ownWorktreeRemoved ::
    (Environment :> es, Git :> es, Log :> es, RoFileSystem :> es) =>
    RunId -> Eff es Text
ownWorktreeRemoved run = do
    home <- stateHomeHere
    case ownWorktree home run of
        Nothing -> pure ""
        Just at ->
            isWorktree at >>= \case
                False -> pure ""
                True -> do
                    live <- heldIn <$> (logsOf =<< Log.activeAt (absPathText at))
                    case Place.heldBy run live of
                        Just other -> pure (stays at (holds other))
                        Nothing ->
                            Git.worktreeRemove (absPathText at) <&> \case
                                Right () -> ""
                                Left why -> stays at why
  where
    stays at why = "worktree " <> pathText at <> " stays: " <> why <> "\n"

-- | Whether a worktree's top is at this path.
isWorktree :: (Git :> es, RoFileSystem :> es) => AbsPath -> Eff es Bool
isWorktree at = (== Just (absPathText at)) <$> toplevelAt (absPathText at)

{- | Why a run may not start at this worktree another live run holds: a
child of another parent is told where it gets one of its own.
-}
initRefused :: Principal -> Text -> Place.Held -> Failure
initRefused principal what held = case principal of
    ByRole parent _ _ ->
        Failure
            BadInput
            what
            (holds held)
            ( pure
                ( "run this init from run "
                    <> runIdText parent.run
                    <> "'s worktree, where its child gets a worktree of its own, or from a worktree no run holds"
                )
            )
    ByUser _ -> placeRefused what (Place.HeldBy held)
    ByCaller _ -> placeRefused what (Place.HeldBy held)

-- | Each run's state, standing and the worktree its log places it at; one that does not read or replay is none.
placedStates ::
    [(RunId, Either Log.Unread Log.Logged)] -> [(RunState, Fold.Standing, AbsPath)]
placedStates logs =
    [ (state, Fold.standingOf state, worktreeOf state.start (first :| rest))
    | (run, Right Log.Logged {events = first : rest}) <- logs
    , Right (_, state) <- [replayed run (first :| rest)]
    ]

{- | Why a run may not work at this worktree, with the fix: the one builder
of the refusals of init, init --resume and move, told of what the call
named: an init's notes dir, the run taken over, a move's target.
-}
placeRefused :: Text -> Place.Refusal -> Failure
placeRefused what = \case
    Place.Stopped run stop ->
        Failure
            BadInput
            what
            ("it stopped: " <> stopText stop <> ", so it works in no worktree")
            (pure (reopenInit run "\"<why>\"" <> " takes it over where it stopped"))
    Place.Finished ->
        Failure
            BadInput
            what
            "it finished, so it works in no worktree"
            (pure "state init --notes <a new dir> starts a new run")
    Place.HeldBy held ->
        Failure
            BadInput
            what
            (holds held)
            (pure "state next goes on with it, or state stop <reason> <why> ends it")

-- | Why a worktree is held: by the live run, whose notes are named.
holds :: Place.Held -> Text
holds held =
    "the worktree holds unfinished run "
        <> runIdText held.run
        <> " in "
        <> Text.pack held.notes

{- | @state init --resume <run>@: the run taken over, a stopped one reopened
when @--reopen@ says why ('relocated'). It stays at the worktree its log
places it in while that still is one, which the @cd@ line names, whichever
worktree the caller is in: only @state move@ moves a run whose worktree
stands. A run whose worktree is gone moves to this one, but a child's own
worktree under the state home is told how to add it back. Then its
registered files the notes dir lost are restored ('restored'), its run line
printed, which binds the caller ('Hook.bindOf'), then its resume packet and
the run line again: the bind survives a @head@ or a @tail@ of the long
output.
-}
takeOverRun ::
    (Shell es) => RunId -> Maybe Text -> FilePath -> Eff es (Either Failure Text)
takeOverRun run reopen here = do
    own <- (`ownWorktree` run) <$> stateHomeHere
    at <-
        onLog
            (\_ loaded -> ([], Right (worktreeOf loaded.state.start loaded.logged)))
            run
    case at of
        Right placed ->
            isWorktree placed >>= \case
                True -> takenOver (Right placed) (cdLine placed)
                False | Just placed == own -> pure (Left (ownGone placed))
                False -> takenOverHere
        Left _ -> takenOverHere
  where
    takenOverHere = takenOver (topPath here) ""
    takenOver top cd =
        either (pure . Left) (relocated ("run " <> runIdText run) run reopen) top >>= \case
            Left failure -> pure (Left failure)
            Right loaded -> do
                files <- restored loaded
                packet <- resumePacket (Just run) Nothing
                pure
                    ( ( \text -> runLines "resumed" run <> files <> cd <> text <> renderBinding run <> "\n"
                      )
                        <$> packet
                    )
    ownGone path =
        Failure
            BadInput
            ("run " <> runIdText run)
            ("its own worktree " <> pathText path <> " is gone")
            -- Git still records a worktree whose directory was deleted, and refuses its path until pruned.
            ( pure
                ( "git worktree prune && git worktree add --detach "
                    <> pathWord (absPathText path)
                    <> ", then "
                    <> maybe (resumeInit run) (reopenInit run . shellWord) reopen
                )
            )

-- | What init prints of its run: the verb and the run, then the binding line a hook parses ('Hook.bindOf').
runLines :: Text -> RunId -> Text
runLines verb run =
    Text.unlines [verb <> " " <> runIdText run, renderBinding run]

{- | The run placed at this worktree, under the store's write lock over the
live runs there ('relocate'): reopened first when a why is given, then its
move logged when it was elsewhere, in one append. The fold alone refuses a
reopen: of a run that did not stop, or that finished. Its log as it was
before.
-}
relocated ::
    (Shell es) =>
    Text -> RunId -> Maybe Text -> AbsPath -> Eff es (Either Failure Loaded)
relocated what run reopen top = do
    repo <- FileSystem.inDirectory (absPathText top) originRepoHere
    onLogAt
        top
        ( \held stamp loaded ->
            let reopening = maybe [] (pure . Reopened) reopen
                logging events =
                    (loaded <$)
                        <$> record stamp loaded (repeat Cli) (Right (Plan events (\_ _ -> mempty)))
             in case commit stamp loaded (map (Cli,) reopening) of
                    Left refusal ->
                        (loaded <$)
                            <$> record stamp loaded [] (Left (Refusing (FoldRefused refusal)))
                    Right (_, reopened) ->
                        case relocate
                            run
                            (Fold.standingOf reopened.state)
                            (worktreeOf loaded.state.start loaded.logged)
                            top
                            held of
                            Stays -> logging reopening
                            Moves -> logging (reopening <> [WorktreeMoved top repo])
                            Place.Refused refusal -> ([], Left (placeRefused what refusal))
        )
        run
        <&> \case
            NoRun -> Left (noSuchRun run)
            Ran result -> result

{- | The files the run registered under its notes dir, of a kind that keeps
its bytes, each written from its newest snapshot where the notes dir lacks
it: a file there wins, as it may be newer. Each restored is named.
-}
restored :: (Shell es) => Loaded -> Eff es Text
restored loaded = do
    FileSystem.createDirectory notes
    Text.concat <$> traverse restore files
  where
    notes = loaded.state.start.notes
    files =
        filter
            (equalFilePath notes . takeDirectory . absPathText . (.ref.path))
            (keptFiles loaded.logged)
    restore file =
        Log.blob file.ref.sha256 >>= \case
            Nothing -> pure ""
            Just (Blob bytes) ->
                FileSystem.writeNew (absPathText file.ref.path) bytes <&> \case
                    True -> "restored " <> pathText file.ref.path <> "\n"
                    False -> ""

{- | @state move@: the worktree's run moves to the worktree the directory is
in, as a run started in the wrong worktree must. Its notes stay, so the
parent's and the children's logs still name them; the parent's record of the
child's worktree goes stale, which nothing reads. Only the move is logged:
hooks and commands find the run where the store places it.
-}
moveRun :: (Shell es) => FilePath -> FilePath -> Eff es (Either Failure Text)
moveRun here target = do
    -- Every read before the first write, the first refusal told.
    run <- runAt here
    to <- worktreeAt target
    case (,)
        <$> maybe (Left noRun) Right run
        <*> (topPath =<< elsewhere =<< to) of
        Left failure -> pure (Left failure)
        Right (moving, toTop) ->
            relocated (Text.pack target) moving Nothing toTop
                <&> fmap
                    ( const
                        ("moved " <> runIdText moving <> " to " <> pathText toTop <> "\n" <> nextLine)
                    )
  where
    elsewhere toTop
        | equalFilePath toTop here =
            Left
                ( Failure
                    BadInput
                    (Text.pack target)
                    "it is this worktree, which holds the run already"
                    (pure "state next")
                )
        | otherwise = Right toTop

-- | The worktree the run's log last names: the last it moved to, else its start's.
worktreeOf :: (Foldable t) => Start -> t Envelope -> AbsPath
worktreeOf start logged = fst (placeOf start logged)

{- | The worktree's top as the log keeps it. Git names its top absolute and
normalised, so a refusal is git's fault, told as an outage.
-}
topPath :: FilePath -> Either Failure AbsPath
topPath top =
    maybe
        ( Left
            ( Failure
                Outage
                ("git's worktree top " <> Text.pack top)
                "it is not an absolute, normalised path"
                (pure "run state from a worktree git names by its absolute path")
            )
        )
        Right
        (absPath top)

{- | The GitHub repo of the current directory's @origin@, if it names one: a
repo with no @origin@, or another host's, has none.
-}
originRepoHere :: (Git :> es) => Eff es (Maybe Repo)
originRepoHere = either (const Nothing) originRepo <$> Git.originUrl

-- | The top of the worktree a directory is in.
worktreeAt ::
    (Git :> es, RoFileSystem :> es) =>
    FilePath -> Eff es (Either Failure FilePath)
worktreeAt dir =
    maybe (Left noWorktree) Right <$> toplevelAt dir
  where
    noWorktree =
        Failure
            BadInput
            (Text.pack dir <> " is in no git worktree")
            "git finds none there"
            (pure "git worktree add <dir> <branch>, then state move <dir>")

{- | The child's @spawned@, appended to its parent's log under the parent's
lock, by an id hashed from both runs: a retried init appends it once. Its
task is named beside the parent's breakdown that holds it.
-}
spawnedIn ::
    (Shell es) =>
    RunId -> RunId -> ChildTask TaskId -> FilePath -> Eff es (Either Failure ())
spawnedIn parent child task worktree =
    Monad.void
        <$> onLog
            ( \stamp run ->
                record
                    stamp
                    run
                    [source]
                    ( unlogged
                        ( Bifunctor.bimap
                            (explainIn run.g run.state)
                            (\ref -> Plan [Spawned (Child child ref worktree)] (\_ _ -> mempty))
                            (traverse (Fold.taskRefIn run.state) task)
                        )
                    )
            )
            parent
  where
    source = Hook (digestOf [runIdText parent, runIdText child])

{- | A reopen's first write: the child's @reopened@, before the lead's
records of it, as init writes the child before its parent ('spawnedIn').
The lead's plan is folded first, unwritten, so one it refuses writes
nothing. Keyed on both runs and the child's stop, a rerun after a crash
writes it once and goes on to the lead's records. A reopen that already
holds writes nothing here.
-}
reopenedFirst :: (Shell es) => TaskId -> OneLine -> Eff es (Either Failure ())
reopenedFirst task why =
    onRun (\stamp run -> ([], reopenTarget stamp run)) >>= \case
        NoRun -> pure (Left noRun)
        Ran (Left failure) -> pure (Left failure)
        Ran (Right Nothing) -> pure (Right ())
        Ran (Right (Just (parent, child))) -> onLog (childReopened parent) child
  where
    reopenTarget stamp run = do
        plan <- retryPlan run.state (nextAsk run) task Reopen why
        Bifunctor.bimap
            (explainIn run.g run.state)
            ( const
                (listToMaybe [(run.state.run, child) | Event.Resumed child _ <- plan.events])
            )
            (commit stamp run (map (Cli,) plan.events))
    childReopened parent stamp run =
        record
            stamp
            run
            [ Hook
                ( digestOf
                    [ runIdText parent
                    , runIdText run.state.run
                    , maybe "" tshow (lastStop (keptLines run))
                    , "reopened"
                    ]
                )
            ]
            (Right (Plan [Reopened (oneLineText why)] (\_ _ -> mempty)))
            <&> (() <$)
    lastStop logged = listToMaybe (reverse [line.seq | line <- logged, Stopped _ <- [line.event]])

-- | Who starts a run, its flow, and the Fuel given it: a child's task gives one, the 10x's is fixed, a user's other run takes one at its Fuel step.
data Begin = Begin
    { principal :: Principal
    , flow :: RunFlow
    , fuel :: Maybe Fuel
    }

{- | Who starts the run, and its flow: a child runs its task's flow, at its
task's Fuel, the task read from the parent's log.
-}
startOf :: (Shell es) => InitArgs -> Eff es (Either Failure Begin)
startOf args = case args.origin of
    FromUser shape -> pure (Right (atFixedFuel (ByUser shape)))
    FromCaller shape -> pure (Right (atFixedFuel (ByCaller shape)))
    FromParent parent ->
        parentStarts parent >>= \case
            Left failure -> pure (Left failure)
            Right () ->
                onLog (\_ run -> ([], childStart parent args.flow run.g run.state)) parent.run
  where
    atFixedFuel principal = atItsFuel principal (namedOrDefault args.flow)

-- | The flow an init names, else the default one.
namedOrDefault :: Maybe RunFlow -> RunFlow
namedOrDefault = fromMaybe (Leads defaultLed)

-- | A run that settles its own Fuel, unless its flow fixes one.
atItsFuel :: Principal -> RunFlow -> Begin
atItsFuel principal flow = Begin principal flow (fixedFuel (runFlowName flow))

-- | The parent run must have started.
parentStarts :: (Log :> es) => Parent -> Eff es (Either Failure ())
parentStarts parent =
    Log.exists parent.run <&> \case
        True -> Right ()
        False ->
            Left
                ( Failure
                    BadInput
                    ("--parent " <> runIdText parent.run)
                    "no such run in the run store"
                    (pure initLineFix)
                )

{- | The child's principal, its flow and its Fuel. A fan-out's child takes
its task's shape, flow and Fuel. A child with no task, of a parent at the
fork of @route.delegate@, is handed the request whole: its plan is
the parent's, so it runs on past confirm. Else it is a direct child, of a
parent at no fan-out. Either opens its own PR, runs the flow named (else the
default) and settles its own Fuel; a direct child its plan too, as a user's
run does.
-}
childStart ::
    Parent -> Maybe RunFlow -> OpenGraph -> RunState -> Either Failure Begin
childStart parent named g state = case parent.link of
    InFan (Tasked taskId) -> do
        task <- childTask g taskId state
        flow <- childFlow named task
        Right (Begin (ByRole parent task.shape task.plan) flow (Just task.fuel))
    InFan Untasked -> taskless
    Direct -> taskless
  where
    -- A child naming no task: the parent's position decides its link.
    taskless = case (Fold.forkingAt g state, Fold.fanAt state.at) of
        (Just _, _) -> untasked (InFan Untasked) ParentDecided
        (Nothing, Just _) ->
            Left
                ( Failure
                    BadInput
                    ("--parent " <> runIdText parent.run)
                    "its run is at a fan-out: a child takes one of its tasks"
                    (pure initLineFix)
                )
        (Nothing, Nothing) -> untasked Direct ChildConfirms
    untasked link plan =
        Right
            ( atItsFuel
                (ByRole (Parent parent.run link) OwnPr plan)
                (namedOrDefault named)
            )

-- | The parent's task the child runs: the parent must have it in a breakdown.
childTask :: OpenGraph -> TaskId -> RunState -> Either Failure Task
childTask g taskId state = maybe (Left notOne) (Right . (.held)) (Fold.taskHolder state taskId)
  where
    notOne =
        Failure
            BadInput
            ("--task " <> taskIdText taskId)
            ( explainIn
                g
                state
                (Fold.FanRefused (Task.WorkRefused (Work.ChildGraph (Work.Unknown taskId))))
            ).why
            (pure initLineFix)

{- | The task's flow; a @--flow@ named must be that one, and a review
task's names what it reviews.
-}
childFlow :: Maybe RunFlow -> Task -> Either Failure RunFlow
childFlow named task = case named of
    Nothing -> maybe (Left untargetedReview) (Right . Leads) (ledOf task.flow)
    Just asked
        | runFlowName asked == task.flow -> Right asked
        | otherwise ->
            Left
                ( Failure
                    BadInput
                    ("--flow " <> Codec.flowText (runFlowName asked))
                    ( "task "
                        <> taskIdText task.id
                        <> " runs the "
                        <> Codec.flowText task.flow
                        <> " flow"
                    )
                    ( pure
                        ( "state brief "
                            <> Codec.flowText task.flow
                            <> " --task "
                            <> taskIdText task.id
                            <> ", in the parent's worktree, prints the init line"
                        )
                    )
                )

initLineFix :: Text
initLineFix = "state brief engineer, in the parent's worktree, prints the init line"

inWorktree ::
    (Git :> es) =>
    (FilePath -> Eff es (Either Failure a)) -> Eff es (Either Failure a)
inWorktree act = worktreeHere >>= either (pure . Left) act

now :: (Clock :> es, Environment :> es, Git :> es) => Eff es Stamp
now =
    Stamp
        <$> Clock.now
        <*> Git.headSha
        <*> stateSession

-- | The session @STATE_SESSION@ names, if any.
stateSession :: (Environment :> es) => Eff es (Maybe SessionId)
stateSession = (parseSessionId . Text.pack =<<) <$> lookupEnv "STATE_SESSION"

-- | Short and random: eight hex digits from the kernel's entropy.
newRunId :: (Random :> es) => Eff es RunId
newRunId = do
    bytes <- randomBytes 4
    let hex =
            Text.pack
                ( concatMap
                    (\b -> (if b < 16 then ('0' :) else id) (showHex b ""))
                    (BS.unpack bytes)
                )
    maybe (throwIO (userError "a hex run id did not parse")) pure (parseRunId hex)

{- | A run holding a row this state cannot read, as a newer state wrote it:
every append to it is refused until state is upgraded.
-}
unreadRefusal :: RunId -> Log.Unread -> Failure
unreadRefusal run unread =
    Failure
        BadInput
        ("run " <> runIdText run <> " has an event this state cannot read")
        (unreadText unread)
        (pure "upgrade state")

unreadText :: Log.Unread -> Text
unreadText unread =
    "seq "
        <> tshow unread.seq
        <> ", type "
        <> unread.eventType
        <> " (schema_version "
        <> tshow unread.schemaVersion
        <> ")"

-- | A log whose events read but the flow refuses: written by another kernel, or edited by hand.
unreplayed :: RunId -> Failure -> Failure
unreplayed run refusal =
    Failure
        BadInput
        ("run " <> runIdText run <> " does not replay")
        (refusal.what <> " - " <> refusal.why)
        ( pure
            ( "state dump "
                <> runIdText run
                <> " prints its events; state init --notes <a new dir> starts afresh"
            )
        )

rendered :: Steps -> Block -> FlowName -> Text
rendered steps block flow = case block of
    States -> Render.states g steps
    Mermaid -> mermaid g
    Kinds -> Render.kinds
    StopRule -> Render.stopRule
    PlanWrong -> Render.planWrong
    HooksRule -> Render.hooksRule
    Gaps -> Render.gaps
    ReviewHandback -> renderBlock exampleBlock
    InitLine -> initLineOf flow <> "\n"
  where
    g = graphOf flow

-- | The top of the worktree the current directory is in, where the store places its run.
worktreeHere :: (Git :> es) => Eff es (Either Failure FilePath)
worktreeHere =
    Bifunctor.first
        ( \why ->
            Failure
                BadInput
                "not inside a git work tree"
                why
                (pure "cd <worktree>; state keeps one run per worktree")
        )
        <$> Git.toplevel

-- | The PR the worktree's run reads ('prRefHere').
runPrRef :: (Shell es) => Eff es PrRef
runPrRef = prRefHere <$> runFlowHere

{- | The PR a run reads, by its start ('prRef'): a round or a review of a PR
reads it by URL. No run, or a log that does not replay, reads the branch's
PR, as before rounds.
-}
prRefHere :: Maybe (RunFlow, Shape) -> PrRef
prRefHere = maybe BranchPr (uncurry prRef)

-- | The worktree's run's flow and shape: 'Nothing' with no run, or a log that does not replay.
runFlowHere :: (Shell es) => Eff es (Maybe (RunFlow, Shape))
runFlowHere =
    onRun (\_ run -> ([], Right (run.state.start.flow, Fold.shape run.state)))
        <&> \case
            Ran (Right here) -> Just here
            Ran (Left _) -> Nothing
            NoRun -> Nothing

{- | The run's PR on GitHub and the lines it changes, each 'Nothing' when
it cannot be read, with a line saying why, and its running children's logs.
-}
readFacts :: (Shell es) => Eff es (Facts, [Text])
readFacts = do
    here <- runFlowHere
    reply <- Gh.prView (prRefHere here)
    (ended, lastLogged) <- partitionEithers <$> childLogs
    launcher <- relayLauncher
    let facts lines' pr = Facts lines' pr ended lastLogged launcher
    case pullRequestOf reply of
        Left why -> pure (facts Nothing Nothing, ["PR sync skipped - " <> why])
        Right Nothing -> pure (facts Nothing Nothing, [])
        Right (Just pr) ->
            Git.headSha >>= \case
                Nothing -> pure (facts Nothing (Just pr), [unknownLines "HEAD has no commit"])
                Just head' ->
                    Git.diffCounts (changedSince (fst <$> here) pr) head' >>= \case
                        Right counts -> pure (facts (Just (changed counts.lines)) (Just pr), [])
                        Left why -> pure (facts Nothing (Just pr), [unknownLines why])

{- | What the slice's workers changed, read from git before its merge is
logged: from its first worker's base to its last one's head
('Slice.revisionsIn'), as the merge commit may hold other slices' work too.
Read here, as every worktree shares the repo's commits and the slice's may be
gone. None with no run here or no revisions logged; a git failure warns.
-}
sliceCounts :: (Shell es) => SliceId -> Eff es (Maybe LineCounts, Text)
sliceCounts slice =
    runHere >>= \case
        Nothing -> pure (Nothing, "")
        Just run ->
            Log.readUntil run Nothing >>= \case
                Left _ -> pure (Nothing, "")
                Right logged -> case Slice.revisionsIn slice logged.events of
                    Nothing -> pure (Nothing, "")
                    Just (base, head') ->
                        Git.diffCounts (Git.BaseCommit base) head' <&> \case
                            Right counted -> (Just counted, "")
                            Left why -> (Nothing, unknownLines why <> "\n")

-- | Why a diff's lines were not counted, as a command prints it.
unknownLines :: Text -> Text
unknownLines why = "changed lines unknown - " <> why

{- | What a run's changed lines count from. A review of a PR counts from
the PR's base commit, as GitHub's PR diff does: its base branch may be
gone, as a stacked PR's is once the PR under it merges. Any other run
counts from its base branch on origin.
-}
changedSince :: Maybe RunFlow -> PullRequest -> Git.Since
changedSince flow pr = case flow of
    Just (Reviews (ReviewsPr _)) -> Git.BaseCommit pr.baseOid
    Just (Reviews (ReviewsFrom _)) -> onOrigin
    Just (Leads _) -> onOrigin
    Nothing -> onOrigin
  where
    onOrigin = Git.OriginBranch pr.draft.base

{- | The write @state next@ logs at a review's @gather@, read before the
lock, as GitHub may take its whole timeout: none when the run here stands
elsewhere, or there is no run here, which the locked read tells. What a
review started by a run inherits is by that run's log ('Fold.gatherWrite'):
a parent log that does not read refuses, and nothing is written. Beside
the write, the lines the gather tells ('gatherSources').
-}
gatheredHere :: (Shell es) => Eff es (Either Failure ([Event], [Text]))
gatheredHere =
    runHere >>= \case
        Nothing -> pure (Right mempty)
        Just run ->
            startedAs run >>= \case
                Just start@Start {flow = Reviews _} ->
                    replayedRun run >>= \case
                        Right state -> case gatherAt state of
                            Nothing -> pure (Right mempty)
                            Just at ->
                                parentLog (parentRun start.principal) >>= \case
                                    Left failure -> pure (Left failure)
                                    Right parent ->
                                        fmap (Bifunctor.first (Fold.gatherWrite at.scope parent))
                                            <$> gatherSources at
                        -- The locked read tells a log that does not replay.
                        Left _ -> pure (Right mempty)
                Just Start {flow = Leads _} -> pure (Right mempty)
                Nothing -> pure (Right mempty)

-- | The log of the run that started a review, read without the lock: none with no parent.
parentLog :: (Log :> es) => Maybe RunId -> Eff es (Either Failure [Envelope])
parentLog = \case
    Nothing -> pure (Right [])
    Just parent -> fmap toList <$> wholeLog parent

{- | The gather's write as the lock finds the run: none once another
@state next@ took it past @gather@, which logged it then.
-}
stillAtGather :: RunState -> [Event] -> [Event]
stillAtGather state gathered = maybe [] (const gathered) (gatherAt state)

-- | A review run standing at its @gather@: the target it reviews, and the scopes the step sits in.
data AtGather = AtGather {target :: ReviewTarget, scope :: ScopePath}

gatherAt :: RunState -> Maybe AtGather
gatherAt state = case state.start.flow of
    Leads _ -> Nothing
    Reviews target -> case state.at of
        At place
            | place.name == stepName ReviewRun.GatherSources ->
                Just (AtGather target place.scope)
            | otherwise -> Nothing
        Out -> Nothing
        Exit -> Nothing

{- | Every source a review's gather reads itself, then the earlier findings
of its PR: the events @state next@ logs at @gather@, in one write
('Fold.gatherWrite' adds the rest). A PR's sources come from GitHub, its
base and head fetched first when the repo lacks them; a diff with no PR
has none of a PR's, and asks GitHub nothing. A read that fails is an outage, and nothing
is logged. The one exception is an optional source GitHub refuses to show
while the rest of its reply reads, its linked issues or its similar PRs:
that source is an empty body with a note saying it was not readable.
Beside the events, the lines it tells: why the diff's lines are not counted,
when git could not count them.
-}
gatherSources ::
    (Gh :> es, Git :> es, Ctx :> es) =>
    AtGather -> Eff es (Either Failure ([Event], [Text]))
gatherSources at =
    (Right <$> gathering at.target)
        `catches` [ Handler (\(Gh.GhOutage why) -> failed why)
                  , Handler (\(Ctx.CtxFailed why) -> failed why)
                  , Handler (\(GatherFailed why) -> failed why)
                  ]
  where
    failed why =
        pure
            ( Left
                ( Failure
                    Outage
                    "the review's gather"
                    (Text.strip why)
                    (pure "retry state next once GitHub, git and ctx work")
                )
            )

-- | Why a gather's read failed past its effect's own outage: a reply or folder that does not read.
newtype GatherFailed = GatherFailed Text
    deriving stock (Show)

instance Exception GatherFailed

gathering ::
    (Gh :> es, Git :> es, Ctx :> es) => ReviewTarget -> Eff es ([Event], [Text])
gathering = \case
    ReviewsPr url -> do
        pr <-
            readOr
                "a GitHub PR URL"
                (maybe (Left (Text.unpack (Codec.urlText url))) Right (prAddress url))
        reply <-
            readOr "the Gather reply" . Gather.parseGather
                =<< Gh.graphql (Gather.gatherQuery pr)
        fetched reply.baseOid Git.ShaOnOrigin
        fetched reply.headOid (Git.PullHead pr.number)
        let base = Event.Branch (Codec.shaText reply.baseOid)
        diff <- Ctx.branchDiff base reply.headOid
        commits <- readOr "ctx's similar file" (Gather.parseSimilarCommits diff.similar)
        similar <- case nonEmpty commits of
            Nothing -> pure ""
            Just found ->
                fmap (Gather.readableBody Gather.similarPrsBody)
                    . readOr "the SimilarPrs reply"
                    . Gather.parseSimilarPrs found
                    =<< Gh.graphql (Gather.similarPrsQuery pr.repo (fmap (.sha) found))
        let fromPr = Gather.fromPr reply
        mechanical
            base
            (Git.BaseCommit reply.baseOid)
            diff
            reply.headOid
            fromPr.lastPosted
            similar
            fromPr.sources
            <&> Bifunctor.first
                ( <>
                    [ FindingRaised (ReviewLog.At (ReviewLog.PostedIn e.posted)) e.finding
                    | e <- fromPr.earlier
                    ]
                )
    ReviewsFrom base -> do
        head' <-
            maybe (throwIO (GatherFailed "HEAD has no commit")) pure =<< Git.headSha
        diff <- Ctx.branchDiff base head'
        commits <- readOr "ctx's similar file" (Gather.parseSimilarCommits diff.similar)
        mechanical
            base
            (Git.NamedRef base)
            diff
            head'
            Nothing
            (Gather.similarCommitsBody commits)
            [ReviewLog.Body kind "" | kind <- Gather.prKinds]
  where
    mechanical base since diff headSha lastPosted similar fromPr = do
        files <- readOr "ctx's diff folder" (Gather.diffIndex diff.folder)
        let sources lines' =
                [ ReviewGathered ReviewLog.Gathered source
                | source <-
                    ReviewLog.DiffIndex
                        ReviewLog.Diff
                            { base = Just base
                            , headSha = Just headSha
                            , lastPosted
                            , files
                            , lines = lines'
                            }
                        : ReviewLog.Body ReviewLog.RepoRules diff.rules
                        : ReviewLog.Body ReviewLog.SimilarPrs similar
                        : fromPr
                ]
        Git.diffCounts since headSha <&> \case
            Right counts -> (sources (Just counts.lines), [])
            Left why -> (sources Nothing, [unknownLines why])
    fetched sha from =
        Git.fetchCommit sha from >>= either (throwIO . GatherFailed) pure
    readOr what = either (\why -> throwIO (GatherFailed (what <> ": " <> Text.pack why))) pure

{- | Each child the worktree's run counts running, by its own log, read under
its lock in turn: its run when over, else its run and its newest line's
time. A log that does not read is left out, so counts as running; the run's
own failure is its command's to tell.
-}
childLogs :: (Shell es) => Eff es [Either RunId (RunId, UTCTime)]
childLogs =
    onRun
        (\_ run -> ([], Right (map (.child) (foldMap Work.running run.state.fans))))
        >>= \case
            NoRun -> pure []
            Ran (Left _) -> pure []
            Ran (Right children) -> concat <$> traverse childLog children
  where
    childLog child =
        fromRight []
            <$> onLog
                ( \_ run ->
                    ( []
                    , Right
                        [ if Fold.over run.state
                            then Left child.run
                            else Right (child.run, lastActivity run.logged)
                        ]
                    )
                )
                child.run
