-- | Runs of the engineer flow, for the specs that read a run's state.
module State.Run.RunGen (
    g,
    tenXGraph,
    architectGraph,
    reviewGraph,
    ticketUrl,
    finalized,
    ticketWritten,
    givenPrompt,
    spawnPrompt,
    childSpawned,
    userConfirms,
    securityGraph,
    securityScope,
    scopedIn,
    forkGraph,
    flowGraph,
    tenXAt,
    tenXReplay,
    plainTask,
    roundTask,
    breakdownJson,
    taskJson,
    taskAddArgs,
    resumeTail,
    childLead,
    breakdownArgs,
    childOf,
    refTo,
    sha,
    mergeSha,
    commit,
    happyPath,
    toSlice,
    oneSliceMerged,
    refined,
    refinedTranscript,
    researchedIn,
    spawnedIn,
    enoughIn,
    toPlan,
    skipOf,
    runOf,
    pickOf,
    runAt,
    runUnder,
    loadSteps,
    loadStepsWith,
    genAccepted,
    genAcceptedOn,
    outcomeOf,
) where

import Data.Aeson (eitherDecodeFileStrict, encode)
import Data.Aeson.Encoding (Encoding, encodingToLazyByteString, list)
import Data.ByteString.Lazy qualified as LBS
import Data.List (find)
import Data.List.NonEmpty (NonEmpty (..))
import Data.Map.Strict (Map)
import Data.Map.Strict qualified as Map
import Data.Maybe (fromMaybe, isNothing)
import Data.Set qualified as Set
import Data.Text (Text)
import Data.Text qualified as Text
import Data.Text.Encoding (decodeUtf8)
import Hedgehog (Gen)
import Hedgehog.Gen qualified as Gen
import Hedgehog.Range qualified as Range
import Numeric.Natural (Natural)
import State.Category.Flow (
    Flow (..),
    Group (..),
    Name (..),
    Runner,
    ScopePath,
    scopePath,
    unqualify,
 )
import State.Category.Fuel (Fuel (..), fuelName)
import State.Category.Graph (
    Edge (..),
    LoopAt (..),
    Node (..),
    OpenGraph (..),
    Place (..),
    graph,
    outOf,
    placeName,
 )
import State.Category.Graph qualified as Graph
import State.Category.Path (awaitDone, landing, unrecorded)
import State.Category.Step (
    EventName (..),
    OutcomeName (..),
    stateNameText,
 )
import State.Category.Ty (NotSum, TyOf (..))
import State.Flow.Block (review)
import State.Flow.Collect (Sing (Collect))
import State.Flow.Combinator (parallel)
import State.Flow.Role.Architect (architect)
import State.Flow.Role.Engineer (engineer)
import State.Flow.Role.Review (reviewRun)
import State.Flow.Role.TenX (tenX)
import State.Role (drawnOutcomes)
import State.Run.Ask (Above (..), Kind (Confirm), QId (..), Question (..))
import State.Run.Codec (flowText)
import State.Run.Event
import State.Run.Event qualified as Event (Start (..))
import State.Run.EventGen (
    fuelSet,
    genOutcomeNamed,
    line,
    listedOf,
    logOf,
    oneLine,
    run,
    runId,
    sliceId,
    sliceOf,
    start,
    started,
    titled,
 )
import State.Run.Fold (
    Append (..),
    Refusal,
    RunState (..),
    append,
    childFork,
    replay,
 )
import State.Step.Artifact (
    baseText,
    branchText,
    nonBlankText,
    planName,
    repoText,
    shellPathText,
    taskEncoding,
    taskIdText,
    topicText,
    urlText,
 )
import State.Step.Build (Outcome (..), Sing (Refactor))
import State.Step.Catalog (outcome)
import State.Step.Catalog qualified as Catalog
import State.Step.Fan (Outcome (..), engineers)
import State.Step.Gather (Outcome (..))
import State.Step.Plan (Outcome (..))
import State.Step.Review (Outcome (..))
import State.Step.Ship (Outcome (..))
import State.Step.Ticket (Outcome (..))
import State.Table (Steps, parseRoles, parseSteps)
import System.Environment (getEnv)

g :: OpenGraph
g = either (error . show) id (graph engineer)

-- | A review, then the same review again inside the @security@ scope.
securityGraph :: OpenGraph
securityGraph = either (error . show) id (graph (review :> Scope "security" review))

-- | The @security@ scope.
securityScope :: ScopePath
securityScope = scopePath "security"

-- | A whole flow run inline, under a scope named after it.
scopedIn :: (NotSum o) => Name -> Flow s 'Ctx 'Nothing o -> OpenGraph
scopedIn name flow = either (error . show) id (graph (Scope name flow))

{- | A fork of the runner's children straight from the start, at state
@kids@, joined at collect.
-}
forkGraph :: Runner -> OpenGraph
forkGraph runner =
    either
        (error . show)
        id
        (graph (parallel (Group "kids" runner) Id :> Do Collect :> Do Refactor))

tenXGraph :: OpenGraph
tenXGraph = either (error . show) id (graph tenX)

reviewGraph :: OpenGraph
reviewGraph = either (error . show) id (graph reviewRun)

architectGraph :: OpenGraph
architectGraph = either (error . show) id (graph architect)

-- | The ticket an architect run writes its design into.
ticketUrl :: Url
ticketUrl = Url "https://github.com/o/r/issues/1"

{- | The talk's design finalized into this file: derisk's enough, the plan
refined and confirmed, then adopted back into the talk at @deliver@.
-}
finalized :: FilePath -> [Event]
finalized path =
    Took mempty (pickOf "architect" "finalize")
        : enoughIn "derisk"
            <> map
                (Took mempty)
                ( [outcome (PlanDone path)]
                    <> refined
                    <> [outcome ConfirmConfirmed, outcome AdoptDone]
                )

-- | A design finalized and delivered as the ticket at 'ticketUrl': the run is back at the pick.
ticketWritten :: [Event]
ticketWritten =
    finalized "design.md"
        <> [Took mempty (pickOf "deliver" "issue"), stepTook (TicketWritten ticketUrl)]

-- | An engineer's prompt written and given to the user: the run is back at the pick.
givenPrompt :: [Event]
givenPrompt = enginePrompt "give" <> [stepTook (BriefWritten "/n/prompt.md")]

-- | An engineer's prompt written to spawn a child on, with no confirm: the run is at the fork.
spawnPrompt :: [Event]
spawnPrompt =
    enginePrompt "spawn"
        <> [tookIn (scopePath "spawn") (BriefWritten "/n/prompt-store.md")]

-- | The child engineer an architect spawns on 'spawnPrompt'.
childSpawned :: Event
childSpawned = Spawned (Child (runId "c1") Untasked "/wt/c1")

-- | The talk's picks of an engineer's prompt, to give or spawn on.
enginePrompt :: Text -> [Event]
enginePrompt how =
    [ Took mempty (pickOf "architect" "prompt")
    , Took mempty (pickOf "prompt_kind" "engineer")
    , Took mempty (pickOf "prompt_how" how)
    ]

{- | The user's word at a step that asks Confirm: the question asked there,
forwarded to the user and answered. @n@ numbers it, unique in its log.
-}
userConfirms :: Natural -> StateName -> [Event]
userConfirms n at =
    [ Asked (Asking question at Itself) mempty
    , Forwarded question.qid TheUser
    , Answered question.qid (Chose "yes") TheUser
    ]
  where
    question = Question (QId run n) Confirm (oneLine (stateNameText at <> ": confirmed?"))

-- | The graph a run of this flow walks.
flowGraph :: FlowName -> OpenGraph
flowGraph = \case
    EngineerFlow -> g
    TenXFlow -> tenXGraph
    ArchitectFlow -> architectGraph
    ReviewFlow -> reviewGraph

{- | A 10x run, by the user, at its fan-out with these
tasks, then these events.
-}
tenXAt :: NonEmpty Task -> [Event] -> RunState
tenXAt tasks = either (error . show) id . tenXReplay tasks

-- | 'tenXAt', or the fold's refusal of an event.
tenXReplay :: NonEmpty Task -> [Event] -> Either Refusal RunState
tenXReplay tasks events =
    replay tenXGraph (logOf (Started tenXStart :| toFanOut <> events))
  where
    tenXStart = start {Event.flow = Leads TenX}
    toFanOut =
        [ fuelSet Balanced
        , Overridden (StateName "breakdown") "the plan is agreed"
        , stepTook (BreakdownDone engineers (listedOf tasks))
        ]

-- | A task on its own branch off main, Balanced, light, after these tasks.
plainTask :: Text -> [Text] -> Task
plainTask name deps =
    Task
        { id = TaskId name
        , title = titled ("Task " <> name)
        , deps = map TaskId deps
        , base = OnDefault
        , branch = Branch name
        , fuel = Balanced
        , qa = False
        , heavy = False
        , security = Set.empty
        , shape = OwnPr
        , plan = ChildConfirms
        , repo = Nothing
        , worktree = Nothing
        , flow = EngineerFlow
        }

-- | A round on the existing PR @pr@: a plain task otherwise.
roundTask :: Text -> Text -> Task
roundTask name pr = (plainTask name []) {shape = RoundOn (Url pr)}

-- | The breakdown file the 10x writes for these tasks, in this order.
breakdownJson :: [Task] -> Text
breakdownJson = encoded . list taskEncoding

{- | The calls that record an agreed breakdown of these tasks, in this
order: the override past the plan's agreement, a @state task add@ per task,
then @breakdown.done@.
-}
breakdownArgs :: [Task] -> [[Text]]
breakdownArgs tasks =
    ["override", "breakdown", "the", "plan", "is", "agreed"]
        : map taskAddArgs tasks
            <> [["record", "breakdown.done"]]

-- | What a @RESUME@ line ends with: the child's record, then its resume.
resumeTail :: Text -> Text
resumeTail child =
    " - run state record resumed " <> child <> ", then resume it as your skill says"

-- | A fan-out child's lead, which can do nothing of its own.
childLead :: Start
childLead =
    start
        { principal = ByRole (Parent (runId "p1") Direct) OwnPr ChildConfirms
        , interface = Set.empty
        }

{- | @state task add@'s arguments for this task, every option given, so the
task it records is this one whole.
-}
taskAddArgs :: Task -> [Text]
taskAddArgs task =
    ["task", "add", taskIdText task.id, nonBlankText task.title]
        <> ["--base", baseText task.base, "--branch", branchText task.branch]
        <> ["--fuel", fuelName task.fuel]
        <> ["--after", names (map taskIdText task.deps)]
        <> ["--qa", yesNo task.qa, "--heavy", yesNo task.heavy]
        <> ["--security", names (map topicText (Set.toList task.security))]
        <> ["--shape", shapeArg task.shape, "--plan", planName task.plan]
        <> foldMap (\repo -> ["--repo", repoText repo]) task.repo
        <> foldMap (\path -> ["--worktree", Text.pack (shellPathText path)]) task.worktree
        <> ["--flow", flowText task.flow]
  where
    names = \case
        [] -> "none"
        listed -> Text.intercalate "," listed
    yesNo = \case
        True -> "yes"
        False -> "no"
    shapeArg = \case
        OwnPr -> "own_pr"
        RoundOn url -> "round_on:" <> urlText url

-- | A task as the log spells it.
taskJson :: Task -> Text
taskJson = encoded . taskEncoding

encoded :: Encoding -> Text
encoded = decodeUtf8 . LBS.toStrict . encodingToLazyByteString

{- | The task of this id, as an event names it. The fold reads a task event
by its id alone, so a test of the fold names any breakdown: the seq here.
The shell's writers name the right one, which their own tests check.
-}
refTo :: Text -> TaskRef
refTo name = TaskRef (TaskId name) 1

-- | The child run of this id, for this task.
childOf :: Text -> Text -> Child
childOf child task = Child (runId child) (Tasked (refTo task)) (Text.unpack child)

sha :: Sha
sha = Sha "abc123"

-- | A full commit sha, as a slice's merge records it.
mergeSha :: Sha
mergeSha = Sha (Text.replicate 4 "0123456789")

commit :: Commit
commit = Commit sha Set.empty

-- | An engineer run from its gather to its end: one researcher, the plan confirmed, a clean review, the PR ready, its gaps triaged.
happyPath :: [Event]
happyPath =
    toSlice
        <> oneSliceMerged
        <> map
            (Took mempty)
            ( [ outcome (CleanupDone sha)
              , runOf "refactor"
              , outcome (RefactorDone sha)
              , outcome (ReviewClean sha)
              ]
                <> [ outcome (DescribeDone sha)
                   , outcome (VisualDone sha)
                   , outcome (SimplifyPrDone sha)
                   , outcome (AwaitCiGreen sha)
                   , outcome (ReadyDone (Url "u"))
                   , outcome GapsDone
                   ]
            )

-- | From the gather to @slice@: one researcher, the plan confirmed, the draft PR open.
toSlice :: [Event]
toSlice =
    researchedIn "gather"
        <> toPlan
        <> map
            (Took mempty)
            ( [outcome (PlanDone "plan.md")]
                <> refined
                <> [outcome ConfirmConfirmed]
                <> [outcome (DraftDone (DraftPr (Url "u") (Branch "main") (Branch "b")))]
            )

{- | One slice drawn at @slice@, its implementer done and its branch merged:
from @slice@ past the slices' await, which the merge leaves, and its join.
-}
oneSliceMerged :: [Event]
oneSliceMerged =
    [ SliceAdded (sliceOf "s1" [])
    , Took mempty (outcome SliceDone)
    , SliceMoved (sliceId "s1") (WorkerSent 1)
    , SliceMoved (sliceId "s1") (WorkerEnded 1 BriefDone)
    , SliceMoved (sliceId "s1") (SliceMerged mergeSha)
    ]

-- | A plan's refine passes run, then its presentation: from @plan@'s done to @confirm@.
refined :: [AnyOutcome]
refined =
    [ runOf "refine"
    , outcome SimplifyPlanDone
    , outcome GeneralizePlanDone
    , outcome StandardsPlanDone
    , outcome AlignPlanDone
    , outcome PresentDone
    ]

-- | 'refined' as @state next@ walks it, one transition line per event.
refinedTranscript :: [Text]
refinedTranscript =
    [ "artifact -> plan"
    , "plan.done -> skip_refine"
    , "skip_refine.run -> simplify_plan"
    , "simplify_plan.done -> generalize_plan"
    , "generalize_plan.done -> standards_plan"
    , "standards_plan.done -> align_plan"
    , "align_plan.done -> present"
    , "present.done -> confirm"
    ]

-- | A researcher spawned from this choice's pick, then its hand-back: the run is back at the pick.
researchedIn :: Text -> [Event]
researchedIn choice = spawnedIn choice <> [stepTook ResearchHandedBack]

-- | A researcher spawned from this choice's pick, in the background: the run is back at the pick.
spawnedIn :: Text -> [Event]
spawnedIn choice =
    [ Took mempty (pickOf choice "research")
    , tookIn (scopePath (Name choice)) ResearchSpawned
    ]

-- | This choice's enough with no researcher open: past its await, the notes merged.
enoughIn :: Text -> [Event]
enoughIn choice =
    [ Took mempty (pickOf choice "enough")
    , tookIn (scopePath (Name choice)) NotesDone
    ]

-- | The gather's then derisk's enough, no researcher open: from the gather's pick to @plan@.
toPlan :: [Event]
toPlan = enoughIn "gather" <> enoughIn "derisk"

-- | The outcome that skips the flows' optional block of this name.
skipOf :: Text -> AnyOutcome
skipOf = skipStep "skip"

-- | The outcome that runs the flows' optional block of this name.
runOf :: Text -> AnyOutcome
runOf = skipStep "run"

skipStep :: Text -> Text -> AnyOutcome
skipStep way block = drawn ("skip_" <> block) way

-- | The outcome of the flows' pick of this name that takes this label.
pickOf :: Text -> Text -> AnyOutcome
pickOf = drawn

-- | The flows' drawn outcome of this event: a skip's or a pick's.
drawn :: Text -> Text -> AnyOutcome
drawn step way =
    fromMaybe
        (error ("no drawn " <> Text.unpack step <> "." <> Text.unpack way))
        ( find
            ((== EventName (StateName step) (OutcomeName way)) . Catalog.outcomeEvent)
            drawnOutcomes
        )

{- | Up to 300 tries at an event on an edge out of where the run is, or a
researcher's hand-back while one is open, any Fuel at a Fuel step, keeping
those the fold accepts. An await's edges take no event: the run goes on by
itself once its group handed back. Edges into a loop that leave none
are likelier, so loops run out of rounds: a review with rows enters the fix
loop rather than exiting clean.
-}
genAccepted :: Gen [Event]
genAccepted = genAcceptedOn [] g

{- | 'genAccepted' on any graph: an edge inside a scope is taken in its
place's scope. The outcomes given are the flow's own picks and skips, which
no role's flow draws (a generated term's), found before the drawn ones.
-}
genAcceptedOn :: [AnyOutcome] -> OpenGraph -> Gen [Event]
genAcceptedOn own on = do
    steps <- Gen.int (Range.linear 0 300)
    first <- either (fail . show) pure (replay on (logOf (started :| [])))
    go steps first 1
  where
    go :: Int -> RunState -> Natural -> Gen [Event]
    go 0 _ _ = pure []
    go k state n = case state.at of
        -- At a fan-out's await, only the 10x's own events, which this draws none of, move the run.
        At place ->
            Gen.frequency
                ( handBack place
                    : sliced place
                        <> pastChildRuns place
                        <> [ (if stays place edge then 5 else 1, tookBy place name)
                           | isNothing (unrecorded on place)
                           , (name, edge) <- outOf place on.edges
                           ]
                )
                >>= taken k state n
        Out -> pure []
        Graph.Exit -> pure []
    taken k state n took = case appended state n took of
        Right (next, m) -> (took <>) <$> go (k - 1) next m
        Left _ -> go (k - 1) state n
    {- A researcher in the background may hand back wherever the run is, which
    closes nothing. No span is logged: a span's end names its start's seq, and
    a generated run stays free of seq references, so a property may splice
    lines into it (a stopgap, a turn away) and replay it unchanged.
    -}
    handBack place = (1, pure [Took place.scope (outcome ResearchHandedBack)])
    {- The engineer's slices, so its run gets past @slice@ and their await:
    a slice drawn at the one, merged at the other. A second is refused.
    -}
    sliced place = case placeName place of
        StateName "slice" -> [(5, pure [SliceAdded (sliceOf "s1" [])])]
        StateName "implementers" -> [(5, pure oneMerged)]
        _ -> []
    oneMerged = [e | e@(SliceMoved _ _) <- oneSliceMerged]
    {- Past a fork of child runs, such as the engineer's review: a child's
    spawn and hand-back would name a run the store lacks, which a property
    storing the log refuses, so an override moves the run to where the
    await's done lands.
    -}
    pastChildRuns place =
        [ (5, pure [Overridden (placeName after) "past the child runs"])
        | Just after <- [childRunsLanding place]
        ]
    childRunsLanding place = do
        (spawn, _) <- childFork on place
        awaited <- atPlace spawn.to
        done <- awaitDone on awaited
        atPlace (landing on done.to)
    atPlace = \case
        At place -> Just place
        Out -> Nothing
        Graph.Exit -> Nothing
    -- Each line accepted, in order: the run after them and the next seq; none when one is refused or logged already.
    appended ::
        RunState -> Natural -> [Event] -> Either (Maybe Refusal) (RunState, Natural)
    appended state n = \case
        [] -> Right (state, n)
        event : rest -> case append on state (line n event) of
            Right (Appended next) -> appended next (n + 1) rest
            Right AlreadyLogged -> Left Nothing
            Left refusal -> Left (Just refusal)
    -- The edge is named in the place's scope; the outcome is its step's own.
    tookBy place name =
        pure . Took place.scope
            <$> outcomeIn
                own
                (EventName (StateName (snd (unqualify (stateNameText name.step)))) name.outcome)
    stays place edge = case edge.to of
        At to ->
            all
                (\loop -> not (Set.member place loop.body) || Set.member to loop.body)
                (Map.elems on.loops)
                && any (Set.member to . (.body)) (Map.elems on.loops)
        Out -> False
        Graph.Exit -> False

outcomeOf :: EventName -> Gen AnyOutcome
outcomeOf = outcomeIn []

-- | 'outcomeOf', one of these outcomes first.
outcomeIn :: [AnyOutcome] -> EventName -> Gen AnyOutcome
outcomeIn own name =
    maybe
        (fromMaybe Gen.discard (genOutcomeNamed name))
        pure
        (find ((== name) . Catalog.outcomeEvent) own)

-- | The run after these events, from 'started'; the events must be a log the fold accepts.
runAt :: [Event] -> RunState
runAt = runUnder start

-- | 'runAt' for a run started so.
runUnder :: Start -> [Event] -> RunState
runUnder from events = either (error . show) id (replay g (logOf (Started from :| events)))

-- | The flows' step table and the roles' families the build exports as STATE_STEPS and STATE_ROLES (kernel/default.nix).
loadSteps :: IO Steps
loadSteps = loadStepsWith Map.empty

-- | 'loadSteps' with these roles, each named with its family, added to the build's list.
loadStepsWith :: Map Text Text -> IO Steps
loadStepsWith members = do
    listed <- either fail pure =<< eitherDecodeFileStrict =<< getEnv "STATE_ROLES"
    table <- LBS.readFile =<< getEnv "STATE_STEPS"
    either
        (fail . Text.unpack . Text.unlines)
        pure
        (parseRoles (encode (Map.union members listed)) >>= (`parseSteps` table))
