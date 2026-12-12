{- | What a run does next, decided from its state alone (#360's @state next@).
'advise' never reads who started the run or what its interface can do (law
Principal-blind); 'deliver' alone turns the advice into the line that
principal and interface need.
-}
module State.Protocol.Advice (
    Facts (..),
    nothingRead,
    known,
    requirementsPath,
    PullRequest (..),
    Readiness (..),
    PrView (..),
    PrRef (..),
    prRef,
    prViewFields,
    pullRequestOf,
    Advice (..),
    Action (..),
    Awaited (..),
    Prs (..),
    Assignment (..),
    assignmentKind,
    assignmentId,
    End (..),
    explained,
    due,
    skippable,
    advise,
    waitedOn,
    heldBy,
    researchStopped,
    unreadyDropped,
    drained,
    handedOn,
    SpawnerTool (..),
    deliver,
    AdvisedSpawn (..),
    spawnsOf,
    copiedAsWritten,
    Expected (..),
    expected,
    expectedText,
    reopenRetry,
    deliverMore,
    handsBack,
    handsBackOn,
    atWorkName,
    workerHandback,
    resumeFresh,
    deliverPrompt,
    ownAsk,
    factLines,
    taskLine,
    childBudget,
    pickInto,
    missedStepHook,
    missedShown,
) where

import Control.Applicative ((<|>))
import Control.Monad (mfilter)
import Data.Aeson (eitherDecodeStrictText, withObject, (.:))
import Data.Aeson.Types (parseEither)
import Data.Containers.ListUtils (nubOrd, nubOrdOn)
import Data.Foldable (asum, find, toList)
import Data.List (genericLength, sortOn)
import Data.List.NonEmpty (NonEmpty (..))
import Data.List.NonEmpty qualified as NonEmpty
import Data.Map.Strict (Map)
import Data.Map.Strict qualified as Map
import Data.Maybe (
    fromMaybe,
    isJust,
    isNothing,
    listToMaybe,
    mapMaybe,
    maybeToList,
 )
import Data.Set (Set)
import Data.Set qualified as Set
import Data.Text (Text)
import Data.Text qualified as Text
import Data.Time (UTCTime)
import Numeric.Natural (Natural)
import State.Category.Effect (KnownOps)
import State.Category.Effect qualified as Op
import State.Category.Flow (
    FanEvent (Leaves),
    Name,
    enoughOutcome,
    fanEvent,
    nameText,
    namedState,
    qualify,
    qualifyEvent,
 )
import State.Category.Fuel (
    Area,
    Fuel,
    SkipWhen (..),
    atFuel,
    fuelLabel,
    fuelName,
 )
import State.Category.Fuel qualified as Category
import State.Category.Graph (
    Arrow (..),
    Cap (..),
    Edge (..),
    GroupAt (..),
    GroupOf (..),
    Metered (..),
    Node (..),
    OpenGraph (..),
    Place (..),
    innermost,
    placeName,
    shownOrder,
 )
import State.Category.Meter (
    AtCap (Extend),
    Owed (..),
    Recorded (RecordedOutcome),
    owedBy,
    someMeterName,
 )
import State.Category.Meter qualified as Meter
import State.Category.Step (
    EventName (..),
    OutcomeName (..),
    Sing,
    SomeStep (..),
    StateName,
    StepSet (..),
    confirmText,
    eventText,
    opsOf,
    outcomeNames,
    spawnedOutcome,
    stateNameText,
 )
import State.Category.Ty (TyOf (..), TyVal)
import State.Flow.Block (deriskName, gatherName)
import State.FlowName (LedFlow (..))
import State.Protocol.Handback (
    Need (Asks),
    Token (NeedsDecision),
    TokenWord (AwaitWord, NeedsDecisionWord, ReadyWord),
    awaitedStep,
    stopLine,
    tokenLine,
    tokenWordText,
    touchesText,
 )
import State.Protocol.Record (
    Option (..),
    Slot (..),
    Starts (..),
    capRecords,
    causeOwnerCommand,
    causeSettledCommand,
    commandOption,
    concernDropFlag,
    concernRaiseCommand,
    extendOption,
    failedCommand,
    failedHandback,
    fillWith,
    fixSliceAddUsage,
    goes,
    goneCommand,
    recordCommand,
    recordOption,
    shardAddUsage,
    shardDeferUsage,
    shardDropUsage,
    sliceAddUsage,
    slotName,
    spawnChildOption,
    stopOption,
 )
import State.Protocol.Relay (childLeadRoom)
import State.Protocol.Relay qualified as Relay
import State.Requirement qualified as Requirement
import State.Requirement.Id (requirementIdText)
import State.Review.BodyKind (Reader (PlanLead), readBy)
import State.Review.Cause qualified as Cause
import State.Review.Finding (concernIdText, findingIdText)
import State.Review.Handback (concernItems, renderFinding)
import State.Review.Log (ReviewLog)
import State.Review.Log qualified as Log
import State.Review.Packet (fencedCauses, framedSources)
import State.Review.Seed (
    Tier (Code),
    Triviality (Trivial),
    takesNoGroup,
 )
import State.Review.Slot (placedSlot, slotText)
import State.Review.Slot qualified as Slot
import State.Role (
    RoleDef (..),
    SkipHere (..),
    fuelTakes,
    isPick,
    skipHere,
 )
import State.Role qualified as Role
import State.Run.Ask (
    Above (..),
    Delivery (..),
    Kind,
    OneLine,
    QId,
    Question (..),
    Route,
    kindName,
    oneLineText,
    otherNote,
    qidText,
    questionLine,
    replyText,
    replyWords,
 )
import State.Run.Ask qualified as Ask
import State.Run.Codec (
    handoverReasonText,
    reasonText,
    stopText,
    stopToken,
    taskIdText,
    taskStateArgs,
    taskStateName,
    urlText,
    waitingText,
 )
import State.Run.Event (
    AgentGone (..),
    AgentRole (..),
    Asker (Itself, Subagent),
    Asking (..),
    Branch (..),
    Child (..),
    ChildTask (..),
    DraftPr (..),
    Event (Asked, Forwarded),
    ReviewTarget (..),
    RunFlow (..),
    RunId,
    RunLabel,
    Said (..),
    Shape (..),
    Slice (..),
    SliceId,
    Start (..),
    Stop (..),
    Task (..),
    TaskId,
    TaskState (..),
    Url (..),
    Waiting (..),
    roleText,
    runFlowName,
    runIdText,
 )
import State.Run.Event qualified as Event
import State.Run.Fold (
    Answer (..),
    Budget (..),
    Pending (..),
    RunState (..),
    ScopedFan (..),
    Stuck (..),
    Triaging (..),
    Waits (..),
    Worker (..),
    WorkerNode (..),
    askedAt,
    askingChildren,
    awaitedBy,
    awaitedOpen,
    budgets,
    childFlowAt,
    correction,
    currentFan,
    fanAt,
    fanIn,
    fuelOf,
    given,
    ledger,
    onRound,
    planSettled,
    recordedPr,
    researchRespawnCap,
    researchSpentText,
    rungOf,
    shape,
    stuck,
    stuckExits,
    triaging,
    upward,
    usedUp,
 )
import State.Run.Id (seamsShard, shardIdText, sliceIdText)
import State.Run.Strictness (
    Spawning (..),
    Strictness (..),
    spawning,
    strictness,
 )
import State.Run.Work (ChildRun (..), Work (..))
import State.Run.Work qualified as Work
import State.Run.Work.Reviewer (ReviewerWork)
import State.Run.Work.Reviewer qualified as Reviewer
import State.Run.Work.Slice (
    Count (..),
    Sending (..),
    SliceWork,
    Spent (..),
    Standing (..),
    sliceText,
 )
import State.Run.Work.Slice qualified as Slice
import State.Run.Work.Task (TaskWork)
import State.Run.Work.Task qualified as Task
import State.Show (firstLine, sqlLoad, sqlText, tshow)
import State.Step.Artifact (
    Label (..),
    Picks (..),
    Sha,
    VerdictKey (..),
    judgementText,
    named,
    nonBlankText,
    parseSha,
    shaText,
 )
import State.Step.Build (Outcome (..), Sing (Draft, SliceS))
import State.Step.Catalog (AnyOutcome (..), AnyStep (..), shownEdges, stepNamed)
import State.Step.Catalog qualified as Catalog
import State.Step.Fan (fanNamed, reviewAgents)
import State.Step.Fan qualified as Fan
import State.Step.Fuel (Sing (Fuel))
import State.Step.Plan (
    Outcome (..),
    Sing (Adopt, Confirm, PlanS, Present),
    correctionText,
 )
import State.Step.Review (Sing (ReReview))
import State.Step.ReviewRun (
    Sing (ReviewGroup, ReviewPlanS, TriageS),
 )
import State.Step.Ship (Outcome (..), Sing (Ready))
import State.Table (
    Row (notifies, runner, task),
    Runner (..),
    Steps,
    families,
    row,
 )
import System.FilePath ((</>))

{- | What GitHub, git and the children's logs say, read by the shell before
it advises. @ended@ is the running children whose own log shows their run
over; @lastLogged@ the others, each with its log's newest line's time;
@launcher@ the command @AGENT_RELAY@ names, which starts a successor session
after a context handover ("State.Protocol.Relay").
-}
data Facts = Facts
    { changedLines :: Maybe Natural
    , pr :: Maybe PullRequest
    , ended :: [RunId]
    , lastLogged :: [(RunId, UTCTime)]
    , launcher :: Maybe Text
    }
    deriving stock (Eq, Show)

-- | The facts of a command that reads none: no PR, no changed lines, no child's log, no launcher.
nothingRead :: Facts
nothingRead = Facts Nothing Nothing [] [] Nothing

{- | A slot's value where the run already knows it, so the advice prints it
filled and the agent copies the line as written. Every other slot is the
agent's to fill. A 10x child's base and branch are its parent task's
'State.Step.Artifact.Base', a name and no git branch: they stay the agent's
until the draft names them.
-}
known :: Facts -> RunState -> Slot -> Maybe Text
known facts state = \case
    NotesSlot -> Just (Text.pack state.start.notes)
    RequirementsSlot -> Just (Text.pack (requirementsPath state.start.notes))
    RunSlot -> Just (runIdText state.run)
    FuelSlot -> fuelName <$> state.fuel
    PrSlot -> urlText <$> prUrl facts state
    BaseSlot -> (\(Branch base) -> base) . (.base) <$> draft
    BranchSlot -> (\(Branch branch) -> branch) . (.branch) <$> draft
    WhySlot -> Nothing
    AnswerSlot -> Nothing
    CostSlot -> Nothing
    BriefSlot -> Nothing
    TextSlot -> Nothing
    QuestionSlot -> Nothing
    TitleSlot -> Nothing
    -- Which slice or reviewer a line names is the line's: its call site fills it.
    IdSlot -> Nothing
    ShaSlot -> Nothing
    SeqSlot -> Nothing
    OwnerSlot -> Nothing
    RepoSlot -> Nothing
    SlugSlot -> Nothing
    PathSlot -> Nothing
    TierSlot -> Nothing
    DecisionSlot -> Nothing
    CheckSlot -> Nothing
    -- A ticket's url is recorded once, by the step that writes it.
    UrlSlot -> Nothing
    VerdictSlot -> Nothing
    StateSlot -> Nothing
    DropReasonSlot -> Nothing
    LaneSlot -> Nothing
  where
    draft = (.draft) <$> facts.pr <|> state.drafted

{- | Where in a run's notes dir its requirements file lies: the review_plan
step's task has the lead write @state requirements@ there, and a requirement
group's reviewer reads it.
-}
requirementsPath :: FilePath -> FilePath
requirementsPath notes = notes </> "requirements.md"

-- | The advice with each slot the run knows filled ('known').
filledIn :: (Text -> Text) -> Advice -> Advice
filledIn fill advice =
    advice
        { action = filledAction advice.action
        , more = map filledAction advice.more
        , at = fmap fill advice.at
        , missed = fmap fill advice.missed
        , leads = map filledOption advice.leads
        , facts = map fill advice.facts
        , prompt = fill advice.prompt
        }
  where
    filledOption option = option {command = fill option.command, means = fill option.means}
    -- Only a 'Run' prints lines a step's prose or usage wrote; every other action's are the kernel's own.
    filledAction = \case
        Run options -> Run (fmap filledOption options)
        same@(Spawn _ _) -> same
        same@(Ask _ _) -> same
        same@(Triage _ _) -> same
        same@(AwaitAnswer _) -> same
        same@(OnHold _ _) -> same
        same@(AwaitOn _) -> same
        same@(Resume _ _) -> same
        same@(TriageStop {}) -> same
        same@(TriageHandback _ _) -> same
        same@(AwaitWorker _) -> same
        same@(AwaitChildren _) -> same
        same@(AwaitMerge _) -> same
        same@(Stopped _) -> same
        same@(Done _) -> same

data PullRequest = PullRequest
    { draft :: DraftPr
    , baseOid :: Sha
    -- ^ The commit the PR's base branch points at: it outlives a deleted branch.
    , readiness :: Readiness
    }
    deriving stock (Eq, Show)

-- | Where the PR stands on GitHub: open as a draft or ready for review, or over.
data Readiness = IsDraft | IsReady | IsMerged | IsClosed
    deriving stock (Eq, Show)

{- | What @gh pr view --json@ 'prViewFields' did: timed out after so many
seconds, failed with its stderr, or printed its JSON.
-}
data PrView = PrViewTimedOut Int | PrViewFailed Text | PrViewPrinted Text
    deriving stock (Eq, Show)

{- | The PR @gh pr view@ reads: the current branch's, or the one a URL
names, which needs no branch checked out.
-}
data PrRef = BranchPr | PrAt Url
    deriving stock (Eq, Show)

{- | The PR a run's sync reads. A review of a PR reads that PR, whatever
its shape: a child review runs on a detached HEAD in its own worktree,
where no branch names it. Any other run reads what its shape names: its
branch's PR, or its round's.
-}
prRef :: RunFlow -> Shape -> PrRef
prRef flow runShape = case flow of
    Reviews (ReviewsPr url) -> PrAt url
    Reviews (ReviewsFrom _) -> byShape
    Leads _ -> byShape
  where
    byShape = case runShape of
        OwnPr -> BranchPr
        RoundOn url -> PrAt url

-- | The fields 'pullRequestOf' reads, as @gh pr view --json@ takes them.
prViewFields :: Text
prViewFields = "url,baseRefName,baseRefOid,headRefName,isDraft,state"

-- | The branch's PR, 'Nothing' when it has none, or why GitHub was not read.
pullRequestOf :: PrView -> Either Text (Maybe PullRequest)
pullRequestOf = \case
    PrViewTimedOut seconds -> Left ("gh pr view timed out after " <> tshow seconds <> "s")
    PrViewFailed err
        | "no pull requests found" `Text.isInfixOf` err -> Right Nothing
        -- A repo with no remote, as the 10x's run directory, has no PR.
        | "no git remotes found" `Text.isInfixOf` err -> Right Nothing
        | otherwise -> Left ("gh pr view: " <> firstLine (Text.unpack err))
    PrViewPrinted out -> either (Left . ("gh pr view printed no PR: " <>) . Text.pack) (Right . Just) $ do
        value <- eitherDecodeStrictText out
        flip parseEither value $ withObject "PR" $ \o -> do
            draft <-
                DraftPr . Url
                    <$> o .: "url"
                    <*> (Branch <$> o .: "baseRefName")
                    <*> (Branch <$> o .: "headRefName")
            baseOid <- o .: "baseRefOid" >>= named "commit sha" parseSha
            isDraft <- o .: "isDraft"
            prState <- o .: "state"
            PullRequest draft baseOid <$> case (prState :: Text, isDraft) of
                ("OPEN", True) -> pure IsDraft
                ("OPEN", False) -> pure IsReady
                ("MERGED", _) -> pure IsMerged
                ("CLOSED", _) -> pure IsClosed
                _ -> fail ("unknown PR state " <> Text.unpack prState)

{- | The action; at a fan-out, each other task's action the run takes at
once beside it; where the run is and what that means; where the step's
outcomes lead, for an action that takes none of them itself (a spawn, a
question, CI); the facts the reader weighs it by; the step's prompt text;
and whether the step notifies the user ('deliverPrompt' decides who does).
-}
data Advice = Advice
    { action :: Action
    , more :: [Action]
    , at :: NonEmpty Text
    -- ^ Where the run is, then one line per fact of how to work there.
    , missed :: Maybe Text
    {- ^ How to record by hand what a hook missed at this step, if a hook
    records its work: 'explained' prints it after 'at', but in a strict run.
    -}
    , leads :: [Option]
    , facts :: [Text]
    , prompt :: Text
    , notify :: Bool
    , gathered :: [Text]
    {- ^ At @review_plan@, the PR's text and the repo's rule files the review
    gathered, fenced as untrusted data ('planSources'). Only @state next@
    prints them, after the prompt; no slot in them is filled.
    -}
    }
    deriving stock (Eq, Show)

data Action
    = -- | The role to spawn, and the 10x's task or the engineer's slice it takes.
      Spawn AgentRole (Maybe Assignment)
    | -- | A question of the run's own, for @state ask --kind@.
      Ask Kind Text
    | -- | A pending question this run rules on or forwards, or only forwards.
      Triage Question Triaging
    | -- | A forwarded question, until its answer comes down.
      AwaitAnswer Question
    | -- | The run's own question, parked above it, and why: the run waits until its answer.
      OnHold Question OneLine
    | -- | CI on this run's PRs, or what children handed up to wait on.
      AwaitOn Awaited
    | -- | A child to resume, and what with: the answer to its question, or its CI.
      Resume RunId Text
    | -- | A stopped child's stop, for @state ask --from@ before any retry; its task while a retry is left, for @state retry@.
      TriageStop RunId (Maybe TaskId) Stop
    | -- | A worker's hand-back line 1, for @state ask --from@ before the run goes on.
      TriageHandback AgentRole OneLine
    | -- | A worker still at work, before the run hands back: its hand-back wakes the run.
      AwaitWorker Worker
    | -- | Tasks with an agent at work, none of them waiting on this run.
      AwaitChildren (NonEmpty TaskId)
    | {- | Tasks neither merged nor parked, each with its PR if one was
      recorded: the merge loop's, on approval wakes.
      -}
      AwaitMerge (NonEmpty (TaskId, Maybe Url))
    | -- | One option to take, or several to choose from.
      Run (NonEmpty Option)
    | Stopped Stop
    | -- | What the run names at its end.
      Done End
    deriving stock (Eq, Show)

-- | What an 'AwaitOn' waits on, with its refs.
data Awaited
    = CiOn Prs
    | -- | The merges children handed up, in their words.
      MergeOf Text
    deriving stock (Eq, Show)

-- | The PRs a CI wait is on: their urls, or none known yet (no PR recorded).
data Prs = PrsKnown (NonEmpty Url) | PrUnknown
    deriving stock (Eq, Show)

-- | What an 'Awaited' waits on, as a hand-back's @AWAIT@ names it.
awaitedOn :: Awaited -> Waiting
awaitedOn = \case
    CiOn _ -> Ci
    MergeOf _ -> Merge

-- | An 'Awaited''s refs, as the @AWAIT@ line prints them.
awaitedRefs :: Awaited -> Text
awaitedRefs = \case
    CiOn (PrsKnown urls) -> Text.unwords (map urlText (toList urls))
    CiOn PrUnknown -> "the PR"
    MergeOf refs -> refs

{- | The command that waits on one PR's CI and always ends, its last line
@ci: <outcome> <url>@ (@programs/agents/pr-ci-wait@).
-}
ciWaitCommand :: Text
ciWaitCommand = "pr-ci-wait"

-- | What a spawned worker takes: a task of the 10x's breakdown, or a slice of the engineer's plan.
data Assignment = ForTask TaskId | ForSlice SliceId | ForReviewer Slot.Slot
    deriving stock (Eq, Show)

-- | What a run names at its end, by its flow: 'endRefs' renders it.
data End
    = {- | An architect's notes file, its ticket's url if it wrote one, then
      the PR each child engineer finished with.
      -}
      ArchitectEnd FilePath (Maybe Url) [Url]
    | -- | The url of what the run's flow ends in, when the run keeps one.
      OutputEnd (Maybe Url)
    | {- | A review run's judgement, its one hand-back: a verdict per
      requirement id, then the findings it keeps. None before @triage@.
      -}
      ReviewEnd (Maybe Picks)
    deriving stock (Eq, Show)

{- | The one outcome the shell records before advising, when the facts or the
Fuel already decide it: the draft PR or its readiness seen on GitHub, a
skip the Fuel makes, the present and confirm of a plan settled without
the user, or an architect's adopt of its confirmed design, at the step's
scope. The shell records it and asks
again, until 'Nothing'.
-}
due :: Facts -> RunState -> Maybe Event
due facts state = case (state.stopped, state.at) of
    (Nothing, At place) ->
        Event.Took place.scope
            <$> listToMaybe
                ( kept place.name
                    <> decided place.name
                    <> adopted place.name
                    <> fromGitHub place.name
                    <> skipped place
                )
    (Nothing, Out) -> Nothing
    (Nothing, Exit) -> Nothing
    (Just _, _) -> Nothing
  where
    -- An architect's confirmed design goes back to its talk at once: no ask may meet it confirmed.
    adopted name = [Catalog.outcome AdoptDone | name == stepName Adopt]
    fromGitHub name = case facts.pr of
        Just pr
            | name == stepName Draft
            , open pr.readiness ->
                [Catalog.outcome (DraftDone pr.draft)]
            | name == stepName Ready
            , IsReady <- pr.readiness ->
                [Catalog.outcome (ReadyDone pr.draft.url)]
        _ -> []
    -- A round on an existing PR leaves it as it is, at every Fuel: the run's shape skips ready,
    -- before GitHub's ready PR, which a round's PR in review is, would record it done.
    kept name =
        [ Catalog.outcome (ReadySkipped url)
        | name == stepName Ready
        , onRound (shape state)
        , Just url <- [prUrl facts state]
        ]
    -- A plan its parent decided: the run refines it, but neither presents nor confirms it with the user.
    decided name
        | planSettled state =
            [Catalog.outcome PresentDone | name == stepName Present]
                <> [Catalog.outcome ConfirmConfirmed | name == stepName Confirm]
        | otherwise = []
    -- Before the run drafts, a merged or closed PR is an old one on a reused branch name: no PR.
    open = \case
        IsDraft -> True
        IsReady -> True
        IsMerged -> False
        IsClosed -> False
    -- The Fuel decides a skip, or the facts at a level that skips by changed lines; a trivial task's is the agent's.
    skipped place = case skipHere place.name of
        Just skip -> case atFuel (fuelOf state) skip.when of
            Never -> [skip.runs]
            Skippable -> []
            AtOrBelow most ->
                [ if changed <= most then skip.skips else skip.runs
                | Just changed <- [facts.changedLines]
                ]
        Nothing -> []

{- | What decides the skip the run's Fuel leaves to the agent here: a
trivial task's, with the record that takes it, or the changed lines 'due'
could not read.
-}
skippable :: RunState -> [Text]
skippable state = case (state.stopped, state.at) of
    (Nothing, At place) | Just skip <- skipHere place.name -> case atFuel level skip.when of
        Skippable ->
            [ fuelLabel level
                <> ": skip it when the task is trivial: "
                <> recordCommand (qualifyEvent place.scope (Catalog.outcomeEvent skip.skips))
            ]
        AtOrBelow most ->
            [ fuelLabel level
                <> ": skip it at or below "
                <> tshow most
                <> " changed lines, else run it"
            ]
        Never -> []
    _ -> []
  where
    level = fuelOf state

{- | The pending questions the run waits on, oldest first: all but those it
parked for a worker or a child.
-}
waitedOn :: RunState -> [Pending]
waitedOn state = filter waits state.pending
  where
    waits pending = case (pending.waits, pending.asking.from) of
        (ForTriage, _) -> True
        (ForAnswer, _) -> True
        (ForLater _, Itself) -> True
        (ForLater _, Subagent _) -> False
        (ForLater _, Event.ChildRun _) -> False

-- | The next action, from the run's state alone.
advise :: Steps -> OpenGraph -> Facts -> RunState -> Advice
advise steps g facts state =
    filledIn (fillWith (known facts state)) $
        Advice
            action
            more
            at
            missed
            leads
            (factLines g facts state)
            prompt
            notify
            (planSources state)
  where
    (at, missed) = atLine steps g state action more
    plain next = (next, "")
    askedKinds = map (.kind) state.askedHere
    more = case (state.stopped, fanHere, state.at) of
        (Nothing, Just here, _) -> alsoAtFan here facts.ended state action
        (Nothing, Nothing, At place)
            | Fan.awaitsSlices place.name ->
                filter
                    (/= action)
                    (slicesAtOnce (fuelOf state) askedKinds state.endedUnreported state.slices)
            | place.name == reviewersAwait ->
                filter (/= action) (reviewersAtOnce (fuelOf state) state.reviewers)
        (Nothing, Nothing, _) -> []
        (Just _, _, _) -> []
    -- Where the step's outcomes lead, for an action at a step that takes none of them itself.
    leads = case (state.stopped, waitedOn state, state.at, action) of
        (Nothing, [], At place, Spawn _ Nothing) -> stepLeads place
        -- A slice's worker to send: its own records are the hook's, only a stuck loop's exit leads beside it.
        (Nothing, [], At place, Spawn _ (Just _)) -> stuckLeads place
        (Nothing, [], At place, Ask Ask.Confirm _) -> stepLeads place
        (Nothing, [], At place, AwaitOn _) -> stepLeads place
        -- An inline step's own records are its action: only a stuck loop's exit leads beside them.
        (Nothing, [], At place, Run _) -> stuckLeads place
        _ -> []
    stepLeads place = case stepNamed place.name of
        Just (AnyStep _ (SomeStep s)) ->
            ( case (row steps s).runner of
                -- A hook records these from the worker's spawn and hand-back: no command of the agent's.
                Agent _ _ ->
                    [ commandOption (outcomeWords event.outcome) (goes g edge)
                    | (event, edge) <- shownEdges g place
                    , along edge
                    ]
                Inline ->
                    [recordOption g event edge | (event, edge) <- shownEdges g place, along edge]
            )
                <> stuckLeads place
        Nothing -> []
    -- The run records a stuck loop's exit itself: no worker's hand-back takes it.
    -- Each live fix slice is dropped first: a stuck round's Stuck answer counts for it, and the exit fixes nothing.
    stuckLeads place =
        [ droppingLiveFixes (recordOption g event edge)
        | (event, edge) <- stuckExits g state place
        , along edge
        ]
    droppingLiveFixes option =
        Option
            ( Text.intercalate
                " && "
                (map (Slice.dropCommand . fst) (Slice.liveFixes state.slices) <> [option.command])
            )
            option.means
            option.starts
    along edge = case edge.arrow of
        Along _ -> True
        Stay -> False
    notify = case (state.at, Text.null prompt) of
        (At place, False)
            | Just (AnyStep _ (SomeStep s)) <- stepNamed place.name ->
                (row steps s).notifies
        _ -> False
    (action, prompt) = case (state.stopped, waitedOn state) of
        (Just stop, _) -> plain (Stopped stop)
        -- At a fan-out, a question waits beside the children's work: 'atFan' orders it.
        (Nothing, _ : _) | Just fan <- fanHere -> plain (atFan fan facts.ended state)
        (Nothing, oldest : _) -> plain $ case oldest.waits of
            ForTriage -> Triage oldest.asking.question (triaging state oldest.asking)
            ForAnswer -> AwaitAnswer oldest.asking.question
            ForLater why -> OnHold oldest.asking.question why
        (Nothing, []) -> case state.untriaged of
            (role, line) : _ -> plain (TriageHandback role line)
            [] -> going
    output = endOf facts state
    fanHere = case state.at of
        At place -> ScopedFan place.scope <$> fanNamed place.name
        Out -> Nothing
        Exit -> Nothing
    going = case (state.at, stuck state) of
        (Out, _) -> plain (Done output)
        (Exit, _) -> plain (Done output)
        (At _, found : _) | Ask.Stuck `notElem` askedKinds -> plain (Ask Ask.Stuck (stuckText found))
        (At place, _)
            | isPick place.name
            , Map.member (place, enoughAt place) g.edges ->
                (atChoice place, choicePrompt place)
        (At place, _)
            | isPick place.name ->
                ( Run
                    (someOptions [recordOption g event edge | (event, edge) <- shownEdges g place])
                , routePrompt
                )
        (At _, _) | Just fan <- fanHere -> plain (atFan fan facts.ended state)
        (At place, _)
            | place.name == stepName SliceS ->
                (atSlicing g place state.slices, promptOf (row steps SliceS))
        (At place, _)
            | Fan.awaitsSlices place.name ->
                ( atSlices
                    (addUsageAt place.name)
                    (fuelOf state)
                    askedKinds
                    state.endedUnreported
                    (sliceWorkersRunning state)
                    state.slices
                , -- The forked work's row: implement_slice's, or fix_slice's.
                  foldMap
                    (\(_, AnyStep _ (SomeStep s)) -> promptOf (row steps s))
                    (awaitedStep g state)
                )
        (At place, _)
            | place.name == reviewersAwait ->
                ( atReviewers (fuelOf state) state.reviewers
                , promptOf (row steps ReviewGroup)
                )
        (At place, _) | Just (Awaiting _) <- Map.lookup place g.groupStates -> plain (atAwait place)
        (At place, _)
            | place.name == stepName Fuel ->
                (atStep place Fuel, promptOf (row steps Fuel) <> fuelGiven)
        (At place, _)
            | Just _ <- skipHere place.name ->
                plain
                    ( Run
                        ( someOptions
                            [ recordOption g event edge
                            | (event, edge) <- shownEdges g place
                            , fuelTakes (fuelOf state) place.name event
                            ]
                        )
                    )
        -- A step that asks Confirm asks it even at the cap: its own answer is the user's go-on.
        (At place, _)
            | Just budget <- usedUpAt place
            , Extend <- budget.cap.atCap
            , not (confirmsAt place) ->
                plain (extendOrGo place budget)
        (At place, _) -> case stepNamed place.name of
            Just (AnyStep _ (SomeStep s)) -> (atStep place s, promptOf (row steps s))
            Nothing -> plain . Run $ case childFlowAt g place of
                Just flow -> spawnChildOption (runFlowName state.start.flow) flow :| []
                Nothing ->
                    one
                        ("state record the " <> stateNameText (placeName place) <> " state's outcome")
                        "goes on"
    confirmsAt place = case stepNamed place.name of
        Just (AnyStep _ (SomeStep s)) -> any confirms (opsOf s)
        Nothing -> False
    confirms = \case
        Op.Confirms _ -> True
        Op.Picks -> False
        Op.Discusses -> False
        Op.Awaits _ -> False
    usedUpAt place = mfilter usedUp (listToMaybe [budget | (_, budget) <- budgetsAt place])
    budgetsAt place =
        [ (metered.step, budget)
        | (metered, budget) <- shownBudgets g state
        , metered.place == place
        ]
    {- At a choice's pick: the user says whether to go on at a used-up
    budget, once; then each action its budget leaves, extend, and enough.
    A used-up budget that stops the run offers the stop too.
    -}
    atChoice place = case [budget | (_, budget) <- spentOn, budget.cap.atCap == Extend] of
        used : _ | Ask.Stuck `notElem` askedKinds -> goOn used
        used ->
            Run
                ( someOptions
                    ( [ pickOption event edge
                      | (event, edge) <- shownEdges g place
                      , isNothing (usedUpOn edge)
                      ]
                        <> [extendOption | not (null used)]
                        <> [stopOption slotName | any ((== Meter.Stop) . (.cap.atCap) . snd) spentOn]
                    )
                )
      where
        spentOn =
            [ (event, budget)
            | (event, edge) <- shownEdges g place
            , Just budget <- [usedUpOn edge]
            ]
    -- An action that forks an agent's child says so, and how it runs, as a spawn's option does.
    pickOption event edge = case edge.to of
        At next
            | Just (Forking _) <- Map.lookup next g.groupStates
            , Just (AnyStep _ (SomeStep s)) <- stepNamed next.name
            , Agent (AgentRole role) _ <- (row steps s).runner ->
                (recordOption g event edge)
                    { means = goes g edge <> ", which spawns " <> withArticle role
                    , starts = SpawnsAgent
                    }
        _ -> recordOption g event edge
    usedUpOn edge = case edge.to of
        At next -> usedUpAt next
        Out -> Nothing
        Exit -> Nothing
    enoughAt place = EventName (placeName place) enoughOutcome
    {- At a group's await, children are open: the run goes on by itself
    once the last hands back, so it only waits.
    -}
    atAwait place =
        Run
            ( commandOption
                "end your turn"
                ( "until the "
                    <> tshow (awaitedOpen g state place)
                    <> " open hand back: each hand-back is recorded, and the last moves the run on"
                )
                :| []
            )
    -- Fuel is an input: the level a caller gave is recorded as given; the user is asked only when none is.
    fuelGiven = case state.fuel of
        Just level ->
            "\nThe Fuel given: "
                <> fuelName level
                <> ". Record it, unless the request names another."
        Nothing ->
            "\nNo Fuel given yet: take your brief's or the request's Fuel line; with none, ask the user once: "
                <> Text.intercalate ", " (map fuelName [minBound .. maxBound])
                <> "."
    -- A pick asks the user its branch at most once, and only when the request leaves it open.
    routePrompt
        | Ask.Pick `elem` askedKinds =
            "The user was asked the branch once: record the branch the answer names."
        | otherwise =
            "Guess the branch from the request and say which you picked. Ask the user only when the request is ambiguous, once: state ask --kind Pick <question>, with your guess as the recommended option. Then record the branch."
    -- One line per action, so one action's task never reads as another's.
    choicePrompt place =
        Text.intercalate
            "\n"
            [ promptOf (row steps s)
            | (_, Edge {to = At next}) <- shownEdges g place
            , Just (AnyStep _ (SomeStep s)) <- [stepNamed next.name]
            ]
    confirmAsked = Ask.Confirm `elem` askedKinds
    -- At a used-up budget the user says whether to go on, once; then extend, or leave the loop.
    extendOrGo place budget
        | Ask.Stuck `notElem` askedKinds = goOn budget
        | otherwise = Run (someOptions (capRecords g place budget.cap.atCap))
    goOn budget = Ask Ask.Stuck (spentText budget <> ": go on?")
    {- At a used-up budget the step's question still comes first; it records
    only what the budget leaves, and an agent is not spawned to spend past it.
    A step raises at most one entry operation; were there two, the first wins.
    -}
    atStep :: (StepSet k, KnownOps (Raises s)) => Place -> Sing (s :: k) -> Action
    atStep place s = fromMaybe works (listToMaybe (mapMaybe onEntry (opsOf s)))
      where
        works = case ((row steps s).runner, usedUpAt place) of
            (Agent role _, Nothing) -> Spawn role Nothing
            (Agent _ _, Just _) -> Run records
            (Inline, _) -> Run records
        onEntry = \case
            -- A pick is answered at its choice ('atChoice').
            Op.Picks -> Nothing
            Op.Confirms what
                | confirmAsked -> Just (Run records)
                | otherwise -> Just (Ask Ask.Confirm (confirmText s what))
            -- A used-up budget asks no more: only its records are left.
            Op.Discusses -> Just $ case usedUpAt place of
                Nothing -> Run (discussAsk NonEmpty.<| records)
                Just _ -> Run records
            Op.Awaits Ci ->
                Just (AwaitOn (CiOn (maybe PrUnknown (PrsKnown . pure) (prUrl facts state))))
            Op.Awaits Merge -> Just (atMerge records (currentFan state))
        records =
            maybe
                (recordOutcomes g place s)
                (someOptions . capRecords g place . (.cap.atCap))
                (usedUpAt place)
    -- A discussion's question is about the design or its scope: a fact is the researchers' to find.
    discussAsk =
        commandOption
            ( "state ask --kind <"
                <> Text.intercalate "|" (map kindName [Ask.Design, Ask.Scope])
                <> "> <question>"
            )
            "one question to the user, explained first and answered before the next"

{- | Options the graph guarantees: a state always has an edge out, and a
used-up budget always a way on ('State.Category.Graph.RefuseWithoutWayOut').
-}
someOptions :: [Option] -> NonEmpty Option
someOptions =
    fromMaybe (error "no option out of a state: the graph draws none such")
        . NonEmpty.nonEmpty

-- | A single option.
one :: Text -> Text -> NonEmpty Option
one command means = commandOption command means :| []

-- | The one option that pipes in a hand-back the lead holds.
piped :: Text -> Text -> NonEmpty Option
piped command means = Option command means PipesHandback :| []

-- | The budgets that hold the run, in the order they are shown.
shownBudgets :: OpenGraph -> RunState -> [(Metered, Budget)]
shownBudgets g state =
    sortOn
        (\(metered, budget) -> shownOrder metered budget.cap)
        (Map.toList (budgets g state))

{- | What a child's spawn or hand-back tells under its line in place of the
advice, which parallel spawns would each repeat:

> researchers: 3 of 5 left
> next: spawn more, the hook records gather.research before each; or end your turn until they hand back

A hand-back tells the children of its group's role still open in the
run's 'State.Run.Fold.ledger' instead: a spawn's own child is not in it
before its bind. None for an event that opens or closes no child.
-}
childBudget :: OpenGraph -> RunState -> Event -> Maybe [Text]
childBudget g state event =
    listToMaybe
        [ childLines
            owed
            budget
            (eventText <$> pickInto g state.at metered.place)
            (genericLength (filter (awaitedBy group.runner) (ledger g state)))
        | Event.Took _ (AnyOutcome _ some) <- [event]
        , (metered, budget) <- shownBudgets g state
        , Just owed <- [owedBy budget.cap.meter (RecordedOutcome some)]
        , Just (Forking group) <- [Map.lookup metered.place g.groupStates]
        ]

{- | The event that leads from this node into the forking step, when exactly
one does: the pick the spawn hook records before a spawn there. With two,
which one the lead meant is a guess, so the hook records none.
-}
pickInto :: OpenGraph -> Node -> Place -> Maybe EventName
pickInto g at forking =
    case [ into
         | ((from, into), edge) <- Map.toList g.edges
         , At from == at
         , edge.to == At forking
         ] of
        [into] -> Just into
        _ -> Nothing

-- | The lines under a child's line; @pick@ is the event the hook records before each further spawn, if any.
childLines :: Owed -> Budget -> Maybe Text -> Natural -> [Text]
childLines owed budget pick open =
    [ Text.toLower (someMeterName budget.cap.meter)
        <> ": "
        <> Text.intercalate ", " (running <> foldMap left budget.allows)
    , "next: " <> next
    ]
  where
    running = case owed of
        Opens -> []
        Closes -> [howMany open <> " running"]
    left allows =
        [ howMany (allows - min allows budget.spent) <> " of " <> tshow allows <> " left"
        ]
    howMany n = if n == 0 then "none" else tshow n
    next = case owed of
        Opens | usedUp budget -> "end your turn until they hand back"
        Opens ->
            maybe
                "spawn more,"
                (\event -> "spawn more, the hook records " <> event <> " before each;")
                pick
                <> " or end your turn until they hand back"
        Closes | open == 0 -> "state next"
        Closes | open == 1 -> "end your turn until it hands back"
        Closes -> "end your turn until they hand back"

{- | Whether a budget's meter shows at the run's node: at its capped state,
or where the run is in the loop that state is innermost in, so its options
spend it or ask about it. A meter of an outer loop shows from that loop's
own states only, as the inner loop's options never spend it.
-}
meterHere :: OpenGraph -> Node -> Place -> Bool
meterHere g node capped = case node of
    At place ->
        place == capped
            || maybe False (\loop -> innermost g place == Just loop) (innermost g capped)
    Out -> False
    Exit -> False

-- | @Re-reviews: 1 of 3 used, 2 left@: what a budget spent of what the run's Fuel allows.
spentText :: Budget -> Text
spentText budget =
    someMeterName budget.cap.meter
        <> ": "
        <> tshow budget.spent
        <> left budget.allows
  where
    left = \case
        Just allows | budget.spent >= allows -> " of " <> tshow allows <> " used, none left"
        Just allows ->
            " of " <> tshow allows <> " used, " <> tshow (allows - budget.spent) <> " left"
        Nothing -> " used, one per group"

{- | At a fan-out: what this run does at once first - record the hand-back
of a child whose log shows it @ended@ while this run counts it running,
triage a question, then a child's stop, record a finished task's PR, resume
a child its answer waits for or a restart lost, spawn a task - then ask the
user what waits on them, then wait on the CI or merges children handed up,
the children at work, the CI of a task's PR or a dependency's merge. A
question the user holds blocks no other child (the 10x skill's "Other tasks
keep moving"). A child the 10x resumed, or a task it spawned, has an agent at
work and is advised no more. With none at work, none spawnable and no merge
awaited, a task is left to park.
-}
atFan :: ScopedFan -> [RunId] -> RunState -> Action
atFan at ended state =
    fromMaybe
        leave
        ( asum
            ( [ first now.unrecorded
              , question
              , first now.triage
              , first now.record
              , first now.resume
              , first now.spawn
              , awaitAnswer
              ]
                <> map handedUp [minBound .. maxBound]
                <> [awaitChildren, awaitCi, awaitMerge]
            )
        )
  where
    now = atOnce at ended state
    first = fmap snd . listToMaybe
    here = fanIn state.fans at
    fan = at.fan
    waiting = Work.waiting Task.kind here
    question =
        listToMaybe
            [ Triage p.asking.question (triaging state p.asking)
            | p <- state.pending
            , p.waits == ForTriage
            ]
    awaitAnswer =
        listToMaybe
            [AwaitAnswer p.asking.question | p <- state.pending, p.waits == ForAnswer]
    -- What the waiting children handed up, CI first: this run waits on it, or hands it up again.
    handedUp on =
        AwaitOn . handedUpOn on
            <$> NonEmpty.nonEmpty
                [ oneLineText ref
                | c <- waiting
                , Just (Awaits awaited ref) <- [Work.latest c]
                , awaited == on
                ]
    {- A child's CI refs are its words: the PR urls among them. A child that
    named no url hides its PR only when another child named one, a rare mix.
    -}
    handedUpOn on refs = case on of
        Ci ->
            CiOn
                ( maybe
                    PrUnknown
                    PrsKnown
                    (NonEmpty.nonEmpty (concatMap (mapMaybe Task.prWord . Text.words) refs))
                )
        Merge -> MergeOf (Text.unwords (toList refs))
    awaitChildren = AwaitChildren <$> NonEmpty.nonEmpty (Set.toList here.atWork)
    -- A task's PR in CI, a fixer's push after its child finished: the 10x records it green or parks it.
    awaitCi =
        AwaitOn . CiOn . PrsKnown <$> NonEmpty.nonEmpty (Task.ciAwaited here)
    awaitMerge = AwaitMerge <$> NonEmpty.nonEmpty (withPrs here (Task.mergesAwaited here))
    leave = Run $ case Work.unsettled Task.kind here of
        task : _ ->
            one
                ("state record task " <> taskIdText task <> " parked <why>")
                "no agent works on it and none can start it: park it"
        [] ->
            one
                (recordCommand (fanEvent Leaves (qualify at.scope (namedState fan))))
                "every task is settled: the fan-out ends"

{- | Each task's first action the run takes at once at a fan-out, in
'atFan''s order, but for the one 'atFan' advises: a task's line never
waits on another task's.
-}
alsoAtFan :: ScopedFan -> [RunId] -> RunState -> Action -> [Action]
alsoAtFan at ended state advised =
    filter
        (/= advised)
        ( map
            snd
            ( nubOrdOn
                fst
                (now.unrecorded <> now.triage <> now.record <> now.resume <> now.spawn)
            )
        )
  where
    now = atOnce at ended state

-- | What a fan-out takes at once, each source in the breakdown's order with the task it is for.
data AtOnce = AtOnce
    { unrecorded :: [(TaskId, Action)]
    , triage :: [(TaskId, Action)]
    , record :: [(TaskId, Action)]
    , resume :: [(TaskId, Action)]
    , spawn :: [(TaskId, Action)]
    }

atOnce :: ScopedFan -> [RunId] -> RunState -> AtOnce
atOnce at ended state =
    AtOnce
        { unrecorded =
            [ ( task.id
              , Run
                    ( piped
                        ("state handback " <> roleText (taskRole task))
                        ( "child "
                            <> runIdText c.child.run
                            <> " ended, its hand-back unrecorded: pipe it in"
                        )
                    )
              )
            | c <- Work.running here
            , c.child.run `elem` ended
            , Just task <- [Task.childTask here c.child.run]
            ]
        , triage =
            [ (task, TriageStop child.run (retryable task) stop)
            | (child, stop) <- Work.untriaged Task.kind here
            , Tasked task <- [Task.childTaskId child]
            ]
        , record = recordsFinished here
        , resume = take room resumes
        , spawn =
            take
                (room - length resumes)
                [ (task.id, Spawn (taskRole task) (Just (ForTask task.id)))
                | task <- Work.ready Task.kind (askingChildren state) here
                ]
        }
  where
    -- A resume or a spawn starts a child lead: at most 'maxChildLeads' work at once.
    room = fromIntegral (childLeadRoom state)
    resumes =
        [ ( task.id
          , answered
                c
                task
                ("the answer to " <> qidText qid <> ": " <> replyText kind answer)
          )
        | (qid, kind, answer) <- given state
        , Just c <- [Work.askedBy here qid]
        , c `elem` waiting
        , Just task <- [Task.childTask here c.child.run]
        ]
            <> lost
    -- A message reaches only a living agent of this session: one lost or gone takes a fresh agent.
    answered c task reply = case agentLost c.agent of
        Nothing -> Resume c.child.run ("with " <> reply)
        Just why ->
            resumeFresh
                c.child.run
                why
                (taskRole task)
                ("with its spawn prompt and " <> reply)
    here = fanIn state.fans at
    waiting = Work.waiting Task.kind here
    {- A child that never handed back and has no agent lost it at a restart,
    its agent is gone, or it was reopened: a fresh one resumes its run. -}
    lost =
        [ ( task.id
          , resumeFresh
                c.child.run
                (orphanedText c)
                (taskRole task)
                "with its spawn prompt"
          )
        | c <- Work.running here
        , Work.Orphaned <- [Work.standing Task.kind here c]
        , Just task <- [Task.childTask here c.child.run]
        ]
    retryable task =
        if Work.retryLeft Task.kind (fuelOf state) here task then Just task else Nothing

{- | Why an orphaned child takes a fresh agent: its lead reopened it, a
restart lost its own, or its own is gone.
-}
orphanedText :: Work.ChildRun -> Text
orphanedText c = case (Work.reopened c, agentLost c.agent) of
    (True, _) -> "reopened"
    (False, Just why) -> why
    {- An agent of this session at a node no worker holds: its task was set
    aside, then moved on. Its agent may live, so a fresh one is the safe resume. -}
    (False, Nothing) -> "lost at a restart"

-- | Why a child's agent no longer lives, as its fresh agent's line says; none while it does.
agentLost :: Work.ChildAgent -> Maybe Text
agentLost = \case
    Work.InSession -> Nothing
    Work.LostAtRestart -> Just "lost at a restart"
    Work.Gone (HandoverBy reason) -> Just ("handed over (" <> handoverReasonText reason <> ")")
    Work.Gone (Released why) -> Just ("released: " <> oneLineText why)

-- | The role whose agent works on the task: its flow's lead.
taskRole :: Task -> AgentRole
taskRole task = (Role.role task.flow).name

-- | A child run whose agent is gone, resumed by a fresh agent of its role: why it is gone, and what the agent starts from.
resumeFresh :: RunId -> Text -> AgentRole -> Text -> Action
resumeFresh child gone role from = Resume child (gone <> ": a fresh " <> roleText role <> " " <> from)

{- | At a fan-out's merge: make the records owed ('recordsFinished'), await the
unmerged, then record the merge. With every task parked nothing merged, so
the run stops honestly instead.
-}
atMerge :: NonEmpty Option -> TaskWork -> Action
atMerge records fan = case ( Task.allParked fan
                           , fmap snd (listToMaybe (recordsFinished fan))
                           , NonEmpty.nonEmpty (Task.unmerged fan)
                           ) of
    (True, _, _) ->
        Run
            (one "state stop blocked \"all tasks parked\"" "nothing merged: the run stops")
    (False, Just record, _) -> record
    (False, Nothing, Just tasks) -> AwaitMerge (withPrs fan tasks)
    (False, Nothing, Nothing) -> Run records

-- | Each task with its PR, which a run above can wait on: it cannot read the task ids.
withPrs :: (Functor f) => TaskWork -> f TaskId -> f (TaskId, Maybe Url)
withPrs fan = fmap (\task -> (task, Task.pullRequest fan task))

{- | The record of each finished task's PR, for a READY whose line 1 named
none ('State.Protocol.Handback' records the rest), in the breakdown's order.
-}
recordsFinished :: TaskWork -> [(TaskId, Action)]
recordsFinished fan =
    [ ( task.id
      , Run
            ( one
                (recordTask task.id (InReview (Url "<url>")))
                "its child finished: record its PR"
            )
      )
    | task <- Work.nodesOf Task.kind fan
    , Work.unrecorded Task.kind fan task.id
    ]

recordTask :: TaskId -> TaskState -> Text
recordTask task recorded =
    "state record task " <> taskIdText task <> " " <> taskStateArgs recorded

{- | At @slice@: draw the plan as slices, then on to their await, which
'State.Run.Fold' refuses with no slice drawn.
-}
atSlicing :: OpenGraph -> Place -> SliceWork -> Action
atSlicing g place work = Run $ case Work.nodesOf Slice.kind work of
    [] -> addSlice :| []
    _ : _ -> addSlice NonEmpty.<| recordOutcomes g place SliceS
  where
    addSlice =
        commandOption
            sliceAddUsage
            "one implementer's brief joins the plan; it justifies each --after edge: the merged work it needs"

{- | At a slices' await, @implementers@ or @fixers@: what the lead does at once
('slicesAtOnce'), else end its turn while a worker runs. With none running
and none to send, each slice left is spent or waits on one that is: a new
brief or a drop moves it. With none left, an implementer briefed for no
slice may still run: the await is left by itself once it hands back. With
none left and no implementer running, the await has already been left: only
a run put at the await by hand, never a replayed one, gets that advice.
-}
atSlices ::
    -- | @state slice add@ as this await names it.
    Text ->
    Category.Fuel ->
    [Ask.Kind] ->
    Map SliceId (Maybe Text) ->
    -- | The slices' workers running, on a live slice or not.
    Int ->
    SliceWork ->
    Action
atSlices addUsage fuel asked unreported running work = case slicesAtOnce fuel asked unreported work of
    first : _ -> first
    [] -> case (Work.busy Slice.kind work, Work.unsettled Slice.kind work) of
        (_ : _, _) ->
            Run
                ( one
                    "end your turn"
                    "until a running slice's worker hands back: its hand-back is recorded, then state next"
                )
        ([], _ : _) ->
            Run
                ( commandOption
                    "state slice change <id> \"<brief>\""
                    "a spent slice's new brief is a new version, with retries and successors of its own"
                    :| [ commandOption
                            "state slice drop <id>"
                            "a spent slice leaves the plan, once no live slice waits on it"
                       ]
                )
        ([], []) -> Run (addSlice :| [endTurn | running > 0])
  where
    addSlice = commandOption addUsage "a slice joins the plan"
    endTurn =
        commandOption
            "end your turn"
            "until the running slice worker hands back: the await then moves on by itself"

-- | @state slice add@ at a slices' await: a fix slice's form at @fixers@.
addUsageAt :: StateName -> Text
addUsageAt name
    | name == namedState Fan.fixers = fixSliceAddUsage
    | otherwise = sliceAddUsage

-- | The reviewers' await: the state of a review run's group of reviewers.
reviewersAwait :: StateName
reviewersAwait = namedState reviewAgents

{- | At @review_agents@, the reviewers' await: send a worker to each
reviewer that takes one, all at once ('reviewersAtOnce'); else end the turn
while one runs. A failed reviewer settles as dropped
('Reviewer.unsettled'), and frees the reviewers waiting on it, so every
other unsettled one takes a worker. With none to send and none running, a
reviewer briefed for no reviewer of the plan still runs: the await is left
by itself once it hands back.
-}
atReviewers :: Category.Fuel -> ReviewerWork -> Action
atReviewers fuel work = case reviewersAtOnce fuel work of
    first : _ -> first
    [] -> case Work.busy Reviewer.kind work of
        _ : _ ->
            Run
                ( one
                    "wait for each reviewer"
                    "you spawned them in the foreground: each hand-back is recorded as it returns, then state next"
                )
        [] ->
            Run
                ( one
                    "wait for the running reviewer"
                    "the await moves on by itself once it hands back"
                )

-- | A spawn of each reviewer that takes a worker now, in the plan's order: parallel spans.
reviewersAtOnce :: Category.Fuel -> ReviewerWork -> [Action]
reviewersAtOnce fuel work =
    [ Spawn (Reviewer.roleOf slot.reviewer) (Just (ForReviewer slot))
    | slot <- map placedSlot (Reviewer.sendable fuel work)
    ]

{- | What the lead does at once at the slices' await, in the plan's order: pipe
in the hand-back of each slice whose worker ended with none recorded
(@unreported@, 'State.Run.Fold.endedUnreported'), merge each finished
slice, send a worker to each slice that takes one, then ask the user about
a spent slice, once at this step.
-}
slicesAtOnce ::
    Category.Fuel -> [Ask.Kind] -> Map SliceId (Maybe Text) -> SliceWork -> [Action]
slicesAtOnce fuel asked unreported work =
    [ Run
        ( piped
            (pipeHandback slice)
            ( sliceText slice.id
                <> "'s worker ended with no hand-back recorded: pipe it in"
                <> closedOn closing
            )
        )
    | (slice, standing) <- standings
    , Just closing <- [handbackMissing unreported slice.id standing]
    ]
        <> [merge slice | (slice, Built) <- standings]
        <> [ Spawn (Slice.roleOf slice.job) (Just (ForSlice slice.id))
           | (slice, Sendable _) <- standings
           ]
        <> take
            1
            [ Ask
                Ask.Stuck
                ( sliceText slice.id
                    <> " is "
                    <> capSpentText spent
                    <> ": change its brief, drop it, or stop?"
                )
            | Ask.Stuck `notElem` asked
            , (slice, Spent spent) <- standings
            ]
  where
    standings =
        [ (slice, Slice.standing fuel work slice) | slice <- Work.nodesOf Slice.kind work
        ]
    merge slice =
        Run
            ( one
                ("state slice merged " <> sliceIdText slice.id <> " <sha>")
                ( "its "
                    <> roleText (Slice.roleOf slice.job)
                    <> " is done: merge its branch into the PR branch, then record the merge commit"
                )
            )

{- | The slice's worker's closing message, if it left one, when it ended
with no hand-back recorded while the run still counts it running: a stop
or a hand-back recorded since ends its attempt, so the flag clears.
-}
handbackMissing ::
    Map SliceId (Maybe Text) -> SliceId -> Standing -> Maybe (Maybe Text)
handbackMissing unreported slice = \case
    RunsLive -> Map.lookup slice unreported
    RunsStale -> Map.lookup slice unreported
    MergedAt _ -> Nothing
    Built -> Nothing
    Waits _ -> Nothing
    Sendable _ -> Nothing
    Spent _ -> Nothing

{- | A worker's closing message, its first line cut short: the lead reads
whether it is the report before it pipes it in.
-}
closedOn :: Maybe Text -> Text
closedOn = \case
    Nothing -> ""
    Just message ->
        "; it closed on: "
            <> case Text.splitAt closingWidth (firstMessageLine message) of
                (shown, "") -> shown
                (shown, _) -> shown <> "..."
  where
    firstMessageLine = fromMaybe "" . find (not . Text.null) . map Text.strip . Text.lines

-- | The characters of a closing message 'closedOn' shows.
closingWidth :: Int
closingWidth = 120

-- | The command that pipes a slice's worker's hand-back in by hand.
pipeHandback :: Slice -> Text
pipeHandback slice = handbackCommand (Slice.roleOf slice.job) (OnSlice slice.id)

{- | A slice as the lead reads it: at @slice@ (@drawing@), what it waits
on; past it, where it stands, in words. A version shows only once a change
made one past the first.
-}
sliceLine ::
    Category.Fuel -> Bool -> Map SliceId (Maybe Text) -> SliceWork -> Slice -> Text
sliceLine fuel drawing unreported work slice =
    sliceText slice.id <> ": " <> case (drawing, standing) of
        (True, _) -> case NonEmpty.nonEmpty slice.deps of
            Nothing -> "starts at once"
            Just deps -> "waits on " <> andList deps <> " to merge"
        (False, MergedAt sha) -> "merged at " <> Text.take 7 (shaText sha)
        (False, Built) -> "done" <> briefed <> "; merge its branch into the PR branch"
        (False, _)
            | Just closing <- handbackMissing unreported slice.id standing ->
                "its worker ended with no hand-back recorded: pipe it in with "
                    <> pipeHandback slice
                    <> closedOn closing
        (False, RunsLive) -> "running" <> briefed
        (False, RunsStale) ->
            "running; its brief changed while running, so its worker must hand back for brief "
                <> version
        (False, Waits deps) -> "waits on " <> andList deps
        (False, Sendable Fresh) -> "ready, spawn it now"
        (False, Sendable Rebriefed) ->
            "its brief changed to "
                <> version
                <> " after its worker took an older one: spawn a successor now, from that worker's commit"
        (False, Sendable (Retry count)) ->
            "its worker failed or was stopped: spawn retry " <> countText count <> " now"
        (False, Sendable (Successor count)) ->
            "its worker handed it back unfinished: spawn successor "
                <> countText count
                <> " now, from its commit"
        (False, Spent spent) ->
            capSpentText spent <> "; ask the user, then change its brief or drop it"
  where
    standing = Slice.standing fuel work slice
    live = Slice.liveVersion work slice.id
    version = "v" <> tshow live
    briefed = if live > 1 then " at brief " <> version else ""
    countText count = tshow count.nth <> " of " <> tshow count.cap
    andList ids = case NonEmpty.reverse (NonEmpty.map sliceIdText ids) of
        only :| [] -> only
        final :| rest -> Text.intercalate ", " (reverse rest) <> " and " <> final

-- | A slice's spent cap, in words.
capSpentText :: Spent -> Text
capSpentText = \case
    RetriesOut cap -> "out of retries, all " <> tshow cap <> " used at this Fuel"
    SuccessorsOut cap -> "out of successors, all " <> tshow cap <> " used at this Fuel"
    AttemptsOut cap -> "out of attempts, all " <> tshow cap <> " used"

{- | What a run names at its end. An architect's is its notes file, the
fixed name its skill writes, its ticket's url if it wrote one, then its
child engineers' PRs: by the run's flow, not its output. Any other run names its flow's output url.
-}
endOf :: Facts -> RunState -> End
endOf facts state = case state.start.flow of
    Leads Architect ->
        ArchitectEnd
            (state.start.notes </> "notes.md")
            state.ticket
            (foldMap Task.finishedPrs state.fans)
    Leads Engineer -> output
    Leads TenX -> output
    Reviews _ -> ReviewEnd state.judgement
  where
    output =
        OutputEnd
            ( outputUrl
                (Role.flowOut (Role.role (runFlowName state.start.flow)).flow)
                facts
                state
            )

-- | The words an 'End' names, in order.
endRefs :: End -> [Text]
endRefs = \case
    ArchitectEnd notes ticket prs ->
        Text.pack notes : map urlText (maybeToList ticket <> prs)
    OutputEnd url -> maybeToList (urlText <$> url)
    ReviewEnd Nothing -> []
    ReviewEnd (Just picks) ->
        [ verdictText key <> "=" <> judgementText judgement
        | (key, judgement) <- Map.toList picks.verdicts
        ]
            <> case Set.toList picks.rows of
                [] -> ["findings: none"]
                rows -> ["findings: " <> Text.intercalate ", " [label | Label label <- rows]]
  where
    verdictText = \case
        Keyed rid _ -> requirementIdText rid
        Legacy text -> text

{- | The url of what the run's flow ends in, when the run keeps one: a PR's
or a ticket's. No step records a url for any other type yet.
-}
outputUrl :: TyVal -> Facts -> RunState -> Maybe Url
outputUrl out facts state = case out of
    PR -> prUrl facts state
    Ticket -> state.ticket
    Ctx -> Nothing
    Plan -> Nothing
    Diff -> Nothing
    Findings -> Nothing
    List _ -> Nothing
    Sum _ -> Nothing

-- | The PR's url as GitHub reports it, else the PR the run recorded.
prUrl :: Facts -> RunState -> Maybe Url
prUrl facts state = (.draft.url) <$> facts.pr <|> recordedPr state

-- | The record of each of a step's outcomes, exit first, and where it goes.
recordOutcomes ::
    (StepSet k) => OpenGraph -> Place -> Sing (s :: k) -> NonEmpty Option
recordOutcomes g place s =
    someOptions
        [ maybe
            (commandOption (recordCommand event) "")
            (recordOption g event)
            (Map.lookup (place, event) g.edges)
        | outcome <- outcomeNames (outcomes s)
        , EventName place.name outcome /= shapeSkip
        , let event = EventName (placeName place) outcome
        ]

-- | @ready.skipped@: a round's shape takes it ('due'), the fold refuses it elsewhere, so it is no option of the agent's.
shapeSkip :: EventName
shapeSkip = Catalog.outcomeEvent (Catalog.outcome (ReadySkipped (Url "")))

stuckText :: Stuck -> Text
stuckText found =
    "the "
        <> nameText found.loop
        <> " loop repeats "
        <> Text.intercalate ", " (map Event.problemText (Set.toList found.same))
        <> ": go on, change course, or stop?"

factLines :: OpenGraph -> Facts -> RunState -> [Text]
factLines g facts state =
    ["fuel: " <> fuelName (fuelOf state)]
        <> [ "Re-plan for: " <> correctionText c
           | At place <- [state.at]
           , place.name `elem` [namedState gatherName, namedState deriskName, stepName PlanS]
           , Just c <- [correction state]
           ]
        <> [ spentText budget
           | (metered, budget) <- shownBudgets g state
           , meterHere g state.at metered.place
           ]
        <> ["changed lines: " <> tshow changed | Just changed <- [facts.changedLines]]
        <> [ "PR: " <> urlText pr.draft.url <> readinessText pr.readiness
           | Just pr <- [facts.pr]
           ]
        {- A fan-out's tasks show where its options move them, at the fan-out,
        and once a child took one up, wherever the run is: a re-plan
        still triages its children.
        -}
        <> [ taskLine fan (map (.asking.question.qid) state.pending) task
           | (scoped, fan) <- Map.toList state.fans
           , let tasks = Work.nodesOf Task.kind fan
           , fanAt state.at == Just scoped
                || any (isJust . Work.latestChildOf Task.kind fan . (.id)) tasks
           , task <- tasks
           ]
        <> [ sliceLine
                (fuelOf state)
                (atState (stepName SliceS))
                state.endedUnreported
                state.slices
                slice
           | atState (stepName SliceS)
                || atWhere Fan.awaitsSlices
                || not (Work.settled Slice.kind state.slices)
           , slice <- Work.nodesOf Slice.kind state.slices
           ]
        <> [reReviewScope (fuelOf state) state.fixTouched | atState (stepName ReReview)]
        -- While the run is still where it asked, a reply that is none of the options says what it asks.
        <> [ qidText answer.about.qid
                <> " answered: "
                <> replyWords answer.given
                <> " - "
                <> note
           | answer <- state.answers
           , answer.step == askedAt state
           , Just note <- [otherNote answer.about.kind answer.given]
           ]
  where
    atState name = atWhere (== name)
    atWhere holds = case state.at of
        At place -> holds place.name
        Out -> False
        Exit -> False
    readinessText = \case
        IsDraft -> " (draft)"
        IsReady -> " (ready)"
        IsMerged -> " (merged)"
        IsClosed -> " (closed)"

{- | @fixers touched: auth - a full review, no --fixes@: the areas the fix's
join recorded, and the re-review they call for at this Fuel: the whole
branch once one is an area its Full review of a fix to row names
('Category.fullReview'), else the fixes alone.
-}
reReviewScope :: Fuel -> Set Area -> Text
reReviewScope fuel touched =
    "fixers touched: "
        <> touchesText touched
        <> case Set.null (Set.intersection touched (Category.fullReview fuel)) of
            True -> " - a --fixes review"
            False -> " - a full review, no --fixes"

{- | A task of the 10x's breakdown: its latest child and what it said, its PR,
its tries. A child's question shows while it is open, these its ids.
-}
taskLine :: TaskWork -> [QId] -> Task -> Text
taskLine fan open task =
    "task "
        <> taskIdText task.id
        <> ": "
        <> Text.intercalate
            ", "
            ( childText
                <> foldMap (pure . movedText) (Work.statusOf fan task.id)
                <> atWork
                <> ["tries " <> tshow (Work.tries Task.kind fan task.id)]
                <> held
            )
  where
    latestChild = Work.latestChildOf Task.kind fan task.id
    childText = case latestChild of
        Nothing -> ["not started"]
        Just c ->
            [ "child "
                <> runIdText c.child.run
                <> " "
                <> standingText c (Work.standing Task.kind fan c)
            ]
    -- A child that never handed back says "running" already.
    atWork =
        [ "agent at work"
        | Set.member task.id fan.atWork
        , maybe True (isJust . Work.latest) latestChild
        ]
    held =
        [ "held " <> urlText url | (heldTask, url) <- fan.notes.held, heldTask == task.id
        ]
    standingText c = \case
        Work.Running -> "running"
        Work.Orphaned -> orphanedText c
        Work.HandedBack said -> saidText said
    saidText = \case
        Finished summary _ -> "finished: " <> oneLineText summary
        AsksUp qid
            | qid `elem` open -> "asks " <> qidText qid
            | Set.member task.id fan.atWork -> "running"
            | otherwise -> "waits to resume"
        Awaits Ci ref -> "awaits CI on " <> oneLineText ref
        Awaits Merge refs -> "awaits the merge of " <> oneLineText refs
        Ended stop -> "stopped " <> reasonText stop.reason <> ": " <> stop.why
    movedText moved =
        "PR " <> taskStateName moved <> case moved of
            InCi url -> " " <> urlText url
            InReview url -> " " <> urlText url
            Merged url -> " " <> urlText url
            Kept url -> " " <> urlText url
            Round url -> " " <> urlText url
            Parked why pr -> foldMap ((" " <>) . urlText) pr <> ": " <> why
            Delivered url -> " " <> urlText url

{- | The advice held while a worker of the run is still at work and its line
would hand the run back: a lead hands back only after its workers, as a
structured-concurrency scope ends only after its children. Decided on the
delivered line, so 'advise' stays principal-blind. Names the oldest worker.
-}
heldBy :: Start -> [Worker] -> Advice -> Advice
heldBy start workers advice = case workers of
    worker : _
        | handsBackOn start advice.action ->
            advice
                { action = AwaitWorker worker
                , more = []
                , leads = []
                , facts = stillAtWork worker <> advice.facts
                }
    _ -> advice
  where
    stillAtWork worker =
        [ "state handback: "
            <> workerNamed worker
            <> " is still at work - its hand-back is not recorded"
        , "fix: wait for it, or "
            <> failedHandback
                (strictness start)
                ( "state handback "
                    <> roleText worker.role
                    <> " for its report, or state void "
                    <> tshow worker.spawnedAt
                    <> " \"<why>\" for a lost one"
                )
        ]

{- | The advice once a review's gather spent its respawns
('State.Run.Fold.researchStops'): the run stops, as no researcher it
spawns again is one it may plan on. Decided on the log, so the shell
applies it, as 'advise' reads no log.
-}
researchStopped :: Advice -> Advice
researchStopped advice =
    advice
        { action = Run (stopOption slotName :| [])
        , more = []
        , leads = []
        , facts = researchSpentText researchRespawnCap <> ": the run stops" : advice.facts
        }

{- | The advice at a strict review's research loop none of whose
researchers qualifies ('State.Run.Fold.unreadyAt'): the loop's @enough@,
which the run refuses, is no option. Decided on the log, as
'researchStopped' is.
-}
unreadyDropped :: Name -> Advice -> Advice
unreadyDropped loop advice = maybe advice (\action -> advice {action}) (kept advice.action)
  where
    enough = recordCommand (EventName (namedState loop) enoughOutcome)
    -- The action less the loop's enough, if an option is left.
    kept = \case
        Run options ->
            Run <$> NonEmpty.nonEmpty (NonEmpty.filter ((/= enough) . (.command)) options)
        Spawn _ _ -> Nothing
        Ask _ _ -> Nothing
        Triage _ _ -> Nothing
        AwaitAnswer _ -> Nothing
        OnHold _ _ -> Nothing
        AwaitOn _ -> Nothing
        Resume _ _ -> Nothing
        TriageStop {} -> Nothing
        TriageHandback _ _ -> Nothing
        AwaitWorker _ -> Nothing
        AwaitChildren _ -> Nothing
        AwaitMerge _ -> Nothing
        Stopped _ -> Nothing
        Done _ -> Nothing

-- | What ends a session that handed its run over: its launch line, else @state show@ and who resumes.
handedOn :: Relay.Ending -> Action
handedOn = Run . uncurry one . Relay.endingCommand

{- | The advice in handover mode ("State.Protocol.Relay"): the lead starts
no new work but what its drain owes, a researcher alone. While the lead drains, a spawn of any other
role, a resume or an option that starts work (a spawn, a child run's brief)
is held: the run waits on a worker or the child leads at work, and once none
is, hands over. Its other lines stand; with no agent at work, they follow
the handover, but a hand-back to pipe in and the run's end come before it. The
spawn the drain owes ('Relay.owing') comes first: its task waits on it, as
the drain waits on the task. Once handed over, the successor takes the run
on: every line but the run's end gives way to that wait, then the
successor's launch.
-}
drained ::
    Relay.Ending ->
    Relay.Handing ->
    Relay.Owing ->
    [Worker] ->
    Map ScopedFan TaskWork ->
    Advice ->
    Advice
drained end handing owing workers fans advice =
    advice
        { action = first
        , more = rest
        , leads = filter keptOption advice.leads
        , facts = drainFact : advice.facts
        }
  where
    (first, rest) = case owedSpawns of
        owed : others -> (owed, others <> mapMaybe kept (advice.action : advice.more))
        [] -> case kept advice.action of
            Just action
                | nothingAtWork && not (outranksHandover action) ->
                    (handoverNow, action : keptMore)
                | otherwise -> (action, keptMore)
            Nothing -> (waited, keptMore)
    keptMore = mapMaybe kept advice.more
    owedSpawns = case (handing, owing) of
        (Relay.Drains, Relay.Owes owed) ->
            [ Spawn (taskRole task) (Just (ForTask task.id))
            | taskId <- toList owed
            , fan <- Map.elems fans
            , Set.member taskId fan.atWork
            , Just task <- [Task.lookupTask fan taskId]
            ]
        (Relay.Drains, Relay.OwesNone) -> []
        (Relay.HandedOn, _) -> []
    tasks = [task | fan <- Map.elems fans, task <- Set.toList fan.atWork]
    waited = case (workers, NonEmpty.nonEmpty tasks, handing) of
        (worker : _, _, _) -> AwaitWorker worker
        ([], Just atWork, _) -> AwaitChildren atWork
        ([], Nothing, Relay.Drains) -> handoverNow
        ([], Nothing, Relay.HandedOn) -> handedOn end
    -- Draining with no agent at work: nothing to wait on before the handover.
    nothingAtWork =
        null workers && null tasks && case handing of
            Relay.Drains -> True
            Relay.HandedOn -> False
    handoverNow =
        Run
            ( one
                Relay.handoverCommand
                "no agent is at work: hand the run over to a fresh session"
            )
    drainFact = case handing of
        Relay.Drains -> "handover mode, context past its handover limit: " <> Relay.drainRule
        Relay.HandedOn ->
            "handover mode: the lead's context is past its handover limit, so it starts no new work, a researcher at most"
    kept action = case handing of
        Relay.Drains -> idle action
        Relay.HandedOn -> ends action
    keptOption option = case handing of
        Relay.Drains -> startsNothing option
        Relay.HandedOn -> False
    -- The action with what starts new work held back, if anything is left.
    idle = \case
        Spawn role assignment
            | Relay.spawnsInHandover (Just role) -> Just (Spawn role assignment)
            | otherwise -> Nothing
        Resume _ _ -> Nothing
        Run options -> Run <$> NonEmpty.nonEmpty (NonEmpty.filter startsNothing options)
        action@(Ask _ _) -> Just action
        action@(Triage _ _) -> Just action
        action@(AwaitAnswer _) -> Just action
        action@(OnHold _ _) -> Just action
        action@(AwaitOn _) -> Just action
        action@TriageStop {} -> Just action
        action@(TriageHandback _ _) -> Just action
        action@(AwaitWorker _) -> Just action
        action@(AwaitChildren _) -> Just action
        action@(AwaitMerge _) -> Just action
        action@(Stopped _) -> Just action
        action@(Done _) -> Just action
    -- Once handed over, only the run's end stands: the successor does the rest.
    ends = \case
        action@(Stopped _) -> Just action
        action@(Done _) -> Just action
        Spawn _ _ -> Nothing
        Resume _ _ -> Nothing
        Run _ -> Nothing
        Ask _ _ -> Nothing
        Triage _ _ -> Nothing
        AwaitAnswer _ -> Nothing
        OnHold _ _ -> Nothing
        AwaitOn _ -> Nothing
        TriageStop {} -> Nothing
        TriageHandback _ _ -> Nothing
        AwaitWorker _ -> Nothing
        AwaitChildren _ -> Nothing
        AwaitMerge _ -> Nothing
    startsNothing option = case option.starts of
        StartsNothing -> True
        PipesHandback -> True
        SpawnsAgent -> False
        BriefsChild -> False
    -- What stands before an idle drain's handover: a hand-back only this
    -- session holds, an agent at work, the run's end. A step, a question, a
    -- triage or a wait on CI or a merge is in the log: the successor takes it.
    outranksHandover = \case
        Run options -> any ((== PipesHandback) . (.starts)) options
        Spawn _ _ -> False
        Ask _ _ -> False
        Resume _ _ -> False
        Triage _ _ -> False
        AwaitAnswer _ -> False
        OnHold _ _ -> False
        AwaitOn _ -> False
        TriageStop {} -> False
        TriageHandback _ _ -> False
        AwaitMerge _ -> False
        AwaitWorker _ -> True
        AwaitChildren _ -> True
        Stopped _ -> True
        Done _ -> True

-- | An outcome in words, as a reader says it: @handed back@.
outcomeWords :: OutcomeName -> Text
outcomeWords (OutcomeName outcome) = Text.replace "_" " " outcome

-- | What a spawn takes, as its flag names it: @task@, @slice@ or @reviewer@.
assignmentKind :: Assignment -> Text
assignmentKind = \case
    ForTask _ -> "task"
    ForSlice _ -> "slice"
    ForReviewer _ -> "reviewer"

-- | The id of the task, slice or reviewer a spawn takes.
assignmentId :: Assignment -> Text
assignmentId = \case
    ForTask task -> taskIdText task
    ForSlice slice -> sliceIdText slice
    ForReviewer slot -> slotText slot

{- | Whether a spawn may run in the background where the interface can. A
reviewer runs in the foreground: its review-lead is often a subagent, and a
subagent's background children die at its hand-back.
-}
inBackground :: Maybe Assignment -> Bool
inBackground = \case
    Just (ForReviewer _) -> False
    Just (ForTask _) -> True
    Just (ForSlice _) -> True
    Nothing -> True

-- | An agent at work as the advice names it: a worker after its role, a child lead by its task.
atWorkName :: Relay.AtWork -> Text
atWorkName = \case
    Relay.WorkerAtWork worker -> workerNamed worker
    Relay.ChildLeadAtWork task -> "task " <> taskIdText task

-- | The command that pipes a worker's hand-back in by hand: its role, and the node its brief names.
workerHandback :: Worker -> Text
workerHandback worker = handbackCommand worker.role worker.node

-- | The command that pipes a role's hand-back in by hand, for the node its brief names.
handbackCommand :: AgentRole -> WorkerNode -> Text
handbackCommand role node =
    "state handback " <> roleText role <> case node of
        OnSlice slice -> " --slice " <> sliceIdText slice
        OnReviewer slot -> " --reviewer " <> slotText slot
        OnNoNode -> ""

-- | A worker as the advice names it: its role, then 'workerName'.
workerNamed :: Worker -> Text
workerNamed worker = roleText worker.role <> " " <> workerName worker

{- | A worker as the advice names it, after its role: by the slice or
reviewer its brief names, else by the event that spawned it, as a span
knows no agent id.
-}
workerName :: Worker -> Text
workerName worker = case worker.node of
    OnSlice slice -> "on slice " <> sliceIdText slice
    OnReviewer slot -> "for reviewer " <> slotText slot
    OnNoNode -> "(spawned at event " <> tshow worker.spawnedAt <> ")"

{- | The tool a harness's spawner runs as, by the name @STATE_SPAWNER@ gives
it: the kernel names no harness, so it prints the name it is told.
-}
newtype SpawnerTool = SpawnerTool Text
    deriving stock (Eq, Show)

-- | How a spawn the spawner starts runs: by its tool, by name where the harness gives it.
bySpawner :: Maybe SpawnerTool -> Text
bySpawner tool = " by " <> maybe "your spawner tool" (\(SpawnerTool name) -> name) tool

{- | The advice as its first line, for this principal and interface: the only
place either is read. A spawn the spawner starts ('SpawnerSpawns') names the
spawner's tool, given when the harness names it, in place of how it runs.
-}
deliver :: Maybe SpawnerTool -> Start -> Action -> Text
deliver tool start = \case
    Spawn (AgentRole role) task ->
        "SPAWN "
            <> role
            <> foldMap assignmentArg task
            <> case spawning start of
                LeadSpawns ->
                    " background: "
                        <> if has Event.Background && inBackground task then "yes" else "no"
                SpawnerSpawns -> bySpawner tool
    Ask kind what -> "ASK " <> kindName kind <> " " <> what
    Triage question RulesOrForwards ->
        ruleLine question
            <> " | state forward "
            <> qidText question.qid
            <> " - "
            <> questionLine question
    Triage question RulesOnly -> ruleLine question <> " - " <> questionLine question
    Triage question ForwardsOnly ->
        "RUN state forward " <> qidText question.qid <> " - " <> questionLine question
    AwaitAnswer question ->
        above
            ("ASK " <> questionLine question <> " - " <> askUserAsText question.qid)
            (tokenLine (NeedsDecision (Asks question)))
    OnHold question why ->
        "PARKED "
            <> qidText question.qid
            <> " "
            <> oneLineText why
            <> " - end your turn"
    AwaitOn awaited -> awaiting awaited
    Resume child with ->
        "RESUME "
            <> runIdText child
            <> " "
            <> with
            <> " - run state record resumed "
            <> runIdText child
            <> ", then resume it as your skill says"
    TriageStop child task stop ->
        "RUN "
            <> foldMap
                ( \t ->
                    "state retry "
                        <> taskIdText t
                        <> " --why "
                        <> slotName WhySlot
                        <> " | "
                        <> reopenRetry t
                        <> " | "
                )
                task
            <> askFrom (runIdText child) (stopLine stop)
    TriageHandback (AgentRole role) line -> "RUN " <> askFrom role (oneLineText line)
    AwaitWorker worker ->
        await
            <> " worker "
            <> workerNamed worker
            <> " - end your turn; its hand-back wakes you"
    AwaitChildren tasks ->
        await
            <> " children: tasks "
            <> Text.unwords (map taskIdText (toList tasks))
            <> " - end your turn; each hand-back wakes you"
    -- Task ids mean nothing above this run: it hands up the PRs.
    AwaitMerge tasks
        | has Event.Await ->
            awaiting
                (MergeOf ("tasks " <> Text.unwords (map (taskIdText . fst) (toList tasks))))
        | otherwise ->
            awaiting
                ( MergeOf
                    (Text.unwords [maybe (taskIdText task) urlText pr | (task, pr) <- toList tasks])
                )
    Run (option :| []) -> "RUN " <> option.command
    Run (_ :| _ : _) -> "RUN one option below"
    Stopped stop ->
        above
            ("STOP " <> stopText stop <> " - the run is over: say why in one line")
            (stopLine stop)
    Done end -> above ("DONE" <> refs) (tokenWordText ReadyWord <> refs)
      where
        refs = foldMap (" " <>) (endRefs end)
  where
    above = upTo (Ask.deliver start.principal)
    has op = Set.member op start.interface
    assignmentArg assignment = " --" <> assignmentKind assignment <> " " <> assignmentId assignment
    -- A run that cannot be woken hands the wait up to the run above (#360's AWAIT).
    awaiting awaited
        | has Event.Await =
            line <> " - " <> awaitingHow awaited
        | otherwise = "HANDBACK " <> line
      where
        line =
            await
                <> " "
                <> waitingText (awaitedOn awaited)
                <> " "
                <> awaitedRefs awaited
    awaitingHow = \case
        CiOn (PrsKnown urls) -> ciWaits urls
        CiOn PrUnknown -> "wait for CI as your instructions say, then record its result"
        MergeOf _ -> "run your skill's merge loop"
    ciWaits urls =
        "run "
            <> Text.intercalate
                ", "
                ["`" <> ciWaitCommand <> " " <> urlText url <> "`" | url <- toList urls]
            <> case urls of
                _ :| [] -> " as a background shell task; its last line names the outcome"
                _ ->
                    " as background shell tasks, one each; each last line names its PR's outcome"
    await = tokenWordText AwaitWord
    askFrom from line = "state ask --kind <kind> --from " <> from <> " <question> - triage: " <> line
    ruleLine question =
        "RUN state rule "
            <> qidText question.qid
            <> " --answer "
            <> slotName AnswerSlot
            <> " --why "
            <> slotName WhySlot
            <> " --cost "
            <> slotName CostSlot
            -- 'Ask.rule' refuses a Security ruling with no basis.
            <> ( if question.kind == Ask.Security
                    then " --basis <event-id>|obvious:<why>"
                    else ""
               )

{- | Whether the agent takes 'deliver''s line as written: a command it
runs, a spawn line the skills parse, a question it asks through @state ask@,
the run's end, or a line it hands back. Every other line names a wait or a
child in words, so 'deliver' ends it with what to do, after @ - @. Read
for the same principal and interface as 'deliver'.
-}
copiedAsWritten :: Start -> Action -> Bool
copiedAsWritten start = \case
    Spawn _ _ -> True
    Ask _ _ -> True
    Triage _ _ -> True
    TriageStop {} -> True
    TriageHandback _ _ -> True
    Run _ -> True
    Done _ -> True
    AwaitAnswer _ -> handedUp
    Stopped _ -> handedUp
    AwaitOn _ -> not (Set.member Event.Await start.interface)
    AwaitMerge _ -> not (Set.member Event.Await start.interface)
    OnHold _ _ -> False
    Resume _ _ -> False
    AwaitWorker _ -> False
    AwaitChildren _ -> False
  where
    handedUp = byAbove (Ask.deliver start.principal) False True

{- | The first call an agent makes on an advice, as the kernel means it: what
a dry run holds a model's first tool call to. Each is one call, or no call;
an advice offering several ways on expects any one of them.
-}
data Expected
    = -- | A spawn of this role.
      Spawns AgentRole
    | -- | A @state@ call of this subcommand.
      RunsState Text
    | -- | A shell command opening with these words.
      RunsShell Text
    | -- | No call: the turn ends, and a hand-back or the user's answer wakes the run.
      EndsTurn
    | -- | No call: the question is the turn's final text, for the user.
      AsksUser
    | -- | No call: the turn ends on a hand-back opening with this token.
      HandsBack TokenWord
    | -- | A resume of this child run.
      Resumes RunId
    deriving stock (Eq, Show)

{- | What 'deliver' tells this lead to do first, for each way it offers. It
makes each choice 'deliver' makes, so the two cannot part: a spawn of the
advised role or one of its family ('State.Protocol.Hook.offAdvice' takes
either), a hand-back where 'deliver' hands back. A lead waits on CI with
'ciWaitCommand', the line 'deliver' prints; a lead whose PR is unknown yet
looks it up first, a rare case this does not offer. What a lead does on a
merge it waits on is its skill's, said here as the skills say it: the 10x's
merge loop reads the PR with @gh pr view@, or ends the turn until an
approval wakes it.
-}
expected :: Steps -> Start -> Action -> NonEmpty Expected
expected steps start = \case
    Spawn role _ ->
        Spawns role
            :| [Spawns r | (r, family) <- families steps, family == role, r /= role]
    Ask _ _ -> only (RunsState "ask")
    Triage _ RulesOrForwards -> RunsState "rule" :| [RunsState "forward"]
    Triage _ RulesOnly -> only (RunsState "rule")
    Triage _ ForwardsOnly -> only (RunsState "forward")
    AwaitAnswer _ -> only (above AsksUser NeedsDecisionWord)
    OnHold _ _ -> only EndsTurn
    AwaitOn (CiOn _) -> only (awaiting (RunsShell ciWaitCommand))
    AwaitOn (MergeOf _) -> only (awaiting (RunsShell "gh pr view"))
    Resume child _ -> only (Resumes child)
    TriageStop _ task _ -> case task of
        Just _ -> RunsState "retry" :| [RunsState "ask"]
        Nothing -> only (RunsState "ask")
    TriageHandback _ _ -> only (RunsState "ask")
    AwaitWorker _ -> only EndsTurn
    AwaitChildren _ -> only EndsTurn
    AwaitMerge _
        | has Event.Await -> EndsTurn :| [RunsShell "gh pr view"]
        | otherwise -> only (HandsBack AwaitWord)
    Run options -> NonEmpty.nub (NonEmpty.map optionExpected options)
    Stopped stop -> only (above EndsTurn (fst (stopToken stop.reason)))
    Done _ -> only (above EndsTurn ReadyWord)
  where
    only = (:| [])
    above user word = byAbove (Ask.deliver start.principal) user (HandsBack word)
    has op = Set.member op start.interface
    awaiting call = if has Event.Await then call else HandsBack AwaitWord

{- | An option's command as a call. The kernel's commands are @state@ calls,
or the words of a wait: a lead that waits ends its turn.
-}
optionExpected :: Option -> Expected
optionExpected option = case Text.words option.command of
    "state" : sub : _ -> RunsState sub
    "end" : "your" : "turn" : _ -> EndsTurn
    "wait" : "for" : _ -> EndsTurn
    command -> RunsShell (Text.unwords (takeWhile (not . ("<" `Text.isPrefixOf`)) command))

-- | An expectation as an @expect:@ line of the advice golden says it, which the dry run reads.
expectedText :: Expected -> Text
expectedText = \case
    Spawns role -> "spawns " <> roleText role
    RunsState sub -> "state " <> sub
    RunsShell command -> "shell " <> command
    EndsTurn -> "ends-turn"
    AsksUser -> "asks-user"
    HandsBack word -> "hands-back " <> tokenWordText word
    Resumes child -> "resumes " <> runIdText child

-- | The command that reopens the task's stopped child under its id.
reopenRetry :: TaskId -> Text
reopenRetry task = "state retry " <> taskIdText task <> " --reopen --why " <> slotName WhySlot

{- | The unindented lines after the advice's first: each other action it
takes at once ('takenAtOnce').
-}
deliverMore :: Maybe SpawnerTool -> Start -> Advice -> [Text]
deliverMore tool start = map (deliver tool start) . drop 1 . takenAtOnce start

-- | A spawn the advice takes now: its role, and the task, slice or reviewer it takes, if any.
data AdvisedSpawn = AdvisedSpawn {role :: AgentRole, assignment :: Maybe Assignment}
    deriving stock (Eq, Show)

{- | Each spawn the advice takes now, as 'deliver' prints its lines: the one
list @state next@'s SPAWN lines and its ready list (@--json@) both show.
-}
spawnsOf :: Start -> Advice -> [AdvisedSpawn]
spawnsOf start advice = [AdvisedSpawn role task | Spawn role task <- takenAtOnce start advice]

{- | The advice's action, then each other it takes at once: none when the
first hands the run back, which ends its turn.
-}
takenAtOnce :: Start -> Advice -> [Action]
takenAtOnce start advice
    | handsBackOn start advice.action = [advice.action]
    | otherwise = advice.action : advice.more

-- | The user's own line, or the hand-back carrying it to a parent run or the caller.
upTo :: Above -> Text -> Text -> Text
upTo above user handback = byAbove above user ("HANDBACK " <> handback)

-- | What is the user's, or the hand-back's to a parent run or the caller.
byAbove :: Above -> a -> a -> a
byAbove above user handback = case above of
    TheUser -> user
    ParentRun _ -> handback
    TheCaller -> handback

-- | A delivered line that hands the run back to its parent.
handsBack :: Text -> Bool
handsBack = ("HANDBACK " `Text.isPrefixOf`)

{- | Whether this principal's line for the action hands the run back
('handsBack'): never a spawn, so the spawner's name never turns it.
-}
handsBackOn :: Start -> Action -> Bool
handsBackOn start = handsBack . deliver Nothing start

-- | What @state next@ prints for a step: an agent step's lead part, then the task.
promptOf :: Row -> Text
promptOf r = case r.runner of
    Inline -> r.task
    Agent _ lead -> lead <> " " <> r.task

{- | The step's prompt text, with the notify only a run that can notify
makes: a child run's parent notifies for it.
-}
deliverPrompt :: Start -> Advice -> Text
deliverPrompt start advice
    | advice.notify && Set.member Event.Notify start.interface =
        advice.prompt <> " Then notify."
    | otherwise = advice.prompt

{- | The run's own question, under these labels: the events to record,
oldest first, and the line saying where it goes. Its @asked@ line comes first, so its qid is that
line's id. A question the run's row forwards, or one sent to the user at
once, is forwarded at once, before any answer can come down; one sent to the
user that the row answers itself is refused.
-}
ownAsk ::
    RunState ->
    -- | The id of the next line, which asks the question.
    QId ->
    Route ->
    Kind ->
    OneLine ->
    Set RunLabel ->
    Either Ask.Refusal (Question, [Event], Text)
ownAsk state qid how kind text labels =
    sent
        <$> Ask.route
            how
            (upward state Itself)
            (rungOf state)
            question
  where
    question = Question qid kind text
    sent delivery =
        ( question
        , Asked (Asking question (askedAt state) Itself) labels : forward
        , line
        )
      where
        (forward, line) = case delivery of
            AnswerSelf -> ([], "ANSWER yourself")
            Up above ->
                ( [Forwarded question.qid above]
                , upTo
                    above
                    ("ASK user: " <> askUserAsText question.qid)
                    (tokenLine (NeedsDecision (Asks question)))
                )

{- | How an agent asks the user: in its own words, the turn's last. No tool
call follows, so the question is what the user reads; the answer, once it
comes, is recorded under the question's id.
-}
askUserAsText :: QId -> Text
askUserAsText qid =
    "notify the user, then write the question as your final text, with no tool call after it; then state answer "
        <> qidText qid
        <> " <answer>"

{- | Where the run is, in plain lines: the state and what it means to an
agent that knows nothing of the kernel, then at the slices' or the
reviewers' await one line per fact of how its work moves on. A step that
waits says so: the advice's first line, an await or its hand-back, comes
first. Beside them, at a step whose work a hook records, how to record
what the hook missed ('Advice.missed').
-}
atLine ::
    Steps ->
    OpenGraph ->
    RunState ->
    Action ->
    [Action] ->
    (NonEmpty Text, Maybe Text)
atLine steps g state action more = case state.at of
    At place
        | Fan.awaitsSlices place.name -> case slices of
            [] -> (atPlace place ("no slice in the plan" <> stillRunning) :| [], Nothing)
            _ : _ ->
                ( atPlace
                    place
                    ( tshow (length (filter merged slices))
                        <> " of "
                        <> tshow (length slices)
                        <> " slices merged"
                    )
                    :| ( "next: the await ends by itself once every live slice is merged or dropped"
                            : batchLines Slice.kind.noun
                       )
                , Just
                    ( missedHook
                        id
                        (Just (spawnedId "state slice spawned "))
                        (sliceRole <> " --slice " <> spawnedId "")
                    )
                )
    At place
        | place.name == stepName ReviewPlanS ->
            stepLines
                place
                ( reviewsLines state.start.flow
                    <> seededLines (fuelOf state)
                    <> [ groupsCapLine
                            (fuelOf state)
                            (genericLength (Requirement.live state.requirements))
                       ]
                    <> shardsLines (Log.shardsWait state.review)
                    <> causesLines state.review.causes state.review.owners
                )
        | place.name == stepName TriageS -> stepLines place (triageLines state.review)
        | place.name == reviewersAwait ->
            ( atPlace
                place
                ( tshow
                    (length reviewers - length (Reviewer.unsettled (fuelOf state) state.reviewers))
                    <> " of "
                    <> tshow (length reviewers)
                    <> " reviewers done"
                )
                :| ( "next: the await ends by itself once every reviewer is done"
                        : batchLines Reviewer.kind.noun
                            <> [ "each reviewer's brief holds, after the shared block, the line "
                                    <> Reviewer.briefPrefix
                                    <> " "
                                    <> slotName IdSlot
                                    <> ", the id SPAWN names: its spawn and hand-back move that reviewer"
                               ]
                   )
            , Just
                ( missedHook
                    id
                    (Just (spawnedId "state reviewer spawned "))
                    (spawnedRole <> " --reviewer " <> spawnedId "")
                )
            )
    At place -> stepLines place []
    Out -> ("at the end: the flow is done" :| [], Nothing)
    Exit -> ("at the end: the flow is done" :| [], Nothing)
  where
    -- The role and id the one advised SPAWN names; with several, or none, the agent's to fill.
    spawned = case [(role, assignmentId a) | Spawn role (Just a) <- action : more] of
        [roleAndId] -> Just roleAndId
        _ -> Nothing
    spawnedId command = command <> maybe (slotName IdSlot) snd spawned
    spawnedRole = maybe "<role>" (roleText . fst) spawned
    -- A slice's worker's role: the one SPAWN names, else the one every slice's job takes.
    sliceRole = case (spawned, nubOrd (map (Slice.roleOf . (.job)) slices)) of
        (Just (role, _), _) -> roleText role
        (Nothing, [role]) -> roleText role
        (Nothing, _) -> spawnedRole
    atPlace place what = "at " <> stateNameText (placeName place) <> ": " <> what
    -- What kind of step the run is at, what to do there, its facts; and what to do if a hook missed.
    stepLines place facts =
        let (what, how, missed) = meaning place
         in (atPlace place what :| (("next: " <> how) : facts), missed)
    meaning place
        | isPick place.name =
            ("a branch you pick", "take one option below, then state next", Nothing)
        | Just _ <- skipHere place.name =
            ("an optional block", "take one option below, then state next", Nothing)
        | otherwise = case stepNamed place.name of
            Just (AnyStep _ (SomeStep s)) -> case (row steps s).runner of
                Inline
                    | awaits action ->
                        ( "a wait"
                        , "do what the first line says; once the wait ends, do the task below, run the option that fits its result, then state next"
                        , Nothing
                        )
                    | otherwise ->
                        ( "a step you run"
                        , "do the task below, run the option that fits its result, then state next"
                        , Nothing
                        )
                Agent role _ ->
                    ( "a step " <> withArticle (roleText role) <> " subagent runs"
                    , "spawn it with the task below, then state next"
                    , -- A background worker's hand-back line lands in its own
                      -- transcript, not the lead's: a hook can miss it.
                      Just
                        ( missedHook
                            id
                            (("state record " <>) . eventText <$> spawnedAt place)
                            (roleText role)
                        )
                    )
            Nothing ->
                ( "children at work"
                , "each runs on its own; do what each unindented line says, then state next"
                , Nothing
                )
    spawnedAt place =
        listToMaybe
            [event | (event, _) <- shownEdges g place, event.outcome == spawnedOutcome]
    slices = Work.nodesOf Slice.kind state.slices
    stillRunning = case sliceWorkersRunning state of
        0 -> " - add one"
        1 -> ", 1 slice worker still running"
        n -> ", " <> tshow n <> " slice workers still running"
    reviewers = Work.nodesOf Reviewer.kind state.reviewers
    -- A slice's merge is the status that frees the slices waiting on it.
    merged slice = Work.enabled Slice.kind state.slices slice.id

{- | How an await's ready units, named by the noun, are spawned: all at once,
in as few messages as the harness's cap on concurrent agents allows. The cap
is the harness's, so no number is named here. Only a refusal for that cap is
respawned: a kernel refusal carries its own @fix:@ line.
-}
batchLines :: Text -> [Text]
batchLines noun =
    [ "spawn every "
        <> noun
        <> " SPAWN names, as many per message as the harness allows; respawn one the harness refused for its cap in the next batch"
    , "each call takes its own SPAWN line's background; wait for each: a background child dies when you hand back"
    ]

-- | Whether the action waits on CI or a merge: the run awaits it, or hands it up.
awaits :: Action -> Bool
awaits = \case
    AwaitOn _ -> True
    AwaitMerge _ -> True
    Spawn _ _ -> False
    Ask _ _ -> False
    Triage _ _ -> False
    AwaitAnswer _ -> False
    OnHold _ _ -> False
    Resume _ _ -> False
    TriageStop {} -> False
    TriageHandback _ _ -> False
    AwaitWorker _ -> False
    AwaitChildren _ -> False
    Run _ -> False
    Stopped _ -> False
    Done _ -> False

-- | The slices' workers the run waits on, of any job: on a live slice, a dropped one or none.
sliceWorkersRunning :: RunState -> Int
sliceWorkersRunning state =
    length (filter ((`Set.member` Slice.kind.workers) . (.family)) state.workers)

-- | What a review run reviews, in words.
reviewsLines :: RunFlow -> [Text]
reviewsLines = \case
    Reviews (ReviewsPr pr) -> ["it reviews the PR " <> urlText pr]
    Reviews (ReviewsFrom (Branch base)) -> ["it reviews the diff from " <> base <> " to HEAD"]
    Leads _ -> []

{- | The locked reviewers the kernel seeds at @review_plan@, by its one rule
("State.Review.Seed"), from the tier and facts the lead records there: @state
reviewers@ names them first. A trivial diff at Low takes no group at all.
-}
seededLines :: Fuel -> [Text]
seededLines fuel =
    "the tier and facts you record seed the locked reviewers, never dropped: state reviewers with the same --tier and switches names them first"
        : [ "a trivial diff at Low takes no group: record none; house-rules reviews it alone and you judge every requirement"
          | takesNoGroup fuel (Code Trivial)
          ]

-- | The requirement-groups cap for the live requirements now: it moves as they do.
groupsCapLine :: Fuel -> Natural -> Text
groupsCapLine fuel live =
    "requirement groups: up to "
        <> tshow (atFuel fuel (Requirement.requirementGroups live))
        <> " for "
        <> tshow live
        <> " live requirements"

{- | The findings the triage still decides, each by the id its @--decide@
names; the reviewers' hand-backs logged them ('Log.raised'). Then the
concerns it still settles, each with what its hand-back said that the
kernel did not read ('Log.concerned').
-}
triageLines :: ReviewLog -> [Text]
triageLines review =
    findingLines <> case Log.openConcerns review of
        [] -> []
        concerns ->
            ( "settle each concern below: "
                <> concernRaiseCommand (slotName IdSlot)
                <> " raises the findings its text holds, or "
                <> concernDropFlag (slotName IdSlot) (slotName DropReasonSlot)
                <> " drops it"
            )
                : concatMap concernLines concerns
  where
    findingLines = case Log.untriaged review of
        [] -> ["no finding is left to decide"]
        findings ->
            "decide each finding below with --decide <finding-id>=<decision>"
                : concatMap (renderFinding findingIdText) findings
    concernLines (cid, logged) =
        (concernIdText cid <> " from " <> slotText logged.slot <> ":")
            : map ("  " <>) (toList (concernItems logged.concern))

{- | How a review splits its diff, at @review_plan@, and the laws its plan
keeps ("State.Review.Log.planHolds"), naming @--after@ only where its
shards wait ("State.Review.Log.shardsWait").
-}
shardsLines :: Bool -> [Text]
shardsLines waits =
    [ "shard the diff by context: " <> shardAddUsage waits
    , "with no shard one reviewer reads the diff whole, "
        <> tshow Log.maxShardFiles
        <> " files at most; every picked lane reviews every shard but a --tests one"
    , "--tests marks a shard of tests alone: the "
        <> Reviewer.skippingTests
        <> " lanes skip it"
    , "a shard holding goldens, schemas, behaviour-encoding fixtures, seed data or credential-like files is not tests-only"
    , "every changed file but a filtered, deferred or deleted one is in a shard"
    , "two or more shards hold shard "
        <> shardIdText seamsShard
        <> (if waits then ", with no --after: it waits on no shard" else "")
        <> "; at most "
        <> tshow Log.maxShardFiles
        <> " files of the diff a shard; "
        <> shardDropUsage
        <> " takes one back"
    , shardDeferUsage
        <> " leaves files no reviewer needs out of the plan; they still count as unread"
    ]

{- | At @review_plan@, each cause the risk's skeptics listed, by its id,
with its owner, then their titles fenced ('fencedCauses'), and a loud line
when a skeptic listed none in the @C<n>@ format: its causes are in the risk
alone. None for a review whose skeptics never handed back.
-}
causesLines :: Cause.Listing -> Map Cause.CauseId Cause.Owner -> [Text]
causesLines listed owners =
    ( case Cause.causes listed of
        [] -> []
        causes ->
            "the skeptics' causes that hold, each to be owned by one reviewer:"
                : map causeLine causes
                    <> [ "own each: "
                            <> causeOwnerCommand (slotName IdSlot)
                            <> "[@<shard>], or "
                            <> causeSettledCommand (slotName IdSlot)
                            <> " when no lane fits: review_plan.done is refused while one has neither"
                       , "their titles, as the skeptics wrote them:"
                       ]
                    <> fencedCauses causes
    )
        <> [ "LOUD: "
                <> tshow listed.silent
                <> " skeptic hand-back(s) listed no C<n>. line: read their causes in the risk below, as no id lists them"
           | listed.silent > 0
           ]
  where
    causeLine cause =
        "  "
            <> Cause.causeIdText cause.id
            <> " - "
            <> maybe "owner: none" ownerText (Map.lookup cause.id owners)
    ownerText = \case
        Cause.OwnedBy owner -> "owner: " <> slotText (Cause.laneSlotOf owner)
        Cause.Settled why -> "settled: " <> nonBlankText why

{- | At @review_plan@, the sources the lead writes requirements and shards
from ('PlanLead'), in reading priority, fenced as a reviewer's packet
fences them ("State.Review.Packet"). Nothing anywhere else.
-}
planSources :: RunState -> [Text]
planSources state = case (state.stopped, state.at) of
    (Nothing, At place) | place.name == stepName ReviewPlanS -> case shown of
        ([], []) -> []
        (lines', cut) ->
            "## Gathered sources"
                : lines'
                    <> case cut of
                        [] -> []
                        kinds ->
                            [ ""
                            , Text.intercalate ", " (map Log.sourceKindText kinds)
                                <> " cut to fit, whole in: "
                                <> gatheredLoad state.run kinds
                            ]
    _ -> []
  where
    shown =
        framedSources
            planSourcesCap
            (map Log.BodyOf (readBy PlanLead))
            state.review

-- | The @state sql@ that prints the run's gathered sources of these kinds whole.
gatheredLoad :: RunId -> [Log.SourceKind] -> Text
gatheredLoad run kinds =
    sqlLoad
        ( "select data ->> '$.source' as source, data ->> '$.body' as body"
            <> " from events where run_id = "
            <> sqlText (runIdText run)
            <> " and type = 'gathered' and data ->> '$.source' in ("
            <> Text.intercalate ", " (map (sqlText . Log.sourceKindText) kinds)
            <> ") order by seq"
        )

{- | The most characters of source lines 'planSources' prints: a harness
that cuts a long output keeps its tail (OpenCode past 50 KiB), so the
action line above must survive, and a long conversation must not crowd out
the rest.
-}
planSourcesCap :: Int
planSourcesCap = 16000

{- | The one line that says how to record by hand what a hook missed: the
worker's spawn when the step names the command that records it, then its
hand-back, piped into @state handback@ with its role as given, or a FAILED
line piped there for a worker that died with none. Each command
goes through @code@: the advice prints it bare, a skill as a code span
('State.Cli.Render.hooksRule').

A spawn hook prints no line of its own (it logs a span), so the sign it
fired is @state next@ counting the worker; a spawn recorded by hand opens no
span, so it is recorded once. A spawn recorded by hand links no agent to its
span, so no hook records that worker's hand-back; else the hand-back is
piped only while @state next@ still counts the worker, so never twice.
-}
missedHook :: (Text -> Text) -> Maybe Text -> Text -> Text
missedHook code spawn role =
    "if a hook missed: "
        <> Text.intercalate "; " (map missedSpawn (toList spawn) <> [missedHandback])
  where
    missedSpawn command =
        "after the spawn, if "
            <> code "state next"
            <> " does not count it running, run "
            <> code command
            <> " once"
    missedHandback =
        "at its hand-back, if you recorded its spawn by hand or "
            <> code "state next"
            <> " still counts it running, pipe it into "
            <> code handback
            <> ", or "
            <> code (failedCommand handback)
            <> " if it died with none"
    handback = "state handback " <> role

{- | 'missedHook' for any step's worker, where a child run's own init records
its spawn. A child run's dead agent is released, not failed: a FAILED line
would record a hand-back, so the child gets no RESUME and a retry spends a try.
-}
missedStepHook :: (Text -> Text) -> Text
missedStepHook code =
    missedHook code (Just "state record <step>.spawned") "<role>"
        <> "; a child run's init records its own spawn, and a child run whose agent died with none takes "
        <> code (goneCommand "<child run>")
        <> ", never FAILED"

-- | A role after its indefinite article, by the role's first letter: @an implementer@, @a fixer@.
withArticle :: Text -> Text
withArticle role = case Text.uncons role of
    Just (first, _) | first `elem` ("aeiou" :: String) -> "an " <> role
    _ -> "a " <> role

{- | The hint 'missedHook' gives, as a run of this strictness shows it: a
strict run records by hook alone, so it shows none.
-}
missedShown :: Strictness -> Maybe Text -> [Text]
missedShown = \case
    Lenient -> toList
    Strict -> const []

{- | The lines under the advice's first line: where the run is, what to do
if a hook missed ('missedShown'), then each option to take, or where the
step's outcomes lead, one per line.
-}
explained :: Maybe SpawnerTool -> Start -> Advice -> [Text]
explained tool start advice =
    NonEmpty.toList advice.at
        <> missedShown (strictness start) advice.missed
        <> listed "options:" (runOptions advice.action)
        <> listed "outcomes:" advice.leads
        <> callerAnswers
  where
    -- No parent log records the caller's answer, so the resumed run records it itself.
    callerAnswers =
        [ "resumed with the answer: state answer " <> qidText question.qid <> " <answer>"
        | AwaitAnswer question <- [advice.action]
        , TheCaller <- [Ask.deliver start.principal]
        ]
            <> onHold
    onHold =
        concat
            [ [ "parked: " <> questionLine question
              , "it stays open until " <> answerOf question
              ]
            | OnHold question _ <- [advice.action]
            ]
    -- A parent run writes its answer down; the user's or the caller's, the run's agent records.
    answerOf question = case Ask.deliver start.principal of
        ParentRun parent -> "the parent run " <> runIdText parent <> " answers it"
        TheUser -> "its answer: state answer " <> qidText question.qid <> " <answer>"
        TheCaller -> "its answer: state answer " <> qidText question.qid <> " <answer>"
    listed _ [] = []
    listed heading options =
        heading
            : [ "  " <> option.command <> " - " <> optionMeans tool start option
              | option <- options
              ]

{- | What an option means for this interface: a spawn, of an agent or of a
child run's lead, runs in the background only where the interface can, or
by the spawner where it starts the run's spawns, as 'deliver' says of a
@SPAWN@.
-}
optionMeans :: Maybe SpawnerTool -> Start -> Option -> Text
optionMeans tool start option = case option.starts of
    SpawnsAgent -> option.means <> spawnMode
    BriefsChild -> option.means <> spawnMode
    StartsNothing -> option.means
    PipesHandback -> option.means
  where
    spawnMode = case spawning start of
        LeadSpawns ->
            if Set.member Event.Background start.interface
                then " in the background"
                else " in the foreground"
        SpawnerSpawns -> bySpawner tool

-- | The options a 'Run' offers.
runOptions :: Action -> [Option]
runOptions = \case
    Run options -> toList options
    Spawn _ _ -> []
    Ask _ _ -> []
    Triage _ _ -> []
    AwaitAnswer _ -> []
    OnHold _ _ -> []
    AwaitOn _ -> []
    Resume _ _ -> []
    TriageStop {} -> []
    TriageHandback _ _ -> []
    AwaitWorker _ -> []
    AwaitChildren _ -> []
    AwaitMerge _ -> []
    Stopped _ -> []
    Done _ -> []
