-- | @state resume@ over the doubles: the packet a fresh agent takes a run up from.
module State.Cli.ResumeSpec (spec) where

import Control.Monad (void, when, (<=<))
import Data.Entity.Event (EventRow)
import Data.Foldable (for_)
import Data.IORef (IORef, modifyIORef', newIORef, readIORef)
import Data.List (dropWhileEnd)
import Data.Map.Strict qualified as Map
import Data.Maybe (fromMaybe)
import Data.Payload.Event (Decoded (..), decodeRow, eventRow)
import Data.Payload.Upcast (shipped)
import Data.Text (Text)
import Data.Text qualified as Text
import Data.Text.Encoding (decodeUtf8Lenient, encodeUtf8)
import Data.Time (UTCTime (..), addUTCTime, fromGregorian)
import Data.Traversable (for)
import Hedgehog (Gen, annotateShow, evalIO, forAll, (===))
import Hedgehog.Gen qualified as Gen
import Hedgehog.Range qualified as Range
import Numeric.Natural (Natural)
import State.Artifact (
    FileArtifact (..),
    FileKind (..),
    FileRef (..),
    UrlKind (..),
    sha256Of,
    sizeOf,
 )
import State.Category.Flow (AgentRole (..))
import State.Cli.Packet (Cost (..), Item (..), ItemRef (..), Span (..))
import State.Cli.Packet qualified as Packet
import State.Cli.Resume (itemLoad, loadedItems)
import State.Cli.Shell.World (
    Act (..),
    Ran (..),
    World (..),
    addWorktree,
    appendEvent,
    appendSpan,
    appendUnread,
    askedQId,
    atWorktree,
    childRun,
    childWorktree,
    drive,
    editLog,
    hook,
    initRan,
    logRows,
    newWorld,
    prUrl,
    putFile,
    removeFile,
    removeWorktree,
    runOf,
    sessionStart,
    spawnResultOf,
    spawnedAs,
    startedIn,
    startedRun,
    state,
    stateIn,
    succeeded,
    tenXAtFanOutBy,
    toImplement,
    unknownType,
 )
import State.Golden (golden)
import State.Protocol.Hook (Called (..))
import State.Run.Event (
    Event (SpanEnded),
    SpanEnding (..),
    SpanId (..),
    TokenWord (..),
    unreported,
 )
import State.Run.EventGen (absolutePath, uri)
import State.Run.EventGen qualified as EventGen
import State.Run.RunGen (loadSteps, plainTask)
import State.Run.SelfResume (Tokens (..))
import State.Run.Tier (Tier (..), tierText)
import Test.Hspec (
    Spec,
    before,
    describe,
    it,
    runIO,
    shouldBe,
    shouldContain,
    shouldSatisfy,
 )
import Test.Hspec.Hedgehog (hedgehog)

spec :: Spec
spec = do
    loadedSpec
    doubles

-- | Which indexed item a lead's call loads, by the command the packet printed for it.
loadedSpec :: Spec
loadedSpec = describe "loadedItems" $ do
    steps <- runIO loadSteps
    let loaded = loadedItems steps EventGen.run indexed
    it "maps a read of an indexed file's path to its item" $
        loaded (CalledRead (absolutePath "/w/plan.md")) `shouldBe` [planItem]
    it "maps a read of a file no item indexes to nothing" $
        loaded (CalledRead (absolutePath "/w/other.md")) `shouldBe` []
    it "maps the artifact show of a stored file's seq to its item" $
        loaded (CalledShell "cd /w && state artifact show r7f2:3 | head")
            `shouldBe` [planItem]
    it "maps the very query the packet printed for a note to its note" $
        loaded (CalledShell (itemLoad EventGen.run noteItem.ref)) `shouldBe` [noteItem]
    it "maps a query written any other way to nothing" $
        loaded (CalledShell "state sql \"select text from notes where id = 2\"")
            `shouldBe` []
    it "maps a load of a core item to nothing: the packet holds it already" $
        loaded (CalledRead (absolutePath "/w/core.md")) `shouldBe` []
    it
        "maps every sized useful or archive item's own load back to it, and no other item's"
        $ hedgehog
        $ do
            items <- forAll genItems
            [loadedItems steps EventGen.run items (loadCall item) | item <- items]
                === [[item | item.tier /= Core, sized item] | item <- items]
  where
    indexed = [noteItem, planItem, coreItem]
    noteItem = Item (NoteItem 2 (Packet.Note "traps" "t")) Useful (Sized (Tokens 1)) []
    planItem = fileItem 3 "/w/plan.md" Plan Useful
    coreItem = fileItem 4 "/w/core.md" Plan Core
    sized item = case item.cost of
        Sized _ -> True
        Unsized -> False

{- | The call a lead makes to load an item as the packet prints it: a read
of a file whose bytes the run never stored, else the printed command.
-}
loadCall :: Item -> Called
loadCall item = case (item.ref, Text.isPrefixOf "state " printed) of
    (FileItem _ file, False) -> CalledRead file.ref.path
    _ -> CalledShell printed
  where
    printed = itemLoad EventGen.run item.ref

-- | Items of every kind at distinct seqs and paths, each at any tier.
genItems :: Gen [Item]
genItems = do
    kinds <-
        Gen.list
            (Range.linear 1 12)
            (Gen.element [note, stored, unstored, url, spanned])
    for (zip [1 ..] kinds) $ \(n, kind) -> do
        tier <- Gen.enumBounded
        tokens <- Gen.integral (Range.linear 0 50000)
        pure (kind n tier tokens)
  where
    note n tier tokens =
        Item
            (NoteItem n (Packet.Note "a \"topic\"" "$text`"))
            tier
            (Sized (Tokens tokens))
            []
    stored n tier _ = fileItem n ("/w/" <> show n <> " it's.md") Plan tier
    unstored n tier _ = fileItem n ("/w/" <> show n <> ".jsonl") Transcript tier
    url n tier _ =
        Item (UrlItem n Issue (uri "https://github.com/o/r/issues/7")) tier Unsized []
    spanned n tier tokens =
        Item
            (SpanItem (Span (SpanId n) (AgentRole "researcher") Nothing (tokens * 4)))
            tier
            (Sized (Tokens tokens))
            []

-- | A file item of 4 bytes at this path, of this kind.
fileItem :: Natural -> FilePath -> FileKind -> Tier -> Item
fileItem n path kind tier =
    Item
        ( FileItem
            n
            (FileArtifact kind (FileRef (absolutePath path) (sha256Of bytes) (sizeOf bytes)))
        )
        tier
        (Sized (Tokens 1))
        []
  where
    bytes = encodeUtf8 "xxxx"

doubles :: Spec
doubles = describe "state resume over the doubles" . before newWorld $ do
    it
        "prints the packet: goal, instructions in force, handover, moved worktree, plan to read first, a need open and one done, questions, decisions, open workers, stopgaps, notes, other files, URL, a child run, a session, spans"
        $ \world -> do
            _ <- packedRun world
            ran <- state world ["resume"]
            pure (golden "resume/packet.txt" (decodeUtf8Lenient ran.stdout))

    it
        "names the command that logs a fresh run's goal, and leaves out every empty section"
        $ \world -> do
            _ <- startedRun world
            ran <- state world ["resume"]
            pure (golden "resume/fresh.txt" (decodeUtf8Lenient ran.stdout))

    it
        "prints the handover's summary in full, then each step, override and open question since it, its next steps marked stale"
        $ \world -> do
            _ <-
                drive
                    world
                    [ Record ["fuel.set", "balanced"]
                    , Record ["instructed", "goal", "fix the build"]
                    ]
            _ <-
                succeeded
                    =<< state
                        world
                        [ "handover"
                        , "--reason"
                        , "context"
                        , "--summary"
                        , "researched\nthe cache is cold"
                        , "--next"
                        , "plan the fix"
                        , "--reviewed"
                        ]
            for_
                [ ["record", "gather.research"]
                , ["ask", "--kind", "Design", "which", "store?"]
                , ["override", "plan", "the", "research", "is", "done"]
                ]
                (succeeded <=< state world)
            picked <- askedQId world ["--kind", "Pick", "which", "lib?"]
            _ <-
                succeeded
                    =<< state
                        world
                        ["rule", picked, "--answer", "zod", "--why", "already used", "--cost", "none"]
            ran <- state world ["resume"]
            pure (golden "resume/since.txt" (decodeUtf8Lenient ran.stdout))

    it
        "prints core in full, each useful item as a line with its cost and load command, the archive as a count, BIG items and the core over its budget"
        $ \world -> do
            _ <- tieredRun world
            ran <- state world ["resume"]
            pure (golden "resume/tiered.txt" (decodeUtf8Lenient ran.stdout))

    it
        "runs the demote line as printed, and the next packet lists the item under useful"
        $ \world -> do
            _ <- tieredRun world
            out <- succeeded =<< state world ["resume"]
            let demotes =
                    [ Text.words (snd (Text.breakOn "state retier" row))
                    | row <- drop 1 (dropWhile (not . Text.isPrefixOf "core is over") out)
                    , "state retier" `Text.isInfixOf` row
                    ]
            case demotes of
                ["state" : argv] -> do
                    _ <- succeeded =<< state world argv
                    after <- succeeded =<< state world ["resume"]
                    ( filter (Text.isInfixOf "dump.bin") (tierOf "useful" after)
                        , filter (Text.isPrefixOf "core is over") after
                        )
                        `shouldSatisfy` (\(useful, over) -> length useful == 1 && null over)
                other -> fail ("one demote line, not " <> show other)

    it
        "refuses an unreviewed context handover, showing the index its successor loads: a changed file's new bytes, the span before it archived, and its own command with --reviewed"
        $ \world -> do
            _ <- tieredUntilHandover world
            putFile world "/work/plan.md" "the plan\nstep two, revised\n"
            ran <-
                state
                    world
                    (unreviewedHandover "it's half\ndone")
            pure (golden "handover/review.txt" (Text.unlines ran.err))

    it
        "says on an unreviewed context handover's first line that the run is not handed over until --reviewed"
        $ \world -> do
            _ <- tieredUntilHandover world

            ran <- state world (unreviewedHandover "half done")

            take 1 ran.err
                `shouldSatisfy` \case
                    [line] -> all (`Text.isInfixOf` line) ["not handed over yet", "--reviewed"]
                    _ -> False

    it
        "lists each digest under its source: a fresh one, a re-snapshotted one still fresh, a stale one whose source moved on, and an archived one counted"
        $ \world -> do
            _ <- digestRun world
            ran <- state world ["resume"]
            pure (golden "resume/digest.txt" (decodeUtf8Lenient ran.stdout))

    it
        "runs the digest register line as printed, and the next packet lists the digest under its source"
        $ \world -> do
            _ <- startedIn world ["--goal", "digest the logs"]
            putFile world "/work/ci-logs.txt" (Text.replicate 48000 "l")
            putFile world "/work/ci-digest.md" "the cause is the cache\n"
            source <-
                registered
                    world
                    ["artifact", "ci-logs.txt", "--kind", "research", "--tier", "useful"]
            out <- succeeded =<< state world ["resume"]
            let fill =
                    Text.replace "<path>" "ci-digest.md"
                        . Text.replace "<seq>" (Text.pack (show source))
            case [ Text.words (fill (Text.takeWhile (/= '`') command))
                 | row <- out
                 , let command = Text.drop 1 (snd (Text.breakOn "`" row))
                 , "state artifact" `Text.isPrefixOf` command
                 ] of
                ["state" : argv] -> do
                    n <- registered world argv
                    after <- succeeded =<< state world ["resume"]
                    map Text.words (drop 1 (tierOf "useful" after))
                        `shouldBe` [
                                       [ "ci-logs.txt"
                                       , "BIG"
                                       , "~12k"
                                       , "state"
                                       , "artifact"
                                       , "show"
                                       , "00010203:" <> Text.pack (show source)
                                       ]
                                   , ["digest", "~6", "state", "artifact", "show", "00010203:" <> Text.pack (show n)]
                                   , []
                                   ]
                other -> fail ("one register line, not " <> show other)

    it "marks BIG on a core item printed in full and on a digest's line" $ \world -> do
        _ <- startedIn world ["--goal", "digest the logs"]
        putFile world "/work/big.md" (Text.replicate 48000 "b")
        putFile world "/work/ci-logs.txt" "the logs\n"
        putFile world "/work/ci-digest.md" (Text.replicate 48000 "d")
        _ <-
            succeeded
                =<< state
                    world
                    ["note", "--tier", "core", "--topic", "big", Text.replicate 48000 "n"]
        _ <-
            registered world ["artifact", "big.md", "--kind", "research", "--tier", "core"]
        logs <-
            registered
                world
                ["artifact", "ci-logs.txt", "--kind", "research", "--tier", "useful"]
        _ <-
            registered
                world
                [ "artifact"
                , "ci-digest.md"
                , "--kind"
                , "research"
                , "--label"
                , "digest"
                , "--from"
                , Text.pack (show logs)
                , "--tier"
                , "useful"
                ]
        out <- succeeded =<< state world ["resume"]
        let marked section' =
                [ last (takeWhile (/= "BIG") ws)
                | ws <- map Text.words (tierOf section' out)
                , "BIG" `elem` ws
                ]
        (marked "core", marked "useful")
            `shouldBe` (["\"big\"", "/work/big.md"], ["digest"])

    it
        "lists each note in its tier's section alone: a core one's text in core, a useful one's load line, an archived one's text nowhere"
        $ \_ -> hedgehog $ do
            tiers <-
                forAll
                    ( Gen.list
                        (Range.linear 1 8)
                        ((,) <$> Gen.enumBounded <*> Gen.maybe Gen.enumBounded)
                    )
            (out, noted) <- evalIO $ do
                world <- newWorld
                _ <- startedIn world ["--goal", "ship the fix"]
                noted <- for (zip [1 :: Int ..] tiers) $ \(i, (tier, retier)) -> do
                    n <- (+ 1) . length <$> logRows world
                    let body = "body-" <> Text.pack (show i)
                    _ <-
                        succeeded
                            =<< state world ["note", "--tier", tierText tier, "--topic", "t", body]
                    for_ retier $ \later ->
                        succeeded
                            =<< state world ["retier", Text.pack (show n), "--tier", tierText later]
                    pure (n, body, fromMaybe tier retier)
                (,noted) <$> (succeeded =<< state world ["resume"])
            let loads n = Text.isInfixOf ("and id = " <> Text.pack (show n) <> "\"")
                inside section' p = length (filter p (tierOf section' out))
            for_ noted $ \(n, body, tier) ->
                ( inside "core" (Text.isInfixOf body)
                , inside "useful" (loads n)
                , length (filter (Text.isInfixOf body) out)
                )
                    === case tier of
                        Core -> (1, 0, 1)
                        Useful -> (0, 1, 0)
                        Archive -> (0, 0, 0)
            map (fst . Text.breakOn " items") (take 1 (tierOf "archive" out))
                === ["archive [0.0]: " <> Text.pack (show (length [() | (_, _, Archive) <- noted]))]

    it "prints the brief a spawned lead was spawned with as its run's goal" $ \world -> do
        tenX <- tenXAtFanOutBy world [] [plainTask "t1" []]
        _ <- succeeded =<< hook world "spawn" (spawnedAs "engineer" "e1")
        _ <- succeeded =<< hook world "bind" (spawnResultOf "engineer" "e1")
        atWorktree world childWorktree
        started <-
            succeeded
                =<< state world ["init", "--notes", "/child", "--parent", tenX, "--task", "t1"]
        _ <-
            succeeded =<< hook world "bind" (initRan "engineer" "e1" (Text.unlines started))
        ran <- state world ["resume"]
        pure (golden "resume/child.txt" (decodeUtf8Lenient ran.stdout))

    describe "since the handover" $ do
        it "prints nothing for a run with no handover, or none since it" $ \world -> do
            _ <- startedIn world ["--goal", "fix the build"]
            _ <- succeeded =<< state world ["ask", "--kind", "Design", "which", "store?"]
            before' <- succeeded =<< state world ["resume"]
            _ <- succeeded =<< state world handover
            after <- succeeded =<< state world ["resume"]
            (sinceLines before', sinceLines after) `shouldBe` ([], [])

        it
            "prints the newest 15 open questions asked since, after a count of the earlier ones"
            $ \world -> do
                run <- startedIn world ["--goal", "fix the build"]
                _ <- succeeded =<< state world handover
                for_ [1 :: Int .. 17] $ \i ->
                    succeeded
                        =<< state world ["ask", "--kind", "Design", "question", Text.pack (show i)]
                out <- succeeded =<< state world ["resume"]
                let since = sinceLines out
                (take 3 since, length since, drop 16 since)
                    `shouldBe` (
                                   [ "since the handover (17, its next steps may be stale):"
                                   , "  ... 2 earlier: state dump " <> run
                                   , "  " <> run <> ":8 asked Design: question 3"
                                   ]
                               , 17
                               , ["  " <> run <> ":36 asked Design: question 17"]
                               )

    it "keeps a file's labels on the snapshot a handover takes of it" $ \world -> do
        run <- startedIn world ["--goal", "fix the build"]
        putFile world "/notes/notes.md" "v1\n"
        _ <-
            succeeded
                =<< state
                    world
                    [ "artifact"
                    , "/notes/notes.md"
                    , "--kind"
                    , "notes"
                    , "--tier"
                    , "useful"
                    , "--label"
                    , "design"
                    ]
        putFile world "/notes/notes.md" "v2\n"
        _ <- succeeded =<< state world handover
        out <- succeeded =<< state world ["resume"]
        filter (Text.isPrefixOf "labels: ") out
            `shouldBe` ["labels: design 2 (last " <> run <> ":4)"]

    it "names the init that binds a fresh session to an active run" $ \world -> do
        _ <- startedRun world
        run <- runOf world
        out <- succeeded =<< state world ["resume"]
        filter (Text.isPrefixOf "take over: ") out
            `shouldBe` [ "take over: state init --resume "
                            <> run
                            <> "   (takes run "
                            <> run
                            <> " over, binds this session)"
                       ]

    it "names the reopen, not the take-over, for a stopped run" $ \world -> do
        _ <- startedRun world
        run <- runOf world
        _ <- succeeded =<< state world ["stop", "failed", "no", "access"]
        out <- succeeded =<< state world ["resume"]
        filter (\line -> any (`Text.isPrefixOf` line) ["take over: ", "reopen: "]) out
            `shouldBe` [ "reopen: state init --resume "
                            <> run
                            <> " --reopen \"<why>\"   (takes stopped run "
                            <> run
                            <> " over where it stopped, binds this session)"
                       ]

    it "lists an older goal in force by its seq, but not the goal line's" $ \world -> do
        _ <- startedIn world ["--goal", "first"]
        _ <- succeeded =<< state world ["record", "instructed", "goal", "second"]
        out <- succeeded =<< state world ["resume"]
        take 3 (dropWhile (not . Text.isPrefixOf "goal: ") out)
            `shouldBe` ["goal: second", "instructions (1, newest first):", "  2 goal \"first\""]

    it "prints a task an agent took as running, and a parked one taken again too" $ \world -> do
        _ <- tenXAtFanOutBy world [] [plainTask "t1" [], plainTask "t2" []]
        for_
            [ ["record", "spawning", "t1"]
            , ["record", "task", "t2", "parked", "out", "of", "scope"]
            , ["record", "spawning", "t2"]
            ]
            (succeeded <=< state world)
        out <- succeeded =<< state world ["resume"]
        map (take 2 . Text.words) (filter (Text.isPrefixOf "  t") out)
            `shouldBe` [["t1", "running"], ["t2", "running"]]

    it
        "lists the blockers open or with a fix proposed, oldest first, then counts the other open gaps, not the closed ones"
        $ \world -> do
            _ <- startedRun world
            run <- runOf world
            first <- (+ 1) . length <$> logRows world
            let gapAt n = run <> ":" <> Text.pack (show (first + n))
                pr = "https://github.com/o/r/pull/8"
            for_
                [ ["papercut", "p", "open"]
                , ["blocker", "b", "fixed"]
                , ["blocker", "b", "proposed"]
                , ["papercut", "p", "wontfix"]
                , ["blocker", "b", "open"]
                , ["slowdown", "s", "open"]
                ]
                $ \words' ->
                    void . succeeded
                        =<< state world (["record", "gap", "--kind", "kernel", "--severity"] <> words')
            for_
                [ ["gap", "fixed", gapAt 1, "--pr", pr]
                , ["gap", "proposed", gapAt 2, "--pr", pr]
                , ["gap", "wontfix", gapAt 3, "out", "of", "scope"]
                ]
                (void . succeeded <=< state world)
            out <- succeeded =<< state world ["resume"]
            takeWhile (/= "") (dropWhile (not . ("open gaps" `Text.isPrefixOf`)) out)
                `shouldBe` [ "open gaps (4, 2 blocker):"
                           , "  " <> gapAt 2 <> " kernel blocker \"b proposed\""
                           , "  " <> gapAt 4 <> " kernel blocker \"b open\""
                           , "  ... 2 more, none a blocker: state show"
                           ]

    it "lists what the user must do by hand in a run the user did not start" $ \world -> do
        tenX <- tenXAtFanOutBy world [] [plainTask "t1" []]
        _ <- childRun world tenX "/child" "t1"
        _ <- succeeded =<< state world ["record", "user_needed", "grant repo access"]
        out <- succeeded =<< state world ["resume"]
        take 2 (dropWhile (/= "owed to the user:") out)
            `shouldSatisfy` \case
                ["owed to the user:", need] -> "\"grant repo access\"" `Text.isSuffixOf` need
                _ -> False

    it "prints the run's PR and the live state commands once it has a PR" $ \world -> do
        _ <- drive world (Record ["fuel.set", "balanced"] : toImplement)
        out <- succeeded =<< state world ["resume"]
        out `shouldContain` ["  pr: " <> prUrl, "  notes dir: /notes"]
        out
            `shouldContain` [ "live state (not in the log): gh pr checks "
                                <> prUrl
                                <> "; gh pr view "
                                <> prUrl
                                <> " --json mergeable"
                            ]

    it "refuses a run with a line it cannot read, naming the line's seq and type" $ \world -> do
        run <- startedRun world
        editLog world appendUnread
        ran <- state world ["resume"]
        (ran.code, ran.out, ran.err)
            `shouldBe` ( 2
                       , []
                       ,
                           [ "state resume: run "
                                <> run
                                <> " has an event this state cannot read - seq 2, type "
                                <> unknownType
                                <> " (schema_version 1)"
                           , "fix: upgrade state"
                           ]
                       )

    describe "the run it reads" $ do
        it "reads the run named, wherever it runs" $ \world -> do
            parent <- tenXAtFanOutBy world [] [plainTask "t1" []]
            _ <- childRun world parent "/child" "t1"
            out <- succeeded =<< state world ["resume", parent]
            runOfHeader out `shouldBe` ["resume run " <> parent <> " (10x)"]

        it "reads the run the session is bound to, before the worktree's" $ \world -> do
            parent <- tenXAtFanOutBy world [] [plainTask "t1" []]
            child <- childRun world parent "/child" "t1"
            putFile
                world
                "/home/.local/state/state/bindings/s9/main"
                ("run " <> parent <> "\n")
            worktree <- succeeded =<< state world ["resume"]
            inSession world "s9"
            bound <- succeeded =<< state world ["resume"]
            (runOfHeader worktree, runOfHeader bound)
                `shouldBe` ( ["resume run " <> child <> " (engineer)"]
                           , ["resume run " <> parent <> " (10x)"]
                           )

        it "reads the run placed in the worktree last, not the one started last" $ \world -> do
            addWorktree world "/other"
            atWorktree world "/other"
            moved <- startedIn world ["--notes", "/moved"]
            atWorktree world "/work"
            _ <- startedRun world
            _ <- succeeded =<< state world ["stop", "failed", "no", "access"]
            removeWorktree world "/other"
            _ <- succeeded =<< state world ["init", "--resume", moved]
            _ <- succeeded =<< state world ["stop", "failed", "no", "access"]

            out <- succeeded =<< state world ["resume"]

            runOfHeader out `shouldBe` ["resume run " <> moved <> " (engineer)"]

        it "refuses with no run named, bound or in the worktree" $ \world -> do
            ran <- state world ["resume"]
            (ran.code, ran.err)
                `shouldBe` ( 2
                           ,
                               [ "state resume: no run in this worktree - no state init ran here"
                               , "fix: state init --notes \"/tmp/engineer-<owner>-<repo>-<slug>/\""
                               ]
                           )

    describe "--until" $ do
        it "refuses 0: a seq counts from 1" $ \world -> do
            _ <- startedRun world
            ran <- state world ["resume", "--until", "0"]
            (ran.code, take 1 ran.err)
                `shouldBe` ( 2
                           , ["state resume: --until 0 - a seq is a line's number in the log, from 1"]
                           )

        it "prints the whole packet for a seq past the last line" $ \world -> do
            _ <- packedRun world
            whole <- state world ["resume"]
            past <- state world ["resume", "--until", "1000"]
            (past.code, past.out) `shouldBe` (0, whole.out)

        it "keeps the line a void after the cut names" $ \world -> do
            run <- startedRun world
            _ <-
                succeeded
                    =<< state world ["note", "--tier", "useful", "--topic", "traps", "cold", "cache"]
            _ <- succeeded =<< state world ["void", "2", "wrong", "note"]
            voided <- succeeded =<< state world ["resume"]
            cut <- succeeded =<< state world ["resume", "--until", "2"]
            (noteLines voided, noteLines cut)
                `shouldBe` ( []
                           ,
                               [ "  note \"traps\"  ~3  state sql \"select text from notes where run_id = '"
                                    <> run
                                    <> "' and id = 2\""
                               ]
                           )

        it
            "equals resume over a store of the log's first k lines, a line it cannot read after k refusing nothing"
            $ \_ -> hedgehog $ do
                ops <- forAll genOps
                (world, rows) <- evalIO (loggedRun ops)
                k <- forAll (Gen.int (Range.linear 1 (length rows)))
                evalIO (editLog world appendUnread)
                cut <- evalIO (state world ["resume", "--until", Text.pack (show k)])
                alone <- evalIO (withRows world (take k rows))
                annotateShow cut.err
                (cut.code, cut.stdout) === (0, alone.stdout)

        it "refuses a cut that keeps a line it cannot read, naming its seq and type" $
            \_ -> hedgehog $ do
                ops <- forAll genOps
                (world, rows) <- evalIO (loggedRun ops)
                let unread = length rows + 1
                k <- forAll (Gen.int (Range.linear unread (unread + 5)))
                evalIO (editLog world appendUnread)
                cut <- evalIO (state world ["resume", "--until", Text.pack (show k)])
                (cut.code, drop 1 (Text.splitOn " - " (Text.concat (take 1 cut.err))))
                    === ( 2
                        ,
                            [ "seq "
                                <> Text.pack (show unread)
                                <> ", type "
                                <> unknownType
                                <> " (schema_version 1)"
                            ]
                        )

    it
        "prints the same bytes for the same log, read back through the store's codec in another world"
        $ \_ -> hedgehog $ do
            ops <- forAll genOps
            (world, rows) <- evalIO (loggedRun ops)
            run <- evalIO (runOf world)
            first <- evalIO (state world ["resume", run])
            again <- evalIO $ do
                other <- elsewhere world
                editLog other (const [eventRow e | Known e <- map (decodeRow shipped) rows])
                state other ["resume", run]
            (first.code, again.stdout) === (0, first.stdout)

    it
        "shows, refusing an unreviewed context handover, the index state resume prints once it is taken"
        $ \_ -> hedgehog $ do
            ops <- forAll genOps
            changed <- forAll Gen.bool
            (world, _) <- evalIO (loggedRun ops)
            -- A plan registered before is registered again by the handover.
            evalIO (when changed (putFile world "/work/plan.md" "changed"))
            refused <- evalIO (state world (unreviewedHandover "s"))
            _ <- evalIO (succeeded =<< state world handover)
            resumed <- evalIO (succeeded =<< state world ["resume"])
            (refused.code, indexOf refused.err) === (2, indexOf resumed)
  where
    indexOf =
        dropWhileEnd Text.null
            . takeWhile
                (\line -> not (any (`Text.isPrefixOf` line) ["fix: ", "How to load:"]))
            . dropWhile (not . Text.isPrefixOf "core [")
    runOfHeader = map (Text.takeWhile (/= ',')) . take 1 . drop 1
    noteLines = filter ("note \"traps\"" `Text.isInfixOf`)
    handover = reviewedHandover "s"
    sinceLines =
        takeWhile
            (\line -> "  " `Text.isPrefixOf` line || "since" `Text.isPrefixOf` line)
            . dropWhile (not . Text.isPrefixOf "since the handover")

{- | One write a generated log is made of: 'Later' notes after the clock
moved on, 'Voided' notes and voids the note at once.
-}
data Op = Note Text | Link | Ask | HandOver | Gap | Later | Voided | File
    deriving stock (Show)

genOps :: Gen [Op]
genOps =
    Gen.list
        (Range.linear 0 12)
        ( Gen.choice
            [ Note <$> Gen.element ["traps", "live"]
            , pure Link
            , pure Ask
            , pure HandOver
            , pure Gap
            , pure Later
            , pure Voided
            , pure File
            ]
        )

-- | A fresh world whose run logged these writes in one session, and its rows.
loggedRun :: [Op] -> IO (IORef World, [EventRow])
loggedRun ops = do
    world <- newWorld
    inSession world "s1"
    -- A handover needs the run's goal.
    _ <- startedIn world ["--goal", "ship the fix"]
    -- Each question is asked once: its text is its place among the writes.
    for_ (zip [1 :: Int ..] ops) $ \(i, op) ->
        void . succeeded =<< case op of
            Note topic -> state world ["note", "--tier", "useful", "--topic", topic, "a", "note"]
            Link ->
                state
                    world
                    [ "artifact"
                    , "https://github.com/o/r/issues/7"
                    , "--kind"
                    , "ticket"
                    , "--tier"
                    , "useful"
                    ]
            Ask -> state world ["ask", "--kind", "Design", "question", Text.pack (show i)]
            HandOver ->
                state
                    world
                    (reviewedHandover "s")
            Gap -> state world ["record", "gap", "a", "gap"]
            Later -> do
                modifyIORef' world (\w -> w {clock = addUTCTime 61 w.clock})
                state world ["note", "--tier", "useful", "--topic", "live", "later"]
            Voided -> do
                seq' <- (+ 1) . length <$> logRows world
                _ <-
                    succeeded
                        =<< state world ["note", "--tier", "useful", "--topic", "traps", "wrong"]
                state world ["void", Text.pack (show seq'), "noted", "in", "error"]
            File -> do
                putFile world "/work/plan.md" (Text.pack (show i))
                state world ["artifact", "plan.md", "--kind", "plan", "--tier", "core"]
    (world,) <$> logRows world

{- | A fresh world whose store holds this world's runs: another clock,
worktree, session and files, so a packet that reads any of them differs.
-}
elsewhere :: IORef World -> IO (IORef World)
elsewhere world = do
    other <- newWorld
    stored <- (.runs) <$> readIORef world
    modifyIORef'
        other
        (\w -> w {runs = stored, clock = UTCTime (fromGregorian 2030 1 2) 7})
    atWorktree other "/elsewhere"
    inSession other "s2"
    putFile other "/work/plan.md" "another plan\n"
    pure other

-- | @state resume@ in a copy of the world whose run's store holds these rows alone.
withRows :: IORef World -> [EventRow] -> IO Ran
withRows world rows = do
    copy <- newIORef =<< readIORef world
    editLog copy (const rows)
    state copy ["resume"]

{- | A 10x run with each fact of the packet: a goal, a session, a child that
handed back, two snapshots of one path, a URL, notes under two topics, an
open question, a ruling, a question forwarded to the user, a move and a
handover. The run's id.
-}
packedRun :: IORef World -> IO Text
packedRun world = do
    inSession world "s1"
    modifyIORef' world (\w -> w {origin = Just "git@github.com:o/r.git"})
    tenX <-
        tenXAtFanOutBy
            world
            ["--goal", "Ship the resume packet"]
            [plainTask "t1" [], plainTask "t2" ["t1"]]
    _ <- hook world "resume" sessionStart
    child <- childRun world tenX "/child" "t1"
    atWorktree world "/work"
    later
    _ <-
        succeeded
            =<< stateIn
                world
                (encodeUtf8 ("READY https://github.com/o/r/pull/3\nRun: " <> child <> "\n"))
                ["handback", "engineer"]
    for_
        [ ["epic", "open", "limits", "--repo", "o/r", "--branch", "epic/limits"]
        , ["task", "change", "t2", "--base", "on_epic:limits"]
        , ["record", "task", "head", "t1", Text.replicate 4 "0123456789"]
        , ["epic", "ready", "limits", "--pr", "https://github.com/o/r/pull/40"]
        ]
        (succeeded <=< state world)
    putFile world "/work/plan.md" "v1\n"
    _ <-
        succeeded
            =<< state world ["artifact", "plan.md", "--kind", "plan", "--tier", "core"]
    putFile world "/work/plan.md" "v2\n"
    _ <-
        succeeded
            =<< state world ["artifact", "plan.md", "--kind", "plan", "--tier", "core"]
    _ <-
        succeeded
            =<< state
                world
                [ "artifact"
                , "https://github.com/o/r/issues/7"
                , "--kind"
                , "ticket"
                , "--tier"
                , "useful"
                ]
    _ <-
        succeeded
            =<< state
                world
                ["note", "--tier", "useful", "--topic", "traps", "the", "cache", "is", "cold"]
    later
    _ <-
        succeeded
            =<< state world ["note", "--tier", "useful", "--topic", "live", "CI", "is", "slow"]
    _ <- succeeded =<< state world ["ask", "--kind", "Design", "which", "store?"]
    picked <- askedQId world ["--kind", "Pick", "which", "lib?"]
    _ <-
        succeeded
            =<< state
                world
                ["rule", picked, "--answer", "zod", "--why", "already used", "--cost", "none"]
    forwarded <- askedQId world ["--kind", "Scope", "ship", "t2", "too?"]
    _ <- succeeded =<< state world ["forward", forwarded]
    first <- (+ 1) . length <$> logRows world
    let line n = Text.pack (show (first + n))
    for_
        [ ["record", "instructed", "goal", "ship the packet"]
        , ["record", "instructed", "goal", "ship the packet today", "--replaces", line 0]
        , ["record", "instructed", "rule", "never push \"main\"\nask first"]
        ,
            [ "record"
            , "user_needed"
            , "rotate the deploy key"
            , "--blocks"
            , "t2"
            , "--url"
            , "https://github.com/o/r/settings/keys"
            ]
        , ["record", "user_needed", "approve the budget"]
        , ["record", "user_needed", tenX <> ":" <> line 4, "--done"]
        , ["record", "stopgap", "deploy.region", "\"eu\"", "--reason", "no typed row"]
        ,
            [ "record"
            , "stopgap"
            , "cache.ttl"
            , "30"
            , "--task"
            , "t2"
            , "--reason"
            , "no typed row"
            ]
        ]
        (succeeded <=< state world)
    addWorktree world "/work2"
    _ <- succeeded =<< state world ["move", "/work2"]
    atWorktree world "/work2"
    removeFile world "/work/plan.md"
    later
    _ <-
        succeeded
            =<< state
                world
                [ "handover"
                , "--reason"
                , "context"
                , "--summary"
                , "half"
                , "--next"
                , "merge t1"
                , "--next"
                , "spawn t2"
                , "--reviewed"
                ]
    editLog world (appendSpan "Explore" . appendSpan "engineer")
    pure tenX
  where
    later = modifyIORef' world (\w -> w {clock = addUTCTime 90 w.clock})

{- | An engineer run with an item of each tier: core notes and a plan, a
core download too large to store, BIG and over core's budget; a useful note
and a BIG research file; an archived note and URL; a span that ended before
the handover and one after it.
-}
tieredRun :: IORef World -> IO Text
tieredRun world = do
    run <- tieredUntilHandover world
    _ <-
        succeeded
            =<< state world (reviewedHandover "half")
    researched world
    pure run

-- | 'tieredRun' up to its handover; the run's id.
tieredUntilHandover :: IORef World -> IO Text
tieredUntilHandover world = do
    run <- startedIn world ["--goal", "ship the packet"]
    putFile world "/work/plan.md" "the plan\nstep two\n"
    putFile world "/work/dump.bin" (Text.replicate 1048577 "x")
    putFile world "/work/research-ci.md" (Text.replicate 48000 "r")
    for_
        [ ["note", "--tier", "core", "--topic", "design", "pick zod"]
        , ["note", "--tier", "useful", "--topic", "traps", "the cache is cold"]
        , ["note", "--tier", "archive", "--topic", "old", "an old guess"]
        , ["artifact", "plan.md", "--kind", "plan", "--tier", "core"]
        , ["artifact", "dump.bin", "--kind", "download", "--tier", "core"]
        , ["artifact", "research-ci.md", "--kind", "research", "--tier", "useful"]
        ,
            [ "artifact"
            , "https://github.com/o/r/issues/7"
            , "--kind"
            , "issue"
            , "--tier"
            , "archive"
            ]
        ]
        (succeeded <=< state world)
    researched world
    pure run

-- | A researcher's span, started and ended with its hand-back.
researched :: IORef World -> IO ()
researched world = do
    n <- (+ 1) . length <$> logRows world
    editLog
        world
        ( appendEvent
            ( SpanEnded
                (SpanId (fromIntegral n))
                (WithHandback ReadyWord "found the cause")
                unreported
            )
            . appendSpan "researcher"
        )

{- | A run with digests of a core plan, a useful log and an archived one:
one fresh, one re-snapshotted at the handover and still fresh, one stale, as
the log was snapshotted again at the handover, and one the archive counts.
-}
digestRun :: IORef World -> IO Text
digestRun world = do
    run <- startedIn world ["--goal", "digest the logs"]
    putFile world "/work/plan.md" "the plan\n"
    putFile world "/work/ci-logs.txt" (Text.replicate 48000 "l")
    putFile world "/work/old.log" "an old log\n"
    for_ ["plan-summary.md", "plan-digest.md", "ci-digest.md", "old-digest.md"] $ \path ->
        putFile world ("/work/" <> path) ("a digest of " <> Text.pack path <> "\n")
    plan <-
        registered world ["artifact", "plan.md", "--kind", "plan", "--tier", "core"]
    logs <-
        registered
            world
            ["artifact", "ci-logs.txt", "--kind", "research", "--tier", "useful"]
    old <-
        registered
            world
            ["artifact", "old.log", "--kind", "research", "--tier", "archive"]
    for_
        [ ("plan-summary.md", plan, "useful")
        , ("plan-digest.md", plan, "archive")
        , ("ci-digest.md", logs, "useful")
        , ("old-digest.md", old, "useful")
        ]
        $ \(path, from, tier) ->
            registered
                world
                [ "artifact"
                , path
                , "--kind"
                , "research"
                , "--label"
                , "digest"
                , "--from"
                , Text.pack (show from)
                , "--tier"
                , tier
                ]
    putFile world "/work/ci-logs.txt" (Text.replicate 48000 "m")
    putFile world "/work/plan-digest.md" "a newer digest of plan.md\n"
    _ <-
        succeeded
            =<< state world (reviewedHandover "half")
    pure run

-- | A context handover with this summary, its next step "go on", its index not yet reviewed.
unreviewedHandover :: Text -> [Text]
unreviewedHandover summary =
    ["handover", "--reason", "context", "--summary", summary, "--next", "go on"]

-- | 'unreviewedHandover', its index reviewed.
reviewedHandover :: Text -> [Text]
reviewedHandover summary = unreviewedHandover summary <> ["--reviewed"]

-- | The seq the command logs at, once it succeeded.
registered :: IORef World -> [Text] -> IO Int
registered world argv = do
    n <- (+ 1) . length <$> logRows world
    _ <- succeeded =<< state world argv
    pure n

-- | A tier's section of a packet: its title line, up to the next title.
tierOf :: Text -> [Text] -> [Text]
tierOf name out = case dropWhile (not . Text.isPrefixOf (name <> " [")) out of
    title : rest -> title : takeWhile (\line -> not (any (`Text.isPrefixOf` line) titles)) rest
    [] -> []
  where
    titles = ["core [", "useful [", "archive [", "How to load:"]

-- | Every later call runs in the session @STATE_SESSION@ names.
inSession :: IORef World -> String -> IO ()
inSession world session =
    modifyIORef' world (\w -> w {env = Map.insert "STATE_SESSION" session w.env})
