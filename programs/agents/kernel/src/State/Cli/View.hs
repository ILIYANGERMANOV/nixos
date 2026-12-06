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
    brief,
    briefSection,
    taskBrief,
    rejoinBrief,
    sliceBrief,
    briefOf,
    beginText,
    forkedFlowOf,
    cardLines,
    minutesSince,
    stallLine,
    limitLine,
    epicRow,
) where

import Control.Applicative ((<|>))
import Control.Monad (mfilter)
import Data.Bifunctor qualified as Bifunctor
import Data.Bool (bool)
import Data.Foldable (toList)
import Data.List.NonEmpty (NonEmpty (..))
import Data.Map.Strict (Map)
import Data.Map.Strict qualified as Map
import Data.Maybe (isJust, listToMaybe)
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
import State.Cli.Command (pathWord, resumeInit)
import State.Cli.Render qualified as Render
import State.FlowName (FlowName (..), fixedFuel, namedFlowText)
import State.Protocol.Advice (
    factLines,
    missedHandback,
    missedStepSpawn,
    nothingRead,
    taskLine,
 )
import State.Protocol.Hook (
    Begin (..),
    HookName (HandbackHook, SpawnHook),
    beside,
    hookName,
    opensChild,
 )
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
import State.Run.Card (Card (..), Standing (..))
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
    Note (..),
    Repo (..),
    RunId,
    RunLabel,
    Shape (..),
    Slice (..),
    Start (..),
    Task (..),
    TaskId,
    labelsOf,
    roleText,
    runFlowName,
    runIdText,
    runLabelText,
    taskNoText,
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
    gapTextText,
    severityText,
 )
import State.Run.Id (SliceId, eventRefText, numberedText)
import State.Run.Observation (observationLine)
import State.Run.SelfResume (selfResumeLine)
import State.Run.Stall (Stall (..), Subject (..))
import State.Run.Work (Breakdown (..), ChildRun (child), Work (..), asWork)
import State.Run.Work qualified as Work
import State.Run.Work.Reviewer qualified as Reviewer
import State.Run.Work.Slice qualified as Slice
import State.Run.Work.Task (TaskWork)
import State.Run.Work.Task qualified as Task
import State.Show (timeText, tshow)
import State.Step.Artifact (
    EpicName,
    baseText,
    epicNameText,
    nonBlankText,
    shellPathText,
    slugChar,
 )
import State.Step.Catalog (AnyStep (..))
import State.Table (Row (..), Steps, agentRoles, row, stepsRunBy)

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
            <> [ "refused: " <> note.message <> "; fix: " <> note.fix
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
            <> section "hooks:" (hookLines steps g)
  where
    linkLine = \case
        InFan (Tasked task) -> ["task: " <> taskIdText task]
        InFan Untasked -> ["untasked: the parent handed on its request whole"]
        Direct -> []

-- | Each live reviewer of the run, as 'Reviewer.reviewerLine' tells it: none before one is planted.
reviewerLines :: RunState -> [Text]
reviewerLines state =
    map
        (Reviewer.reviewerLine state.reviewers)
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

-- | A gap's kind, severity and quoted text: how @show@ and @resume@ list it.
gapHeadline :: Gap -> Text
gapHeadline gap =
    Text.unwords
        [ gapKindText gap.kind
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
last line names the commands that record a missed line by hand.
-}
hookLines :: Steps -> OpenGraph -> [Text]
hookLines steps g = case hooked of
    [] -> []
    _ ->
        hooked
            <> [ "best effort: "
                    <> missedStepSpawn id
                    <> "; "
                    <> missedHandback id "<role>"
               ]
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

{- | A request's resume card at this time: where it stands, what was
decided in it and what it still asks.
-}
cardLines :: UTCTime -> Card -> [Text]
cardLines now card =
    headline
        : [ "  decided " <> qidText qid <> " - " <> replyText kind reply
          | (qid, kind, reply) <- card.decisions
          ]
            <> [ "  open "
                    <> qidText q.qid
                    <> " "
                    <> kindName q.kind
                    <> ": "
                    <> oneLineText q.text
               | q <- card.open
               ]
  where
    headline = case card.standing of
        InFocus -> taskNoText card.task <> " in focus at " <> stateNameText card.node
        Paused at summary ->
            taskNoText card.task
                <> " paused "
                <> minutesSince now at
                <> " at "
                <> stateNameText card.node
                <> ": "
                <> oneLineText summary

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

{- | A role's brief skeleton: its 'stepBrief'; then the rule its hand-back
follows. A role that leads a flow, or runs the children of the run's fork
and leads their flow ('forkedFlowOf': a review-lead at a review fork or the
architect's review), a child run, gets its task's fields and the line that
starts its run under this one, on the task's flow: in the task's worktree
and notes dir when the breakdown names them, or a review run's in the
worktree this run works at; a task the breakdown lacks is returned as the
failure.
-}
brief ::
    Steps ->
    OpenGraph ->
    RunState ->
    -- | The worktree the run works at, where a child review run starts.
    AbsPath ->
    AgentRole ->
    Maybe TaskId ->
    Either TaskId Text
brief steps g state worktree agent task = case (leads agent <|> forkedFlowOf g state.at agent, task, fanAt state.at) of
    (Just flow, Nothing, Just _) -> Right (initLine state flow "<dir>" (Just "<id>"))
    -- At no fan-out the child takes no task: it names --parent alone.
    (Just flow, Nothing, Nothing) -> Right (untaskedBrief state worktree flow)
    (Just _, Just taskId, _) ->
        maybe
            (Left taskId)
            (\holder -> Right (taskBrief state (fanIn state.fans holder.fan) holder.held))
            (taskHolder state taskId)
    (Nothing, _, _) -> Right (stepBrief steps g state.at agent)

{- | An implementer's brief for a slice: the slice and its live version,
which its hand-back names on a @Brief:@ line, the slice's own brief, then
the step's. Refused for a slice the plan lacks.
-}
sliceBrief ::
    Steps ->
    OpenGraph ->
    RunState ->
    AgentRole ->
    SliceId ->
    Either Fold.Refusal Text
sliceBrief steps g state agent slice =
    ( \found ->
        Text.unlines
            ( Slice.briefHead slice version
                <> [ "Hand back with the line `"
                        <> Slice.briefLine version
                        <> "`: it says which brief you built."
                   , ""
                   , nonBlankText found.brief
                   , ""
                   ]
            )
            <> stepBrief steps g state.at agent
    )
        <$> Bifunctor.first
            (Fold.SliceRefused . Work.SpanGraph)
            (Work.known Slice.kind slice state.slices)
  where
    version = Slice.liveVersion state.slices slice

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
    flow@ChiefFlow -> requestBrief state flow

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

{- | A step runner's brief where the run is: the task text of the step the
run is at, else of the step whose spawn led there, as a researcher's leads
back to the gather's pick before it starts; else, where the role runs
neither, of each step it runs.
-}
stepBrief :: Steps -> OpenGraph -> Node -> AgentRole -> Text
stepBrief steps g at agent = case briefHere steps g at agent of
    [] -> briefOf steps agent
    here : _ -> here

-- | The brief sections of the steps 'stepBrief' tries, in its order.
briefHere :: Steps -> OpenGraph -> Node -> AgentRole -> [Text]
briefHere steps g at agent =
    [text | name <- named, Right text <- [briefSection steps agent name]]
  where
    named = case at of
        At place ->
            place.name
                : [ from.name
                  | ((from, event), edge) <- Map.toList g.edges
                  , event.outcome == spawnedOutcome
                  , edge.to == at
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
    Just child -> rejoinBrief found child
    Nothing ->
        briefWith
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
rejoinBrief :: Task -> RunId -> Text
rejoinBrief found child = briefWith found (resumeInit child <> "\n")

-- | The task's fields, then this init line, in the task's worktree when the breakdown names one.
briefWith :: Task -> Text -> Text
briefWith found taskInit =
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
        , "Base: " <> baseText found.base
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
    named -> Right (sections named <> rulesOf agent)
  where
    runs = runsOf steps agent

{- | A role's brief wherever a run is: the task text of each step it runs,
then the rules its hand-back follows. 'brief' gives it at a step the role
does not run.
-}
briefOf :: Steps -> AgentRole -> Text
briefOf steps agent = case runsOf steps agent of
    [] -> ""
    runs -> sections runs <> rulesOf agent

-- | Each step a role runs, by name, with its row.
runsOf :: Steps -> AgentRole -> [(StateName, Row)]
runsOf steps agent =
    [(stepName s, row steps s) | AnyStep _ (SomeStep s) <- stepsRunBy steps agent]

sections :: [(StateName, Row)] -> Text
sections steps =
    Text.concat
        ["## " <> stateNameText name <> "\n\n" <> r.task <> "\n\n" | (name, r) <- steps]

-- | The rules every step runner's hand-back follows: the token line, then its role's 'ruleOf'.
rulesOf :: AgentRole -> Text
rulesOf agent = Render.handbackRule <> "\n" <> ruleOf agent

-- | The rule a role's hand-back follows: the stop rule, a fixer's with its Touches line, or a review-lead's plan-wrong line.
ruleOf :: AgentRole -> Text
ruleOf (AgentRole role)
    | role `elem` ["implementer", "refactorer"] = Render.stopRule
    | role == "fixer" = Render.stopRule <> Render.touchesRule
    | role == "review-lead" = Render.planWrong
    | otherwise = ""

{- | What a hook tells as work begins (#403): a spawned lead and a lead
skill how its run starts, a step runner its brief: at the worktree's run,
when read, its 'stepBrief', none for one spawned beside at no step it runs.
The hook names a role a worker when the role leads no flow ('leads'), so a
worker of a role whose run is at a fork of child runs of that role's flow
('ChildRuns') is told the lead's start: a review-lead at a review fork.
Stated as facts, as imperative text in a hook's context can read as an
injected order.
-}
beginText :: Steps -> Maybe (OpenGraph, RunState) -> Begin -> Text
beginText steps run = \case
    SpawnedLead -> leadBegins
    SpawnedWorker role -> case run of
        Nothing -> briefOf steps role
        Just (g, state)
            | isJust (forkedFlowOf g state.at role) -> leadBegins
            | otherwise -> case briefHere steps g state.at role of
                here : _ -> here
                -- Spawned beside the advice, as a review-lead's reviewer: its
                -- spawner's prompt is its brief, no step's of the run.
                []
                    | role `elem` beside -> ""
                    | otherwise -> briefOf steps role
    TypedSkill _ _ -> skillBegins
    CalledSkill _ -> skillBegins
  where
    leadBegins =
        "state: this lead's run is driven by `state`. Its first command is the `state init` line in its prompt, as written; "
            <> "then `state next`, until it prints DONE.\n"
    skillBegins =
        "state: this skill begins with `state`: `state init ...`, then `state next`.\n"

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
