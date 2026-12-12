{- | The grammar of @state record@: every event a lead records by hand, its
arguments' usage and their parser. The CLI parses it and the advice prints
it, from this one table.
-}
module State.Protocol.Record (
    Recording (..),
    Recordable (..),
    Flag (..),
    Arity (..),
    recordables,
    usageOf,
    depsOf,
    recordCommand,
    recordFix,
    recordGone,
    goneCommand,
    failedHandback,
    failedPipe,
    failedCommand,
    commented,
    Option (..),
    Starts (..),
    commandOption,
    recordOption,
    goes,
    extend,
    extendOption,
    spawnChildOption,
    capRecords,
    capFixes,
    stopOption,
    reviewPlanDone,
    triageDone,
    sliceAddUsage,
    fixSliceAddUsage,
    shardAddUsage,
    shardDropUsage,
    shardDeferUsage,
    shardDeferCommand,
    concernRaiseCommand,
    concernDropFlag,
    shardDropCommand,
    causeOwnerCommand,
    causeSettledCommand,
    requirementAddUsage,
    gapSourceUsage,
    Slot (..),
    slotName,
    fillWith,
    slot,
    Args (..),
    option,
    options,
    switched,
) where

import Control.Monad qualified as Monad
import Data.Aeson.Key qualified as Key
import Data.Bifunctor qualified as Bifunctor
import Data.Char (ord)
import Data.Either (partitionEithers)
import Data.List.NonEmpty (NonEmpty (..))
import Data.List.NonEmpty qualified as NonEmpty
import Data.Map.Strict (Map)
import Data.Maybe (fromMaybe, isJust)
import Data.Set (Set)
import Data.Set qualified as Set
import Data.Text (Text)
import Data.Text qualified as Text
import Numeric (showHex)
import Numeric.Natural (Natural)
import State.Artifact (FileKind, parseUri, uriRule)
import State.Artifact qualified as Artifact
import State.Category.Flow (ScopePath, nameText, roleText, unqualify)
import State.Category.Fuel (
    Area,
    choices,
    parseByName,
    parseFuel,
 )
import State.Category.Graph (
    Arrow (..),
    Edge (..),
    Node (..),
    OpenGraph (..),
    Place,
    leaving,
    outOf,
    placeName,
 )
import State.Category.Meter (AtCap (..))
import State.Category.Path (landing)
import State.Category.Step (
    EventName (..),
    builtEvent,
    eventText,
    stateNameText,
 )
import State.FlowName (FlowName (..))
import State.Requirement (RequirementId)
import State.Requirement qualified as Requirement
import State.Review.Finding (
    CategoryCase (..),
    ConcernId,
    DecisionCase (..),
    Discard,
    DropReason,
    DropReasonCase (..),
    FindingId,
    Undecided (..),
    categoryCaseText,
    concernIdText,
    confidenceText,
    decisionCaseText,
    discarding,
    dropReasonCaseText,
    parseSeverity,
    parseUndecided,
    severityName,
    undecidedText,
 )
import State.Review.Finding qualified as Finding
import State.Review.Seed (TierRefusal (..), factSwitches, tierChoices, tieredBy)
import State.Role (drawnOutcomes)
import State.Role qualified as Role
import State.Run.Ask (flattened)
import State.Run.Codec (judgementText)
import State.Run.Codec qualified as Codec
import State.Run.Event (
    AgentGone (..),
    Branch (..),
    BreakdownTasks (..),
    Check (..),
    Commit (..),
    DraftPr (..),
    Event (..),
    Instruction (..),
    Judgement,
    Label (..),
    Need (..),
    Picks (..),
    Problem,
    RunId,
    Sha,
    Slice,
    SliceId,
    SliceMove,
    Task,
    TaskId (..),
    TaskRef,
    TaskState (..),
    Url (..),
    VerdictKey,
    parseRunId,
    parseVerbatim,
    runIdText,
    tookIn,
 )
import State.Run.Gap (
    Evidence (..),
    GapArea (..),
    GapDraft (..),
    gapKindText,
    gapSourceText,
    parseGapText,
    severityText,
 )
import State.Run.Gap qualified as Gap
import State.Run.IJson (IJsonRefusal (..), ijsonCap, parseIJson)
import State.Run.Id (EventRef (..), parseEventRef, parseSeq)
import State.Run.Stopgap (StopgapAt (..), parseStopgapKey, stopgapKeyRule)
import State.Run.Strictness (Strictness (..), byHand)
import State.Step.Artifact (
    NonBlank,
    nonBlankText,
    parseNamesOrNone,
    parseNonBlank,
    parsePrUrl,
    parseSha,
    parseTaskId,
    prUrlRule,
    shaRule,
 )
import State.Step.Build (Outcome (..), Sing (..))
import State.Step.Catalog qualified as Catalog
import State.Step.Fan (Outcome (..), Sing (..), fanOuts)
import State.Step.Fuel (Outcome (LevelSet), Sing (Fuel))
import State.Step.Gather (Outcome (..))
import State.Step.Plan (Outcome (..), Sing (..), parseCorrection)
import State.Step.Review (Outcome (..), Sing (..))
import State.Step.ReviewRun (Outcome (..), Sing (..))
import State.Step.Ship (Outcome (..), Sing (..))
import State.Step.Ticket (Outcome (..), Sing (..))

{- | An event to record. Most carry the commit the worktree is at, which only
the shell can read. A plan's event names its file: the shell registers it
as an artifact of this kind if it can read it, and a file it cannot read
refuses nothing. An event naming a task or a child names
the task's breakdown too, which the shell reads off the run.
-}
data Recording
    = Plain Event
    | AtHead (Sha -> Event)
    | NamesFile FileKind FilePath Event
    | {- | A gap, its area left to the step the run is at when not given, its
      reporter the run's role; its evidence lines are looked up first.
      -}
      Filing GapDraft
    | OnTask TaskId (TaskRef -> Event)
    | -- | The child's task as its @spawned@ names it, none for an untasked child.
      OnChild RunId (Maybe TaskRef -> Event)
    | -- | The task joins the breakdown the shell reads off the run ('State.Run.Fold.addedTo').
      AddsTask Task
    | {- | The task of this id, as the run holds it, edited: the shell logs
      it whole, beside its breakdown.
      -}
      ChangesTask TaskId (Task -> Task)
    | -- | The task's branch is at this commit: the shell prints it as @task <id> head <sha>@.
      HeadOf TaskId Sha
    | -- | An event naming these tasks, none to many, each by its breakdown.
      OnTasks [TaskId] ([TaskRef] -> Event)
    | {- | The need logged at this line is done, maybe with a note: closed in
      the run that logged it, under that run's lock.
      -}
      NeedDone EventRef (Maybe NonBlank)
    | {- | The task's PR moves to this state. The same merge again logs
      nothing ('State.Run.Fold.holdsAlready').
      -}
      MovesTask TaskId TaskState
    | {- | A slice joins the plan. Its fix problems as typed, each @--row@
      label and @--unmet@ id: the shell keys each id as 'Judging''s, and
      gives none when neither flag was typed.
      -}
      AddsSlice [Label] [RequirementId] (Maybe (NonEmpty Problem) -> Slice)
    | {- | The slice of this id, as the run holds it, edited, its fix problems
      typed as 'AddsSlice''s: the shell logs it whole.
      -}
      ChangesSlice
        SliceId
        [Label]
        [RequirementId]
        (Maybe (NonEmpty Problem) -> Slice -> Slice)
    | {- | The slice's move, given the slice's live version. One that holds
      already logs nothing ('State.Run.Work.Slice.holds').
      -}
      MovesSlice SliceId (Natural -> SliceMove)
    | -- | The requirement joins the run under the id the shell allocates off the run ('Requirement.nextId').
      AddsRequirement Requirement.Requirement
    | {- | Verdicts by requirement id: the shell keys each at its live
      requirement's version now, refusing an id unknown or dropped.
      -}
      Judging [(RequirementId, Judgement)] (Map VerdictKey Judgement -> Event)
    | {- | The fix's join, given the areas this round's fixers touched: the
      shell takes their union off the log ('State.Run.Fold.touchedSince').
      -}
      JoinsFix (Set Area -> Event)
    | {- | A pick's rows and verdicts, the verdicts keyed as 'Judging''s;
      with none typed in the review's first round, the child review run's
      judgement instead.
      -}
      Picking (Set Label) [(RequirementId, Judgement)] (Picks -> Event)
    | {- | A triage: the lead's decision on each finding and the reason it
      drops each concern for, each logged as its own event before the
      outcome, then the outcome, its verdicts keyed as 'Judging''s.
      -}
      Triaging
        [(FindingId, Finding.Decision)]
        [(ConcernId, Discard)]
        [(RequirementId, Judgement)]
        (Map VerdictKey Judgement -> Event)

{- | The @state record@ line for an event, its arguments' usage after it. An
event inside a scope is named so, @security/review.rows@, and takes its step's arguments.
-}
recordCommand :: EventName -> Text
recordCommand event =
    Text.strip
        ( "state record "
            <> name
            <> " "
            <> foldMap usageOf (recordablesOf event)
        )
  where
    name = eventText event

{- | The @state record@ line for an event as a fix runs it: each positional a
quoted 'Slot'. A flow's events take optional flags alone: the line leaves
them out, and its comment names them.
-}
recordFix :: EventName -> Text
recordFix event = case recordablesOf event of
    r : _ -> flagged r.flags (Text.unwords ("state record" : name : map slot r.fills))
    [] -> "state record " <> name
  where
    name = eventText event
    flagged flags line = case flags of
        [] -> line
        _ ->
            line
                `commented` ( "with "
                                <> Text.intercalate ", " (map (("--" <>) . (.name)) flags)
                                <> " as it needs"
                            )

-- | The recordables an event takes, by its step's name: an event in a scope takes its step's.
recordablesOf :: EventName -> [Recordable]
recordablesOf event = [r | r <- recordables, r.name == snd (unqualify (eventText event))]

-- | A fix line and when it fits, as a trailing shell comment.
commented :: Text -> Text -> Text
commented line condition = line <> "  # " <> condition

infixl 5 `commented`

{- | One way on from where the run is: the exact command, what taking it
means, where the run goes next among it, and the work it starts.
-}
data Option = Option {command :: Text, means :: Text, starts :: Starts}
    deriving stock (Eq, Show)

{- | The work taking an option starts: handover mode holds back a spawn
and a child's brief. A spawn names the agent, not how it runs: whether in the
background is the run's interface's to say, told when the option is printed.
-}
data Starts
    = StartsNothing
    | {- | Nothing, but it pipes in a hand-back the lead's session alone
      holds: a drain records it before it hands over, as a successor never saw it.
      -}
      PipesHandback
    | -- | An agent, spawned as the run records the option.
      SpawnsAgent
    | -- | A child run's lead, spawned from the brief the command prints.
      BriefsChild
    deriving stock (Eq, Show)

-- | An option taken by running its command.
commandOption :: Text -> Text -> Option
commandOption command means = Option command means StartsNothing

-- | The record of an event along its edge, saying where the run goes.
recordOption :: OpenGraph -> EventName -> Edge Node -> Option
recordOption g event edge = commandOption (recordCommand event) (goes g edge)

-- | Where an edge takes the run, in words: the state it rests at ('landing').
goes :: OpenGraph -> Edge Node -> Text
goes g edge = case (edge.arrow, landing g edge.to, edge.back) of
    (Stay, _, _) -> "the run stays here"
    (Along _, At place, Just loop) ->
        "back to "
            <> stateNameText (placeName place)
            <> ", the "
            <> nameText loop
            <> " loop's next round"
    (Along _, to, _) -> onTo to
  where
    onTo = \case
        At place -> "on to " <> stateNameText (placeName place)
        Out -> "the flow ends"
        Exit -> "the flow ends at its exit"

-- | The @state record@ line that extends a used-up budget, on the user's yes.
extendOption :: Option
extendOption = extendWith slotName

-- | 'extendOption', its why put so.
extendWith :: (Slot -> Text) -> Option
extendWith word =
    commandOption
        (Text.unwords ("state record" : extend.name : map word extend.fills))
        "when the user goes on: the used-up budgets here start afresh"

{- | At a fork of child runs of the flow (the architect's delegates, the
engineer's review): the brief to fill in and spawn the child with, by the
role that leads the flow, as the lead's run of its flow forks. Nothing is
recorded here: the child's init moves the run on. The spawn ends the text, as
the advice adds its mode after it.
-}
spawnChildOption :: FlowName -> FlowName -> Option
spawnChildOption lead child =
    Option
        { command = "state brief " <> roleText (Role.role child).name
        , means =
            "record nothing: the child's state init moves this run on; fill in the brief and spawn "
                <> spawned
                <> " with it"
        , starts = BriefsChild
        }
  where
    spawned = case child of
        EngineerFlow -> "an engineer" <> orTenX
        TenXFlow -> "a 10x"
        ReviewFlow -> "a review-lead"
        ArchitectFlow -> "an architect"
    -- Only the 10x hands a task to a 10x child: the architect's delegates are engineers.
    orTenX = case lead of
        TenXFlow -> " (a 10x for state brief 10x)"
        EngineerFlow -> ""
        ArchitectFlow -> ""
        ReviewFlow -> ""

{- | A value a fix line names that only the agent knows: the kernel fills
every other one (a run, a qid, a task, a seq). Placeholders follow git's
usage markup, lowercase words joined by dashes in angle brackets.
-}
data Slot
    = WhySlot
    | AnswerSlot
    | CostSlot
    | BriefSlot
    | TextSlot
    | QuestionSlot
    | TitleSlot
    | -- | A new task's, slice's or epic's id, or an existing one the agent picks.
      IdSlot
    | BranchSlot
    | ShaSlot
    | PrSlot
    | -- | The seq of a line of the run, as @state dump@ prints it.
      SeqSlot
    | NotesSlot
    | -- | The requirements file in the notes dir ('State.Protocol.Advice.requirementsPath').
      RequirementsSlot
    | -- | The run's own id, as @state report --run@ takes it.
      RunSlot
    | OwnerSlot
    | RepoSlot
    | SlugSlot
    | -- | A file the step wrote: a plan, a doc.
      PathSlot
    | -- | The branch a draft PR merges into.
      BaseSlot
    | FuelSlot
    | TierSlot
    | -- | A decision on a finding, as @--decide@ takes it after the @=@.
      DecisionSlot
    | -- | Why a concern is dropped, as @--decide@ takes it after @dropped:@.
      DropReasonSlot
    | -- | A failing CI check's name.
      CheckSlot
    | -- | A URL that is no PR's: a ticket's.
      UrlSlot
    | -- | A requirement's verdict, as @--verdict@ takes it after the @=@.
      VerdictSlot
    | -- | A state of the flow, as @state override@ names it.
      StateSlot
    | -- | A review lane's name, as @state show@ lists its reviewers.
      LaneSlot
    deriving stock (Eq, Show, Enum, Bounded)

-- | The slot's placeholder, @<why>@, as the reader sees it in a fix.
slotName :: Slot -> Text
slotName = \case
    WhySlot -> "<why>"
    AnswerSlot -> "<answer>"
    CostSlot -> "<cost>"
    BriefSlot -> "<brief>"
    TextSlot -> "<text>"
    QuestionSlot -> "<question>"
    TitleSlot -> "<title>"
    IdSlot -> "<id>"
    BranchSlot -> "<branch>"
    ShaSlot -> "<sha>"
    PrSlot -> "<pr-url>"
    SeqSlot -> "<seq>"
    NotesSlot -> "<notes>"
    RequirementsSlot -> "<requirements>"
    RunSlot -> "<run>"
    OwnerSlot -> "<owner>"
    RepoSlot -> "<repo>"
    SlugSlot -> "<slug>"
    PathSlot -> "<path>"
    BaseSlot -> "<base>"
    FuelSlot -> "<fuel>"
    TierSlot -> "<tier>"
    DecisionSlot -> "<decision>"
    DropReasonSlot -> "<drop-reason>"
    CheckSlot -> "<check>"
    UrlSlot -> "<url>"
    VerdictSlot -> "<verdict>"
    StateSlot -> "<state>"
    LaneSlot -> "<lane>"

-- | The line with each slot filled by its value, where it has one.
fillWith :: (Slot -> Maybe Text) -> Text -> Text
fillWith value line =
    foldr
        (\s filled -> maybe filled (\v -> Text.replace (slotName s) v filled) (value s))
        line
        [minBound .. maxBound]

{- | The fix that releases a child run whose agent is gone while its run
does not say so: it ended without a hand-back, or its handover never
reached the parent. The lead's @state record gone@, its why the agent's to
fill.
-}
recordGone :: RunId -> Text
recordGone child =
    goneCommand (runIdText child)
        `commented` "if its agent is gone"

-- | @state record gone@ for this child run, its why a slot.
goneCommand :: Text -> Text
goneCommand child = "state record gone " <> child <> " " <> slot WhySlot

{- | The fix for a worker whose hand-back no hook recorded, as a run of this
strictness gives it: a lenient run's is this line, a pipe into the worker's
hand-back command ('failedPipe'). A strict run pipes nothing in
("State.Run.Strictness"): the lead ends its turn, the stop hook closes the
agent as one that ended with no hand-back, and @state next@ then spawns its
retry. Every line that releases a lost hand-back goes through here, so a
strict run never meets a pipe.
-}
failedHandback :: Strictness -> Text -> Text
failedHandback = \case
    Lenient -> id
    Strict ->
        const
            "end your turn: the stop hook closes an agent that ended with no hand-back, then state next spawns its retry"

{- | The fix that records a hook-tracked worker whose agent ended with no
hand-back while no hook saw it end: this hand-back command, fed a FAILED
line, its why the agent's to fill.
-}
failedPipe :: Text -> Text
failedPipe handback =
    failedCommand handback
        `commented` "if its agent ended with no hand-back and state next still counts it"

-- | A FAILED line, its why a slot, piped into this hand-back command.
failedCommand :: Text -> Text
failedCommand handback = "echo FAILED " <> slot WhySlot <> " | " <> handback

{- | The slot as one argument of a fix line: double-quoted, so the value the
agent puts in stays one word, and a bare @<why>@ is no redirection.
-}
slot :: Slot -> Text
slot s = "\"" <> slotName s <> "\""

-- | @state slice add@ as the advice and a fix name it.
sliceAddUsage :: Text
sliceAddUsage = "state slice add <id> [--after <id>,...] \"<brief>\""

-- | @state slice add@ of a fix slice as the advice names it: a @--row@ or @--unmet@ at least.
fixSliceAddUsage :: Text
fixSliceAddUsage = "state slice add <id> [--row <label>]... [--unmet R<number>]... \"<brief>\""

{- | @state shard add@ as the advice names it: @--after@ only where the
review's shards wait ("State.Review.Log.shardsWait").
-}
shardAddUsage :: Bool -> Text
shardAddUsage waits =
    "state shard add <id> --title \"<title>\" --why \"<why>\" --assign <path>... [--context <path>]... [--port <path>]..."
        <> (if waits then " [--after <id>,...]" else "")
        <> " [--tests]"

shardDropUsage :: Text
shardDropUsage = shardDropCommand "<id>"

shardDeferUsage :: Text
shardDeferUsage = shardDeferCommand "<path>"

-- | @state shard defer@ of a path, already a shell word or a slot, for a reason the agent gives.
shardDeferCommand :: Text -> Text
shardDeferCommand path = "state shard defer " <> path <> " --why " <> slot WhySlot

{- | @state cause@ giving one cause, its id already a shell word or a slot,
a lane's reviewer as its owner.
-}
causeOwnerCommand :: Text -> Text
causeOwnerCommand cid = "state cause " <> cid <> " --owner " <> slot LaneSlot

-- | @state cause@ settling one cause, its id already a shell word or a slot, for a reason the agent gives.
causeSettledCommand :: Text -> Text
causeSettledCommand cid = "state cause " <> cid <> " --settled --why " <> slot WhySlot

-- | @state shard drop@ of one shard, its id already a shell word or a slot.
shardDropCommand :: Text -> Text
shardDropCommand = ("state shard drop " <>)

{- | @state concern raise@ of one concern, its id already a shell word or a
slot: the findings its text holds on stdin, as finding blocks a reviewer
writes under @## Findings@.
-}
concernRaiseCommand :: Text -> Text
concernRaiseCommand cid = "state concern raise " <> cid <> " < " <> slot PathSlot

{- | The @--decide@ flag of @triage.done@ that drops one concern, its id and
reason already shell words or slots: a concern is never kept, only raised.
-}
concernDropFlag :: Text -> Text -> Text
concernDropFlag cid reason = "--decide " <> cid <> "=dropped:" <> reason

requirementAddUsage :: Text
requirementAddUsage =
    "state requirement add --source "
        <> choices Requirement.sourceText
        <> " \"<text>\""

{- | What the run may record at a used-up budget of the step at this state:
the ways out of its loop, then as its 'AtCap' says - nothing more, a stop,
or an @extend@ (with the step's own outcomes when no way leaves).
-}
capRecords :: OpenGraph -> Place -> AtCap -> [Option]
capRecords = capOptions (const True) recordCommand slotName

-- | 'capRecords' as fix lines run them ('recordFix'), each slot quoted, a strict run's hatches left out.
capFixes :: Strictness -> OpenGraph -> Place -> AtCap -> [Text]
capFixes strict g place =
    map (.command) . capOptions (byHand strict . (.outcome)) recordFix slot g place

-- | 'capRecords', each event's line and each slot rendered so.
capOptions ::
    (EventName -> Bool) ->
    (EventName -> Text) ->
    (Slot -> Text) ->
    OpenGraph ->
    Place ->
    AtCap ->
    [Option]
capOptions named render word g place atCap = case atCap of
    Refuse -> exits
    Stop -> exits <> [stopOption word]
    Extend -> extendWith word : if null exits then outs else exits
  where
    exits = [way event edge | (event, edge) <- leaving g place, named event]
    outs = [way event edge | (event, edge) <- outOf place g.edges, named event]
    way event edge = commandOption (render event) (goes g edge)

-- | The stop of a run whose budget is used up, its slot rendered so.
stopOption :: (Slot -> Text) -> Option
stopOption word =
    commandOption
        ("state stop rounds " <> word WhySlot)
        "stops the run: the budget is used up"

-- | The event that records a review's tier and requirement groups.
reviewPlanDone :: EventName
reviewPlanDone = builtEvent ReviewPlanS (uncurry ReviewPlanDone)

-- | The event that records the lead's decision on each finding and the verdicts.
triageDone :: EventName
triageDone = builtEvent TriageS TriageDone

{- | A decision as @--decide@ takes it after the @=@, every form:
@kept:<severity>:<category>@ or @dropped:<reason>@, then each category's
and each reason's.
-}
decisionUsage :: Text
decisionUsage =
    Text.intercalate "|" (map decisionForm [minBound .. maxBound])
        <> "; <category>: "
        <> Text.intercalate "|" (map categoryForm [minBound .. maxBound])
        <> "; <reason>: "
        <> Text.intercalate "|" (map dropForm [minBound .. maxBound])
        <> ", "
        <> Text.intercalate
            " and "
            [dropReasonCaseText r | r <- [minBound .. maxBound], not (discarding r)]
        <> " only on an earlier round's finding"
  where
    decisionForm decision =
        decisionCaseText decision <> ":" <> case decision of
            KeptCase -> "<" <> choices severityName <> ">:<category>"
            DroppedCase -> "<reason>"

-- | A category as a keep takes it after its severity: @bug:<confirmed|potential>@.
categoryForm :: CategoryCase -> Text
categoryForm category =
    categoryCaseText category <> case category of
        BugCase -> confidence
        SecurityCase -> confidence <> "[:CWE-<n>]"
        DataIntegrityCase -> confidence
        RequirementCase -> ":R<number>"
        PerformanceCase -> ""
        DesignCase -> ""
        RuleCase -> ":<path>"
        TestsCase -> ""
        OtherCase -> ""
  where
    confidence = ":<" <> choices confidenceText <> ">"

-- | A drop reason as a drop takes it after @dropped:@: @false_positive:<path>:<line>@.
dropForm :: DropReasonCase -> Text
dropForm reason =
    dropReasonCaseText reason <> case reason of
        DuplicateCase -> ":<finding-id>"
        FalsePositiveCase -> ":<path>:<line>"
        OutsideDiffCase -> ""
        DisputedCase -> ":<text>"
        FixedCase -> ""
        RefutedCase -> ""

{- | A decision as @--decide@ takes it after the @=@, or 'Nothing'. The
reason's own text may hold colons: a dispute's is the rest whole.
-}
parseDecision :: Text -> Maybe Finding.Decision
parseDecision raw =
    caseNamed decisionCaseText raw >>= \(decision, rest) -> case decision of
        KeptCase -> do
            (severity, category) <- Text.breakOn ":" <$> Text.stripPrefix ":" rest
            Finding.Kept
                <$> parseSeverity severity
                <*> (Text.stripPrefix ":" category >>= parseCategory)
        DroppedCase -> Finding.Dropped <$> (Text.stripPrefix ":" rest >>= parseDropReason)

-- | A category as a keep takes it after its severity: @bug:potential@.
parseCategory :: Text -> Maybe Finding.Category
parseCategory raw =
    caseNamed categoryCaseText raw >>= \(category, rest) -> case category of
        BugCase -> Finding.Bug <$> (confidence =<< Text.stripPrefix ":" rest)
        SecurityCase -> do
            (level, cwe) <- Text.breakOn ":" <$> Text.stripPrefix ":" rest
            Finding.Security
                <$> confidence level
                <*> if Text.null cwe
                    then Just Nothing
                    else Just <$> (Text.stripPrefix ":" cwe >>= Finding.parseCweId)
        DataIntegrityCase ->
            Finding.DataIntegrity <$> (confidence =<< Text.stripPrefix ":" rest)
        RequirementCase ->
            Finding.Requirement
                <$> (Requirement.parseRequirementId =<< Text.stripPrefix ":" rest)
        PerformanceCase -> Finding.Performance <$ noData rest
        DesignCase -> Finding.Design <$ noData rest
        RuleCase -> Finding.Rule <$> (Finding.parsePath =<< Text.stripPrefix ":" rest)
        TestsCase -> Finding.Tests <$ noData rest
        OtherCase -> Finding.Other <$ noData rest
  where
    confidence = parseByName confidenceText

-- | A drop reason as it follows @dropped:@.
parseDropReason :: Text -> Maybe DropReason
parseDropReason raw =
    caseNamed dropReasonCaseText raw >>= \(reason, rest) -> case reason of
        DuplicateCase ->
            discarded
                (Finding.Duplicate <$> (Finding.parseFindingId =<< Text.stripPrefix ":" rest))
        FalsePositiveCase -> discarded $ do
            (path, line) <- Text.breakOn ":" <$> Text.stripPrefix ":" rest
            Finding.FalsePositive
                <$> Finding.parsePath path
                <*> (Text.stripPrefix ":" line >>= Finding.parseLine)
        OutsideDiffCase -> discarded (Finding.OutsideDiff <$ noData rest)
        DisputedCase ->
            discarded (Finding.Disputed <$> (parseNonBlank =<< Text.stripPrefix ":" rest))
        FixedCase -> Finding.Fixed <$ noData rest
        RefutedCase -> Finding.Refuted <$ noData rest
  where
    discarded = fmap (\why -> Finding.Discarded (Finding.Discard why Nothing))

{- | A form's case, named before its first colon, and the rest after the
name: empty, or a colon and the case's data.
-}
caseNamed :: (Bounded a, Enum a) => (a -> Text) -> Text -> Maybe (a, Text)
caseNamed name raw =
    let (word, rest) = Text.breakOn ":" raw
     in (,rest) <$> parseByName name word

-- | A case that takes no data has nothing after its name.
noData :: Text -> Maybe ()
noData rest = if Text.null rest then Just () else Nothing

-- | The user's yes to one more interview round, and why.
extend :: Recordable
extend =
    atRoot
        ( Recordable
            "extend"
            "<why>"
            [WhySlot]
            []
            (fmap (Plain . Extended) . because . (.positional))
        )

{- | An event of the run, not of a step, as @fuel@ or @task@: no scope
names it, so a scoped one is refused.
-}
atRoot :: Recordable -> Recordable
atRoot r =
    r
        { parse = \a ->
            if a.scope == mempty
                then r.parse a
                else Left "only a step's outcome is named inside a scope"
        }

{- | An event @state record@ takes: its name, its positionals' usage, the
slot a fix line puts for each positional ('recordFix'), the @--name value@
flags it takes, and the parser of both. A root event's fills are none: no
flow's edge records one, so no fix line names it so.
-}
data Recordable = Recordable
    { name :: Text
    , positional :: Text
    , fills :: [Slot]
    , flags :: [Flag]
    , parse :: Args -> Either Text Recording
    }

-- | A flag an event takes, its value's usage, and how often it is given.
data Flag = Flag {name :: Text, value :: Text, arity :: Arity}

{- | A 'Switch' takes no value: its 'Flag' value is empty. A 'Required' flag
is required by the event's own parse, which refuses it missing, so the
refusal carries its fix line.
-}
data Arity = Required | Optional | Repeated | Switch

-- | An event's arguments as its usage line shows them, positionals first.
usageOf :: Recordable -> Text
usageOf r =
    Text.unwords (filter (not . Text.null) (r.positional : map flagUsage r.flags))
  where
    flagUsage flag = case flag.arity of
        Required -> given flag
        Optional -> "[" <> given flag <> "]"
        Repeated -> "[" <> given flag <> "]..."
        Switch -> "[--" <> flag.name <> "]"
    given flag = "--" <> flag.name <> " " <> flag.value

{- | Every event a lead records by hand, in the order a run meets them: each
step's outcome but 'State.Step.Catalog.unrecordedEvents'.
-}
recordables :: [Recordable]
recordables =
    [ atRoot
        $ Recordable
            "gap"
            "<text>"
            []
            [ Flag "source" gapSourceUsage Required
            , Flag "kind" ("<" <> choices gapKindText <> ">") Optional
            , Flag "severity" ("<" <> choices severityText <> ">") Optional
            , Flag "area" "<area>" Optional
            , Flag "evidence" "<run:seq|url>" Repeated
            ]
        $ \a -> case a.positional of
            [] -> Left "the gap"
            gap -> Filing <$> draftOf (Text.unwords gap) a
    , atRoot
        $ Recordable
            "instructed"
            ("<" <> choices Codec.instructionKindText <> "> <verbatim>")
            []
            [Flag "replaces" (slotName SeqSlot) Optional]
        $ \a -> case a.positional of
            raw : words'@(_ : _) -> do
                kind <-
                    maybe
                        ( Left
                            ( "no instruction kind "
                                <> raw
                                <> ": one of "
                                <> choices Codec.instructionKindText
                            )
                        )
                        Right
                        (parseByName Codec.instructionKindText raw)
                text <-
                    maybe
                        (Left "the user's words")
                        Right
                        (parseVerbatim (Text.unwords words'))
                replaces <- traverse seqOf (option "replaces" a)
                Right (Plain (Instructed (Instruction kind text) replaces))
            _ -> Left "the instruction's kind, then the user's words"
    , atRoot
        $ Recordable
            "user_needed"
            "<text> | <run:seq>"
            []
            [ Flag "blocks" "<task>,..." Optional
            , Flag "url" (slotName UrlSlot) Optional
            , Flag "done" "" Switch
            , Flag "note" (slotName TextSlot) Optional
            ]
        $ \a -> if switched "done" a then needDone a else needed a
    , nothing ResearchSpawned
    , nothing ResearchHandedBack
    , nothing InterviewAsked
    , nothing DeriskResearchSpawned
    , nothing DeriskResearchHandedBack
    , nothing DeriskInterviewAsked
    , nothing DiscussAsked
    , nothing NotesDone
    ]
        <> [ outcome
                (builtEvent Fuel LevelSet)
                (slotName FuelSlot)
                [FuelSlot]
                []
                $ \a -> case a.positional of
                    [raw] -> Plain . tookIn a.scope . LevelSet <$> known "fuel" parseFuel raw
                    _ -> Left "one level"
           , extend
           , outcome (builtEvent PlanS PlanDone) (slotName PathSlot) [PathSlot] [] $ \a -> case a.positional of
                [path] ->
                    Right
                        ( NamesFile
                            Artifact.Plan
                            (Text.unpack path)
                            (tookIn a.scope (PlanDone (Text.unpack path)))
                        )
                _ -> Left "the plan's path"
           , nothing SimplifyPlanDone
           , nothing GeneralizePlanDone
           , nothing StandardsPlanDone
           , nothing AlignPlanDone
           , nothing PresentDone
           , nothing ConfirmConfirmed
           , nothing ConfirmAdjusted
           , nothing ConfirmQuestions
           , nothing AdoptDone
           , outcome (builtEvent Adjust AdjustDone) "<correction>" [TextSlot] [] $ \a ->
                maybe
                    (Left "the user's correction, one line")
                    (Right . Plain . tookIn a.scope . AdjustDone)
                    (parseCorrection (Text.unwords a.positional))
           , outcome
                (builtEvent Draft DraftDone)
                (Text.unwords (map slotName draftSlots))
                draftSlots
                []
                $ \a -> case a.positional of
                    [link, base, branch] ->
                        Right
                            ( Plain
                                (tookIn a.scope (DraftDone (DraftPr (Url link) (Branch base) (Branch branch))))
                            )
                    _ -> Left "the PR's url, base and branch"
           , nothing SliceDone
           , atHead Refactor RefactorDone
           , picks PickRows PickFinal Picking
           , picks PickRows PickLoop Picking
           , {- The join: the PR branch's head once every fix slice is merged.
             The union of its fixers' Touches is stored on the join too, though
             the log holds each: SQL and older readers see it on this event. -}
             outcome (builtEvent Fix FixDone) (slotName ShaSlot) [ShaSlot] [] $ \a -> case a.positional of
                [raw] ->
                    maybe
                        (Left (raw <> " is not " <> shaRule))
                        (\sha -> Right (JoinsFix (tookIn a.scope . FixDone . Commit sha)))
                        (parseSha raw)
                _ -> Left "the PR branch's head once every fix slice is merged"
           , atHead ReReview ReReviewClean
           , atHead ReReview ReReviewRows
           , reviewPlan
           , triage
           , nothing TriageRegroup
           , outcome
                (builtEvent HandBack HandBackDone)
                ""
                []
                [Flag "assessment" "<text>" Optional]
                $ \a -> case a.positional of
                    [] ->
                        Plain . tookIn a.scope . HandBackDone
                            <$> traverse (oneLine "the assessment") (option "assessment" a)
                    _ -> Left "no arguments: the assessment is --assessment"
           , atHead Describe DescribeDone
           , atHead Visual VisualDone
           , atHead SimplifyPR SimplifyPrDone
           , atHead AwaitCi AwaitCiGreen
           , outcome (builtEvent AwaitCi (uncurry AwaitCiRed)) "<check>..." [CheckSlot] [] $ \a -> case a.positional of
                check : more ->
                    Right
                        (AtHead (\sha -> tookIn a.scope (AwaitCiRed sha (fmap Check (check :| more)))))
                [] -> Left "the failing checks"
           , atHead FixPR FixPrDone
           , url "the PR's url" PrSlot Ready ReadyDone
           , url "the PR's url" PrSlot Ready ReadySkipped
           , nothing GapsDone
           , url "the issue's url" UrlSlot WriteTicket TicketWritten
           , nothing ExplainDone
           , outcome (builtEvent Doc DocWritten) (slotName PathSlot) [PathSlot] [] $ \a -> case a.positional of
                [path] -> Right (Plain (tookIn a.scope (DocWritten (Text.unpack path))))
                _ -> Left "the doc's path"
           , outcome (builtEvent Brief BriefWritten) (slotName PathSlot) [PathSlot] [] $ \a -> case a.positional of
                [path] -> Right (Plain (tookIn a.scope (BriefWritten (Text.unpack path))))
                _ -> Left "the prompt's path"
           , nothing ReviewCodeSpawned
           , nothing ReviewCodeHandedBack
           ]
        <> [breakdown fan | fan <- fanOuts]
        <> [ atRoot
                $ Recordable
                    "task"
                    ( "<id> <"
                        <> prStateNames
                        <> "> <pr> | head <id> <sha> | <id> parked <why>"
                    )
                    []
                    [Flag "pr" (slotName PrSlot) Optional]
                $ \a -> case a.positional of
                    -- Before a move: no task state is named head.
                    ["head", task, raw] ->
                        maybe
                            (Left (raw <> " is not " <> shaRule))
                            (Right . HeadOf (TaskId task))
                            (parseSha raw)
                    [task, "round", pr] ->
                        maybe
                            (Left (pr <> " is not " <> prUrlRule))
                            (Right . moving task . Round)
                            (parsePrUrl pr)
                    [task, state, pr]
                        | Just moved <- lookup state Codec.prStates ->
                            Right (moving task (moved (Url pr)))
                    task : "parked" : why@(_ : _) ->
                        Right (moving task (Parked (Text.unwords why) (Url <$> option "pr" a)))
                    _ ->
                        Left
                            ( "the task, then "
                                <> prStateNames
                                <> " and its PR, or parked and why; or head, the task and its sha"
                            )
           , named "held" "<task> <url>" $ \case
                [task, link] -> Right (OnTask (TaskId task) (`Held` Url link))
                _ -> Left "the task and the url"
           , named "acted" "<task> <url>" $ \case
                [task, link] -> Right (OnTask (TaskId task) (`ActedOn` Url link))
                _ -> Left "the task and the held url acted on"
           , named "spawning" "<task>" $ \case
                [task] -> Right (OnTask (TaskId task) Spawning)
                _ -> Left "the task the engineer you spawn takes"
           , named "resumed" "<child run>" $ \case
                [child] ->
                    maybe
                        (Left (child <> " is no run id"))
                        (\run -> Right (OnChild run (Resumed run)))
                        (parseRunId child)
                _ -> Left "the child run you resume"
           , named "gone" "<child run> <why>" $ \case
                child : why@(_ : _) -> case parseRunId child of
                    Just run ->
                        Plain . Gone run . Released . flattened . nonBlankText
                            <$> oneLine "why its agent is gone" (Text.unwords why)
                    Nothing -> Left (child <> " is no run id")
                _ -> Left "the child run whose agent is gone, and why"
           ]
        <> concat
            [ [ url "the PR's url" PrSlot (Merge fan) (MergeDone fan)
              , nothing (MergeNextRound fan)
              ]
            | fan <- fanOuts
            ]
        -- Each pick's label and each skip's choice, as the flows draw them.
        <> [flowOutcome o | o <- drawnOutcomes]
        -- Last: a stopgap is only for a fact no typed event above fits.
        <> [stopgap]
  where
    draftSlots = [PrSlot, BaseSlot, BranchSlot]
    flowOutcome o = outcome (Catalog.outcomeEvent o) "" [] [] $ \a -> case a.positional of
        [] -> Right (Plain (Took a.scope o))
        _ -> Left "no arguments"
    -- The plan is the tasks added at the step: @state task add@ records each.
    breakdown fan = outcome (builtEvent (Breakdown fan) (BreakdownDone fan)) "" [] [] $ \a -> case a.positional of
        [] -> Right (Plain (tookIn a.scope (BreakdownDone fan TasksAdded)))
        _ -> Left "no arguments: state task add records each task first"
    named name usageText build = atRoot (Recordable name usageText [] [] (build . (.positional)))
    moving task = MovesTask (TaskId task)
    prStateNames = Text.intercalate "|" (map fst Codec.prStates)
    outcome event = Recordable (eventText event)
    nothing done = outcome (Catalog.outcomeEvent (Catalog.outcome done)) "" [] [] $ \a -> case a.positional of
        [] -> Right (Plain (tookIn a.scope done))
        _ -> Left "no arguments"
    atHead s done = outcome (builtEvent s done) "" [] [] $ \a -> case a.positional of
        [] -> Right (AtHead (tookIn a.scope . done))
        _ -> Left "no arguments: the head is HEAD"
    picks s done judging = outcome
        (builtEvent s done)
        ""
        []
        [ Flag "row" "<label>" Repeated
        , Flag "verdict" ("R<number>=<" <> choices judgementText <> ">") Repeated
        ]
        $ \a -> case a.positional of
            [] ->
                ( \verdicts ->
                    judging
                        (Set.fromList (map Label (options "row" a)))
                        verdicts
                        (tookIn a.scope . done)
                )
                    <$> traverse verdict (options "verdict" a)
            _ -> Left "rows and verdicts are options"
    -- The tier, then each argument one group, its ids by commas; no group argument, no group.
    reviewPlan =
        outcome
            reviewPlanDone
            ("<" <> tierChoices <> "> [R<number>,... ...]")
            [TierSlot]
            [Flag switch "" Switch | switch <- factSwitches]
            $ \a -> case a.positional of
                raw : groups -> do
                    tiered <- case tieredBy (`switched` a) raw of
                        Right tiered -> Right tiered
                        Left (NoTier _) -> Left ("no tier " <> raw)
                        Left TrivialSensitive -> Left "a sensitive diff is never trivial: drop --trivial"
                        Left SweepOffDocs -> Left "only a docs-only diff is swept: drop --sweep-hit"
                    Plain . tookIn a.scope . ReviewPlanDone tiered
                        <$> traverse requirementGroup groups
                [] -> Left ("the tier first, one of " <> tierChoices <> ", then the groups")
    -- The kept findings are the judgement's rows ('State.Run.Fold.picksFrom').
    triage =
        outcome
            triageDone
            ""
            []
            [ -- The decision's forms are too long for the usage line: a refusal spells them.
              Flag "decide" "<finding-id>=<decision>" Repeated
            , Flag "note" "<finding-id>=<why>" Repeated
            , Flag "verdict" ("R<number>=<" <> choices judgementText <> ">") Repeated
            ]
            $ \a -> case a.positional of
                [] -> do
                    decided <- traverse decide (options "decide" a)
                    annotated <- Monad.foldM attach decided =<< traverse noteOf (options "note" a)
                    (findings, concerns) <- partitionEithers <$> traverse settle annotated
                    verdicts <- traverse verdict (options "verdict" a)
                    Right (Triaging findings concerns verdicts (tookIn a.scope . TriageDone))
                _ -> Left "decisions, notes and verdicts are options"
    url noun filled s done = outcome (builtEvent s done) (slotName filled) [filled] [] $ \a -> case a.positional of
        [raw] -> Right (Plain (tookIn a.scope (done (Url raw))))
        _ -> Left noun
    requirementGroup raw =
        traverse
            (known "requirement id" Requirement.parseRequirementId)
            (Text.splitOn "," raw)
            >>= maybe (Left "a requirement group names one id at least") Right
                . NonEmpty.nonEmpty
    verdict raw = case Text.breakOn "=" raw of
        (requirement, judgement)
            | Just rid <- Requirement.parseRequirementId requirement
            , Just j <- Text.stripPrefix "=" judgement ->
                (rid,) <$> known "verdict" (parseByName judgementText) j
        _ -> Left (raw <> " is not R<number>=<verdict>")
    -- A finding's or a concern's decision. Any wrong one is refused with every form, as the step's task text names none.
    decide raw = case Text.breakOn "=" raw of
        (undecided, decision)
            | Just target <- parseUndecided undecided
            , Just call <- Text.stripPrefix "=" decision ->
                maybe
                    (Left (call <> " is not " <> decisionUsage))
                    (Right . (target,))
                    (parseDecision call)
        _ -> Left (raw <> " is not <finding-id>=<decision>")
    noteOf raw = case Text.breakOn "=" raw of
        (undecided, text)
            | Just target <- parseUndecided undecided
            , Just note <- parseNonBlank =<< Text.stripPrefix "=" text ->
                Right (target, note)
        _ -> Left (raw <> " is not <finding-id>=<why>, the why one non-blank line")
    -- The note joins each discard of its id in this call, which has none yet: one note per id.
    attach decided (target, note) =
        case [ discard
             | (on, Finding.Dropped (Finding.Discarded discard)) <- decided
             , on == target
             ] of
            [] ->
                Left
                    ( undecidedText target
                        <> " is not discarded in this call: a --note goes with --decide "
                        <> undecidedText target
                        <> "=dropped:<reason>, one of "
                        <> discardForms
                    )
            discards
                | any (isJust . (.note)) discards ->
                    Left (undecidedText target <> " has a --note already: one per id")
                | otherwise ->
                    Right [(on, if on == target then noted note d else d) | (on, d) <- decided]
    noted note = \case
        Finding.Dropped (Finding.Discarded discard) ->
            Finding.Dropped (Finding.Discarded (Finding.Discard discard.reason (Just note)))
        Finding.Dropped Finding.Fixed -> Finding.Dropped Finding.Fixed
        Finding.Dropped Finding.Refuted -> Finding.Dropped Finding.Refuted
        Finding.Kept severity category -> Finding.Kept severity category
    -- A finding's decision, or the discard a concern is dropped with: a concern is never kept.
    settle (target, decision) = case target of
        OnFinding fid -> Right (Left (fid, decision))
        OnConcern cid -> case Finding.parseNewDecision decision of
            Just (Finding.Reject discard) -> Right (Right (cid, discard))
            Just (Finding.KeepNew _ _) -> Left (concernOnly cid)
            Nothing -> Left (concernOnly cid)
    concernOnly cid =
        concernIdText cid
            <> " is a concern: raise findings from it with state concern raise, or drop it with "
            <> concernDropFlag (concernIdText cid) "<reason>"
            <> ", one of "
            <> discardForms
    discardForms = Text.intercalate "|" [dropForm r | r <- [minBound .. maxBound], discarding r]
    known :: Text -> (Text -> Maybe a) -> Text -> Either Text a
    known what parse raw = maybe (Left ("no " <> what <> " " <> raw)) Right (parse raw)

{- | A gap's draft from its text and flags: the defaults where a flag is not
given, but its source, which the reporter must name. An unknown source, kind
or severity is refused with the allowed words; evidence is read as
@<run>:<seq>@ first, as @abc:5@ is an absolute URI too.
-}
draftOf :: Text -> Args -> Either Text GapDraft
draftOf words' a = do
    text <- maybe (Left "the gap, one line") Right (parseGapText words')
    let bare = Gap.draft text
    source <-
        maybe
            (Left ("who owns the fix, as --source " <> gapSourceUsage))
            (allowed "gap source" gapSourceText)
            (option "source" a)
    kind <- traverse (allowed "gap kind" gapKindText) (option "kind" a)
    severity <- traverse (allowed "severity" severityText) (option "severity" a)
    area <- traverse areaOf (option "area" a)
    evidence <- traverse evidenceOf (options "evidence" a)
    Right
        ( GapDraft
            source
            (fromMaybe bare.kind kind)
            (fromMaybe bare.severity severity)
            area
            text
            evidence
        )
  where
    allowed :: (Bounded v, Enum v) => Text -> (v -> Text) -> Text -> Either Text v
    allowed what name raw =
        maybe
            (Left ("no " <> what <> " " <> raw <> ": one of " <> choices name))
            Right
            (parseByName name raw)
    -- A NonBlank has no line break, so flattening it keeps its text.
    areaOf = fmap (GapArea . flattened . nonBlankText) . oneLine "the area"
    evidenceOf raw = case (parseEventRef raw, parseUri raw) of
        (Just ref, _) -> Right (OfEvent ref)
        (Nothing, Just uri) -> Right (OfUrl uri)
        (Nothing, Nothing) -> Left (raw <> " is no <run>:<seq>, nor " <> uriRule)

-- | The value @--source@ takes on a gap.
gapSourceUsage :: Text
gapSourceUsage = "<" <> choices gapSourceText <> ">"

-- | @--after@: the tasks a task waits on, or @none@ ('parseNamesOrNone').
depsOf :: Text -> Either Text (Set TaskId)
depsOf =
    parseNamesOrNone
        (taskNamed "a dependency's task id, as --after t1,t2 or --after none")

-- | A task id a flag names, or the given error.
taskNamed :: Text -> Text -> Either Text TaskId
taskNamed missing = maybe (Left missing) Right . parseTaskId

{- | @user_needed "<text>"@: what the user must do by hand, the tasks it
holds up, a repeat counted once, and where to do it.
-}
needed :: Args -> Either Text Recording
needed a = do
    without ["note"] "a new need" a
    text <- oneLine "what the user must do" (Text.unwords a.positional)
    url <- traverse uriOf (option "url" a)
    tasks <-
        Set.unions
            <$> traverse
                (parseNamesOrNone (taskNamed "a blocked task's id, as --blocks t3,t4"))
                (options "blocks" a)
    Right
        ( OnTasks
            (Set.toList tasks)
            (\refs -> UserNeeded (Need text (Set.fromList refs) url))
        )
  where
    uriOf raw = maybe (Left (raw <> " is not " <> uriRule)) Right (parseUri raw)

-- | @user_needed <run:seq> --done@: the need is done, closed in the run that logged it.
needDone :: Args -> Either Text Recording
needDone a = do
    without ["blocks", "url"] "a need done" a
    note <- traverse (oneLine "the note") (option "note" a)
    case a.positional of
        [raw] ->
            maybe
                (Left (raw <> " is no need: <run:seq>, as state resume prints it"))
                (\ref -> Right (NeedDone ref note))
                (parseEventRef raw)
        _ -> Left "the need, as <run:seq>"

{- | A stopgap set or unset, and why: the run's, or a task's with @--task@.
The key and the value are parsed before anything is written.
-}
stopgap :: Recordable
stopgap =
    atRoot
        $ Recordable
            "stopgap"
            "<key> <json> | <key>"
            []
            [ Flag "unset" "" Switch
            , Flag "task" (slotName IdSlot) Optional
            , Flag "reason" (slotName WhySlot) Required
            ]
        $ \a -> do
            reason <-
                oneLine
                    ("why, as --reason " <> slotName WhySlot)
                    (fromMaybe "" (option "reason" a))
            event <- case (switched "unset" a, a.positional) of
                (False, [raw, json]) -> do
                    key <- keyOf raw
                    value <- Bifunctor.first ijsonRefusalText (parseIJson json)
                    Right (\scope -> StopgapSet (StopgapAt scope key) value reason)
                (True, [raw]) -> (\key scope -> StopgapUnset (StopgapAt scope key) reason) <$> keyOf raw
                (False, _) -> Left "the key, then its JSON value as one argument"
                (True, _) -> Left "the key alone: --unset takes no value"
            Right $ case option "task" a of
                Nothing -> Plain (event Nothing)
                Just task -> OnTask (TaskId task) (event . Just)
  where
    keyOf raw =
        maybe (Left (raw <> " is not " <> stopgapKeyRule)) Right (parseStopgapKey raw)

-- | Why a stopgap's value is refused, and what to do instead.
ijsonRefusalText :: IJsonRefusal -> Text
ijsonRefusalText = \case
    NotJson why -> "the value is no JSON text, or holds a lone surrogate: " <> Text.strip why
    RepeatedKey key -> "an object repeats the key " <> Key.toText key <> ": keep one"
    BigInteger _ ->
        "an integer past 2^53-1, which not every JSON reader reads exactly: quote it as a string"
    OutOfRange _ -> "a number past a double's range: quote it as a string"
    Noncharacter c ->
        "a key or string holds the noncharacter U+"
            <> Text.justifyRight 4 '0' (Text.toUpper (Text.pack (showHex (ord c) "")))
            <> ", which I-JSON forbids: drop it"
    TopLevelNull ->
        "the value is null: to clear the key, state record stopgap <key> --unset --reason "
            <> slotName WhySlot
    OverCap octets ->
        "the value takes "
            <> Text.pack (show octets)
            <> " octets, past the cap of "
            <> Text.pack (show ijsonCap)
            <> ": keep a stopgap small"

-- | A line's seq in the run's log.
seqOf :: Text -> Either Text Natural
seqOf raw =
    maybe
        (Left (raw <> " is no seq: a line's number in the log"))
        Right
        (parseSeq raw)

oneLine :: Text -> Text -> Either Text NonBlank
oneLine what = maybe (Left (what <> ", one line")) Right . parseNonBlank

-- | Refuses any of these flags: they belong to another form of the event, named.
without :: [Text] -> Text -> Args -> Either Text ()
without names form a = case [name | name <- names, not (null (options name a))] of
    [] -> Right ()
    name : _ -> Left ("--" <> name <> " has no place in " <> form)

-- | The reason a lead gives, its words joined back.
because :: [Text] -> Either Text Text
because = \case
    [] -> Left "why"
    why -> Right (Text.unwords why)

{- | The scope the event's step sits in, from its qualified name, then
positionals and @--name value@ options, the only kind of flag there is.
-}
data Args = Args {scope :: ScopePath, positional :: [Text], options :: [(Text, Text)]}

-- | The last value given, as a shell user retyping an option expects.
option :: Text -> Args -> Maybe Text
option name a = case options name a of
    [] -> Nothing
    values -> Just (last values)

options :: Text -> Args -> [Text]
options name a = [value | (key, value) <- a.options, key == name]

-- | Whether a 'Switch' flag is given.
switched :: Text -> Args -> Bool
switched name a = not (null (options name a))
