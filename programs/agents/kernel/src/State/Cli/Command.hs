{-# LANGUAGE PatternSynonyms #-}

{- | The @state@ command line (#360's CLI contract): argv parsed into a
'Command' before any effect, the usage text generated from the same tables,
and every failure in the shape the session analyzer (@programs/agents/analyze/analyze.py@) parses:
@state <sub>: what - why@, then @fix: <command>@.
-}
module State.Cli.Command (
    Command (..),
    noReviewedHead,
    NextFormat (..),
    WakeStep (..),
    Until (seq),
    RunCommand (..),
    Retrying (..),
    Location (..),
    locationOf,
    BriefPart (..),
    Worked (..),
    Review (..),
    InitArgs (..),
    Origin (..),
    defaultFlow,
    Raise (..),
    Block (..),
    Failure (.., Failure),
    Exit (..),
    Usage (..),
    argvText,
    parseCommand,
    parseHook,
    optparseText,
    failureText,
    initFix,
    pathWord,
    resumeInit,
    reopenInit,
    rerunWith,
    initLineOf,
    reviewInitFix,
    untargetedReview,
    CommandRefusal (..),
    hatchOf,
    refusedNote,
    noteLines,
    explainRefusal,
    outsideRunTree,
    sqlRefused,
    refusalCode,
    explain,
    unknownEvent,
    anyEvent,
    openQid,
    notOpenYet,
    retryOf,
    reopenedAlready,
    answeredQid,
    notStarted,
    help,
    roleFamilies,
) where

import Control.Applicative (many, optional, some, (<**>), (<|>))
import Data.Bifunctor (first)
import Data.ByteString (ByteString)
import Data.Foldable (toList)
import Data.List.NonEmpty (NonEmpty (..), nonEmpty)
import Data.List.NonEmpty qualified as NonEmpty
import Data.Maybe (fromMaybe, isJust, listToMaybe, maybeToList)
import Data.Set (Set)
import Data.Set qualified as Set
import Data.Text (Text)
import Data.Text qualified as Text
import Data.Text.Encoding (decodeUtf8')
import Data.Version (showVersion)
import Numeric.Natural (Natural)
import Options.Applicative (ParserInfo)
import Options.Applicative qualified as Optparse
import Options.Applicative.Help.Pretty (fillSep, hang, pretty, vsep)
import Options.Applicative.NonEmpty (some1)
import Paths_state (version)
import State.Artifact (
    AbsPath,
    FileKind,
    Uri,
    UrlKind,
    absPath,
    absPathText,
    fileKindText,
    parseUri,
    uriRule,
    uriText,
    urlKindText,
 )
import State.Category.Flow (
    Name,
    ScopePath,
    nameText,
    namedState,
    qualify,
    qualifyEvent,
    qualifyText,
    unqualify,
 )
import State.Category.Fuel (
    Fuel,
    atFuel,
    choices,
    fuelName,
    parseByName,
    parseFuel,
 )
import State.Category.Graph (
    Cap (..),
    Edge (..),
    Node (..),
    OpenGraph (..),
    Place (..),
    atStepOf,
    outOf,
    placeName,
    places,
 )
import State.Category.Meter (someMeterName)
import State.Category.Path (unrecorded)
import State.Category.Step (
    EventName (..),
    eventText,
    handedBackOutcome,
    spawnedOutcome,
    stateNameText,
 )
import State.Cli.Query (
    Report (..),
    SqlRefusal (..),
    Window (..),
    parseSince,
    reportName,
 )
import State.Cli.Render (FuelRole, fuelRoleName, fuelRoles)
import State.FlowName (ledOf)
import State.Protocol.Hook (HookName, hookName, hookPurpose)
import State.Protocol.Record (
    Args (..),
    Arity (..),
    Flag (..),
    Option (..),
    Recordable (..),
    Recording (..),
    Slot (..),
    capFixes,
    causeOwnerCommand,
    causeSettledCommand,
    commented,
    concernDropFlag,
    concernRaiseCommand,
    depsOf,
    extend,
    extendOption,
    failedHandback,
    failedPipe,
    gapSourceUsage,
    recordCommand,
    recordFix,
    recordGone,
    recordables,
    reviewPlanDone,
    shardDeferCommand,
    shardDropCommand,
    slot,
    slotName,
    spawnChildOption,
    stopOption,
    triageDone,
    usageOf,
 )
import State.Requirement qualified as Requirement
import State.Review.Cause qualified as Cause
import State.Review.Finding (
    ConcernId,
    LineCount (..),
    Undecided (..),
    concernIdText,
    findingIdText,
    lineText,
    parseConcernId,
    pathText,
    undecidedText,
 )
import State.Review.Log qualified as Log
import State.Review.Report qualified as Review
import State.Review.Seed (
    GroupCount (..),
    TierRefusal (..),
    Tiered (..),
    factSwitches,
    tierChoices,
    tieredBy,
 )
import State.Review.Slot (parseSlot, slotText)
import State.Review.Slot qualified as Review
import State.Role (RoleDef (..), defaultFlow, fuelTakes)
import State.Role qualified as Role
import State.Run.Ask (
    Above (..),
    Basis (..),
    ChildTask (..),
    Kind,
    Link (..),
    OneLine,
    Parent (..),
    Proposal (..),
    QId,
    Question (..),
    Reply (..),
    Route (..),
    Weight (..),
    kindName,
    parseOneLine,
    parseQId,
    qidText,
    replyWords,
 )
import State.Run.Ask qualified as Ask
import State.Run.Codec (
    areaText,
    handoverReasonText,
    judgementText,
    reasonText,
    stopText,
 )
import State.Run.Codec qualified as Codec
import State.Run.Epic (EpicMove (..))
import State.Run.Epic qualified as Epic
import State.Run.Event (
    AgentRole (..),
    Asker (..),
    Asking (..),
    Child (..),
    Event (
        CauseOwned,
        FedBack,
        FileDeferred,
        RequirementChanged,
        RequirementDropped,
        Retiered,
        ReviewerDropped,
        ReviewerMoved,
        ShardDropped,
        ShardPlanned,
        SliceDropped,
        TaskDropped,
        Took
    ),
    FlowName (..),
    Handover (..),
    Label (..),
    Note (..),
    Problem,
    RefusalCode (..),
    Repo,
    ReviewerMove (..),
    RunFlow (..),
    RunId,
    RunLabel,
    Slice (Slice),
    SliceId,
    SliceJob (..),
    SliceMove (..),
    SpanId (..),
    Start (flow),
    StateName (..),
    Stop (..),
    Task (..),
    TaskId (..),
    TaskState (Kept),
    Verbatim,
    parseRunId,
    parseRunLabel,
    parseVerbatim,
    roleText,
    runFlowName,
    runIdText,
 )
import State.Run.Event qualified as Event
import State.Run.Feedback qualified as Feedback
import State.Run.Fold (
    Answer (about, given),
    Barred (..),
    Refusal (..),
    RunState (..),
 )
import State.Run.Fold qualified as Fold
import State.Run.Gap (GapChange, GapMove)
import State.Run.Gap qualified as Gap
import State.Run.Id (
    EventRef (..),
    ShardId,
    eventIdText,
    eventRefText,
    newShardId,
    newSliceId,
    parseEventId,
    parseEventRef,
    seamsShard,
    shardIdText,
    sliceIdText,
 )
import State.Run.Job (BriefPart (..))
import State.Run.SelfResume (Successor (..))
import State.Run.Strictness (
    Hatch (HandSpawn, PipedHandback),
    Strictness (..),
    byHand,
    outcomeHatch,
    strictness,
 )
import State.Run.Strictness qualified as Strictness
import State.Run.Tier (Tier, tierChoice, tierMeaning, tierText)
import State.Run.Work qualified as Work
import State.Run.Work.Reviewer qualified as Reviewer
import State.Run.Work.Slice qualified as Slice
import State.Run.Work.Task qualified as Task
import State.Show (sqlLoad, sqlText, tshow)
import State.Step.Artifact (
    Base,
    Branch (..),
    EpicName,
    NonBlank,
    PlanCall (..),
    ReviewTarget (..),
    Shape (..),
    ShellPath,
    baseTextForms,
    epicNameText,
    parseBase,
    parseEpicName,
    parseNamesOrNone,
    parseNonBlank,
    parsePrUrl,
    parseRepo,
    parseSha,
    planName,
    prUrlRule,
    shaRule,
    shellPath,
    shellPathRule,
    topicText,
 )
import State.Step.Artifact qualified as Artifact
import State.Step.Catalog (shownEdges)
import State.Step.Catalog qualified as Catalog
import State.Table (Steps, agentRoles, families, familyOf)
import System.FilePath (dropTrailingPathSeparator, normalise)
import Text.Read (readMaybe)

data Command
    = Init InitArgs
    | {- | The caller takes the run over: it stays in its logged worktree while
      that folder is still a worktree, and moves here only once it is gone;
      its lost notes restored, and binds the caller; a stopped run reopened
      first, saying why (@--reopen@).
      -}
      InitResume RunId (Maybe Text)
    | {- | The hand-back on stdin, from this role, of this child run when it
      names none, and of the node its worker worked.
      -}
      HandbackOf AgentRole (Maybe RunId) (Maybe Worked)
    | Next NextFormat
    | Render Block FlowName
    | -- | A role's Fuel rows: no flow's whole table, so each role pastes only its own.
      RenderFuel FuelRole
    | Help
    | -- | Each role the installed @state@ lists and its family.
      ListRoles
    | -- | The worktree's run moves to the worktree at this directory; its notes stay.
      Move FilePath
    | -- | A run's events as stored, one envelope per line, in seq order.
      Dump RunId
    | -- | The run's reviewers, and a line per child run.
      Tasks
    | -- | The worktree's run hands over to a fresh agent, its changed files registered again first.
      HandOver Handover Review
    | -- | Whether a successor session, as the launcher names it, may take the worktree's run on after its handover.
      RelaySuccessor Successor
    | -- | The predecessor session of the worktree's run ended, after its successor started.
      RelayEnded
    | -- | A sleeper the lead's turn end armed: its arming, or its check ("State.Run.Wake").
      Wake WakeStep
    | -- | The artifact a run logged at this seq: its bytes, its URL, or why neither.
      ShowArtifact EventRef
    | {- | A file or URL the worktree's run registers, derived from its
      artifact of this seq, and made by the agent of this span, if any, under
      these labels, at this tier.
      -}
      Register (Location FilePath) (Maybe Natural) (Maybe SpanId) (Set RunLabel) Tier
    | {- | The packet a fresh agent resumes from: of the run named, else the
      session's or the worktree's, as it was after this line, if one is given.
      -}
      Resume (Maybe RunId) (Maybe Until)
    | {- | The gap logged at this line changes, in its own run: a fix
      proposed, fixed, or not to be fixed; or who owns its fix.
      -}
      ChangeGap EventRef GapChange
    | OnRun RunCommand
    | -- | The findings on stdin raised from this concern ('RaiseFrom').
      ConcernRaise ConcernId
    | {- | The slice's branch merged into the PR branch at this commit, its
      size read from git before the run records it ('SliceMerged').
      -}
      MergeSlice SliceId Artifact.Sha
    | -- | A fixed report over every run, its rows in this window, as TSV.
      Report Report Window
    | -- | The report of the review run started last on this PR, in this format.
      ReportReview Artifact.Url Review.Format
    | -- | One read-only SELECT over the run store, its rows as TSV.
      Sql Text
    | {- | The locked reviewers a review at this Fuel spawns on a diff of this
      tier and facts, with this many requirement groups: the kernel's one
      rule, for a review-lead that runs no review run.
      -}
      Reviewers Fuel Tiered GroupCount

{- | The packet as it was after the line of this seq (@--until@): a seq
counts from 1, as the log's first line is its @started@.
-}
newtype Until = Until {seq :: Natural}
    deriving stock (Eq, Show)

{- | A sleeper's moves: armed as the lead's turn ends, its polls for a child
the lead spawned that ended since, then its check.
-}
data WakeStep = Arm | Poll | Check
    deriving stock (Eq, Show)

-- | How a retry takes the task again: a new child, or the stopped one reopened under its id.
data Retrying = Afresh | Reopen
    deriving stock (Eq, Show)

-- | A command on the worktree's run, read and written under the log's lock.
data RunCommand
    = Record Recording
    | -- | An event the grammar lacks, refused with the events the run takes where it is.
      RecordUnknown Text
    | Brief AgentRole BriefPart
    | {- | The brief of the one open worker of the run, as a worker's start
      is given it; refused with a @state brief@ line per job when several are open.
      -}
      BriefSelf
    | ShowRun
    | Override StateName Text
    | -- | The line of this seq is void, and why.
      Void Natural Text
    | -- | The run's own question, sent as its row says or to the user at once, under these labels.
      AskOwn Kind Route OneLine (Set RunLabel)
    | -- | A question a worker or a child run put to the run, under these labels.
      AskFrom Kind Asker OneLine (Set RunLabel)
    | -- | A question's id as typed, checked against the run's open ones ('openQid').
      RuleOn Text Raise Proposal
    | Forward Text Raise
    | -- | A stopped child's task taken again: its stop triaged as Stuck and ruled a retry, and why.
      Retry TaskId Retrying OneLine
    | -- | The answer that came down; by the run's principal unless named.
      Answer Text Reply (Maybe Above)
    | -- | A pending question left open for a later answer, and why.
      Park Text OneLine
    | StopRun Stop
    | Pending
    | -- | The run's live requirements (a review child: its parent's).
      ListRequirements
    | -- | A note under its topic, then its text, labels and tier.
      NoteOn Text Text (Set RunLabel) Tier
    | -- | An epic of the run opened, made ready for review or merged.
      MoveEpic EpicName EpicMove
    | -- | The findings the lead raises from a reviewer's open concern: its finding blocks, as read from stdin.
      RaiseFrom ConcernId Text

{- | Where an artifact is, with a kind that fits it: a URL, or a file at a
path, as typed until the shell reads it.
-}
data Location path = AtUrl UrlKind Uri | AtPath FileKind path
    deriving stock (Eq, Show, Functor, Foldable, Traversable)

{- | Whether a handover's caller saw the index its successor loads, which a
context handover prints first: a confirmation of the command, no fact of the
run, so no event stores it.
-}
data Review
    = -- | Not seen yet: the command line that confirms it, this argv with @--reviewed@.
      Unreviewed Text
    | Reviewed
    deriving stock (Eq, Show)

{- | What @state next@ prints: its advice's lines, or its ready list
("State.Protocol.Ready") for a spawner.
-}
data NextFormat = NextLines | ReadyList
    deriving stock (Eq, Show)

-- | The plan's node a worker's hand-back ends: a slice worker's slice, or a reviewer's reviewer.
data Worked = WorkedSlice SliceId | WorkedReviewer Review.Slot
    deriving stock (Eq, Show)

{- | A child's flow, when not named, is its parent's fan-out's; a top run's
is 'defaultFlow'.
-}
data InitArgs = InitArgs
    { notes :: ShellPath
    , flow :: Maybe RunFlow
    {- ^ @--flow@, a review run's with its @--pr@ or @--base@: what it
    reviews.
    -}
    , origin :: Origin
    , goal :: Maybe Verbatim
    {- ^ The run's goal, word for word, logged as the user's instructed goal;
    a resumed run keeps the one it started with.
    -}
    }

{- | Who starts the run: the user, on a PR of its own or a round on the one
@--pr@ names; a parent run, whose task gives the shape; or, with @--child@,
the agent that spawned this subagent with no run of its own to link, on a PR
of its own or a round as the user's.
-}
data Origin = FromUser Shape | FromParent Parent | FromCaller Shape
    deriving stock (Eq, Show)

-- | A question kept at its kind, or raised to 'Ask.Security' first.
data Raise = AsAsked | ToSecurity
    deriving stock (Eq, Show)

-- | What @state answer@'s words are: an option chosen, a reply none covers, or why it is parked.
data AnswerMode = AsChosen | AsOther | AsPark

-- | What @state render@ prints: each a block the skills paste.
data Block
    = States
    | Mermaid
    | Kinds
    | StopRule
    | PlanWrong
    | HooksRule
    | InitLine
    | Gaps
    | ReviewHandback
    deriving stock (Eq, Show, Enum, Bounded)

{- | Why a command did nothing, as @state <sub>: what - why@ and a @fix:@
line naming the command to run instead.
-}

{- | A failure, and the commands that fix it: each one shell line that runs
as written, the likeliest first, a choice between them in its @# when@
comment.
-}
data Failure = Showing
    { exit :: Exit
    , what :: Text
    , why :: Text
    , shown :: Text
    -- ^ What the agent reads before it runs a fix, printed between the why and the fixes: none on most.
    , fixes :: NonEmpty Text
    }
    deriving stock (Eq, Show)

{- | A failure that shows nothing before its fixes, as nearly all do. No
COMPLETE pragma: a match on it drops what a 'Showing' shows, so match
'Showing'.
-}
pattern Failure :: Exit -> Text -> Text -> NonEmpty Text -> Failure
pattern Failure exit what why fixes <- Showing exit what why _ fixes
    where
        Failure exit what why fixes = Showing exit what why "" fixes

{- | Exit 2 for bad usage, a bad log line or a refused event; exit 1 for git
or disk; for @state artifact show@, exit 3 for an artifact whose bytes were
not stored and exit 4 for a line that is no artifact (#552's Appendix B E).
-}
data Exit = BadInput | Outage | NotStored | NotAnArtifact
    deriving stock (Eq, Show)

failureText :: Text -> Failure -> Text
failureText sub failure =
    "state "
        <> sub
        <> ": "
        <> failure.what
        <> " - "
        <> failure.why
        <> "\n"
        <> failure.shown
        <> foldMap (<> "\n") (fixLines failure.fixes)

-- | The fix where a run is missing: start one, its notes dir as the skills name it.
initFix :: Text
initFix = notesInit "engineer"

{- | A lead's @state init@ of a new run, in the notes dir its skill names
after its role: quoted, so a shell reads no @<owner@ as a redirection.
-}
notesInit :: Text -> Text
notesInit role =
    "state init --notes \"/tmp/"
        <> Text.intercalate "-" (role : map slotName [OwnerSlot, RepoSlot, SlugSlot])
        <> "/\""

{- | The init that takes the run over from any worktree and binds the session
that runs it: only init's output binds (the @bind@ hook). The run goes on in
its own worktree while that stands, and init prints the @cd@ there; one
whose worktree is gone moves to the caller's (#719), save a child's own
worktree under the state home: init refuses it and says how to add it back.
-}
resumeInit :: RunId -> Text
resumeInit run = "state init --resume " <> runIdText run

-- | 'resumeInit' of a stopped run, which it reopens saying why: the why a shell word.
reopenInit :: RunId -> Text -> Text
reopenInit run why = resumeInit run <> " --reopen " <> why

-- | A path as a shell line reads it back: bare when it can be, else single-quoted.
pathWord :: FilePath -> Text
pathWord path = case shellPath path of
    Just _ -> Text.pack path
    Nothing -> quotedWord (Text.pack path)

-- | Text as one word of a POSIX shell line: single-quoted, each quote in it escaped.
quotedWord :: Text -> Text
quotedWord text = "'" <> Text.replace "'" "'\\''" text <> "'"

-- | The 10x lead's @state init@ line, run in the run directory its skill names.
tenXInitFix :: Text
tenXInitFix = "state init --notes \"$PWD\" --flow 10x"

-- | The architect's @state init@ line: its notes hold the research, its ticket the design.
architectInitFix :: Text
architectInitFix = notesInit "architect" <> " --flow architect"

{- | The review-lead's @state init@ line: a review of a PR, or of the diff
from a base with @--base <ref>@.
-}
reviewInitFix :: Text
reviewInitFix = notesInit "review" <> " --flow review --pr " <> slot PrSlot

-- | The @state init@ line that starts a new run of this flow, as its lead names it.
initLineOf :: FlowName -> Text
initLineOf = \case
    EngineerFlow -> initFix
    TenXFlow -> tenXInitFix
    ArchitectFlow -> architectInitFix
    ReviewFlow -> reviewInitFix

-- | A review run's @state init@ that names nothing to review.
untargetedReview :: Failure
untargetedReview =
    Failure
        BadInput
        "--flow review"
        "a review run reviews a PR or a diff: name --pr <url> or --base <ref>"
        (pure reviewInitFix)

{- | Help asked for, or argv the grammar rejects: optparse's verdict. Its
exit code tells the two apart, so the shell, which owns exit codes, renders it.
-}
newtype Usage = Usage (Optparse.ParserFailure Optparse.ParserHelp)

{- | argv as the process got it, bytes, decoded as UTF-8 whatever the locale.
An argument that is not UTF-8 is refused by its position from 1, its bytes
never echoed: a lossy decode would store words nobody wrote.
-}
argvText :: [ByteString] -> Either Failure [Text]
argvText = traverse decoded . zip [1 :: Natural ..]
  where
    decoded (n, raw) =
        first
            ( const
                ( Failure
                    BadInput
                    ("argument " <> Text.pack (show n))
                    "not UTF-8"
                    (pure "pass each argument as UTF-8")
                )
            )
            (decodeUtf8' raw)

{- | The subcommand, for the failure line, and the command or why it is not
one; else optparse's help or usage error. No command at all is help.
-}
parseCommand :: Steps -> [Text] -> Either Usage (Text, Either Failure Command)
parseCommand steps = \case
    [] -> Right ("help", Right Help)
    -- A scoped event is its step's event inside a scope: the scope goes in its Args.
    argv@("record" : event : rest)
        -- An event the table lacks is refused by the run, which knows the events it takes where it is.
        | (_, local) <- unqualify event
        , not (Text.isPrefixOf "-" local)
        , local `notElem` map (.name) recordables ->
            Right ("record", Right (OnRun (RecordUnknown event)))
        | (scope, local) <- unqualify event ->
            ("record",) <$> runCli (commandInfo steps scope argv) ("record" : local : rest)
    -- The grammar has no option before the subcommand but --help: a parsed argv starts with it.
    argv@(sub : _) -> (sub,) <$> runCli (commandInfo steps mempty argv) argv

-- | @state-hook <name>@'s argv.
parseHook :: [Text] -> Either Usage HookName
parseHook = runCli hookInfo

-- | The full usage: every command, then the run's kinds, stop reasons, roles and areas.
help :: Steps -> Text
help steps =
    optparseText
        ( fst
            ( Optparse.renderFailure
                ( Optparse.parserFailure
                    cliPrefs
                    (commandInfo steps mempty [])
                    (Optparse.ShowHelpText Nothing)
                    []
                )
                "state"
            )
        )

{- | @state roles@: each role the installed @state@ lists, a line each,
@<role> <family>@: a role runs its family's steps and joins its fans.
-}
roleFamilies :: Steps -> Text
roleFamilies steps =
    Text.unlines
        [roleText member <> " " <> roleText family | (member, family) <- families steps]

{- | optparse's own parse: a misuse prints its error, then the help of the
command it reached, so @state record nope@ lists every event. The completion
it answers is refused: this CLI offers none, and only a shell asks for it.
-}
runCli :: ParserInfo a -> [Text] -> Either Usage a
runCli pinfo argv = case Optparse.execParserPure cliPrefs pinfo (map Text.unpack argv) of
    Optparse.Success parsed -> Right parsed
    Optparse.Failure failure -> Left (Usage failure)
    Optparse.CompletionInvoked _ ->
        Left
            ( Usage
                ( Optparse.parserFailure
                    cliPrefs
                    pinfo
                    (Optparse.ErrorMsg "shell completion is not offered")
                    []
                )
            )

{- | No backtracking: a surplus argument fails in the subcommand it follows,
so its help, not the top-level one, follows the error.
-}
cliPrefs :: Optparse.ParserPrefs
cliPrefs = Optparse.prefs (Optparse.showHelpOnError <> Optparse.noBacktrack)

-- | optparse's text, less the trailing spaces it leaves where it wraps a usage line.
optparseText :: String -> Text
optparseText = Text.unlines . map Text.stripEnd . Text.lines . Text.pack

hookInfo :: ParserInfo HookName
hookInfo =
    Optparse.info
        ( Optparse.hsubparser (foldMap hookCommand [minBound .. maxBound])
            <**> Optparse.helper
        )
        (Optparse.progDesc "One hook event on stdin, its reply on stdout.")
  where
    hookCommand name =
        Optparse.command
            (Text.unpack (hookName name))
            (Optparse.info (pure name) (Optparse.progDesc (Text.unpack (hookPurpose name))))

{- | The grammar, its @record@ events inside the scope their name gave,
for this argv: a missing @--tier@'s fixes repeat it ('tierOf').
-}
commandInfo ::
    Steps -> ScopePath -> [Text] -> ParserInfo (Either Failure Command)
commandInfo steps scope argv =
    Optparse.info
        ( Optparse.hsubparser commands
            <**> Optparse.helper
            <**> Optparse.simpleVersioner (showVersion version)
        )
        ( Optparse.header "state - the run of an agent flow, kept in its run store"
            <> Optparse.footerDoc (Just (vsep (map pretty footer)))
        )
  where
    commands =
        mconcat
            [ sub
                "init"
                "Start a run: a child of --parent, a round on --pr; or take a run over with --resume, a stopped one with --reopen"
                (resumeArgs <|> initArgs)
            , Optparse.command
                "record"
                ( Optparse.info
                    (recordEvent scope)
                    ( Optparse.progDesc "Record an event: 'state record --help' lists them"
                        <> Optparse.footerDoc (Just (vsep (map paragraph recordFooter)))
                    )
                )
            , sub "handback" "Record a role's hand-back, read from stdin" $
                ( \role child worked ->
                    knownRole steps anyRole role >>= \known ->
                        HandbackOf known
                            <$> traverse runId child
                            <*> traverse (workedBy known) worked
                )
                    <$> textArgument "<role>"
                    <*> optional
                        ( textOption
                            "child"
                            "<run>"
                            "the child run handing back, when the hand-back names none"
                        )
                    <*> optional
                        ( Left <$> textOption "slice" "<id>" "the slice its worker worked"
                            <|> Right
                                <$> textOption
                                    "reviewer"
                                    "<id>"
                                    "the reviewer a reviewer worked, when its hand-back hook missed it"
                        )
            , sub
                "next"
                "Print the next action, its facts and the step's task"
                ( Right . Next
                    <$> ( Optparse.flag'
                            ReadyList
                            ( Optparse.long "json"
                                <> Optparse.help
                                    "the ready list: the spawns to start now, as versioned JSON for a spawner"
                            )
                            <|> pure NextLines
                        )
                )
            , sub
                "brief"
                "Print a role's brief, a part of it, or this worker's"
                ( Right (OnRun BriefSelf)
                    <$ Optparse.flag'
                        ()
                        ( Optparse.long "self"
                            <> Optparse.help
                                "the brief of the run's one open worker, else a state brief line per open job"
                        )
                    <|> (\role part -> OnRun <$> (Brief <$> knownRole steps anyRole role <*> part))
                        <$> textArgument "<role>"
                        <*> ( Right . Section . StateName
                                <$> textOption "section" "<step>" "only the section of this step"
                                <|> fmap OfSlice . sliceIdOf
                                    <$> textOption "slice" "<id>" "the slice its worker works"
                                <|> fmap OfReviewer . slotOf
                                    <$> textOption "reviewer" "<id>" "the reviewer a reviewer works"
                                <|> Right . Whole . fmap TaskId
                                    <$> optional (textOption "task" "<id>" "the task of the breakdown")
                            )
                )
            , sub
                "show"
                "Print where the run is and what it holds"
                (pure (Right (OnRun ShowRun)))
            , freeText "override" "Move the run to a state by hand, saying why" $
                (\target why -> Right (OnRun (Override (StateName target) why)))
                    <$> textArgument "<state>"
                    <*> sentence "<why>"
            , freeText "void" "Void a line logged in error, by its seq, saying why" $
                (\n why -> OnRun . (`Void` why) <$> seqOf n)
                    <$> textArgument "<seq>"
                    <*> sentence "<why>"
            , sub
                "move"
                "Move the run to another worktree; its notes stay"
                (Right . Move . Text.unpack <$> textArgument "<worktree>")
            , sub
                "dump"
                "Print a run's events, one JSON envelope per line"
                (fmap Dump . runId <$> textArgument "<run>")
            , sub "render" "Print a block of the flow, as the skills paste it" $
                renderOf
                    <$> optional (textArgument (fuelBlock <> "|" <> choices blockName))
                    <*> optional flowOption
                    <*> optional
                        (textOption "role" fuelRoleChoices "whose Fuel rows (fuel only)")
            , freeText "ask" "Ask a question: the run's, a worker's or a child's" $
                askOf
                    <$> textOption "kind" (choices kindName) "the question's kind"
                    <*> optional
                        (textOption "from" "<role|run>" "the worker or child run that asked it")
                    <*> optional
                        ( textOption
                            "to"
                            "user"
                            "the run's own question, sent up at once: asked of the user, or handed back by a child"
                        )
                    <*> labelsOption
                    <*> sentence "<question>"
            , sub "rule" "Rule on a question: the answer, why and its cost" $
                ( \qid strays answer why cost basis weight raise ->
                    OnRun
                        <$> ( RuleOn
                                <$> oneWordEach qid strays
                                <*> raising raise
                                <*> ( Proposal
                                        <$> oneLine answer
                                        <*> oneLine why
                                        <*> oneLine cost
                                        <*> traverse basisOf basis
                                        <*> pure weight
                                    )
                            )
                )
                    <$> textArgument "<qid>"
                    -- The words past an option's one: an unquoted answer, why or cost, refused below.
                    <*> many (Optparse.strArgument @Text (Optparse.metavar "" <> Optparse.internal))
                    <*> textOption "answer" (slotName AnswerSlot) "the answer"
                    <*> textOption "why" (slotName WhySlot) "why it is the answer"
                    <*> textOption "cost" (slotName CostSlot) "what the answer costs"
                    <*> optional
                        ( textOption
                            "basis"
                            "<event-id>|obvious:<why>"
                            "the event that answered it, or why it is obvious"
                        )
                    <*> Optparse.flag
                        Routine
                        Important
                        ( Optparse.long "important"
                            <> Optparse.help "listed first, bold in the PR body"
                        )
                    <*> optional raiseOption
            , sub "retry" "Retry a stopped child's task, printing its brief" $
                (\task retrying why -> OnRun . Retry (TaskId task) retrying <$> oneLine why)
                    <$> textArgument "<task>"
                    <*> Optparse.flag
                        Afresh
                        Reopen
                        ( Optparse.long "reopen"
                            <> Optparse.help "reopen the stopped child under its id, to go on where it stopped"
                        )
                    <*> textOption "why" (slotName WhySlot) "why another try may succeed"
            , sub "forward" "Forward a question up, to the parent run or the user" $
                (\qid raise -> OnRun . Forward qid <$> raising raise)
                    <$> textArgument "<qid>"
                    <*> optional raiseOption
            , freeText "answer" "Record the answer to a question, or park it" $
                answerOf
                    <$> textArgument "<qid>"
                    <*> ( Optparse.flag'
                            AsOther
                            ( Optparse.long "other"
                                <> Optparse.help "a reply none of the options covers, or a new request"
                            )
                            <|> Optparse.flag'
                                AsPark
                                ( Optparse.long "park"
                                    <> Optparse.help "leave the question open for a later answer: the words say why"
                                )
                            <|> pure AsChosen
                        )
                    <*> sentence "<answer>"
                    <*> optional
                        (textOption "by" "user|<run>" "who answered, when not whoever started the run")
            , freeText "stop" "Stop the run, with a reason and why" $
                ( \reason why ->
                    (\r -> OnRun (StopRun (Stop r why)))
                        <$> named "stop reason" (parseByName reasonText) reason
                )
                    <$> textArgument (choices reasonText)
                    <*> sentence "<why>"
            , sub
                "pending"
                "List the questions awaiting an answer"
                (pure (Right (OnRun Pending)))
            , sub "tasks" "Print the run's reviewers and each child run" (pure (Right Tasks))
            , Optparse.command
                "artifact"
                ( Optparse.info
                    (artifactShow <|> artifactRegister)
                    ( Optparse.progDesc
                        "Register a file or URL; 'artifact show' prints one"
                    )
                )
            , freeText "note" "Note context for a fresh agent, under a topic" $
                ( \topic labels tier text -> fmap OnRun . NoteOn topic text <$> labels <*> tierOf argv tier
                )
                    <$> textOption "topic" "<topic>" "what the note is about"
                    <*> labelsOption
                    <*> tierOption
                    <*> sentence "<text>"
            , sub
                "epic"
                "Open an epic, mark it ready for review, or merged"
                (Optparse.hsubparser (epicOpen <> epicReady <> epicMerged))
            , sub
                "task"
                "Add a task to the breakdown, change one, or drop one"
                (Optparse.hsubparser (taskAdd <> taskChange <> taskDrop))
            , sub
                "slice"
                "Add, change or drop a slice; record its worktree, its worker or its merge"
                ( Optparse.hsubparser
                    ( sliceAdd
                        <> sliceChange
                        <> sliceDrop
                        <> sliceWorktree
                        <> sliceMerged
                        <> sliceMove
                            "spawned"
                            "A worker was sent to the slice, at its live version: when the spawn hook missed it"
                            WorkerSent
                        <> sliceMove
                            "stopped"
                            "The slice's worker was stopped: when the stop hook missed it"
                            (const WorkerStopped)
                    )
                )
            , sub
                "shard"
                "Add or drop a shard of the review's plan, at review_plan"
                (Optparse.hsubparser (shardAdd <> shardDrop <> shardDefer))
            , sub
                "concern"
                "Raise findings from a reviewer's concern, at triage"
                (Optparse.hsubparser concernRaise)
            , sub
                "cause"
                "Give a skeptic's cause, C<n>, the lane's reviewer that answers for it, or settle it for a reason"
                causeOwned
            , sub
                "requirement"
                "Add, change or drop a requirement, by its id R<number>"
                (Optparse.hsubparser (requirementAdd <> requirementChange <> requirementDrop))
            , sub
                "requirements"
                "Print the run's requirements (a review child: its parent's)"
                (pure (Right (OnRun ListRequirements)))
            , freeText
                "feedback"
                "Log the user's feedback, its sentiment and words: the run reads it nowhere"
                ( ( \sentiment text ->
                        OnRun . Record . Plain
                            <$> ( FedBack
                                    <$> parsedOr
                                        ("--sentiment " <> sentiment)
                                        ("a sentiment is " <> choices Feedback.sentimentText)
                                        (parseByName Feedback.sentimentText sentiment)
                                    <*> parsedOr
                                        ("text " <> text)
                                        "feedback is one line, not blank"
                                        (parseNonBlank text)
                                )
                  )
                    <$> textOption
                        "sentiment"
                        (choices Feedback.sentimentText)
                        "how the user feels about the work"
                    <*> sentence "<the user's words>"
                )
            , sub
                "reviewer"
                "Drop a requirement group's reviewer, or record a reviewer's spawn"
                (Optparse.hsubparser (reviewerDrop <> reviewerSpawned))
            , sub
                "reviewers"
                "Print the locked reviewers a review spawns, by Fuel, tier and facts"
                ( ( \fuel tier on groups ->
                        Reviewers
                            <$> fuelOf fuel
                            <*> tieredNamed (`elem` on) tier
                            <*> maybe (Right (GroupCount 0)) (fmap GroupCount . groupsOf) groups
                  )
                    <$> textOption "fuel" (choices fuelName) "the review's Fuel"
                    <*> textOption "tier" tierChoices "the diff's tier, as review_plan.done takes it"
                    <*> (concat <$> traverse factSwitch factSwitches)
                    <*> optional
                        ( textOption
                            "groups"
                            "<number>"
                            "how many requirement groups it draws (default 0)"
                        )
                )
            , sub "handover" "Hand the run over to a fresh agent" $
                ( \reason summary first' rest review ->
                    (`HandOver` review)
                        <$> ( Handover
                                <$> named "handover reason" (parseByName handoverReasonText) reason
                                <*> said "--summary" summary
                                <*> traverse (said "--next") (first' :| rest)
                            )
                )
                    <$> textOption "reason" (choices handoverReasonText) "why the agent hands over"
                    <*> textOption "summary" "<s>" "where the work stands"
                    <*> nextStep mempty
                    <*> many (nextStep Optparse.hidden)
                    <*> Optparse.flag
                        (Unreviewed (rerunWith ["--reviewed"] argv))
                        Reviewed
                        ( Optparse.long "reviewed"
                            <> Optparse.help
                                "a context handover's index, which it prints first, was seen; a user's or crash handover ignores it"
                        )
            , sub
                "relay"
                "Let a fresh session take the run on after its handover, or record its predecessor ended"
                (Optparse.hsubparser (relaySuccessor <> relayEnded))
            , sub
                "wake"
                "Arm a sleeper as the lead's turn ends, poll for a child's end, or check whether it wakes the lead"
                (Optparse.hsubparser (wakeArm <> wakeEnded <> wakeCheck))
            , sub "resume" "Print the packet a fresh agent resumes the run from" $
                (\run k -> Resume <$> traverse runId run <*> traverse untilOf k)
                    <$> optional (textArgument "<run>")
                    <*> optional
                        ( textOption
                            "until"
                            "<seq>"
                            "the packet as it was after the line of this seq"
                        )
            , Optparse.command
                "gap"
                ( Optparse.info
                    ( Optparse.hsubparser
                        ( sub "proposed" "A gap's fix is proposed in a PR" (byPr Gap.Propose)
                            <> sub "fixed" "A gap is fixed by a PR" (byPr (Gap.Close . Gap.Fixed))
                            <> freeText
                                "wontfix"
                                "A gap is left as it is, saying why"
                                ( (\raw why -> moved <$> gapAt raw <*> (Gap.Close . Gap.WontFix <$> oneLine why))
                                    <$> textArgument "<run:seq>"
                                    <*> sentence "<reason>"
                                )
                            <> sub
                                "source"
                                "Who owns a gap's fix: the newest source wins"
                                ( (\raw source -> ChangeGap <$> gapAt raw <*> (Gap.Sources <$> gapSourceOf source))
                                    <$> textArgument "<run:seq>"
                                    <*> textArgument gapSourceUsage
                                )
                        )
                    )
                    ( Optparse.progDesc
                        "Move a gap on: a fix proposed, fixed, or won't fix; or name who owns its fix"
                    )
                )
            , sub "retier" "Move a note or artifact, by its seq, to another tier" $
                ( \n tier -> fmap (OnRun . Record . Plain) . Retiered <$> seqOf n <*> tierOf argv tier
                )
                    <$> textArgument "<seq>"
                    <*> tierOption
            , Optparse.command
                "report"
                ( Optparse.info
                    ( Optparse.hsubparser
                        ( foldMap reportOf [minBound .. maxBound]
                            <> sub
                                "review"
                                "A PR's latest review run: exit 0 once it finished, else 3"
                                ( (\pr format -> (`ReportReview` format) <$> reviewedPr pr)
                                    <$> textOption "pr" "<url>" "the PR the review run reviews"
                                    <*> ( Optparse.flag'
                                            Review.Json
                                            ( Optparse.long "json"
                                                <> Optparse.help
                                                    ("the versioned JSON: " <> Text.unpack Review.schemaName)
                                            )
                                            <|> Optparse.flag'
                                                Review.MarkdownSummary
                                                ( Optparse.long "markdown"
                                                    <> Optparse.help "the summary the review posts"
                                                )
                                            <|> pure Review.PlainText
                                        )
                                )
                        )
                    )
                    ( Optparse.progDesc
                        "Print a fixed report as TSV, or a PR's review"
                    )
                )
            , -- A statement may open with a comment's dashes.
              freeText
                "sql"
                "Run one read-only SELECT on the run store, as TSV"
                (Right . Sql <$> textArgument "<select>")
            , sub "roles" "Print each role and its family" (pure (Right ListRoles))
            , sub "help" "Print this help" (pure (Right Help))
            ]
    reportOf kind =
        sub (Text.unpack (reportName kind)) (reportAbout kind) $
            ( \since run ->
                Report kind <$> (Window <$> traverse sinceOf since <*> traverse runId run)
            )
                <$> optional
                    ( textOption
                        "since"
                        "<time>"
                        "only rows at or after this RFC 3339 time, by each row's own time"
                    )
                <*> optional
                    ( textOption
                        "run"
                        "<run>"
                        "only the rows of this run's tree: it and every run below it"
                    )
    reportAbout = \case
        RunsReport -> "One row per run: its status, counts, tokens, open gaps and signals"
        StepsReport -> "Each step visit: its length and the agent time in it (v_steps)"
        SignalsReport ->
            "Each refusal, stop, override, void, extension and stuck question (v_signals)"
        GapsReport -> "Each gap: who owns its fix, where it stands, and who reported it"
        FeedbackReport -> "Each recorded feedback: its sentiment, words, and where the run stood"
        WaitsReport -> "Per run and step: visits, time, agent time and time with no agent"
    sinceOf raw =
        maybe
            ( Left
                ( Failure
                    BadInput
                    ("--since " <> raw)
                    "a time is an RFC 3339 date-time, such as 2026-11-27T09:00:00Z"
                    (pure "state report runs --since 2026-11-27T09:00:00Z")
                )
            )
            Right
            (parseSince raw)
    reviewedPr raw = parsedOr ("--pr " <> raw) ("the PR is " <> prUrlRule) (parsePrUrl raw)
    moved ref move = ChangeGap ref (Gap.Moves move)
    byPr move =
        (\raw pr -> moved <$> gapAt raw <*> (move <$> prUri pr))
            <$> textArgument "<run:seq>"
            <*> textOption "pr" "<url>" "the PR"
    gapAt raw =
        parsedOr
            ("gap " <> raw)
            "a gap is named <run:seq>, as state resume prints it"
            (parseEventRef raw)
    prUri raw = parsedOr ("--pr " <> raw) uriRule (parseUri raw)
    gapSourceOf raw =
        parsedOr
            ("gap source " <> raw)
            ("a gap's source is one of " <> choices Gap.gapSourceText)
            (parseByName Gap.gapSourceText raw)
    artifactShow =
        Optparse.hsubparser
            ( Optparse.command
                "show"
                ( Optparse.info
                    (artifactAt <$> textArgument "<run:seq>")
                    ( Optparse.progDesc
                        "Print an artifact's stored bytes or its URL; exit 3 when its bytes were not stored, 4 when the line is no artifact"
                    )
                )
            )
    artifactAt raw =
        ShowArtifact
            <$> parsedOr
                ("artifact " <> raw)
                "an artifact is named <run:seq>, as state artifact printed it"
                (parseEventRef raw)
    artifactRegister =
        ( \raw kind from by labels tier ->
            Register
                <$> locationOf raw kind
                <*> traverse seqOf from
                <*> traverse (fmap SpanId . seqOf) by
                <*> labels
                <*> tierOf argv tier
        )
            <$> textArgument "<path|url>"
            <*> textOption
                "kind"
                "<kind>"
                ( Text.unpack
                    ( "a file's kind, "
                        <> choices fileKindText
                        <> ", or a URL's, "
                        <> choices urlKindText
                    )
                )
            <*> optional
                (textOption "from" "<seq>" "the seq of the artifact of this run it derives from")
            <*> optional
                ( textOption
                    "span"
                    "<seq>"
                    "the seq of the span_started of the agent that made it"
                )
            <*> labelsOption
            <*> tierOption
    epicOpen =
        sub "open" "Open an epic: the branch its tasks build on" $
            ( \name repo branch ->
                (\epic r -> OnRun (MoveEpic epic (Opens r (Branch branch))))
                    <$> epicOf name
                    <*> repoOf repo
            )
                <$> textArgument "<name>"
                <*> textOption "repo" "<owner/name>" "the GitHub repo of the epic's branch"
                <*> textOption "branch" "<b>" "the epic's branch"
    epicReady =
        sub "ready" "An epic's final PR is open for review" $
            ( \name pr ->
                (\epic url -> OnRun (MoveEpic epic (Readies url)))
                    <$> epicOf name
                    <*> epicPr pr
            )
                <$> textArgument "<name>"
                <*> textOption "pr" "<url>" "the epic's final PR"
    epicMerged =
        sub "merged" "An epic's final PR merged" $
            fmap (OnRun . (`MoveEpic` Merges)) . epicOf <$> textArgument "<name>"
    epicOf raw =
        parsedOr
            ("epic " <> raw)
            "an epic's name is ASCII letters, digits and ._-"
            (parseEpicName raw)
    epicPr raw = parsedOr ("--pr " <> raw) ("the PR is " <> prUrlRule) (parsePrUrl raw)
    taskAdd =
        sub
            "add"
            "Add a task: at the breakdown step it drafts the plan, past it the task joins the plan"
            $ ( \raw title base branch fuel edits -> do
                    taskId <- first (usage raw) (Artifact.newTaskId raw)
                    task <-
                        newTask taskId
                            <$> titleOf title
                            <*> baseOf base
                            <*> pure (Branch branch)
                            <*> fuelOf fuel
                    edit <- edits
                    Right (OnRun (Record (AddsTask (edit task))))
              )
                <$> textArgument "<id>"
                <*> sentence "<title>"
                <*> baseOption
                <*> branchOption
                <*> fuelOption
                <*> taskOptions TakesDefault
    taskChange =
        sub "change" "Change a task at any step: each option given replaces its field" $
            ( \raw title base branch fuel edits ->
                OnRun . Record . ChangesTask (TaskId raw) . foldr (.) id
                    <$> sequence
                        [ setting titleOf (\t task -> task {title = t}) title
                        , setting baseOf (\b task -> task {base = b}) base
                        , setting (Right . Branch) (\b task -> task {branch = b}) branch
                        , setting fuelOf (\f task -> task {Artifact.fuel = f}) fuel
                        , edits
                        ]
            )
                <$> textArgument "<id>"
                <*> optional (textOption "title" "<title>" "the task's title, one line")
                <*> optional baseOption
                <*> optional branchOption
                <*> optional fuelOption
                <*> taskOptions KeepsField
    taskDrop =
        sub "drop" "Drop a task no agent works on and no live task builds on" $
            (\raw -> Right (OnRun (Record (OnTask (TaskId raw) TaskDropped))))
                <$> textArgument "<id>"
    sliceAdd =
        freeText "add" "Add a slice at any step: it joins the plan, last" $
            ( \raw after (rows, unmet) brief ->
                ( \one deps given rids ->
                    OnRun (Record (AddsSlice rows rids (Slice one deps given . maybe Builds Fixes)))
                )
                    <$> sliceIdOf raw
                    <*> maybe (Right []) sliceDeps after
                    <*> briefOf brief
                    <*> unmet
            )
                <$> textArgument "<id>"
                <*> optional sliceAfter
                <*> fixOptions
                <*> sentence "<brief>"
    sliceChange =
        freeText
            "change"
            "Change a slice at any step: once a worker was sent, its brief's next version"
            $ ( \raw after (rows, unmet) given ->
                    ( \slice waits brief rids ->
                        OnRun (Record (ChangesSlice slice rows rids (rebriefed waits brief)))
                    )
                        <$> sliceIdOf raw
                        <*> traverse sliceDeps after
                        <*> traverse (briefOf . Text.unwords) given
                        <*> unmet
              )
                <$> textArgument "<id>"
                <*> optional sliceAfter
                <*> fixOptions
                <*> optional (some (textArgument "<brief>"))
    -- The slice with each part given in place of its own.
    rebriefed waits brief fixes (Slice one deps old job) =
        Slice one (fromMaybe deps waits) (fromMaybe old brief) (maybe job Fixes fixes)
    -- Either flag makes a fix slice: the review rows and unmet requirements its fixer fixes.
    fixOptions =
        (\rows unmet -> (map Label rows, traverse requirementIdOf unmet))
            <$> many (textOption "row" "<label>" "a review row the slice's fixer fixes")
            <*> many
                (textOption "unmet" "R<number>" "an unmet requirement the slice's fixer fixes")
    sliceDrop =
        sub "drop" "Drop a slice no worker runs on and no live slice waits on" $
            fmap (OnRun . Record . Plain . SliceDropped) . sliceIdOf <$> textArgument "<id>"
    sliceWorktree =
        sub
            "worktree"
            "The slice's worktree, cut by git worktree add before its worker is spawned: its workers' commits are read there"
            $ ( \raw path ->
                    ( \slice worktree -> OnRun (Record (MovesSlice slice (const (WorktreeCut worktree))))
                    )
                        <$> sliceIdOf raw
                        <*> parsedOr
                            ("worktree " <> path)
                            "a worktree is an absolute path, such as /work/p3-parser"
                            (absPath (Text.unpack path))
              )
                <$> textArgument "<id>"
                <*> textArgument "<path>"
    sliceMerged =
        sub "merged" "The slice's branch merged into the PR branch, at this commit" $
            ( \raw sha ->
                MergeSlice
                    <$> sliceIdOf raw
                    <*> parsedOr ("sha " <> sha) shaRule (parseSha sha)
            )
                <$> textArgument "<id>"
                <*> textArgument "<sha>"
    sliceMove name about move =
        sub name about $
            fmap (\slice -> OnRun (Record (MovesSlice slice move))) . sliceIdOf
                <$> textArgument "<id>"
    shardAdd =
        sub
            "add"
            "Add a shard at review_plan: its reviewers wait on those of its --after shards"
            $ ( \raw title why assigned context ports after scope' ->
                    OnRun . Record . Plain . ShardPlanned
                        <$> ( Log.Shard
                                <$> shardIdOf raw
                                <*> titleOf title
                                <*> whyOf why
                                <*> traverse shardPathOf assigned
                                <*> traverse shardPathOf context
                                <*> traverse shardPathOf ports
                                <*> maybe (Right []) (afterOf newShardId) after
                                <*> pure scope'
                            )
              )
                <$> textArgument "<id>"
                <*> textOption "title" "<title>" "what the shard is, in a few words"
                <*> textOption "why" "<why>" "why its files belong together"
                <*> some1
                    ( textOption
                        "assign"
                        "<path>"
                        "a file or directory its reviewers review, one per flag; repeatable"
                    )
                <*> many
                    ( textOption
                        "context"
                        "<path>"
                        "a file or directory its reviewers read for context, one per flag; repeatable"
                    )
                <*> many
                    ( textOption
                        "port"
                        "<path>"
                        "a file or directory, in the checkout or deleted by the diff, whose code the shard moves or rewrites; repeatable"
                    )
                <*> optional
                    ( textOption
                        "after"
                        "<id>,...|none"
                        "the shards added already whose findings its reviewers read first"
                    )
                <*> Optparse.flag
                    Log.Whole
                    Log.TestsOnly
                    ( Optparse.long "tests"
                        <> Optparse.help
                            ( "its files are tests alone: the "
                                <> Text.unpack Reviewer.skippingTests
                                <> " lanes skip it"
                            )
                    )
    concernRaise =
        sub
            "raise"
            "Raise the findings on stdin, as a reviewer's ## Findings holds them, from an open concern: that settles it"
            $ ( \raw ->
                    ConcernRaise
                        <$> parsedOr
                            ("concern " <> raw)
                            "a concern id is <round>.<reviewer>.c<n>, as the triage lists it"
                            (parseConcernId raw)
              )
                <$> textArgument "<concern-id>"
    causeOwned =
        ( \raw owner ->
            OnRun . Record . Plain
                <$> ( CauseOwned
                        <$> parsedOr
                            ("cause " <> raw)
                            "a cause's id is C<n>, as state next lists it at review_plan"
                            (Cause.parseCauseId raw)
                        <*> owner
                    )
        )
            <$> textArgument "<id>"
            <*> ( ( \raw ->
                        Cause.OwnedBy
                            <$> parsedOr
                                ("--owner " <> raw)
                                "an owner is a lane's reviewer, then @<shard> on a planned shard, as state show lists it: never a group's G<n>"
                                (Cause.laneSlot =<< parseSlot raw)
                  )
                    <$> textOption
                        "owner"
                        "<lane>[@<shard>]"
                        "the lane's reviewer that files the cause as a finding, or says in its coverage why not"
                    <|> fmap Cause.Settled . whyOf
                        <$> ( Optparse.flag'
                                ()
                                (Optparse.long "settled" <> Optparse.help "no lane answers for it")
                                *> textOption "why" "<why>" "why no reviewer needs to"
                            )
                )
    shardDrop =
        sub "drop" "Drop a shard at review_plan, while no shard waits on it" $
            fmap (OnRun . Record . Plain . ShardDropped) . shardIdOf
                <$> textArgument "<id>"
    shardDefer =
        sub
            "defer"
            "Leave the diff's files under a path out of the plan at review_plan, for a reason: they still count as unread"
            $ ( \raw why ->
                    OnRun . Record . Plain <$> (FileDeferred <$> shardPathOf raw <*> whyOf why)
              )
                <$> textArgument "<path>"
                <*> textOption "why" "<why>" "why no reviewer needs to read them"
    shardPathOf raw =
        parsedOr
            ("path " <> raw)
            "a path is relative to the repository's root, with no empty, . or .. segment and no space, colon, backtick or <"
            (Log.shardPath raw)
    whyOf raw =
        parsedOr ("why " <> raw) "a why is one line, not blank" (parseNonBlank raw)
    requirementAdd =
        freeText
            "add"
            "Add a requirement at any step, under the next id the run never used"
            $ ( \source text ->
                    OnRun . Record . AddsRequirement
                        <$> ( Requirement.Requirement
                                <$> parsedOr
                                    ("--source " <> source)
                                    ("a source is " <> choices Requirement.sourceText)
                                    (parseByName Requirement.sourceText source)
                                <*> requirementTextOf text
                            )
              )
                <$> textOption
                    "source"
                    (choices Requirement.sourceText)
                    "where it comes from: the plan, a decision, a security topic, or the reviewed PR's body or linked issue"
                <*> sentence "<text>"
    requirementChange =
        freeText "change" "Change a live requirement's text: its next version" $
            ( \raw text ->
                OnRun . Record . Plain
                    <$> (RequirementChanged <$> requirementIdOf raw <*> requirementTextOf text)
            )
                <$> textArgument "<id>"
                <*> sentence "<text>"
    requirementDrop =
        sub "drop" "Drop a live requirement: its id is never used again" $
            fmap (OnRun . Record . Plain . RequirementDropped) . requirementIdOf
                <$> textArgument "<id>"
    relaySuccessor =
        sub
            "successor"
            "Whether a successor session may start, recorded: exit 0 lets the launcher start it, in the directory its successor dir: line names"
            ( ( \name tmux platform -> RelaySuccessor <$> (Successor <$> name <*> tmux <*> platform)
              )
                <$> launcherField
                    "session-name"
                    "<name>"
                    "the successor's Remote Control session name"
                <*> launcherField "tmux-session" "<session>" "the tmux session it runs in"
                <*> launcherField "platform" "<platform>" "the platform it starts on"
            )
    wakeArm =
        sub
            "arm"
            "Arm the sleeper: exit 0 for a live run, logged; exit 1 for none, which needs no sleeper"
            (pure (Right (Wake Arm)))
    wakeEnded =
        sub
            "ended"
            "Whether a child the lead spawned ended since the arm, read only: exit 0 names it; exit 1 for none"
            (pure (Right (Wake Poll)))
    wakeCheck =
        sub
            "check"
            "Check the run, logged: exit 2 wakes the lead, with what to tell it on stderr; exit 0 lets it sleep"
            (pure (Right (Wake Check)))
    relayEnded =
        sub
            "ended"
            "The predecessor session ended, after its successor started"
            (pure (Right RelayEnded))
    launcherField flag meta about =
        ( \raw ->
            parsedOr
                ("--" <> Text.pack flag <> " " <> raw)
                "one line, not blank"
                (parseNonBlank raw)
        )
            <$> textOption flag meta about
    reviewerDrop =
        sub "drop" "Drop a group's reviewer, G<n>: its id is never used again" $
            fmap (OnRun . Record . Plain . ReviewerDropped) . slotOf
                <$> textArgument "<id>"
    reviewerSpawned =
        sub
            "spawned"
            "A worker was sent to the reviewer: when the spawn hook missed it"
            $ fmap (\reviewer -> OnRun (Record (Plain (ReviewerMoved reviewer ReviewerSent))))
                . slotOf
                <$> textArgument "<id>"
    -- Only the role a reviewer runs as works it; a slice's job's role is checked as its hand-back records.
    workedBy role = \case
        Left raw -> WorkedSlice <$> sliceIdOf raw
        Right raw ->
            slotOf raw >>= \reviewer -> case Reviewer.roleOf reviewer.reviewer of
                worker
                    | worker == role -> Right (WorkedReviewer reviewer)
                    | otherwise ->
                        Left
                            ( usage
                                ("--reviewer " <> raw)
                                ( "only the role a reviewer runs as ends it: state handback "
                                    <> roleText worker
                                    <> " --reviewer "
                                    <> raw
                                )
                            )
    slotOf raw =
        parsedOr
            ("reviewer " <> raw)
            "a reviewer's id is a lane's name or G<n>, then @<shard> on a planned shard, as state show lists it"
            (parseSlot raw)
    requirementIdOf raw =
        parsedOr
            ("requirement " <> raw)
            "a requirement's id is R<number>, as state requirements prints it"
            (Requirement.parseRequirementId raw)
    requirementTextOf raw =
        parsedOr
            ("text " <> raw)
            "a requirement is one line, not blank"
            (parseNonBlank raw)
    sliceAfter = textOption "after" "<id>,...|none" "the slices it waits on to merge"
    sliceDeps = afterOf newSliceId
    -- The ids an @--after@ lists, by the id's own rule.
    afterOf newId raw =
        first (usage ("--after " <> raw)) (toList <$> parseNamesOrNone newId raw)
    briefOf raw =
        parsedOr ("brief " <> raw) "a brief is one line, not blank" (parseNonBlank raw)
    baseOption =
        textOption
            "base"
            "on_default|on_epic:<name>|on_task:<id>"
            "what the task's branch starts from"
    branchOption = textOption "branch" "<branch>" "the task's branch"
    fuelOption = textOption "fuel" (choices fuelName) "the Fuel its child run takes"
    titleOf raw =
        parsedOr ("title " <> raw) "a title is one line, not blank" (parseNonBlank raw)
    baseOf raw = parsedOr ("--base " <> raw) ("a base is " <> baseTextForms) (parseBase raw)
    fuelOf = named "fuel" parseFuel
    factSwitch name = (\on -> [name | on]) <$> Optparse.switch (Optparse.long (Text.unpack name))
    groupsOf raw =
        parsedOr ("--groups " <> raw) "a count, from 0" (readMaybe (Text.unpack raw))
    -- A fresh agent reads the handover's words alone: none may be blank.
    said flag =
        parsedOr
            flag
            "a fresh agent resumes from it: one character at least that is no space"
            . parseVerbatim
    nextStep hiding =
        Optparse.strOption
            ( Optparse.long "next"
                <> Optparse.metavar "<step>"
                <> Optparse.help "a next step, once per step"
                <> hiding
            )
    footer =
        [ "kinds: " <> choices kindName
        , "stop reasons: " <> choices reasonText
        , "roles: " <> Text.unwords (map roleText (agentRoles steps))
        , "areas (a fixer's Touches: line): " <> choices areaText
        , ""
        , "Exit 0 ok; 2 bad usage, a bad log line or a refused event; 1 a git or disk failure."
        , "Exit 3: state report review's run is not finished, or no run reviews the PR."
        , "A refusal prints `state <command>: what - why`, then `fix: <command>`."
        , "Run 'state <command> --help' for a command's arguments."
        ]
    -- The one full statement of which row holds a fact: the skills point here.
    recordFooter =
        [ "A commit event records HEAD. Record a fact by the first row that fits:"
        , "- user_needed '<text>' the moment the user must act by hand. It tells no one: still ask or hand back. Then user_needed <run:seq> --done once done."
        , "- instructed <kind> '<words>' for the user's words verbatim. goal: what to build, only when the user changes it; scope: what is in or out; rule: a standing do or don't; permission: what the user allows. --replaces <seq> retires an earlier one."
        , "- state note --topic <topic> " <> tierChoice <> " '<text>' for prose context."
        , "- stopgap <key> <json> --reason "
            <> slotName WhySlot
            <> " for a keyed value read back later, only when no typed row fits; stopgap <key> --unset --reason "
            <> slotName WhySlot
            <> " when it ends."
        , "Never a secret in any row. Single quotes keep the words verbatim in the shell."
        ]
    -- A bullet's lines after its first hang under its text.
    paragraph line =
        hang
            (if "- " `Text.isPrefixOf` line then 2 else 0)
            (fillSep (map pretty (Text.words line)))
    anyRole = agentRoles steps <> map (.name) Role.roles
    sub name about parser = Optparse.command name (Optparse.info parser (Optparse.progDesc about))
    -- Its last words are free text, which may start with a dash: an option it does not take is a word.
    freeText name about parser =
        Optparse.command
            name
            (Optparse.info parser (Optparse.progDesc about <> Optparse.forwardOptions))
    raiseOption = textOption "raise" "security" "raise the question to a Security one first"
    raising = \case
        Nothing -> Right AsAsked
        Just "security" -> Right ToSecurity
        Just other -> Left (usage ("--raise " <> other) "a question is only raised to security")
    basisOf raw = case Text.stripPrefix "obvious:" raw of
        Just why -> Obvious <$> oneLine (Text.strip why)
        Nothing ->
            AnsweredBy
                <$> parsedOr
                    ("--basis " <> raw)
                    "an event id such as r7f2:12, or obvious:<why>"
                    (parseEventId raw)
    above = \case
        "user" -> Right TheUser
        raw -> ParentRun <$> runId raw
    askOf kind from to labels question = case (from, to) of
        (Nothing, Nothing) -> own ByRow
        (Nothing, Just "user") -> own ToUser
        (Nothing, Just other) -> Left (usage ("--to " <> other) "a question is only sent to the user")
        (Just _, Just _) ->
            Left
                ( usage
                    "--to with --from"
                    "only the run's own question is sent up at once; a worker's or a child's is triaged here"
                )
        (Just raw, Nothing) ->
            OnRun
                <$> ( AskFrom
                        <$> kindOf kind
                        <*> asker steps (agentRoles steps) raw
                        <*> oneLine question
                        <*> labels
                    )
      where
        own route =
            OnRun
                <$> (AskOwn <$> kindOf kind <*> pure route <*> oneLine question <*> labels)
    answerOf qid mode words' by = case (mode, by) of
        (AsChosen, _) -> OnRun . Answer qid (Chose words') <$> traverse above by
        (AsOther, _) -> OnRun . Answer qid (Other words') <$> traverse above by
        (AsPark, Nothing) -> OnRun . Park qid <$> oneLine words'
        (AsPark, Just _) ->
            Left (usage "--park with --by" "a park is the run's own: it names no one above")
    oneWordEach qid = \case
        [] -> Right qid
        _ : _ ->
            Left
                ( Failure
                    BadInput
                    "--answer, --why and --cost"
                    "each takes one word: quote a longer one"
                    (pure ("state rule " <> qid <> " --answer \"<a>\" --why \"<w>\" --cost \"<c>\""))
                )

{- | An artifact's location and kind, as typed: text that is an absolute URI
is a URL, any other a path. A kind that does not fit the location is
refused, before anything is read or written.
-}
locationOf :: Text -> Text -> Either Failure (Location FilePath)
locationOf raw kind = case (parseUri raw, parseByName fileKindText kind, parseByName urlKindText kind) of
    (Just uri, _, Just urlKind) -> Right (AtUrl urlKind uri)
    (Just _, Just _, Nothing) ->
        Left
            ( Failure
                BadInput
                ("--kind " <> kind)
                ("a URL's kind is " <> choices urlKindText)
                ( pure
                    ( "state artifact "
                        <> quotedWord raw
                        <> " --kind <kind> "
                        <> tierChoice
                        <> ", or "
                        <> quotedWord ("./" <> raw)
                        <> " for a file"
                    )
                )
            )
    (Nothing, Just fileKind, _) -> Right (AtPath fileKind (Text.unpack raw))
    (Nothing, Nothing, Just _) ->
        Left
            ( Failure
                BadInput
                raw
                ("a " <> kind <> " is a URL: " <> uriRule)
                (pure ("state artifact <url> --kind " <> kind <> " " <> tierChoice))
            )
    (_, Nothing, Nothing) ->
        Left
            ( usage
                ("no artifact kind " <> kind)
                ( "a file's kind is "
                    <> choices fileKindText
                    <> ", a URL's "
                    <> choices urlKindText
                )
            )

{- | A task @state task add@ adds, its options not given at their defaults:
no dependency, no QA, light, no security work, its own PR, a plan its child
confirms, in the run's repo and a worktree of its child's choosing, an
engineer's flow.
-}
newTask :: TaskId -> NonBlank -> Base -> Branch -> Fuel -> Task
newTask taskId title base branch fuel =
    Task
        { id = taskId
        , title
        , deps = []
        , base
        , branch
        , fuel
        , qa = False
        , heavy = False
        , security = Set.empty
        , shape = OwnPr
        , plan = ChildConfirms
        , repo = Nothing
        , worktree = Nothing
        , flow = defaultFlow
        }

{- | The options @state task add@ and @state task change@ share: each given
sets its field, the rest are left as they are. A repo or worktree once set
is not unset: a task's next breakdown names it afresh.
-}
taskOptions :: Absent -> Optparse.Parser (Either Failure (Task -> Task))
taskOptions absent =
    fmap (foldr (.) id) . sequence
        <$> sequenceA
            [ setting afterOf (\deps task -> task {deps})
                <$> optional
                    ( textOption
                        "after"
                        "<id>,...|none"
                        (defaulted "none" "the tasks it waits on to merge")
                    )
            , setting (yesNo "--qa") (\qa task -> task {qa})
                <$> optional (textOption "qa" "yes|no" (defaulted "no" "its child runs QA"))
            , setting (yesNo "--heavy") (\heavy task -> task {heavy})
                <$> optional
                    (textOption "heavy" "yes|no" (defaulted "no" "advisory: the work is heavy"))
            , setting securityOf (\security task -> task {security})
                <$> optional
                    ( textOption
                        "security"
                        ("<" <> choices topicText <> ">,...|none")
                        (defaulted "none" "the security-sensitive work its brief flags")
                    )
            , setting shapeOf (\shape task -> task {shape})
                <$> optional
                    ( textOption
                        "shape"
                        "own_pr|round_on:<url>"
                        (defaulted "own_pr" "its own PR, or a round on an open one")
                    )
            , setting (named "plan" (parseByName planName)) (\plan task -> task {plan})
                <$> optional
                    ( textOption
                        "plan"
                        (choices planName)
                        (defaulted "child_confirms" "who settles its plan: its child, or you already")
                    )
            , setting repoOf (\repo task -> task {repo = Just repo})
                <$> optional (textOption "repo" "<owner/name>" "the GitHub repo its work lands in")
            , setting worktreeOf (\worktree task -> task {Artifact.worktree = Just worktree})
                <$> optional (textOption "worktree" "<path>" "the worktree its child run starts in")
            , setting flowNamed (\flow task -> task {Artifact.flow})
                <$> optional
                    ( textOption
                        "flow"
                        (choices Codec.flowText)
                        (defaulted "engineer" "the flow its child run follows")
                    )
            ]
  where
    defaulted value about = case absent of
        TakesDefault -> about <> " (default " <> value <> ")"
        KeepsField -> about
    afterOf raw = first (usage ("--after " <> raw)) (toList <$> depsOf raw)
    yesNo flag = \case
        "yes" -> Right True
        "no" -> Right False
        raw -> Left (usage (flag <> " " <> raw) "it is yes or no")
    securityOf raw =
        parsedOr
            ("--security " <> raw)
            ("the topics are " <> choices topicText <> ", comma-separated, or none")
            ( either
                (const Nothing)
                Just
                (parseNamesOrNone (\t -> maybe (Left t) Right (parseByName topicText t)) raw)
            )
    shapeOf raw = case Text.breakOn ":" raw of
        ("own_pr", "") -> Right OwnPr
        ("round_on", url) | Just pr <- parsePrUrl (Text.drop 1 url) -> Right (RoundOn pr)
        _ ->
            Left
                ( usage
                    ("--shape " <> raw)
                    ("a shape is own_pr or round_on:<" <> prUrlRule <> ">")
                )
    worktreeOf raw =
        parsedOr
            ("--worktree " <> raw)
            ("a worktree is " <> Text.pack shellPathRule)
            (shellPath (Text.unpack raw))

{- | What an option left out does: @add@ gives the field 'newTask''s
default, @change@ keeps the field as it is, so its help names no default.
-}
data Absent = TakesDefault | KeepsField

-- | An option's edit: given, its parse sets the field; absent, the task is as it was.
setting ::
    (Text -> Either Failure a) ->
    (a -> Task -> Task) ->
    Maybe Text ->
    Either Failure (Task -> Task)
setting parse set = maybe (Right id) (fmap set . parse)

repoOf :: Text -> Either Failure Repo
repoOf raw =
    parsedOr
        ("--repo " <> raw)
        "a repo is <owner>/<name>, as gh names it"
        (parseRepo raw)

resumeArgs :: Optparse.Parser (Either Failure Command)
resumeArgs =
    (\run reopen -> (`InitResume` reopen) <$> runId run)
        <$> textOption
            "resume"
            "<run>"
            "the run to take over, with its notes restored: it stays in its worktree while that is one, else moves here"
        <*> optional
            ( textOption
                "reopen"
                "<why>"
                "a stopped run goes on where it stopped, saying why"
            )

initArgs :: Optparse.Parser (Either Failure Command)
initArgs =
    init'
        <$> textOption "notes" "<dir>" "the directory of the run's notes, an absolute path"
        <*> optional flowOption
        <*> optional (textOption "parent" "<run>" "a child run's parent run")
        <*> optional
            (textOption "task" "<id>" "the task of the parent's fan-out this child run takes")
        <*> optional
            ( textOption
                "pr"
                "<url>"
                "the open PR a user's run takes another round on, or a review run reviews"
            )
        <*> optional
            (textOption "base" "<ref>" "a review run's base: it reviews the diff from it")
        <*> Optparse.switch
            ( Optparse.long "child"
                <> Optparse.help
                    "a subagent's run whose spawner holds no run to link: it hands everything back"
            )
        <*> optional (textOption "goal" "<goal>" "the run's goal, word for word")
  where
    init' notesRaw flowRaw parentRaw taskRaw prRaw baseRaw child goalRaw = do
        notes <- notesDir notesRaw
        goal <-
            traverse
                ( parsedOr
                    "--goal"
                    "the run's goal is the user's words: one character at least that is no space"
                    . parseVerbatim
                )
                goalRaw
        flowName <- traverse flowNamed flowRaw
        flow <- case (ledOf <$> flowName, prRaw, baseRaw) of
            (Just Nothing, Just pr, Nothing) -> Just . Reviews . ReviewsPr <$> roundPr pr
            (Just Nothing, Nothing, Just base) -> Right (Just (Reviews (ReviewsFrom (Branch base))))
            (Just Nothing, Just _, Just _) ->
                Left
                    ( usage
                        "--pr with --base"
                        "a review run reviews a PR or the diff from a base, not both"
                    )
            (Just Nothing, Nothing, Nothing) -> Left untargetedReview
            (_, _, Just _) -> Left (usage "--base" "only a review run, --flow review, takes a base")
            (Just (Just led), _, Nothing) -> Right (Just (Leads led))
            (Nothing, _, Nothing) -> Right Nothing
        let mine = if child then FromCaller else FromUser
            -- A review run's PR is what it reviews, not one it takes a round on.
            roundOn = case flow of
                Just (Reviews _) -> Nothing
                Just (Leads _) -> prRaw
                Nothing -> prRaw
        origin <- case (roundOn, parentRaw, taskRaw) of
            _ | child, any isJust [parentRaw, taskRaw] -> Left childWithParent
            (Nothing, Nothing, Nothing) -> Right (mine OwnPr)
            (Just pr, Nothing, Nothing) -> mine . RoundOn <$> roundPr pr
            (Just _, _, _) ->
                Left
                    (usage "--pr with --parent" "a child run takes its PR from its parent's task")
            (Nothing, Just run, Just task) -> (\r -> FromParent (Parent r (InFan (Tasked (TaskId task))))) <$> runId run
            (Nothing, Just run, Nothing) -> (\r -> FromParent (Parent r Direct)) <$> runId run
            (Nothing, Nothing, Just _) ->
                Left
                    ( usage
                        "--task without --parent"
                        "a child run names its parent's run, and its task at a fan-out"
                    )
        Right (Init InitArgs {notes, flow, origin, goal})
    childWithParent =
        usage
            "--child with --parent"
            "a --child run links to no parent run; a linked child names --parent alone, and --task at a fan-out"
    roundPr raw =
        maybe
            ( Left
                ( Failure
                    BadInput
                    ("--pr " <> raw)
                    ("the PR is " <> prUrlRule)
                    (pure "state init --notes <dir> --pr https://github.com/<owner>/<repo>/pull/<n>")
                )
            )
            Right
            (parsePrUrl raw)

-- | One subcommand per event the table holds, its flags its options.
recordEvent :: ScopePath -> Optparse.Parser (Either Failure Command)
recordEvent scope = Optparse.hsubparser (Optparse.metavar "EVENT" <> foldMap event recordables)
  where
    event r =
        Optparse.command
            (Text.unpack r.name)
            ( Optparse.info
                (recording r <$> positionals r <*> flags r)
                (Optparse.progDesc (Text.unpack (describe r)) <> freeWords r)
            )
    recording r positional options =
        OnRun . Record <$> first (refused r) (r.parse (Args scope positional options))
    refused r why =
        Failure
            BadInput
            ("record " <> qualified r)
            why
            (pure (Text.strip ("state record " <> qualified r <> " " <> usageOf r)))
    qualified r = qualifyText scope r.name
    positionals r
        | Text.null r.positional = pure []
        | otherwise = many (textArgument r.positional)
    flags r = concat <$> traverse flag r.flags
    flag f = case f.arity of
        -- The event's parse refuses it missing, with a fix line optparse's own "Missing:" lacks.
        Required -> toList <$> optional (valued f)
        Optional -> toList <$> optional (valued f)
        Repeated -> many (valued f)
        -- A switch given is an option with no value, as 'State.Protocol.Record.switched' reads it.
        Switch ->
            (\on -> [(f.name, "") | on])
                <$> Optparse.switch (Optparse.long (Text.unpack f.name))
    valued f =
        (f.name,)
            <$> Optparse.strOption
                (Optparse.long (Text.unpack f.name) <> Optparse.metavar (Text.unpack f.value))
    -- An event's positionals may be free text, which may start with a dash.
    freeWords r = if Text.null r.positional then mempty else Optparse.forwardOptions
    describe r = if Text.null (usageOf r) then "no arguments" else usageOf r

{- | A block of the flow, by @--flow@, or a role's Fuel rows, by @--role@:
@fuel@ takes a role and no flow, every other block a flow and no role.
-}
renderOf :: Maybe Text -> Maybe Text -> Maybe Text -> Either Failure Command
renderOf block flow fuelRole
    | block == Just fuelBlock = case (fuelRole, flow) of
        (Just raw, Nothing) -> RenderFuel <$> fuelRoleNamed raw
        (Just _, Just other) -> Left (usage ("fuel --flow " <> other) "fuel takes --role, not --flow")
        (Nothing, _) -> Left (usage "fuel with no --role" ("--role is one of " <> fuelRoleChoices))
    | otherwise = case fuelRole of
        Just raw -> Left (usage ("--role " <> raw) "only fuel takes --role")
        Nothing ->
            Render
                <$> maybe (Right States) (named "block" (parseByName blockName)) block
                <*> flowOf flow
  where
    fuelRoleNamed raw =
        parsedOr
            ("no role " <> raw)
            ("--role is one of " <> fuelRoleChoices)
            (lookup raw [(fuelRoleName r, r) | r <- fuelRoles])

-- | Every role's name, as a usage line offers them: @a|b|c@.
fuelRoleChoices :: Text
fuelRoleChoices = Text.intercalate "|" (map fuelRoleName fuelRoles)

-- | The block that prints a role's Fuel rows, apart from 'Block' as it takes a role, not a flow.
fuelBlock :: Text
fuelBlock = "fuel"

flowOption :: Optparse.Parser Text
flowOption = textOption "flow" (choices Codec.flowText) "the flow (default engineer)"

flowOf :: Maybe Text -> Either Failure FlowName
flowOf = maybe (Right defaultFlow) flowNamed

flowNamed :: Text -> Either Failure FlowName
flowNamed = named "flow" (parseByName Codec.flowText)

textOption :: String -> Text -> String -> Optparse.Parser Text
textOption name value about =
    Optparse.strOption
        ( Optparse.long name
            <> Optparse.metavar (Text.unpack value)
            <> Optparse.help about
        )

-- | Each @--label@ given, none to many: a repeat is one label.
labelsOption :: Optparse.Parser (Either Failure (Set RunLabel))
labelsOption =
    fmap Set.fromList . traverse labelOf
        <$> many
            ( textOption
                "label"
                "<l>"
                "a label to select it by later, as state sql reads the labels table; repeatable"
            )
  where
    labelOf raw =
        parsedOr
            ("--label " <> raw)
            "a label is 1 to 63 ASCII letters, digits, -, _ or ., a letter or digit at each end"
            (parseRunLabel raw)

textArgument :: Text -> Optparse.Parser Text
textArgument value = Optparse.strArgument (Optparse.metavar (Text.unpack value))

-- | One or more words, joined: a shell user need not quote a sentence.
sentence :: Text -> Optparse.Parser Text
sentence value = Text.unwords <$> some (textArgument value)

-- | The usage failure, with @state help@ as the fix.
usage :: Text -> Text -> Failure
usage what why = Failure BadInput what why (pure "state help")

{- | @--tier@, optional to the grammar: a missing one is 'tierOf''s
failure with a fix per tier, where optparse's would name none.
-}
tierOption :: Optparse.Parser (Maybe Text)
tierOption =
    optional
        ( textOption
            "tier"
            (choices tierText)
            "how much it matters to a fresh agent resuming the run"
        )

{- | The tier typed, else a failure whose fixes are this argv again with
each tier, most important first: the agent picks, no tier is chosen for it.
-}
tierOf :: [Text] -> Maybe Text -> Either Failure Tier
tierOf argv = \case
    Just raw -> named "tier" (parseByName tierText) raw
    Nothing ->
        Left
            ( Failure
                BadInput
                "--tier"
                ("a note or artifact names its tier: " <> choices tierText)
                (fmap fix (minBound :| [succ minBound ..]))
            )
  where
    fix tier = rerunWith ["--tier", tierText tier] argv `commented` tierMeaning tier

{- | This argv again as one shell line, these words added right after its
subcommand word: past a @--@ they would be text.
-}
rerunWith :: [Text] -> [Text] -> Text
rerunWith added argv =
    "state " <> Text.unwords (map Artifact.shellWord (subcommand <> added <> rest))
  where
    (subcommand, rest) = splitAt 1 argv

-- | A parse's value, else the usage failure: what is wrong, and why.
parsedOr :: Text -> Text -> Maybe a -> Either Failure a
parsedOr what why = maybe (Left (usage what why)) Right

oneLine :: Text -> Either Failure OneLine
oneLine raw =
    parsedOr
        "a line break"
        "answers, reasons and questions are one line each"
        (parseOneLine raw)

-- | A tier and its facts as @state reviewers@ takes them, refused as @review_plan.done@ refuses them.
tieredNamed :: (Text -> Bool) -> Text -> Either Failure Tiered
tieredNamed on raw = case tieredBy on raw of
    Right tiered -> Right tiered
    Left (NoTier _) -> Left (usage ("no tier " <> raw) ("one of " <> tierChoices))
    Left TrivialSensitive ->
        Left
            ( usage
                "--trivial on a sensitive diff"
                "a sensitive diff is never trivial: drop --trivial"
            )
    Left SweepOffDocs ->
        Left
            ( usage
                ("--sweep-hit on a " <> raw <> " diff")
                "only a docs-only diff is swept: drop --sweep-hit"
            )

named :: Text -> (Text -> Maybe a) -> Text -> Either Failure a
named what parse raw =
    parsedOr
        ("no " <> what <> " " <> raw)
        ("see the " <> what <> "s state help lists")
        (parse raw)

runId :: Text -> Either Failure RunId
runId = named "run id" parseRunId

sliceIdOf :: Text -> Either Failure SliceId
sliceIdOf raw = first (usage raw) (newSliceId raw)

shardIdOf :: Text -> Either Failure ShardId
shardIdOf raw = first (usage raw) (newShardId raw)

-- | A line's seq, as @recorded <seq>@ and the log print it.
seqOf :: Text -> Either Failure Natural
seqOf raw =
    parsedOr
        ("seq " <> raw)
        "a seq is a line's number in the log, from 1"
        (readMaybe (Text.unpack raw))

-- | An @--until@ seq: a line's, so from 1.
untilOf :: Text -> Either Failure Until
untilOf raw =
    seqOf raw >>= \case
        0 ->
            Left (usage ("--until " <> raw) "a seq is a line's number in the log, from 1")
        n -> Right (Until n)

-- | A kind in any case: the hand-back's @NEEDS_DECISION <Kind>@ alone is spelled exactly.
kindOf :: Text -> Either Failure Kind
kindOf raw =
    parsedOr
        ("no kind " <> raw)
        ("one of " <> choices kindName)
        (parseByName (Text.toLower . kindName) (Text.toLower raw))

-- | A role of the family of one of these roles, as named: a family's member is its own role.
knownRole :: Steps -> [AgentRole] -> Text -> Either Failure AgentRole
knownRole steps roles raw
    | inFamilies steps roles raw = Right (AgentRole raw)
    | otherwise =
        Left
            (usage ("no role " <> raw) ("one of " <> Text.unwords (map roleText roles)))

{- | A role a step runs as, else a child run by its id: a run id never names a
role, which the step table spells in full.
-}
asker :: Steps -> [AgentRole] -> Text -> Either Failure Asker
asker steps roles raw
    | inFamilies steps roles raw = Right (Subagent (AgentRole raw))
    | otherwise = ChildRun <$> runId raw

-- | Whether the role named is in the family of one of these roles.
inFamilies :: Steps -> [AgentRole] -> Text -> Bool
inFamilies steps roles raw = familyOf steps (AgentRole raw) `elem` roles

{- | A run's notes dir, one spelling of it: the log's start and the same-dir
check both hold this value. Unquoted, as the brief's init line prints it, and
a later reader runs in another directory than init did.
-}
notesDir :: Text -> Either Failure ShellPath
notesDir raw =
    parsedOr
        ("--notes " <> raw)
        ("the notes dir is " <> Text.pack shellPathRule)
        (shellPath (dropTrailingPathSeparator (normalise (Text.unpack raw))))

blockName :: Block -> Text
blockName = \case
    States -> "states"
    Mermaid -> "mermaid"
    Kinds -> "kinds"
    StopRule -> "stop-rule"
    PlanWrong -> "plan-wrong"
    HooksRule -> "hooks"
    InitLine -> "init"
    Gaps -> "gaps"
    ReviewHandback -> "review-handback"

-- | A fix line adding a requirement the plan states.
requirementAddFix :: Text
requirementAddFix = "state requirement add --source plan " <> slot TextSlot

-- | A log whose first line starts no run: it has no flow to explain against.
notStarted :: Failure
notStarted =
    Failure
        BadInput
        "the log"
        "its first line is not started"
        (pure ("state init --notes " <> slot NotesSlot))

{- | A refusal a command logs as @refused@, or only tells when no run may
take it: the fold's, or one the command meets before it folds. A parse or
usage failure is none: it logs nothing and has no code.
-}
data CommandRefusal
    = FoldRefused Refusal
    | -- | A file the command reads is missing, or may not be read.
      FileUnreadable AbsPath
    | -- | Evidence naming a line no run stores: the run, and the seq.
      UnknownEvent EventRef
    | {- | A need's close naming a line of a run outside the caller's run
      tree, the store lacking it too: the line, the caller's run, and its
      open needs. Only told, as neither run may take it.
      -}
      OutsideRunTree EventRef RunId [EventRef]
    | -- | A @state sql@ statement not run. Only told, as no run takes it.
      SqlRefused SqlRefusal
    | {- | A final pick judging these requirements not met while a Re-review
      is left. The fold takes it, so a log that holds one still replays.
      -}
      ReReviewLeft (NonEmpty Requirement.RequirementId)
    | {- | A pick that does not fit the fix slices live now
      ('Fold.fixSlicing'). The fold takes it, so a log that holds one still
      replays.
      -}
      FixSliceRefused Fold.FixSlicing
    | {- | A slice change to another worker's role once a worker was sent
      to the slice ('Fold.jobChanged'). The fold takes it, so a log that
      holds one still replays.
      -}
      SliceJobFixed Slice
    | {- | A @review_plan.done@ of a review run with no parent while no
      requirement is live: its verdict would judge nothing.
      -}
      NoRequirement
    | {- | A @review_plan.done@ whose plants leave more live reviewers than
      the cap at the run's Fuel, and how many shards a plan may have within
      it ('Reviewer.shardsFit'). The fold takes them, so a log planted past
      today's cap still replays.
      -}
      ReviewersPastCap Reviewer.PastCap Natural
    | {- | A @review_plan.done@ that leaves these skeptics' causes with no
      reviewer to answer for them ('Cause.unownedCauses'). The fold takes
      it, so a log older than owners still replays.
      -}
      UnownedCauses (NonEmpty Cause.Unowned)
    | {- | A shard added or dropped, or a path deferred, away from
      @review_plan@: its reviewers are planted as that step ends, so a plan
      changed later has none.
      -}
      ShardOutsidePlan
    | {- | A cause's owner named away from @review_plan@: @review_plan.done@
      checks each owner against its plants, so an owner named later is
      never checked.
      -}
      OwnerOutsidePlan
    | -- | An escape hatch ('hatchOf') in a strict run: its hooks and edges alone move it.
      StrictHatch Hatch
    | {- | A strict review's research loop's @enough@ while none of its
      researchers handed back @READY@ with facts ('Fold.qualifies'): the loop.
      -}
      UnreadyResearch Name
    | {- | A review's research loop's @research@, a respawn, once its gather
      made this many, its cap ('Fold.researchRespawnCap'): the run stops.
      -}
      ResearchSpent Natural
    | {- | A triage's decision that does not hold: a keep on no live
      requirement, a duplicate of a finding not kept, or a false positive
      whose line the reviewed head lacks. The fold takes it, so every log
      replays.
      -}
      TriageRefused Log.TriageRefusal
    deriving stock (Eq, Show)

{- | The escape hatch a command is, if any: a move the run's hooks or its
graph's edges make, made by hand. A strict run refuses each one
('StrictHatch'), and no fix line a strict run prints names one. A worker's
spawn and hand-back recorded by hand are hatches whatever recorded them
before: the hook records both.
-}
hatchOf :: Command -> Maybe Hatch
hatchOf = \case
    HandbackOf {} -> Just PipedHandback
    OnRun command -> case command of
        Override {} -> Just Strictness.Override
        Void {} -> Just Strictness.Void
        Record recording -> recordingHatch recording
        RecordUnknown {} -> Nothing
        Brief {} -> Nothing
        BriefSelf -> Nothing
        ShowRun -> Nothing
        AskOwn {} -> Nothing
        AskFrom {} -> Nothing
        RuleOn {} -> Nothing
        Forward {} -> Nothing
        Retry {} -> Nothing
        Answer {} -> Nothing
        Park {} -> Nothing
        StopRun {} -> Nothing
        Pending -> Nothing
        ListRequirements -> Nothing
        NoteOn {} -> Nothing
        MoveEpic {} -> Nothing
        RaiseFrom {} -> Nothing
    Init {} -> Nothing
    InitResume {} -> Nothing
    Next _ -> Nothing
    Render {} -> Nothing
    RenderFuel {} -> Nothing
    Help -> Nothing
    ListRoles -> Nothing
    Move {} -> Nothing
    Dump {} -> Nothing
    Tasks -> Nothing
    HandOver {} -> Nothing
    RelaySuccessor {} -> Nothing
    RelayEnded -> Nothing
    Wake {} -> Nothing
    ShowArtifact {} -> Nothing
    Register {} -> Nothing
    Resume {} -> Nothing
    ChangeGap {} -> Nothing
    Report {} -> Nothing
    ReportReview {} -> Nothing
    Sql {} -> Nothing
    Reviewers {} -> Nothing
    ConcernRaise {} -> Nothing
    MergeSlice {} -> Nothing

-- | The hatch a @state record@ is: a worker's spawn or hand-back the hook records.
recordingHatch :: Recording -> Maybe Hatch
recordingHatch = \case
    Plain event -> eventHatch event
    MovesSlice _ move -> case move 1 of
        WorkerSent _ -> Just HandSpawn
        WorkerEnded {} -> Just PipedHandback
        WorkerStopped -> Nothing
        SliceMerged _ _ -> Nothing
        WorktreeCut _ -> Nothing
    AtHead {} -> Nothing
    NamesFile _ _ event -> eventHatch event
    Filing {} -> Nothing
    OnTask {} -> Nothing
    OnChild {} -> Nothing
    AddsTask {} -> Nothing
    ChangesTask {} -> Nothing
    HeadOf {} -> Nothing
    OnTasks {} -> Nothing
    NeedDone {} -> Nothing
    MovesTask {} -> Nothing
    AddsSlice {} -> Nothing
    ChangesSlice {} -> Nothing
    AddsRequirement {} -> Nothing
    Judging {} -> Nothing
    JoinsFix event -> eventHatch (event Set.empty)
    Picking {} -> Nothing
    Triaging {} -> Nothing

{- | The hatch an event recorded by hand is: a step's spawn or hand-back, or
a reviewer's. Of the many events a command records, only these are the
hooks' to record.
-}
eventHatch :: Event -> Maybe Hatch
eventHatch = \case
    Took _ outcome -> outcomeHatch (Catalog.outcomeEvent outcome).outcome
    ReviewerMoved _ move -> case move of
        ReviewerSent -> Just HandSpawn
        ReviewerHandedBack {} -> Just PipedHandback
    Event.Started {} -> Nothing
    Event.Extended {} -> Nothing
    Event.Gapped {} -> Nothing
    Event.Stopped {} -> Nothing
    Event.Reopened {} -> Nothing
    Event.Overridden {} -> Nothing
    Event.Refused {} -> Nothing
    Event.Asked {} -> Nothing
    Event.RetaggedSecurity {} -> Nothing
    Event.RuledOn {} -> Nothing
    Event.Forwarded {} -> Nothing
    Event.Answered {} -> Nothing
    Event.QuestionParked {} -> Nothing
    Event.Spawning {} -> Nothing
    Event.Spawned {} -> Nothing
    Event.Resumed {} -> Nothing
    Event.Gone {} -> Nothing
    Event.HandedBack {} -> Nothing
    Event.TaskMoved {} -> Nothing
    Event.Held {} -> Nothing
    Event.ActedOn {} -> Nothing
    Event.TaskAdded {} -> Nothing
    Event.TaskChanged {} -> Nothing
    Event.TaskDropped {} -> Nothing
    Event.Restarted {} -> Nothing
    Event.WorkerHandedBack {} -> Nothing
    Event.AgentEnded {} -> Nothing
    Event.Voided {} -> Nothing
    Event.WorktreeMoved {} -> Nothing
    Event.ArtifactLogged {} -> Nothing
    Event.Noted {} -> Nothing
    Event.Retiered {} -> Nothing
    Event.HandedOver {} -> Nothing
    Event.SessionStarted {} -> Nothing
    Event.GapMoved {} -> Nothing
    Event.GapSourced {} -> Nothing
    Event.SpanStarted {} -> Nothing
    Event.SpanEnded {} -> Nothing
    Event.EpicMoved {} -> Nothing
    Event.TaskHead {} -> Nothing
    Event.TaskBaseChanged {} -> Nothing
    Event.Instructed {} -> Nothing
    Event.UserNeeded {} -> Nothing
    Event.UserNeededDone {} -> Nothing
    Event.StopgapSet {} -> Nothing
    Event.StopgapUnset {} -> Nothing
    Event.SliceAdded {} -> Nothing
    Event.SliceChanged {} -> Nothing
    Event.SliceDropped {} -> Nothing
    Event.SliceMoved {} -> Nothing
    Event.RequirementAdded {} -> Nothing
    Event.RequirementChanged {} -> Nothing
    Event.RequirementDropped {} -> Nothing
    Event.FedBack {} -> Nothing
    Event.ReviewerPlanted {} -> Nothing
    Event.ReviewerDropped {} -> Nothing
    Event.ReviewGathered {} -> Nothing
    Event.CausesListed {} -> Nothing
    Event.CauseOwned {} -> Nothing
    Event.ShardPlanned {} -> Nothing
    Event.ShardDropped {} -> Nothing
    Event.FileDeferred {} -> Nothing
    Event.FileReviewed {} -> Nothing
    Event.ConcernDropped {} -> Nothing
    Event.FindingRaised {} -> Nothing
    Event.FindingTriaged {} -> Nothing
    Event.RequirementJudged {} -> Nothing
    Event.Observed {} -> Nothing
    Event.SelfResumed {} -> Nothing

-- | A refusal as the log keeps it, for @next@ and @show@ to warn of.
refusedNote :: OpenGraph -> Strictness -> Fuel -> Node -> CommandRefusal -> Note
refusedNote g strict fuel at refusal =
    Note
        (refusalCode refusal)
        (failure.what <> " - " <> failure.why)
        (Text.intercalate noteFixSeparator (toList failure.fixes))
  where
    failure = explainRefusal g strict fuel at refusal

-- | A logged refusal as the reader sees it: what was refused, then its fixes.
noteLines :: Note -> [Text]
noteLines note = ("refused: " <> note.message) : fixLines (noteFixes note)

-- | A logged refusal's fix lines, each without its @fix: @ ('fixLines' prints them).
noteFixes :: Note -> NonEmpty Text
noteFixes note =
    fromMaybe (pure note.fix) (nonEmpty (Text.splitOn noteFixSeparator note.fix))

{- | The log keeps a note's fix lines in one text, each after the first
behind this: the shape every log holds since a refusal took several fixes.
-}
noteFixSeparator :: Text
noteFixSeparator = "\nfix: "

-- | Fix lines as the reader runs them: each on its own line, behind one @fix: @.
fixLines :: (Foldable t) => t Text -> [Text]
fixLines = map ("fix: " <>) . toList

{- | A command's refusal, as the reader acts on it: what, why, and the
commands to run instead, each one shell line with every value the kernel
knows filled in, and only a 'Slot' for the agent's own.
-}
explainRefusal ::
    OpenGraph -> Strictness -> Fuel -> Node -> CommandRefusal -> Failure
explainRefusal g strict fuel at = \case
    FoldRefused refusal -> explain g strict fuel at refusal
    StrictHatch hatch ->
        Failure
            BadInput
            (hatchText hatch)
            "a review run the user started is strict: its hooks and its graph's edges alone move it"
            (pure (goOn `commented` hatchFix hatch))
    -- No command makes a file: the reader writes it, or names another.
    FileUnreadable path ->
        Failure
            BadInput
            ("file_unreadable " <> Text.pack (absPathText path))
            "it does not exist, or may not be read"
            ( pure
                "# write it first, or name the file at its path, then run the command again"
            )
    UnknownEvent ref ->
        Failure
            BadInput
            ("event " <> eventRefText ref)
            "no run in the store has such a line"
            (pure ("state dump " <> runIdText ref.run `commented` "name a line it prints"))
    OutsideRunTree ref caller open -> outsideRunTree ref caller open
    SqlRefused refusal -> sqlRefused refusal
    ReReviewLeft rids ->
        let unmet = Text.unwords (map Requirement.requirementIdText (toList rids))
         in Failure
                BadInput
                "pick.final"
                ( "a Re-review is left and the pick judges "
                    <> unmet
                    <> " not met: a Not met requirement is fixed and reviewed again"
                )
                ( pure
                    ( Text.unwords
                        ( "state record pick.loop"
                            : [ "--verdict "
                                    <> Requirement.requirementIdText rid
                                    <> "="
                                    <> judgementText Artifact.NotMet
                              | rid <- toList rids
                              ]
                        )
                        `commented` "with the same --row flags: a fixer fixes them, then a re_review checks the fix"
                    )
                )
    FixSliceRefused refusal -> fixSlicingRefused refusal
    SliceJobFixed slice ->
        Failure
            BadInput
            ("slice change " <> sliceIdText slice.id)
            ( "a worker was sent to it, and this job takes a "
                <> roleText (Slice.roleOf slice.job)
                <> ": a slice keeps its worker's role once one was sent"
            )
            ( pure
                ( Slice.dropCommand slice.id
                    <> " && "
                    <> Text.unwords
                        ( ["state slice add", slot IdSlot]
                            <> problemFlags (jobProblems slice.job)
                            <> [slot BriefSlot]
                        )
                        `commented` "a new slice takes the new job"
                )
            )
    NoRequirement ->
        Failure
            BadInput
            "review_plan.done"
            "no requirement is live, and a review with no parent run judges the diff against its own"
            ( pure
                ( requirementAddFix
                    `commented` "one per thing the change must do, from the PR's text and linked issue"
                )
            )
    ReviewersPastCap past shardsFit ->
        Failure
            BadInput
            "review_plan.done"
            ( "its plants leave "
                <> tshow past.slots
                <> " live reviewers, past the cap of "
                <> tshow past.cap
                <> " at the run's Fuel: "
                <> case shardsFit of
                    0 -> "no plan of shards fits it"
                    _ ->
                        tshow (shardsFit * fromIntegral Log.maxShardFiles)
                            <> " files fit, in "
                            <> case shardsFit of
                                1 -> "1 shard"
                                _ -> tshow shardsFit <> " shards"
                            <> " of "
                            <> tshow Log.maxShardFiles
            )
            ( ( atStep g at reviewPlanDone (recordPlan [])
                    `commented` "with fewer requirement groups after it, and the switches it had"
              )
                :| [ shardDropCommand (slot IdSlot)
                        `commented` "fewer shards, as each takes every lane; then record review_plan.done again"
                   ]
            )
    UnownedCauses unowned ->
        Failure
            BadInput
            "review_plan.done"
            ( "each skeptic's cause needs a planted lane's reviewer to answer for it, or a reason none does, and these lack one: "
                <> Text.intercalate ", " (map unownedText (toList unowned))
            )
            ( unowned >>= \cause ->
                let cid = Cause.causeIdText (unownedId cause)
                 in ( causeOwnerCommand cid
                        `commented` "a lane state show lists, @shard after it on a planned shard; then record review_plan.done again"
                    )
                        :| [ causeSettledCommand cid
                                `commented` "when no lane answers for it; then record review_plan.done again"
                           ]
            )
    ShardOutsidePlan ->
        Failure
            BadInput
            "a shard or deferral"
            "a review adds, drops and defers at review_plan, before review_plan.done plants its reviewers"
            (pure (goOn `commented` "a plan changed later gets no reviewer"))
    OwnerOutsidePlan ->
        Failure
            BadInput
            "a cause's owner"
            "a review names each cause's owner at review_plan, where review_plan.done checks it against the planted reviewers"
            (pure (goOn `commented` "an owner named later is never checked"))
    UnreadyResearch loop ->
        Failure
            BadInput
            (nameText loop <> ".enough")
            "a review the user started plans on research: no researcher of the loop handed back READY with its facts after line 1"
            ( pure
                ( goOn
                    `commented` ( "no research yet: record "
                                    <> nameText loop
                                    <> ".research to spawn a researcher, or end your turn while one runs"
                                )
                )
            )
    ResearchSpent respawns ->
        Failure
            BadInput
            "the research"
            (Fold.researchSpentText respawns <> ": it spawns none again")
            (pure (stopOption slot).command)
    TriageRefused refusal -> triageRefused at refusal

-- | An unowned cause as the refusal names it: @C2@, @C4 (blockers\@api not planted)@.
unownedText :: Cause.Unowned -> Text
unownedText = \case
    Cause.NoOwner cid -> Cause.causeIdText cid
    Cause.NotPlanted cid owner ->
        Cause.causeIdText cid
            <> " ("
            <> slotText (Cause.laneSlotOf owner)
            <> " not planted)"

unownedId :: Cause.Unowned -> Cause.CauseId
unownedId = \case
    Cause.NoOwner cid -> cid
    Cause.NotPlanted cid _ -> cid

-- | A hatch as the refusal names it.
hatchText :: Hatch -> Text
hatchText = \case
    Strictness.Override -> "state override"
    Strictness.Void -> "state void"
    HandSpawn -> "a spawn recorded by hand"
    PipedHandback -> "a hand-back given by hand"

{- | Why @state next@ is the way on from a refused hatch: the move the run
takes instead, legal in a strict run.
-}
hatchFix :: Hatch -> Text
hatchFix = \case
    Strictness.Override -> "it names the edge the run takes from where it is"
    Strictness.Void -> "a logged line stays: it names the move on from it"
    HandSpawn -> "spawn the agent its SPAWN names: the spawn hook records it"
    PipedHandback ->
        "the hand-back hook records each one; "
            <> failedHandback Strict (failedPipe "state handback <role>")

{- | A refused decision, its fix the triage again with that decision
corrected: never a move past the triage.
-}
triageRefused :: Node -> Log.TriageRefusal -> Failure
triageRefused at = \case
    Log.NoLiveRequirement target rid ->
        Failure
            BadInput
            (undecidedText target)
            ( "a requirement category names a live requirement the review checks, and "
                <> Requirement.requirementIdText rid
                <> " is none"
            )
            ( pure
                ( redecided target
                    `commented` ( "an id that state requirements lists, or another category; "
                                    <> triageFlagsItHad
                                )
                )
            )
    Log.DuplicateNotKept target original ->
        Failure
            BadInput
            (undecidedText target)
            ( "a duplicate names a finding kept, in this triage or an earlier one, and "
                <> findingIdText original
                <> " is not kept"
            )
            ( pure
                ( redecided target
                    `commented` ( "a duplicate of a kept finding, or another reason; "
                                    <> triageFlagsItHad
                                )
                )
            )
    Log.NoFileAtHead target path ->
        Failure
            BadInput
            (undecidedText target)
            ( "a false positive names a line of a file at the reviewed head, and "
                <> pathText path
                <> " is no file there"
            )
            (pure (redecided target `commented` lineOrReason))
    Log.PastFileEnd target path line (LineCount count) ->
        Failure
            BadInput
            (undecidedText target)
            ( pathText path
                <> " has "
                <> tshow count
                <> " lines at the reviewed head: line "
                <> lineText line
                <> " is past its end"
            )
            (pure (redecided target `commented` lineOrReason))
  where
    redecided target = triageAgain at (decideFlag target)
    lineOrReason =
        "a path and line the reviewed head holds, or another reason; "
            <> triageFlagsItHad

-- | A triage whose false positives name no line to check: the review logged no head commit, as a log an older kernel wrote.
noReviewedHead :: Node -> Failure
noReviewedHead at =
    Failure
        BadInput
        "false_positive"
        "the review logged no head commit to check a line at"
        ( pure
            ( triageAgain at ("--decide " <> slot IdSlot <> "=" <> slot DecisionSlot)
                `commented` ("each false positive dropped for another reason; " <> triageFlagsItHad)
            )
        )

-- | The triage again where the run stands, with this flag: a corrected triage, never a move past it.
triageAgain :: Node -> Text -> Text
triageAgain at flag = Text.unwords ["state record", eventText (qualifiedAt at triageDone), flag]

triageFlagsItHad :: Text
triageFlagsItHad = "with the other --decide, --note and --verdict flags it had"

{- | A need's close naming a line outside the caller's run tree, told with
its code, as no run logs it.
-}
outsideRunTree :: EventRef -> RunId -> [EventRef] -> Failure
outsideRunTree ref caller open =
    Failure
        BadInput
        ( (refusalCode (OutsideRunTree ref caller open)).codeText
            <> " "
            <> eventRefText ref
        )
        ("no run of run " <> runIdText caller <> "'s tree has such a line")
        (needCloses open)

-- | A @state sql@ statement not run, told with its code.
sqlRefused :: SqlRefusal -> Failure
sqlRefused refusal =
    Failure BadInput (refusalCode (SqlRefused refusal)).codeText why (pure fix)
  where
    (why, fix) = case refusal of
        SqlNotReadOnly ->
            ( "state sql runs a SELECT only: no write, ATTACH, PRAGMA or WITH RECURSIVE"
            , "state sql \"SELECT * FROM v_steps\""
            )
        SqlNotOneStatement ->
            ( "state sql runs exactly one statement"
            , "state sql \"SELECT * FROM v_steps\""
                `commented` "one statement, no semicolon between two"
            )
        SqlError detail ->
            ( detail
            , "state sql \"SELECT sql FROM sqlite_schema\""
                `commented` "it prints every table and view"
            )

{- | A pick that does not fit the live fix slices, with the slice edits that
make it fit: each fix line one command chain the lead runs before the pick
again.
-}
fixSlicingRefused :: Fold.FixSlicing -> Failure
fixSlicingRefused = \case
    Fold.Unsliced live grouping -> case grouping of
        Requirement.NotLive extra ->
            loop
                ("the fix slices hold " <> problemsText extra <> ", which the pick does not pick")
                ( refit (\_ problem -> problem `notElem` extra) live
                    `commented` "so they fix only what the pick picks"
                )
        Requirement.Overlapping twice ->
            loop
                ( problemsText twice
                    <> " sit in more than one fix slice: each sits in exactly one"
                )
                ( refit (flip notElem) live
                    `commented` "so each stays in its first fix slice only"
                )
        Requirement.Ungrouped left ->
            loop
                (problemsText left <> " sit in no fix slice: each picked problem sits in one")
                ( Text.unwords
                    ( ["state slice add", slot IdSlot]
                        <> problemFlags (toList left)
                        <> [slot BriefSlot]
                    )
                    `commented` "or add them to a live fix slice with state slice change"
                )
        Requirement.TooManyGroups count _ ->
            loop
                ( tshow count
                    <> " fix slices for "
                    <> problemsText (concatMap (toList . snd) live)
                    <> ": "
                    <> tshow Fold.oneFixerUpTo
                    <> " problems or fewer take one, as a fixer's start costs more than the split saves"
                )
                (merged live `commented` "so one fix slice holds them all")
    Fold.FixSlicesLive ids ->
        Failure
            BadInput
            "pick.final"
            ( "fix slices "
                <> Text.unwords (map sliceIdText (toList ids))
                <> " are live: a final pick fixes nothing"
            )
            ( ( Text.intercalate
                    " && "
                    (map Slice.dropCommand (toList ids))
                    `commented` "a final pick needs no fixer"
              )
                :| [ "state record pick.loop"
                        `commented` "with the same flags: their fixers fix them"
                   ]
            )
  where
    loop why fix = Failure BadInput "pick.loop" why (pure fix)

{- | The slice edits that leave each live fix slice the problems the
predicate keeps, given the problems of the slices before it: a change, or a
drop once none is left. The slices it keeps whole are left alone.
-}
refit :: ([Problem] -> Problem -> Bool) -> [(SliceId, NonEmpty Problem)] -> Text
refit keeps = Text.intercalate " && " . go []
  where
    go _ [] = []
    go before ((one, problems) : rest) =
        let kept = filter (keeps before) (toList problems)
         in [sliceEdit one kept | kept /= toList problems]
                <> go (before <> toList problems) rest

-- | The first live fix slice takes every problem, the rest are dropped.
merged :: [(SliceId, NonEmpty Problem)] -> Text
merged live =
    Text.intercalate
        " && "
        (zipWith sliceEdit (map fst live) (concatMap (toList . snd) live : repeat []))

-- | The slice holds these problems from now on: a drop when none.
sliceEdit :: SliceId -> [Problem] -> Text
sliceEdit one = \case
    [] -> Slice.dropCommand one
    problems ->
        Text.unwords ("state slice change" : sliceIdText one : problemFlags problems)

-- | The problems a slice of this job fixes: none when it builds.
jobProblems :: SliceJob -> [Problem]
jobProblems = \case
    Builds -> []
    Fixes problems -> toList problems

-- | The @--row@ and @--unmet@ flags that name these problems to a fix slice.
problemFlags :: [Problem] -> [Text]
problemFlags = concatMap $ \case
    Event.Row (Label label) -> ["--row", Artifact.shellWord label]
    Event.Unmet (Artifact.Keyed rid _) -> ["--unmet", Requirement.requirementIdText rid]
    -- A legacy verdict or a failing check: no pick picks one, no fix slice holds one.
    Event.Unmet (Artifact.Legacy _) -> []
    Event.Failing _ -> []

problemsText :: (Foldable t) => t Problem -> Text
problemsText = Text.intercalate ", " . map Event.problemText . toList

{- | A refusal of the fold, as the reader acts on it: what, why, and the
commands to run instead, from the edges out of where the run is that the
run's Fuel would take: a hand-back is never named, as its hand-back records it.
Where the remedy is to go on with the run or wait for a worker, the fix is
@state next@.
-}
explain :: OpenGraph -> Strictness -> Fuel -> Node -> Refusal -> Failure
explain g strict fuel at = \case
    NotStarted -> notStarted
    StartedTwice -> refused "started" "the run has started already" goOn
    OtherRun run ->
        refused
            "the line"
            ("it is run " <> runIdText run <> "'s, not this log's")
            (resumeInit run `commented` ("only to work on run " <> runIdText run))
    Barred run barred -> case barred of
        AfterStop stop ->
            refused
                "the event"
                ("the run stopped: " <> stopText stop)
                (reopenInit run (slot WhySlot) `commented` "takes it over where it stopped")
        NotStopped ->
            refused
                "the reopen"
                "the run did not stop: it goes on as it is"
                (resumeInit run)
        AfterFinish ->
            refused
                "the event"
                "the run finished: it takes no more work"
                ( "state init --notes "
                    <> slot NotesSlot `commented` "a new run, in a new notes dir"
                )
    -- A child's event where the run stands at its fan-out's breakdown or merge: its own state takes it.
    NoEdge _ event
        | event.outcome `elem` [spawnedOutcome, handedBackOutcome]
        , Just scoped <- Fold.fanAt at ->
            refused
                (eventText event)
                ( "the run is at "
                    <> atText at
                    <> ": a child's spawn and hand-back are taken at "
                    <> fanState scoped
                    <> " or off the fan-out"
                )
                (override (fanState scoped) `commented` "then run the child's command again")
    NoEdge _ event -> choose (eventText event) ("no such arrow out of " <> atText at) records
    NotSkippable _ -> refused "the skip" "this Fuel never skips the block" goOn
    OutOfBudget cap allowed ->
        choose
            ("the spend at " <> atText at)
            ( someMeterName cap.meter
                <> " allows "
                <> tshow allowed
                <> " at this Fuel, all spent"
            )
            (atPlace (\place -> capFixes strict g place cap.atCap))
    StillOpen open ->
        refused
            ("leaving " <> atText at)
            (tshow open <> " spawned here have yet to hand back")
            goOn
    NothingToExtend ->
        refused
            "extend"
            ("the run is at " <> atText at <> ", where no budget asks the user to go on")
            goOn
    NoSingleState (StateName name) ->
        refused
            ("override to " <> name)
            "the flow has no single state of that name"
            ( override (slot StateSlot)
                `commented` ( "one of: "
                                <> Text.unwords
                                    ( case filter (namesState name) stateNames of
                                        [] -> stateNames
                                        matching -> matching
                                    )
                            )
            )
    AskedTwice qid ->
        refused
            (qidText qid)
            "it was asked already"
            (goOn `commented` "its answer is awaited")
    NotPending qid -> refused (qidText qid) "no such question is pending" goOn
    AlreadyForwarded qid ->
        refused
            (qidText qid)
            "it was forwarded: only its answer is left"
            (answer qid)
    NotForwarded qid ->
        choose
            (qidText qid)
            "it was never forwarded: this run rules on it or forwards it"
            (triage qid)
    IsParked qid ->
        refused
            (qidText qid)
            "it is parked: only its answer is left"
            (answer qid)
    AnsweredOtherwise qid earlier ->
        refused
            ("another answer to " <> qidText qid)
            ("it was answered already: " <> replyWords earlier)
            (goOn `commented` "the first answer stands")
    NotAllowed refusal -> case refusal of
        Ask.MayNotRule qid _ kind ->
            refused
                ("a ruling on " <> kindName kind)
                ("this run forwards a " <> kindName kind <> " question")
                ("state forward " <> qidText qid)
        Ask.MustAnswer qid _ kind ->
            refused
                ("a forward of " <> kindName kind)
                ("this run answers a " <> kindName kind <> " question itself")
                (rule qid)
        Ask.NeverAskedOf _ kind ->
            refused (kindName kind) "such a question never reaches this run" goOn
        Ask.NoBasis qid ->
            refused
                ("a ruling on " <> qidText qid)
                "a Security ruling names its basis"
                (basedRule qid)
        Ask.ConfirmedRules qid kind ->
            refused
                ("a forward of " <> kindName kind <> " to the user")
                "the plan is confirmed: this run rules on it, the user reviews the PR"
                (rule qid)
    NotAbove qid _ ->
        refused
            "the answer"
            "only whoever started the run answers it"
            (answer qid `commented` "with no --by: whoever started the run answers")
    UnknownBasis qid event ->
        refused
            "unknown_basis"
            ("the basis " <> eventIdText event <> " names no line this run logged")
            (basedRule qid)
    FanRefused refusal -> case refusal of
        Task.WorkRefused inner -> case inner of
            Work.ChildGraph graph -> case graph of
                Work.Unknown task ->
                    refused
                        "unknown_task"
                        ( "task "
                            <> Codec.taskIdText task
                            <> " is not in the breakdown"
                        )
                        (taskAdd (Codec.taskIdText task) `commented` "only if it is a new task")
                Work.Exists task ->
                    refused
                        ("task " <> Codec.taskIdText task)
                        "the fan-out has a task of that id already"
                        ( "state task change "
                            <> Codec.taskIdText task
                            <> " --title "
                            <> slot TitleSlot
                                `commented` "to change it instead"
                        )
                Work.Dropped task ->
                    refused
                        ("task " <> Codec.taskIdText task)
                        "it was dropped, and a dropped task's id is never used again"
                        (taskAdd (slot IdSlot) `commented` "under a new id")
                Work.Cycle ring ->
                    refused
                        "task_cycle"
                        ( "tasks "
                            <> Text.unwords (map Codec.taskIdText (toList ring))
                            <> " would build on each other in a cycle, by their bases and dependencies"
                        )
                        ( taskOnNone (NonEmpty.head ring)
                            `commented` "so it builds on no task of the cycle"
                        )
                Work.Needed task needing ->
                    refused
                        ("dropping task " <> Codec.taskIdText task)
                        ( "tasks "
                            <> Text.unwords (map Codec.taskIdText (toList needing))
                            <> " build on it"
                        )
                        ( Text.intercalate
                            " && "
                            (map taskOnNone (toList needing) <> ["state task drop " <> Codec.taskIdText task])
                            `commented` "so none builds on it"
                        )
            Work.StillRunning task child ->
                refused
                    ("a child for task " <> Codec.taskIdText task)
                    ("child " <> runIdText child <> " still runs it")
                    goOn
            Work.SpawnedTwice child -> refused ("child " <> runIdText child) "it was spawned already" goOn
            Work.UnknownChild child runningChildren ->
                refused
                    ("the hand-back of " <> runIdText child)
                    "no such child was spawned"
                    ( goOn `commented` case runningChildren of
                        [] -> "no child runs"
                        _ ->
                            "the children running: "
                                <> Text.intercalate ", " (map runIdText runningChildren)
                    )
            Work.ChildOver child ->
                refused
                    ("the hand-back of " <> runIdText child)
                    "the child finished or stopped already"
                    goOn
            Work.AtWork task -> atWork task []
            Work.ChildAtWork task child -> atWork task [recordGone child]
            Work.NotTasked child ->
                refused
                    ("child " <> runIdText child <> "'s agent gone")
                    "it took no task, so no agent of it is counted at work: its hand-back ends it"
                    goOn
            Work.StopUntriaged child ->
                refused
                    ("a retry of child " <> runIdText child)
                    "its stop is not triaged yet"
                    ("state ask --kind Stuck --from " <> runIdText child <> " " <> slot QuestionSlot)
            Work.AwaitsUser child ->
                refused
                    ("a retry of child " <> runIdText child)
                    "its question is open: the retry waits for the answer"
                    goOn
            Work.Busy tasks ->
                refused
                    "a new breakdown"
                    ( "an agent is at work on tasks: "
                        <> Text.unwords (map Codec.taskIdText (toList tasks))
                    )
                    ( case Fold.fanAt at of
                        Just scoped ->
                            override (fanState scoped)
                                `commented` "then edit the breakdown in place: add, change, drop or park a task"
                        -- Never met: a breakdown is recorded at its fan-out's breakdown state.
                        Nothing -> goOn
                    )
        Task.Unmerged tasks ->
            refused
                "the round's end"
                ( "tasks neither merged, kept, delivered nor parked: "
                    <> Text.unwords (map Codec.taskIdText (toList tasks))
                )
                goOn
        Task.NotARound task ->
            choose
                ("task " <> Codec.taskIdText task <> " kept")
                "only a round on an existing PR is kept: merge or park it"
                ( ( "state record task "
                        <> Codec.taskIdText task
                        <> " merged "
                        <> slot PrSlot `commented` "once its PR merged"
                  )
                    :| ["state record task " <> Codec.taskIdText task <> " parked " <> slot WhySlot]
                )
        Task.NotItsRound task url ->
            refused
                ("task " <> Codec.taskIdText task <> " kept")
                ("its round is on " <> Codec.urlText url <> ": only that PR is kept")
                ( "state record task "
                    <> Codec.taskIdText task
                    <> " "
                    <> Codec.taskStateArgs (Kept url)
                )
        Task.NoTaskAdded ->
            refused
                "breakdown.done"
                "no task was added at this breakdown step: the plan would have none"
                ( taskAdd (slot IdSlot)
                    <> " && state record breakdown.done"
                        `commented` "add each task before the breakdown is done"
                )
        Task.Taken task listed ->
            refused
                ("task " <> Codec.taskIdText task)
                ( "breakdown "
                    <> tshow listed
                    <> " of the run names a task "
                    <> Codec.taskIdText task
                    <> " already: an id is used once per run, a replaced or dropped task's too"
                )
                (taskAdd (slot IdSlot) `commented` "under an id no breakdown names")
        Task.TaskMerged task url ->
            refused
                "task_merged"
                ( "task "
                    <> Codec.taskIdText task
                    <> " merged already by "
                    <> Codec.urlText url
                    <> ": a merged task moves no more"
                )
                (goOn `commented` "the run goes on without moving it")
    SliceRefused refusal -> sliceRefused refusal
    NoSlice ->
        refused
            "slice.done"
            "the plan holds no live slice: implement awaits the slices drawn here"
            (sliceAdd (slot IdSlot))
    RequirementRefused refusal -> case refusal of
        Requirement.Unknown rid ->
            refused
                (Requirement.requirementIdText rid)
                "the run has no requirement of this id"
                ( requirementAddFix
                    `commented` ( "only if "
                                    <> Requirement.requirementIdText rid
                                    <> " was meant as a new requirement"
                                )
                )
        Requirement.Dropped rid ->
            refused
                (Requirement.requirementIdText rid)
                "it was dropped: a dropped requirement takes no change and no verdict"
                (requirementAddFix `commented` "a new requirement in its place")
        Requirement.Taken rid ->
            refused
                (Requirement.requirementIdText rid)
                "a requirement of the run has this id already, live or dropped: an id is taken once"
                (requirementAddFix `commented` "it takes the next free id")
    ReviewerRefused refusal -> reviewerRefused refusal
    -- No command writes a review event yet: its steps' writers fix what they log.
    ReviewRefused refusal -> case refusal of
        Log.UnknownFinding fid ->
            refused
                "unknown_finding"
                ( "the review raised no finding "
                    <> findingIdText fid
                    <> ": a decision names a raised one"
                )
                goOn
        Log.FindingTaken fid ->
            refused
                (findingIdText fid)
                "another finding holds this id already: a finding id is raised once"
                goOn
        Log.ShardTaken shard ->
            refused
                (shardIdText shard)
                "another shard holds this id already: a shard id is planned once"
                goOn
        Log.UnknownShard shard ->
            refused
                (shardIdText shard)
                "the review planned no such shard: a file is read or a finding raised in a planned one"
                goOn
        Log.MixedShards ->
            refused
                "the whole diff"
                "the review reads the diff whole or in planned shards, never both"
                goOn
        Log.ShardNeeded shard waiting ->
            refused
                (shardIdText shard)
                ( "these shards wait on it: "
                    <> shardIds waiting
                    <> ". A shard is dropped once none waits on it"
                )
                ( shardDropCommand (shardIdText (NonEmpty.head waiting))
                    `commented` "each shard that waits on it first, then this one"
                )
        Log.ShardReviewed shard sitting ->
            refused
                (shardIdText shard)
                ( "reviewers sit on it: "
                    <> Text.intercalate ", " (map slotText (toList sitting))
                    <> ". A shard its reviewers were planted on stays"
                )
                ( goOn
                    `commented` "keep it: a locked reviewer is never dropped, so its shard stays"
                )
        Log.Unassigned paths ->
            refused
                "review_plan.done"
                ( "every file of the diff but a filtered, deferred or deleted one is in some shard, and these are in none: "
                    <> pathList paths
                )
                ( shardAdd paths
                    `commented` "a shard assigning them, or drop a shard and add it again with them too"
                )
        Log.Unmatched paths ->
            refused
                "review_plan.done"
                ("these assigned paths cover no file of the diff: " <> pathList paths)
                ( shardDropCommand (slot IdSlot)
                    `commented` "the shard assigning one, then add it again with paths the diff index lists"
                )
        Log.SeamsMissing others ->
            refused
                "review_plan.done"
                ( "a plan of two or more shards holds shard "
                    <> shardIdText seamsShard
                    <> " for the files where they meet, and it has none beside: "
                    <> shardIds (fmap (.id) others)
                )
                ( shardAddAs
                    (shardIdText seamsShard)
                    (NonEmpty.head (NonEmpty.head others).assigned :| [])
                    `commented` "an --assign per file where the shards meet, this one a path the plan assigns; it starts with the first reviewers, with no --after"
                )
        Log.SeamsAfter shard ->
            refused
                (shardIdText shard.id)
                "it starts with the first reviewers, so it names no --after"
                (shardAddOf shard {Log.after = []} `commented` "without --after")
        Log.AfterSeams shard ->
            refused
                (shardIdText shard.id)
                ( "shard "
                    <> shardIdText seamsShard
                    <> " reviews alongside every shard, so none waits on it"
                )
                ( shardAddOf shard {Log.after = filter (/= seamsShard) shard.after}
                    `commented` ("without " <> shardIdText seamsShard <> " in --after")
                )
        Log.SeamsTests shard ->
            refused
                (shardIdText shard.id)
                "it reviews whole where the shards meet, so it is never tests-only"
                (shardAddOf shard {Log.scope = Log.Whole} `commented` "without --tests")
        Log.ShardTooLarge read' files ->
            let (subject, holding, split) = case read' of
                    Log.ReadWhole ->
                        ( "review_plan.done"
                        , "no shard is planned, and the diff has "
                        , shardAdd (firstFiles files)
                        )
                    Log.ReadShard shard ->
                        ( shardIdText shard.id
                        , "it covers "
                        , shardAddOf shard {Log.assigned = firstFiles files}
                        )
             in choose
                    subject
                    ( holding
                        <> tshow (length files)
                        <> " files to plan, past the "
                        <> tshow Log.maxShardFiles
                        <> " a reviewer reads whole: "
                        <> pathList files
                    )
                    ( ( split
                            `commented` ( "its first "
                                            <> tshow Log.maxShardFiles
                                            <> "; then another shard for the rest, "
                                            <> tshow Log.maxShardFiles
                                            <> " files at most each"
                                        )
                      )
                        :| [ shardDeferCommand (Artifact.shellWord (pathText (NonEmpty.last files)))
                                `commented` "this or another file or directory no reviewer needs to read, so it leaves the plan"
                           ]
                    )
        Log.PortsMissing shard missing ->
            refused
                (shardIdText shard.id)
                ( "it ports from paths neither in the checkout nor deleted by the diff: "
                    <> Text.unwords (map pathText (toList missing))
                )
                ( shardAddOf shard {Log.ports = filter (`notElem` missing) shard.ports}
                    `commented` "each --port a path as the repository's root names it, in the checkout or deleted by the diff"
                )
        Log.NothingToDefer path ->
            refused
                (pathText path)
                "it covers no file of the diff a reviewer would read: none, or only filtered or deleted ones"
                ( goOn
                    `commented` "then defer a path the diff index lists, not filtered nor deleted"
                )
        Log.DeferredTwice path ->
            refused
                (pathText path)
                "it is deferred already for another reason: a path is deferred once"
                (goOn `commented` "keep its first reason")
        Log.GatheredTwice kind ->
            refused
                (Log.sourceKindText kind)
                "the round gathered this kind of source already: a kind is gathered once"
                goOn
        Log.GatherIncomplete missing ->
            refused
                "the sources gathered"
                ( "a review reads every kind of source, and these are missing: "
                    <> Text.unwords (map Log.sourceKindText (toList missing))
                )
                goOn
        Log.NotThisRound fid ->
            refused
                (findingIdText fid)
                "a finding raised now is this round's: its id names the current round"
                goOn
        Log.NotNew fid ->
            refused
                (findingIdText fid)
                "it was raised this round, so nothing fixed or refuted it: keep it or reject it"
                (NonEmpty.head (settleFixes (OnFinding fid :| [])))
        Log.Unsettled open ->
            Failure
                BadInput
                "the findings decided"
                ( "the review decides every finding and concern, and these have no decision: "
                    <> Text.unwords (map undecidedText (toList open))
                )
                (settleFixes open)
        Log.UnknownConcern cid ->
            refused
                (concernIdText cid)
                "no reviewer's hand-back left this concern: state next lists each open one at the triage"
                goOn
        Log.ConcernSettled cid ->
            refused
                (concernIdText cid)
                "the lead settled this concern already: it is raised or dropped once"
                goOn
        Log.UnknownCause cid ->
            refused
                (Cause.causeIdText cid)
                "the review's skeptics listed no such cause: state next lists each one at review_plan"
                goOn
    -- The command that judges them varies by step: the requirements file names each to judge.
    Unjudged event missing ->
        refused
            "the verdicts recorded"
            ( "live requirements lack a verdict at their version now: "
                <> Text.unwords (map Requirement.requirementIdText (toList missing))
            )
            ( Text.unwords
                ( "state record"
                    : eventText event
                    : [ "--verdict " <> Requirement.requirementIdText rid <> "=" <> slot VerdictSlot
                      | rid <- toList missing
                      ]
                )
                `commented` "with the other flags it had"
            )
    Ungroupable live refusal -> case refusal of
        Requirement.NotLive ids ->
            refused
                "the requirement groups"
                ("no live requirement has " <> requirementIds ids <> ": unknown or dropped")
                (regroupFix live)
        Requirement.Overlapping ids ->
            refused
                "the requirement groups"
                (requirementIds ids <> " sit in more than one group: each sits in exactly one")
                (regroupFix live)
        Requirement.Ungrouped ids ->
            refused
                "the requirement groups"
                (requirementIds ids <> " sit in no group: each live requirement sits in one")
                (regroupFix live)
        Requirement.TooManyGroups count cap ->
            refused
                "the requirement groups"
                ( tshow count
                    <> " groups, past the cap of "
                    <> tshow cap
                    <> " for "
                    <> tshow (length live)
                    <> " live requirements at the run's Fuel"
                )
                (regroupFix live)
    GroupsOnTrivial ->
        refused
            "the requirement groups"
            "a trivial diff at Low takes no group: house-rules reviews it alone and you judge every requirement"
            ( atStep g at reviewPlanDone (recordPlan [])
                `commented` "with the switches it had"
            )
    NotAtFan ->
        refused
            "the child's or task's event"
            ("the run is at " <> atText at <> ", no fan-out's state")
            goOn
    NotVoidable n ->
        refused
            ("seq " <> tshow n)
            "no line the run replays has it: none does, it is voided, or it is a void"
            (voidLine (slot SeqSlot) `commented` "the seq of a line state dump prints")
    VoidBreaks n broke -> case broke of
        Fold.StartGone ->
            refused
                ("the void of " <> tshow n)
                "it is the run's started line: the log without it has no run"
                (goOn `commented` "the run keeps its started line")
        Fold.BreaksAt later refusal ->
            let broken = explain g strict fuel at refusal
             in refused
                    ("the void of " <> tshow n)
                    ( "the log without it does not replay: line "
                        <> tshow later
                        <> " refuses, "
                        <> broken.what
                        <> " - "
                        <> broken.why
                    )
                    ( voidLine (tshow later)
                        <> " && "
                        <> voidLine (tshow n) `commented` "the later line that needs it first"
                    )
    UnknownGap n change open ->
        choose
            ("gap " <> tshow n)
            "the run logged no gap at this seq"
            (orNext "the run has no open gap" (map (`gapChangeLine` change) open))
    GapClosed ref source closure ->
        refused
            ("gap " <> eventRefText ref)
            ( "it closed already, "
                <> case closure of
                    Gap.Fixed pr -> "fixed by " <> uriText pr
                    Gap.WontFix why -> "won't fix: " <> Ask.oneLineText why
            )
            ( "state record gap "
                <> slot TextSlot
                <> " --source "
                <> Gap.gapSourceText source
                <> " --evidence "
                <> eventRefText ref
                    `commented` "only if it came back"
            )
    SpanNotOpen (SpanId n) ->
        refused
            ("the end of span " <> tshow n)
            "the span is not open: it never started, ended already, or a restart lost it"
            goOn
    EpicRefused refusal -> case refusal of
        Epic.EpicExists epic ->
            refused
                "epic_exists"
                ("the run opened epic " <> epicNameText epic <> " already")
                (goOn `commented` "the epic stays open")
        Epic.EpicNotOpen epic ->
            refused
                "epic_not_open"
                ( "epic "
                    <> epicNameText epic
                    <> " merged already: a merged epic takes no new final PR"
                )
                (epicOpen (slot IdSlot) `commented` "a next epic")
        Epic.EpicNotReady epic ->
            refused
                "epic_not_ready"
                ( "epic "
                    <> epicNameText epic
                    <> " is not ready for review: it is open still"
                )
                ( "state epic ready "
                    <> epicNameText epic
                    <> " --pr "
                    <> slot PrSlot
                        `commented` "once its final PR is open"
                )
        Epic.UnknownEpic epic ->
            refused
                "unknown_epic"
                ("the run never opened epic " <> epicNameText epic)
                (epicOpen (epicNameText epic))
        Epic.EpicUnmerged epic ->
            refused
                "epic_unmerged"
                ( "epic "
                    <> epicNameText epic
                    <> " has not merged: its final PR takes the merge loop as the lead's own step, never a task, and the run ends after it merges"
                )
                ( "state epic merged "
                    <> epicNameText epic
                        `commented` "once its final PR merged, then merge.done again"
                )
    NoActiveInstruction n kind inForce ->
        choose
            ("the replaced instruction " <> tshow n)
            "the run logged no instruction in force at this seq: none, or one replaced already"
            ( NonEmpty.reverse
                ( (instructed `commented` "if it replaces none")
                    :| [instructed <> " --replaces " <> tshow seq' | seq' <- inForce]
                )
            )
      where
        instructed =
            "state record instructed "
                <> Codec.instructionKindText kind
                <> " "
                <> slot TextSlot
    NoOpenNeed n open ->
        choose
            ("need " <> tshow n)
            "the run logged no open need at this seq: none, or one done already"
            (needCloses open)
    UnknownItem run n ->
        refused
            ("item " <> tshow n)
            "the run logged no live note or artifact at this seq: none, or one voided"
            ( sqlLoad
                ( "select id, 'note' as item, topic as about, tier from notes where run_id = "
                    <> sqlText (runIdText run)
                    <> " union all select id, kind, coalesce(path, url), tier from artifacts where run_id = "
                    <> sqlText (runIdText run)
                    <> " order by id"
                )
                `commented` "it lists the run's notes and artifacts, each by its seq and tier"
            )
  where
    refused what why fix = Failure BadInput what why (pure fix)
    choose = Failure BadInput
    records = atPlace $ \place ->
        [ recordFix event
        | (event, edge) <- shownEdges g place
        , fuelTakes fuel place.name event
        , event.outcome /= handedBackOutcome
        , byHand strict event.outcome
        , recordable g place edge
        ]
    -- Past the flow, or where it records nothing, the run's next says what is left.
    atPlace fixesAt = fromMaybe (pure goOn) $ case at of
        At place -> nonEmpty (fixesAt place)
        Out -> Nothing
        Exit -> Nothing
    stateNames = map (stateNameText . placeName) (Set.toList (places g))
    -- A state's own name, or its name in a scope.
    namesState name state = state == name || ("/" <> name) `Text.isSuffixOf` state
    fanState scoped = stateNameText (qualify scoped.scope (namedState scoped.fan))
    -- Likeliest first: its child hands back, its agent ended without one, its child's run cannot go on.
    atWork task gone =
        choose
            ("an agent for task " <> Codec.taskIdText task)
            "one works on it already, until its child hands back"
            ( (goOn `commented` "until its child hands back")
                :| gone
                <> [ "state retry "
                        <> Codec.taskIdText task
                        <> " --why "
                        <> slot WhySlot
                            `commented` "if its child's run cannot go on: once its stop is recorded in the child's worktree"
                   ]
            )
    answer qid = "state answer " <> qidText qid <> " " <> slot AnswerSlot
    rule qid =
        Text.unwords
            [ "state rule"
            , qidText qid
            , "--answer"
            , slot AnswerSlot
            , "--why"
            , slot WhySlot
            , "--cost"
            , slot CostSlot
            ]
    triage qid =
        (rule qid `commented` "to rule on it here")
            :| ["state forward " <> qidText qid `commented` "to send it up"]
    basedRule qid =
        rule qid
            <> " --basis \"obvious:"
            <> slotName WhySlot
            <> "\""
                `commented` "or --basis with the id of the line that answered it"
    taskAdd task =
        Text.unwords
            [ "state task add"
            , task
            , slot TitleSlot
            , "--base on_default --branch"
            , slot BranchSlot
            , "--fuel"
            , fuelName fuel
            ]
    taskOnNone task =
        "state task change "
            <> Codec.taskIdText task
            <> " --base on_default --after none"
    sliceAdd one = "state slice add " <> one <> " " <> slot BriefSlot
    sliceChange one = "state slice change " <> sliceIdText one <> " " <> slot BriefSlot
    sliceOnNone one = "state slice change " <> sliceIdText one <> " --after none"
    voidLine n = "state void " <> n <> " " <> slot WhySlot
    epicOpen name =
        Text.unwords
            [ "state epic open"
            , name
            , "--repo"
            , "\"" <> slotName OwnerSlot <> "/" <> slotName RepoSlot <> "\""
            , "--branch"
            , slot BranchSlot
            ]
    versionText (Work.Revision n) = "v" <> tshow n
    reviewer = ("reviewer " <>) . slotText
    shardIds = Text.intercalate ", " . map shardIdText . toList
    pathList = Text.unwords . map pathText . toList
    -- A new shard's add assigning these paths.
    shardAdd = shardAddAs (slot IdSlot)
    shardAddAs id' paths =
        Text.unwords
            ( [ "state shard add"
              , id'
              , "--title"
              , slot TitleSlot
              , "--why"
              , slot WhySlot
              ]
                <> ["--assign " <> Artifact.shellWord (pathText path) | path <- toList paths]
            )
    -- The shard's own add, as the lead wrote it.
    shardAddOf (shard :: Log.Shard) =
        Text.unwords
            ( [ "state shard add"
              , shardIdText shard.id
              , "--title"
              , Artifact.shellWord (Artifact.nonBlankText shard.title)
              , "--why"
              , Artifact.shellWord (Artifact.nonBlankText shard.why)
              ]
                <> [ "--assign " <> Artifact.shellWord (pathText path)
                   | path <- toList shard.assigned
                   ]
                <> ["--context " <> Artifact.shellWord (pathText path) | path <- shard.context]
                <> ["--port " <> Artifact.shellWord (pathText path) | path <- shard.ports]
                <> [ "--after " <> Text.intercalate "," (map shardIdText shard.after)
                   | not (null shard.after)
                   ]
                <> case shard.scope of
                    Log.Whole -> []
                    Log.TestsOnly -> ["--tests"]
            )
    firstFiles (file :| rest) = file :| take (Log.maxShardFiles - 1) rest
    requirementIds = Text.unwords . map Requirement.requirementIdText . toList
    {- One group of every live requirement is a partition within any cap: the
    plan step records it, so a run elsewhere is moved there first. -}
    regroupFix live =
        atStep
            g
            at
            reviewPlanDone
            ( recordPlan
                [ Text.intercalate "," (map Requirement.requirementIdText live) | not (null live)
                ]
            )
            `commented` ( if null live
                            then "no requirement is live: no group; with the switches it had"
                            else "one group of every live requirement; with the switches it had"
                        )
    {- A concern whose text holds findings is raised first, each its own
    line; then every one named decided at the triage, so a run elsewhere is
    moved there first: each concern left dropped. -}
    settleFixes undecided =
        NonEmpty.prependList
            [ concernRaiseCommand (concernIdText cid)
                `commented` "when its text holds findings: the file holds them as a reviewer's ## Findings does"
            | cid <- concerns
            ]
            ( pure
                ( atStep
                    g
                    at
                    triageDone
                    ( \event ->
                        Text.unwords
                            ( ["state record", eventText event]
                                <> map decideFlag (toList undecided)
                            )
                    )
                    `commented` ( "each kept with a severity or dropped with a reason, as the triage step's task says"
                                    <> (if null concerns then "" else ", each concern not raised dropped")
                                    <> "; with the --verdict flags it had"
                                )
                )
            )
      where
        concerns = [cid | OnConcern cid <- toList undecided]
    reviewers = ("reviewers " <>) . Text.unwords . map slotText . toList
    -- A reviewer's plan is the kernel's: its fix waits on the review, but a group's reviewer is dropped.
    reviewerRefused = \case
        Reviewer.KeptLocked one ->
            refused
                (reviewer one)
                "locked reviewers cannot be dropped: the kernel's rule seeded it"
                (goOn `commented` "only a group's reviewer is dropped")
        Reviewer.SpanRefused inner -> case inner of
            Work.SpanGraph graph -> case graph of
                Work.Unknown one ->
                    refused
                        "unknown_reviewer"
                        (reviewer one <> " is not in the review's plan")
                        goOn
                Work.Exists one ->
                    refused
                        (reviewer one)
                        "the plan has a reviewer of that id already"
                        goOn
                Work.Dropped one ->
                    refused
                        (reviewer one)
                        "it was dropped, and a dropped reviewer's id is never used again"
                        goOn
                -- A reviewer waits on none, so neither of these is met yet.
                Work.Cycle ring ->
                    refused
                        "reviewer_cycle"
                        (reviewers ring <> " would wait on each other in a cycle")
                        goOn
                Work.Needed one needing ->
                    refused
                        ("dropping " <> reviewer one)
                        (reviewers needing <> " wait on it")
                        goOn
            Work.Unsettled open ->
                refused "the reviewers' end" (reviewers open <> " are not done") goOn
            Work.Full cap ->
                refused
                    "a new reviewer"
                    ("the plan holds its cap of " <> tshow cap <> " live reviewers at the run's Fuel")
                    ( "state reviewer drop "
                        <> slot IdSlot
                            `commented` "a group's reviewer the review no longer needs"
                    )
            Work.Unstopped one ->
                refused
                    ("dropping " <> reviewer one)
                    "its worker runs: its stop is recorded first"
                    (goOn `commented` "until its worker stops, then drop it")
            Work.NotLive one v ->
                refused
                    ("version " <> versionText v <> " of " <> reviewer one)
                    "it is not the reviewer's live version"
                    goOn
            Work.VersionDone one v ->
                refused
                    ("a worker for " <> reviewer one)
                    ("version " <> versionText v <> " is done")
                    goOn
            Work.OutOfRetries one v ->
                refused
                    ("a retry of " <> reviewer one)
                    ("version " <> versionText v <> " spent its retries at the run's Fuel")
                    goOn
            Work.OutOfSuccessors one v ->
                refused
                    ("a successor for " <> reviewer one)
                    ("version " <> versionText v <> " spent its successors at the run's Fuel")
                    goOn
            Work.OutOfAttempts one most ->
                refused
                    ("a worker for " <> reviewer one)
                    ("it failed: it took its " <> tshow most <> " workers, the first included")
                    goOn
            Work.NeverSent one v ->
                refused
                    ("the hand-back of " <> reviewer one)
                    ("no worker of version " <> versionText v <> " was sent")
                    ( case strict of
                        Lenient ->
                            "state reviewer spawned "
                                <> slotText one
                                    `commented` "if its spawn went unrecorded"
                        -- A strict run records a spawn by its hook alone.
                        Strict ->
                            goOn
                                `commented` "the reviewer counts unsent: spawn the reviewer its SPAWN names"
                    )
            Work.EndedAlready one v ->
                refused
                    ("the hand-back of " <> reviewer one)
                    ("its worker of version " <> versionText v <> " ended already")
                    (goOn `commented` endedAlreadyWhy)
    slice = Slice.sliceText
    slices = Text.unwords . map sliceIdText . toList
    sliceRefused = \case
        Work.SpanGraph graph -> case graph of
            Work.Unknown one ->
                refused
                    "unknown_slice"
                    (slice one <> " is not in the plan")
                    (sliceAdd (sliceIdText one))
            Work.Exists one ->
                refused
                    (slice one)
                    "the plan has a slice of that id already"
                    (sliceChange one `commented` "to change it instead")
            Work.Dropped one ->
                refused
                    (slice one)
                    "it was dropped, and a dropped slice's id is never used again"
                    (sliceAdd (slot IdSlot) `commented` "under a new id")
            Work.Cycle ring ->
                refused
                    "slice_cycle"
                    ("slices " <> slices ring <> " would wait on each other in a cycle")
                    ( sliceOnNone (NonEmpty.head ring)
                        `commented` "so it waits on no slice of the cycle"
                    )
            Work.Needed one needing ->
                refused
                    ("dropping " <> slice one)
                    ("slices " <> slices needing <> " wait on it")
                    ( Text.intercalate
                        " && "
                        (map sliceOnNone (toList needing) <> ["state slice drop " <> sliceIdText one])
                        `commented` "so none waits on it"
                    )
        Work.Unsettled open ->
            refused
                "the slices' end"
                ("slices not merged: " <> slices open)
                goOn
        Work.Full cap ->
            choose
                "a new slice"
                ("the plan holds its cap of " <> tshow cap <> " live slices at the run's Fuel")
                ( ( "state slice drop "
                        <> slot IdSlot `commented` "a slice the plan no longer needs"
                  )
                    :| [ "state slice change "
                            <> slot IdSlot
                            <> " "
                            <> slot BriefSlot
                                `commented` "to fold the new work into a slice"
                       ]
                )
        Work.Unstopped one ->
            refused
                ("dropping " <> slice one)
                "its worker runs: its stop is recorded first"
                ( "state slice stopped "
                    <> sliceIdText one
                    <> " && state slice drop "
                    <> sliceIdText one
                        `commented` "once its worker is stopped"
                )
        -- A refusal names no job: the SPAWN line names the role the slice's job takes.
        Work.NotLive one v ->
            refused
                ("version " <> versionText v <> " of " <> slice one)
                "it is not the slice's live version: its brief changed since"
                ( goOn
                    `commented` "its SPAWN line briefs the slice's worker at the live version"
                )
        Work.VersionDone one v ->
            choose
                ("a worker for " <> slice one)
                ("version " <> versionText v <> " is done: a change makes a new one")
                ( ( "state slice merged "
                        <> sliceIdText one
                        <> " "
                        <> slot ShaSlot `commented` "once it merged"
                  )
                    :| [sliceChange one `commented` "for more work"]
                )
        Work.OutOfRetries one v ->
            choose
                ("a retry of " <> slice one)
                ("version " <> versionText v <> " spent its retries at the run's Fuel")
                (replan one)
        Work.OutOfSuccessors one v ->
            choose
                ("a successor for " <> slice one)
                ("version " <> versionText v <> " spent its successors at the run's Fuel")
                (replan one)
        Work.OutOfAttempts one most ->
            choose
                ("a worker for " <> slice one)
                ("it took its " <> tshow most <> " workers, the first included")
                (replan one)
        Work.NeverSent one v ->
            refused
                ("the hand-back of " <> slice one)
                ("no worker of version " <> versionText v <> " was sent")
                ( "state slice spawned "
                    <> sliceIdText one `commented` "if its spawn went unrecorded"
                )
        Work.EndedAlready one v ->
            refused
                ("the hand-back of " <> slice one)
                ("its worker of version " <> versionText v <> " ended already")
                (goOn `commented` endedAlreadyWhy)
    replan one =
        (sliceChange one `commented` "to re-plan it")
            :| [ "state slice drop "
                    <> sliceIdText one `commented` "if the plan no longer needs it"
               ]

{- | The line that records this outcome of a review run's step, at that
step, scoped as the run stands. A run one legal edge away, as a triage is
from its plan (@triage.regroup@), takes that edge first. It never moves
the run by @state override@: where no edge leads to the step, as from the
hand-back to the triage, the line alone is printed and is refused there.
-}
atStep :: OpenGraph -> Node -> EventName -> (EventName -> Text) -> Text
atStep g at done line = Text.intercalate " && " (maybeToList route <> [line event])
  where
    event = qualifiedAt at done
    route = case at of
        At place
            | not (atStepOf done at) ->
                listToMaybe
                    [recordFix e | (e, edge) <- outOf place g.edges, atStepOf done edge.to]
        At _ -> Nothing
        Out -> Nothing
        Exit -> Nothing

-- | The outcome as recorded in the scope the run stands in.
qualifiedAt :: Node -> EventName -> EventName
qualifiedAt at done = case at of
    At place -> qualifyEvent place.scope done
    Out -> done
    Exit -> done

-- | The @--decide@ flag of one finding or concern, its decision a slot: a concern's is a drop.
decideFlag :: Undecided -> Text
decideFlag = \case
    OnFinding fid -> "--decide " <> findingIdText fid <> "=" <> slot DecisionSlot
    OnConcern cid -> concernDropFlag (concernIdText cid) (slot DropReasonSlot)

-- | The move to this state, outside the graph's edges.
override :: Text -> Text
override state = "state override " <> state <> " " <> slot WhySlot

-- | The record of this plan step's outcome at a tier, then its requirement groups.
recordPlan :: [Text] -> EventName -> Text
recordPlan groups event =
    Text.unwords (["state record", eventText event, slot TierSlot] <> groups)

-- | The fix lines, or with none @state next@, saying why.
orNext :: Text -> [Text] -> NonEmpty Text
orNext none = fromMaybe (pure (goOn `commented` none)) . nonEmpty

-- | The run's own way on: the fix where the remedy is to continue or wait for a worker.
goOn :: Text
goOn = "state next"

-- | Why a hand-back after its worker's recorded end changes nothing.
endedAlreadyWhy :: Text
endedAlreadyWhy = "its hand-back is recorded: do what the kernel says next"

-- | The close of each open need, @run:seq@ named.
needCloses :: [EventRef] -> NonEmpty Text
needCloses open =
    orNext
        "the run has no open need"
        ["state record user_needed " <> eventRefText ref <> " --done" | ref <- open]

-- | The gap command that changes the gap of this @run:seq@ so.
gapChangeLine :: EventRef -> GapChange -> Text
gapChangeLine ref = \case
    Gap.Moves move -> gapMoveLine ref move
    Gap.Sources source ->
        Text.unwords ["state gap source", eventRefText ref, Gap.gapSourceText source]

-- | The gap command that moves the gap of this @run:seq@ so.
gapMoveLine :: EventRef -> GapMove -> Text
gapMoveLine ref = \case
    Gap.Propose pr -> byPr "proposed" pr
    Gap.Close (Gap.Fixed pr) -> byPr "fixed" pr
    Gap.Close (Gap.WontFix why) ->
        "state gap wontfix "
            <> eventRefText ref
            <> " "
            <> quotedWord (Ask.oneLineText why)
  where
    byPr move pr =
        Text.unwords
            ["state gap", move, eventRefText ref, "--pr", quotedWord (uriText pr)]

{- | The code of a refusal, by its constructor (#552's Appendix B, Signals).
A wrapper gives its inner refusal's code; a void that breaks the log is
@void_breaks@ whatever it breaks. No arm is @_@: a new constructor needs its
own code before it builds.
-}
refusalCode :: CommandRefusal -> RefusalCode
refusalCode =
    RefusalCode . \case
        FoldRefused refusal -> case refusal of
            NotStarted -> "not_started"
            StartedTwice -> "started_twice"
            OtherRun {} -> "other_run"
            Barred _ inner -> case inner of
                AfterStop {} -> "after_stop"
                NotStopped -> "not_stopped"
                AfterFinish -> "after_finish"
            NoEdge {} -> "no_edge"
            NotSkippable {} -> "not_skippable"
            OutOfBudget {} -> "out_of_budget"
            StillOpen {} -> "still_open"
            NothingToExtend -> "nothing_to_extend"
            NoSingleState {} -> "no_single_state"
            AskedTwice {} -> "asked_twice"
            NotPending {} -> "not_pending"
            AlreadyForwarded {} -> "already_forwarded"
            NotForwarded {} -> "not_forwarded"
            IsParked {} -> "is_parked"
            AnsweredOtherwise {} -> "answered_otherwise"
            NotAllowed inner -> case inner of
                Ask.MayNotRule {} -> "may_not_rule"
                Ask.MustAnswer {} -> "must_answer"
                Ask.NeverAskedOf {} -> "never_asked_of"
                Ask.NoBasis {} -> "no_basis"
                Ask.ConfirmedRules {} -> "confirmed_rules"
            NotAbove {} -> "not_above"
            UnknownBasis {} -> "unknown_basis"
            FanRefused inner -> case inner of
                Task.WorkRefused work -> childCode Task.kind.noun work
                Task.Unmerged {} -> "unmerged"
                Task.NotARound {} -> "not_a_round"
                Task.NotItsRound {} -> "not_its_round"
                Task.TaskMerged {} -> "task_merged"
                Task.NoTaskAdded -> "no_task_added"
                Task.Taken {} -> "task_id_taken"
            SliceRefused inner -> spanCode Slice.kind.noun inner
            NoSlice -> "no_slice"
            RequirementRefused inner -> case inner of
                Requirement.Unknown {} -> "unknown_requirement"
                Requirement.Dropped {} -> "requirement_dropped"
                Requirement.Taken {} -> "requirement_id_taken"
            ReviewerRefused inner -> case inner of
                Reviewer.KeptLocked {} -> "reviewer_locked"
                Reviewer.SpanRefused spanned -> spanCode Reviewer.kind.noun spanned
            ReviewRefused inner -> case inner of
                Log.UnknownFinding {} -> "unknown_finding"
                Log.FindingTaken {} -> "finding_id_taken"
                Log.ShardTaken {} -> "shard_id_taken"
                Log.UnknownShard {} -> "unknown_shard"
                Log.MixedShards -> "mixed_shards"
                Log.ShardNeeded {} -> "shard_needed"
                Log.ShardReviewed {} -> "shard_reviewed"
                Log.Unassigned {} -> "unassigned_files"
                Log.Unmatched {} -> "unmatched_paths"
                Log.SeamsMissing {} -> "seams_missing"
                Log.SeamsAfter {} -> "seams_after"
                Log.AfterSeams {} -> "after_seams"
                Log.SeamsTests {} -> "seams_tests"
                Log.ShardTooLarge {} -> "shard_too_large"
                Log.PortsMissing {} -> "ports_missing"
                Log.NothingToDefer {} -> "nothing_to_defer"
                Log.DeferredTwice {} -> "deferred_twice"
                Log.GatheredTwice {} -> "gathered_twice"
                Log.GatherIncomplete {} -> "gather_incomplete"
                Log.NotThisRound {} -> "not_this_round"
                Log.NotNew {} -> "not_new"
                Log.Unsettled {} -> "findings_unsettled"
                Log.UnknownConcern {} -> "unknown_concern"
                Log.ConcernSettled {} -> "concern_settled"
                Log.UnknownCause {} -> "unknown_cause"
            Unjudged {} -> "requirement_unjudged"
            Ungroupable _ inner -> case inner of
                Requirement.NotLive {} -> "grouped_not_live"
                Requirement.Overlapping {} -> "groups_overlap"
                Requirement.Ungrouped {} -> "requirement_ungrouped"
                Requirement.TooManyGroups {} -> "too_many_groups"
            GroupsOnTrivial -> "groups_on_trivial"
            NotAtFan -> "not_at_fan"
            NotVoidable {} -> "not_voidable"
            VoidBreaks {} -> "void_breaks"
            UnknownGap {} -> "unknown_gap"
            GapClosed {} -> "gap_closed"
            SpanNotOpen {} -> "span_not_open"
            EpicRefused inner -> case inner of
                Epic.EpicExists {} -> "epic_exists"
                Epic.EpicNotOpen {} -> "epic_not_open"
                Epic.EpicNotReady {} -> "epic_not_ready"
                Epic.UnknownEpic {} -> "unknown_epic"
                Epic.EpicUnmerged {} -> "epic_unmerged"
            NoActiveInstruction {} -> "no_active_instruction"
            NoOpenNeed {} -> "no_open_need"
            UnknownItem {} -> "unknown_item"
        FileUnreadable {} -> "file_unreadable"
        UnknownEvent {} -> "unknown_event"
        OutsideRunTree {} -> "outside_run_tree"
        SqlRefused inner -> case inner of
            SqlNotReadOnly -> "sql_not_read_only"
            SqlNotOneStatement -> "sql_not_one_statement"
            SqlError {} -> "sql_error"
        ReReviewLeft {} -> "re_review_left"
        FixSliceRefused inner -> case inner of
            Fold.Unsliced _ grouping -> case grouping of
                Requirement.NotLive {} -> "fix_problem_unpicked"
                Requirement.Overlapping {} -> "fix_slices_overlap"
                Requirement.Ungrouped {} -> "fix_problem_unsliced"
                Requirement.TooManyGroups {} -> "too_many_fix_slices"
            Fold.FixSlicesLive {} -> "fix_slice_live"
        SliceJobFixed {} -> "slice_job_fixed"
        NoRequirement -> "no_requirement"
        ReviewersPastCap {} -> "reviewers_past_cap"
        UnownedCauses {} -> "unowned_causes"
        ShardOutsidePlan -> "shard_outside_plan"
        OwnerOutsidePlan -> "owner_outside_plan"
        StrictHatch {} -> "strict_hatch"
        UnreadyResearch {} -> "unready_research"
        ResearchSpent {} -> "research_spent"
        TriageRefused inner -> case inner of
            Log.NoLiveRequirement {} -> "no_live_requirement"
            Log.DuplicateNotKept {} -> "duplicate_not_kept"
            Log.NoFileAtHead {} -> "no_file_at_head"
            Log.PastFileEnd {} -> "past_file_end"

{- | The code of a work graph's refusal: an edit of the plan's names the
kind (@task_cycle@, @slice_cycle@), a worker's is alike for every kind.
-}
graphCode :: Text -> Work.Refusal i -> Text
graphCode noun = \case
    Work.Unknown {} -> "unknown_" <> noun
    Work.Exists {} -> noun <> "_exists"
    Work.Cycle {} -> noun <> "_cycle"
    Work.Dropped {} -> noun <> "_dropped"
    Work.Needed {} -> noun <> "_needed"

-- | The code of a child-run kind's refusal, as 'graphCode' names its plan's.
childCode :: Text -> Work.ChildRefusal i -> Text
childCode noun = \case
    Work.ChildGraph graph -> graphCode noun graph
    Work.StillRunning {} -> "still_running"
    Work.SpawnedTwice {} -> "spawned_twice"
    Work.UnknownChild {} -> "unknown_child"
    Work.ChildOver {} -> "child_over"
    Work.AtWork {} -> "at_work"
    Work.ChildAtWork {} -> "at_work"
    Work.NotTasked {} -> "untasked_child"
    Work.StopUntriaged {} -> "stop_untriaged"
    Work.AwaitsUser {} -> "awaits_user"
    Work.Busy {} -> "busy"

-- | The code of a span kind's refusal, as 'graphCode' names its plan's.
spanCode :: Text -> Work.SpanRefusal i -> Text
spanCode noun = \case
    Work.SpanGraph graph -> graphCode noun graph
    Work.Unsettled {} -> "unsettled"
    Work.Full {} -> "plan_full"
    Work.Unstopped {} -> "unstopped"
    Work.NotLive {} -> "not_live"
    Work.VersionDone {} -> "version_done"
    Work.OutOfRetries {} -> "out_of_retries"
    Work.OutOfSuccessors {} -> "out_of_successors"
    Work.OutOfAttempts {} -> "out_of_attempts"
    Work.NeverSent {} -> "never_sent"
    Work.EndedAlready {} -> "ended_already"

-- | Where the run is, by its state's name.
atText :: Node -> Text
atText = \case
    At place -> stateNameText (placeName place)
    Out -> "the end"
    Exit -> "the end"

{- | An event the grammar lacks, at a run: refused with the events the run's
Fuel takes where it is, an @extend@ too where a budget here grants one. A
hand-back is listed even with no child open: the name is what the reader lacks.
At a fork of child runs nothing is recorded: the fix is the child's brief.
-}
unknownEvent :: OpenGraph -> RunState -> Text -> Failure
unknownEvent g state name = case Fold.forkingFlow g state.at of
    Just flow ->
        let spawn = spawnChildOption (runFlowName state.start.flow) flow
         in Failure
                BadInput
                ("no event " <> name)
                ( "at "
                    <> atText state.at
                    <> ", run "
                    <> spawn.command
                    <> " - "
                    <> spawn.means
                )
                (pure spawn.command)
    Nothing ->
        Failure
            BadInput
            ("no event " <> name)
            ("at " <> atText state.at <> " the run takes " <> listed (map fst events))
            (pure (closest name events))
  where
    events =
        edgeEvents
            <> [(extend.name, extendOption.command) | not (null (Fold.extendable g state))]
    edgeEvents = case state.at of
        At place ->
            [ (eventText event, commandOf event)
            | (event, edge) <- shownEdges g place
            , fuelTakes (Fold.fuelOf state) place.name event
            , recordable g place edge
            , byHand (strictness state.start) event.outcome
            ]
        Out -> []
        Exit -> []
    -- A hand-back is piped in, never recorded by name.
    commandOf event
        | event.outcome == handedBackOutcome = "state handback <role>"
        | otherwise = recordCommand event
    listed = \case
        [] -> "none"
        names -> Text.intercalate ", " names

{- | An edge a command records: not the one a state goes on by with no
event ('unrecorded'), such as an await's done once every child handed back.
-}
recordable :: OpenGraph -> Place -> Edge Node -> Bool
recordable g place edge = Just edge /= unrecorded g place

-- | An event the grammar lacks, with no run to say where it is: every event, and the help.
anyEvent :: Text -> Failure
anyEvent name =
    Failure
        BadInput
        ("no event " <> name)
        ("the events are " <> Text.intercalate ", " (map (.name) recordables))
        (pure "state help")

{- | The command of the one event of the step the name starts with, as
@gather.bogus@ names @gather.enough@; else of the only event; else @state next@.
-}
closest :: Text -> [(Text, Text)] -> Text
closest name events = case (sameStep, events) of
    ([(_, command)], _) -> command
    (_, [(_, command)]) -> command
    _ -> "state next"
  where
    sameStep = case Text.breakOn "." name of
        (_, "") -> []
        (step, _) -> [e | e@(event, _) <- events, (step <> ".") `Text.isPrefixOf` event]

{- | The task's latest child, whose stop awaits triage, while a retry is
left ('Work.retryLeft'): what @state retry@ triages and retries. A reopen
also takes it once the lead triaged its stop (@state ask --from@), as the
fold's 'Work.resumed' does: @state record resumed@ on it names the reopen.
-}
retryOf :: Retrying -> RunState -> TaskId -> Either Failure (Task, Child, Stop)
retryOf retrying state task = case ( Task.lookupTask fan task
                                   , lookup
                                        (Tasked task)
                                        [ (Task.childTaskId child, stopped)
                                        | stopped@(child, _) <- retryable Task.kind fan
                                        ]
                                   ) of
    (Nothing, _) -> Left (refused "the breakdown has no such task" "state show")
    (Just _, Nothing) -> Left (refused "no stopped child of it awaits triage" "state next")
    (Just _, Just (child, _))
        | not (Work.retryLeft Task.kind (Fold.fuelOf state) fan task) ->
            Left
                ( refused
                    ( tshow (Work.tries Task.kind fan task)
                        <> " tries (children and reopens), "
                        <> retriesSpent (atFuel (Fold.fuelOf state) Task.kind.runsAs.retries)
                    )
                    -- A Stuck question with its retry spent is the user's ('Ask.OneRetry'): forwarded, never ruled here.
                    ( "state ask --kind Stuck --from "
                        <> runIdText child.run
                        <> " <question>, then state forward <qid>, then once it is answered state record spawning "
                        <> Codec.taskIdText task
                        <> " | state record task "
                        <> Codec.taskIdText task
                        <> " parked <why>"
                    )
                )
    (Just found, Just (child, stop)) -> Right (found, child, stop)
  where
    fan = Fold.taskFan state task
    retryable = case retrying of
        Afresh -> Work.untriaged
        Reopen -> Work.stoppedChildren
    refused why fix = Failure BadInput ("task " <> Codec.taskIdText task) why (pure fix)
    retriesSpent :: Natural -> Text
    retriesSpent = \case
        0 -> "it gets no retry"
        1 -> "its one retry is spent"
        n -> "its " <> tshow n <> " retries are spent"

{- | The task and its latest child, when that child was reopened and has not
handed back since: a reopen run again finds its goal holds, whether or not
the lead recorded the child resumed since.
-}
reopenedAlready :: RunState -> TaskId -> Maybe (Task, RunId)
reopenedAlready state task = do
    found <- Task.lookupTask fan task
    latest <- Work.latestChildOf Task.kind fan task
    case Work.reopened latest of
        True -> Just (found, latest.child.run)
        False -> Nothing
  where
    fan = Fold.taskFan state task

{- | A question its asker has not open already, and the run has no answer
to: the same one again would wait twice on one answer, or again on one
given. An answer has no asker, so its text alone matches. Checked when
asked, never in the fold, so a log that repeated one still replays.
-}
notOpenYet :: RunState -> Asker -> OneLine -> Either Failure ()
notOpenYet state from text = case ( [ p.asking.question.qid
                                    | p <- state.pending
                                    , p.asking.from == from
                                    , p.asking.question.text == text
                                    ]
                                  , [answer | answer <- state.answers, answer.about.text == text]
                                  ) of
    (qid : _, _) -> Left (refused ("it is open already as " <> qidText qid))
    ([], answer : _) ->
        Left
            ( refused
                ( "it is answered already as "
                    <> qidText answer.about.qid
                    <> ": "
                    <> Ask.replyText answer.about.kind answer.given
                )
            )
    ([], []) -> Right ()
  where
    refused why = Failure BadInput "the question" why (pure "state next")

{- | A question to answer: one open, or one answered already, whose answer
again the fold judges (the same one is no news).
-}
answeredQid :: RunState -> Text -> Either Failure QId
answeredQid state raw = case parseQId raw of
    Just qid | Just _ <- Fold.heldAnswer state qid -> Right qid
    _ -> openQid state raw

{- | A question the run has open, by the id typed: a malformed one or one
not open is refused with the open ones listed.
-}
openQid :: RunState -> Text -> Either Failure QId
openQid state raw = case parseQId raw of
    Just qid | qid `elem` open -> Right qid
    _ -> Left (Failure BadInput ("question " <> raw) why (pure "state pending"))
  where
    open = [p.asking.question.qid | p <- state.pending]
    why = case open of
        [] -> "no question is open"
        _ -> "it is not open; open: " <> Text.unwords (map qidText open)
