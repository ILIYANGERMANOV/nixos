{- | The read-only views of a run: @state show@, @state pending@ and @state
brief@; and the texts that need no run: a role's brief and how work begins.
-}
module State.Cli.View (
    showRun,
    reviewerLines,
    labelled,
    section,
    pendingLines,
    answerLine,
    gapHeadline,
    BriefRefusal (..),
    briefPart,
    briefCommand,
    brief,
    briefSection,
    taskBrief,
    Holding (..),
    WorkerBegin (..),
    jobsAt,
    workerBegin,
    rejoinBrief,
    beginText,
    beginExpected,
    forkedFlowOf,
    minutesSince,
    stallLine,
    limitLine,
    epicRow,
) where

import Control.Applicative ((<|>))
import Control.Monad (mfilter)
import Data.Bifunctor qualified as Bifunctor
import Data.Bool (bool)
import Data.Foldable (find, fold, toList)
import Data.List.NonEmpty (NonEmpty (..))
import Data.Map.Strict (Map)
import Data.Map.Strict qualified as Map
import Data.Maybe (isJust, listToMaybe, maybeToList)
import Data.Set (Set)
import Data.Set qualified as Set
import Data.Text (Text)
import Data.Text qualified as Text
import Data.Time (UTCTime, diffUTCTime)
import Numeric.Natural (Natural)
import State.Artifact (AbsPath, absPathText, uriText)
import State.Category.Flow (qualifyEvent)
import State.Category.Fuel (fuelLabel)
import State.Category.Graph (
    Edge (..),
    Node (..),
    OpenGraph (..),
    Place (..),
 )
import State.Category.Step (
    EventName (..),
    SomeStep (..),
    StateName,
    eventText,
    handedBackOutcome,
    spawnedOutcome,
    stateNameText,
    stepName,
 )
import State.Cli.Command (noteLines, pathWord, resumeInit)
import State.Cli.Render qualified as Render
import State.FlowName (FlowName (..), fixedFuel, namedFlowText)
import State.Protocol.Advice (
    Expected (RunsState),
    factLines,
    missedShown,
    missedStepHook,
    nothingRead,
    requirementsPath,
    taskLine,
 )
import State.Protocol.Handback qualified as Handback
import State.Protocol.Hook (
    Begin (..),
    HookName (HandbackHook, SpawnHook),
    hookName,
    opensChild,
 )
import State.Review.Log qualified as Log
import State.Review.Packet (packet)
import State.Review.Reviewer (ReviewerId (..), originText)
import State.Review.Seed (Tiered (..))
import State.Review.Slot (Placed (..), Slot (..), slotText)
import State.Role (leads, ledBy, runnerRole)
import State.Run.Ask (
    ChildTask (..),
    Link (..),
    Parent (..),
    Principal (ByRole),
    Question (..),
    byWeight,
    kindName,
    oneLineText,
    qidText,
    replyText,
    rulingLine,
 )
import State.Run.Codec (
    branchText,
    flowText,
    repoText,
    stopText,
    taskIdText,
    topicText,
    urlText,
 )
import State.Run.Epic (Epic, epicBranch, epicPr, epicRepo, stageName)
import State.Run.Event (
    AgentRole (..),
    Asker (..),
    Asking (..),
    Branch,
    Child (run),
    Envelope (..),
    Event (Observed, SelfResumed),
    Repo (..),
    RunId,
    RunLabel,
    Shape (..),
    Slice (..),
    SliceJob (..),
    Start (..),
    Task (..),
    TaskId,
    labelsOf,
    problemText,
    roleText,
    runFlowName,
    runIdText,
    runLabelText,
 )
import State.Run.Fold (
    Answer (..),
    Holder (..),
    Pending (..),
    RunState (..),
    Waits (..),
    askedAt,
    fanAt,
    fanIn,
    taskHolder,
 )
import State.Run.Fold qualified as Fold
import State.Run.Gap (
    Closure (..),
    Evidence (..),
    Gap (..),
    GapStatus (..),
    Tracked (..),
    gapAreaText,
    gapKindText,
    gapSourceText,
    gapTextText,
    severityText,
 )
import State.Run.Id (SliceId, SpanId, eventRefText, numberedText, sliceIdText)
import State.Run.Job (BriefPart (..), Found (..), Job (..))
import State.Run.Job qualified as Job
import State.Run.Observation (observationLine)
import State.Run.SelfResume (selfResumeLine)
import State.Run.Stall (Stall (..), Subject (..))
import State.Run.Strictness (Strictness, strictness)
import State.Run.Work (Breakdown (..), ChildRun (child), Work (..), asWork)
import State.Run.Work qualified as Work
import State.Run.Work.Reviewer qualified as Reviewer
import State.Run.Work.Slice qualified as Slice
import State.Run.Work.Task (TaskWork)
import State.Run.Work.Task qualified as Task
import State.Show (timeText, tshow)
import State.Step.Artifact (
    Base (..),
    EpicName,
    baseText,
    epicNameText,
    nonBlankText,
    shaText,
    shellPathText,
    slugChar,
 )
import State.Step.Catalog (AnyStep (..))
import State.Step.Fan qualified as Fan
import State.Table (
    Row (..),
    Steps,
    agentRoles,
    ciFixer,
    familyOf,
    prDescriber,
    prSimplifier,
    prVisualizer,
    refactorer,
    row,
    stepsRunBy,
 )

{- | Where the run is and what it carries: step, mode, rounds, tasks,
the tasks of each breakdown a later one replaced, questions, rulings, the
lines each label is on, gaps, what the harness was observed doing, the steps
of its self-resumes with their times; and which hook records which of the
flow's events. The lines are the run's log, voided ones left out.
-}
showRun :: Steps -> OpenGraph -> RunState -> [Envelope] -> Text
showRun steps g state kept =
    Text.unlines $
        [ "run: "
            <> runIdText state.run
            <> " ("
            <> flowText (runFlowName state.start.flow)
            <> ")"
        ]
            <> concat [linkLine parent.link | ByRole parent _ _ <- [state.start.principal]]
            <> ["step: " <> stateNameText (askedAt state)]
            <> factLines g nothingRead state
            <> concat
                [ section
                    ("breakdown " <> tshow listed.seq <> ", replaced:")
                    (map (taskLine old []) (Work.nodesOf Task.kind old))
                | fan <- Map.elems state.fans
                , old <- map asWork fan.replaced
                , Just listed <- [old.breakdown]
                ]
            <> [ "stopped: " <> stopText stop
               | Just stop <- [state.stopped]
               ]
            <> concat
                [ noteLines note
                | Just note <- [state.refused]
                ]
            <> section "reviewers:" (reviewerLines state)
            <> section "pending:" (pendingLines state)
            <> section "rulings:" (map rulingLine (byWeight state.rulings))
            <> section "answered:" (map answerLine state.answers)
            <> section
                "labels:"
                [ runLabelText label
                    <> ": "
                    <> Text.intercalate ", " (map (numberedText state.run) (toList seqs))
                | (label, seqs) <- Map.toList (labelled kept)
                ]
            <> section "gaps:" [gapShown n tracked | (n, tracked) <- state.gaps]
            <> section
                "observed:"
                [ tshow e.seq <> " " <> observationLine seen
                | e <- kept
                , Observed seen <- [e.event]
                ]
            <> section
                "self-resume:"
                [ tshow e.seq <> " " <> timeText e.ts <> " " <> selfResumeLine step
                | e <- kept
                , SelfResumed step <- [e.event]
                ]
            <> section "hooks:" (hookLines steps g (strictness state.start))
  where
    linkLine = \case
        InFan (Tasked task) -> ["task: " <> taskIdText task]
        InFan Untasked -> ["untasked: the parent handed on its request whole"]
        Direct -> []

-- | Each live reviewer of the run, as 'Reviewer.reviewerLine' tells it: none before one is planted.
reviewerLines :: RunState -> [Text]
reviewerLines state =
    map
        (Reviewer.reviewerLine (Fold.fuelOf state) state.reviewers)
        (Work.nodesOf Reviewer.kind state.reviewers)

{- | A gap by its seq, typed, with where it was met, who saw it, its
evidence and where its fix stands.
-}
gapShown :: Natural -> Tracked -> Text
gapShown n tracked =
    tshow n
        <> " "
        <> gapHeadline gap
        <> " (area "
        <> gapAreaText gap.area
        <> ", by "
        <> roleText gap.reporter
        <> foldMap (", evidence " <>) (nonEmptyWords (map evidenceText gap.evidence))
        <> "): "
        <> case tracked.status of
            Open -> "open"
            FixProposed pr -> "fix proposed " <> uriText pr
            Closed (Fixed pr) -> "fixed " <> uriText pr
            Closed (WontFix why) -> "won't fix: " <> oneLineText why
  where
    gap = tracked.gap
    nonEmptyWords = \case
        [] -> Nothing
        evidence -> Just (Text.unwords evidence)
    evidenceText = \case
        OfEvent ref -> eventRefText ref
        OfUrl uri -> uriText uri

-- | A gap's source, kind, severity and quoted text: how @show@ and @resume@ list it.
gapHeadline :: Gap -> Text
gapHeadline gap =
    Text.unwords
        [ gapSourceText gap.source
        , gapKindText gap.kind
        , severityText gap.severity
        , "\"" <> gapTextText gap.text <> "\""
        ]

-- | The seqs of the lines that carry each label, oldest first: notes, questions and artifacts.
labelled :: [Envelope] -> Map RunLabel (NonEmpty Natural)
labelled logged =
    Map.fromListWith
        (flip (<>))
        [(label, e.seq :| []) | e <- logged, label <- Set.toList (labelsOf e.event)]

-- | A titled section, its items indented under it; none when it has no items.
section :: Text -> [Text] -> [Text]
section title = \case
    [] -> []
    items -> title : map ("  " <>) items

-- | A forwarded question and the answer that came down.
answerLine :: Answer -> Text
answerLine answered =
    qidText answered.about.qid
        <> " "
        <> kindName answered.about.kind
        <> ": "
        <> oneLineText answered.about.text
        <> " - "
        <> replyText answered.about.kind answered.given

{- | What the hooks record of the flow's events, so no agent records them
by hand: the spawn and the hand-back of each step a subagent runs as a child
of a choice, the only steps whose spawn a hook sees ('opensChild'), at each
place this flow takes it, named in its scopes. A hook is best effort: the
last line names the commands that record a missed line by hand, but in a
strict run, which records by hook alone ('missedShown').
-}
hookLines :: Steps -> OpenGraph -> Strictness -> [Text]
hookLines steps g strict = case hooked of
    [] -> []
    _ ->
        hooked
            <> missedShown strict (Just (missedStepHook id))
  where
    hooked =
        [ line
        | role <- agentRoles steps
        , AnyStep l (SomeStep s) <- stepsRunBy steps role
        , opensChild l s
        , spawned <-
            Set.toList
                ( Set.fromList
                    [ event
                    | (place, event) <- Map.keys g.edges
                    , place.name == stepName s
                    , event == qualifyEvent place.scope (EventName (stepName s) spawnedOutcome)
                    ]
                )
        , line <-
            [ eventText spawned
                <> ": the "
                <> hookName SpawnHook
                <> " hook, as the lead spawns a "
                <> roleText role
            , eventText spawned {outcome = handedBackOutcome}
                <> ": the "
                <> hookName HandbackHook
                <> " hook, at its hand-back"
            ]
        ]

-- | Whole minutes from then to now: @5m@.
minutesSince :: UTCTime -> UTCTime -> Text
minutesSince now at = tshow (floor (diffUTCTime now at / 60) :: Integer) <> "m"

{- | A stall as @state next@ lists it: what, then how long it logged no
event, never a verdict on it; for the run, what to look at, and the way out
if it is stuck.
-}
stallLine :: UTCTime -> Stall -> Text
stallLine now stall = case stall.subject of
    ThisRun -> quiet "the run" <> " - check its workers; if stuck, state handover"
    Span role spanSeq -> quiet (roleText role <> " span " <> tshow spanSeq)
    Child run -> quiet ("child " <> runIdText run)
  where
    quiet subject = subject <> ": no events for " <> minutesSince now stall.quietSince

-- | The usage limit that stopped the lead's last turn, as @state next@ lists it ("State.Run.Wake").
limitLine :: UTCTime -> Text
limitLine at =
    "a usage limit stopped the lead at "
        <> timeText at
        <> "; go on with the step below"

-- | One line per open question, oldest first.
pendingLines :: RunState -> [Text]
pendingLines state = map line state.pending
  where
    line p =
        qidText p.asking.question.qid
            <> " "
            <> kindName p.asking.question.kind
            <> " "
            <> waiting p.waits
            <> " from "
            <> askerText p.asking.from
            <> ": "
            <> oneLineText p.asking.question.text
    waiting = \case
        ForTriage -> "to triage"
        ForAnswer -> "forwarded"
        ForLater why -> "parked (" <> oneLineText why <> ")"
    askerText = \case
        Itself -> "this run"
        Subagent (AgentRole role) -> role
        ChildRun run -> runIdText run

{- | Why a brief is not printed: the breakdown lacks the task, the plan
the slice or reviewer, the role runs no step so named, or none where the
run is. The last two give the steps the role runs.
-}
data BriefRefusal
    = NoTask TaskId
    | NoNode Fold.Refusal
    | NoSuchSection StateName [StateName]
    | NoStepHere [StateName]
    deriving stock (Eq, Show)

{- | The part of a role's brief named: the one renderer @state brief@,
@state brief --self@ and a worker's start share.
-}
briefPart ::
    Steps ->
    OpenGraph ->
    RunState ->
    -- | The worktree the run works at, where a child review run starts.
    AbsPath ->
    AgentRole ->
    BriefPart ->
    Either BriefRefusal Text
briefPart steps g state worktree agent = \case
    Whole task -> brief steps g state worktree agent task
    OfSlice slice -> sliceBrief steps g state agent slice
    OfReviewer slot -> reviewerBrief steps g state agent slot
    Section name -> Bifunctor.first (NoSuchSection name) (briefSection steps agent name)

{- | The @state brief@ line that prints this part of a role's brief, as a
refusal's @fix:@ names it.
-}
briefCommand :: AgentRole -> BriefPart -> Text
briefCommand agent part =
    "state brief " <> roleText agent <> case part of
        Whole task -> foldMap ((" --task " <>) . taskIdText) task
        OfSlice slice -> " --slice " <> sliceIdText slice
        OfReviewer slot -> " --reviewer " <> slotText slot
        Section name -> " --section " <> stateNameText name

{- | A role's brief skeleton: its 'stepBrief'; then the rule its hand-back
follows. A role that leads a flow, or runs the children of the run's fork
and leads their flow ('forkedFlowOf': a review-lead at a review fork or the
architect's review), a child run, gets its task's fields and the line that
starts its run under this one, on the task's flow: in the task's worktree
and notes dir when the breakdown names them, or a review run's in the
worktree this run works at. A task the breakdown lacks, or a step runner off
every step it runs, is refused.
-}
brief ::
    Steps ->
    OpenGraph ->
    RunState ->
    -- | The worktree the run works at, where a child review run starts.
    AbsPath ->
    AgentRole ->
    Maybe TaskId ->
    Either BriefRefusal Text
brief steps g state worktree agent task = case (leads agent <|> forkedFlowOf g state.at agent, task, fanAt state.at) of
    (Just flow, Nothing, Just _) -> Right (initLine state flow "<dir>" (Just "<id>"))
    -- At no fan-out the child takes no task: it names --parent alone.
    (Just flow, Nothing, Nothing) -> Right (untaskedBrief state worktree flow)
    (Just _, Just taskId, _) ->
        maybe
            (Left (NoTask taskId))
            (\holder -> Right (taskBrief state (fanIn state.fans holder.fan) holder.held))
            (taskHolder state taskId)
    (Nothing, _, _) ->
        maybe
            (Left (NoStepHere (map fst (runsOf steps agent))))
            Right
            (stepBrief steps g state agent)

{- | A slice worker's brief: the slice and its live version, which its
hand-back names on a @Brief:@ line, its worktree once the lead cut one, a fix
slice's problems, the slice's own brief, then the step's where the run is.
Refused for a slice the plan lacks.
-}
sliceBrief ::
    Steps ->
    OpenGraph ->
    RunState ->
    AgentRole ->
    SliceId ->
    Either BriefRefusal Text
sliceBrief steps g state agent slice =
    ( \found ->
        Text.unlines
            ( Slice.briefHead slice version
                <> map Work.worktreeLine (maybeToList (Slice.worktreeOf state.slices slice))
                <> fixesLine found.job
                <> [ "Hand back with the line `"
                        <> Slice.briefLine version
                        <> "`: it says which brief you built."
                   , ""
                   , nonBlankText found.brief
                   , ""
                   ]
            )
            <> fold (stepBrief steps g state agent)
    )
        <$> Bifunctor.first
            (NoNode . Fold.SliceRefused . Work.SpanGraph)
            (Work.known Slice.kind slice state.slices)
  where
    version = Slice.liveVersion state.slices slice
    fixesLine = \case
        Builds -> []
        Fixes problems -> ["Fixes: " <> Text.intercalate ", " (map problemText (toList problems))]

{- | A reviewer's brief for a reviewer of the plan: the @Reviewer:@ line its
spawn and hand-back hooks read, what it reviews, where it reads the diff,
a group's requirements file, the duties it carries for lanes the plan left
out ('Reviewer.duties'), its slot's packet, then the step's where the run is.
Whole without the lead's prompt. Refused for a reviewer the plan lacks.
-}
reviewerBrief ::
    Steps ->
    OpenGraph ->
    RunState ->
    AgentRole ->
    Slot ->
    Either BriefRefusal Text
reviewerBrief steps g state agent slot = do
    found <-
        Bifunctor.first
            (NoNode . Fold.ReviewerRefused . Reviewer.SpanRefused . Work.SpanGraph)
            (Work.known Reviewer.kind slot state.reviewers)
    packed <-
        Bifunctor.first (NoNode . Fold.ReviewRefused) (packet state.review slot)
    pure
        ( Text.unlines
            ( [ Reviewer.briefPrefix <> " " <> slotText slot
              , "Reviews: " <> originText found.reviewer
              ]
                <> diffLine (Log.diffOf state.review)
                <> requirementsLine slot.reviewer
                <> map
                    dutyLine
                    ( foldMap
                        (\tiered -> Reviewer.duties tiered.tier origin live slot)
                        state.tiered
                    )
                <> [""]
            )
            <> packed
            <> fold (stepBrief steps g state agent)
        )
  where
    live = Reviewer.liveSlots state.reviewers
    origin = Log.researchOrigin state.review
    diffLine = \case
        Just Log.Diff {base = Just base, headSha = Just head'} ->
            [ "The review directory `$D`: line 1 of what `ctx diff "
                <> branchText base
                <> " "
                <> shaText head'
                <> "` prints."
            ]
        _ -> []
    requirementsLine = \case
        GroupId _ ->
            [ "The requirements file: " <> Text.pack (requirementsPath state.start.notes)
            ]
        LaneId _ -> []
    dutyLine = \case
        Reviewer.RegressionsSteps ->
            "No regressions reviewer runs: also follow the Regressions steps in your instructions, those findings under `regressions`."
        Reviewer.RedFirstTest ->
            "No tests reviewer runs: also ask whether each bug fix comes with a test that was red before it."
        -- The categories follow Google's code review guide, "Complexity" and
        -- "Comments": https://google.github.io/eng-practices/review/reviewer/looking-for.html
        Reviewer.UnaskedScope ->
            "Unasked scope: open the plan file the `plan:` line at the head of the requirements file names, then read the goal and decisions under that line and every requirement in the file, not only yours. Then read the whole `$D/diff`. Raise a Minor finding for each hunk that no goal, decision, requirement or ruling asks for and that adds an extra feature or option, unneeded back-compat, dead code, handling of one odd case, or a comment that narrates the change. Name the hunk and say why. Never flag tests of in-scope code, a generalization the plan chose, or what the repo's rules require. These findings may pass your word cap."

{- | A brief for a child that takes no task, to fill in: the fields a task
would give it, the request in the user's words, the plan it carries out and
when it is done, then the line that starts its run under this one and, after
it, what that new run records as to Fuel. Unlike a task's child, nothing
records its Fuel line for it.
-}
untaskedBrief :: RunState -> AbsPath -> FlowName -> Text
untaskedBrief state worktree = \case
    ReviewFlow -> reviewBrief state worktree
    flow@EngineerFlow -> requestBrief state flow
    flow@TenXFlow -> requestBrief state flow
    flow@ArchitectFlow -> requestBrief state flow

{- | A child review run's brief: the parent's Fuel, and the line that starts
its run on the parent's PR, else its diff from the base: it reviews the
parent's requirements and hands back once. The line starts in the parent's
worktree, which it @cd@s to first: a lead run through @cd <wt> &&@, as a
10x's engineer, spawns its review-lead in the session's directory.
-}
reviewBrief :: RunState -> AbsPath -> Text
reviewBrief state worktree =
    Text.unlines
        [ "Fuel: " <> maybe "<low|balanced|max>" fuelLabel state.fuel
        , "It reviews the parent run's requirements (state requirements lists them) and hands back once."
        , ""
        , "cd "
            <> pathWord (absPathText worktree)
            <> " && "
            <> Text.stripEnd (initLine state ReviewFlow "<dir>" Nothing)
            <> " "
            <> maybe "--base <branch>" (("--pr " <>) . urlText) (Fold.recordedPr state)
        , fuelStep ReviewFlow
        ]

-- | A brief for a child engineer or 10x that takes no task.
requestBrief :: RunState -> FlowName -> Text
requestBrief state flow =
    Text.unlines
        [ "Fuel: <low|balanced|max>"
        , "Base: <branch>"
        , "Branch: <branch>"
        , ""
        , "## The user's words"
        , "<the request, verbatim>"
        , ""
        , "## Plan"
        , "<the confirmed ticket or plan>"
        , ""
        , "## Acceptance criteria"
        , "- <a check the result passes>"
        , ""
        ]
        <> initLine state flow "<dir>" Nothing
        <> fuelStep flow
        <> "\n"

{- | What a child run started by a brief's init line records as to Fuel. It
follows the init line, never precedes it: a literal reader ran a fuel.set
named above the line on the parent run, before the child's existed.
-}
fuelStep :: FlowName -> Text
fuelStep flow = case fixedFuel flow of
    Nothing ->
        "Once init succeeds, record the Fuel line in a new call: state record fuel.set <level>."
    Just fuel ->
        "Your run starts past fuel, at " <> fuelLabel fuel <> ": record no fuel.set."

{- | A step runner's brief where the run is: the section of the step
'roleStep' names; none where the role runs none.
-}
stepBrief :: Steps -> OpenGraph -> RunState -> AgentRole -> Maybe Text
stepBrief steps g state agent =
    roleStep steps g state agent
        >>= either (const Nothing) Just . briefSection steps agent

{- | The step a role runs where the run is: the step the run is at, else
the step whose spawn led there, as a researcher's leads back to the
gather's pick before it starts, else the step a worker of the role hands
back to there ('Handback.stepHere'), as an implementer's @implement_slice@
at the slices' await.
-}
roleStep :: Steps -> OpenGraph -> RunState -> AgentRole -> Maybe StateName
roleStep steps g state agent = find (`elem` map fst (runsOf steps agent)) (named <> worked)
  where
    worked =
        [ stepName s
        | Just (_, AnyStep _ (SomeStep s)) <- [Handback.stepHere steps g state agent]
        ]
    named = case state.at of
        At place ->
            place.name
                : [ from.name
                  | ((from, event), edge) <- Map.toList g.edges
                  , event.outcome == spawnedOutcome
                  , edge.to == state.at
                  ]
        Out -> []
        Exit -> []

{- | A child engineer's brief head: its task's fields, then the line that
starts its run under this one, on the task's flow: in the task's worktree and
notes dir when the breakdown names them. A task whose child run waits on its
lead ('Work.waiting') is rejoined, never started again: its worktree holds
that run, so a new run's init there is refused.
-}
taskBrief :: RunState -> TaskWork -> Task -> Text
taskBrief state fan found = case waitingChild of
    Just child -> rejoinBrief state.epics found child
    Nothing ->
        briefWith
            state.epics
            found
            ( initLine
                state
                found.flow
                ( maybe
                    "<dir>"
                    ( engineerNotes
                        (Task.rounds fan found.id)
                        (Work.tries Task.kind fan found.id)
                        found.branch
                    )
                    found.repo
                )
                (Just (taskIdText found.id))
            )
  where
    waitingChild =
        listToMaybe
            [ c.child.run
            | c <- Work.waiting Task.kind fan
            , ((.id) <$> Task.childTask fan c.child.run) == Just found.id
            ]

-- | The brief head that rejoins the task's child run where it stands, in the task's worktree.
rejoinBrief :: Map EpicName Epic -> Task -> RunId -> Text
rejoinBrief epics found child = briefWith epics found (resumeInit child <> "\n")

{- | The task's fields, then this init line, in the task's worktree when the
breakdown names one. The base names the epic's branch, the one the child's
PR targets: a child given @on_epic:<name>@ opened its PR on @main@.
-}
briefWith :: Map EpicName Epic -> Task -> Text -> Text
briefWith epics found taskInit =
    Text.unlines taskLines
        <> "\n"
        <> maybe
            ""
            (\path -> "cd " <> Text.pack (shellPathText path) <> " && ")
            found.worktree
        <> taskInit
  where
    taskLines =
        [ "Task: " <> taskIdText found.id
        , "Title: " <> nonBlankText found.title
        , "Fuel: " <> fuelLabel found.fuel
        , "Base: " <> baseBranchText epics found.base
        , "Branch: " <> branchText found.branch
        , "Depends on: " <> listed (map taskIdText found.deps)
        , "QA: " <> yesNo found.qa
        , "Heavy: " <> yesNo found.heavy
        , "Security-sensitive: " <> listed (map topicText (Set.toList found.security))
        ]
            <> case found.shape of
                OwnPr -> []
                RoundOn url -> ["Round on PR: " <> urlText url]
    listed = \case
        [] -> "none"
        items -> Text.intercalate ", " items
    yesNo = bool "no" "yes"

{- | A base as a brief names it: an epic's by its branch, which the epic
holds from its opening on, any other as 'baseText' spells it.
-}
baseBranchText :: Map EpicName Epic -> Base -> Text
baseBranchText epics base = case base of
    OnEpic name -> maybe (baseText base) (branchText . epicBranch) (Map.lookup name epics)
    OnDefault -> baseText base
    OnTask _ -> baseText base

-- | The line that starts a child run under this one: on this flow, in these notes, taking this task, if at a fan-out.
initLine :: RunState -> FlowName -> Text -> Maybe Text -> Text
initLine state flow notesText taskText =
    "state init --notes "
        <> notesText
        <> flowFlag
        <> " --parent "
        <> runIdText state.run
        <> foldMap (" --task " <>) taskText
        <> "\n"
  where
    -- The default flow is left out, so an engineer's line reads as it always has.
    flowFlag = maybe "" (" --flow " <>) (namedFlowText flow)

{- | The notes dir the engineer skill names for a task's run,
@/tmp/engineer-<owner>-<repo>-<slug>/@, the slug its branch with each
character but a 'slugChar' a @-@: a @/@, and whatever a shell would read.
The run of the task's nth round gets @-r<n>@, and a retry, a child beyond one
per round, @-t<n>@ for the nth child of the task (#429): an earlier run's dir
is finished. As the task's children only grow, each child's dir is fresh.
-}
engineerNotes :: Int -> Int -> Branch -> Repo -> Text
engineerNotes rounds tried branch repo =
    "/tmp/engineer-"
        <> repo.owner
        <> "-"
        <> repo.name
        <> "-"
        <> Text.map slug (branchText branch)
        <> roundSuffix
        <> trySuffix
        <> "/"
  where
    slug c = if slugChar c then c else '-'
    roundSuffix = if rounds > 0 then "-r" <> tshow rounds else ""
    trySuffix = if tried > rounds then "-t" <> tshow (tried + 1) else ""

{- | One section of a role's brief: the task text of the step named, then
the rules its hand-back follows; the role's step names when it runs no such step.
-}
briefSection :: Steps -> AgentRole -> StateName -> Either [StateName] Text
briefSection steps agent name = case filter ((== name) . fst) runs of
    [] -> Left (map fst runs)
    named -> Right (sections named <> rulesOf steps agent)
  where
    runs = runsOf steps agent

-- | Each step a role runs, by name, with its row.
runsOf :: Steps -> AgentRole -> [(StateName, Row)]
runsOf steps agent =
    [(stepName s, row steps s) | AnyStep _ (SomeStep s) <- stepsRunBy steps agent]

sections :: [(StateName, Row)] -> Text
sections steps =
    Text.concat
        ["## " <> stateNameText name <> "\n\n" <> r.task <> "\n\n" | (name, r) <- steps]

-- | The rules every step runner's hand-back follows: the token line, then its family's 'ruleOf'.
rulesOf :: Steps -> AgentRole -> Text
rulesOf steps agent = Render.handbackRule <> "\n" <> ruleOf (familyOf steps agent)

-- | The rule a family's hand-back follows: the stop rule, a fixer's with its Touches line, or a review-lead's plan-wrong line.
ruleOf :: AgentRole -> Text
ruleOf family
    | family
        `elem` [ Fan.implementer
               , refactorer
               , prDescriber
               , prVisualizer
               , prSimplifier
               , ciFixer
               ] =
        Render.stopRule
    | family == Fan.fixer = Render.stopRule <> Render.touchesRule
    | family == Fan.reviewLead = Render.planWrong
    | otherwise = ""

{- | How a spawned agent stands toward the run's spans as it starts: linked
to its span already (a resume, a teammate's message, or a spawn hook that
ran first), or unlinked, while other agents hold these spans.
-}
data Holding = Linked SpanId | Unlinked (Set SpanId)
    deriving stock (Eq, Show)

{- | A spawned worker's start at its run: told a lead's start at a fork of
child runs of the flow its role leads; its job, kept from its link or taken
as the one that fits ('Job.starting'); none, its span closed; or neither one
job nor a lead's start, as none or several fit.
-}
data WorkerBegin = LeadsFork | Keeps Job | Takes Job | SpanClosed | Unresolved
    deriving stock (Eq, Show)

{- | The open workers of the run as jobs ('Job.jobsOf'): a worker whose
brief names no node works the step its role runs where the run is.
-}
jobsAt :: Steps -> OpenGraph -> RunState -> [Job]
jobsAt steps g state = Job.jobsOf (roleStep steps g state) state.workers

{- | A spawned worker's start at the run its worktree holds: a worker
linked already keeps its span's job, never taking another; an unlinked one
takes the one open span of its role no other agent holds.
-}
workerBegin ::
    Steps -> OpenGraph -> RunState -> AgentRole -> Holding -> WorkerBegin
workerBegin steps g state role holding
    | isJust (forkedFlowOf g state.at role) = LeadsFork
    | otherwise = case holding of
        Linked spanId -> maybe SpanClosed Keeps (find ((== spanId) . (.spanId)) jobs)
        Unlinked held -> case Job.starting role held jobs of
            OneJob job -> Takes job
            NoJob -> Unresolved
            Jobs {} -> Unresolved
  where
    jobs = jobsAt steps g state

{- | What a hook tells as work begins (#403): a spawned lead and a lead
skill how its run starts. A step runner with no run in its worktree is told
nothing: its spawner's prompt is its brief. At a run, its one job's brief
('workerBegin'), or the line naming @state brief --self@ when no one job is
found or its brief passes 'contextCap'. A worker of a role whose run is at a
fork of child runs of that role's flow ('ChildRuns') is told the lead's
start: a review-lead at a review fork. Stated as facts, as imperative text
in a hook's context can read as an injected order.
-}
beginText ::
    Steps -> Maybe (OpenGraph, RunState, AbsPath, WorkerBegin) -> Begin -> Text
beginText steps run = \case
    SpawnedLead -> leadBegins
    SpawnedWorker _ -> case run of
        Nothing -> ""
        Just (g, state, worktree, begun) -> case begun of
            LeadsFork -> leadBegins
            Keeps job -> jobText g state worktree job
            Takes job -> jobText g state worktree job
            SpanClosed -> ""
            Unresolved -> selfLine
    TypedSkill _ _ -> skillBegins
    CalledSkill _ -> skillBegins
  where
    leadBegins =
        "state: this lead's run is driven by `state`. Its first command is the `state init` line in its prompt, as written; "
            <> "then `state next`, until it prints DONE.\n"
    skillBegins =
        "state: this skill begins with `state`: `state init ...`, then `state next`.\n"
    -- A job whose brief does not render, or names no part, leaves the spawner's prompt the brief.
    jobText g state worktree job = case briefPart steps g state worktree job.role <$> job.part of
        Just (Right text)
            | utf16Units text <= contextCap -> text
            | otherwise -> selfLine
        Just (Left _) -> ""
        Nothing -> ""

{- | The first call 'beginText' states, where it states one, as a dry run
holds a model's first call to it: a lead's and a lead skill's @state init@,
an unresolved worker's @state brief@. A worker's own job states none: its
brief is the prompt's, whose first step is its role's prose. A job's brief
past 'contextCap' gives 'selfLine' too, but its size is not known here: no
expectation for it.
-}
beginExpected :: Maybe WorkerBegin -> Begin -> Maybe Expected
beginExpected begun = \case
    SpawnedLead -> Just initRun
    SpawnedWorker _ -> case begun of
        Nothing -> Nothing
        Just LeadsFork -> Just initRun
        Just (Keeps _) -> Nothing
        Just (Takes _) -> Nothing
        Just SpanClosed -> Nothing
        Just Unresolved -> Just (RunsState "brief")
    TypedSkill _ _ -> Just initRun
    CalledSkill _ -> Just initRun
  where
    initRun = RunsState "init"

{- | The line a worker's start gives in place of a brief: where its brief
is printed.
-}
selfLine :: Text
selfLine =
    "state: this worker's brief is printed by `state brief --self`: "
        <> "with several open jobs, it lists a `state brief` line for each, and the id in the prompt names the one.\n"

{- | The most a hook's context may hold, in UTF-16 code units: past it,
Claude Code shows the model only a 2,000-character preview
(code.claude.com/docs/en/hooks#json-output). The docs say characters; the
client is JavaScript, whose string length counts UTF-16 units.
-}
contextCap :: Int
contextCap = 10000

-- | A text's length in UTF-16 code units: a character past the BMP takes two.
utf16Units :: Text -> Int
utf16Units = Text.foldl' (\n c -> n + if fromEnum c > 0xFFFF then 2 else 1) 0

{- | The flow the role leads, when the run is at a fork whose children it
runs: runs of that flow, or agents of its role, as the architect's
review-leads, each of which starts its run as the parent's direct child.
-}
forkedFlowOf :: OpenGraph -> Node -> AgentRole -> Maybe FlowName
forkedFlowOf g at agent =
    mfilter ((== agent) . runnerRole) (Fold.forkingRunner g at) *> ledBy agent

{- | An epic as a row: its name, repo, branch, stage and its final PR once
it has one, as the resume packet's @epics@ section lists it.
-}
epicRow :: EpicName -> Epic -> Text
epicRow name epic =
    Text.unwords
        ( [ epicNameText name
          , repoText (epicRepo epic)
          , branchText (epicBranch epic)
          , stageName epic
          ]
            <> foldMap (pure . urlText) (epicPr epic)
        )
