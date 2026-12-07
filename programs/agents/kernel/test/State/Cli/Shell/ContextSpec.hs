-- | @state@'s context facts over the doubles: init's goal and repo, artifacts, show, notes and handovers.
module State.Cli.Shell.ContextSpec (spec) where

import Data.Foldable (for_)
import Data.IORef (IORef, modifyIORef')
import Data.Text (Text)
import Data.Text qualified as Text
import Data.Text.Encoding (encodeUtf8)
import Hedgehog (evalIO, forAll, (===))
import Hedgehog.Gen qualified as Gen
import Hedgehog.Range qualified as Range
import Numeric.Natural (Natural)
import State.Artifact (
    Artifact (..),
    FileArtifact (..),
    FileKind (Transcript),
    FileRef (..),
    absPathText,
    fileKindText,
    keepsContent,
    sha256Of,
    sha256Text,
 )
import State.Cli.Shell.World (
    Act (..),
    Ran (..),
    World (..),
    appendSpan,
    atWorktree,
    delegating,
    draftPr,
    driveOn,
    editLog,
    hook,
    logged,
    loggedEvents,
    newWorld,
    notes,
    putBytes,
    putFile,
    refinePasses,
    removeFile,
    sessionStart,
    startedIn,
    startedRun,
    state,
    stateIn,
    succeeded,
    transcriptFile,
    untaskedChild,
 )
import State.Protocol.Advice (Readiness (..))
import State.Run.Event (
    Envelope (..),
    Event (..),
    Instruction (..),
    InstructionKind (..),
    Note (..),
    RefusalCode (..),
    Repo (..),
    SpanId (..),
    Start (..),
    verbatimText,
 )
import State.Run.Tier (Tier (..))
import Test.Hspec (
    Spec,
    before,
    describe,
    it,
    shouldBe,
    shouldReturn,
 )
import Test.Hspec.Hedgehog (hedgehog)

spec :: Spec
spec = describe "state's context facts over the doubles" . before newWorld $ do
    describe "init" $ do
        it
            "logs the goal word for word as the user's instructed goal, the git top as worktree and origin's repo"
            $ \world -> do
                modifyIORef' world (\w -> w {origin = Just "git@github.com:o/r.git"})
                _ <- startedIn world ["--goal", "ship  the fix"]
                (,) <$> startsOf world <*> goalsOf world
                    `shouldReturn` ([("/work", Just (Repo "o" "r"))], [(2, "ship  the fix")])

        it "logs no goal and no repo with no --goal and no GitHub origin" $ \world -> do
            modifyIORef' world (\w -> w {origin = Just "https://gitlab.com/o/r"})
            _ <- startedRun world
            (,) <$> startsOf world <*> goalsOf world
                `shouldReturn` ([("/work", Nothing)], [])

        it "keeps the goal a run started with when init resumes it with another" $ \world -> do
            _ <- startedIn world ["--goal", "first"]
            _ <-
                succeeded
                    =<< state world ["init", "--notes", Text.pack notes, "--goal", "second"]
            goalsOf world `shouldReturn` [(2, "first")]

    describe "artifact" $ do
        it
            "registers a file by its absolute path, digest and size, and shows its stored bytes"
            $ \world -> do
                run <- startedRun world
                putFile world "/work/notes.md" "hi\n"
                registered <-
                    state world ["artifact", "notes.md", "--kind", "research", "--tier", "useful"]
                removeFile world "/work/notes.md"
                shown <- state world ["artifact", "show", run <> ":2"]
                (registered.code, registered.out, shown.code, shown.out)
                    `shouldBe` ( 0
                               ,
                                   [ "artifact "
                                        <> run
                                        <> ":2 research sha256:"
                                        <> digest "hi\n"
                                        <> " 3 bytes, content stored"
                                   , "show: state artifact show " <> run <> ":2"
                                   ]
                               , 0
                               , ["hi"]
                               )

        it "refuses a missing path and logs the refusal as file_unreadable" $ \world -> do
            _ <- startedRun world
            ran <-
                state world ["artifact", "gone.md", "--kind", "notes", "--tier", "useful"]
            (ran.code, take 1 ran.err)
                `shouldBe` ( 2
                           ,
                               [ "state artifact: file_unreadable /work/gone.md - it does not exist, or may not be read"
                               ]
                           )
            refusedCodes world `shouldReturn` [RefusalCode "file_unreadable"]

        it "registers a URL as given and shows it" $ \world -> do
            run <- startedRun world
            registered <-
                state
                    world
                    [ "artifact"
                    , "https://github.com/o/r/issues/7"
                    , "--kind"
                    , "ticket"
                    , "--tier"
                    , "useful"
                    ]
            shown <- state world ["artifact", "show", run <> ":2"]
            (registered.out, shown.out)
                `shouldBe` (
                               [ "artifact " <> run <> ":2 ticket https://github.com/o/r/issues/7"
                               , "show: state artifact show " <> run <> ":2"
                               ]
                           , ["https://github.com/o/r/issues/7"]
                           )
            loggedEvents world `shouldReturn` ["started", "artifact"]

        it "refuses text that is no URI for a URL's kind and logs nothing" $ \world -> do
            _ <- startedRun world
            refused <-
                state world ["artifact", "not a uri", "--kind", "ticket", "--tier", "useful"]
            refused.code `shouldBe` 2
            loggedEvents world `shouldReturn` ["started"]

        it "logs a file over the cap by path only, and show exits 3 naming its digest" $ \world -> do
            run <- startedRun world
            let big = Text.replicate 1048577 "a"
            putFile world "/work/big.log" big
            registered <-
                state world ["artifact", "big.log", "--kind", "download", "--tier", "archive"]
            shown <- state world ["artifact", "show", run <> ":2"]
            (registered.out, shown.code, take 1 shown.err)
                `shouldBe` (
                               [ "artifact "
                                    <> run
                                    <> ":2 download sha256:"
                                    <> digest big
                                    <> " 1048577 bytes, path only"
                               , "show: state artifact show " <> run <> ":2"
                               ]
                           , 3
                           ,
                               [ "state artifact: /work/big.log - sha256:"
                                    <> digest big
                                    <> ", its bytes not stored: a transcript, or over the cap"
                               ]
                           )

        -- Far under the cap, as a file near it would slow every try.
        it "shows the bytes of any file under the cap as registered" $ \_ -> hedgehog $ do
            world <- evalIO newWorld
            kind <- forAll (Gen.filter keepsContent Gen.enumBounded)
            bytes <- forAll (Gen.bytes (Range.linear 0 512))
            shown <- evalIO $ do
                run <- startedRun world
                putBytes world "/work/a.bin" bytes
                _ <-
                    succeeded
                        =<< state
                            world
                            ["artifact", "a.bin", "--kind", fileKindText kind, "--tier", "useful"]
                state world ["artifact", "show", run <> ":2"]
            (shown.code, shown.stdout) === (0, bytes)

        it "exits 4 for a line that is no artifact, and for a line the run lacks" $ \world -> do
            run <- startedRun world
            started <- state world ["artifact", "show", run <> ":1"]
            missing <- state world ["artifact", "show", run <> ":9"]
            (started.code, take 1 started.err, missing.code)
                `shouldBe` (4, ["state artifact: artifact " <> run <> ":1 - it is a started line"], 4)

        it "refuses a --from that names no artifact, before any write" $ \world -> do
            _ <- startedRun world
            putFile world "/work/a.md" "a"
            ran <-
                state
                    world
                    ["artifact", "a.md", "--kind", "plan", "--tier", "core", "--from", "1"]
            ran.code `shouldBe` 2
            loggedEvents world `shouldReturn` ["started"]

        it "logs the span that made the file, by the seq of its span_started" $ \world -> do
            _ <- startedRun world
            editLog world (appendSpan "engineer")
            putFile world "/work/report.md" "r"
            _ <-
                succeeded
                    =<< state
                        world
                        ["artifact", "report.md", "--kind", "report", "--tier", "useful", "--span", "2"]
            spans <-
                (\lines' -> [by | ArtifactLogged _ _ by _ _ <- map (.event) lines'])
                    <$> logged world
            spans `shouldBe` [Just (SpanId 2)]

        it "refuses a --span that starts no span, before any write" $ \world -> do
            _ <- startedRun world
            putFile world "/work/report.md" "r"
            ran <-
                state
                    world
                    ["artifact", "report.md", "--kind", "report", "--tier", "useful", "--span", "1"]
            ran.code `shouldBe` 2
            loggedEvents world `shouldReturn` ["started"]

    describe "path outcomes" $ do
        it "registers a plan.done's path as a plan artifact in the outcome's append" $ \world -> do
            _ <- startedRun world
            putFile world "/work/plan.md" "the plan"
            atPlan world
            ran <- state world ["record", "plan.done", "plan.md"]
            (ran.code, last ran.out) `shouldBe` (0, "next: state next")
            artifacts <- artifactsLogged world
            artifacts `shouldBe` ["/work/plan.md"]

        it
            "logs a plan.done whose plan is missing, with no artifact, and names the path"
            $ \world -> do
                _ <- startedRun world
                atPlan world
                ran <- state world ["record", "plan.done", "gone.md"]
                events <- loggedEvents world
                artifacts <- artifactsLogged world
                (ran.code, take 1 ran.out, last events, artifacts)
                    `shouldBe` ( 0
                               , ["file_unreadable /work/gone.md: gone or unreadable, no artifact logged"]
                               , "plan.done"
                               , []
                               )

        it
            "refuses a breakdown with no task added, and logs only the refusal"
            $ \world -> do
                _ <- startedIn world ["--flow", "10x"]
                _ <-
                    succeeded
                        =<< state world ["override", "breakdown", "the", "plan", "is", "agreed"]
                before' <- loggedEvents world
                ran <- state world ["record", "breakdown.done"]
                (ran.code, ran.err)
                    `shouldBe` ( 2
                               ,
                                   [ "state record: breakdown.done - no task was added at this breakdown step: the plan would have none"
                                   , "fix: state task add \"<id>\" \"<title>\" --base on_default --branch \"<branch>\" --fuel max && state record breakdown.done  # add each task before the breakdown is done"
                                   ]
                               )
                loggedEvents world `shouldReturn` (before' <> ["refused"])
                refusedCodes world `shouldReturn` [RefusalCode "no_task_added"]

    describe "note" $
        it "logs the note and prints its row and the next command" $ \world -> do
            run <- startedRun world
            ran <-
                state
                    world
                    ["note", "--topic", "traps", "--tier", "core", "the", "cache", "lies"]
            ran.out `shouldBe` ["note " <> run <> ":2 traps", "next: state next"]
            loggedEvents world `shouldReturn` ["started", "note"]

    describe "handover" $ do
        it
            "logs no artifact when no registered file changed, and names state next as the next step"
            $ \world -> do
                run <- goalRun world
                putFile world "/work/notes.md" "n"
                _ <- state world ["artifact", "notes.md", "--kind", "notes", "--tier", "useful"]
                ran <- handover world
                ran.out
                    `shouldBe` ["handover " <> run <> ":4", "next: state next"]
                loggedEvents world
                    `shouldReturn` ["started", "instructed", "artifact", "handover"]

        it
            "registers a changed file again, derived from the last, and skips a deleted one by name (R7)"
            $ \world -> do
                run <- goalRun world
                putFile world "/work/notes.md" "v1"
                putFile world "/work/b.md" "b"
                _ <- state world ["artifact", "notes.md", "--kind", "notes", "--tier", "useful"]
                _ <- state world ["artifact", "b.md", "--kind", "notes", "--tier", "useful"]
                putFile world "/work/notes.md" "v2"
                removeFile world "/work/b.md"
                ran <- handover world
                removeFile world "/work/notes.md"
                edited <- state world ["artifact", "show", run <> ":5"]
                original <- state world ["artifact", "show", run <> ":4"]
                derived <- artifactParents world
                (ran.code, ran.out, edited.out, original.out, derived)
                    `shouldBe` ( 0
                               ,
                                   [ "skipped /work/b.md: gone or unreadable, its last snapshot kept"
                                   , "artifact "
                                        <> run
                                        <> ":5 notes sha256:"
                                        <> digest "v2"
                                        <> " 2 bytes, content stored"
                                   , "handover " <> run <> ":6"
                                   , "next: state next"
                                   ]
                               , ["v2"]
                               , ["b"]
                               , [Nothing, Nothing, Just 3]
                               )

        it
            "registers the session's transcript by path and digest, with no bytes stored (S9)"
            $ \world -> do
                run <- goalRun world
                _ <- succeeded =<< hook world "resume" sessionStart
                putFile world transcriptFile "{}\n"
                ran <- handover world
                shown <- state world ["artifact", "show", run <> ":4"]
                transcripts <- transcriptsLogged world
                (ran.out, transcripts, shown.code)
                    `shouldBe` (
                                   [ "artifact "
                                        <> run
                                        <> ":4 transcript sha256:"
                                        <> digest "{}\n"
                                        <> " 3 bytes, path only"
                                   , "handover " <> run <> ":5"
                                   , "next: state next"
                                   ]
                               , [(Text.pack transcriptFile, digest "{}\n")]
                               , 3
                               )

        it "registers a transcript once, the first handover it can be read at" $ \world -> do
            _ <- goalRun world
            _ <- succeeded =<< hook world "resume" sessionStart
            unread <- handover world
            putFile world transcriptFile "a\n"
            _ <- succeeded =<< handover world
            _ <- succeeded =<< hook world "resume" sessionStart
            putFile world transcriptFile "a\nb\n"
            _ <- succeeded =<< handover world
            transcripts <- transcriptsLogged world
            (unread.code, map snd transcripts) `shouldBe` (0, [digest "a\n"])

        it "refuses a user's run with no goal, exit 2 with the fix, and logs nothing" $ \world -> do
            _ <- startedRun world
            before' <- loggedEvents world

            ran <- handover world

            after <- loggedEvents world
            (ran.code, ran.err, after)
                `shouldBe` ( 2
                           ,
                               [ "state handover: the packet lacks the run's goal - a fresh agent resumes from the packet alone"
                               , "fix: state record instructed goal '<the user's request, word for word>'"
                               ]
                           , before'
                           )

        it "takes the handover once the goal it refused for is logged" $ \world -> do
            _ <- startedRun world
            refused <- handover world
            _ <-
                succeeded =<< state world ["record", "instructed", "goal", "ship", "the", "fix"]

            ran <- handover world

            (refused.code, ran.code, drop 1 ran.out)
                `shouldBe` (2, 0, ["next: state next"])

        it "refuses an unreviewed context handover, exit 2, and logs nothing" $ \world -> do
            _ <- goalRun world
            before' <- loggedEvents world

            ran <- handoverFor "context" world

            after <- loggedEvents world
            (ran.code, after) `shouldBe` (2, before')

        it "takes a user's or a crash handover in one call, with no review" $ \world -> do
            _ <- goalRun world

            ran <- traverse (`handoverFor` world) ["user", "crash"]

            map (.code) ran `shouldBe` [0, 0]

        it "names the init that takes the run over on a user's handover" $ \world -> do
            run <- goalRun world

            ran <- handoverFor "user" world

            drop 1 ran.out `shouldBe` ["resume with: state init --resume " <> run]

        it
            "takes a spawned run's handover with no goal: its spawner's brief is its goal"
            $ \world -> do
                parent <- delegating world
                _ <- untaskedChild world parent

                ran <- handover world

                ran.code `shouldBe` 0

        it
            "refuses a run past its plan step whose plan is no registered file, naming the plan's path"
            $ \world -> do
                _ <- goalRun world
                atPlan world
                _ <- state world ["record", "plan.done", "/notes/plan.md"]

                ran <- handover world

                (ran.code, ran.err)
                    `shouldBe` ( 2
                               ,
                                   [ "state handover: the packet lacks the plan file - a fresh agent resumes from the packet alone"
                                   , "fix: state artifact /notes/plan.md --kind plan --tier core"
                                   ]
                               )

        it "refuses both a missing goal and plan, a fix line each, the goal first" $ \world -> do
            _ <- startedRun world
            atPlan world
            _ <- state world ["record", "plan.done", "/notes/plan.md"]

            ran <- handover world

            filter ("fix: " `Text.isPrefixOf`) ran.err
                `shouldBe` [ "fix: state record instructed goal '<the user's request, word for word>'"
                           , "fix: state artifact /notes/plan.md --kind plan --tier core"
                           ]

        it "takes the handover once the plan is registered" $ \world -> do
            _ <- goalRun world
            atPlan world
            _ <- state world ["record", "plan.done", "/notes/plan.md"]
            putFile world "/notes/plan.md" "the plan"
            _ <-
                succeeded
                    =<< state world ["artifact", "/notes/plan.md", "--kind", "plan", "--tier", "core"]

            ran <- handover world

            ran.code `shouldBe` 0

        it "takes the handover of a run whose plan.done registered its plan" $ \world -> do
            _ <- goalRun world
            atPlan world
            putFile world "/notes/plan.md" "the plan"
            _ <- succeeded =<< state world ["record", "plan.done", "/notes/plan.md"]

            ran <- handover world

            ran.code `shouldBe` 0

        it
            "takes the handover of an architect run whose two finalizes registered two designs"
            $ \world -> do
                _ <- startedIn world ["--flow", "architect", "--goal", "design the store"]
                _ <- succeeded =<< state world ["record", "fuel.set", "balanced"]
                for_ ["/notes/design-a.md", "/notes/design-b.md"] $ \design -> do
                    _ <-
                        driveOn
                            world
                            [ Record ["architect.finalize"]
                            , Record ["derisk.enough"]
                            , Record ["derisk/notes.done"]
                            ]
                    putFile world (Text.unpack design) "a design"
                    _ <- succeeded =<< state world ["record", "plan.done", design]
                    _ <- succeeded =<< state world ["next"]
                    _ <-
                        driveOn
                            world
                            (refinePasses <> [Record ["confirm.confirmed"], Record ["deliver.notes"]])
                    pure ()
                designs <- artifactsLogged world

                ran <- handover world

                (designs, ran.code) `shouldBe` (["/notes/design-a.md", "/notes/design-b.md"], 0)

    describe "tiers the kernel writes" $ do
        it "logs a plan.done's plan as core" $ \world -> do
            _ <- startedRun world
            putFile world "/work/plan.md" "the plan"
            atPlan world
            _ <- succeeded =<< state world ["record", "plan.done", "plan.md"]
            artifactTiers world `shouldReturn` [Core]

        it "logs a session's transcript as archive" $ \world -> do
            _ <- goalRun world
            _ <- succeeded =<< hook world "resume" sessionStart
            putFile world transcriptFile "{}\n"
            _ <- succeeded =<< handover world
            artifactTiers world `shouldReturn` [Archive]

        it "re-snapshots a changed file at the latest tier its source was moved to" $ \world -> do
            _ <- goalRun world
            putFile world "/work/notes.md" "v1"
            _ <-
                succeeded
                    =<< state world ["artifact", "notes.md", "--kind", "notes", "--tier", "useful"]
            _ <- succeeded =<< state world ["retier", "3", "--tier", "archive"]
            _ <- succeeded =<< state world ["retier", "3", "--tier", "core"]
            putFile world "/work/notes.md" "v2"
            _ <- succeeded =<< handover world
            artifactTiers world `shouldReturn` [Useful, Core]

        it
            "re-snapshots a changed file whose source is voided at the tier it was logged at"
            $ \world -> do
                _ <- goalRun world
                putFile world "/work/notes.md" "v1"
                _ <-
                    succeeded
                        =<< state world ["artifact", "notes.md", "--kind", "notes", "--tier", "archive"]
                _ <- succeeded =<< state world ["void", "3", "wrong", "file"]
                putFile world "/work/notes.md" "v2"
                _ <- succeeded =<< handover world
                artifactTiers world `shouldReturn` [Archive, Archive]

    describe "resume" $
        it "lists the spans the run keeps, a voided one dropped" $ \world -> do
            _ <- startedRun world
            editLog world (appendSpan "reviewer" . appendSpan "engineer")
            _ <- succeeded =<< state world ["void", "2", "spawned", "in", "error"]
            resumed <- succeeded =<< state world ["resume"]
            map (take 3 . Text.words) (filter (Text.isPrefixOf "  span ") resumed)
                `shouldBe` [["span", "reviewer", "3"]]

    describe "the run's end (R8)" $ do
        it "registers a changed file again before stop" $ \world -> do
            _ <- startedRun world
            putFile world "/work/notes.md" "v1"
            _ <- state world ["artifact", "notes.md", "--kind", "notes", "--tier", "useful"]
            putFile world "/work/notes.md" "v2"
            ran <- state world ["stop", "blocked", "no", "access"]
            ran.code `shouldBe` 0
            loggedEvents world `shouldReturn` ["started", "artifact", "artifact", "stop"]

        -- next reads only the fold: the flow it ends is not re-snapshotted (a known gap).
        it
            "reads no file in next: a registered file changed and one deleted log no artifact as the ready PR ends the run"
            $ \world -> do
                _ <- startedRun world
                putFile world "/work/notes.md" "v1"
                putFile world "/work/b.md" "b"
                _ <-
                    succeeded
                        =<< state world ["artifact", "notes.md", "--kind", "notes", "--tier", "useful"]
                _ <-
                    succeeded
                        =<< state world ["artifact", "b.md", "--kind", "notes", "--tier", "useful"]
                _ <- succeeded =<< state world ["override", "ready", "the", "PR", "is", "up"]
                putFile world "/work/notes.md" "v2"
                removeFile world "/work/b.md"
                modifyIORef' world (\w -> w {pr = draftPr IsReady})
                ran <- succeeded =<< state world ["next"]
                events <- loggedEvents world
                (any ("skipped " `Text.isPrefixOf`) ran, drop 4 events)
                    `shouldBe` (False, ["ready.done"])

        it "registers a changed file again before the hand-back that ends the run" $ \world -> do
            parent <- delegating world
            child <- untaskedChild world parent
            atWorktree world "/work"
            putFile world "/work/notes.md" "v1"
            _ <-
                succeeded
                    =<< state world ["artifact", "notes.md", "--kind", "notes", "--tier", "useful"]
            _ <- succeeded =<< state world ["record", "architect.enough"]
            _ <- succeeded =<< state world ["record", "architect/notes.done"]
            putFile world "/work/notes.md" "v2"
            _ <-
                succeeded
                    =<< stateIn
                        world
                        ("READY https://github.com/o/r/pull/1\nRun: " <> encodeUtf8 child)
                        ["handback", "engineer", "--child", child]
            artifacts <- artifactsLogged world
            artifacts `shouldBe` ["/work/notes.md", "/work/notes.md"]

-- | The run started, recorded to its plan step.
atPlan :: IORef World -> IO ()
atPlan world =
    for_
        [ ["fuel.set", "balanced"]
        , ["gather.enough"]
        , ["gather/notes.done"]
        , ["derisk.enough"]
        , ["derisk/notes.done"]
        ]
        $ \argv ->
            succeeded =<< state world ("record" : argv)

-- | @init@ with the user's goal, as a handover needs one; the run's id.
goalRun :: IORef World -> IO Text
goalRun world = startedIn world ["--goal", "ship the fix"]

-- | A context handover, its index reviewed.
handover :: IORef World -> IO Ran
handover world = state world (handoverArgs "context" <> ["--reviewed"])

handoverFor :: Text -> IORef World -> IO Ran
handoverFor reason world = state world (handoverArgs reason)

handoverArgs :: Text -> [Text]
handoverArgs reason =
    [ "handover"
    , "--reason"
    , reason
    , "--summary"
    , "half done"
    , "--next"
    , "finish"
    ]

digest :: Text -> Text
digest = sha256Text . sha256Of . encodeUtf8

-- | Each start's worktree and repo.
startsOf :: IORef World -> IO [(FilePath, Maybe Repo)]
startsOf world =
    ( \lines' ->
        [ (absPathText start.worktree, start.repo)
        | Started start <- map (.event) lines'
        ]
    )
        <$> logged world

-- | Each goal the user instructed, by its seq.
goalsOf :: IORef World -> IO [(Natural, Text)]
goalsOf world =
    ( \lines' ->
        [ (line.seq, verbatimText text)
        | line <- lines'
        , Instructed (Instruction GoalInstruction text) Nothing <- [line.event]
        ]
    )
        <$> logged world

-- | The path of each file artifact logged.
artifactsLogged :: IORef World -> IO [FilePath]
artifactsLogged world =
    ( \lines' ->
        [ absPathText file.ref.path
        | ArtifactLogged (File file) _ _ _ _ <- map (.event) lines'
        ]
    )
        <$> logged world

-- | The code of each refusal logged.
refusedCodes :: IORef World -> IO [RefusalCode]
refusedCodes world =
    (\lines' -> [note.code | Refused note <- map (.event) lines'])
        <$> logged world

-- | The path and digest of each transcript artifact logged.
transcriptsLogged :: IORef World -> IO [(Text, Text)]
transcriptsLogged world =
    ( \lines' ->
        [ (Text.pack (absPathText file.ref.path), sha256Text file.ref.sha256)
        | ArtifactLogged (File file) _ _ _ _ <- map (.event) lines'
        , file.kind == Transcript
        ]
    )
        <$> logged world

-- | The tier each artifact was logged at.
artifactTiers :: IORef World -> IO [Tier]
artifactTiers world =
    (\lines' -> [tier | ArtifactLogged _ _ _ _ tier <- map (.event) lines'])
        <$> logged world

-- | What each artifact logged derives from.
artifactParents :: IORef World -> IO [Maybe Natural]
artifactParents world =
    (\lines' -> [from | ArtifactLogged _ from _ _ _ <- map (.event) lines'])
        <$> logged world
