{- | What a run knows is a fold over its log (#351 section 7). A step event
moves the run along one edge of the flow's graph, found by "State.Category.Path", so a
log the fold accepts is a path of @Run(F)@ (law Trace soundness). Every loop
holds a capped step whose meter bounds it, and the stuck rule short-circuits
it (law Bounded).

A question stays pending until this run rules on it or the answer comes down
after a forward: a stop freezes it, for a reopen. Each is checked against the
run's own row of 'State.Run.Ask.authority', the row of the role its flow runs.
-}
module State.Run.Fold (
    RunState (..),
    trace,
    traceLenient,
    Worker (..),
    WorkerNode (..),
    ChildId (..),
    Open (..),
    ledger,
    returnOf,
    spanSlice,
    spanReviewer,
    endSpan,
    spanOpen,
    agentEndedIn,
    forkingAt,
    childFork,
    childFlowAt,
    forkingFlow,
    forkingRunner,
    inFirstRound,
    childFan,
    Holder (..),
    taskHolder,
    taskIn,
    taskFan,
    taskRefIn,
    holdsAlready,
    childRefIn,
    addedTo,
    Round (..),
    Problem (..),
    Pending (..),
    Answer (..),
    Waits (..),
    Triaging (..),
    triaging,
    Agreed (..),
    upward,
    forwardRefused,
    Refusal (..),
    Break (..),
    Barred (..),
    RequirementsAt (..),
    requirementsAt,
    reviewHolds,
    groupsWithinCap,
    openNeeds,
    unmetWithReReviewLeft,
    FixSlicing (..),
    fixSlicing,
    jobChanged,
    oneFixerUpTo,
    roundOpened,
    touchedSince,
    Append (..),
    Answering (..),
    handle,
    replay,
    replayLenient,
    unvoided,
    runStart,
    fold,
    append,
    appendTo,
    fuelOf,
    goalOf,
    shape,
    onRound,
    planSettled,
    rungOf,
    correction,
    skipRefused,
    reviewerRefused,
    Stuck (..),
    stuck,
    stuckExits,
    Budget (..),
    budgets,
    extendable,
    usedUp,
    given,
    heldAnswer,
    pendingAt,
    parkedFor,
    askingChildren,
    askedAt,
    nodeName,
    Standing (..),
    standingOf,
    over,
    recordedPr,
    forks,
    awaitedOpen,
    awaitedBy,
    leadsChildRuns,
    childRunsAwaited,
    ScopedFan (..),
    fanAt,
    fanIn,
    currentFan,
    inScope,
    plantedBy,
    Plants (..),
    gatheredBy,
    gatherWrite,
    qualifies,
    unreadyResearch,
    researchStops,
    unreadyAt,
    researchRespawnCap,
    researchSpentText,
    spentResearch,
    respawnsLeft,
    standingRoles,
    loopOf,
    picksFrom,
) where

import Control.Applicative ((<|>))
import Control.Monad (foldM, mfilter, void)
import Data.Bifunctor qualified as Bifunctor
import Data.Foldable (for_, maximumBy, toList, traverse_)
import Data.Functor ((<&>))
import Data.List (find, genericLength, isSuffixOf, partition, sortOn)
import Data.List.NonEmpty (NonEmpty (..))
import Data.List.NonEmpty qualified as NonEmpty
import Data.Map.Strict (Map)
import Data.Map.Strict qualified as Map
import Data.Maybe (fromMaybe, isJust, listToMaybe)
import Data.Ord (comparing)
import Data.Set (Set)
import Data.Set qualified as Set
import Data.Text (Text)
import Data.Text qualified as Text
import Numeric.Natural (Natural)
import State.Category.Effect (Eff (..), Handler (..))
import State.Category.Flow (
    FanEvent (..),
    Name (..),
    Runner (..),
    ScopePath,
    enoughOutcome,
    fanEvent,
    nameText,
    namedState,
    qualify,
    qualifyText,
    roleText,
    scopeNames,
    scopePath,
 )
import State.Category.Fuel (
    Area,
    Fuel (..),
    PerFuel,
    SkipWhen (..),
    atFuel,
    unrecorded,
 )
import State.Category.Graph (
    Arrow (..),
    Cap (..),
    Edge (..),
    GroupAt (..),
    GroupOf (..),
    LoopAt (..),
    Metered (..),
    Node (..),
    OpenGraph (..),
    Place (..),
    innermost,
    outOf,
    placeName,
    places,
 )
import State.Category.Meter (
    AtCap (..),
    Owed (Closes),
    Recorded (..),
    allowed,
    owedBy,
    spentBy,
 )
import State.Category.Path (awaitDone, forkPasses, joinPasses, step)
import State.Category.Step (
    EventName (..),
    Outcome,
    OutcomeName (..),
    SomeOutcome (..),
    SomeStep (..),
    StepSet (stepName),
    exitEvent,
    stateNameText,
    stepAwaits,
 )
import State.Category.Ty (TyOf (..))
import State.Flow.Block (deriskName, gatherName)
import State.FlowName (FlowName (..), LedFlow (..))
import State.Requirement (RequirementId, Requirements)
import State.Requirement qualified as Requirement
import State.Review.Cause qualified as Cause
import State.Review.Finding qualified as Finding
import State.Review.Handback (Concern)
import State.Review.Log qualified as Log
import State.Review.Reviewer (Lane, LockedReviewer, Reviewer (..), laneOf)
import State.Review.Seed (
    GroupCount (..),
    Tiered (..),
    lockedReviewers,
    takesNoGroup,
 )
import State.Review.Slot (Placed (..), Slot)
import State.Role qualified as Role
import State.Run.Ask (
    Above,
    Basis (..),
    Cond (OneRetry),
    Kind (Security),
    OneLine,
    PlanStage (..),
    Principal (..),
    Proposal (..),
    QId (..),
    Question (..),
    Reply (..),
    Rule (AnswersIf),
    Ruling,
    deliver,
    oneLineText,
    principalPlan,
    principalShape,
 )
import State.Run.Ask qualified as Ask
import State.Run.Epic (Epic)
import State.Run.Epic qualified as Epic
import State.Run.Event (
    AgentId (..),
    AgentRole,
    Asker (..),
    Asking (..),
    Base,
    BreakdownTasks (..),
    Child (..),
    ChildTask (..),
    DraftPr,
    Envelope (..),
    EpicName,
    Event (..),
    EventId (..),
    Instruction (..),
    InstructionKind (..),
    Judgement (..),
    Need,
    Note,
    Picks (..),
    PlanCall (ParentDecided),
    Problem (..),
    Response,
    RunFlow (..),
    RunId,
    Said (Ended),
    Shape (..),
    SliceId,
    SliceMove (..),
    SpanEnding (..),
    SpanId (..),
    Start (..),
    StateName (..),
    Stop,
    StopReason (Failed),
    Task,
    TaskId,
    TaskRef (..),
    TaskState (Delivered, InCi, InReview, Kept, Merged, Parked),
    TokenWord (..),
    Url,
    Verbatim,
    VerdictKey (..),
    eventId,
    runFlowName,
    toldWord,
    tookEvent,
    unreported,
 )
import State.Run.Event qualified as Event
import State.Run.Gap (Closure, GapMove, GapSource, Tracked (..))
import State.Run.Gap qualified as Gap
import State.Run.Id (EventRef (..))
import State.Run.Lifecycle (
    Barred (..),
    Standing (..),
    effectOf,
    transition,
 )
import State.Run.Stopgap (Stopgap (..), StopgapAt)
import State.Run.Tier (Tier)
import State.Run.Work (Breakdown (..), Stamp (..), Work (..))
import State.Run.Work qualified as Work
import State.Run.Work.Reviewer (ReviewerWork)
import State.Run.Work.Reviewer qualified as Reviewer
import State.Run.Work.Slice (SliceWork)
import State.Run.Work.Slice qualified as Slice
import State.Run.Work.Task (TaskWork)
import State.Run.Work.Task qualified as Task
import State.Show (tshow)
import State.Step.Artifact (NonBlank, Sha)
import State.Step.Build (BuildStep, Outcome (..))
import State.Step.Catalog (AnyOutcome (..), AnyStep (..), Layer (..), stepNamed)
import State.Step.Fan (
    Awaited (..),
    FanStep,
    Outcome (..),
    awaitedNamed,
    breakdownName,
    fanOf,
    mergeName,
    skeptic,
 )
import State.Step.Fuel (FuelStep, Outcome (..), Sing (Skip))
import State.Step.Gather (GatherStep, Outcome (..))
import State.Step.Pick (PickStep)
import State.Step.Pick qualified as Pick
import State.Step.Plan (Correction, Outcome (..), PlanStep, refineName)
import State.Step.Review (
    Outcome (..),
    ReviewStep (Review),
    Sing (PickRows, Review),
 )
import State.Step.ReviewRun (
    Outcome (..),
    ReviewRunStep,
    riskLoop,
 )
import State.Step.Ship (Outcome (..), ShipStep, Sing (Ready))
import State.Step.Ticket (Outcome (..), TicketStep)

data RunState = RunState
    { run :: RunId
    , start :: Start
    , at :: Node
    , fuel :: Maybe Fuel
    -- ^ 'Nothing' until recorded: 'fuelOf' reads the default meanwhile.
    , rounds :: Map Name (NonEmpty Round)
    -- ^ The rounds so far of each loop the run is inside, oldest first.
    , seen :: Set EventId
    , stopped :: Maybe Stop
    -- ^ The stop the run stands at, until a reopen: 'applyEvent' alone writes it.
    , refused :: Maybe Note
    -- ^ The refusal logged last, until the next event.
    , pending :: [Pending]
    -- ^ Oldest first.
    , everAsked :: Set QId
    -- ^ Every question asked, open or closed: a retried ask is refused, so it is never ruled twice.
    , meters :: Map Metered Natural
    {- ^ What the run spent of each capped step's budget since it entered the
    innermost loop around the step's state, or extended it: none spent is absent.
    -}
    , askedHere :: [Question]
    {- ^ The questions asked since the run last moved, oldest first: advice asks a step's
    question once. A stuck loop's Stuck question stays to the end of its round
    ('askedAfter'), so it too is asked once. Also emptied when a question uses up its step's budget, so the
    question whether to go on is asked after that, whatever was asked before.
    An extend drops only that go-on question, so it may be asked once more.
    -}
    , rulings :: [Ruling]
    -- ^ Every ruling the run made, oldest first: @show@ and the hand-back list them (law Audit).
    , answers :: [Answer]
    -- ^ Every forwarded question answered from above, oldest first: @show@ lists them.
    , gaps :: [(Natural, Tracked)]
    {- ^ Every gap the run logged with its line's seq, and where its fix
    stands, oldest first: @show@ lists them, @state void@ and @state gap@ take the seq.
    -}
    , drafted :: Maybe DraftPr
    -- ^ The draft PR the run recorded last: its url when GitHub is not read.
    , untriaged :: [(AgentRole, OneLine)]
    -- ^ The workers' hand-backs the run has yet to ask as its own question, oldest first.
    , workers :: [Worker]
    {- ^ The agents spawned that have yet to return, oldest first: the run
    hands back after them. The agent children of the run's 'ledger'. Each
    open span is one, whatever its role: a reader that waits counts those
    of the roles it waits on.
    -}
    , agentEnded :: Maybe AgentId
    {- ^ The agent leading this child run that stopped with no hand-back: a
    fresh one resumes the run from its notes. None once a step moves it again.
    -}
    , published :: Maybe Url
    {- ^ The PR @ready@ recorded last: the url of a run that skipped its draft
    by override, as a retry does, when GitHub is not read.
    -}
    , fans :: Map ScopedFan TaskWork
    -- ^ Each fan-out's tasks and child runs, by its name in its scopes: none before its breakdown.
    , slices :: SliceWork
    -- ^ The engineer's slices, their workers and merges: one plan per run, none before its first slice.
    , requirements :: Requirements
    -- ^ What the run's work must meet, by id, the dropped ones' tombstones among them.
    , reviewers :: ReviewerWork
    -- ^ A review run's reviewers and their workers: none before the first is planted.
    , grouping :: [Either Lane (NonEmpty RequirementId)]
    {- ^ What the reviewers the last @review_plan.done@ plants ('planting') stand
    for ('seatOf'): the reviewers' await holds until each is planted. This
    kernel writes them before the outcome, in its write; an older one wrote
    them after it.
    -}
    , tiered :: Maybe Tiered
    -- ^ A review run's tier and diff facts, recorded last at @review_plan@: none before.
    , judgement :: Maybe Picks
    {- ^ A review run's findings and verdicts, derived at @triage@ from its
    decisions and the outcome's ('picksFrom'): none before.
    -}
    , fixTouched :: Set Area
    {- ^ The areas the last fix's join says its round's fixers touched
    ('FixDone'), which pick the re-review's scope: none before.
    -}
    , assessment :: Maybe NonBlank
    {- ^ The review lead's assessment its @hand_back.done@ gave, which the
    posted review shows: none before the hand-back, or when it gave none.
    -}
    , review :: Log.ReviewLog
    -- ^ A review run's sources, shards, coverage and findings, as its review events logged them.
    , endedUnreported :: Map SliceId (Maybe Text)
    {- ^ The slices whose worker's span ended with no hand-back, and no
    worker or move of the slice recorded since, each with the worker's
    closing message, if it left one: @state next@ asks the lead to pipe the
    hand-back in.
    -}
    , endedNoHandback :: [Worker]
    {- ^ The workers whose span ended with no hand-back, oldest first: a
    real hand-back may still replace that end ('endSpan'), with a closing
    message or without one. None once the lead's session restarts.
    -}
    , ticket :: Maybe Url
    -- ^ The ticket @ticket@ recorded last: the url an architect run names at its end.
    , epics :: Map EpicName Epic
    -- ^ The epics the run opened, by name, each at its stage: none before its @epic_opened@.
    , instructions :: Map Natural Instruction
    -- ^ The user's instructions in force, by the seq that logged each: one replaced is gone.
    , needs :: Map Natural Need
    -- ^ What the user has yet to do by hand, by the seq that logged each: one done is gone.
    , stopgaps :: Map StopgapAt Stopgap
    {- ^ Each stopgap in force, its newest value: the store's @stopgaps@ table.
    Nothing the run decides reads it.
    -}
    , corrections :: Map Natural Correction
    -- ^ Every correction @adjust@ recorded, by its line's seq: 'correction' reads the current one.
    , tiers :: Map Natural Tier
    {- ^ Each live note's and artifact's tier, by its line's seq: the latest
    @retiered@ naming it, else the one it was logged at. A voided one is absent.
    -}
    , agreed :: Agreed
    -- ^ What the user confirmed of the plan round: the 10x's next round plans anew.
    }
    deriving stock (Eq, Show)

{- | What the user confirmed of a plan round: nothing yet, the architect's
prompt (@brief.written@) or a design it adopted back into its
talk (@adopt.done@), or the plan (@confirm.confirmed@).
-}
data Agreed = NothingAgreed | BriefAgreed | PlanAgreed
    deriving stock (Eq, Show, Enum, Bounded)

{- | The plan stage a question from this asker meets. A confirmed brief
binds only the architect's child: the architect's own questions, and its
subagents', are still part of its talk with the user.
-}
stageFor :: Agreed -> Asker -> PlanStage
stageFor agreed asker = case agreed of
    NothingAgreed -> Planning
    PlanAgreed -> Confirmed
    BriefAgreed -> case asker of
        ChildRun _ -> Confirmed
        Itself -> Planning
        Subagent _ -> Planning

{- | A worker at work: its role and that role's family, the seq of the
@span_started@ that opened it, its span's id ('SpanId'), and the node its
brief names. A fan waits on its family; a hand-back names its role.
-}
data Worker = Worker
    { role :: AgentRole
    , family :: AgentRole
    , spawnedAt :: Natural
    , node :: WorkerNode
    }
    deriving stock (Eq, Show)

{- | The plan node a worker's brief names: a slice, its job's worker's
('Slice.sliceWorked'), a reviewer, a reviewer's ('Reviewer.briefSlot'),
or none, any other worker's or a brief naming no node of the plan.
-}
data WorkerNode = OnSlice SliceId | OnReviewer Slot | OnNoNode
    deriving stock (Eq, Show)

{- | The node a span's brief names: each kind's worker families read only
their own prefix, and a slice only its job's worker.
-}
briefedNode :: SliceWork -> AgentRole -> Text -> WorkerNode
briefedNode slices family brief = case (Slice.sliceWorked slices family brief, Reviewer.briefSlot family brief) of
    (Just slice, _) -> OnSlice slice
    (Nothing, Just reviewer) -> OnReviewer reviewer
    (Nothing, Nothing) -> OnNoNode

-- | The slice a worker works, if it works one.
workerSlice :: Worker -> Maybe SliceId
workerSlice worker = case worker.node of
    OnSlice slice -> Just slice
    OnReviewer _ -> Nothing
    OnNoNode -> Nothing

-- | The reviewer a worker works, if it works one.
workerReviewer :: Worker -> Maybe Slot
workerReviewer worker = case worker.node of
    OnReviewer reviewer -> Just reviewer
    OnSlice _ -> Nothing
    OnNoNode -> Nothing

-- | A child of the run: a child run of its fan-out, or a span.
data ChildId = RunChild RunId | SpanChild SpanId
    deriving stock (Eq, Show)

-- | A child of the run spawned and yet to return or hand back its end, and the family of the role that runs it.
data Open = Open {child :: ChildId, family :: AgentRole}
    deriving stock (Eq, Show)

{- | The run's open children, agents first, each oldest first: what a group's
'State.Category.Flow.Await' waits on, those its runner awaits ('awaitedBy'). An agent's entry
opens at its spawn and closes when it ends ('SpanEnded'). A child
run's is its task book's: running ('Work.running'), on a task not settled,
as parking a task settles even a lost child. Derived, not stored: the task
book holds each child's hand-backs, its last one says whether it runs on.
-}
ledger :: OpenGraph -> RunState -> [Open]
ledger g state =
    [ Open (SpanChild (SpanId worker.spawnedAt)) worker.family
    | worker <- state.workers
    ]
        <> [ Open (RunChild childRun.child.run) (Role.runnerRole group.runner)
           | (scoped, fan) <- Map.toList state.fans
           , (place, Awaiting group) <- Map.toList g.groupStates
           , place.scope == scoped.scope
           , place.name == namedState scoped.fan
           , childRun <- Work.running fan
           , unsettled fan childRun.child.task
           ]
  where
    -- An untasked child is open while it runs.
    unsettled fan = \case
        Tasked ref -> not (Work.settledAt Task.kind fan ref.task)
        Untasked -> True

-- | A forwarded question, the answer that came down for it, and the state the question was asked at.
data Answer = Answer {about :: Question, given :: Reply, step :: StateName}
    deriving stock (Eq, Show)

-- | A question asked and not yet ruled on, answered or ended by a stop.
data Pending = Pending {asking :: Asking, waits :: Waits}
    deriving stock (Eq, Show)

data Waits
    = -- | For this run to rule on it or forward it.
      ForTriage
    | -- | Forwarded, for the answer to come down.
      ForAnswer
    | -- | Parked, and why: for an answer later, which alone closes it.
      ForLater OneLine
    deriving stock (Eq, Show)

{- | One round of a loop: the seq of the line that opened it, and what went
wrong in it, which the stuck rule compares two of. The seq is kept for the
store's @loop_rounds@ (#552 s9, D9) and for the 'correction' an @adjust@'s
line opens a round with: no line names the round it opens,
and a loop restarted at its first round looks, from its rounds alone, like
one left as it was.
-}
data Round = Round {opened :: Natural, found :: Set Problem}
    deriving stock (Eq, Show)

data Refusal
    = -- | The log's first line is not @started@.
      NotStarted
    | StartedTwice
    | OtherRun RunId
    | -- | The run's standing takes the event no more ("State.Run.Lifecycle").
      Barred RunId Barred
    | -- | The flow has no edge on this event where the run is.
      NoEdge Node EventName
    | -- | The run's Fuel never skips this step.
      NotSkippable Name
    | -- | The event would spend past its step's cap, which allows this many at the run's Fuel.
      OutOfBudget Cap Natural
    | -- | A move off a group's 'State.Category.Flow.Await' while this many of its children have yet to hand back.
      StillOpen Natural
    | -- | An @extend@ where no budget the user may extend holds the run.
      NothingToExtend
    | -- | An override names a state the flow does not have, or more than one.
      NoSingleState StateName
    | -- | The question was asked already, whether pending or closed.
      AskedTwice QId
    | NotPending QId
    | -- | Forwarded already: only its answer is left.
      AlreadyForwarded QId
    | -- | An answer to a question the run never forwarded.
      NotForwarded QId
    | -- | Parked: only its answer is left.
      IsParked QId
    | -- | Another answer to a question answered already with this one.
      AnsweredOtherwise QId Reply
    | -- | The run's row of 'State.Run.Ask.authority' does not allow it.
      NotAllowed Ask.Refusal
    | -- | A forward or answer naming another than whoever started the run.
      NotAbove QId Above
    | -- | A ruling whose basis names a line this run never logged.
      UnknownBasis QId EventId
    | FanRefused Task.Refusal
    | SliceRefused (Work.SpanRefusal SliceId)
    | -- | The plan is drawn as no slice: @slice@ needs one at least.
      NoSlice
    | RequirementRefused Requirement.Refusal
    | ReviewerRefused Reviewer.Refusal
    | ReviewRefused Log.Refusal
    | -- | A pick or triage, the event named, no verdict of which judges these live requirements at their version now.
      Unjudged EventName (NonEmpty RequirementId)
    | {- | Requirement groups that are no partition of the live requirements,
      or past the cap: the live requirements, then why.
      -}
      Ungroupable [RequirementId] (Requirement.GroupingRefusal RequirementId)
    | -- | Requirement groups on a trivial diff at Low, which takes none ('takesNoGroup'): the lead judges each requirement itself.
      GroupsOnTrivial
    | -- | A child's event no fan-out holds, or a task added, where the run is at no fan-out's state and has none.
      NotAtFan
    | -- | A void naming no line the run replays: no such seq, a line voided already, or a void.
      NotVoidable Natural
    | -- | A void of this seq leaves a log that does not replay, so.
      VoidBreaks Natural Break
    | {- | A gap's status or source event naming a seq whose line is no gap
      of the run: the seq, the change, and the run's open gaps.
      -}
      UnknownGap Natural Gap.GapChange [EventRef]
    | {- | A status event for the gap of this seq, which closed already so:
      its source, which a gap that came back keeps.
      -}
      GapClosed EventRef GapSource Closure
    | -- | The end of a span that is not open: never started, ended already, or lost to a restart.
      SpanNotOpen SpanId
    | EpicRefused Epic.Refusal
    | {- | A @replaces@ naming a seq that logged no instruction in force: none,
      or one replaced already. The seq, the new instruction's kind, and the
      seqs of those in force.
      -}
      NoActiveInstruction Natural InstructionKind [Natural]
    | {- | A need's @done@ naming a seq that logged no open need: none, or one
      done already. The seq, and the run's open needs.
      -}
      NoOpenNeed Natural [EventRef]
    | {- | A @retiered@ naming a seq of this run that logged no live note or
      artifact: none, or one voided.
      -}
      UnknownItem RunId Natural
    deriving stock (Eq, Show)

-- | Why a log less a voided line does not replay.
data Break
    = -- | No kept line starts the run: the voided line is its @started@ line.
      StartGone
    | -- | The kept line at this seq refuses so without the voided one.
      BreaksAt Natural Refusal
    deriving stock (Eq, Show)

{- | An id already in the log, or an answer the run holds already, is not
appended twice: the append is a no-op.
-}
data Append = Appended RunState | AlreadyLogged
    deriving stock (Eq, Show)

{- | A whole log, from its @started@ line, less each void and the line it
names. Their ids stay seen, so a hook fired again does not log its voided
line anew.
-}
replay :: OpenGraph -> NonEmpty Envelope -> Either Refusal RunState
replay g = Bifunctor.first breakRefusal . replayTo g

-- | 'replay', telling the line that refuses.
replayTo :: OpenGraph -> NonEmpty Envelope -> Either Break RunState
replayTo g logged = lastOf logged <$> traceTo g logged

{- | 'replay' of a log the flow's graph has changed under since: each line
'traceLenient' drops is left out. Only what needs no edge may be read from
the run it reaches, and only a line that needs none may be appended to it.
-}
replayLenient :: OpenGraph -> NonEmpty Envelope -> Either Refusal RunState
replayLenient g logged = lastOf logged <$> traceLenient g logged

-- | The run after a trace of the log, each line of the log seen, a void and the line it names too.
lastOf :: NonEmpty Envelope -> NonEmpty (Envelope, RunState) -> RunState
lastOf logged lines' =
    let after = snd (NonEmpty.last lines')
     in after
            { seen =
                after.seen
                    <> Set.fromList (map eventId (snd (unvoided (NonEmpty.toList logged))))
            }

{- | Each line a replay keeps, with the run just after it: what reading the
log line by line, as the requests' cards do, sees.
-}
trace ::
    OpenGraph -> NonEmpty Envelope -> Either Refusal (NonEmpty (Envelope, RunState))
trace g = Bifunctor.first breakRefusal . traceTo g

-- | The refusal a replay meets, less the line it meets it at.
breakRefusal :: Break -> Refusal
breakRefusal = \case
    StartGone -> NotStarted
    BreaksAt _ refusal -> refusal

-- | 'trace', telling the line that refuses.
traceTo ::
    OpenGraph -> NonEmpty Envelope -> Either Break (NonEmpty (Envelope, RunState))
traceTo g = traceBy g (append g)

{- | 'trace' of a log the flow's graph has changed under since: a line the
graph has no edge for where the run is ('NoEdge') is dropped, the run left as
it was. A gap, a span, feedback or a question needs no edge, so each folds as
in 'trace'; where the run is, and all a step decides, may be wrong. A log
'trace' takes it traces the same: it meets no 'NoEdge'. Any other refusal
still refuses.
-}
traceLenient ::
    OpenGraph -> NonEmpty Envelope -> Either Refusal (NonEmpty (Envelope, RunState))
traceLenient g = Bifunctor.first breakRefusal . traceBy g lenient
  where
    lenient state envelope = case append g state envelope of
        Left (NoEdge _ _) -> Right AlreadyLogged
        appended -> appended

-- | The trace of the log, each line after the first taken so.
traceBy ::
    OpenGraph ->
    (RunState -> Envelope -> Either Refusal Append) ->
    NonEmpty Envelope ->
    Either Break (NonEmpty (Envelope, RunState))
traceBy g taking logged = case fst (unvoided (NonEmpty.toList logged)) of
    [] -> Left StartGone
    first : rest -> do
        state <- Bifunctor.first (const StartGone) (begin g first)
        NonEmpty.reverse <$> foldM next ((first, state) :| []) rest
  where
    next done@((_, state) :| _) envelope =
        Bifunctor.first (BreaksAt envelope.seq) (taking state envelope) <&> \case
            Appended after -> NonEmpty.cons (envelope, after) done
            AlreadyLogged -> done

-- | The lines a replay keeps, and those it drops: each void and the line it names.
unvoided :: [Envelope] -> ([Envelope], [Envelope])
unvoided logged = partition (\envelope -> Set.notMember envelope.seq voided) logged
  where
    voided =
        Set.fromList
            (concat [[envelope.seq, n] | envelope <- logged, Voided n _ <- [envelope.event]])

{- | One more line to the log the state replays. A void is no step of the
fold, so the log is replayed with it: it must name a line the replay keeps,
and the log without that line must still replay.
-}
appendTo ::
    OpenGraph -> RunState -> NonEmpty Envelope -> Envelope -> Either Refusal Append
appendTo g state logged envelope
    | Voided n _ <- envelope.event = voiding n
    | otherwise = append g state envelope
  where
    voiding n
        | n `notElem` map (.seq) (fst (unvoided (NonEmpty.toList logged))) =
            Left (NotVoidable n)
        | otherwise =
            Appended
                <$> Bifunctor.first (VoidBreaks n) (replayTo g (logged <> pure envelope))

-- | The log's events after a state: @fold (a <> b) = fold a >=> fold b@.
fold :: OpenGraph -> RunState -> [Envelope] -> Either Refusal RunState
fold g = foldM $ \state envelope ->
    append g state envelope >>= \case
        Appended next -> Right next
        AlreadyLogged -> Right state

-- | One more line, as the log's one writer appends it.
append :: OpenGraph -> RunState -> Envelope -> Either Refusal Append
append g state envelope
    | Set.member (eventId envelope) state.seen = Right AlreadyLogged
    | envelope.run /= state.run = Left (OtherRun envelope.run)
    -- Written down from above, then given again by the run's own agent, or retried: still from above.
    | Answered qid answer by <- envelope.event
    , Just answer == heldAnswer state qid =
        AlreadyLogged <$ fromAbove state.start.principal qid by
    -- The PR proposed already, proposed again: a retry, logged once.
    | GapMoved n move <- envelope.event
    , Just Gap.Again <- (`Gap.transition` move) . (.status) <$> lookup n state.gaps =
        Right AlreadyLogged
    | otherwise = do
        next <- applyEvent g state envelope.seq envelope.event
        Right (Appended next {seen = Set.insert (eventId envelope) state.seen})

begin :: OpenGraph -> Envelope -> Either Refusal RunState
begin g envelope = case runStart envelope.event of
    Nothing -> Left NotStarted
    Just start ->
        Right
            RunState
                { run = envelope.run
                , start
                , at = At g.inPort
                , fuel = Nothing
                , rounds =
                    Map.mapMaybe
                        ( \loop ->
                            if Set.member g.inPort loop.body
                                then Just (firstRound envelope.seq)
                                else Nothing
                        )
                        g.loops
                , seen = Set.singleton (eventId envelope)
                , stopped = Nothing
                , refused = Nothing
                , pending = []
                , everAsked = Set.empty
                , meters = Map.empty
                , askedHere = []
                , rulings = []
                , answers = []
                , gaps = []
                , drafted = Nothing
                , published = Nothing
                , untriaged = []
                , workers = []
                , agentEnded = Nothing
                , fans = Map.empty
                , slices = Work.empty
                , requirements = Requirement.empty
                , reviewers = Work.empty
                , grouping = []
                , tiered = Nothing
                , judgement = Nothing
                , fixTouched = Set.empty
                , assessment = Nothing
                , review = Log.empty
                , endedUnreported = Map.empty
                , endedNoHandback = []
                , ticket = Nothing
                , epics = Map.empty
                , instructions = Map.empty
                , needs = Map.empty
                , stopgaps = Map.empty
                , corrections = Map.empty
                , tiers = Map.empty
                , agreed = NothingAgreed
                }

-- | The run an event starts: a log's first line must start one.
runStart :: Event -> Maybe Start
runStart = \case
    Started start -> Just start
    Extended _ -> Nothing
    Gapped _ -> Nothing
    Took _ _ -> Nothing
    Stopped _ -> Nothing
    Reopened _ -> Nothing
    Overridden _ _ -> Nothing
    Refused _ -> Nothing
    Asked _ _ -> Nothing
    RetaggedSecurity _ -> Nothing
    RuledOn _ _ -> Nothing
    Forwarded _ _ -> Nothing
    Answered {} -> Nothing
    QuestionParked _ _ -> Nothing
    Spawning _ -> Nothing
    Spawned _ -> Nothing
    Resumed _ _ -> Nothing
    Gone _ _ -> Nothing
    HandedBack {} -> Nothing
    TaskMoved _ _ -> Nothing
    Held _ _ -> Nothing
    ActedOn _ _ -> Nothing
    TaskAdded _ _ -> Nothing
    TaskChanged _ _ -> Nothing
    TaskDropped _ -> Nothing
    Restarted -> Nothing
    WorkerHandedBack _ _ -> Nothing
    AgentEnded _ -> Nothing
    Voided _ _ -> Nothing
    WorktreeMoved _ _ -> Nothing
    ArtifactLogged {} -> Nothing
    Noted {} -> Nothing
    Retiered _ _ -> Nothing
    HandedOver _ -> Nothing
    SessionStarted _ -> Nothing
    GapMoved _ _ -> Nothing
    GapSourced _ _ -> Nothing
    SpanStarted _ -> Nothing
    SpanEnded {} -> Nothing
    EpicMoved _ _ -> Nothing
    TaskHead _ _ -> Nothing
    TaskBaseChanged {} -> Nothing
    Instructed _ _ -> Nothing
    UserNeeded _ -> Nothing
    UserNeededDone _ _ -> Nothing
    StopgapSet {} -> Nothing
    StopgapUnset _ _ -> Nothing
    SliceAdded _ -> Nothing
    SliceChanged _ -> Nothing
    SliceDropped _ -> Nothing
    SliceMoved _ _ -> Nothing
    RequirementAdded _ _ -> Nothing
    RequirementChanged _ _ -> Nothing
    RequirementDropped _ -> Nothing
    FedBack _ _ -> Nothing
    ReviewerPlanted _ -> Nothing
    ReviewerDropped _ -> Nothing
    ReviewerMoved _ _ -> Nothing
    ReviewGathered _ _ -> Nothing
    CausesListed _ -> Nothing
    CauseOwned _ _ -> Nothing
    ShardPlanned _ -> Nothing
    ShardDropped _ -> Nothing
    FileDeferred _ _ -> Nothing
    FileReviewed {} -> Nothing
    FindingRaised {} -> Nothing
    FindingTriaged _ _ -> Nothing
    ConcernDropped _ _ -> Nothing
    RequirementJudged {} -> Nothing
    Observed _ -> Nothing
    SelfResumed _ -> Nothing

-- | The outcome an event records, in its scope: none for any other event.
outcomeOf :: Event -> Maybe (ScopePath, AnyOutcome)
outcomeOf = \case
    Started _ -> Nothing
    Extended _ -> Nothing
    Gapped _ -> Nothing
    Took scope outcome -> Just (scope, outcome)
    Stopped _ -> Nothing
    Reopened _ -> Nothing
    Overridden _ _ -> Nothing
    Refused _ -> Nothing
    Asked _ _ -> Nothing
    RetaggedSecurity _ -> Nothing
    RuledOn _ _ -> Nothing
    Forwarded _ _ -> Nothing
    Answered {} -> Nothing
    QuestionParked _ _ -> Nothing
    Spawning _ -> Nothing
    Spawned _ -> Nothing
    Resumed _ _ -> Nothing
    Gone _ _ -> Nothing
    HandedBack {} -> Nothing
    TaskMoved _ _ -> Nothing
    Held _ _ -> Nothing
    ActedOn _ _ -> Nothing
    TaskAdded _ _ -> Nothing
    TaskChanged _ _ -> Nothing
    TaskDropped _ -> Nothing
    Restarted -> Nothing
    WorkerHandedBack _ _ -> Nothing
    AgentEnded _ -> Nothing
    Voided _ _ -> Nothing
    WorktreeMoved _ _ -> Nothing
    ArtifactLogged {} -> Nothing
    Noted {} -> Nothing
    Retiered _ _ -> Nothing
    HandedOver _ -> Nothing
    SessionStarted _ -> Nothing
    GapMoved _ _ -> Nothing
    GapSourced _ _ -> Nothing
    SpanStarted _ -> Nothing
    SpanEnded {} -> Nothing
    EpicMoved _ _ -> Nothing
    TaskHead _ _ -> Nothing
    TaskBaseChanged {} -> Nothing
    Instructed _ _ -> Nothing
    UserNeeded _ -> Nothing
    UserNeededDone _ _ -> Nothing
    StopgapSet {} -> Nothing
    StopgapUnset _ _ -> Nothing
    SliceAdded _ -> Nothing
    SliceChanged _ -> Nothing
    SliceDropped _ -> Nothing
    SliceMoved _ _ -> Nothing
    RequirementAdded _ _ -> Nothing
    RequirementChanged _ _ -> Nothing
    RequirementDropped _ -> Nothing
    FedBack _ _ -> Nothing
    ReviewerPlanted _ -> Nothing
    ReviewerDropped _ -> Nothing
    ReviewerMoved _ _ -> Nothing
    ReviewGathered _ _ -> Nothing
    CausesListed _ -> Nothing
    CauseOwned _ _ -> Nothing
    ShardPlanned _ -> Nothing
    ShardDropped _ -> Nothing
    FileDeferred _ _ -> Nothing
    FileReviewed {} -> Nothing
    FindingRaised {} -> Nothing
    FindingTriaged _ _ -> Nothing
    ConcernDropped _ _ -> Nothing
    RequirementJudged {} -> Nothing
    Observed _ -> Nothing
    SelfResumed _ -> Nothing

{- | The logged event that answers an effect ('Eff'), its handler's input. A
run's live command and its replay append the same event, so one handler
serves both: live makes the event, then appends it ('appendTo').
-}
data Answering (eff :: Eff) where
    -- | The branch the agent picked: the pick step's outcome, in its scopes, logged at this seq.
    Picked :: Natural -> ScopePath -> SomeOutcome PickStep -> Answering PickE
    -- | A question put to this run, one of its own or one handed up.
    Asks :: Asking -> Answering AskE
    Retags :: QId -> Answering AskE
    RulesOn :: QId -> Proposal -> Answering AskE
    Forwards :: QId -> Above -> Answering AskE
    -- | The answer that came down, and who gave it.
    Answers :: QId -> Reply -> Above -> Answering AskE
    -- | The question waits for a later answer, and why.
    Parks :: QId -> OneLine -> Answering AskE
    -- | The outcome of the step that waits, in its scopes, logged at this seq: what it waited on settled.
    Settles :: Natural -> ScopePath -> AnyOutcome -> Answering AwaitE

{- | The handler's run once the event answers its effect, or why the event
does not: pure, so a replay of the log gives the run its live commands gave.
-}
handle ::
    Handler eff -> OpenGraph -> RunState -> Answering eff -> Either Refusal RunState
handle handler g state = case handler of
    PickHandler -> \(Picked n scope some) -> pick g state n scope some
    AskHandler -> \case
        Asks asking -> fromChild asking.from <$> asked g state asking
        Retags qid -> retagged state qid
        RulesOn qid proposal -> ruledOn state qid proposal
        Forwards qid to -> forwarded state qid to
        Answers qid reply by -> answered state qid reply by
        Parks qid why -> parked state qid why
    AwaitHandler -> \(Settles n scope outcome) -> took g state n scope outcome

{- | A pick moves along its label's edge, unless the budget of the step it
enters is used up: the advice offers only the actions a budget leaves, so
a pick never strands the run at a step it may not spend.
-}
pick ::
    OpenGraph ->
    RunState ->
    Natural ->
    ScopePath ->
    SomeOutcome PickStep ->
    Either Refusal RunState
pick g state n scope some = do
    let outcome = AnyOutcome PickLayer some
    for_ (edgeHere g state (tookEvent scope outcome)) $ \(_, edge) -> maybe (Right ()) Left (usedUpAt g state edge)
    walked g state n scope outcome

-- | A question asked from a stopped child is its stop, triaged; from a worker, its oldest hand-back.
fromChild :: Asker -> RunState -> RunState
fromChild from after = case from of
    -- A run id is its child's alone: whichever fan-out holds it, only it is marked.
    ChildRun child -> after {fans = Map.map (Work.triaged child) after.fans}
    Itself -> after
    Subagent role -> after {untriaged = triagedBy role after.untriaged}

{- | The event's row of the lifecycle table ('transition') decides whether
the run's standing takes it, and the run's stop is written from the standing
it leaves, here alone. Then the event's own arm runs. @n@ is the event's seq.
-}
applyEvent ::
    OpenGraph -> RunState -> Natural -> Event -> Either Refusal RunState
applyEvent g state n event = do
    standing <-
        Bifunctor.first
            (Barred state.run)
            (transition (effectOf event) (standingOf state))
    after <- applyArm g state n event
    Right after {stopped = stopOf standing}
  where
    stopOf = \case
        RunStopped stop -> Just stop
        RunActive -> Nothing
        RunFinished -> Nothing

-- | What the event does to the run, once its standing takes it ('applyEvent').
applyArm ::
    OpenGraph -> RunState -> Natural -> Event -> Either Refusal RunState
applyArm g state n = \case
    Refused note -> Right state {refused = Just note}
    -- Feedback is logged only, at any step and after a stop too: the run reads it nowhere.
    FedBack _ _ -> Right state
    -- An observation is logged only, as feedback is: a session can end after the run stopped.
    Observed _ -> Right state
    -- A self-resume's step is logged only, as feedback is: a predecessor can end after the run stopped.
    SelfResumed _ -> Right state
    Started _ -> going (Left StartedTwice)
    Extended _ -> going (extended g state)
    Gapped gap -> going (Right state {gaps = state.gaps <> [(n, Tracked gap Gap.Open)]})
    -- A step moved: an agent works the run again.
    Took scope (AnyOutcome PickLayer some) -> going (working <$> handle PickHandler g state (Picked n scope some))
    Took scope outcome@(AnyOutcome ReviewLayer (SomeOutcome Review _ inline)) ->
        going (working <$> reviewedInline g n state (tookEvent scope outcome) inline)
    Took scope outcome@(AnyOutcome _ (SomeOutcome s _ _))
        | stepAwaits s ->
            going (working <$> handle AwaitHandler g state (Settles n scope outcome))
        | otherwise -> going (working <$> took g state n scope outcome)
    {- A stop changes nothing but the standing: the run is frozen as it stood.
    A reopen goes on by itself where it can ('joined'): spans that ended while
    it was stopped may have emptied the await it stands at. A refusal logged
    while it was stopped no longer holds once it is reopened. -}
    Stopped _ -> Right state
    Reopened _ -> Right (joined g n state {refused = Nothing})
    Overridden name _ -> going (overridden g n state name)
    Asked asking _ -> going (handle AskHandler g state (Asks asking))
    RetaggedSecurity qid -> going (handle AskHandler g state (Retags qid))
    RuledOn qid proposal -> going (handle AskHandler g state (RulesOn qid proposal))
    Forwarded qid to -> going (handle AskHandler g state (Forwards qid to))
    Answered qid reply by -> going (handle AskHandler g state (Answers qid reply by))
    QuestionParked qid why -> going (handle AskHandler g state (Parks qid why))
    -- A task sent an agent at its fan-out's merge reopens the fan-out, where its child's init joins.
    Spawning ref ->
        going
            ( heldTask ref.task >>= \holder ->
                inFanAt
                    holder.fan
                    (Task.spawning (Stamp n) (askingChildren state) ref.task)
                    state
                    >>= reopened g n holder.fan
            )
    Spawned child -> going $ case child.task of
        Tasked ref ->
            heldTask ref.task >>= \holder ->
                standing holder.fan (atAwait g)
                    >> inFanAt holder.fan (Task.spawned (Stamp n) (askingChildren state) child) state
        Untasked -> forked g n state child
    -- A resumed child runs again: at the fan-out's merge, it reopens the fan-out for its hand-back.
    Resumed child _ -> going $ case childHolder state child of
        Just holder ->
            inFanAt holder.fan (Task.resumed (fuelOf state) (Stamp n) child) state
                >>= reopened g n holder.fan
        Nothing -> inFanOf (fanAt state.at) (Task.resumed (fuelOf state) (Stamp n) child)
    -- A child's agent gone: refused for an untasked child, as for a child no fan-out holds.
    Gone child cause -> going $ case childFan state child of
        Just fan -> inFanAt fan (Task.gone child cause) state
        Nothing -> inFanOf (fanAt state.at) (Task.gone child cause)
    -- An untasked child hands back wherever the run is, as an agent child does.
    HandedBack child _ said -> going $ case (untaskedFan state child, childHolder state child) of
        (Just fan, _) -> inFanAt fan (Task.handedBack child said) state
        (Nothing, Just holder) ->
            standing holder.fan (\at -> atFan g at HandsBack)
                >> inFanAt holder.fan (Task.handedBack child said) state
        (Nothing, Nothing) ->
            atFan g state.at HandsBack
                >> inFanOf (fanAt state.at) (Task.handedBack child said)
    TaskMoved TaskRef {task} moved ->
        going $
            heldTask task >>= \holder -> do
                let before = fanIn state.fans holder.fan
                after <- inFanAt holder.fan (Task.moved (Stamp n) task moved) state
                afterMove holder.fan before task moved after
    Held ref url -> going (inTaskFan ref.task (Task.held ref.task url))
    ActedOn ref url -> going (inTaskFan ref.task (Task.actedOn ref.task url))
    {- A new task, under an id no breakdown of the run names ('Task.unnamed'),
    joins the fan-out the run is at, else the latest breakdown's ('addingTo'). -}
    TaskAdded _ task ->
        going
            ( epicsOf [task.base] state
                >> Bifunctor.first FanRefused (Task.unnamed (Map.elems state.fans) task.id)
                >> case addingTo state of
                    Just fan ->
                        inFanAt fan (Task.added (addingAt state fan) n task) state
                            >>= reopened g n fan
                    Nothing -> Left NotAtFan
            )
    TaskChanged _ task ->
        going (epicsOf [task.base] state >> inTaskFan task.id (Task.changed task))
    TaskDropped ref -> going (inTaskFan ref.task (Task.dropped ref.task))
    -- The lead's session started afresh: every agent it had at work is gone.
    Restarted ->
        going
            ( Right
                state
                    { fans = Map.map Work.restarted state.fans
                    , slices = Work.restarted state.slices
                    , reviewers = Work.restarted state.reviewers
                    , workers = []
                    , endedNoHandback = []
                    }
            )
    WorkerHandedBack role line -> going (Right state {untriaged = state.untriaged <> [(role, line)]})
    AgentEnded agent -> going (Right state {agentEnded = Just agent})
    -- Context facts for a fresh agent: they move nothing.
    WorktreeMoved _ _ -> going (Right state)
    ArtifactLogged _ _ _ _ tier -> going (Right state {tiers = Map.insert n tier state.tiers})
    Noted _ _ _ tier -> going (Right state {tiers = Map.insert n tier state.tiers})
    HandedOver _ -> going (Right state)
    SessionStarted _ -> going (Right state)
    -- A gap's fix may land after its run stopped or finished: taken in any state.
    GapMoved target move -> (\after -> after {refused = Nothing}) <$> gapMoved state target move
    GapSourced target source -> (\after -> after {refused = Nothing}) <$> gapSourced state target source
    -- A reviewer's worker moves it by its span, its brief naming it, or by the lead's record ('ReviewerMoved').
    SpanStarted start ->
        let worker =
                Worker
                    start.role
                    start.family
                    n
                    (briefedNode state.slices start.family start.brief)
         in going
                ( (\moved -> moved {workers = state.workers <> [worker]})
                    <$> case worker.node of
                        OnSlice slice -> Right state {endedUnreported = Map.delete slice state.endedUnreported}
                        OnReviewer reviewer ->
                            Right
                                state {reviewers = Reviewer.spanned (fuelOf state) reviewer state.reviewers}
                        OnNoNode -> Right state
                )
    SpanEnded ended ending _ _ -> going $ case break (isSpan ended) state.workers of
        (before, worker : after) ->
            ( \moved ->
                moved
                    { workers = before <> after
                    , endedUnreported = case (ending, worker.node) of
                        (NoHandback message, OnSlice slice) -> Map.insert slice message state.endedUnreported
                        (NoHandback _, _) -> state.endedUnreported
                        (WithHandback _ _, _) -> state.endedUnreported
                    , endedNoHandback = case ending of
                        NoHandback _ -> state.endedNoHandback <> [worker]
                        WithHandback _ _ -> state.endedNoHandback
                    }
            )
                <$> case worker.node of
                    {- The lead's pipe may have logged this hand-back first, so
                    its end moves no reviewer: it opens no concern again. -}
                    OnReviewer reviewer ->
                        ( \moved -> case ending of
                            WithHandback told _
                                | moved.reviewers /= state.reviewers -> handedBack reviewer told moved
                                | otherwise -> endedWith reviewer (rejection told) moved
                            NoHandback _ -> endedWith reviewer Nothing moved
                        )
                            <$> inReviewers (Reviewer.ended reviewer ending)
                    OnSlice _ -> Right state
                    OnNoNode -> Right state
        (_, []) -> case (ending, break (isSpan ended) state.endedNoHandback) of
            {- A real hand-back replaces the hand-back-less end of the span.
            Its step moves by the hand-back's own events, never by this end;
            a reviewer, which that end failed, ends as the hand-back says. -}
            (WithHandback told _, (before, worker : after)) ->
                let unparked =
                        state
                            { endedNoHandback = before <> after
                            , endedUnreported = maybe id Map.delete (workerSlice worker) state.endedUnreported
                            }
                 in Right $ case worker.node of
                        OnReviewer reviewer ->
                            handedBack
                                reviewer
                                told
                                unparked {reviewers = Reviewer.replaced reviewer told state.reviewers}
                        OnSlice _ -> unparked
                        OnNoNode -> unparked
            (WithHandback _ _, (_, [])) -> Left (SpanNotOpen ended)
            (NoHandback _, _) -> Left (SpanNotOpen ended)
    EpicMoved epic move ->
        going
            ( (\epics -> state {epics})
                <$> Bifunctor.first EpicRefused (Epic.moved epic move state.epics)
            )
    TaskHead ref sha -> going (inTaskFan ref.task (Task.headed ref.task sha))
    TaskBaseChanged ref base _ deps ->
        going
            (epicsOf [base] state >> inTaskFan ref.task (Task.rebased ref.task base deps))
    Instructed instruction replaces -> going $ case replaces of
        Nothing -> Right state {instructions = Map.insert n instruction state.instructions}
        Just old -> case Map.lookup old state.instructions of
            Just _ ->
                Right
                    state
                        { instructions = Map.insert n instruction (Map.delete old state.instructions)
                        }
            Nothing ->
                Left (NoActiveInstruction old instruction.kind (Map.keys state.instructions))
    UserNeeded need -> going (Right state {needs = Map.insert n need state.needs})
    -- The user may do it after the run stopped or finished: taken in any state, as a gap's fix is.
    UserNeededDone target _ -> case Map.lookup target state.needs of
        Just _ -> Right state {needs = Map.delete target state.needs, refused = Nothing}
        Nothing -> Left (NoOpenNeed target (openNeeds state))
    -- A tier may move after the run stopped or finished: taken in any state, as a gap's fix is.
    Retiered target tier -> case Map.lookup target state.tiers of
        Just _ -> Right state {tiers = Map.insert target tier state.tiers, refused = Nothing}
        Nothing -> Left (UnknownItem state.run target)
    {- No refusal is cleared and nothing joins: what the run decides never
    reads a stopgap, so @state next@ is the same with or without one. -}
    StopgapSet at value reason ->
        Right state {stopgaps = Map.insert at (Stopgap n value reason) state.stopgaps}
    StopgapUnset at _ -> Right state {stopgaps = Map.delete at state.stopgaps}
    -- A slice's event is taken at any step: the lead plans and edits slices as it goes.
    SliceAdded slice -> going (inSlices (Slice.added (fuelOf state) n slice))
    SliceChanged slice -> going (inSlices (Slice.changed slice))
    SliceDropped slice -> going (inSlices (Slice.dropped slice))
    SliceMoved slice move ->
        going
            ( (\moved -> moved {endedUnreported = Map.delete slice moved.endedUnreported})
                <$> inSlices (Slice.moved (fuelOf state) (Stamp n) slice move)
            )
    -- A requirement's event is taken at any step, as a slice's is.
    RequirementAdded rid requirement -> going (inRequirements (Requirement.added rid requirement))
    RequirementChanged rid text -> going (inRequirements (Requirement.changed rid text))
    RequirementDropped rid -> going (inRequirements (Requirement.dropped rid))
    -- A reviewer's event is taken at any step: the review flow plants them.
    ReviewerPlanted placed -> going (inReviewers (Reviewer.planted n placed))
    ReviewerDropped reviewer -> going (inReviewers (Reviewer.dropped reviewer))
    ReviewerMoved reviewer move ->
        going
            ( ( case move of
                    Event.ReviewerHandedBack told _ -> handedBack reviewer told
                    Event.ReviewerSent -> id
              )
                <$> inReviewers (Reviewer.recorded (fuelOf state) reviewer move)
            )
    -- A review's event is taken at any step: its steps log what their workers did.
    ReviewGathered origin source -> going (inReview (Log.gathered origin source))
    CausesListed causes -> going (Right state {review = state.review {Log.causes}})
    CauseOwned cause owner -> going (inReview (Log.causeOwned cause owner))
    ShardPlanned shard -> going (inReview (Log.planned shard))
    ShardDropped shard ->
        going (inReview (Log.shardDropped (Reviewer.liveSlots state.reviewers) shard))
    FileDeferred path reason -> going (inReview (Log.deferred path reason))
    FileReviewed reviewer shard path -> going (inReview (Log.reviewed reviewer shard path))
    FindingRaised raise finding -> going (inReview (Log.raisedBy raise finding))
    FindingTriaged fid decision -> going (inReview (Log.triaged fid decision))
    ConcernDropped cid reason -> going (inReview (Log.concernDropped cid reason))
    RequirementJudged slot rid judgement reason ->
        going (inReview (Log.judged slot rid judgement reason))
    -- A replay drops every void, so only an 'append' that is no 'appendTo' meets one.
    Voided target _ -> Left (NotVoidable target)
  where
    working after = after {agentEnded = Nothing}
    inRequirements change =
        (\requirements -> state {requirements})
            <$> Bifunctor.first RequirementRefused (change state.requirements)
    inReviewers change =
        (\reviewers -> state {reviewers})
            <$> Bifunctor.first ReviewerRefused (change state.reviewers)
    inSlices change =
        (\slices -> state {slices})
            <$> Bifunctor.first SliceRefused (change state.slices)
    inReview change =
        (\review -> state {review})
            <$> Bifunctor.first ReviewRefused (change state.review)
    -- The slot's attempt ended on this hand-back: its rejection logged, its concern opened.
    handedBack reviewer told moved =
        ( \ended ->
            ended {review = maybe id (Log.concerned reviewer) (concernOf told) ended.review}
        )
            (endedWith reviewer (rejection told) moved)
    endedWith reviewer why moved = moved {review = Log.handedBack reviewer why moved.review}
    afterMove scoped fan task = \case
        Event.Round _ -> reopened g n scoped
        InCi _ -> Right
        InReview _ -> Right
        Merged _ -> Right
        Kept _ -> Right
        Delivered _ -> Right
        Parked _ _ -> Right . unaskedBy fan task
    -- A task's event goes to the fan-out that holds the task, wherever the run is ('taskHolder').
    heldTask = holderOf state
    inTaskFan task change = heldTask task >>= \holder -> inFanAt holder.fan change state
    {- Where the run stands at the fan-out, the graph's edge there must
    take the child's event; a fan-out the run does not stand at takes it as is. -}
    standing scoped check = traverse_ check [state.at | fanAt state.at == Just scoped]
    inFanOf scoped change = case scoped of
        Just fan -> inFanAt fan change state
        Nothing -> Left NotAtFan
    {- After the event, a state that goes on by itself does ('joined'): only
    while the run is live, so nothing moves a stopped run. -}
    going next = settled . (\moved -> moved {refused = Nothing}) <$> next
    settled moved = case standingOf state of
        RunActive -> joined g n moved
        RunStopped _ -> moved
        RunFinished -> moved

-- | Why the kernel rejected a hand-back, if it did.
rejection :: Event.Told -> Maybe NonBlank
rejection = \case
    Event.Rejected why -> Just why
    Event.Told _ -> Nothing
    Event.Concerned _ _ -> Nothing
    Event.Trimmed _ _ -> Nothing

{- | What of a taken hand-back the kernel did not read, if any. An older
log's trimmed bullets open none: its triage was taken without them.
-}
concernOf :: Event.Told -> Maybe Concern
concernOf = \case
    Event.Concerned _ concern -> Just concern
    Event.Told _ -> Nothing
    Event.Trimmed _ _ -> Nothing
    Event.Rejected _ -> Nothing

-- | The run's open gaps, each as @run:seq@ names it.
openGaps :: RunState -> [EventRef]
openGaps state =
    [EventRef state.run n | (n, tracked) <- state.gaps, Gap.isOpen tracked.status]

-- | The run's open needs, each as @run:seq@ names it.
openNeeds :: RunState -> [EventRef]
openNeeds state = map (EventRef state.run) (Map.keys state.needs)

{- | The gap of this seq moved on, as 'Gap.transition' allows. A repeat
is no line at all ('append'), so it never reaches here; met, it changes nothing.
-}
gapMoved :: RunState -> Natural -> GapMove -> Either Refusal RunState
gapMoved state target move = case lookup target state.gaps of
    Nothing -> Left (UnknownGap target (Gap.Moves move) (openGaps state))
    Just tracked -> case Gap.transition tracked.status move of
        Gap.To status -> Right (trackedAs state target (Tracked tracked.gap status))
        Gap.Again -> Right state
        Gap.Shut closure -> Left (GapClosed (EventRef state.run target) tracked.gap.source closure)

-- | Who owns the fix of the gap of this seq, from here on: the newest wins, whatever its status.
gapSourced :: RunState -> Natural -> GapSource -> Either Refusal RunState
gapSourced state target source = case lookup target state.gaps of
    Nothing -> Left (UnknownGap target (Gap.Sources source) (openGaps state))
    Just tracked ->
        Right (trackedAs state target (Tracked (sourced tracked.gap) tracked.status))
  where
    -- Built whole: an update of @source@ is ambiguous with GapDraft's.
    sourced gap =
        Gap.Gap source gap.kind gap.severity gap.area gap.text gap.reporter gap.evidence

-- | The run with the gap of this seq tracked so.
trackedAs :: RunState -> Natural -> Tracked -> RunState
trackedAs state target tracked =
    state
        { gaps = [(n, if n == target then tracked else other) | (n, other) <- state.gaps]
        }

{- | What the parent records when the agent leading its child run ended with
no hand-back: an untasked child's stop, which closes it in the 'ledger'.
A worker of the parent is a span, ended through its link, not here.
-}
agentEndedIn :: RunState -> RunId -> AgentId -> Maybe Event
agentEndedIn state child agent =
    HandedBack
        child
        Nothing
        ( Ended
            (Event.Stop Failed ("agent " <> agent.agentIdText <> " ended with no hand-back"))
        )
        <$ untaskedFan state child

{- | The span of a worker of this role that returned, ended so, when one is
at work: the oldest of the role, as a hand-back piped in by hand names no
agent id; of the slice it names, if one works it, and never another
slice's, whose worker may still run. A hand-back by a known agent ends
none here: the hook ends its span through its link ('endSpan'), and ending
the oldest of its role too would end another worker's span.
-}
returnOf ::
    RunState ->
    AgentRole ->
    Maybe AgentId ->
    Maybe SliceId ->
    SpanEnding ->
    Maybe Event
returnOf state role agent slice ending = case agent of
    Just _ -> Nothing
    Nothing ->
        (\worker -> SpanEnded (SpanId worker.spawnedAt) ending unreported Nothing)
            <$> case slice of
                Just _ -> find (\worker -> ofRole worker && workerSlice worker == slice) state.workers
                Nothing -> find ofRole state.workers
  where
    ofRole worker = worker.role == role

{- | The slice the span's worker works, if its brief names one ('Worker'):
while the span is open, or a hand-back may still replace its end.
-}
spanSlice :: RunState -> SpanId -> Maybe SliceId
spanSlice state span' = workerSlice =<< find (isSpan span') (state.workers <> state.endedNoHandback)

-- | The reviewer the span's worker works, if its brief names one: as 'spanSlice' finds a slice.
spanReviewer :: RunState -> SpanId -> Maybe Slot
spanReviewer state span' =
    workerReviewer =<< find (isSpan span') (state.workers <> state.endedNoHandback)

{- | The event ending this span so, when it is open, or a real hand-back
replacing the hand-back-less end it had (a harness may re-prompt an agent
that stopped with no hand-back, so its report often follows): none for any other
span that ended already, never started or was lost to a restart. Every
writer of a span's end asks here, the rule the fold refuses by
('SpanNotOpen'). The head is its checkout's as the shell read it before
the lock.
-}
endSpan ::
    RunState -> SpanId -> SpanEnding -> Response -> Maybe Sha -> Maybe Event
endSpan state ended ending response head' =
    SpanEnded ended ending response head' <$ find (isSpan ended) (endable ending)
  where
    endable = \case
        WithHandback _ _ -> state.workers <> state.endedNoHandback
        NoHandback _ -> state.workers

-- | The span is open: its worker has yet to end it.
spanOpen :: RunState -> SpanId -> Bool
spanOpen state span' = any (isSpan span') state.workers

isSpan :: SpanId -> Worker -> Bool
isSpan ended worker = SpanId worker.spawnedAt == ended

-- | The worker's oldest hand-back gone, once the run asked it as a question.
triagedBy :: AgentRole -> [(AgentRole, OneLine)] -> [(AgentRole, OneLine)]
triagedBy role untriaged = case break ((== role) . fst) untriaged of
    (before, _ : after) -> before <> after
    (before, []) -> before

{- | Moves along the outcome's edge, after the outcome spends its step's
meter and its problems join the rounds it ends. A forked child's hand-back
(@research.handed_back@) is taken anywhere, before its bind too, and
changes nothing: its agent's return closes its entry in the 'ledger'. So
does a pure join's outcome, logged before the step was a pure join: the
run never stands at one, it passed it ('joined').
-}
took ::
    OpenGraph ->
    RunState ->
    Natural ->
    ScopePath ->
    AnyOutcome ->
    Either Refusal RunState
took g state n scope outcome@(AnyOutcome _ some)
    | any (\cap -> owedBy cap.meter (RecordedOutcome some) == Just Closes) g.caps =
        Right state
    | isJoin (tookEvent scope outcome) = Right state
    | otherwise = walked g state n scope outcome
  where
    isJoin event =
        or
            [ EventName (placeName place) join == event | (place, join) <- Map.toList g.joins
            ]

{- | A group's 'State.Category.Flow.Await' goes on by itself once every
child handed back (an AND-join): no one records its @done@, as the
run's ledger already holds the fact. A parallel's fork state goes on at once
('forkPasses'), as does a pure join ('joinPasses'). At any other state, the run stays.
-}
joined :: OpenGraph -> Natural -> RunState -> RunState
joined g n state = case state.at of
    At place
        | Just edge <- awaitDone g place
        , awaitedOpen g state place == 0 ->
            joined g n (movedOn g n edge state)
        | Just edge <- forkPasses g place -> joined g n (movedOn g n edge state)
        | Just edge <- joinPasses g place -> joined g n (movedOn g n edge state)
    At _ -> state
    Out -> state
    Exit -> state

-- | The run along an edge no outcome names, by the line of this seq: an await's done, a fork's spawn.
movedOn :: OpenGraph -> Natural -> Edge Node -> RunState -> RunState
movedOn g n edge state =
    moved {askedHere = askedAfter state.at edge (stuck moved) state.askedHere}
  where
    moved =
        state
            { at = edge.to
            , rounds = enter g n edge.back state.at edge.to state.rounds
            , meters = kept g edge.to state.meters
            }

{- | An old run's own first review ('State.Step.Review.Review'), logged
where the review block's fork of a child review run now stands: it moves
the run on as that child would have, by the fork, its await and the
judged join, to pick. A clean one goes on by pick's @final@ too, the
block's exit, where the clean review went.
-}
reviewedInline ::
    OpenGraph ->
    Natural ->
    RunState ->
    EventName ->
    Outcome Review l ->
    Either Refusal RunState
reviewedInline g n state name inline = case forkingAt g state of
    Nothing -> Left (NoEdge state.at name)
    Just (spawned, _) ->
        let atPick = joined g n (movedOn g n spawned state)
            final = EventName (nodeName atPick.at) (exitEvent PickRows).outcome
         in case inline of
                ReviewRows _ -> Right atPick
                ReviewClean _ ->
                    maybe
                        (Left (NoEdge atPick.at name))
                        (\(_, edge) -> Right (movedOn g n edge atPick))
                        (edgeHere g atPick final)

{- | An untasked child's @init@: the run is at the 'State.Category.Flow.Fork'
of a group of child runs ('forkingAt'), and goes on by its @spawned@. The
child is kept in the fan-out of the group's 'State.Category.Flow.Await',
where the 'ledger' counts it open until it finishes or stops.
-}
forked :: OpenGraph -> Natural -> RunState -> Child -> Either Refusal RunState
forked g n state child = case forkingAt g state of
    Just (edge, fan) ->
        movedOn g n edge
            <$> inFanAt fan (Task.spawned (Stamp n) (askingChildren state) child) state
    Nothing -> Left (NoEdge state.at (fanEvent Spawns (askedAt state)))

-- | The run with this fan-out changed, or the fan-out's refusal.
inFanAt ::
    ScopedFan ->
    (TaskWork -> Either Task.Refusal TaskWork) ->
    RunState ->
    Either Refusal RunState
inFanAt fan change state =
    (\changed -> state {fans = Map.insert fan changed state.fans})
        <$> Bifunctor.first FanRefused (change (fanIn state.fans fan))

-- | The run is at a fork of child runs ('childFork'): its edge on, and the fan-out its child joins.
forkingAt :: OpenGraph -> RunState -> Maybe (Edge Node, ScopedFan)
forkingAt g state = case state.at of
    At place -> childFork g place
    Out -> Nothing
    Exit -> Nothing

{- | A 'State.Category.Flow.Fork' of child runs ('ChildRuns'): the
@spawned@ edge on, which the child's init takes, and the fan-out of the
group's 'State.Category.Flow.Await' the child joins. A fork of agents, the
researchers, is none.
-}
childFork :: OpenGraph -> Place -> Maybe (Edge Node, ScopedFan)
childFork g place = do
    (group, _) <- childRunsAt g place
    edge <- step g place (fanEvent Spawns (placeName place))
    (edge,)
        <$> listToMaybe
            [ ScopedFan awaited.scope (Name name)
            | (awaited, Awaiting other) <- Map.toList g.groupStates
            , other == group
            , StateName name <- [awaited.name]
            ]

-- | The flow of the child runs a 'State.Category.Flow.Fork' at the place starts, if it starts runs.
childFlowAt :: OpenGraph -> Place -> Maybe FlowName
childFlowAt g place = snd <$> childRunsAt g place

-- | 'childFlowAt' at a node: none off a state.
forkingFlow :: OpenGraph -> Node -> Maybe FlowName
forkingFlow g = \case
    At place -> childFlowAt g place
    Out -> Nothing
    Exit -> Nothing

-- | What runs the children a 'State.Category.Flow.Fork' at the node starts: none off a fork.
forkingRunner :: OpenGraph -> Node -> Maybe Runner
forkingRunner g = \case
    At place -> (.runner) <$> forkAt g place
    Out -> Nothing
    Exit -> Nothing

-- | The group a 'State.Category.Flow.Fork' at the place starts, and its flow, when it starts child runs.
childRunsAt :: OpenGraph -> Place -> Maybe (GroupOf, FlowName)
childRunsAt g place =
    forkAt g place >>= \group -> case group.runner of
        ChildRuns flow -> Just (group, flow)
        Agents _ -> Nothing

-- | The group a 'State.Category.Flow.Fork' at the place starts.
forkAt :: OpenGraph -> Place -> Maybe GroupOf
forkAt g place = case Map.lookup place g.groupStates of
    Just (Forking group) -> Just group
    Just (Awaiting _) -> Nothing
    Nothing -> Nothing

{- | The fan-out holding something of an event, with what it holds: a
task's and a tasked child's events reach it wherever the run's step is, so
the run re-plans with its children at work.
-}
data Holder a = Holder {fan :: ScopedFan, held :: a}

{- | The fan-out whose breakdown names the task: of several, the one whose
breakdown is the latest ('latestHolder').
-}
taskHolder :: RunState -> TaskId -> Maybe (Holder Task)
taskHolder state task = latestHolder (`Task.lookupTask` task) state

-- | The fan-out holding the task ('taskHolder'), refused as a task no breakdown has when none does.
holderOf :: RunState -> TaskId -> Either Refusal (Holder Task)
holderOf state task =
    maybe
        (Left (FanRefused (Task.WorkRefused (Work.ChildGraph (Work.Unknown task)))))
        Right
        (taskHolder state task)

-- | The fan-out holding the task ('taskHolder'), and an empty one when none does.
taskFan :: RunState -> TaskId -> TaskWork
taskFan state task = maybe Work.empty (fanIn state.fans . (.fan)) (taskHolder state task)

{- | The fan-out holding this tasked child. A run id is its child's alone, so
no two hold it.
-}
childHolder :: RunState -> RunId -> Maybe (Holder Task)
childHolder state run = latestHolder (`Task.childTask` run) state

{- | The task of this id as its next event names it, beside the breakdown
of the fan-out that holds it: refused as that event would be.
-}
taskRefIn :: RunState -> TaskId -> Either Refusal TaskRef
taskRefIn state task = do
    holder <- holderOf state task
    Bifunctor.first FanRefused (Task.taskRef (fanIn state.fans holder.fan) task)

-- | The task of this id beside its identity, refused as 'taskRefIn' refuses.
taskIn :: RunState -> TaskId -> Either Refusal (TaskRef, Task)
taskIn state task = (,) <$> taskRefIn state task <*> ((.held) <$> holderOf state task)

-- | The task holds this move already, in the fan-out that holds it ('Task.holds').
holdsAlready :: RunState -> TaskId -> TaskState -> Bool
holdsAlready state task moved = Task.holds task moved (taskFan state task)

-- | The task the child of this run id took, as its @spawned@ names it: none for an untasked or unknown child.
childRefIn :: RunState -> RunId -> Maybe TaskRef
childRefIn state run =
    childHolder state run >>= \holder -> Task.childRef (fanIn state.fans holder.fan) run

{- | The breakdown a task added at seq @n@ joins: the one of the fan-out it
joins ('addingTo'), else the one it starts, at @n@ ('Task.addedTo').
-}
addedTo :: RunState -> Natural -> Natural
addedTo state n = case addingTo state of
    Just fan -> Task.addedTo (addingAt state fan) n (fanIn state.fans fan)
    Nothing -> n

-- | Whether the run stands at the fan-out's breakdown step, where its tasks draft a plan.
addingAt :: RunState -> ScopedFan -> Task.Adding
addingAt state scoped = case state.at of
    At place
        | place.scope == scoped.scope
        , place.name == breakdownName scoped.fan ->
            Task.AtBreakdown
    At _ -> Task.PastBreakdown
    Out -> Task.PastBreakdown
    Exit -> Task.PastBreakdown

{- | The fan-out a task added now joins: the one the run is at, else the
one of the latest breakdown, wherever the run's step is.
-}
addingTo :: RunState -> Maybe ScopedFan
addingTo state = fanAt state.at <|> (.fan) <$> latestHolder (const (Just ())) state

{- | Of the fan-outs whose breakdown @holds@ finds something in, wherever the
run's requests stand, the one whose breakdown is the latest, by its seq: a
task id two breakdowns list is the newer one's. No two breakdowns share a
seq, the seq of the line that logged each.
-}
latestHolder :: (TaskWork -> Maybe a) -> RunState -> Maybe (Holder a)
latestHolder holds state =
    snd . maximumBy (comparing fst)
        <$> NonEmpty.nonEmpty
            [ (listed.seq, Holder scoped found)
            | (scoped, fan) <- Map.toList state.fans
            , Just listed <- [fan.breakdown]
            , Just found <- [holds fan]
            ]

{- | The fan-out holding this run as a child, tasked or not, wherever the
run's step is: the one its hand-back goes to.
-}
childFan :: RunState -> RunId -> Maybe ScopedFan
childFan state run = untaskedFan state run <|> (.fan) <$> childHolder state run

-- | The fan-out holding this run as an untasked child, if one does.
untaskedFan :: RunState -> RunId -> Maybe ScopedFan
untaskedFan state run =
    listToMaybe
        [ scoped
        | (scoped, fan) <- Map.toList state.fans
        , any
            (\childRun -> childRun.child.run == run && childRun.child.task == Untasked)
            fan.children
        ]

walked ::
    OpenGraph ->
    RunState ->
    Natural ->
    ScopePath ->
    AnyOutcome ->
    Either Refusal RunState
walked g state n scope outcome@(AnyOutcome _ some) = do
    let name = tookEvent scope outcome
    (from, edge) <-
        maybe (Left (NoEdge state.at name)) Right (edgeHere g state name)
    let effect = effects n scope outcome
    maybe (Right ()) (skipped state scope) effect.skip
    epicsOf effect.bases state
    if effect.ends
        then Bifunctor.first EpicRefused (Epic.allMerged state.epics)
        else Right ()
    traverse_ (sliced state.slices) effect.slicing
    -- The risk loop is a review's gather's last: its notes end the gather.
    if effect.notesOf == Just riskLoop
        then Bifunctor.first ReviewRefused (Log.gatherComplete state.review)
        else Right ()
    (judgement, assessment) <- case effect.settling of
        Nothing -> Right (state.judgement, state.assessment)
        Just settling -> do
            review <- Bifunctor.first ReviewRefused (Log.settled state.review)
            -- A triage derives the judgement afresh; the hand-back keeps it.
            Right $ case settling of
                Triages verdicts -> (Just (picksFrom verdicts review), state.assessment)
                HandingBack assessed -> (state.judgement, assessed)
    case requirementsAt state.start of
        OwnLog -> heldAgainst state.requirements state name effect
        -- The fold reads one log: the shell checks against the parent's ('reviewHolds').
        ParentLog _ -> Right ()
    case (edge.to == At from, awaitedOpen g state from) of
        (False, open) | open > 0 -> Left (StillOpen open)
        _ -> Right ()
    meters <- spend g state (RecordedOutcome some)
    fans <- Bifunctor.first FanRefused (effect.fanned state.fans)
    let noted = fmap (noteProblems effect.problems) state.rounds
        rounds = enter g n edge.back state.at edge.to noted
        moved =
            state
                { at = edge.to
                , fuel = effect.level <|> state.fuel
                , rounds
                , fans
                , meters = kept g edge.to meters
                , drafted = effect.draft <|> state.drafted
                , published = effect.pr <|> state.published
                , ticket = effect.written <|> state.ticket
                , tiered = case effect.reviewing of
                    Just (Partitions tiered _) -> Just tiered
                    Just StillPartitions -> state.tiered
                    Nothing -> state.tiered
                , grouping = case effect.reviewing of
                    Just (Partitions tiered groups) ->
                        [ seatOf placed.reviewer | ReviewerPlanted placed <- planting tiered state groups
                        ]
                    Just StillPartitions -> state.grouping
                    Nothing -> state.grouping
                , judgement
                , fixTouched = fromMaybe state.fixTouched effect.touched
                , assessment
                , corrections = maybe id (Map.insert n) effect.corrected state.corrections
                , agreed = fromMaybe state.agreed effect.staged
                }
    Right moved {askedHere = askedAfter state.at edge (stuck moved) state.askedHere}

{- | The questions still asked after a move along this edge, by an outcome
or by an await's done. A stay is no move: the questions asked here still
are. A stuck loop's Stuck question belongs to its round, not its step: it
stays answered while the round goes on, through the fixers' await to @fix@
too, and a back edge, which starts the next round, or leaving the loop,
which ends the stuck, asks it again.
-}
askedAfter :: Node -> Edge Node -> [Stuck] -> [Question] -> [Question]
askedAfter from edge stuckNow questions = case (edge.to == from, edge.back, stuckNow) of
    (True, _, _) -> questions
    (False, Nothing, _ : _) -> filter ((== Ask.Stuck) . (.kind)) questions
    (False, _, _) -> []

-- | The refusal of an edge into a step whose budget is used up.
usedUpAt :: OpenGraph -> RunState -> Edge Node -> Maybe Refusal
usedUpAt g state edge = case edge.to of
    At next ->
        listToMaybe
            [ OutOfBudget budget.cap most
            | (metered, budget@Budget {allows = Just most}) <- Map.toList (budgets g state)
            , metered.place == next
            , budget.spent >= most
            ]
    Out -> Nothing
    Exit -> Nothing

-- | The edge an event takes where the run is, and the state it leaves.
edgeHere :: OpenGraph -> RunState -> EventName -> Maybe (Place, Edge Node)
edgeHere g state name = case state.at of
    At place -> (place,) <$> (step g place name <|> lookup name (stuckExits g state place))
    Out -> Nothing
    Exit -> Nothing

{- | A step's outcome named in its flow's own scopes, as a flow's skill
names it (@gather.enough@, @gather/notes.done@), while the run sits inside
more scopes: the outcome of the step of the place's scope, when the named
scopes end it and only it has an edge here. A flow runs inline under a
scope with its skill unchanged so. An event an edge here takes as named is
that event, so a run outside every scope records each event as named.
-}
inScope :: OpenGraph -> RunState -> Event -> Event
inScope g state event = case (event, state.at) of
    (Took named outcome, At place)
        | scopeNames named `isSuffixOf` scopeNames place.scope
        , Nothing <- edgeHere g state (tookEvent named outcome)
        , Just _ <- edgeHere g state (tookEvent place.scope outcome) ->
            Took place.scope outcome
    _ -> event

{- | What an outcome changes besides the run's place: its problems join the
rounds it ends, and it may move a fan-out or name the run's PR or ticket.
-}
data Effect = Effect
    { fanned :: Map ScopedFan TaskWork -> Either Task.Refusal (Map ScopedFan TaskWork)
    , problems :: Set Problem
    , draft :: Maybe DraftPr
    , pr :: Maybe Url
    , written :: Maybe Url
    , level :: Maybe Fuel
    -- ^ The run's Fuel from here on, as a 'Fuel' step sets it.
    , skip :: Maybe Skipping
    -- ^ The outcome skips a block, which the run's Fuel or its shape must allow.
    , bases :: [Base]
    -- ^ The bases of the tasks a breakdown lists: each epic they name, the run opened.
    , ends :: Bool
    -- ^ The outcome ends the run's work: each epic it opened merged first.
    , corrected :: Maybe Correction
    -- ^ The user's correction the next plan round is for.
    , staged :: Maybe Agreed
    -- ^ The plan round or brief confirmed, or a new round begun.
    , slicing :: Maybe Slicing
    -- ^ What the outcome needs of the engineer's slices.
    , judged :: Maybe (Set VerdictKey)
    -- ^ What a pick's or a triage's verdicts judge, which must cover the live requirements.
    , touched :: Maybe (Set Area)
    -- ^ The areas a fix's join says its round's fixers touched.
    , reviewing :: Maybe Reviewing
    -- ^ What a review run's outcome needs of its requirement groups and reviewers.
    , settling :: Maybe Settling
    -- ^ A review run's outcome that needs a decision on every finding ('Log.settled').
    , spawnsIn :: Maybe Name
    -- ^ The research loop whose researcher the outcome spawns: its scope's innermost name.
    , notesOf :: Maybe Name
    -- ^ The research loop whose researchers' notes the outcome merges: its scope's innermost name.
    }

{- | A review run's outcome needs: the groups it draws at its tier
partition the live requirements within the cap; the groups its reviewers
hold still do, as a requirement edit since asks a regroup. The reviewers'
await needs no outcome: it is left by itself once every reviewer is settled
('awaitedOpen').
-}
data Reviewing = Partitions Tiered [NonEmpty RequirementId] | StillPartitions

{- | A review run's outcome that needs every finding decided: a triage,
whose judgement it derives with the verdicts it carries ('picksFrom'), or
the hand-back.
-}
data Settling = Triages (Map VerdictKey Judgement) | HandingBack (Maybe NonBlank)

{- | @slice@ is done once the plan holds a live slice. The slices' await
needs no outcome: it is left by itself once every live slice is settled
('awaitedOpen').
-}
data Slicing = Drawn

-- | Why a block may be skipped: a level that skips it, or a round on an existing PR, which keeps it.
data Skipping = ByLevel Name (PerFuel SkipWhen) | ByShape

{- | One arm per layer: a new layer breaks the build here, and a new outcome
in the layer's own match below. A fan-out's outcome moves the fan-out in the
outcome's scope.
@n@ is the outcome's seq.
-}
effects :: Natural -> ScopePath -> AnyOutcome -> Effect
effects n scope (AnyOutcome l (SomeOutcome _ _ o)) = case l of
    GatherLayer ->
        let loop = loopOf scope
         in none {spawnsIn = loop <* spawnOf o, notesOf = loop <* notesDone o}
    PlanLayer -> none {corrected = correctedBy o, staged = stagedBy o}
    BuildLayer -> none {draft = built o, slicing = slicingOf o}
    ReviewLayer ->
        none
            { problems = reviewProblems o
            , judged = judgedBy o
            , touched = fixedTouches o
            }
    ReviewRunLayer ->
        none
            { reviewing = reviewingBy o
            , judged = triageJudges =<< settlingBy o
            , settling = settlingBy o
            }
    ShipLayer ->
        let (found, url) = shipped o
         in none {problems = found, pr = url, skip = keeps o}
    TicketLayer -> none {written = ticketOf o, staged = briefed o}
    FanLayer ->
        none
            { fanned = fanOutcome n scope o
            , bases = basesOf o
            , staged = replans o
            , ends = endsWork o
            }
    PickLayer -> none
    FuelLayer -> none {level = fuelOutcome o, skip = skipOutcome o}
  where
    none =
        Effect
            { fanned = Right
            , problems = Set.empty
            , draft = Nothing
            , pr = Nothing
            , written = Nothing
            , level = Nothing
            , skip = Nothing
            , bases = []
            , ends = False
            , corrected = Nothing
            , staged = Nothing
            , slicing = Nothing
            , judged = Nothing
            , touched = Nothing
            , reviewing = Nothing
            , settling = Nothing
            , spawnsIn = Nothing
            , notesOf = Nothing
            }

{- | Where a run keeps the requirements its review is checked against: its
own log, or, for a review run started under a parent run, the parent's,
which the review reads rather than copies. A run of another flow keeps its
own.
-}
data RequirementsAt a = OwnLog | ParentLog a
    deriving stock (Eq, Show, Functor, Foldable, Traversable)

-- | Where the run this start begins keeps its review's requirements: a review run under a parent, in the parent's log.
requirementsAt :: Start -> RequirementsAt RunId
requirementsAt start = case start.flow of
    Reviews _ -> case start.principal of
        ByRole parent _ _ -> ParentLog parent.run
        ByUser _ -> OwnLog
        ByCaller _ -> OwnLog
    Leads _ -> OwnLog

{- | The outcome this event records, at seq @n@, holds against these
requirements: its groups partition them, its verdicts judge each. The fold
checks a run's own ('walked'); the shell, which reads the parent's log,
checks a review run's under a parent with this before it writes.
-}
reviewHolds :: Requirements -> RunState -> Natural -> Event -> Either Refusal ()
reviewHolds requirements state n event = case outcomeOf event of
    Just (scope, outcome) ->
        heldAgainst
            requirements
            state
            (tookEvent scope outcome)
            (effects n scope outcome)
    Nothing -> Right ()

-- | What the outcome needs of the requirements it is checked against: a pick's or a triage's totality, a review's groups.
heldAgainst ::
    Requirements -> RunState -> EventName -> Effect -> Either Refusal ()
heldAgainst requirements state event effect = do
    traverse_ (total requirements event) effect.judged
    traverse_ (reviewed Uncapped requirements state) effect.reviewing

{- | The groups this event's outcome records, at seq @n@, partition these
requirements within their cap at the run's Fuel: the command's check, as
the outcome is recorded.
-}
groupsWithinCap ::
    Requirements -> RunState -> Natural -> Event -> Either Refusal ()
groupsWithinCap requirements state n event = case outcomeOf event of
    Just (scope, outcome) ->
        traverse_
            (reviewed Capped requirements state)
            (effects n scope outcome).reviewing
    Nothing -> Right ()

{- | Whether a review's groups are held to their cap: as an outcome is
recorded, never in the fold, so a log written under a looser cap still
replays.
-}
data GroupCap = Capped | Uncapped

-- | What a review run's outcome needs of its groups and reviewers.
reviewingBy :: Outcome (s :: ReviewRunStep) l -> Maybe Reviewing
reviewingBy = \case
    GatherSourcesDone -> Nothing
    ReviewPlanDone tiered groups -> Just (Partitions tiered groups)
    ReviewGroupDone -> Nothing
    TriageDone _ -> Just StillPartitions
    TriageRegroup -> Nothing
    HandBackDone _ -> Nothing

-- | A review run's outcome that needs every finding decided.
settlingBy :: Outcome (s :: ReviewRunStep) l -> Maybe Settling
settlingBy = \case
    TriageDone verdicts -> Just (Triages verdicts)
    TriageRegroup -> Nothing
    HandBackDone assessment -> Just (HandingBack assessment)
    GatherSourcesDone -> Nothing
    ReviewPlanDone _ _ -> Nothing
    ReviewGroupDone -> Nothing

-- | What a triage's verdicts judge.
triageJudges :: Settling -> Maybe (Set VerdictKey)
triageJudges = \case
    Triages verdicts -> Just (Map.keysSet verdicts)
    HandingBack _ -> Nothing

{- | A review's judgement, derived, never written: the triage's verdicts,
and a row per finding the lead keeps, labelled by its id. The latest
decision on a finding is the log's ('Log.triaged').
-}
picksFrom :: Map VerdictKey Judgement -> Log.Settled -> Picks
picksFrom verdicts review =
    Picks
        { rows =
            Set.fromList
                [ Event.Label (Finding.findingIdText finding.id)
                | (finding, Finding.Kept _ _) <- Log.decided review
                ]
        , verdicts
        }

{- | The review run holds what its outcome needs ('Reviewing'): its groups,
drawn or held by its reviewers, partition the live requirements, a new
plan's within the cap at the run's Fuel when 'Capped'. A trivial diff at Low
('takesNoGroup') takes no group: the lead judges each requirement itself, as
the triage's totality still asks.
-}
reviewed ::
    GroupCap -> Requirements -> RunState -> Reviewing -> Either Refusal ()
reviewed cap requirements state = \case
    Partitions tiered groups -> partitioned cap (Just tiered) groups
    -- Groups planned before, perhaps at a higher Fuel: only a new plan meets the cap.
    StillPartitions ->
        partitioned
            Uncapped
            state.tiered
            [ group
            | Placed {reviewer = Grouped _ group} <-
                Work.nodesOf Reviewer.kind state.reviewers
            ]
  where
    partitioned held tiered groups = case (any (takesNoGroup (fuelOf state) . (.tier)) tiered, groups) of
        (True, []) -> Right ()
        (True, _ : _) -> Left GroupsOnTrivial
        (False, _) ->
            Bifunctor.first (Ungroupable live) $ case held of
                Capped ->
                    Requirement.cappedPartition
                        (atFuel (fuelOf state) (Requirement.requirementGroups (genericLength live)))
                        (Set.fromList live)
                        groups
                Uncapped -> Requirement.partition (Set.fromList live) groups
    live = map fst (Requirement.live requirements)

-- | The correction an @adjust@ records.
correctedBy :: Outcome (s :: PlanStep) l -> Maybe Correction
correctedBy = \case
    AdjustDone c -> Just c
    PlanDone _ -> Nothing
    SimplifyPlanDone -> Nothing
    GeneralizePlanDone -> Nothing
    StandardsPlanDone -> Nothing
    AlignPlanDone -> Nothing
    PresentDone -> Nothing
    ConfirmConfirmed -> Nothing
    ConfirmAdjusted -> Nothing
    ConfirmQuestions -> Nothing
    AdoptDone -> Nothing

{- | A @confirm.confirmed@ confirms the plan round. The architect's
@adopt.done@ hands a confirmed design back to its talk: the talk is open
again, while a child forked before stays bound, so 'BriefAgreed', never
'NothingAgreed'.
-}
stagedBy :: Outcome (s :: PlanStep) l -> Maybe Agreed
stagedBy = \case
    ConfirmConfirmed -> Just PlanAgreed
    AdoptDone -> Just BriefAgreed
    PlanDone _ -> Nothing
    SimplifyPlanDone -> Nothing
    GeneralizePlanDone -> Nothing
    StandardsPlanDone -> Nothing
    AlignPlanDone -> Nothing
    PresentDone -> Nothing
    ConfirmAdjusted -> Nothing
    ConfirmQuestions -> Nothing
    AdjustDone _ -> Nothing

-- | The level a 'Fuel' step sets; a skip sets none.
fuelOutcome :: Outcome (s :: FuelStep) l -> Maybe Fuel
fuelOutcome = \case
    LevelSet level -> Just level
    Skipping _ -> Nothing
    Running _ -> Nothing

-- | The block a skip step skips, by the levels that may.
skipOutcome :: Outcome (s :: FuelStep) l -> Maybe Skipping
skipOutcome = \case
    Skipping (Skip name when) -> Just (ByLevel name when)
    LevelSet _ -> Nothing
    Running _ -> Nothing

-- | A @ready@ that leaves the PR as it is.
keeps :: Outcome (s :: ShipStep) l -> Maybe Skipping
keeps = \case
    ReadySkipped _ -> Just ByShape
    ReadyDone _ -> Nothing
    DescribeDone _ -> Nothing
    VisualDone _ -> Nothing
    SimplifyPrDone _ -> Nothing
    AwaitCiGreen _ -> Nothing
    AwaitCiRed _ _ -> Nothing
    FixPrDone _ -> Nothing
    GapsDone -> Nothing

{- | A @brief.written@ settles the architect's prompt: a child spawned on
it is bound by it, with no second confirm.
-}
briefed :: Outcome (s :: TicketStep) l -> Maybe Agreed
briefed = \case
    BriefWritten _ -> Just BriefAgreed
    TicketWritten _ -> Nothing
    ExplainDone -> Nothing
    DocWritten _ -> Nothing
    ReviewCodeSpawned -> Nothing
    ReviewCodeHandedBack -> Nothing

-- | The ticket written or edited.
ticketOf :: Outcome (s :: TicketStep) l -> Maybe Url
ticketOf = \case
    TicketWritten url -> Just url
    ExplainDone -> Nothing
    DocWritten _ -> Nothing
    BriefWritten _ -> Nothing
    ReviewCodeSpawned -> Nothing
    ReviewCodeHandedBack -> Nothing

-- | What a build step's outcome needs of the slices.
slicingOf :: Outcome (s :: BuildStep) l -> Maybe Slicing
slicingOf = \case
    SliceDone -> Just Drawn
    ImplementSliceDone -> Nothing
    ImplementDone _ -> Nothing
    DraftDone _ -> Nothing
    RefactorDone _ -> Nothing

-- | The slices hold what the outcome needs, or why not.
sliced :: SliceWork -> Slicing -> Either Refusal ()
sliced slices = \case
    Drawn -> case Work.nodesOf Slice.kind slices of
        [] -> Left NoSlice
        _ : _ -> Right ()

{- | The reviewers a @review_plan.done@ plants in its own write, before it,
so the reviewers' await it leads to waits on them: at the run's first
grouping, the locked set by the one seed rule ("State.Review.Seed") at the
tier it records on each shard, then a reviewer per group in place of the
groups before. A regroup (the run moved back to @review_plan@) replaces the
group reviewers alone: the locked set stays as planted, so a regroup from no
group to some keeps a Balanced regressions reviewer the first group would
carry, and a shard planned since gets no locked reviewer (known gaps).
Nothing for any other event, or one the fold refuses: a @review_plan.done@'s
plants are 'Just', none too.
-}
plantedBy :: OpenGraph -> RunState -> Natural -> Event -> Maybe Plants
plantedBy g state n event = case (outcomeOf event, applyEvent g state n event) of
    (Just (scope, outcome), Right _) -> case (effects n scope outcome).reviewing of
        Just (Partitions tiered groups) ->
            Just
                Plants
                    { events = planting tiered state groups
                    , shardsFit =
                        Reviewer.shardsFit
                            (fuelOf state)
                            (toList (seedAt tiered state groups))
                            groups
                    }
        Just StillPartitions -> Nothing
        Nothing -> Nothing
    (Just _, Left _) -> Nothing
    (Nothing, _) -> Nothing

{- | The risk a review's risk loop gathers, logged in the write of the
loop's @notes.done@, before it: its researchers' hand-backs and its
skeptics' causes ('riskGathered'). None for any other event: the merged notes of another
loop, or anything else. None either when the review holds a risk already,
of either origin: an inherited one stays.
-}
gatheredBy ::
    Map Log.SourceKind (Log.SourceOrigin, Log.Source) ->
    [Envelope] ->
    Natural ->
    Event ->
    [Event]
gatheredBy sources logged n event = case outcomeOf event of
    Just (scope, outcome)
        | (effects n scope outcome).notesOf == Just riskLoop
        , Map.notMember (Log.BodyOf Log.Risk) sources ->
            riskGathered Log.Gathered (handbacksOf logged riskLoop)
    _ -> []

{- | A review's @gather@ write, at the step's scope, around the sources its
shell read, by its parent's log (none with no parent). Under an engineer
run it inherits that run's research: its @gather@ researchers' hand-backs
as the code context, its @derisk@ loop's, the skeptic's among them, as the
risk, each even when empty, as the gather's end needs every kind. The
research is done then, so the kernel takes the risk loop's @enough@ and
notes in the same write: the lead spends no turn on it. Under any other
parent, or none, no research reads the code around the change: its code
context is empty, and the risk loop is the lead's.
-}
gatherWrite :: ScopePath -> [Envelope] -> [Event] -> [Event]
gatherWrite scope parent gathered = case runStart . (.event) =<< listToMaybe parent of
    Just Start {flow = Leads Engineer} ->
        ReviewGathered
            Log.Inherited
            (Log.Body Log.CodeContext (handbacksSource (handbacksOf parent gatherName)))
            : riskGathered Log.Inherited (handbacksOf parent deriskName)
                <> gathered
                <> [ done
                   , Event.tookIn scope (Pick.Picked @"enough" riskPick)
                   , Event.tookIn (scope <> scopePath riskLoop) NotesDone
                   ]
    Just Start {flow = Leads TenX} -> ownResearch
    Just Start {flow = Leads Architect} -> ownResearch
    Just Start {flow = Reviews _} -> ownResearch
    Nothing -> ownResearch
  where
    done = Event.tookIn scope GatherSourcesDone
    ownResearch =
        ReviewGathered Log.Gathered (Log.Body Log.CodeContext "") : gathered <> [done]
    -- The risk loop's pick, as 'State.Flow.Block.risk' draws it with no other action.
    riskPick = Pick.Pick @'Ctx @'[ '("enough", 'Ctx), '("research", 'Ctx)] riskLoop

{- | A risk loop's hand-backs as the review's risk, and the causes its
skeptics listed in them, read per hand-back by its role, never from the
joined text: none when no skeptic handed back.
-}
riskGathered :: Log.SourceOrigin -> [(AgentRole, Text)] -> [Event]
riskGathered origin handbacks =
    ReviewGathered origin (Log.Body Log.Risk (handbacksSource handbacks))
        : [CausesListed (Cause.listing skeptics) | not (null skeptics)]
  where
    skeptics = [text | (role, text) <- handbacks, role == skeptic]

-- | Hand-backs as one source, each under its role.
handbacksSource :: [(AgentRole, Text)] -> Text
handbacksSource handbacks =
    Text.intercalate
        "\n\n"
        ["## " <> roleText role <> "\n\n" <> text | (role, text) <- handbacks]

{- | The hand-back of each researcher of a research loop, in the order they
were spawned, with its role. A researcher is the loop's by the spawn logged
with its span, on the line before it, as the spawn hook writes both. Only
research counts ('researchToken'), and only with text: a failed or blank
hand-back is no source.
-}
handbacksOf :: [Envelope] -> Name -> [(AgentRole, Text)]
handbacksOf logged loop =
    [ (researcher.role, text)
    | researcher <- researchersIn logged loop
    , Just (_, WithHandback told text) <- [researcher.ended]
    , researchToken (toldWord told)
    , not (Text.null (Text.strip text))
    ]

{- | Whether a hand-back of this token carries research: facts, a decision
the facts lead to, or what blocks them. A failed one, or one still awaiting
its work, carries none.
-}
researchToken :: TokenWord -> Bool
researchToken = \case
    ReadyWord -> True
    NeedsDecisionWord -> True
    BlockedWord -> True
    AwaitWord -> False
    FailedWord -> False

-- | A researcher of a research loop: its role, its spawn's seq, and its span's end with that end's seq, if it ended.
data Researcher = Researcher
    { role :: AgentRole
    , spawnedAt :: Natural
    , ended :: Maybe (Natural, SpanEnding)
    }

{- | Each researcher of a research loop, in the order they were spawned. A
researcher is the loop's by the spawn logged with its span, on the line
before it, as the spawn hook writes both. The last end counts: a real
hand-back replaces an end with none.
-}
researchersIn :: [Envelope] -> Name -> [Researcher]
researchersIn logged loop =
    [ Researcher start.role spawn.seq (endingOf (SpanId line.seq))
    | (spawn, line) <- zip logged (drop 1 logged)
    , spawn.seq + 1 == line.seq
    , spawnedIn spawn.seq spawn.event == Just loop
    , SpanStarted start <- [line.event]
    ]
  where
    spawnedIn seq' spawn = do
        (scope, outcome) <- outcomeOf spawn
        (effects seq' scope outcome).spawnsIn
    endingOf span' =
        listToMaybe . reverse $
            [ (line.seq, ending)
            | line <- logged
            , SpanEnded ended ending _ _ <- [line.event]
            , ended == span'
            ]

{- | A researcher's end a strict review plans on: a research hand-back
('researchToken') with facts after its line 1. An empty, failed or awaiting
one, or none, is no research.
-}
qualifies :: SpanEnding -> Bool
qualifies = \case
    WithHandback told text ->
        researchToken (toldWord told)
            && not (Text.null (Text.strip (Text.drop 1 (Text.dropWhile (/= '\n') text))))
    NoHandback _ -> False

-- | The researcher ended in a hand-back the review plans on ('qualifies').
qualified :: Researcher -> Bool
qualified researcher = maybe False (qualifies . snd) researcher.ended

{- | The review's research loop whose @enough@ the event is, while none of
its researchers qualifies ('qualifies'): no research to plan on yet.
-}
unreadyResearch :: [Envelope] -> Event -> Maybe Name
unreadyResearch logged event =
    mfilter
        (not . any qualified . researchersIn logged)
        (researchTaking enoughOutcome event)

{- | The review's research loop the run stands at the pick of, not stopped,
while none of its researchers qualifies ('qualifies'): its @enough@ is
'unreadyResearch'.
-}
unreadyAt :: [Envelope] -> RunState -> Maybe Name
unreadyAt logged state = case (state.stopped, state.at) of
    (Nothing, At place)
        | namedState riskLoop == place.name
            && not (any qualified (researchersIn logged riskLoop)) ->
            Just riskLoop
        | otherwise -> Nothing
    (Nothing, Out) -> Nothing
    (Nothing, Exit) -> Nothing
    (Just _, _) -> Nothing

{- | Whether a review's gather stops the run here: it stands at a research
loop's pick ('unreadyAt'), each of the loop's researchers ended with no
facts, and the next is a respawn past 'researchRespawnCap'. A loop with a
researcher that qualifies, or one still running, never stops. Derived from
the log alone, as no event counts respawns.
-}
researchStops :: [Envelope] -> RunState -> Bool
researchStops logged state = case unreadyAt logged state of
    Just loop ->
        let researchers = researchersIn logged loop
         in not (null researchers)
                && all (isJust . (.ended)) researchers
                && respawns logged >= researchRespawnCap
    Nothing -> False

{- | The respawns so far, when the event picks a research loop's @research@
whose researchers missed already, past 'researchRespawnCap': a respawn the
review's gather may not make. A loop's first researchers are no respawn.
-}
spentResearch :: [Envelope] -> Event -> Maybe Natural
spentResearch logged event = do
    loop <- researchTaking (OutcomeName "research") event
    respawns logged <$ mfilter (== 0) (respawnsLeft logged loop)

-- | The research loop of a review's gather whose outcome of this name the event takes.
researchTaking :: OutcomeName -> Event -> Maybe Name
researchTaking name event =
    listToMaybe
        [ riskLoop
        | Took scope outcome <- [event]
        , tookEvent scope outcome == EventName (namedState riskLoop) name
        ]

{- | The respawns a review's gather makes before it stops, researcher's and
skeptic's alike: one count across its risk loop.
-}
researchRespawnCap :: Natural
researchRespawnCap = 3

-- | Why a review's gather spawns no researcher again, past this many respawns.
researchSpentText :: Natural -> Text
researchSpentText n =
    "the review's researchers handed back no facts to plan on, "
        <> tshow n
        <> " respawns spent"

{- | A gather's respawns in its risk loop: each researcher spawned after
another of the loop ended with no facts. Researchers spawned at once
are none, so a loop's first wave is never charged.
-}
respawns :: [Envelope] -> Natural
respawns logged =
    genericLength
        [ ()
        | let researchers = researchersIn logged riskLoop
        , researcher <- researchers
        , any (missedBefore researcher.spawnedAt) researchers
        ]
  where
    missedBefore at other = case other.ended of
        Just (endedAt, ending) -> endedAt < at && not (qualifies ending)
        Nothing -> False

{- | The respawns a review's gather may still make when its research loop of
this name spawns again: none charged while none of the loop's researchers
ended with no facts, as its first wave is never charged ('respawns').
-}
respawnsLeft :: [Envelope] -> Name -> Maybe Natural
respawnsLeft logged loop
    | loop == riskLoop && any missed (researchersIn logged loop) =
        Just (researchRespawnCap - min researchRespawnCap (respawns logged))
    | otherwise = Nothing

-- | The research loop a gather step stands in: its scope's innermost name.
loopOf :: ScopePath -> Maybe Name
loopOf scope = listToMaybe (reverse (scopeNames scope))

{- | The role of each researcher of a research loop still running or ended
with facts to plan on ('qualifies'), in the order they were spawned: one
that missed stands for nothing, so its role is due again.
-}
standingRoles :: [Envelope] -> Name -> [AgentRole]
standingRoles logged = map (.role) . filter (not . missed) . researchersIn logged

-- | The researcher ended with no facts to plan on.
missed :: Researcher -> Bool
missed researcher = maybe False (not . qualifies . snd) researcher.ended

-- | The spawn of a research loop's researcher.
spawnOf :: Outcome (s :: GatherStep) l -> Maybe ()
spawnOf = \case
    ResearchSpawned -> Just ()
    ResearchHandedBack -> Nothing
    InterviewAsked -> Nothing
    DeriskResearchSpawned -> Just ()
    DeriskResearchHandedBack -> Nothing
    DeriskInterviewAsked -> Nothing
    DiscussAsked -> Nothing
    NotesDone -> Nothing

-- | The merge of a research loop's notes.
notesDone :: Outcome (s :: GatherStep) l -> Maybe ()
notesDone = \case
    NotesDone -> Just ()
    ResearchSpawned -> Nothing
    ResearchHandedBack -> Nothing
    InterviewAsked -> Nothing
    DeriskResearchSpawned -> Nothing
    DeriskResearchHandedBack -> Nothing
    DeriskInterviewAsked -> Nothing
    DiscussAsked -> Nothing

{- | A @review_plan.done@'s plants, and the most shards a fresh plan of its
lanes and groups may have within the cap ('Reviewer.shardsFit'), which a
refusal past the cap tells.
-}
data Plants = Plants {events :: [Event], shardsFit :: Natural}
    deriving stock (Eq, Show)

{- | The events that plant the reviewers of these groups at this tier on the
review's shards, as 'plantedBy' says.
-}
planting :: Tiered -> RunState -> [NonEmpty RequirementId] -> [Event]
planting tiered state groups =
    Reviewer.planting (Log.shardOrder state.review) seeded groups state.reviewers
  where
    seeded
        | firstGrouping = toList (seedAt tiered state groups)
        | otherwise = []
    -- No reviewer planted before, live or dropped.
    firstGrouping =
        null (Work.nodesOf Reviewer.kind state.reviewers)
            && Set.null state.reviewers.dropped

-- | The locked reviewers the seed rule picks at this tier for these groups.
seedAt ::
    Tiered -> RunState -> [NonEmpty RequirementId] -> NonEmpty LockedReviewer
seedAt tiered state groups =
    lockedReviewers
        (fuelOf state)
        tiered.tier
        tiered.facts
        (GroupCount (genericLength groups))

-- | The draft PR a draft names.
built :: Outcome (s :: BuildStep) l -> Maybe DraftPr
built = \case
    DraftDone pr -> Just pr
    SliceDone -> Nothing
    ImplementSliceDone -> Nothing
    ImplementDone _ -> Nothing
    RefactorDone _ -> Nothing

{- | A breakdown, logged at seq @n@, closes its fan-out's drafted plan; a
legacy one listing its tasks sets them, each under an id no breakdown of
the run names. Its end is checked as it is written ('leaves').
-}
fanOutcome ::
    Natural ->
    ScopePath ->
    Outcome (s :: FanStep) l ->
    Map ScopedFan TaskWork ->
    Either Task.Refusal (Map ScopedFan TaskWork)
fanOutcome n scope outcome fans = case outcome of
    BreakdownDone fan made ->
        (\closed -> Map.insert (here fan) closed fans) <$> case made of
            TasksAdded -> Task.agreed (fanIn fans (here fan))
            TasksListed tasks ->
                traverse_ (Task.unnamed (Map.elems fans) . (.id)) (Event.taskList tasks)
                    >> Task.broken n tasks (fanIn fans (here fan))
    MergeDone fan _ -> fans <$ Task.closed (fanIn fans (here fan))
    MergeNextRound fan -> fans <$ Task.closed (fanIn fans (here fan))
  where
    here = ScopedFan scope

-- | The 10x's next round agrees on its plan anew.
replans :: Outcome (s :: FanStep) l -> Maybe Agreed
replans = \case
    MergeNextRound _ -> Just NothingAgreed
    BreakdownDone _ _ -> Nothing
    MergeDone _ _ -> Nothing

{- | The run's work ends: @merge.done@. A next round goes on, its epics
still open for it.
-}
endsWork :: Outcome (s :: FanStep) l -> Bool
endsWork = \case
    MergeDone _ _ -> True
    MergeNextRound _ -> False
    BreakdownDone _ _ -> False

-- | The bases a breakdown's tasks name.
basesOf :: Outcome (s :: FanStep) l -> [Base]
basesOf = \case
    BreakdownDone _ made -> case made of
        TasksAdded -> []
        TasksListed tasks -> map (.base) (Event.taskList tasks)
    MergeDone _ _ -> []
    MergeNextRound _ -> []

{- | Every epic these bases name is one the run opened, at any stage
('Epic.opened'): a task never builds on an epic before its @epic_opened@.
-}
epicsOf :: [Base] -> RunState -> Either Refusal ()
epicsOf bases state = Bifunctor.first EpicRefused (traverse_ (Epic.opened state.epics) bases)

{- | A skip the run may take: one its Fuel allows, and @ready@'s on a round
on an existing PR at every Fuel, which leaves the PR as it is, by the
task's shape. A stored @skip_refine@ of a plan its parent decided folds too
('oldSettledSkip'); the shell refuses a new one ('skipRefused').
-}
skipped :: RunState -> ScopePath -> Skipping -> Either Refusal ()
skipped state scope = \case
    ByLevel name when
        | fuelSkips state when || oldSettledSkip state name -> Right ()
        | otherwise -> notSkippable scope (nameText name)
    ByShape
        | onRound (shape state) -> Right ()
        | otherwise -> notSkippable scope (stateNameText (stepName Ready))

{- | A new skip the run's Fuel does not allow, which the shell refuses before
it appends: the fold alone still takes an old settled skip ('oldSettledSkip'),
so a log from before every child refined its plan still replays. @n@ is the
event's seq.
-}
skipRefused :: RunState -> Natural -> Event -> Either Refusal ()
skipRefused state n event = case outcomeOf event of
    Just (scope, outcome)
        | Just (ByLevel name when) <- (effects n scope outcome).skip
        , not (fuelSkips state when) ->
            notSkippable scope (nameText name)
    _ -> Right ()

{- | A new lead's record of a reviewer's worker its slot takes no more, which
the shell refuses before it appends: the fold alone takes one past the cap
as moving none ('Reviewer.recorded'), so an older log still replays.
-}
reviewerRefused :: RunState -> Event -> Either Refusal ()
reviewerRefused state = \case
    ReviewerMoved reviewer move ->
        void
            ( Bifunctor.first
                ReviewerRefused
                (Reviewer.moved (fuelOf state) reviewer move state.reviewers)
            )
    Started _ -> Right ()
    Extended _ -> Right ()
    Gapped _ -> Right ()
    Took _ _ -> Right ()
    Stopped _ -> Right ()
    Reopened _ -> Right ()
    Overridden _ _ -> Right ()
    Refused _ -> Right ()
    Asked _ _ -> Right ()
    RetaggedSecurity _ -> Right ()
    RuledOn _ _ -> Right ()
    Forwarded _ _ -> Right ()
    Answered {} -> Right ()
    QuestionParked _ _ -> Right ()
    Spawning _ -> Right ()
    Spawned _ -> Right ()
    Resumed _ _ -> Right ()
    Gone _ _ -> Right ()
    HandedBack {} -> Right ()
    TaskMoved _ _ -> Right ()
    Held _ _ -> Right ()
    ActedOn _ _ -> Right ()
    TaskAdded _ _ -> Right ()
    TaskChanged _ _ -> Right ()
    TaskDropped _ -> Right ()
    Restarted -> Right ()
    WorkerHandedBack _ _ -> Right ()
    AgentEnded _ -> Right ()
    Voided _ _ -> Right ()
    WorktreeMoved _ _ -> Right ()
    ArtifactLogged {} -> Right ()
    Noted {} -> Right ()
    Retiered _ _ -> Right ()
    HandedOver _ -> Right ()
    SessionStarted _ -> Right ()
    GapMoved _ _ -> Right ()
    GapSourced _ _ -> Right ()
    SpanStarted _ -> Right ()
    SpanEnded {} -> Right ()
    EpicMoved _ _ -> Right ()
    TaskHead _ _ -> Right ()
    TaskBaseChanged {} -> Right ()
    Instructed _ _ -> Right ()
    UserNeeded _ -> Right ()
    UserNeededDone _ _ -> Right ()
    StopgapSet {} -> Right ()
    StopgapUnset _ _ -> Right ()
    SliceAdded _ -> Right ()
    SliceChanged _ -> Right ()
    SliceDropped _ -> Right ()
    SliceMoved _ _ -> Right ()
    RequirementAdded _ _ -> Right ()
    RequirementChanged _ _ -> Right ()
    RequirementDropped _ -> Right ()
    FedBack _ _ -> Right ()
    ReviewerPlanted _ -> Right ()
    ReviewerDropped _ -> Right ()
    ReviewGathered _ _ -> Right ()
    CausesListed _ -> Right ()
    CauseOwned _ _ -> Right ()
    ShardPlanned _ -> Right ()
    ShardDropped _ -> Right ()
    FileDeferred _ _ -> Right ()
    FileReviewed {} -> Right ()
    FindingRaised _ _ -> Right ()
    FindingTriaged _ _ -> Right ()
    ConcernDropped _ _ -> Right ()
    RequirementJudged {} -> Right ()
    Observed _ -> Right ()
    SelfResumed _ -> Right ()

-- | The run's Fuel lets the agent, or the changed lines, skip the block.
fuelSkips :: RunState -> PerFuel SkipWhen -> Bool
fuelSkips state when = atFuel (fuelOf state) when /= Never

notSkippable :: ScopePath -> Text -> Either Refusal ()
notSkippable scope block = Left (NotSkippable (Name (qualifyText scope block)))

-- | What the run does to its PR: its start's.
shape :: RunState -> Shape
shape state = principalShape state.start.principal

-- | The run is a round on a PR that exists already, named at init or by its parent's breakdown.
onRound :: Shape -> Bool
onRound = \case
    OwnPr -> False
    RoundOn _ -> True

-- | The run's plan needs no confirm from the user: its parent decided it.
planSettled :: RunState -> Bool
planSettled state = principalPlan state.start.principal == ParentDecided

-- | The rung the run's questions climb from: the role that leads its flow stands on it.
rungOf :: RunState -> Role.Rung
rungOf state = (Role.role (runFlowName state.start.flow)).rung

{- | The correction the current plan round is for: the latest @adjust@'s, while
the loop round it opened is still the run's. Its line opens a round of the
loop it goes back round, so leaving that loop, or entering it anew, leaves
none.
-}
correction :: RunState -> Maybe Correction
correction state =
    snd
        <$> Map.lookupMax
            ( Map.filterWithKey
                (\n _ -> any (any ((== n) . (.opened))) state.rounds)
                state.corrections
            )

{- | A @skip_refine@ of a plan its parent decided, at any Fuel: such a child
skipped refine until every child refined its plan. Stored 10x children hold
the line, so the fold keeps taking it; nothing records a new one.
-}
oldSettledSkip :: RunState -> Name -> Bool
oldSettledSkip state block = block == refineName && planSettled state

{- | A task added, a round asked, a task sent an agent or a child resumed
at its fan-out's merge reopens that fan-out, where it is spawned, or hands
back, as any task does; the fan-out is left again once every task is
settled. At any other state the run stays where it is.
-}
reopened ::
    OpenGraph -> Natural -> ScopedFan -> RunState -> Either Refusal RunState
reopened g n scoped state = case state.at of
    At place
        | place.scope == scoped.scope
        , place.name == mergeName scoped.fan ->
            overridden g n state (qualify place.scope (namedState scoped.fan))
    At _ -> Right state
    Out -> Right state
    Exit -> Right state

{- | A fan-out inside the scopes it sits in: two scoped copies of one
fan-out are two, each with its own tasks and children.
-}
data ScopedFan = ScopedFan {scope :: ScopePath, fan :: Name}
    deriving stock (Eq, Ord, Show)

-- | The fan-out the run is at: at its breakdown, its own state or its merge.
fanAt :: Node -> Maybe ScopedFan
fanAt = \case
    At place -> ScopedFan place.scope <$> fanOf place.name
    Out -> Nothing
    Exit -> Nothing

-- | A fan-out's tasks and children: empty before its breakdown.
fanIn :: Map ScopedFan TaskWork -> ScopedFan -> TaskWork
fanIn fans fan = Map.findWithDefault Work.empty fan fans

-- | The fan-out the run is at, and an empty one at any other state.
currentFan :: RunState -> TaskWork
currentFan state = maybe Work.empty (fanIn state.fans) (fanAt state.at)

{- | A child of a 'State.Flow.Combinator.parallel' is spawned while the run waits
for its group, at its 'State.Category.Flow.Await': the 10x spawns an
engineer once its task's dependencies merged.
-}
atAwait :: OpenGraph -> Node -> Either Refusal ()
atAwait g at = case at of
    At place | Just (Awaiting _) <- Map.lookup place g.groupStates -> Right ()
    _ -> Left (NoEdge at (fanEvent Spawns (nodeName at)))

-- | A child's hand-back stays where the graph has that fan-out event: at the fan-out.
atFan :: OpenGraph -> Node -> FanEvent -> Either Refusal ()
atFan g at event = case at of
    At place | Just Edge {arrow = Stay} <- step g place name -> Right ()
    _ -> Left (NoEdge at name)
  where
    name = fanEvent event (nodeName at)

{- | A question the run asks: its own question at a capped step, as the
interview's, spends the step's meter. Asking whether to go on spends none.
-}
asked :: OpenGraph -> RunState -> Asking -> Either Refusal RunState
asked g state asking
    | Set.member qid state.everAsked = Left (AskedTwice qid)
    | otherwise = do
        meters <- if spends then spend g state RecordedAsk else Right state.meters
        Right
            state
                { pending = state.pending <> [Pending asking ForTriage]
                , everAsked = Set.insert qid state.everAsked
                , meters
                , askedHere =
                    if spends && any usedUp (spentByAsk g state {meters})
                        then []
                        else state.askedHere <> [asking.question]
                }
  where
    qid = asking.question.qid
    spends = case (asking.from, asking.question.kind) of
        (Itself, Ask.Stuck) -> False
        (Itself, _) -> True
        (Subagent _, _) -> False
        (ChildRun _, _) -> False

{- | An @extend@ grants again every budget the user may extend that holds
the run: their meters start afresh, and the run may ask whether to go on
once more. The other questions asked here stay asked: a Confirm answered
at the cap is not asked again after the extend it led to.
-}
extended :: OpenGraph -> RunState -> Either Refusal RunState
extended g state = case extendable g state of
    [] -> Left NothingToExtend
    regranted ->
        Right
            state
                { meters = foldr Map.delete state.meters regranted
                , askedHere = filter (not . goesOn . (.kind)) state.askedHere
                }
  where
    goesOn = \case
        Ask.Stuck -> True
        Ask.Fact -> False
        Ask.Pick -> False
        Ask.Design -> False
        Ask.Scope -> False
        Ask.Confirm -> False
        Ask.Security -> False

-- | The budgets holding the run that the user may extend: what an @extend@ grants again.
extendable :: OpenGraph -> RunState -> [Metered]
extendable g state = Map.keys (Map.filter (\budget -> extends budget.cap.atCap) (budgets g state))
  where
    extends = \case
        Extend -> True
        Refuse -> False
        Stop -> False

{- | What the event spends of each cap at the run's place. Past the cap at
the run's Fuel it is refused; a 'State.Category.Meter.PerGroup' cap the
kernel only counts.
-}
spend ::
    OpenGraph -> RunState -> Recorded -> Either Refusal (Map Metered Natural)
spend g state recorded = case state.at of
    At place ->
        foldM
            charge
            state.meters
            [(metered, cap) | (metered, cap) <- Map.toList g.caps, metered.place == place]
    Out -> Right state.meters
    Exit -> Right state.meters
  where
    charge meters (metered, cap) = do
        let before = Map.findWithDefault 0 metered meters
        spent <- case (spentBy cap.meter recorded, allowed (atFuel (fuelOf state) cap.limit)) of
            (0, _) -> Right before
            (cost, Just most) | before + cost > most -> Left (OutOfBudget cap most)
            (cost, _) -> Right (before + cost)
        Right (if spent == 0 then meters else Map.insert metered spent meters)

{- | At a group's 'State.Category.Flow.Await', the 'ledger''s open children
its runner awaits ('awaitedBy'), and the work nodes the group waits on not
yet settled with no worker at work on them, or not yet planted
('unworked'): the state is left only at none (an AND-join). None elsewhere.
-}
awaitedOpen :: OpenGraph -> RunState -> Place -> Natural
awaitedOpen g state place = case Map.lookup place g.groupStates of
    Just (Awaiting group) ->
        genericLength (filter (awaitedBy group.runner) (ledger g state))
            + maybe 0 (unworked state place.scope) (awaitedNamed place.name)
    Just (Forking _) -> 0
    Nothing -> 0

{- | Whether a group of this runner waits on the open child: a fork of
agents on their spans; a fork of child runs on the runs alone, as each
lead's hooks may never fire. A child yet to start holds the await too: an
untasked child's init is what moves its run from the fork to the await,
and a tasked child's task is 'unworked' until it runs.
-}
awaitedBy :: Runner -> Open -> Bool
awaitedBy runner open =
    open.family == Role.runnerRole runner && case (runner, open.child) of
        (Agents _, SpanChild _) -> True
        (Agents _, RunChild _) -> False
        (ChildRuns _, RunChild _) -> True
        (ChildRuns _, SpanChild _) -> False

{- | Whether the family leads the child runs of a fork of the graph: its
spans are telemetry, so a run's hand-back waits on none of them.
-}
leadsChildRuns :: OpenGraph -> AgentRole -> Bool
leadsChildRuns g family =
    or
        [ Role.runnerRole group.runner == family
        | Awaiting group <- Map.elems g.groupStates
        , ChildRuns _ <- [group.runner]
        ]

{- | At an await of child runs this family leads, the child runs still open,
oldest first: a hand-back there by a role of the family is a child run's
lead's, which no step of this run's takes. None off such an await.
-}
childRunsAwaited :: OpenGraph -> RunState -> AgentRole -> Maybe [RunId]
childRunsAwaited g state family = case state.at of
    At place -> case Map.lookup place g.groupStates of
        Just (Awaiting group) -> case group.runner of
            ChildRuns _
                | Role.runnerRole group.runner == family ->
                    Just [run | Open (RunChild run) runs <- ledger g state, runs == family]
            ChildRuns _ -> Nothing
            Agents _ -> Nothing
        Just (Forking _) -> Nothing
        Nothing -> Nothing
    Out -> Nothing
    Exit -> Nothing

{- | The awaited work's live nodes not settled with no worker at work on
them, as the 'ledger' counts those: a fan-out's tasks with no child
running, or slices or reviewers with no open span, a spent reviewer
settled ('Reviewer.unsettled'). Reviewers count too
while the last grouping's are not all planted ('unplanted'), whatever the
order its rows were written in. A run holds one plan of slices and one of
reviewers, whatever the await's scope.
-}
unworked :: RunState -> ScopePath -> Awaited -> Natural
unworked state scope = \case
    Tasks name ->
        let fan = fanIn state.fans (ScopedFan scope name)
         in idle
                [ref.task | childRun <- Work.running fan, Tasked ref <- [childRun.child.task]]
                (Work.unsettled Task.kind fan)
    Slices ->
        idle
            [slice | OnSlice slice <- spanNodes]
            (Work.unsettled Slice.kind state.slices)
    Reviewers ->
        idle
            [reviewer | OnReviewer reviewer <- spanNodes]
            (Reviewer.unsettled (fuelOf state) state.reviewers)
            + unplanted state
  where
    spanNodes = map (.node) state.workers
    idle worked = genericLength . filter (`notElem` worked)

{- | The last grouping's reviewers no reviewer planted, live or dropped,
stands for yet: one dropped since was planted, and holds no await. A group
reviewer is matched by its requirements, not its number: this kernel's
@review_plan.done@ finds its reviewers planted already, by numbers past those its
own 'planting' would give. An older log's regroup that drew a group it had
may leave before that group's new plant (a known gap: old logs only).
-}
unplanted :: RunState -> Natural
unplanted state =
    genericLength (filter (`notElem` standing) state.grouping)
  where
    standing =
        [ seatOf placed.reviewer
        | listed <- toList state.reviewers.breakdown
        , placed <- toList listed.nodes
        ]

-- | What a reviewer stands for, whatever its number: its lane, or its group's requirements.
seatOf :: Reviewer -> Either Lane (NonEmpty RequirementId)
seatOf = \case
    Locked locked -> Left (laneOf locked)
    Grouped _ group -> Right group

{- | The capped forks whose budget holds the run: a forked child's
hand-back is recorded at one, in its scope, wherever the run is in the
fork's loop. Outside it, its role's hand-back is the step's there, as a
researcher also simplifies the plan.
-}
forks :: OpenGraph -> RunState -> [Metered]
forks g state =
    [ metered
    | metered <- Map.keys (budgets g state)
    , Just (Forking _) <- [Map.lookup metered.place g.groupStates]
    ]

-- | A cap's budget as the run stands: what it spent, and what the run's Fuel allows.
data Budget = Budget {cap :: Cap, spent :: Natural, allows :: Maybe Natural}
    deriving stock (Eq, Show)

-- | Nothing is left of it: the next spend is refused.
usedUp :: Budget -> Bool
usedUp budget = maybe False (budget.spent >=) budget.allows

{- | The budgets that hold the run: of each cap whose innermost loop holds
its place, so the run spends them in this round.
-}
budgets :: OpenGraph -> RunState -> Map Metered Budget
budgets g state =
    Map.mapWithKey
        budgetOf
        (Map.filterWithKey (\metered _ -> heldIn g metered.place state.at) g.caps)
  where
    budgetOf metered cap =
        Budget
            { cap
            , spent = Map.findWithDefault 0 metered state.meters
            , allows = allowed (atFuel (fuelOf state) cap.limit)
            }

-- | The budgets at the run's state that a question spends.
spentByAsk :: OpenGraph -> RunState -> [Budget]
spentByAsk g state =
    filter
        (\budget -> spentBy budget.cap.meter RecordedAsk > 0)
        (budgetsHere g state)

-- | The budgets of the run's state itself, of the 'budgets' that hold it.
budgetsHere :: OpenGraph -> RunState -> [Budget]
budgetsHere g state =
    [ budget
    | (metered, budget) <- Map.toList (budgets g state)
    , At metered.place == state.at
    ]

-- | The ledger after a move: a meter's spend lasts while the run stays in the innermost loop around its step's state.
kept :: OpenGraph -> Node -> Map Metered Natural -> Map Metered Natural
kept g to = Map.filterWithKey (\metered _ -> heldIn g metered.place to)

{- | The node is in the innermost loop around the capped step's place, or the
step is in no loop: the run is still in the rounds the step's meter counts.
-}
heldIn :: OpenGraph -> Place -> Node -> Bool
heldIn g place node = case (innermost g place, node) of
    (Nothing, _) -> True
    (Just loop, At at) -> Set.member at loop.body
    (Just _, Out) -> False
    (Just _, Exit) -> False

retagged :: RunState -> QId -> Either Refusal RunState
retagged state qid = do
    question <- (.question) <$> forTriage qid state.pending
    let raised pending =
            pending
                { asking = pending.asking {question = Question qid Security question.text}
                }
    Right state {pending = adjust qid raised state.pending}

ruledOn :: RunState -> QId -> Proposal -> Either Refusal RunState
ruledOn state qid proposal = do
    asking <- forTriage qid state.pending
    knownBasis state.run state.seen qid proposal.basis
    let rung = rungOf state
        ruled = Ask.rule (upward state asking.from) rung
    ruling <- Bifunctor.first NotAllowed $ case triaging state asking of
        RulesOrForwards -> ruled asking.question.kind asking.question proposal
        RulesOnly -> ruled asking.question.kind asking.question proposal
        ForwardsOnly -> Left (Ask.MayNotRule qid rung asking.question.kind)
    Right
        (weighed asking.from proposal.weight state)
            { pending = close qid state.pending
            , rulings = state.rulings <> [ruling]
            }

-- | A ruling on a child's question weighs on its task ('Task.ruledImportant').
weighed :: Asker -> Ask.Weight -> RunState -> RunState
weighed from weight state = case from of
    -- A run id is its child's alone: whichever fan-out holds it, only it is marked.
    ChildRun child -> state {fans = Map.map (Work.weighed child weight) state.fans}
    Itself -> state
    Subagent _ -> state

{- | A basis naming a line names one the run logged: a hook's line by its
digest, the run's own by its seq. Another run's line is not checked: its
log is not read here.
-}
knownBasis :: RunId -> Set EventId -> QId -> Maybe Basis -> Either Refusal ()
knownBasis run seen qid = \case
    Just (AnsweredBy event@(Hashed _)) -> logged event
    Just (AnsweredBy event@(Numbered on _))
        | on == run -> logged event
        | otherwise -> Right ()
    Just (Obvious _) -> Right ()
    Nothing -> Right ()
  where
    logged event
        | Set.member event seen = Right ()
        | otherwise = Left (UnknownBasis qid event)

-- | What the run may do with a question in triage.
data Triaging = RulesOrForwards | RulesOnly | ForwardsOnly
    deriving stock (Eq, Show)

{- | A question in triage the run may rule on or forward, but a Stuck one
from a child whose task spent its one retry: 'Ask.OneRetry' fails, and the
run's own tries settle it, not the LLM. That one is only forwarded. Once a
forward would stay with the run ('Ask.sendUp'), every question is only ruled.
-}
triaging :: RunState -> Asking -> Triaging
triaging state asking = case upward state asking.from of
    Ask.AnswerSelf -> RulesOnly
    Ask.Up _ -> byRow state asking

-- | 'triaging' where a forward goes up.
byRow :: RunState -> Asking -> Triaging
byRow state asking = case asking.from of
    ChildRun child
        | Ask.authority (rungOf state) asking.question.kind == AnswersIf OneRetry
        , Just holder <- childHolder state child
        , not
            ( Work.retryLeft
                Task.kind
                (fuelOf state)
                (fanIn state.fans holder.fan)
                holder.held.id
            ) ->
            ForwardsOnly
    ChildRun _ -> RulesOrForwards
    Subagent _ -> RulesOrForwards
    Itself -> RulesOrForwards

{- | Where a question from this asker goes when the run sends it up: once
the plan stage it meets is confirmed, one bound for the user stays with the
run ('Ask.sendUp').
-}
upward :: RunState -> Asker -> Ask.Delivery
upward state asker =
    Ask.sendUp (stageFor state.agreed asker) (deliver state.start.principal)

{- | A forward of a question in triage that 'Ask.pass' refuses: once
confirmed, one bound for the user is ruled. The shell refuses it; the fold
checks the row only ('forwarded'), so a log from before the after-confirm
rule still replays.
-}
forwardRefused :: RunState -> QId -> Either Refusal ()
forwardRefused state qid = do
    asking <- forTriage qid state.pending
    void
        ( Bifunctor.first
            NotAllowed
            ( Ask.pass
                (upward state asking.from)
                (rungOf state)
                asking.question.kind
                asking.question
            )
        )

forwarded :: RunState -> QId -> Above -> Either Refusal RunState
forwarded state qid to = do
    asking <- forTriage qid state.pending
    void
        ( Bifunctor.first
            NotAllowed
            ( Ask.passOn
                (rungOf state)
                asking.question.kind
                asking.question
            )
        )
    fromAbove state.start.principal qid to
    Right
        state
            { pending = adjust qid (\pending -> pending {waits = ForAnswer}) state.pending
            }

-- | 'append' takes the answer the run holds again as no news; another is refused.
answered :: RunState -> QId -> Reply -> Above -> Either Refusal RunState
answered state qid reply by = case heldAnswer state qid of
    Just earlier -> Left (AnsweredOtherwise qid earlier)
    Nothing -> firstAnswer state qid reply by

-- | Only a forwarded question is answered from above: a parked one was forwarded before it was parked ('parked').
firstAnswer :: RunState -> QId -> Reply -> Above -> Either Refusal RunState
firstAnswer state qid reply by = do
    asking <- forwardedAsking qid state.pending
    fromAbove state.start.principal qid by
    Right
        state
            { pending = close qid state.pending
            , answers = state.answers <> [Answer asking.question reply asking.step]
            }

{- | A forwarded question parked, or parked again with another reason: it
stays open. One still in triage is refused like its answer, so a park never
lets a kind the run must answer itself be answered from above ('Ask.pass').
-}
parked :: RunState -> QId -> OneLine -> Either Refusal RunState
parked state qid why = do
    _ <- forwardedAsking qid state.pending
    Right
        state
            { pending = adjust qid (\pending -> pending {waits = ForLater why}) state.pending
            }

-- | The question this run forwarded, parked or not, for its answer to come down.
forwardedAsking :: QId -> [Pending] -> Either Refusal Asking
forwardedAsking qid pending =
    pendingOf qid pending >>= \open -> case open.waits of
        ForTriage -> Left (NotForwarded qid)
        ForAnswer -> Right open.asking
        ForLater _ -> Right open.asking

-- | The question this run has yet to rule on or forward.
forTriage :: QId -> [Pending] -> Either Refusal Asking
forTriage qid pending =
    pendingOf qid pending >>= \open -> case open.waits of
        ForTriage -> Right open.asking
        ForAnswer -> Left (AlreadyForwarded qid)
        ForLater _ -> Left (IsParked qid)

pendingOf :: QId -> [Pending] -> Either Refusal Pending
pendingOf qid = maybe (Left (NotPending qid)) Right . find ((== qid) . pendingId)

adjust :: QId -> (Pending -> Pending) -> [Pending] -> [Pending]
adjust qid change =
    map (\pending -> if pendingId pending == qid then change pending else pending)

close :: QId -> [Pending] -> [Pending]
close qid = filter ((/= qid) . pendingId)

pendingId :: Pending -> QId
pendingId pending = pending.asking.question.qid

-- | The answer from above the run holds to this question, if it was answered.
heldAnswer :: RunState -> QId -> Maybe Reply
heldAnswer state qid = (.given) <$> find ((== qid) . (.about.qid)) state.answers

-- | Each question the run ruled on or had answered from above, with its kind and answer: a ruling's is an option chosen.
given :: RunState -> [(QId, Kind, Reply)]
given state =
    [ (ruling.qid, ruling.kind, Chose (oneLineText ruling.proposal.answer))
    | ruling <- state.rulings
    ]
        <> [(answer.about.qid, answer.about.kind, answer.given) | answer <- state.answers]

-- | The question pending under this id, if one is.
pendingAt :: RunState -> QId -> Maybe Pending
pendingAt state qid = find ((== qid) . pendingId) state.pending

-- | Why the question is parked, if it is.
parkedFor :: RunState -> QId -> Maybe OneLine
parkedFor state qid =
    pendingAt state qid >>= \pending -> case pending.waits of
        ForLater why -> Just why
        ForTriage -> Nothing
        ForAnswer -> Nothing

{- | A parked task's children wait on no answer: the questions they asked
leave the pending ones, as no child of it will read an answer.
-}
unaskedBy :: TaskWork -> TaskId -> RunState -> RunState
unaskedBy fan task state = state {pending = filter (not . byChild . (.asking.from)) state.pending}
  where
    children = map (.child.run) (Work.childrenOf Task.kind fan task)
    byChild = \case
        ChildRun run -> run `elem` children
        Itself -> False
        Subagent _ -> False

-- | The children whose question is still open, in triage or with the user: none of their tasks is retried.
askingChildren :: RunState -> [RunId]
askingChildren state = [run | pending <- state.pending, ChildRun run <- [pending.asking.from]]

-- | The state a question asked now is asked at, inside its scopes; past the end, the port's name.
askedAt :: RunState -> StateName
askedAt state = nodeName state.at

-- | A node's state, inside its scopes; past the end, the port's name.
nodeName :: Node -> StateName
nodeName = \case
    At place -> placeName place
    Out -> StateName "out"
    Exit -> StateName "exit"

-- | The PR the run recorded last: the one it published, else its draft.
recordedPr :: RunState -> Maybe Url
recordedPr state = state.published <|> (.url) <$> state.drafted

standingOf :: RunState -> Standing
standingOf state = case (state.stopped, state.at) of
    (Just stop, _) -> RunStopped stop
    (Nothing, At _) -> RunActive
    (Nothing, Out) -> RunFinished
    (Nothing, Exit) -> RunFinished

-- | The run stopped, or left its flow.
over :: RunState -> Bool
over state = case standingOf state of
    RunActive -> False
    RunStopped _ -> True
    RunFinished -> True

-- | Questions go up to, and answers come down from, whoever started the run.
fromAbove :: Principal -> QId -> Above -> Either Refusal ()
fromAbove principal qid named
    | named == deliver principal = Right ()
    | otherwise = Left (NotAbove qid named)

overridden ::
    OpenGraph -> Natural -> RunState -> StateName -> Either Refusal RunState
overridden g n state target = case Set.toList (Set.filter (\place -> placeName place == target) (places g)) of
    [place] -> Right (movedTo g n state (At place))
    _ -> Left (NoSingleState target)

-- | The run moved to the node off the flow's edges by the line of this seq, as an override moves it.
movedTo :: OpenGraph -> Natural -> RunState -> Node -> RunState
movedTo g n state to =
    state
        { at = to
        , rounds = enter g n Nothing state.at to state.rounds
        , meters = kept g to state.meters
        , askedHere = []
        }

{- | The rounds after a move from one node to another by the line of this
seq. A loop's own back edge starts its next round; one entered from outside,
or restarted by an enclosing loop's next round, starts at round one; one left
is closed. The rounds bound nothing: they are the history the stuck rule reads.
-}
enter ::
    OpenGraph ->
    Natural ->
    Maybe Name ->
    Node ->
    Node ->
    Map Name (NonEmpty Round) ->
    Map Name (NonEmpty Round)
enter g n back from to current = Map.mapMaybeWithKey around g.loops
  where
    inside loop = \case
        At place -> Set.member place loop.body
        Out -> False
        Exit -> False
    restarts loop = case back of
        Just outer ->
            maybe
                False
                (\outerAt -> loop.body `Set.isProperSubsetOf` outerAt.body)
                (Map.lookup outer g.loops)
        Nothing -> False
    around name loop = case (inside loop to, Map.lookup name current) of
        (False, _) -> Nothing
        (True, Just done) | back == Just name -> Just (done <> firstRound n)
        (True, Just done) | inside loop from && not (restarts loop) -> Just done
        (True, _) -> Just (firstRound n)

{- | No back-arrow has brought the run round to its state again: it is in
the first round of the innermost loop around it, or in no loop. A review's
first pick is, right after its child review run.
-}
inFirstRound :: OpenGraph -> RunState -> Bool
inFirstRound g state = maybe True ((== 1) . length) (roundsHere g state)

-- | The rounds so far of the innermost loop around the run's state: none in no loop.
roundsHere :: OpenGraph -> RunState -> Maybe (NonEmpty Round)
roundsHere g state = case state.at of
    At place ->
        case sortOn
            (Set.size . (.body) . snd)
            (filter (Set.member place . (.body) . snd) (Map.toList g.loops)) of
            (name, _) : _ -> Map.lookup name state.rounds
            [] -> Nothing
    Out -> Nothing
    Exit -> Nothing

{- | The seq of the line that opened the run's round of the innermost loop
around its state: 0, the whole log, in no loop.
-}
roundOpened :: OpenGraph -> RunState -> Natural
roundOpened g state = maybe 0 ((.opened) . NonEmpty.last) (roundsHere g state)

{- | The areas the fixers said they touched, the union of the @Touches:@
lines of the slice hand-backs logged from this seq on: a set's union, so
in any order. A slice that builds names none ('WorkerEnded'), so only fix
slices add any.
-}
touchedSince :: Natural -> [Envelope] -> Set Area
touchedSince opened logged =
    mconcat
        [ areas
        | envelope <- logged
        , envelope.seq >= opened
        , SliceMoved _ (WorkerEnded _ _ areas) <- [envelope.event]
        ]

-- | A loop's rounds from its first, opened by the line of this seq.
firstRound :: Natural -> NonEmpty Round
firstRound n = Round n Set.empty :| []

noteProblems :: Set Problem -> NonEmpty Round -> NonEmpty Round
noteProblems new = lastRound (\r -> r {found = r.found <> new})

lastRound :: (Round -> Round) -> NonEmpty Round -> NonEmpty Round
lastRound change rounds = case NonEmpty.reverse rounds of
    latest :| before -> NonEmpty.reverse (change latest :| before)

-- | What a pick's verdicts judge; no other review outcome judges.
judgedBy :: Outcome (s :: ReviewStep) l -> Maybe (Set VerdictKey)
judgedBy = \case
    PickFinal picks -> Just (Map.keysSet picks.verdicts)
    PickLoop picks -> Just (Map.keysSet picks.verdicts)
    ReviewClean _ -> Nothing
    ReviewRows _ -> Nothing
    JudgedDone -> Nothing
    FixSliceDone -> Nothing
    FixDone _ -> Nothing
    ReReviewClean _ -> Nothing
    ReReviewRows _ -> Nothing

-- | The areas a fix's join says its round's fixers touched; no other review outcome says.
fixedTouches :: Outcome (s :: ReviewStep) l -> Maybe (Set Area)
fixedTouches = \case
    FixDone commit -> Just commit.touches
    PickFinal _ -> Nothing
    PickLoop _ -> Nothing
    ReviewClean _ -> Nothing
    ReviewRows _ -> Nothing
    JudgedDone -> Nothing
    FixSliceDone -> Nothing
    ReReviewClean _ -> Nothing
    ReReviewRows _ -> Nothing

{- | The requirements a @pick.final@ judges not met while a Re-review is
left: the engineer's "Not met always" sends each to @pick.loop@, which a
fixer fixes and a @re_review@ checks. None for another event, once the
Re-reviews are used up (the pr-describer fixes it), or once the stuck guard
asked here, which ends the loop early. The shell refuses such a pick; the
fold takes it, so a log that recorded one still replays.
-}
unmetWithReReviewLeft :: OpenGraph -> RunState -> Event -> [RequirementId]
unmetWithReReviewLeft g state event =
    [ rid
    | reReviewsLeft g state
    , not (askedStuck state.askedHere)
    , Just (_, AnyOutcome ReviewLayer (SomeOutcome PickRows _ (PickFinal picks))) <-
        [outcomeOf event]
    , (Keyed rid _, NotMet) <- Map.toList picks.verdicts
    ]

-- | Whether the loop around the run's state has a Re-review left to spend.
reReviewsLeft :: OpenGraph -> RunState -> Bool
reReviewsLeft g state = not (all usedUp (budgetsHere g state))

-- | Why a pick does not fit the fix slices live now ('Slice.liveFixes').
data FixSlicing
    = {- | A @pick.loop@ whose problems the live fix slices, each with its
      problems, do not partition, or split too finely ('fixPartition').
      -}
      Unsliced [(SliceId, NonEmpty Problem)] (Requirement.GroupingRefusal Problem)
    | -- | A @pick.final@ while these fix slices are live: a final pick fixes nothing.
      FixSlicesLive (NonEmpty SliceId)
    deriving stock (Eq, Show)

{- | Why the shell refuses this pick, by the fix slices live now: a
@pick.loop@'s problems sit each in exactly one ('fixPartition'), and a
@pick.final@ takes none. None for another event, and none for a
@pick.loop@ once the Re-reviews are used up: the fold refuses that loop
itself, with its spend's fix. The fold takes such a pick, so a log that
recorded one, or one older than fix slices, still replays.
-}
fixSlicing :: OpenGraph -> RunState -> Event -> Maybe FixSlicing
fixSlicing g state event =
    listToMaybe
        [ refusal
        | Just (_, AnyOutcome ReviewLayer (SomeOutcome _ _ outcome)) <- [outcomeOf event]
        , Just refusal <-
            [pickSlicing (reReviewsLeft g state) (Slice.liveFixes state.slices) outcome]
        ]

{- | The slice as a change would leave it, when that gives it another
worker's role once a worker was sent to it: its job names that role
('Slice.roleOf'), so the role holds from the first send on. None for another
event. The fold takes such a change, so a log that holds one still replays.
-}
jobChanged :: RunState -> Event -> Maybe Event.Slice
jobChanged state event =
    listToMaybe
        [ slice
        | SliceChanged slice <- [event]
        , not (null (Work.attemptsOf state.slices slice.id))
        , Just old <- [Work.lookupNode Slice.kind state.slices slice.id]
        , Slice.roleOf old.job /= Slice.roleOf slice.job
        ]

pickSlicing ::
    Bool ->
    [(SliceId, NonEmpty Problem)] ->
    Outcome (s :: ReviewStep) l ->
    Maybe FixSlicing
pickSlicing loopLeft live = \case
    PickLoop picks
        | loopLeft ->
            either
                (Just . Unsliced live)
                (const Nothing)
                (fixPartition (pickedProblems picks) (map snd live))
        | otherwise -> Nothing
    PickFinal _ -> FixSlicesLive <$> NonEmpty.nonEmpty (map fst live)
    ReviewClean _ -> Nothing
    ReviewRows _ -> Nothing
    JudgedDone -> Nothing
    FixSliceDone -> Nothing
    FixDone _ -> Nothing
    ReReviewClean _ -> Nothing
    ReReviewRows _ -> Nothing

{- | The fix slices' problems partition the picked ones, and 'oneFixerUpTo'
problems or fewer take one fix slice.
-}
fixPartition ::
    Set Problem ->
    [NonEmpty Problem] ->
    Either (Requirement.GroupingRefusal Problem) ()
fixPartition picked groups
    | Set.size picked <= oneFixerUpTo = Requirement.cappedPartition 1 picked groups
    | otherwise = Requirement.partition picked groups

-- | The most picked problems one fixer takes alone: a fixer's start costs more than their split saves.
oneFixerUpTo :: Int
oneFixerUpTo = 2

-- | Every live requirement has a verdict at its version now, or which lack one.
total :: Requirements -> EventName -> Set VerdictKey -> Either Refusal ()
total requirements event judged =
    maybe
        (Right ())
        (Left . Unjudged event)
        (NonEmpty.nonEmpty (Requirement.totality requirements judged))

-- | The rows a pick leaves to fix and the requirements it judged not met.
reviewProblems :: Outcome (s :: ReviewStep) l -> Set Problem
reviewProblems = \case
    PickFinal picks -> pickedProblems picks
    PickLoop picks -> pickedProblems picks
    ReviewClean _ -> Set.empty
    ReviewRows _ -> Set.empty
    JudgedDone -> Set.empty
    FixSliceDone -> Set.empty
    FixDone _ -> Set.empty
    ReReviewClean _ -> Set.empty
    ReReviewRows _ -> Set.empty

-- | A pick's rows and the requirements it judged not met.
pickedProblems :: Picks -> Set Problem
pickedProblems picks =
    Set.map Row picks.rows
        <> Set.map Unmet (Map.keysSet (Map.filter (== NotMet) picks.verdicts))

-- | A red CI's failing checks, and the PR a ready, or a skipped one, leaves.
shipped :: Outcome (s :: ShipStep) l -> (Set Problem, Maybe Url)
shipped = \case
    AwaitCiRed _ failing -> (Set.fromList (map Failing (NonEmpty.toList failing)), Nothing)
    ReadyDone url -> (Set.empty, Just url)
    ReadySkipped url -> (Set.empty, Just url)
    DescribeDone _ -> (Set.empty, Nothing)
    VisualDone _ -> (Set.empty, Nothing)
    SimplifyPrDone _ -> (Set.empty, Nothing)
    AwaitCiGreen _ -> (Set.empty, Nothing)
    FixPrDone _ -> (Set.empty, Nothing)
    GapsDone -> (Set.empty, Nothing)

fuelOf :: RunState -> Fuel
fuelOf state = fromMaybe unrecorded state.fuel

{- | The run's goal: the newest instructed goal in force, word for word, by
its seq, if any.
-}
goalOf :: RunState -> Maybe (Natural, Verbatim)
goalOf state =
    listToMaybe
        [ (n, text)
        | (n, Instruction GoalInstruction text) <- Map.toDescList state.instructions
        ]

-- | A loop making no progress: these problems were in both of its last two rounds.
data Stuck = Stuck {loop :: Name, same :: Set Problem}
    deriving stock (Eq, Show)

{- | Once a Stuck question was asked in this round of a loop's body, at any
of its places ('askedAfter'), the edges that leave
the loop from its entry, which the run may take from where it is: a stuck
review loop ends by @pick.final@ at @fix@ without an override. None at the
entry itself, whose edges are its own, and none from an entry that awaits
something outside the run: a stuck CI loop never claims @await_ci.green@.
-}
stuckExits :: OpenGraph -> RunState -> Place -> [(EventName, Edge Node)]
stuckExits g state place = case innermost g place of
    Just loop
        | askedStuck state.askedHere
            && loop.entry /= place
            && not (awaits loop.entry) ->
            [ (event, edge)
            | (event, edge) <- outOf loop.entry g.edges
            , not (inBody loop edge.to)
            ]
    _ -> []
  where
    inBody loop = \case
        At to -> Set.member to loop.body
        Out -> False
        Exit -> False
    awaits entry = case stepNamed entry.name of
        Just (AnyStep _ (SomeStep s)) -> stepAwaits s
        Nothing -> False

-- | A Stuck question was asked in this round: the loop around it may end early.
askedStuck :: [Question] -> Bool
askedStuck = elem Ask.Stuck . map (.kind)

{- | Only the last two rounds, and only in a row, as #351 decided. It misses
rows alternating A, B, A, B on purpose: no two rounds in a row share a row, and
the loop's capped step ends it.
-}
stuck :: RunState -> [Stuck]
stuck state =
    [ Stuck loop same
    | (loop, rounds) <- Map.toList state.rounds
    , current : previous : _ <- [reverse (NonEmpty.toList rounds)]
    , let same = Set.intersection previous.found current.found
    , not (Set.null same)
    ]
