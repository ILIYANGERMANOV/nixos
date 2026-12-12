{- | @state resume@'s packet (#552's Appendix B section E, tiered by #651):
what a fresh agent needs to take a run up again. Core is printed in full:
every kernel fact, then the core notes and files. Every useful item is one
line with its cost and the command that loads it; the archive is a count.
A pure function of the run's log, so the same log prints the same bytes,
and the log cut at @--until k@ prints the packet as it was after line @k@.

Each kernel fact is one function of the 'Input', in the order 'kernelFacts'
lists: a new one is one more entry there. The items and their costs are
"State.Cli.Packet"'s index.
-}
module State.Cli.Resume (
    Input (..),
    coreFiles,
    ContextCall (..),
    contextCalls,
    contextObserved,
    itemLoad,
    loadedItems,
    packet,
    tieredIndex,
    Missing (..),
    missingOf,
    missingFix,
    plannedScope,
) where

import Data.Aeson (Value (String))
import Data.Foldable (toList)
import Data.List (find, nubBy, sortOn)
import Data.List.NonEmpty (NonEmpty (..))
import Data.List.NonEmpty qualified as NonEmpty
import Data.Map.Strict (Map)
import Data.Map.Strict qualified as Map
import Data.Maybe (fromMaybe, listToMaybe, mapMaybe)
import Data.Text (Text)
import Data.Text qualified as Text
import Data.Text.Encoding (decodeUtf8Lenient)
import Numeric.Natural (Natural)
import State.Artifact (
    Artifact (..),
    Blob (..),
    FileArtifact (..),
    FileRef (..),
    absPathText,
    fileKindText,
    snapshotted,
    uriText,
    urlKindText,
 )
import State.Artifact qualified as Artifact
import State.Category.Flow (roleText)
import State.Category.Fuel (fuelName)
import State.Category.Step (SomeOutcome (..), stateNameText)
import State.Cli.Command (
    Command (HandOver, InitResume, Resume, ShowArtifact, Sql),
    pathWord,
    reopenInit,
    resumeInit,
 )
import State.Cli.Packet (
    Cost (..),
    Digest (..),
    Freshness (..),
    Item (..),
    ItemRef (..),
    Note (..),
    Span (..),
    big,
    bigCutoff,
    coreBudget,
    coreTokens,
    costTokens,
    digestLabel,
    itemSeq,
    lastMaybe,
    overBudget,
    tokensText,
 )
import State.Cli.Packet qualified as Packet
import State.Cli.Route qualified as Route
import State.Cli.View (
    answerLine,
    epicRow,
    gapHeadline,
    labelled,
    pendingLines,
    section,
 )
import State.Protocol.Hook (Called (..), Claim (..), latestClaim)
import State.Run.Ask (
    Principal (..),
    Question (..),
    kindName,
    oneLineText,
    qidText,
    rulingLine,
 )
import State.Run.Codec (
    eventType,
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
    SpanId (..),
    SpanStart (..),
    Start (..),
    Stop (..),
    Task (..),
    TaskState (Parked),
    TokenWord (..),
    artifactsOf,
    placeOf,
    runFlowName,
    runIdText,
    runLabelText,
    spansOf,
    verbatimText,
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
import State.Run.Observation (Observation (..), observationType)
import State.Run.SelfResume (Tokens (..))
import State.Run.Stopgap (Stopgap (..), StopgapAt (..), stopgapKeyText)
import State.Run.Tier (Tier (..), tierFlag, tierPriority, tierText)
import State.Run.Work (
    Breakdown (..),
    ChildRun (..),
    Work (..),
    asWork,
    latest,
 )
import State.Run.Work qualified as Work
import State.Run.Work.Task (TaskWork, childTaskId, pullRequest)
import State.Run.Work.Task qualified as Task
import State.Show (jsonText, sqlLoad, sqlText, timeText, tshow)
import State.Step.Artifact (baseText, epicNameText, nonBlankText)
import State.Step.Catalog (AnyOutcome (..), Layer (..))
import State.Step.Plan (Outcome (..))
import State.Table (Steps)
import System.FilePath (takeFileName)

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
    , bodies :: Map Natural Blob
    -- ^ The stored bytes of each core file, by its seq: what core prints in full.
    , logBytes :: Natural
    -- ^ The bytes @state dump@ prints of the log: what the archive costs to load.
    }

{- | The core files whose stored bytes the packet prints in full, by seq:
the shell loads their bytes into 'bodies'.
-}
coreFiles :: RunState -> NonEmpty Envelope -> [(Natural, FileArtifact)]
coreFiles state logged =
    [ (n, file)
    | item <- Packet.index state.tiers (fst (unvoided (toList logged)))
    , item.tier == Core
    , FileItem n file <- [item.ref]
    , snapshotted file.kind file.ref.size
    ]

-- | What a lead's tool call may tell of its context, read off the call alone.
data ContextCall = HandoverCall | ResumeCall | LoadCall
    deriving stock (Eq, Show)

{- | What this call may tell ('contextObserved'): none for most calls, so
the hook reads no log for them.
-}
contextCalls :: Steps -> Called -> [ContextCall]
contextCalls steps = \case
    CalledRead _ -> [LoadCall]
    CalledShell command ->
        concat
            [ [HandoverCall | HandOver {} <- [c]]
                <> [ResumeCall | InitResume {} <- [c]]
                <> [ResumeCall | Resume {} <- [c]]
                <> [LoadCall | ShowArtifact _ <- [c]]
                <> [LoadCall | Sql _ <- [c]]
            | c <- stateCalls steps command
            ]
    CalledTool _ -> []

{- | What a lead's tool call at this context size tells of its run, from the
run's kept lines: the context it handed over at, its successor's when it
took the run up, and the indexed items it loaded.

Both are told only to the session whose claim of the run is the latest.
The handover's is logged once after a @handed_over@ since that claim, so a
refused handover logs nothing, nor a predecessor's handover read as the
caller's. A resume's is logged once after the claim: the size at session
start, before the packet lands, as the call that prints it was sent
without it.
-}
contextObserved ::
    Steps ->
    Maybe SessionId ->
    RunState ->
    [Envelope] ->
    Called ->
    Tokens ->
    [Observation]
contextObserved steps session state logged called tokens =
    [ HandoverContext tokens
    | HandoverCall `elem` calls
    , claim <- own
    , Just handedOver <-
        [ lastMaybe
            [ line.seq
            | line <- logged
            , line.seq > claim.seq
            , HandedOver _ <- [line.event]
            ]
        ]
    , noneSince handedOver (HandoverContext tokens)
    ]
        <> [ ResumeContext tokens
           | ResumeCall `elem` calls
           , claim <- own
           , noneSince claim.seq (ResumeContext tokens)
           ]
        <> [ ItemLoaded (itemSeq item.ref) cost
           | LoadCall `elem` calls
           , item <- loadedItems steps state.run (Packet.index state.tiers logged) called
           , Sized cost <- [item.cost]
           ]
  where
    calls = contextCalls steps called
    own = [claim | Just claim <- [latestClaim logged], Just claim.session == session]
    -- No observation of this one's type was logged after this seq.
    noneSince from seen =
        null
            [ ()
            | line <- logged
            , line.seq > from
            , Observed other <- [line.event]
            , observationType other == observationType seen
            ]

{- | The indexed items a tool's call loaded, matched against the command the
packet prints for each ('itemLoad'), both parsed as a shell runs them: a
@state sql@ of the very query or a @state artifact show@ of the very seq. A
read of a file item's path loads it too, its bytes stored or not. A core
item is in the packet already and a URL has no cost: neither is a load. A
query written any other way, or a path through @..@ or a symlink, misses.
-}
loadedItems :: Steps -> RunId -> [Item] -> Called -> [Item]
loadedItems steps run items called =
    [ item
    | item <- items
    , item.tier /= Core
    , case called of
        CalledRead path -> path `elem` [file.ref.path | FileItem _ file <- [item.ref]]
        CalledShell command ->
            let (queries, shown) = loads (itemLoad run item.ref)
                (calledQueries, calledShown) = loads command
             in any (`elem` calledQueries) queries || any (`elem` calledShown) shown
        CalledTool _ -> False
    , Sized _ <- [item.cost]
    ]
  where
    -- The queries and the artifacts a command's @state@ calls load.
    loads command =
        let parsed = stateCalls steps command
         in ([q | Sql q <- parsed], [ref | ShowArtifact ref <- parsed])

-- | The @state@ calls of a shell command that parse, in order.
stateCalls :: Steps -> Text -> [Command]
stateCalls steps command = [c | (_, _, c, _) <- Route.stateCommands steps Nothing command]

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
before it has none yet.
-}
missingOf :: (Foldable t) => RunState -> t Envelope -> [Missing]
missingOf state logged =
    userStarted state.start.principal [NoGoal | Nothing <- [goalOf state]]
        <> [NoPlan path | not planFiled, Just path <- [latestPlan lines']]
  where
    lines' = fst (unvoided (toList logged))
    planFiled =
        not
            ( null
                [ ()
                | (_, File file) <- artifactsOf lines'
                , Artifact.Plan <- [file.kind]
                ]
            )

{- | What a run asked for, as a child review holds the diff to it: its
latest plan's path, its goal and its decisions. None for a run with no
plan: an engineer run's review always follows its plan step.
-}
plannedScope :: (Foldable t) => RunState -> t Envelope -> [Text]
plannedScope state logged = case latestPlan lines' of
    Just path ->
        ("plan: " <> Text.pack path)
            : foldMap (block "goal:" . verbatimText . snd) (goalOf state)
                <> decisions state lines'
    Nothing -> []
  where
    lines' = fst (unvoided (toList logged))

-- | The path of the latest plan these lines took: the plan step's outcome names it.
latestPlan :: [Envelope] -> Maybe FilePath
latestPlan lines' =
    listToMaybe
        ( reverse
            [path | line <- lines', Took _ o <- [line.event], Just path <- [planPath o]]
        )

-- | The plan's path a step outcome names: only the plan step's does.
planPath :: AnyOutcome -> Maybe FilePath
planPath (AnyOutcome l (SomeOutcome _ _ o)) = case l of
    PlanLayer -> case o of
        PlanDone path -> Just path
        SimplifyPlanDone -> Nothing
        GeneralizePlanDone -> Nothing
        StandardsPlanDone -> Nothing
        AlignPlanDone -> Nothing
        PresentDone -> Nothing
        ConfirmConfirmed -> Nothing
        ConfirmAdjusted -> Nothing
        ConfirmQuestions -> Nothing
        AdoptDone -> Nothing
        AdjustDone _ -> Nothing
    GatherLayer -> Nothing
    BuildLayer -> Nothing
    ReviewLayer -> Nothing
    ReviewRunLayer -> Nothing
    ShipLayer -> Nothing
    TicketLayer -> Nothing
    FanLayer -> Nothing
    PickLayer -> Nothing
    FuelLayer -> Nothing

-- | The command that fills what the packet lacks.
missingFix :: Missing -> Text
missingFix = \case
    NoGoal -> "state record instructed goal '<the user's request, word for word>'"
    NoPlan path ->
        "state artifact "
            <> pathWord path
            <> " --kind "
            <> fileKindText Artifact.Plan
            <> " "
            <> tierFlag Core

{- | The packet's lines, as @state resume@ prints them: the line the context
size prints under, who and where the run is, then each tier, most important
first, then the rule for loading them.
-}
packet :: Input -> Text
packet input =
    Text.unlines
        ( "Your context size prints right below this packet."
            : header input
                <> takeOver input
                <> tieredIndex input
                <> loadingRule (coreTokens (factsTokens input) (itemsOf input))
        )

{- | The packet's tiers, most important first: core in full, each useful item
a line, the archive a count. What a context handover shows before it is
taken, so the leaving agent retiers what its successor would load.
-}
tieredIndex :: Input -> [Text]
tieredIndex input =
    coreTier input items (factsOf input) (factsTokens input)
        <> usefulTier input items
        <> archiveTier input items
  where
    items = itemsOf input

-- | The run's items, tiered ("State.Cli.Packet").
itemsOf :: Input -> [Item]
itemsOf input = Packet.index input.state.tiers (kept input)

-- | The kernel's facts, the first of core.
factsOf :: Input -> [Text]
factsOf input = concatMap ($ input) kernelFacts

factsTokens :: Input -> Tokens
factsTokens = Packet.textCost . Text.unlines . factsOf

{- | The kernel's facts, core by kind, what a fresh agent acts on first:
what the user asked, what the last agent handed over and what happened
since, where the run works, then the decisions and what is still open. An
empty one prints nothing.
-}
kernelFacts :: [Input -> [Text]]
kernelFacts =
    [ goal
    , instructions
    , handover
    , sinceHandover
    , place
    , owed
    , epics
    , tasks
    , heldWakes
    , openQuestions
    , \input -> decisions input.state (kept input)
    , openWorkers
    , openGaps
    , stopgaps
    , labels
    , childRuns
    , sessions
    , liveState
    ]

{- | Core, in full: the kernel facts, then each core item, then, past the
soft budget, the items to demote, each with the command that does.
-}
coreTier :: Input -> [Item] -> [Text] -> Tokens -> [Text]
coreTier input items facts factsCost =
    [ ""
    , tierTitle Core
        <> ": printed below, "
        <> tokensText (coreTokens factsCost items)
        <> " tok"
    ]
        <> facts
        <> concatMap (coreItem input) [item | item <- items, item.tier == Core]
        <> case overBudget factsCost items of
            [] -> []
            demoted ->
                ( "core is over its soft budget of "
                    <> tokensText coreBudget
                    <> " tok. Demote what you do not need now:"
                )
                    : map
                        ("  " <>)
                        ( table
                            [ [ itemName item.ref
                              , costText item.cost
                              , "state retier "
                                    <> tshow (itemSeq item.ref)
                                    <> " "
                                    <> tierFlag Useful
                              ]
                            | item <- demoted
                            ]
                        )

{- | A core item in full: a note's text, a file's stored bytes, a URL. A file
whose bytes the run never stored prints its line and the command that loads it.
Its digests follow, a line each.
-}
coreItem :: Input -> Item -> [Text]
coreItem input item = coreBody input item <> table (map (digestRow input) item.digests)

coreBody :: Input -> Item -> [Text]
coreBody input item = case item.ref of
    NoteItem n note ->
        block
            ( "note "
                <> quoted note.topic
                <> bigMark item.cost
                <> " "
                <> here input n
                <> ":"
            )
            note.text
    FileItem n file -> case Map.lookup n input.bodies of
        Just (Blob bytes) ->
            block
                ( Text.unwords
                    [ fileKindText file.kind
                    , here input n
                    , Text.pack (absPathText file.ref.path) <> bigMark item.cost
                    , costText item.cost
                    , "tok:"
                    ]
                )
                (decodeUtf8Lenient bytes)
        Nothing -> table [itemRow input item]
    UrlItem n kind uri -> [Text.unwords [urlKindText kind, here input n, uriText uri]]
    SpanItem _ -> table [itemRow input item]

{- | Each useful item, one line each, with its cost and the command that
loads it, and its digests indented under it.
-}
usefulTier :: Input -> [Item] -> [Text]
usefulTier input items = case concat
    [ itemRow input item : map (digestRow input) item.digests
    | item <- items
    , item.tier == Useful
    ] of
    [] -> ["", tierTitle Useful <> ": none"]
    rows -> "" : (tierTitle Useful <> ": load on demand") : map ("  " <>) (table rows)

{- | The archive: how many items and log lines, what they cost and the one
command that loads the log. Archived notes and spans are in the log; an
archived file's bytes are not, so its cost adds to the log's. An archived
item's digests count as items too.
-}
archiveTier :: Input -> [Item] -> [Text]
archiveTier input items =
    [ ""
    , tierTitle Archive
        <> ": "
        <> tshow (length archived + length digests)
        <> " items and "
        <> tshow (length input.logged)
        <> " events, "
        <> tokensText
            ( Tokens
                ( logCost
                    + sum [costTokens i.cost | i <- archived, FileItem {} <- [i.ref]]
                    + sum [(Packet.fileCost d.file).tokenCount | d <- digests]
                )
            )
        <> " tok"
    , "  state dump " <> runIdText input.state.run
    ]
  where
    archived = [item | item <- items, item.tier == Archive]
    digests = concatMap (.digests) archived
    logCost = (Packet.cost input.logBytes).tokenCount

-- | How to load the tiers, with this run's core cost, budget and BIG cutoff.
loadingRule :: Tokens -> [Text]
loadingRule core =
    [ ""
    , "How to load:"
    , "- Read every core item now: "
        <> tokensText core
        <> " tok, against a soft budget of "
        <> tokensText coreBudget
        <> " tok."
    , "- Load a useful item when your task touches its topic."
    , "- BIG = over "
        <> tokensText bigCutoff
        <> " tok: read its digest, or have a researcher make one"
    , "  and register it with `state artifact <path> --kind "
        <> fileKindText Artifact.Research
        <> " --label "
        <> runLabelText digestLabel
        <> " --from <seq> "
        <> tierFlag Useful
        <> "`."
    ]

-- | A tier's section title, with its weight.
tierTitle :: Tier -> Text
tierTitle tier = tierText tier <> " [" <> tierPriority tier <> "]"

-- | An item's line: its name, BIG when it is, its cost and the command that loads it.
itemRow :: Input -> Item -> [Text]
itemRow input item =
    [ itemName item.ref <> bigMark item.cost
    , costText item.cost
    , itemLoad input.state.run item.ref
    ]

{- | A digest's line under its item: BIG when it is, stale when its source
has a newer snapshot.
-}
digestRow :: Input -> Digest -> [Text]
digestRow input d =
    [ "  "
        <> runLabelText digestLabel
        <> bigMark (Sized tokens)
        <> case d.freshness of
            Fresh -> ""
            Stale -> "  stale"
    , tokensText tokens
    , fileLoad input.state.run d.seq d.file
    ]
  where
    tokens = Packet.fileCost d.file

-- | The mark after a name that costs over 'bigCutoff', else nothing.
bigMark :: Cost -> Text
bigMark = \case
    Sized tokens | big tokens -> "  BIG"
    Sized _ -> ""
    Unsized -> ""

-- | What an item is, in a few words.
itemName :: ItemRef -> Text
itemName = \case
    NoteItem _ note -> "note " <> quoted note.topic
    FileItem _ file -> Text.pack (takeFileName (absPathText file.ref.path))
    UrlItem _ kind _ -> urlKindText kind
    SpanItem s -> "span " <> roleText s.role <> " " <> tshow s.spanId.spanSeq

{- | The command that loads an item: a file whose bytes the run never stored
is read at its path, a URL fetched.
-}
itemLoad :: RunId -> ItemRef -> Text
itemLoad runId = \case
    NoteItem n _ ->
        sqlLoad
            ("select text from notes where run_id = " <> run <> " and id = " <> tshow n)
    FileItem n file -> fileLoad runId n file
    UrlItem _ _ uri -> uriText uri
    SpanItem s ->
        sqlLoad
            ( "select brief, handback from spans where run_id = "
                <> run
                <> " and id = "
                <> tshow s.spanId.spanSeq
            )
  where
    run = sqlText (runIdText runId)

-- | The command that loads a file: its stored bytes, else its path.
fileLoad :: RunId -> Natural -> FileArtifact -> Text
fileLoad runId n file
    | snapshotted file.kind file.ref.size =
        "state artifact show " <> numberedText runId n
    | otherwise = "read " <> pathWord (absPathText file.ref.path)

costText :: Cost -> Text
costText = \case
    Sized tokens -> tokensText tokens
    Unsized -> "-"

quoted :: Text -> Text
quoted = jsonText . String

-- | The run, its role (the flow it leads), where it stands and its Fuel.
header :: Input -> [Text]
header input =
    [ "resume run "
        <> runIdText input.state.run
        <> " ("
        <> flowText (runFlowName input.state.start.flow)
        <> "), "
        <> standingText (standingOf input.state)
        <> " at "
        <> stateNameText (askedAt input.state)
        <> ", fuel "
        <> fuelName (fuelOf input.state)
    ]

-- | Where a run stands, as the header names it.
standingText :: Standing -> Text
standingText = \case
    RunActive -> "active"
    RunStopped _ -> "stopped"
    RunFinished -> "finished"

{- | The run's goal in the user's words, or its spawner's brief, in full: a
spawned lead's bind logs that brief as its goal. With none, the command that
logs it.
-}
goal :: Input -> [Text]
goal input = case goalOf input.state of
    Just (_, text) -> block "goal:" (verbatimText text)
    Nothing -> ["goal: none - log it: " <> missingFix NoGoal]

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

-- | Where the run works: its worktree and repo, its PR and its notes dir.
place :: Input -> [Text]
place input =
    section
        "where:"
        [ "worktree: "
            <> Text.pack (absPathText worktree)
            <> "   repo: "
            <> maybe "none" repoText repo
        , "pr: " <> maybe "none yet" urlText (recordedPr input.state)
        , "notes dir: " <> Text.pack input.state.start.notes
        ]
  where
    (worktree, repo) = placeOf input.state.start (kept input)

{- | How a fresh session takes an active run over, from any worktree: only
init binds a session. A stopped run is reopened first, saying why; a
finished one takes no one over.
-}
takeOver :: Input -> [Text]
takeOver input = case standingOf input.state of
    RunActive ->
        [ "take over: "
            <> resumeInit run
            <> "   (takes run "
            <> runIdText run
            <> " over, binds this session)"
        ]
    RunStopped _ ->
        [ "reopen: "
            <> reopenInit run "\"<why>\""
            <> "   (takes stopped run "
            <> runIdText run
            <> " over where it stopped, binds this session)"
        ]
    RunFinished -> []
  where
    run = input.state.run

-- | The latest handover: why, its summary and its next steps, in full.
handover :: Input -> [Text]
handover input = case lastHandover input of
    Nothing -> []
    Just (n, handedOver) ->
        block
            ( "handover "
                <> here input n
                <> " ("
                <> handoverReasonText handedOver.reason
                <> "):"
            )
            (verbatimText handedOver.summary)
            <> ( "next:"
                    : zipWith
                        (\i step -> "  " <> tshow i <> ". " <> verbatimText step)
                        [1 :: Int ..]
                        (toList handedOver.next)
               )

{- | What moved the run after its latest handover, oldest first: each step
taken, each override and each question asked since and still open, the newest
'sinceCap' of them. Printed at all, it marks the handover's next steps stale.
-}
sinceHandover :: Input -> [Text]
sinceHandover input = case lastHandover input of
    Nothing -> []
    Just (n, _) ->
        section
            ( "since the handover ("
                <> tshow (length (moved n))
                <> ", its next steps may be stale):"
            )
            (newestOnes ("state dump " <> runIdText input.state.run) (moved n))
  where
    moved n = concatMap movedBy [line | line <- kept input, line.seq > n]
    movedBy line =
        map
            (\what -> here input line.seq <> " " <> what)
            ( [eventType line.event | Took {} <- [line.event]]
                <> [ "overridden to " <> stateNameText to <> ": " <> why
                   | Overridden to why <- [line.event]
                   ]
                <> [ "asked "
                        <> kindName asking.question.kind
                        <> ": "
                        <> oneLineText asking.question.text
                   | Asked asking _ <- [line.event]
                   , asking.question.qid `elem` [p.asking.question.qid | p <- input.state.pending]
                   ]
            )

-- | The items only a run the user started owes or lacks: none in any other run.
userStarted :: Principal -> [a] -> [a]
userStarted = \case
    ByUser _ -> id
    ByRole {} -> const []
    ByCaller _ -> const []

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
            principal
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
                principal
                ( capped
                    "state pending"
                    [ "- answer " <> qidText p.asking.question.qid
                    | p <- reverse input.state.pending
                    , ForAnswer <- [p.waits]
                    ]
                )
        )
  where
    principal = input.state.start.principal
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
                        : map (taskRow fan) (Work.nodesOf Task.kind fan)
                    )
                )
        | current <- fans input
        , (title, fan) <-
            map ((replacedTitle,) . asWork) current.replaced <> [(currentTitle, current)]
        , Just listed <- [fan.breakdown]
        ]
  where
    currentTitle n = "tasks (breakdown " <> here input n <> ", in breakdown order):"
    replacedTitle n = "tasks (breakdown " <> here input n <> ", replaced by a later one):"

{- | A task's row. Its status is Appendix B section F's: a task an agent
took is running until a @task@ event moves it, and planned again once a
restart leaves it no child run.
-}
taskRow :: TaskWork -> Task -> [Text]
taskRow fan task =
    [ taskIdText task.id
    , status
    , if atWork then "yes" else "no"
    , baseText task.base
    , maybe "-" urlText (pullRequest fan task.id)
    , -- A short sha, as git abbreviates one.
      maybe "-" (Text.take 7 . shaText) (Map.lookup task.id fan.notes.heads)
    , maybe "-" (runIdText . (.child.run)) (lastMaybe children)
    ]
        <> extra
  where
    atWork = task.id `elem` fan.atWork
    children = Work.childrenOf Task.kind fan task.id
    (status, extra) = case (Work.statusOf fan task.id, null children && not atWork) of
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
        , (task, url) <- fan.notes.held
        ]

openQuestions :: Input -> [Text]
openQuestions input =
    section
        ("open questions (" <> tshow (length open) <> "):")
        (capped "state pending" (reverse open))
  where
    open = pendingLines input.state

{- | Every ruling of the run and every answer that came down, in full,
oldest first, so the decisions the later ones build on lead: each at the
latest line that decided it.
-}
decisions :: RunState -> [Envelope] -> [Text]
decisions state kept' =
    section
        ("decisions (" <> tshow (length decided) <> ", oldest first):")
        decided
  where
    decided =
        reverse
            ( mapMaybe
                (`Map.lookup` lines')
                (dedupe (reverse (concatMap decidedBy kept')))
            )
    lines' =
        Map.fromList
            ( [(ruling.qid, rulingLine ruling) | ruling <- state.rulings]
                <> [(answer.about.qid, answerLine answer) | answer <- state.answers]
            )
    decidedBy line =
        [qid | RuledOn qid _ <- [line.event]]
            <> [qid | Answered qid _ _ <- [line.event]]
    -- The same answer logged again is no news: the newest line names it.
    dedupe = foldr (\qid rest -> qid : filter (/= qid) rest) []

{- | Each subagent the run spawned that has not ended: its span, role and
the first line of its brief.
-}
openWorkers :: Input -> [Text]
openWorkers input =
    section
        ("open workers (" <> tshow (length open) <> "):")
        [ here input spanId.spanSeq
            <> " "
            <> roleText started.role
            <> " - "
            <> firstLine started.brief
        | (spanId, started) <- open
        ]
  where
    open =
        [ (spanId, started)
        | (spanId, started) <- spansOf (kept input)
        , spanId `notElem` ended
        ]
    ended = [spanId | line <- kept input, SpanEnded spanId _ _ _ <- [line.event]]
    firstLine =
        fromMaybe "" . find (not . Text.null . Text.strip) . Text.lines

{- | The gaps still open, a fix proposed counting as open: each blocker in
full, oldest first and once per text, then a count of the rest. The header
counts them all, and the blockers among them.
-}
openGaps :: Input -> [Text]
openGaps input =
    section
        ( "open gaps ("
            <> tshow (length open)
            <> ", "
            <> tshow (length blockers)
            <> " blocker):"
        )
        ( [ here input n <> " " <> gapHeadline gap
          | (n, gap) <- nubOn (gapHeadline . snd) blockers
          ]
            <> [ "... " <> tshow rest <> " more, none a blocker: state show"
               | let rest = length open - length blockers
               , rest > 0
               ]
        )
  where
    open = [(n, tracked.gap) | (n, tracked) <- input.state.gaps, isOpen tracked.status]
    blockers = sortOn fst [(n, gap) | (n, gap) <- open, gap.severity == Blocker]
    nubOn f = nubBy (\a b -> f a == f b)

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

-- | Every child run of the run's fan-outs, with its notes dir and the command that resumes it.
childRuns :: Input -> [Text]
childRuns input =
    section
        "child runs:"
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
        Just (Finished _ _) -> ("finished", word ReadyWord)
        Just (AsksUp _) -> ("active", word NeedsDecisionWord)
        Just (Awaits _ _) -> ("active", word AwaitWord)
        Just (Ended stop) -> ("stopped", word (fst (stopToken stop.reason)))
    word = tokenWordName

-- | Each harness session, as @v_sessions@ has it: from its first line in the run to its last.
sessions :: Input -> [Text]
sessions input =
    section
        "sessions:"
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

-- | CI and mergeable state are live GitHub reads: the run's own PR's commands.
liveState :: Input -> [Text]
liveState input = case recordedPr input.state of
    Nothing -> []
    Just url ->
        [ "live state (not in the log): gh pr checks "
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

fans :: Input -> [TaskWork]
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

{- | The newest 'sinceCap' of these items, oldest first as given, after how
many earlier ones there are and the command that lists them all.
-}
newestOnes :: Text -> [Text] -> [Text]
newestOnes load items = case splitAt (length items - sinceCap) items of
    ([], latest') -> latest'
    (earlier, latest') -> ("... " <> tshow (length earlier) <> " earlier: " <> load) : latest'

-- | The lines since a handover the packet prints.
sinceCap :: Int
sinceCap = 15

{- | A titled text in full: on the title's line when it is one line, else
each of its lines indented under the title.
-}
block :: Text -> Text -> [Text]
block title text = case Text.lines text of
    [one] -> [title <> " " <> one]
    many -> title : map (\line -> if Text.null line then line else "  " <> line) many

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
