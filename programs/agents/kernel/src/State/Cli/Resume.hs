{- | @state resume@'s packet (#552's Appendix B section E): what a fresh
agent needs to take a run up again, key facts inline and large content as a
reference with the command that loads it. A pure function of the run's log,
so the same log prints the same bytes, and the log cut at @--until k@ prints
the packet as it was after line @k@.

Each section is one function of the 'Input', in the order Appendix E prints
them: a section a later slice adds is one more entry in 'sections'.
-}
module State.Cli.Resume (
    Input (..),
    packet,
    Missing (..),
    missingOf,
    missingFix,
) where

import Data.Aeson (Value (String))
import Data.Foldable (toList)
import Data.List (sortOn)
import Data.List.NonEmpty (NonEmpty (..))
import Data.List.NonEmpty qualified as NonEmpty
import Data.Map.Strict (Map)
import Data.Map.Strict qualified as Map
import Data.Maybe (fromMaybe, listToMaybe, mapMaybe)
import Data.Ord (Down (..))
import Data.Text (Text)
import Data.Text qualified as Text
import Numeric.Natural (Natural)
import State.Artifact (
    Artifact (..),
    FileArtifact (..),
    FileRef (..),
    Size (..),
    absPathText,
    digestText,
    fileKindText,
    newest,
    snapshotted,
    uriText,
    urlKindText,
 )
import State.Artifact qualified as Artifact
import State.Category.Fuel (fuelName)
import State.Category.Step (SomeOutcome (..), stateNameText)
import State.Cli.Command (pathWord, resumeInit)
import State.Cli.View (
    answerLine,
    epicRow,
    gapHeadline,
    labelled,
    pendingLines,
    section,
 )
import State.Run.Ask (Principal (..), Question (..), qidText, rulingLine)
import State.Run.Codec (
    flowText,
    handoverReasonText,
    instructionKindText,
    repoText,
    shaText,
    stopToken,
    taskIdText,
    taskStateKind,
    tokenWordName,
    urlText,
 )
import State.Run.Epic (Epic (..), ReadyEpic (..), stageName)
import State.Run.Event (
    Asking (..),
    Child (..),
    ChildTask (..),
    Envelope (..),
    Event (..),
    Handover (..),
    Harness (..),
    Instruction (..),
    Need (..),
    RunId,
    Said (..),
    Session (..),
    SessionId (..),
    Start (..),
    Stop (..),
    Task (..),
    TaskState (Parked),
    TokenWord (..),
    artifactsOf,
    placeOf,
    runIdText,
    runLabelText,
    spansOf,
    verbatimText,
 )
import State.Run.Fan (
    Breakdown (..),
    ChildRun (..),
    Fan (..),
    asFan,
    childTaskId,
    latest,
    pullRequest,
 )
import State.Run.Fold (
    Answer (..),
    Pending (..),
    RunState (..),
    Standing (..),
    Waits (..),
    askedAt,
    fuelOf,
    goalOf,
    recordedPr,
    standingOf,
    unvoided,
 )
import State.Run.Gap (
    Gap (..),
    Severity (Blocker),
    Tracked (..),
    isOpen,
 )
import State.Run.IJson (ijsonValue)
import State.Run.Id (TaskRef (..), numberedText)
import State.Run.Stopgap (Stopgap (..), StopgapAt (..), stopgapKeyText)
import State.Show (jsonText, timeText, tshow)
import State.Step.Artifact (baseText, epicNameText, nonBlankText)
import State.Step.Catalog (AnyOutcome (..), Layer (..))
import State.Step.Plan (Outcome (..))

{- | A run's log as the packet reads it. The shell cuts the log at
@--until@ before it replays it, so this one log feeds every section.
-}
data Input = Input
    { state :: RunState
    -- ^ The run, replayed over 'logged'.
    , logged :: NonEmpty Envelope
    -- ^ The run's log, voids and the lines they name still in.
    , notesDirs :: Map RunId FilePath
    -- ^ Each child run's notes dir, from its own first line.
    }

{- | What a handover's packet lacks for a fresh agent to go on, each filled
by the command 'missingFix' names.
-}
data Missing
    = {- | The run's goal: it logged no instructed goal, and the user started
      it, so no spawner's brief stands for one.
      -}
      NoGoal
    | -- | The plan the run's @plan.done@ named at this path, which it registered as no file.
      NoPlan FilePath
    deriving stock (Eq, Show)

{- | What the run's packet lacks, goal first. A plan is due once the run took
its plan step's outcome ('PlanDone'), which names the plan's path: a run
before it has none yet, and one whose plan came another way (a chief's
plan URL) has no plan file to register.
-}
missingOf :: (Foldable t) => RunState -> t Envelope -> [Missing]
missingOf state logged =
    [NoGoal | Nothing <- [goalOf state], ByUser _ <- [state.start.principal]]
        <> [NoPlan path | not planFiled, Just path <- [planned]]
  where
    lines' = fst (unvoided (toList logged))
    planned =
        listToMaybe
            ( reverse
                [path | line <- lines', Took _ o <- [line.event], Just path <- [planPath o]]
            )
    planFiled =
        not
            ( null
                [ ()
                | (_, File file) <- artifactsOf lines'
                , Artifact.Plan <- [file.kind]
                ]
            )

-- | The plan's path a step outcome names: only the plan step's does.
planPath :: AnyOutcome -> Maybe FilePath
planPath (AnyOutcome l (SomeOutcome _ _ o)) = case l of
    PlanLayer -> case o of
        PlanDone path -> Just path
        SimplifyPlanDone -> Nothing
        StandardsPlanDone -> Nothing
        AlignPlanDone -> Nothing
        PresentDone -> Nothing
        ConfirmConfirmed -> Nothing
        ConfirmAdjusted -> Nothing
        ConfirmQuestions -> Nothing
        AdjustDone _ -> Nothing
    GatherLayer -> Nothing
    BuildLayer -> Nothing
    ReviewLayer -> Nothing
    ShipLayer -> Nothing
    TicketLayer -> Nothing
    RequestLayer -> Nothing
    FanLayer -> Nothing
    PickLayer -> Nothing
    FuelLayer -> Nothing

-- | The command that fills what the packet lacks.
missingFix :: Missing -> Text
missingFix = \case
    NoGoal -> "state record instructed goal '<the user's request, word for word>'"
    NoPlan path ->
        "state artifact " <> pathWord path <> " --kind " <> fileKindText Artifact.Plan

-- | The packet's lines, as @state resume@ prints them.
packet :: Input -> Text
packet input = Text.unlines (concatMap ($ input) sections)

-- | The packet's sections in Appendix E's order; an empty one prints nothing.
sections :: [Input -> [Text]]
sections =
    [ header
    , goal
    , instructions
    , place
    , pr
    , takeOver
    , next
    , owed
    , epics
    , tasks
    , heldWakes
    , openQuestions
    , decisions
    , openGaps
    , notesByTopic
    , labels
    , stopgaps
    , \input ->
        ""
            : "context map (load on demand, or in a subagent):"
            : concatMap ($ input) contextMap
    , liveState
    ]

-- | The context map's parts, in Appendix E's order: each lists every item, uncapped.
contextMap :: [Input -> [Text]]
contextMap = [files, urls, childRuns, sessions, spans, rawLog]

header :: Input -> [Text]
header input =
    [ "resume run "
        <> runIdText input.state.run
        <> " ("
        <> flowText input.state.start.flow
        <> "), "
        <> standingText (standingOf input.state)
        <> " at "
        <> stateNameText (askedAt input.state)
        <> ": "
        <> tshow (length (sessionsOf input))
        <> " sessions, "
        <> tshow (length (kept input))
        <> " events, "
        <> case lastHandover input of
            Just (n, handover) ->
                "last handover "
                    <> here input n
                    <> " ("
                    <> handoverReasonText handover.reason
                    <> ")"
            Nothing -> "no handover yet"
    ]

-- | Where a run stands, as the header names it.
standingText :: Standing -> Text
standingText = \case
    RunActive -> "active"
    RunStopped _ -> "stopped"
    RunFinished -> "finished"

goal :: Input -> [Text]
goal input = ["goal: " <> verbatimText text | Just (_, text) <- [goalOf input.state]]

{- | The user's instructions in force, newest first, each in the user's own
words, by the bare seq @--replaces@ takes. The goal the goal line shows is
left out; an older goal still in force keeps its line and seq.
-}
instructions :: Input -> [Text]
instructions input =
    section
        ("instructions (" <> tshow (length active) <> ", newest first):")
        [ Text.unwords
            [ tshow n
            , instructionKindText instruction.kind
            , jsonText (String (verbatimText instruction.text))
            ]
        | (n, instruction) <- active
        ]
  where
    active =
        [ (n, instruction)
        | (n, instruction) <- Map.toDescList input.state.instructions
        , Just n /= fmap fst (goalOf input.state)
        ]

place :: Input -> [Text]
place input =
    [ "worktree: "
        <> Text.pack (absPathText worktree)
        <> "   repo: "
        <> maybe "none" repoText repo
        <> "   fuel: "
        <> fuelName (fuelOf input.state)
    ]
  where
    (worktree, repo) = placeOf input.state.start (kept input)

pr :: Input -> [Text]
pr input =
    [ "pr: "
        <> maybe "none yet" urlText (recordedPr input.state)
        <> "   notes dir: "
        <> Text.pack input.state.start.notes
    ]

{- | How a fresh session takes an active run over, from any worktree: only
init binds a session. A run that ended takes no one over.
-}
takeOver :: Input -> [Text]
takeOver input = case standingOf input.state of
    RunActive ->
        [ "take over: "
            <> resumeInit input.state.run
            <> "   (takes run "
            <> runIdText input.state.run
            <> " over in this worktree, binds this session)"
        ]
    RunStopped _ -> []
    RunFinished -> []

-- | The next steps the latest handover named.
next :: Input -> [Text]
next input = case lastHandover input of
    Nothing -> []
    Just (n, handover) ->
        ("next (handover " <> here input n <> "):")
            : zipWith
                (\i step -> "  " <> tshow i <> ". " <> step)
                [1 :: Int ..]
                (toList handover.next)

{- | What the user owes the run: each epic's final PR to merge, then what
the user must do by hand, oldest first, then each forwarded question's
answer. Epics and answers wait on the user only in a run the user started;
a need waits on the user in any run.
-}
owed :: Input -> [Text]
owed input =
    section
        "owed to the user:"
        ( userStarted
            [ "- merge epic "
                <> epicNameText name
                <> " ("
                <> stageName epic
                <> ", "
                <> urlText ready.pr
                <> ")"
            | (name, epic@(Ready ready)) <- Map.toList input.state.epics
            ]
            <> map (uncurry needLine) (Map.toList input.state.needs)
            <> userStarted
                ( capped
                    "state pending"
                    [ "- answer " <> qidText p.asking.question.qid
                    | p <- reverse input.state.pending
                    , ForAnswer <- [p.waits]
                    ]
                )
        )
  where
    userStarted items = case input.state.start.principal of
        ByUser _ -> items
        ByRole {} -> []
        ByCaller _ -> []
    needLine n need =
        Text.unwords
            ( ["- do", here input n, jsonText (String (nonBlankText need.text))]
                <> [ "blocks "
                        <> Text.intercalate "," (map (taskIdText . (.task)) (toList need.blocks))
                   | not (null need.blocks)
                   ]
                <> ["at " <> uriText url | Just url <- [need.url]]
            )

-- | The run's epics by name, each at its stage.
epics :: Input -> [Text]
epics input =
    section
        "epics:"
        [epicRow name epic | (name, epic) <- Map.toList input.state.epics]

{- | The tasks of each fan-out's breakdown, in its order, with the columns
the fold knows: first those of each breakdown a later one replaced, as
they stood then.
-}
tasks :: Input -> [Text]
tasks input =
    concat
        [ title listed.seq
            : map
                ("  " <>)
                ( table
                    ( ["id", "status", "at_work", "base", "pr", "head", "child run"]
                        : map (taskRow fan) (toList listed.tasks)
                    )
                )
        | current <- fans input
        , (title, fan) <-
            map ((replacedTitle,) . asFan) current.replaced <> [(currentTitle, current)]
        , Just listed <- [fan.breakdown]
        ]
  where
    currentTitle n = "tasks (breakdown " <> here input n <> ", in breakdown order):"
    replacedTitle n = "tasks (breakdown " <> here input n <> ", replaced by a later one):"

{- | A task's row. Its status is Appendix B section F's: a task an agent
took is running until a @task@ event moves it, and planned again once a
restart leaves it no child run.
-}
taskRow :: Fan -> Task -> [Text]
taskRow fan task =
    [ taskIdText task.id
    , status
    , if atWork then "yes" else "no"
    , baseText task.base
    , maybe "-" urlText (pullRequest fan task.id)
    , -- A short sha, as git abbreviates one.
      maybe "-" (Text.take 7 . shaText) (Map.lookup task.id fan.heads)
    , maybe "-" (runIdText . (.child.run)) (lastMaybe children)
    ]
        <> extra
  where
    atWork = task.id `elem` fan.atWork
    children = [c | c <- fan.children, childTaskId c.child == Tasked task.id]
    (status, extra) = case (Map.lookup task.id fan.moves, null children && not atWork) of
        (Just moved@(Parked why _), _) -> (taskStateKind moved, ["reason: " <> why])
        (Just moved, _) -> (taskStateKind moved, [])
        (Nothing, True) ->
            ( "planned"
            , ["after " <> Text.unwords (map taskIdText task.deps) | not (null task.deps)]
            )
        (Nothing, False) -> ("running", [])

heldWakes :: Input -> [Text]
heldWakes input =
    section
        ("held wakes (" <> tshow (length held) <> "):")
        (capped ("state dump " <> runIdText input.state.run) (reverse held))
  where
    held =
        [ taskIdText task <> " " <> urlText url
        | fan <- fans input
        , (task, url) <- fan.held
        ]

openQuestions :: Input -> [Text]
openQuestions input =
    section
        ("open questions (" <> tshow (length open) <> "):")
        (capped "state pending" (reverse open))
  where
    open = pendingLines input.state

-- | The run's rulings and the answers that came down, newest first, by the line that decided each.
decisions :: Input -> [Text]
decisions input =
    section
        ("decisions (" <> tshow (length decided) <> ", newest first):")
        (capped "state show" decided)
  where
    decided =
        mapMaybe
            (`Map.lookup` lines')
            (dedupe (reverse (concatMap decidedBy (kept input))))
    lines' =
        Map.fromList
            ( [(ruling.qid, rulingLine ruling) | ruling <- input.state.rulings]
                <> [(answer.about.qid, answerLine answer) | answer <- input.state.answers]
            )
    decidedBy line =
        [qid | RuledOn qid _ <- [line.event]]
            <> [qid | Answered qid _ _ <- [line.event]]
    -- The same answer logged again is no news: the newest line names it.
    dedupe = foldr (\qid rest -> qid : filter (/= qid) rest) []

{- | The gaps still open, a fix proposed counting as open: blockers first,
then slowdowns, then papercuts, each oldest first. The header counts them
all, and the blockers among them.
-}
openGaps :: Input -> [Text]
openGaps input =
    section
        ( "open gaps ("
            <> tshow (length open)
            <> ", "
            <> tshow (length [() | (_, gap) <- open, gap.severity == Blocker])
            <> " blocker):"
        )
        ( capped
            "state show"
            [ here input n <> " " <> gapHeadline gap
            | (n, gap) <- open
            ]
        )
  where
    open =
        sortOn
            (\(n, gap) -> (gap.severity, n))
            [(n, tracked.gap) | (n, tracked) <- input.state.gaps, isOpen tracked.status]

{- | Each stopgap in force, its line, scope, key, value and reason inline:
what an agent recorded when no typed command fit, and when and why, so a
stale one shows. Nothing the kernel decides reads them.
-}
stopgaps :: Input -> [Text]
stopgaps input =
    section
        ( "stopgaps ("
            <> tshow (Map.size input.state.stopgaps)
            <> ", never read by the kernel):"
        )
        [ Text.unwords
            [ here input stopgap.seq
            , maybe "run" (taskIdText . (.task)) at.scope
            , stopgapKeyText at.key
            , jsonText (ijsonValue stopgap.value)
            , "-"
            , nonBlankText stopgap.reason
            ]
        | (at, stopgap) <- Map.toList input.state.stopgaps
        ]

-- | Each topic's count of notes and its newest, newest topic first, with the command that loads its texts.
notesByTopic :: Input -> [Text]
notesByTopic input = case topics of
    [] -> []
    _ ->
        ( "notes by topic: "
            <> Text.intercalate
                ", "
                [ topic <> " " <> tshow count <> " (last " <> here input n <> ")"
                | (topic, count, n) <- topics
                ]
        )
            : [ "  load: "
                    <> sqlLoad
                        ( "select text from notes where run_id = '"
                            <> runIdText input.state.run
                            <> "' and topic = "
                            <> sqlText topic
                        )
              | (topic, _, _) <- topics
              ]
  where
    topics =
        sortOn
            (\(_, _, n) -> Down n)
            [ (topic, length ns, maximum ns)
            | (topic, ns) <-
                Map.toList
                    ( Map.fromListWith
                        (<>)
                        [(topic, line.seq :| []) | line <- kept input, Noted topic _ _ <- [line.event]]
                    )
            ]

-- | Each label's count of lines and its newest, by label, with the command that loads its lines.
labels :: Input -> [Text]
labels input = case Map.toList (labelled (kept input)) of
    [] -> []
    byLabel ->
        ( "labels: "
            <> Text.intercalate
                ", "
                [ runLabelText label
                    <> " "
                    <> tshow (length seqs)
                    <> " (last "
                    <> here input (NonEmpty.last seqs)
                    <> ")"
                | (label, seqs) <- byLabel
                ]
        )
            : [ "  load: "
                    <> sqlLoad
                        ( "select seq, type, data from events where run_id = "
                            <> run
                            <> " and seq in (select event_seq from labels where run_id = "
                            <> run
                            <> " and label = "
                            <> sqlText (runLabelText label)
                            <> ") order by seq"
                        )
              | (label, _) <- byLabel
              ]
  where
    run = sqlText (runIdText input.state.run)

-- | The newest snapshot of each file the run registered, oldest first, with the count of older ones.
files :: Input -> [Text]
files input =
    subsection
        "files"
        (concatMap fileLines (sortOn fst (Map.elems (newest registered))))
  where
    registered = artifactsOf (kept input)
    fileLines (n, file) =
        Text.unwords
            [ fileKindText file.kind
            , here input n
            , Text.pack (absPathText file.ref.path)
            , digestText file.ref.sha256
            , tshow file.ref.size.bytes
            , "bytes"
            , if stored file then "stored" else "path only"
            ]
            : ["  load: state artifact show " <> here input n | stored file]
                <> [ "  older: "
                        <> tshow older
                        <> "  load: "
                        <> sqlLoad
                            ( "select id, sha256, size_bytes from artifacts where run_id = '"
                                <> runIdText input.state.run
                                <> "' and path = "
                                <> sqlText (Text.pack (absPathText file.ref.path))
                                <> " order by id"
                            )
                   | let older = length [() | (_, File f) <- registered, f.ref.path == file.ref.path] - 1
                   , older > 0
                   ]
    stored file = snapshotted file.kind file.ref.size

urls :: Input -> [Text]
urls input =
    subsection
        "urls"
        [ Text.unwords [urlKindText kind, here input n, uriText uri]
        | (n, Url kind uri) <- artifactsOf (kept input)
        ]

-- | Every child run of the run's fan-outs, with its notes dir and the command that resumes it.
childRuns :: Input -> [Text]
childRuns input =
    subsection
        "child runs"
        ( concat
            [ [ Text.unwords
                    [ runIdText childRun.child.run
                    , case childTaskId childRun.child of
                        Tasked task -> taskIdText task
                        Untasked -> "-"
                    , standing
                    , token
                    , "notes dir"
                    , maybe "-" Text.pack (Map.lookup childRun.child.run input.notesDirs)
                    ]
              , "  load: state resume " <> runIdText childRun.child.run
              ]
            | fan <- fans input
            , childRun <- fan.children
            , let (standing, token) = said (latest childRun)
            ]
        )
  where
    said = \case
        Nothing -> ("active", "-")
        Just (Finished _) -> ("finished", word ReadyWord)
        Just (AsksUp _) -> ("active", word NeedsDecisionWord)
        Just (Awaits _ _) -> ("active", word AwaitWord)
        Just (Ended stop) -> ("stopped", Text.toLower (fst (stopToken stop.reason)))
    word = tokenWordName

-- | Each harness session, as @v_sessions@ has it: from its first line in the run to its last.
sessions :: Input -> [Text]
sessions input =
    subsection
        "sessions"
        [ Text.unwords
            [ sid
            , maybe "-" (\s -> let Harness name = s.harness in name) started
            , timeText (minimum (fmap (.ts) lines'))
            , "to"
            , timeText (maximum (fmap (.ts) lines'))
            , "transcript"
            , maybe "-" (Text.pack . absPathText) ((.transcript) =<< started)
            ]
        | (SessionId sid, lines') <- sessionsOf input
        , let started = lastMaybe [s | line <- toList lines', SessionStarted s <- [line.event]]
        ]

-- | How many spans the run started, and the SQL that loads their briefs and hand-backs: too long to print.
spans :: Input -> [Text]
spans input = case spansOf (kept input) of
    [] -> []
    started ->
        [ "  spans: " <> tshow (length started) <> " (briefs and hand-backs)"
        , "    load: "
            <> sqlLoad
                ( "select id, agent_role, handback_token, brief, handback from spans where run_id = '"
                    <> runIdText input.state.run
                    <> "'"
                )
        ]

rawLog :: Input -> [Text]
rawLog input = ["  raw log: state dump " <> runIdText input.state.run]

-- | CI and mergeable state are live GitHub reads: the run's own PR's commands.
liveState :: Input -> [Text]
liveState input = case recordedPr input.state of
    Nothing -> []
    Just url ->
        [ ""
        , "live state (not in the log): gh pr checks "
            <> urlText url
            <> "; gh pr view "
            <> urlText url
            <> " --json mergeable"
        ]

-- | The lines replay keeps: every fact of the packet reads these alone.
kept :: Input -> [Envelope]
kept input = fst (unvoided (toList input.logged))

-- | A line of this run, as @<run>:<seq>@.
here :: Input -> Natural -> Text
here input = numberedText input.state.run

fans :: Input -> [Fan]
fans input = Map.elems input.state.fans

lastHandover :: Input -> Maybe (Natural, Handover)
lastHandover input = lastMaybe [(line.seq, h) | line <- kept input, HandedOver h <- [line.event]]

-- | The run's lines of each session, in the order each session first wrote one.
sessionsOf :: Input -> [(SessionId, NonEmpty Envelope)]
sessionsOf input = grouped [(sid, line) | line <- kept input, Just sid <- [line.session]]
  where
    grouped = \case
        [] -> []
        (sid, line) : rest ->
            (sid, line :| [other | (s, other) <- rest, s == sid])
                : grouped [p | p@(s, _) <- rest, s /= sid]

{- | At most 'cap' items, newest first as given, then how many more and the
command that lists them all (Appendix E's inline caps).
-}
capped :: Text -> [Text] -> [Text]
capped load items = case drop cap items of
    [] -> items
    rest -> take cap items <> ["... " <> tshow (length rest) <> " more: " <> load]

-- | Ten items of a capped section (ruling a4057991:1).
cap :: Int
cap = 10

-- | A part of the context map, its items under it; none when it has none.
subsection :: Text -> [Text] -> [Text]
subsection title = map ("  " <>) . section title

{- | Columns padded to their widest cell, two spaces apart; a row's cells
past the header's columns trail it unpadded.
-}
table :: [[Text]] -> [Text]
table rows =
    [ Text.stripEnd
        (Text.intercalate "  " (zipWith pad widths row <> drop (length widths) row))
    | row <- rows
    ]
  where
    widths =
        [ maximum (map (Text.length . cell i) rows)
        | i <- [0 .. length (concat (take 1 rows)) - 1]
        ]
    cell i row = fromMaybe "" (lookup i (zip [0 ..] row))
    pad width = Text.justifyLeft width ' '

{- | @state sql "<query>"@, quoted for a POSIX shell's double quotes: the
query's own quotes stay SQL's single ones.
-}
sqlLoad :: Text -> Text
sqlLoad query = "state sql \"" <> Text.concatMap escape query <> "\""
  where
    escape c
        | c `elem` ['"', '\\', '$', '`'] = Text.pack ['\\', c]
        | otherwise = Text.singleton c

-- | A SQL string literal: single quotes, one doubled inside.
sqlText :: Text -> Text
sqlText raw = "'" <> Text.replace "'" "''" raw <> "'"

lastMaybe :: [a] -> Maybe a
lastMaybe = listToMaybe . reverse
