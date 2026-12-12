{- | The world @state@ and @state-hook@ run in, made of the test doubles: a
worktree on branch @feat@ at @/work@ whose base @main@ is on origin, its
notes dir @/notes@, and a GitHub with no PR for the branch yet. Each call is
one process: it runs a shell program in the world and leaves it changed, as
the e2e specs' calls do a temp repo.
-}
module State.Cli.Shell.World (
    World (..),
    Ran (..),
    newWorld,
    joinFamily,
    state,
    stateIn,
    inWorld,
    hook,
    succeeded,
    askedQId,
    askedWithAdvice,
    fixesOf,
    fixLines,
    refusal,
    ranAsWritten,
    ranFilled,
    startedRun,
    startedIn,
    addRequirements,
    requirementsAdded,
    atPlanAt,
    atPlanOf,
    atPlanWithDiff,
    withChanges,
    putFile,
    putBytes,
    removeFile,
    tenXAtFanOut,
    tenXAtFanOutOf,
    tenXAtFanOutBy,
    childRun,
    childReview,
    reviewerRole,
    spawnReviewer,
    spawnReviewerAs,
    reviewerHandsBack,
    researched,
    researchedLoops,
    childJudged,
    plantedReviewers,
    cleanHandback,
    childHandback,
    keeping,
    delegating,
    untaskedChild,
    atWorktree,
    later,
    cdInto,
    addWorktree,
    removeWorktree,
    deleteWorktreeDir,
    childWorktree,
    logged,
    loggedIn,
    runOf,
    storeDown,
    loggedEvents,
    loggedEventsIn,
    reviewSources,
    headOf,
    draftPr,
    prOn,
    onGitHub,
    prDiff,
    prReplyOf,
    prReplyWith,
    prHead,
    editLog,
    editLogIn,
    appendUnread,
    appendSpan,
    appendEvent,
    appendEventAfter,
    forgetReviewedHead,
    lessUnread,
    unknownType,
    newerStart,
    logRows,
    logRowsIn,
    fileBytes,
    prUrl,
    notes,
    boundRun,
    sessionExported,
    exported,
    drained,
    unreviewedHandover,
    reviewedHandover,
    limited,
    limitedAt,
    contextAt,
    calledAt,
    sessionStart,
    sessionStartIn,
    asSession,
    editedEvent,
    contextOf,
    denialOf,
    transcriptFile,
    handedBack,
    handedBackBy,
    spawnedWith,
    bySpawner,
    spawned,
    spawnedAs,
    spawnedSlice,
    spawnedSliceBy,
    agentStarted,
    agentStartedAs,
    stateCall,
    stateCallFrom,
    subagentOf,
    editCall,
    spawnResult,
    spawnResultOf,
    spawnResultBy,
    initRan,
    leadInitRan,
    typedSkill,
    agentStop,
    agentStopUsing,
    agentStopSaying,
    leadStop,
    stopCall,
    Act (..),
    drive,
    driveOut,
    driveOn,
    recorded,
    ready,
    reviewed,
    simplified,
    toImplement,
    toSimplifyPr,
    balancedPath,
    atReview,
    toSliceStep,
    atImplement,
    built,
    fixSlice,
    fixed,
    oneSlice,
    oneSliceTranscript,
    refinePasses,
    throughDerisk,
    atResearch,
    hookEvent,
    nextIn,
    ownWorktreeNamed,
) where

import Control.Monad (void, (<=<), (>=>))
import Data.Aeson (
    Object,
    Value (..),
    decode,
    decodeStrictText,
    encode,
    object,
    (.=),
 )
import Data.Aeson.Key (fromText)
import Data.Aeson.KeyMap qualified as KeyMap
import Data.Aeson.Types (Pair)
import Data.ByteString (ByteString)
import Data.ByteString qualified as BS
import Data.ByteString.Lazy qualified as LBS
import Data.Entity.Event (EventRow (..))
import Data.Entity.Event qualified as Row
import Data.Foldable (for_)
import Data.IORef (IORef, atomicModifyIORef', modifyIORef', newIORef, readIORef)
import Data.List (find, isPrefixOf)
import Data.Map.Strict (Map)
import Data.Map.Strict qualified as Map
import Data.Maybe (fromMaybe, listToMaybe)
import Data.Payload.Event (Decoded (..), decodeRow, eventRow)
import Data.Payload.Upcast (shipped)
import Data.Set qualified as Set
import Data.Text (Text)
import Data.Text qualified as Text
import Data.Text.Encoding (decodeUtf8Lenient, encodeUtf8)
import Data.Time (NominalDiffTime, UTCTime (..), addUTCTime, fromGregorian)
import Data.Word (Word8)
import Doubles.Clock (runClockFixed)
import Doubles.Console (Streams (..), runConsoleCaptured)
import Doubles.Ctx (runCtxScripted)
import Doubles.Environment (runEnvironmentGiven)
import Doubles.FileSystem (Disk (..), runFileSystemInMemory)
import Doubles.Gh (printedPr, runGhScripted)
import Doubles.Git (
    OtherTops (..),
    Worktree (..),
    runGitMissing,
    runGitScripted,
 )
import Doubles.Log (
    Access (..),
    Runs,
    editRows,
    noRuns,
    rowsOf,
    runLogInMemory,
    withAccess,
 )
import Doubles.Random (runRandomFixed)
import Effectful (Eff, runPureEff)
import Effectful.Error.Static (runErrorNoCallStack)
import Effectful.State.Static.Local (runState)
import Effects.Ctx (CtxDiff (..))
import Effects.Git (Since (..))
import Effects.Store.Connection (OpenRefusal)
import Numeric.Natural (Natural)
import State.Category.Flow (roleText)
import State.Cli.Route (Segment (..), segments)
import State.Cli.Shell qualified as Shell
import State.Protocol.Advice (PrView (..), PullRequest (..), Readiness (..))
import State.Protocol.Record (Slot, fillWith)
import State.Protocol.SlotFill (filler)
import State.Review.Finding (Path, pathText)
import State.Review.Fixtures qualified as Fixtures
import State.Review.Gather (DiffFolder (..), GraphQl, gatherQuery)
import State.Review.Log qualified as Log
import State.Review.Render (Hunk (..))
import State.Review.Slot qualified as Review
import State.Run.Codec (eventType)
import State.Run.Event (
    AgentRole (..),
    Branch (..),
    Checkout (..),
    DraftPr (..),
    Envelope (..),
    Event (..),
    Harness (..),
    RunId,
    Sha (..),
    Source (..),
    SpanStart (..),
    Start (..),
    Task (..),
    Url (..),
    runIdText,
 )
import State.Run.RunGen (breakdownArgs, plainTask)
import State.Run.Work.Reviewer qualified as Reviewer
import State.Step.Artifact (PrAddress (..), parseRepo)
import System.Environment (getEnv)
import System.Exit (ExitCode (..))
import System.FilePath (splitDirectories, (</>))
import Test.Hspec (expectationFailure)

{- | Everything outside the process. The worktree's commits on @feat@ are
counted: each changes one line, as the e2e's do.
-}
data World = World
    { env :: Map String String
    , disk :: Disk
    , runs :: Runs
    -- ^ The run store's runs, apart from the disk as the real store's are.
    , gitDir :: Either Text FilePath
    , others :: [FilePath]
    -- ^ The tops of other worktrees, apart from the one calls run in.
    , gitOnPath :: Bool
    -- ^ Without it every git call throws, as a missing binary's spawn does.
    , origin :: Maybe Text
    -- ^ The URL of the remote @origin@, if the repo has one.
    , branch :: Maybe Branch
    , commits :: Int
    , pr :: PrView
    , graphql :: [(GraphQl, Value)]
    -- ^ GitHub's reply to each GraphQL query; any other is an outage.
    , originShas :: [Sha]
    -- ^ The commits origin serves by sha that the repo lacks.
    , originPulls :: [(Natural, Sha)]
    -- ^ Origin's @pull/<n>/head@ refs, each at its PR's head.
    , committed :: [((Sha, Text), Text)]
    -- ^ Each file's text at a commit the repo has, by its path from the top.
    , ctxDiffs :: [((Branch, Sha), CtxDiff)]
    -- ^ What @ctx diff <base> <head>@ writes for each pair; any other fails.
    , clock :: UTCTime
    , entropy :: [Word8]
    }

{- | The world, holding the flows' step table and the roles' families the
build exports as @STATE_STEPS@ and @STATE_ROLES@ (kernel/default.nix).
-}
newWorld :: IO (IORef World)
newWorld = do
    steps <- BS.readFile =<< getEnv "STATE_STEPS"
    roles <- BS.readFile =<< getEnv "STATE_ROLES"
    newIORef
        World
            { env =
                Map.fromList
                    [("STATE_STEPS", stepsPath), ("STATE_ROLES", rolesFile), ("HOME", "/home")]
            , disk =
                Disk
                    { files = Map.fromList [(stepsPath, steps), (rolesFile, roles)]
                    , dirs = Set.fromList ["/", "/etc", "/work", "/work/.git"]
                    , cwd = "/work"
                    }
            , runs = noRuns
            , gitDir = Right "/work/.git"
            , others = []
            , gitOnPath = True
            , origin = Nothing
            , branch = Just (Branch "feat")
            , commits = 0
            , pr = PrViewFailed "no pull requests found for branch \"feat\"\n"
            , graphql = []
            , originShas = []
            , originPulls = []
            , committed = []
            , ctxDiffs = []
            , clock = UTCTime (fromGregorian 2026 11 13) 0
            , entropy = cycle [0 .. 255]
            }
  where
    stepsPath = "/etc/steps.json"

-- | Where the world keeps the roles' families @STATE_ROLES@ names ('joinFamily').
rolesFile :: FilePath
rolesFile = "/etc/roles.json"

-- | The world's roles list this role, a member of this family, as a role's @family@ in its role.nix lists it.
joinFamily :: IORef World -> Text -> Text -> IO ()
joinFamily world member family = modifyIORef' world $ \w ->
    let disk = w.disk
        listed =
            fromMaybe
                Map.empty
                (decode . LBS.fromStrict =<< Map.lookup rolesFile disk.files) ::
                Map Text Text
     in w
            { disk =
                disk
                    { files =
                        Map.insert
                            rolesFile
                            (LBS.toStrict (encode (Map.insert member family listed)))
                            disk.files
                    }
            }

-- | One call: its exit code, its output line by line, and its stdout as written.
data Ran = Ran {code :: Int, out :: [Text], err :: [Text], stdout :: ByteString}

state :: IORef World -> [Text] -> IO Ran
state world = stateIn world ""

stateIn :: IORef World -> ByteString -> [Text] -> IO Ran
stateIn world input argv = run world input (Shell.main argv)

-- | One @state-hook <name>@ call, fed the hook event on stdin.
hook :: IORef World -> Text -> LBS.ByteString -> IO Ran
hook world name input = run world (LBS.toStrict input) (Shell.hook [name])

run ::
    IORef World ->
    ByteString ->
    (forall es. (Shell.Shell es) => Eff es ExitCode) ->
    IO Ran
run world input program = atomicModifyIORef' world $ \w ->
    let ((code, streams), after) = withDoubles input program w
     in ( after
        , Ran
            (exitNumber code)
            (Text.lines (decodeUtf8Lenient streams.stdout))
            (Text.lines streams.stderr)
            streams.stdout
        )
  where
    exitNumber = \case
        ExitSuccess -> 0
        ExitFailure n -> n

-- | A shell program run in the world, as a call runs it but for its streams: what it returns.
inWorld :: IORef World -> (forall es. (Shell.Shell es) => Eff es a) -> IO a
inWorld world program = atomicModifyIORef' world $ \w ->
    let ((a, _), after) = withDoubles "" program w in (after, a)

withDoubles ::
    ByteString ->
    (forall es. (Shell.Shell es) => Eff es a) ->
    World ->
    ((a, Streams), World)
withDoubles input program w =
    let (((opened, OtherTops others), disk), streams) =
            runPureEff
                . runClockFixed w.clock
                . runConsoleCaptured input
                . runEnvironmentGiven w.env
                . runState w.disk
                . runState (OtherTops w.others)
                . runFileSystemInMemory
                . runCtxScripted w.ctxDiffs
                . runGhScripted w.branch w.pr w.graphql
                . (if w.gitOnPath then runGitScripted (worktreeOf w) else runGitMissing)
                . runErrorNoCallStack @OpenRefusal
                . runState w.runs
                . runLogInMemory shipped
                . runRandomFixed w.entropy
                $ program
        -- The double opens no file, so it refuses none.
        ((a, entropy), runs) = either (error . show) id opened
     in ((a, streams), w {entropy, runs, disk, others})

worktreeOf :: World -> Worktree
worktreeOf w =
    Worktree
        { gitDir = w.gitDir
        , head = Just (headOf w.commits)
        , branch = w.branch
        , numstats =
            ((BaseCommit prBase, prHead), prNumstat)
                : [ ( (since, headOf w.commits)
                    , if w.commits == 0 then "" else Text.pack (show w.commits) <> "\t0\tchange.txt\n"
                    )
                  | since <-
                        [OriginBranch (Branch "main"), BaseCommit (headOf 0), NamedRef (Branch "main")]
                  ]
        , origin = w.origin
        , history = map headOf [0 .. w.commits - 1]
        , onOrigin = w.originShas
        , pullHeads = w.originPulls
        , committed = w.committed
        }

-- | HEAD after this many commits on @feat@; 0 is @main@'s.
headOf :: Int -> Sha
headOf n = Sha (Text.justifyRight 40 '0' (Text.pack (show n)))

-- | The output of a call that must succeed.
succeeded :: Ran -> IO [Text]
succeeded ran
    | ran.code == 0 = pure ran.out
    | otherwise =
        []
            <$ expectationFailure
                ("exit " <> show ran.code <> ": " <> Text.unpack (Text.unlines ran.err))

-- | @state ask@ with these words, which must succeed: the qid it prints.
askedQId :: IORef World -> [Text] -> IO Text
askedQId world = fmap fst . askedWithAdvice world

-- | 'askedQId', with the advice the ask prints after its qid.
askedWithAdvice :: IORef World -> [Text] -> IO (Text, [Text])
askedWithAdvice world argv =
    (succeeded =<< state world ("ask" : argv)) >>= \case
        asked : advice | Just qid <- Text.stripPrefix "asked " asked -> pure (qid, advice)
        out -> ("", []) <$ expectationFailure ("no asked line: " <> show out)

-- | The fix lines of a refused call, each as written: one at least.
fixesOf :: IORef World -> [Text] -> IO [Text]
fixesOf world = fmap snd . refusal world ""

-- | A call's refusal, fed this on stdin: its first line, what it refused and why, then its fix lines.
refusal :: IORef World -> ByteString -> [Text] -> IO (Text, [Text])
refusal world input argv = do
    ran <- stateIn world input argv
    case (ran.code, ran.err) of
        (2, said : printed)
            | fixes@(_ : _) <- fixLines printed -> pure (said, fixes)
        _ ->
            ("", [])
                <$ expectationFailure
                    ("not refused with a fix: " <> show (argv, ran.code, ran.err))

-- | The fix lines among a refusal's lines, each as written.
fixLines :: [Text] -> [Text]
fixLines printed = [fix | line <- printed, Just fix <- [Text.stripPrefix "fix: " line]]

ranAsWritten :: IORef World -> Text -> IO ()
ranAsWritten world = ranFilled world filler

{- | The fix line run as a shell runs it, the agent's own slots filled so:
each command in turn must exit 0, a @cd@ moves the commands after it, and
an @echo@ piped into a state command is its stdin.
-}
ranFilled :: IORef World -> (Slot -> Text) -> Text -> IO ()
ranFilled world value fix = case segments filled of
    Just found@(_ : _) -> ran found
    _ -> expectationFailure ("no command in " <> show fix)
  where
    filled = fillWith (Just . value) fix
    ran = \case
        [] -> pure ()
        Segment _ ("echo" : said) : Segment _ ("state" : argv) : rest
            | " | state " `Text.isInfixOf` filled -> do
                void (succeeded =<< stateIn world (encodeUtf8 (Text.unwords said <> "\n")) argv)
                ran rest
        segment : rest -> do
            case segment.tokens of
                ["cd", dir] -> cdInto world (Text.unpack dir)
                "state" : argv -> void (succeeded =<< state world argv)
                _ -> expectationFailure ("neither cd nor state: " <> show segment.written)
            ran rest

-- | @init@ in the worktree's notes; the run's id.
startedRun :: IORef World -> IO Text
startedRun world = startedIn world []

{- | @init@ with these arguments, in the worktree's notes unless they name
others; the run's id. A run started in a worktree of its own is followed
there, as its @cd@ line says: later calls run in it.
-}
startedIn :: IORef World -> [Text] -> IO Text
startedIn world argv =
    ( succeeded
        =<< state
            world
            ( "init"
                : (if "--notes" `elem` argv then argv else "--notes" : Text.pack notes : argv)
            )
    )
        >>= \case
            [line, _, "next: state next"] | Just runId <- Text.stripPrefix "started " line -> pure runId
            [line, _, next]
                | Just runId <- Text.stripPrefix "started " line
                , Just top <- ownWorktreeNamed next -> do
                    cdInto world (Text.unpack top)
                    pure runId
            other -> fail ("not started: " <> show other)

-- | The next line of a child run in its own worktree at this path.
nextIn :: FilePath -> Text
nextIn top = "next: cd " <> Text.pack top <> " && state next"

-- | The worktree a child's next line names: @next: cd <path> && state next@.
ownWorktreeNamed :: Text -> Maybe Text
ownWorktreeNamed = Text.stripPrefix "next: cd " >=> Text.stripSuffix " && state next"

-- | Later calls run in this directory, as a @cd@ moves them: git finds the worktree it is in.
cdInto :: IORef World -> FilePath -> IO ()
cdInto world dir = modifyIORef' world $ \w -> w {disk = w.disk {cwd = dir}}

-- | Requirements R1 and R2, @One@ and @Two@, added to the run here.
addRequirements :: IORef World -> IO ()
addRequirements world = do
    _ <- succeeded =<< state world ["requirement", "add", "--source", "plan", "One"]
    _ <- succeeded =<< state world ["requirement", "add", "--source", "plan", "Two"]
    pure ()

-- | This many more requirements from the plan, each taking the next id.
requirementsAdded :: IORef World -> Int -> IO ()
requirementsAdded world n =
    for_ [1 .. n] $ \i ->
        succeeded
            =<< state
                world
                ["requirement", "add", "--source", "plan", "Holds " <> Text.pack (show i)]

{- | A review run of this target at this Fuel, in the world 'onGitHub'
gives, ctx giving the same diff of the branch from @main@; @state next@'s
advice at @review_plan@ ('atPlanOf').
-}
atPlanAt :: Text -> IORef World -> [Text] -> IO [Text]
atPlanAt = atPlanOf id

{- | 'atPlanAt' in the world 'onGitHub' gives, ctx giving the same diff of
the branch from @main@, then changed by this: @state next@ gathers, then the
risk loop takes a skeptic's READY with facts and ends by its records
('researchedLoops').
-}
atPlanOf :: (World -> World) -> Text -> IORef World -> [Text] -> IO [Text]
atPlanOf edit fuel world target = do
    modifyIORef' world (edit . fromMain . onGitHub)
    _ <- startedIn world (["--flow", "review"] <> target)
    _ <- succeeded =<< state world ["record", "fuel.set", fuel]
    _ <- succeeded =<< state world ["next"]
    _ <- researchedLoops world
    succeeded =<< state world ["next"]
  where
    fromMain w = w {ctxDiffs = ((Branch "main", headOf w.commits), prDiff) : w.ctxDiffs}

-- | A review of 'prUrl' at @review_plan@ at this Fuel with R1 and R2 and a gathered diff of these files, each modified.
atPlanWithDiff :: Text -> IORef World -> [Text] -> IO ()
atPlanWithDiff fuel world files = do
    _ <-
        atPlanOf
            (withChanges [(Fixtures.path file, Hunk 1 1) | file <- files])
            fuel
            world
            ["--pr", prUrl]
    addRequirements world

-- | ctx giving a diff of these files, each modified in this one hunk.
withChanges :: [(Path, Hunk)] -> World -> World
withChanges files w =
    w
        { ctxDiffs = [(pair, diff {folder = changed files}) | (pair, diff) <- w.ctxDiffs]
        }

{- | ctx's folder for a diff of these files, each modified in this one hunk:
per file an index row over two diff lines, its header and its hunk header.
-}
changed :: [(Path, Hunk)] -> DiffFolder
changed files =
    DiffFolder
        { index = Text.unlines (zipWith row [1 :: Int, 3 ..] paths)
        , status = Text.unlines (map ("M\t" <>) paths)
        , diff = Text.unlines (concatMap fileLines files)
        , filtered = Map.empty
        }
  where
    paths = map (pathText . fst) files
    row first path = Text.unwords [path, tshow first, tshow (first + 1)]
    fileLines (path, hunk) =
        [ "diff --git a/" <> pathText path <> " b/" <> pathText path
        , "@@ -1 +" <> tshow hunk.start <> "," <> tshow hunk.count <> " @@"
        ]
    tshow :: (Show a) => a -> Text
    tshow = Text.pack . show

notes :: FilePath
notes = "/notes"

-- | A file written outside @state@, as an agent writes the breakdown.
putFile :: IORef World -> FilePath -> Text -> IO ()
putFile world path = putBytes world path . encodeUtf8

-- | 'putFile' of bytes, in no encoding.
putBytes :: IORef World -> FilePath -> ByteString -> IO ()
putBytes world path content = modifyIORef' world $ \w ->
    let disk = w.disk
     in w {disk = disk {files = Map.insert path content disk.files}}

-- | A file deleted outside @state@.
removeFile :: IORef World -> FilePath -> IO ()
removeFile world path =
    modifyIORef'
        world
        (\w -> w {disk = w.disk {files = Map.delete path w.disk.files}})

{- | A 10x run at its fan-out with tasks @t1@ and @t2@, @t2@ depending on
@t1@, @t2@ heavy; the run's id.
-}
tenXAtFanOut :: IORef World -> IO Text
tenXAtFanOut world =
    tenXAtFanOutOf world [plainTask "t1" [], (plainTask "t2" ["t1"]) {heavy = True}]

-- | A 10x run at its fan-out with these tasks; the run's id.
tenXAtFanOutOf :: IORef World -> [Task] -> IO Text
tenXAtFanOutOf world = tenXAtFanOutBy world []

-- | A 10x run started with these further init arguments, at its fan-out with these tasks; the run's id.
tenXAtFanOutBy :: IORef World -> [Text] -> [Task] -> IO Text
tenXAtFanOutBy world argv tasks = do
    tenX <- startedIn world (["--flow", "10x"] <> argv)
    mapM_ (succeeded <=< state world) (breakdownArgs tasks)
    pure tenX

{- | The child run a parent's brief starts for this task, in the notes dir
given, in 'childWorktree', where later calls run; its id.
-}
childRun :: IORef World -> Text -> FilePath -> Text -> IO Text
childRun world parent dir task = do
    atWorktree world childWorktree
    startedIn world ["--notes", Text.pack dir, "--parent", parent, "--task", task]

{- | A child review run of this run, at its review fork, of the PR, with
no hook, its blockers reviewer raising this many findings, the triage
keeping each, with these @triage.done@ arguments too ('childJudged'), then
handed back by the child's lead, which settles the parent's await. Later calls run in the
parent's worktree again. The child's id.
-}
childReview :: IORef World -> Text -> [Text] -> Int -> [Text] -> IO Text
childReview world parent groups kept judgement = do
    child <- childJudged world parent groups kept judgement
    -- The child's @state next@ past its hand_back is what hands it back.
    mapM_ (succeeded <=< state world) [["record", "handback.done"], ["next"]]
    atWorktree world "/work"
    pure child

{- | A child review run of this run, of the PR, with no hook: started in
the parent's worktree, it works in one of its own, where later calls run,
moved past its gather, at Low on a code tier, these requirement groups
recorded, each reviewer it plants sent and handed back by the lead's
records, its blockers reviewer raising this many findings
('childHandback'), then triaged with these @triage.done@ arguments, each
finding kept. The child's id.
-}
childJudged :: IORef World -> Text -> [Text] -> Int -> [Text] -> IO Text
childJudged world parent groups kept judgement = do
    -- A finished run's notes dir starts no other: a later child takes the next one free.
    taken <- (.disk.dirs) <$> readIORef world
    let fresh =
            fromMaybe
                "/review"
                ( find
                    (`Set.notMember` taken)
                    ("/review" : ["/review-" <> show n | n <- [2 :: Int ..]])
                )
    child <-
        startedIn
            world
            [ "--notes"
            , Text.pack fresh
            , "--parent"
            , parent
            , "--flow"
            , "review"
            , "--pr"
            , prUrl
            ]
    mapM_
        (succeeded <=< state world)
        [ ["record", "fuel.set", "low"]
        , ["override", "review_plan", "the sources are gathered"]
        , ["record", "review_plan.done", "code"] <> groups
        ]
    tasks <- succeeded =<< state world ["tasks"]
    let reviewers = plantedReviewers tasks
    mapM_
        (\reviewer -> succeeded =<< state world ["reviewer", "spawned", reviewer])
        reviewers
    mapM_
        ( \reviewer ->
            succeeded
                =<< stateIn
                    world
                    (encodeUtf8 (childHandback kept tasks reviewer))
                    ["handback", reviewerRole reviewer, "--reviewer", reviewer]
        )
        reviewers
    _ <-
        succeeded
            =<< state world (["record", "triage.done"] <> keeping kept <> judgement)
    pure child

{- | The ids the kernel gives the findings a child review's blockers
reviewer raises when it raises this many ('childHandback'): a child
review's first round, numbered from 1. Each is a row of its judgement.
-}
childFindings :: Int -> [Text]
childFindings kept = ["1.blockers." <> Text.pack (show k) | k <- [1 .. kept]]

-- | The @triage.done@ arguments keeping each of 'childFindings'.
keeping :: Int -> [Text]
keeping = concatMap (\fid -> ["--decide", fid <> "=kept:major:other"]) . childFindings

-- | The ids of @state tasks@' @reviewer <id> (...): planned@ lines.
plantedReviewers :: [Text] -> [Text]
plantedReviewers = concatMap $ \line -> case Text.words line of
    "reviewer" : reviewer : _ -> [reviewer]
    _ -> []

{- | A clean review's hand-back by this reviewer, planted as these @state
tasks@ lines list it: it read no file, found nothing, and judges met each
requirement its group lists. Enough on a diff reviewed whole, where no slot
hands over.
-}
cleanHandback :: [Text] -> Text -> Text
cleanHandback = childHandback 0

{- | 'cleanHandback', but the blockers reviewer raises this many findings,
each on the file it lists read: the ones 'childFindings' names.
-}
childHandback :: Int -> [Text] -> Text -> Text
childHandback kept tasks reviewer =
    Text.unlines
        (["READY", "## Coverage"] <> read' <> ["## Findings"] <> findings <> verdicts)
  where
    (read', findings) = case (reviewer, kept) of
        ("blockers", n) | n > 0 -> (["src/Lib.hs"], concatMap finding [1 .. n])
        _ -> ([], ["none"])
    finding k =
        [ "F"
            <> Text.pack (show k)
            <> " src/Lib.hs:"
            <> Text.pack (show k)
            <> " Major the check is gone"
        , "   a blank input reaches the write"
        , "   Fix: check the input again"
        ]
    verdicts = case concatMap grouped tasks of
        [] -> []
        listed -> "## Requirements" : [requirement <> " Met it holds" | requirement <- listed]
    -- @reviewer G1 (group of R1 R2): planned@
    grouped line = case Text.words line of
        "reviewer" : named : "(group" : "of" : rest
            | named == reviewer ->
                let (before, closing) = break (Text.isSuffixOf "):") rest
                 in before <> map (Text.dropEnd 2) (take 1 closing)
        _ -> []

-- | The lead spawns reviewer @agent@ on this reviewer, its spawner's hook binding it.
spawnReviewer :: IORef World -> Text -> Text -> IO ()
spawnReviewer world agent reviewer = spawnReviewerAs world (reviewerRole reviewer) agent reviewer

-- | 'spawnReviewer' of an agent of this role.
spawnReviewerAs :: IORef World -> Text -> Text -> Text -> IO ()
spawnReviewerAs world role agent reviewer = do
    _ <-
        succeeded
            =<< hook
                world
                "spawn"
                (spawnedWith role agent ("Reviewer: " <> reviewer <> "\nReview it.\n"))
    _ <- succeeded =<< hook world "bind" (spawnResultOf role agent)
    pure ()

-- | 'spawnReviewer', then the agent hands back this report, its hook recording it.
reviewerHandsBack :: IORef World -> Text -> Text -> Text -> IO ()
reviewerHandsBack world agent reviewer report = do
    spawnReviewer world agent reviewer
    _ <-
        succeeded
            =<< hook world "handback" (handedBackBy (reviewerRole reviewer) agent report)
    pure ()

-- | A researcher of this role and agent id spawned and handing back this report, each by its hook.
researched :: IORef World -> Text -> Text -> Text -> IO ()
researched world role agent report = do
    _ <- succeeded =<< harnessSpawn world (spawnedAs role agent)
    _ <- succeeded =<< hook world "bind" (spawnResultOf role agent)
    _ <- succeeded =<< hook world "handback" (handedBackBy role agent report)
    pure ()

{- | A review's risk loop walked as a strict run plans on: its research,
its skeptic 'researched' with READY and facts, its enough and its
notes.done. The output of each of those two last records, in order.
-}
researchedLoops :: IORef World -> IO [[Text]]
researchedLoops world = do
    _ <- succeeded =<< state world ["record", "risk.research"]
    researched world "skeptic" "skeptic-1" "READY\nThe facts.\n"
    traverse
        (succeeded <=< state world . ("record" :))
        [["risk.enough"], ["risk/notes.done"]]

-- | The role a reviewer of this slot runs as, as its SPAWN names it.
reviewerRole :: Text -> Text
reviewerRole slot =
    maybe
        (error ("no reviewer slot: " <> Text.unpack slot))
        (\parsed -> roleText (Reviewer.roleOf parsed.reviewer))
        (Review.parseSlot slot)

-- | An architect run whose engineer's prompt hands the work to a child engineer: at the fork that spawns it.
delegating :: IORef World -> IO Text
delegating world = do
    architect <- startedIn world ["--flow", "architect"]
    mapM_
        (succeeded <=< state world)
        ( [ ["record", "fuel.set", "balanced"]
          , ["record", "architect.prompt"]
          , ["record", "prompt_kind.engineer"]
          , ["record", "prompt_how.spawn"]
          , ["record", "spawn/brief.written", "/notes/prompt-store.md"]
          ] ::
            [[Text]]
        )
    pure architect

-- | A child run of the parent that names no task, in 'childWorktree', where later calls run; its id.
untaskedChild :: IORef World -> Text -> IO Text
untaskedChild world parent = do
    atWorktree world childWorktree
    startedIn world ["--notes", "/child", "--parent", parent]

-- | The worktree a child runs in, apart from the parent's at @/work@.
childWorktree :: FilePath
childWorktree = "/child-work"

-- | Later calls run in this worktree, on the disk from now on: its git dir is its top's @.git@.
atWorktree :: IORef World -> FilePath -> IO ()
atWorktree world top = modifyIORef' world $ \w ->
    let disk = w.disk
     in w
            { gitDir = Right (top </> ".git")
            , disk = disk {dirs = disk.dirs <> Set.fromList [top, top </> ".git"], cwd = top}
            }

-- | The clock moved on these seconds: later calls stamp and read the time so.
later :: IORef World -> NominalDiffTime -> IO ()
later world seconds = modifyIORef' world (\w -> w {clock = addUTCTime seconds w.clock})

-- | Another worktree at this top, its git dir its top's @.git@; calls run where they did.
addWorktree :: IORef World -> FilePath -> IO ()
addWorktree world top = modifyIORef' world $ \w ->
    let disk = w.disk
     in w
            { others = top : w.others
            , disk = disk {dirs = disk.dirs <> Set.fromList [top, top </> ".git"]}
            }

-- | The worktree at this top removed, as @git worktree remove@ does once its PR merged: its directory gone.
removeWorktree :: IORef World -> FilePath -> IO ()
removeWorktree world top = modifyIORef' world $ \w ->
    let disk = w.disk
     in w
            { others = filter (/= top) w.others
            , disk =
                disk {dirs = disk.dirs `Set.difference` Set.fromList [top, top </> ".git"]}
            }

-- | The worktree at this top deleted by hand, as @rm -rf@ does: its directory gone, git still recording it until a prune.
deleteWorktreeDir :: IORef World -> FilePath -> IO ()
deleteWorktreeDir world top = modifyIORef' world $ \w ->
    let disk = w.disk
        within dir = splitDirectories top `isPrefixOf` splitDirectories dir
     in w {disk = disk {dirs = Set.filter (not . within) disk.dirs}}

-- | The log of the worktree's notes' run as written, decoded row by row; it must read.
logged :: IORef World -> IO [Envelope]
logged world = loggedIn world notes

-- | The log of the run started in these notes as written, decoded row by row; it must read.
loggedIn :: IORef World -> FilePath -> IO [Envelope]
loggedIn world dir =
    either
        ( \(n, why) ->
            []
                <$ expectationFailure
                    ("the log's row " <> show n <> " does not read: " <> show why)
        )
        pure
        . traverse
            ( \(n, row) -> case decodeRow shipped row of
                Known e -> Right e
                other -> Left (n :: Int, other)
            )
        . zip [1 ..]
        =<< logRowsIn world dir

-- | The id of the worktree's notes' run.
runOf :: IORef World -> IO Text
runOf world =
    logged world >>= \case
        first : _ -> pure (runIdText first.run)
        [] -> "" <$ expectationFailure "no run logged"

loggedEvents :: IORef World -> IO [Text]
loggedEvents world = loggedEventsIn world notes

-- | The event types of the log of the run started in these notes.
loggedEventsIn :: IORef World -> FilePath -> IO [Text]
loggedEventsIn world dir = map (eventType . (.event)) <$> loggedIn world dir

-- | Each review source among these events, in order: its kind, origin and body; a diff index shows none.
reviewSources :: [Event] -> [(Text, Log.SourceOrigin, Text)]
reviewSources events =
    [ (Log.sourceKindText (Log.sourceKind source), origin, bodyOf source)
    | ReviewGathered origin source <- events
    ]
  where
    bodyOf = \case
        Log.Body _ text -> text
        Log.DiffIndex _ -> ""

prUrl :: Text
prUrl = "https://github.com/o/r/pull/1"

-- | What @gh pr view@ prints for the branch's PR into @main@.
draftPr :: Readiness -> PrView
draftPr = prOn "main"

-- | What @gh pr view@ prints for the branch's PR into this base, at @main@'s first commit.
prOn :: Text -> Readiness -> PrView
prOn base =
    printedPr
        . PullRequest (DraftPr (Url prUrl) (Branch base) (Branch "feat")) (headOf 0)

-- | GitHub holding the PR at 'prUrl', origin both its commits, and ctx their diff, 'prDiff'.
onGitHub :: World -> World
onGitHub w =
    w
        { graphql = [(gatherQuery (PrAddress repo 1), prReplyWith [])]
        , origin = Just "https://github.com/o/r"
        , originShas = [prBase]
        , originPulls = [(1, prHead)]
        , ctxDiffs = [((Branch hexBase, prHead), prDiff)]
        }
  where
    repo = fromMaybe (error "a repo") (parseRepo "o/r")

-- | ctx's folder for a diff of no file, under one rule file, with no earlier commit.
prDiff :: CtxDiff
prDiff = CtxDiff (DiffFolder "" "" "" Map.empty) "CLAUDE.md\n" ""

-- | GitHub's Gather reply for the PR at 'prUrl': its title, body and refs, these reviews, no issue or thread.
prReplyWith :: [Value] -> Value
prReplyWith = prReplyOf "Fixes the parser."

-- | 'prReplyWith', with this body.
prReplyOf :: Text -> [Value] -> Value
prReplyOf body reviews =
    object
        [ "data"
            .= object
                [ "repository"
                    .= object
                        [ "nameWithOwner" .= ("o/r" :: Text)
                        , "pullRequest"
                            .= object
                                [ "title" .= ("Parse the config" :: Text)
                                , "body" .= body
                                , "baseRefOid" .= hexBase
                                , "headRefOid" .= hexHead
                                , "comments" .= none
                                , "closingIssuesReferences" .= none
                                , "reviews" .= object ["totalCount" .= length reviews, "nodes" .= reviews]
                                , "reviewThreads" .= none
                                ]
                        ]
                ]
        ]
  where
    none = object ["totalCount" .= (0 :: Int), "nodes" .= ([] :: [Value])]

hexBase, hexHead :: Text
hexBase = Text.replicate 40 "a"
hexHead = "0123456789abcdef0123456789abcdef01234567"

prBase :: Sha
prBase = Sha hexBase

-- | The PR's head commit.
prHead :: Sha
prHead = Sha hexHead

-- | @git diff --numstat@ of the PR's head against its base: a binary file and a lockfile change no line.
prNumstat :: Text
prNumstat = "12\t3\tsrc/Config.hs\n-\t-\tlogo.png\n40\t40\tflake.lock\n"

-- | Edit the log of the worktree's notes' run by hand, row by row, as a store's rows are.
editLog :: IORef World -> ([EventRow] -> [EventRow]) -> IO ()
editLog world = editLogIn world notes

-- | Edit the log of the run started in these notes by hand, row by row.
editLogIn :: IORef World -> FilePath -> ([EventRow] -> [EventRow]) -> IO ()
editLogIn world dir edit = modifyIORef' world $ \w ->
    w
        { runs =
            maybe
                (withAccess Writable w.runs)
                (\found -> editRows found edit w.runs)
                (runIn w dir)
        }

{- | The rows and one more after them that this kernel does not read, as
another kernel could write it: an event type it does not know.
-}
appendUnread :: [EventRow] -> [EventRow]
appendUnread rows =
    rows
        <> [ lastRow {Row.seq = lastRow.seq + 1, Row.eventType = unknownType, payload = "{}"}
           | lastRow <- take 1 (reverse rows)
           ]

{- | The rows and a @span_started@ of this role after them, as the spawn hook
logs one: no command writes it.
-}
appendSpan :: Text -> [EventRow] -> [EventRow]
appendSpan role =
    appendEvent
        ( SpanStarted
            ( SpanStart
                (AgentRole role)
                (AgentRole role)
                (Harness "claude-code")
                ("brief of " <> role)
                Nothing
                Nothing
                Nothing
                NoRepo
            )
        )

-- | The rows and this event after them, as a hook or an older kernel logs it.
appendEvent :: Event -> [EventRow] -> [EventRow]
appendEvent = appendEventAfter 0

-- | 'appendEvent', this long after the last row.
appendEventAfter :: NominalDiffTime -> Event -> [EventRow] -> [EventRow]
appendEventAfter after event rows =
    rows
        <> [ eventRow
                e {source = Cli, seq = e.seq + 1, ts = addUTCTime after e.ts, event = event}
           | lastRow <- take 1 (reverse rows)
           , Known e <- [decodeRow shipped lastRow]
           ]

-- | The rows, each gathered diff with no head commit: as a kernel before the head was logged wrote them.
forgetReviewedHead :: [EventRow] -> [EventRow]
forgetReviewedHead = map $ \row -> case decodeRow shipped row of
    Known e
        | ReviewGathered origin (Log.DiffIndex diff) <- e.event ->
            eventRow
                e {event = ReviewGathered origin (Log.DiffIndex diff {Log.headSha = Nothing})}
    _ -> row

-- | The rows less those 'appendUnread' added.
lessUnread :: [EventRow] -> [EventRow]
lessUnread = filter ((/= unknownType) . (.eventType))

unknownType :: Text
unknownType = "no_such_event"

-- | The run's first row alone, of payload version 2, as a newer kernel could write it.
newerStart :: [EventRow] -> [EventRow]
newerStart rows = [row {Row.schemaVersion = 2} | row <- take 1 rows]

-- | The log of the worktree's notes' run as the rows the store holds.
logRows :: IORef World -> IO [EventRow]
logRows world = logRowsIn world notes

logRowsIn :: IORef World -> FilePath -> IO [EventRow]
logRowsIn world dir =
    ( \w ->
        maybe [] (\found -> fromMaybe [] (lookup found (rowsOf w.runs))) (runIn w dir)
    )
        <$> readIORef world

-- | The run whose first row starts it in these notes.
runIn :: World -> FilePath -> Maybe RunId
runIn w dir =
    listToMaybe
        [ found
        | (found, first : _) <- rowsOf w.runs
        , Known Envelope {event = Started start} <- [decodeRow shipped first]
        , start.notes == dir
        ]

-- | The run store takes no write from now on, as on a disk failure; it still reads.
storeDown :: IORef World -> IO ()
storeDown world = modifyIORef' world (\w -> w {runs = withAccess ReadOnly w.runs})

-- | A file's bytes as written, if it exists.
fileBytes :: IORef World -> FilePath -> IO (Maybe ByteString)
fileBytes world path = Map.lookup path . (.disk.files) <$> readIORef world

{- | The neutral hook event of the lead's (a @Null@ agent) or a subagent's
Claude Code session in the worktree, its transcript 'transcriptFile',
launched where the hook fires.
-}
hookEvent :: Value -> [Pair] -> LBS.ByteString
hookEvent = hookEventIn "/work"

hookEventIn :: FilePath -> Value -> [Pair] -> LBS.ByteString
hookEventIn cwd agent fields =
    encode
        ( object
            ( [ "session" .= String "s1"
              , "cwd" .= cwd
              , "agent" .= agent
              , "lead_role" .= Null
              , "harness" .= String "claude-code"
              , "transcript_path" .= transcriptFile
              , "launch_dir" .= cwd
              ]
                <> fields
            )
        )

-- | The @context@ of the reply printed, if any.
contextOf :: Ran -> Maybe Text
contextOf = replyField "context"

-- | The reason of the deny printed, if the hook denied the call.
denialOf :: Ran -> Maybe Text
denialOf said = case replyField "decision" said of
    Just "deny" -> replyField "reason" said
    _ -> Nothing

replyField :: Text -> Ran -> Maybe Text
replyField key said = case decodeStrictText (Text.concat said.out) of
    Just (Object reply) | Just (String value) <- KeyMap.lookup (fromText key) reply -> Just value
    _ -> Nothing

-- | A hook event as another session of the harness, by its id, sends it.
asSession :: Text -> LBS.ByteString -> LBS.ByteString
asSession session = editedEvent (KeyMap.insert "session" (String session))

-- | A hook event with its top-level fields edited.
editedEvent :: (Object -> Object) -> LBS.ByteString -> LBS.ByteString
editedEvent edit event = case decode event of
    Just (Object fields) -> encode (Object (edit fields))
    Just other -> error ("a test's hook event is no object: " <> show other)
    Nothing -> error "a test's hook event is no JSON"

-- | A run started here and bound to session @s1@, whose shell names it as the SessionStart hook exports it; its id.
boundRun :: IORef World -> IO Text
boundRun world = do
    started <- succeeded =<< state world ["init", "--notes", "/notes"]
    _ <- succeeded =<< hook world "bind" (leadInitRan (Text.unlines started))
    sessionExported world
    runOf world

-- | The lead's shell names its session @s1@, as the SessionStart hook exports it.
sessionExported :: IORef World -> IO ()
sessionExported world = modifyIORef' world (\w -> w {env = Map.insert "STATE_SESSION" "s1" w.env})

-- | An environment variable the commands and hooks the test runs next see.
exported :: IORef World -> String -> String -> IO ()
exported world name value = modifyIORef' world (\w -> w {env = Map.insert name value w.env})

-- | The lead's context past its warn limit alone: the run drains.
drained :: IORef World -> IO ()
drained world = do
    limited world
    _ <- succeeded =<< hook world "context" (contextAt 90 150)
    pure ()

-- | A context handover with this summary, its next step "go on", its index not yet reviewed.
unreviewedHandover :: Text -> [Text]
unreviewedHandover summary =
    ["handover", "--reason", "context", "--summary", summary, "--next", "go on"]

-- | 'unreviewedHandover', its index reviewed.
reviewedHandover :: Text -> [Text]
reviewedHandover summary = unreviewedHandover summary <> ["--reviewed"]

-- | Test-sized limits for every caller: hand over from 100 tokens, the hard stop at 200.
limited :: IORef World -> IO ()
limited world = limitedAt world 100 200

-- | These limits for every caller: hand over from the first, the hard stop at the second.
limitedAt :: IORef World -> Natural -> Natural -> IO ()
limitedAt world warn stop = do
    putBytes
        world
        limitsFile
        ( LBS.toStrict
            (encode (object ["main" .= own, "roles" .= object [], "other" .= own]))
        )
    exported world "AGENT_CONTEXT_LIMITS" limitsFile
  where
    own = object ["warn" .= warn, "stop" .= stop]
    limitsFile = "/etc/context.json"

-- | The lead's tool call done, its context grown from these tokens to these.
contextAt :: Natural -> Natural -> LBS.ByteString
contextAt = calledAt Null "read" (object ["file_path" .= String "/work/a.hs"])

-- | This agent's call of this tool with this input done, its context grown from these tokens to these.
calledAt :: Value -> Text -> Value -> Natural -> Natural -> LBS.ByteString
calledAt agent tool input previous tokens =
    hookEvent
        agent
        [ "event" .= String "afterTool"
        , "tool" .= tool
        , "call" .= Null
        , "input" .= input
        , "output" .= object []
        , "context" .= object ["tokens" .= tokens, "previous" .= previous]
        ]

sessionStart :: LBS.ByteString
sessionStart = sessionStartIn "/work"

-- | The lead's fresh Claude Code session starting in this directory, its transcript 'transcriptFile'.
sessionStartIn :: FilePath -> LBS.ByteString
sessionStartIn cwd =
    hookEventIn
        cwd
        Null
        [ "event" .= String "sessionStart"
        , "source" .= String "startup"
        , "request_model" .= Null
        ]

transcriptFile :: FilePath
transcriptFile = "/home/u/.claude/projects/p/s1.jsonl"

-- | A subagent of this role hands back @READY@.
handedBack :: Text -> LBS.ByteString
handedBack role = handedBackBy role "a1" "READY\nDone.\n"

-- | A subagent of this role and id hands back this report.
handedBackBy :: Text -> Text -> Text -> LBS.ByteString
handedBackBy role agent report =
    hookEvent
        (subagentOf role agent)
        [ "event" .= String "beforeTool"
        , "tool" .= String "handback"
        , "call" .= Null
        , "input" .= object ["message" .= report]
        , "history" .= ([] :: [Text])
        , "usage" .= Null
        ]

-- | The lead spawns a subagent @a1@ of this role.
spawned :: Text -> LBS.ByteString
spawned role = spawnedAs role "a1"

-- | The lead spawns a subagent of this role that will be this agent, by the call 'spawnCall' names.
spawnedAs :: Text -> Text -> LBS.ByteString
spawnedAs role agent = spawnedWith role agent ("Work as the " <> role <> ".")

-- | The lead spawns implementer @a1@ with its brief for this slice at v1, as @state brief@ prints it.
spawnedSlice :: Text -> LBS.ByteString
spawnedSlice slice = spawnedSliceBy slice "a1"

-- | The lead spawns an implementer of this id with its brief for this slice at v1.
spawnedSliceBy :: Text -> Text -> LBS.ByteString
spawnedSliceBy slice agent =
    spawnedWith
        "implementer"
        agent
        ( "Slice: "
            <> slice
            <> "\nBrief: v1\nHand back with the line `Brief: v1`.\n\nBuild it.\n"
        )

-- | The lead spawns a subagent of this role and id with this prompt.
spawnedWith :: Text -> Text -> Text -> LBS.ByteString
spawnedWith role agent prompt =
    hookEvent
        Null
        [ "event" .= String "beforeTool"
        , "tool" .= String "delegate"
        , "call" .= spawnCall agent
        , "input" .= object ["subagent_type" .= role, "prompt" .= prompt]
        , "history" .= ([] :: [Text])
        , "usage" .= Null
        ]

{- | The lead's spawn as its harness starts it: by the harness's spawner
tool where it names one (@STATE_SPAWNER@), which starts every spawn of a
strict run then, else by the lead's own call.
-}
harnessSpawn :: IORef World -> LBS.ByteString -> IO Ran
harnessSpawn world event = do
    named <- Map.member "STATE_SPAWNER" . (.env) <$> readIORef world
    hook world "spawn" (if named then bySpawner event else event)

-- | A spawn as the harness's spawner tool sends it: the event names the spawner its origin.
bySpawner :: LBS.ByteString -> LBS.ByteString
bySpawner = editedEvent (KeyMap.insert "origin" (String "spawner"))

{- | The tool call that spawns this agent: its spawn and its result share it.
Named by the agent, which the harness tells only in the result, so a test
pairs the two.
-}
spawnCall :: Text -> Text
spawnCall agent = "toolu_" <> agent

-- | A subagent @a1@ of this role starting in the worktree.
agentStarted :: Text -> LBS.ByteString
agentStarted role = agentStartedAs role "a1"

-- | A subagent of this role and id starts.
agentStartedAs :: Text -> Text -> LBS.ByteString
agentStartedAs role agent =
    hookEvent
        (subagentOf role agent)
        ["event" .= String "agentStart"]

-- | A subagent of this role and id, as a hook event names its agent.
subagentOf :: Text -> Text -> Value
subagentOf role agent = object ["id" .= agent, "role" .= role]

-- | The lead about to edit a file in the worktree.
editCall :: LBS.ByteString
editCall =
    hookEvent
        Null
        [ "event" .= String "beforeTool"
        , "tool" .= String "edit"
        , "call" .= Null
        , "input" .= object ["file_path" .= String "/work/a.hs"]
        , "history" .= ([] :: [Text])
        , "usage" .= Null
        ]

-- | The lead about to run this shell command in the worktree.
stateCall :: Text -> LBS.ByteString
stateCall = stateCallFrom Null

-- | This agent (the lead: 'Null') about to run this shell command in the worktree.
stateCallFrom :: Value -> Text -> LBS.ByteString
stateCallFrom agent command =
    hookEvent
        agent
        [ "event" .= String "beforeTool"
        , "tool" .= String "shell"
        , "call" .= Null
        , "input" .= object ["command" .= command]
        , "history" .= ([] :: [Text])
        , "usage" .= Null
        ]

-- | The lead's spawn of a subagent @a1@ of this role, done: its result names the agent.
spawnResult :: Text -> LBS.ByteString
spawnResult role = spawnResultOf role "a1"

-- | The lead's spawn of a subagent of this role and id, done.
spawnResultOf :: Text -> Text -> LBS.ByteString
spawnResultOf = spawnResultFrom Null

-- | A subagent of this role and id spawning one of that role and id, done.
spawnResultBy :: Text -> Text -> Text -> Text -> LBS.ByteString
spawnResultBy spawnerRole spawner = spawnResultFrom (subagentOf spawnerRole spawner)

spawnResultFrom :: Value -> Text -> Text -> LBS.ByteString
spawnResultFrom spawner role agent =
    hookEvent
        spawner
        [ "event" .= String "afterTool"
        , "tool" .= String "delegate"
        , "call" .= spawnCall agent
        , "input" .= object ["subagent_type" .= role]
        , "output"
            .= object
                ["status" .= String "completed", "agentId" .= String agent, "agentType" .= role]
        , "context" .= Null
        ]

-- | A subagent of this role and id ran @state init@, which printed this.
initRan :: Text -> Text -> Text -> LBS.ByteString
initRan role agent = initRanBy (subagentOf role agent)

-- | The lead ran @state init@, which printed this.
leadInitRan :: Text -> LBS.ByteString
leadInitRan = initRanBy Null

initRanBy :: Value -> Text -> LBS.ByteString
initRanBy agent stdout =
    hookEvent
        agent
        [ "event" .= String "afterTool"
        , "tool" .= String "shell"
        , "call" .= Null
        , "input" .= object ["command" .= String "state init"]
        , "output" .= object ["stdout" .= stdout, "stderr" .= String ""]
        , "context" .= Null
        ]

-- | The lead typing @/<skill>@, with these words after it when the harness gives them.
typedSkill :: Text -> Maybe Text -> LBS.ByteString
typedSkill skill args =
    hookEvent
        Null
        ["event" .= String "promptExpansion", "skill" .= skill, "args" .= args]

-- | A subagent of this role and id stops, these agents running in the session.
agentStop :: Text -> Text -> [Text] -> LBS.ByteString
agentStop role agent = agentStopUsing role agent Null Null

-- | 'agentStop', having used these tokens, answered by this model (@Null@: unknown).
agentStopUsing :: Text -> Text -> Value -> Value -> [Text] -> LBS.ByteString
agentStopUsing role agent usage model = stopOf (subagentOf role agent) usage model Null

-- | 'agentStop', none running, its agent leaving this closing message.
agentStopSaying :: Text -> Text -> Text -> LBS.ByteString
agentStopSaying role agent message = stopOf (subagentOf role agent) Null Null (String message) []

-- | The lead stops, these agents running in the session.
leadStop :: [Text] -> LBS.ByteString
leadStop = stopOf Null Null Null Null

stopOf :: Value -> Value -> Value -> Value -> [Text] -> LBS.ByteString
stopOf agent usage model message running =
    hookEvent
        agent
        [ "event" .= String "agentStop"
        , "running" .= running
        , "usage" .= usage
        , "response_model" .= model
        , "final_message" .= message
        , "waits" .= ([] :: [Value])
        ]

-- | The lead's call stopping the agent of this id, done.
stopCall :: Text -> LBS.ByteString
stopCall agent =
    hookEvent
        Null
        [ "event" .= String "afterTool"
        , "tool" .= String "stopAgent"
        , "call" .= Null
        , "input" .= object ["task_id" .= agent]
        , "output" .= object ["message" .= String "stopped"]
        , "context" .= Null
        ]

-- | What a scenario does between two @state next@ calls.
data Act
    = Record [Text]
    | -- | A role's hand-back on stdin, given the worktree's HEAD.
      Handback Text (Text -> Text)
    | -- | A commit of one changed line.
      Commit
    | -- | The draft PR GitHub reports from now on: @next@ records @draft.done@ from it.
      OpenPr
    | Override Text
    | -- | The lead writes its plan to the notes dir and records @plan.done@.
      Planned
    | -- | @state slice@ with these arguments.
      Slicing [Text]
    | -- | This slice's implementer's hand-back on stdin, given the worktree's HEAD.
      SliceHandback Text (Text -> Text)
    | -- | This fix slice's fixer's hand-back on stdin, given the worktree's HEAD.
      FixerHandback Text (Text -> Text)
    | -- | The lead merged this slice's branch: @state slice merged@ at the worktree's HEAD.
      Merged Text
    | -- | The lead merged every fix slice: @state record fix.done@ at the worktree's HEAD.
      FixJoined
    | {- | A child review run of the run, with no hook: its requirement
      groups, the findings it keeps, then its triage's other arguments
      ('childReview').
      -}
      ChildReview [Text] Int [Text]

{- | Starts the run, then each act and a @state next@ after it, every call
exiting 0. The @recorded@ lines they print, without their sequence numbers.
-}
drive :: IORef World -> [Act] -> IO [Text]
drive world acts = recorded . concat <$> driveOut world acts

-- | As 'drive', each call's whole output: the first @next@'s, then each act's with its @next@.
driveOut :: IORef World -> [Act] -> IO [[Text]]
driveOut world acts = do
    _ <- startedRun world
    first <- succeeded =<< state world ["next"]
    (first :) <$> driveOn world acts

-- | As 'driveOut' on the run started already: each act's whole output with its @next@.
driveOn :: IORef World -> [Act] -> IO [[Text]]
driveOn world = traverse (\act -> (<>) <$> perform act <*> next)
  where
    next = succeeded =<< state world ["next"]
    perform = \case
        Record argv -> succeeded =<< state world ("record" : argv)
        Handback role report -> do
            Sha sha <- headOf . (.commits) <$> readIORef world
            succeeded =<< stateIn world (encodeUtf8 (report sha)) ["handback", role]
        Commit -> [] <$ modifyIORef' world (\w -> w {commits = w.commits + 1})
        OpenPr -> [] <$ modifyIORef' world (\w -> w {pr = draftPr IsDraft})
        Override to -> succeeded =<< state world ["override", to, "the", "test", "starts", "here"]
        Planned -> do
            putFile world plan "the plan"
            succeeded =<< state world ["record", "plan.done", Text.pack plan]
        Slicing argv -> succeeded =<< state world ("slice" : argv)
        SliceHandback slice report -> slicedBack "implementer" slice report
        FixerHandback slice report -> slicedBack "fixer" slice report
        Merged slice -> do
            Sha sha <- headOf . (.commits) <$> readIORef world
            succeeded =<< state world ["slice", "merged", slice, sha]
        FixJoined -> do
            Sha sha <- headOf . (.commits) <$> readIORef world
            succeeded =<< state world ["record", "fix.done", sha]
        ChildReview groups kept judgement -> do
            parent <- runOf world
            [] <$ childReview world parent groups kept judgement
    plan = notes </> "plan.md"
    slicedBack role slice report = do
        Sha sha <- headOf . (.commits) <$> readIORef world
        succeeded
            =<< stateIn world (encodeUtf8 (report sha)) ["handback", role, "--slice", slice]

-- | The @recorded <seq> <event> -> <state>@ lines of an output, without their sequence numbers.
recorded :: [Text] -> [Text]
recorded = concatMap $ \line -> case Text.words line of
    ["recorded", _, event, "->", at] -> [event <> " -> " <> at]
    _ -> []

ready, reviewed, simplified :: Text -> Text
ready _ = "READY\nDone.\n"
reviewed sha = "| # | Finding |\n|---|---|\nReviewed head: " <> sha <> "\n"
simplified sha = "READY\nSimplified: " <> sha <> "\n"

-- | Balanced, moved to the review's fork by override.
atReview :: [Act]
atReview = [Record ["fuel.set", "balanced"], Override "spawn_review"]

-- | From the start through the draft PR, a first commit on it, one slice built and merged.
toImplement :: [Act]
toImplement = atImplement <> built

-- | A Balanced run to its first Simplify of the PR.
toSimplifyPr :: [Act]
toSimplifyPr =
    Record ["fuel.set", "balanced"]
        : toImplement
            <> [ ChildReview [] 0 []
               , Record ["pick.final"]
               , Handback "pr-describer" ready
               , Handback "pr-visualizer" ready
               ]

balancedPath :: [Act]
balancedPath =
    toSimplifyPr
        <> [ Handback "pr-simplifier" simplified
           , Record ["await_ci.green"]
           , Record ["ready.done", prUrl]
           , Record ["gaps.done"]
           ]

-- | One slice drawn, its implementer sent, done and merged: from @slice@ past the slices' await.
oneSlice :: [Act]
oneSlice = drawn <> built

-- | 'oneSlice''s path, from the draft PR's done to the merge leaving the slices' await and its join by itself.
oneSliceTranscript :: [Text]
oneSliceTranscript =
    [ "draft.done -> slice"
    , "slice_added -> slice"
    , "slice.done -> implementers"
    , "slice_spawned -> implementers"
    , "slice_handed_back -> implementers"
    , "slice_merged -> skip_refactor"
    ]

-- | Slice s1 drawn and its implementer sent: from @slice@ to the slices' await.
drawn :: [Act]
drawn =
    [ Slicing ["add", "s1", "Build", "it"]
    , Record ["slice.done"]
    , Slicing ["spawned", "s1"]
    ]

-- | Slice s1's implementer done and its branch merged.
built :: [Act]
built = [SliceHandback "s1" ready, Merged "s1"]

-- | A fix slice of this id drawn at the pick, fixing these problems as @--row@ and @--unmet@ flags.
fixSlice :: Text -> [Text] -> Act
fixSlice slice problems = Slicing (["add", slice] <> problems <> ["Fix", "it"])

-- | This fix slice's fixer sent, done and merged, then the fix's join: from the fixers' await to @re_review@.
fixed :: Text -> [Act]
fixed slice =
    [Slicing ["spawned", slice], FixerHandback slice ready, Merged slice, FixJoined]

-- | From the start to the slices' await: the draft PR, a first commit, one slice drawn and its implementer sent.
atImplement :: [Act]
atImplement = toSliceStep <> drawn

-- | From the start to @slice@: the plan confirmed, the draft PR and a first commit on it.
toSliceStep :: [Act]
toSliceStep =
    [ Record ["gather.research"]
    , Record ["gather/research.spawned"]
    , Handback "researcher" ready
    ]
        <> throughDerisk
        <> [Planned]
        <> refinePasses
        <> [Record ["confirm.confirmed"], OpenPr, Commit]

-- | Each refine pass hands back, then the lead presents the plan: from @plan@'s done to @confirm@.
refinePasses :: [Act]
refinePasses =
    [ Handback "simplify-plan" ready
    , Handback "generalizer" ready
    , Handback "standards-plan" ready
    , Handback "align-plan" ready
    , Record ["present.done"]
    ]

-- | At Balanced, the gather's research picked: a researcher's spawn is recorded here.
atResearch :: [Act]
atResearch = [Record ["fuel.set", "balanced"], Record ["gather.research"]]

-- | The gather, then derisk, ended with no researcher open: each await goes on by itself to its notes, then on to @plan@.
throughDerisk :: [Act]
throughDerisk =
    [ Record ["gather.enough"]
    , Record ["gather/notes.done"]
    , Record ["derisk.enough"]
    , Record ["derisk/notes.done"]
    ]
