{- | The e2e scenarios of #360 on the built @state@ binary (@$STATE_BIN@): each
runs in a temp worktree on branch @feat@, whose base @main@ is pushed to a bare
origin, with a scripted @gh@ first on PATH. Scenario 6 drives @state-hook@,
slice C's.
-}
module State.E2ESpec (spec) where

import Concurrently (bothAtOnce)
import Control.Monad (replicateM_, void, (<=<))
import Data.Aeson (Value (..), encode, object, (.=))
import Data.Aeson qualified as Aeson
import Data.Aeson.Key qualified as Key
import Data.Aeson.KeyMap qualified as KeyMap
import Data.Aeson.Types (Pair)
import Data.ByteString.Lazy.Char8 qualified as LBS8
import Data.Foldable (for_)
import Data.IORef (atomicModifyIORef', newIORef, readIORef)
import Data.List (isSuffixOf, sort)
import Data.Map.Strict qualified as Map
import Data.Maybe (fromMaybe, isJust, mapMaybe)
import Data.Payload.Upcast (shipped)
import Data.Set qualified as Set
import Data.Text (Text)
import Data.Text qualified as Text
import Data.Text.Encoding (decodeUtf8)
import Data.Text.IO qualified as Text
import Data.Traversable (for)
import Database.SQLite.Simple qualified as SQLite
import Effects.Log (projected)
import Effects.Store.Connection (Durability (Unsynced), withStore)
import Effects.Store.Events qualified as Store
import Effects.Store.Projected (projectionRows, projectionTables)
import GHC.IO.Encoding (setFileSystemEncoding, setLocaleEncoding)
import State.Category.Flow (AgentRole, qualify)
import State.Category.Fuel (Fuel (Low))
import State.Category.Graph (Node (At), OpenGraph (..), Place (..), placeName)
import State.Category.Step (stateNameText)
import State.Cli.Shell.World (
    childHandback,
    keeping,
    nextIn,
    oneSliceTranscript,
    ownWorktreeNamed,
    plantedReviewers,
    ready,
    reviewed,
    reviewerRole,
    simplified,
 )
import State.Cli.View qualified as View
import State.Golden (golden)
import State.Review.Handback (ReviewBlock (..), exampleBlock, parseBlock)
import State.Role (flowText, graphOf, roleText, runnerRole)
import State.Run.Event (Base (OnEpic), FlowName (..), Task (..))
import State.Run.Event qualified as Event
import State.Run.EventGen (epicNamed)
import State.Run.Fold qualified as Fold
import State.Run.RunGen (
    breakdownArgs,
    plainTask,
    refinedTranscript,
    resumeTail,
    roundTask,
    taskAddArgs,
 )
import State.Step.Artifact (shellPath)
import State.Step.Fan (breakdownName, fanOuts)
import System.Directory (
    canonicalizePath,
    createDirectory,
    createDirectoryIfMissing,
    doesDirectoryExist,
    doesFileExist,
    emptyPermissions,
    findExecutable,
    getPermissions,
    removeFile,
    setOwnerExecutable,
    setPermissions,
 )
import System.Environment (getEnv, getEnvironment)
import System.Exit (ExitCode (..))
import System.FilePath (takeDirectory, (</>))
import System.IO (utf8)
import System.IO.Temp (withSystemTempDirectory)
import System.Process (CreateProcess (..), proc, readCreateProcessWithExitCode)
import Test.Hspec (
    Spec,
    around,
    describe,
    expectationFailure,
    it,
    runIO,
    shouldBe,
    shouldContain,
    shouldReturn,
    shouldSatisfy,
 )

spec :: Spec
spec = describe "the state binary" $ do
    bin <- runIO (getEnv "STATE_BIN")
    hookBin <- runIO (getEnv "STATE_HOOK_BIN")
    -- This process speaks UTF-8 to the binary whatever its own locale: a
    -- runner outside the Nix build may have none, and the C one is ASCII.
    runIO (setLocaleEncoding utf8 *> setFileSystemEncoding utf8)
    around withRepo $ do
        it "runs the engineer flow at Balanced from init to its end" $ \repo -> do
            transcript <- drive bin repo balancedPath
            transcript `shouldBe` balancedTranscript
            done <- succeeded =<< state bin repo ["next"]
            take 5 done
                `shouldBe` [ "DONE " <> prUrl
                           , "  at the end: the flow is done"
                           , "  fuel: balanced"
                           , "  changed lines: 1"
                           , "  PR: " <> prUrl <> " (draft)"
                           ]

        it
            "takes questions on the plan, then an adjust that gathers again, then a confirm on to draft"
            $ \repo -> do
                let proposed =
                        throughDerisk <> [Planned, Record ["skip_refine.skip"], Record ["present.done"]]
                adjusted <-
                    drive
                        bin
                        repo
                        ( Record ["fuel.set", "low"]
                            : proposed
                                <> [ Record ["confirm.questions"]
                                   , Record ["present.done"]
                                   , Record ["confirm.adjusted"]
                                   , Record ["adjust.done", "one module, not two"]
                                   ]
                        )
                atGather <- succeeded =<< state bin repo ["next"]
                confirmed <- driveOn bin repo (proposed <> [Record ["confirm.confirmed"]])
                (adjusted, filter (Text.isInfixOf "Re-plan for") atGather, confirmed)
                    `shouldBe` (
                                   [ "fuel.set -> gather"
                                   , "gather.enough -> gather/notes"
                                   , "gather/notes.done -> derisk"
                                   , "derisk.enough -> derisk/notes"
                                   , "derisk/notes.done -> plan"
                                   , "artifact -> plan"
                                   , "plan.done -> skip_refine"
                                   , "skip_refine.skip -> present"
                                   , "present.done -> confirm"
                                   , "confirm.questions -> present"
                                   , "present.done -> confirm"
                                   , "confirm.adjusted -> adjust"
                                   , "adjust.done -> gather"
                                   ]
                               , ["  Re-plan for: one module, not two"]
                               ,
                                   [ "gather.enough -> gather/notes"
                                   , "gather/notes.done -> derisk"
                                   , "derisk.enough -> derisk/notes"
                                   , "derisk/notes.done -> plan"
                                   , "artifact -> plan"
                                   , "plan.done -> skip_refine"
                                   , "skip_refine.skip -> present"
                                   , "present.done -> confirm"
                                   , "confirm.confirmed -> draft"
                                   ]
                               )

        it "still asks Confirm after the 10th question round, its cap shown beside it" $ \repo -> do
            _ <-
                drive
                    bin
                    repo
                    ( Record ["fuel.set", "low"]
                        : throughDerisk
                            <> [Planned, Record ["skip_refine.skip"], Record ["present.done"]]
                            <> concat (replicate 10 [Record ["confirm.questions"], Record ["present.done"]])
                    )
            atCap <- succeeded =<< state bin repo ["next"]
            (take 1 atCap, filter (Text.isInfixOf "Questions: ") atCap)
                `shouldBe` ( ["ASK Confirm the presented plan: confirmed, or adjusted, or questions?"]
                           , ["  Questions: 10 of 10 used, none left"]
                           )
            -- The user asks questions first: extend, then the 11th round, with Confirm asked once.
            _ <-
                driveOn
                    bin
                    repo
                    [ AskUser "Confirm" ["the", "plan", "holds?"]
                    , Record ["extend", "the", "user", "asks", "questions", "first"]
                    ]
            extended <- succeeded =<< state bin repo ["next"]
            path <- driveOn bin repo [Record ["confirm.questions"]]
            (filter (Text.isPrefixOf "ASK") extended, path)
                `shouldBe` ([], ["confirm.questions -> present"])

        it
            "runs a user's round on an existing PR: GitHub's PR is its draft, unasked, and ready is skipped"
            $ \repo -> do
                _ <- startedIn bin repo ["--notes", repo.notes, "--pr", roundUrlString]
                transcript <- driveOn bin repo roundPath
                transcript
                    `shouldBe` take (length trivialTranscript - 2) trivialTranscript
                        <> ["ready.skipped -> gaps", "gaps.done -> out"]
                done <- succeeded =<< state bin repo ["next"]
                take 1 done `shouldBe` ["DONE " <> Text.pack roundUrlString]

        it
            "walks an architect's talk: a labelled explain, a researcher, a child engineer spawned on its prompt, a 10x's prompt given, enough waiting for the child, and an end naming the notes and its PR"
            $ \repo -> do
                architect <- startedIn bin repo ["--notes", repo.notes, "--flow", "architect"]
                explained <-
                    driveOn bin repo [Record ["fuel.set", "low"], Record ["architect.explain"]]
                _ <-
                    succeeded
                        =<< state
                            bin
                            repo
                            [ "note"
                            , "--topic"
                            , "design"
                            , "--tier"
                            , "core"
                            , "--label"
                            , "Idea"
                            , "one"
                            , "store"
                            ]
                talked <-
                    driveOn
                        bin
                        repo
                        ( [ Record ["explain.done"]
                          , Record ["architect.research"]
                          , Spawn "researcher"
                          ]
                            <> spawnsOnPrompt repo
                        )
                w1 <- worktree repo "w1"
                child <- directChild bin w1 architect "n1"
                prompted <-
                    driveOn bin repo [Record ["architect.prompt"], Record ["prompt_kind.engineer"]]
                capped <- state bin repo ["record", "prompt_how.spawn"]
                ended <-
                    driveOn
                        bin
                        repo
                        [ Record ["prompt_how.give"]
                        , Record ["brief.written", repo.notes </> "prompt-given.md"]
                        , Record ["architect.prompt"]
                        , Record ["prompt_kind.10x"]
                        , Record ["10x/brief.written", repo.notes </> "prompt-10x.md"]
                        , Record ["architect.enough"]
                        , HandsBack "researcher" researched
                        , Record ["architect/notes.done"]
                        ]
                waiting <- succeeded =<< state bin repo ["next"]
                _ <-
                    succeeded
                        =<< stateIn
                            bin
                            repo
                            ("READY https://github.com/o/r/pull/7\nRun: " <> Text.unpack child)
                            ["handback", "engineer", "--child", Text.unpack child]
                done <- succeeded =<< state bin repo ["next"]
                labelled <-
                    succeeded
                        =<< state
                            bin
                            repo
                            [ "sql"
                            , "select n.text from notes n join labels l on l.run_id = n.run_id and l.event_seq = n.id where l.label = 'Idea'"
                            ]
                ( explained <> talked <> prompted <> ended
                    , (capped.code, take 1 capped.err)
                    , take 1 waiting
                    , take 1 done
                    , drop 1 labelled
                    )
                    `shouldBe` (
                                   [ "fuel.set -> architect"
                                   , "architect.explain -> explain"
                                   , "explain.done -> architect"
                                   , "architect.research -> architect/research"
                                   , "architect/research.spawned -> architect"
                                   , "architect.prompt -> prompt_kind"
                                   , "prompt_kind.engineer -> prompt_how"
                                   , "prompt_how.spawn -> spawn/brief"
                                   , "spawn/brief.written -> spawn_delegates"
                                   , "architect.prompt -> prompt_kind"
                                   , "prompt_kind.engineer -> prompt_how"
                                   , "prompt_how.give -> brief"
                                   , "brief.written -> architect"
                                   , "architect.prompt -> prompt_kind"
                                   , "prompt_kind.10x -> 10x/brief"
                                   , "10x/brief.written -> architect"
                                   , "architect.enough -> architect/researchers"
                                   , "architect/research.handed_back -> architect/researchers"
                                   , "span_ended -> architect/notes"
                                   , "architect/notes.done -> delegates"
                                   ]
                               ,
                                   ( 2
                                   ,
                                       [ "state record: the spend at prompt_how - Spawned engineers allows 1 at this Fuel, all spent"
                                       ]
                                   )
                               , ["RUN end your turn"]
                               ,
                                   [ "DONE "
                                        <> Text.pack (repo.notes </> "notes.md")
                                        <> " https://github.com/o/r/pull/7"
                                   ]
                               , ["one store"]
                               )

        it
            "rules on its child's Design question once it spawned the child on its prompt, and still asks the user its own"
            $ \repo -> do
                architect <- startedIn bin repo ["--notes", repo.notes, "--flow", "architect"]
                _ <- driveOn bin repo (Record ["fuel.set", "low"] : spawnsOnPrompt repo)
                w1 <- worktree repo "w1"
                child <- directChild bin w1 architect "n1"
                qid <-
                    askedQid bin repo "Design" ["--from", Text.unpack child, "which", "store?"]
                triage <- succeeded =<< state bin repo ["next"]
                ruled <-
                    state
                        bin
                        repo
                        [ "rule"
                        , Text.unpack qid
                        , "--answer"
                        , "sqlite"
                        , "--why"
                        , "one file"
                        , "--cost"
                        , "none"
                        ]
                _ : own <-
                    succeeded =<< state bin repo ["ask", "--kind", "Design", "which", "queue?"]
                ( take 1 triage
                    , ruled.code
                    , map ("ASK user" `Text.isPrefixOf`) own
                    )
                    `shouldBe` (
                                   [ "RUN state rule "
                                        <> qid
                                        <> " --answer <answer> --why <why> --cost <cost> - Design "
                                        <> qid
                                        <> ": which store?"
                                   ]
                               , 0
                               , [True]
                               )

        it "refuses init --pr of no GitHub PR URL in the house format" $ \repo -> do
            refused <-
                state
                    bin
                    repo
                    ["init", "--notes", repo.notes, "--pr", "https://github.com/o/r/issues/7"]
            (refused.code, refused.err)
                `shouldBe` ( 2
                           ,
                               [ "state init: --pr https://github.com/o/r/issues/7 - the PR is a GitHub PR URL, https://github.com/<owner>/<repo>/pull/<n>"
                               , "fix: state init --notes <dir> --pr https://github.com/<owner>/<repo>/pull/<n>"
                               ]
                           )

        it "starts a review with the deadline and the spawner its harness names" $ \repo -> do
            let harnessed =
                    exporting
                        "STATE_SPAWNER"
                        "spawn_agents"
                        (exporting "REVIEW_DEADLINE" "1796904000" repo)
            _ <-
                startedIn
                    bin
                    harnessed
                    ["--notes", repo.notes, "--flow", "review", "--base", "main"]
            started <-
                succeeded
                    =<< state
                        bin
                        repo
                        [ "sql"
                        , "SELECT data ->> '$.deadline', data ->> '$.interface' FROM events WHERE type = 'started'"
                        ]
            drop 1 started
                `shouldBe` [ "2026-12-10T12:00:00.000Z\t[\"ask_user\",\"await\",\"notify\",\"hooks\",\"background\",\"spawner\"]"
                           ]

        it "starts a run with no deadline and no spawner when its harness names neither" $ \repo -> do
            _ <-
                startedIn bin repo ["--notes", repo.notes, "--flow", "review", "--base", "main"]
            started <-
                succeeded
                    =<< state
                        bin
                        repo
                        [ "sql"
                        , "SELECT data ->> '$.deadline', data ->> '$.interface' FROM events WHERE type = 'started'"
                        ]
            drop 1 started
                `shouldBe` ["\\N\t[\"ask_user\",\"await\",\"notify\",\"hooks\",\"background\"]"]

        it "refuses init under a REVIEW_DEADLINE that is no time, and starts no run" $ \repo -> do
            refused <-
                state
                    bin
                    (exporting "REVIEW_DEADLINE" "tomorrow" repo)
                    ["init", "--notes", repo.notes, "--flow", "review", "--base", "main"]
            shown <- state bin repo ["show"]
            (refused.code, refused.err, shown.code == 0)
                `shouldBe` ( 2
                           ,
                               [ "state init: REVIEW_DEADLINE tomorrow - it is no whole number of seconds since the Unix epoch"
                               , "fix: unset REVIEW_DEADLINE  # a run with no deadline; else export it as epoch seconds"
                               ]
                           , False
                           )

        it "exits a clean review on to describe, and runs on to its end" $ \repo -> do
            transcript <- drive bin repo cleanPath
            transcript `shouldBe` cleanTranscript
            done <- succeeded =<< state bin repo ["next"]
            take 1 done `shouldBe` ["DONE " <> prUrl]

        it "logs the skips a Low run's agent records for a trivial task" $ \repo -> do
            transcript <- drive bin repo trivialPath
            transcript `shouldBe` trivialTranscript
            done <- succeeded =<< state bin repo ["next"]
            take 1 done `shouldBe` ["DONE " <> prUrl]

        it "refuses an event with no arrow: exit 2, a fix line, and next warns" $ \repo -> do
            _ <- drive bin repo [Record ["fuel.set", "balanced"]]
            refused <- state bin repo ["record", "ready.done", prUrlString]
            (refused.code, refused.err)
                `shouldBe` ( 2
                           ,
                               [ "state record: ready.done - no such arrow out of gather"
                               , "fix: state record gather.enough"
                               , "fix: state record gather.interview"
                               , "fix: state record gather.research"
                               ]
                           )
            rows <- dumpOf bin repo =<< runOf bin repo
            [ snd (Text.breakOn "\"data\":" row)
              | row <- rows
              , "\"type\":\"refused\"" `Text.isInfixOf` row
              ]
                `shouldBe` [ "\"data\":{\"code\":\"no_edge\",\"message\":\"ready.done - no such arrow out of gather\",\"fix\":\"state record gather.enough\\nfix: state record gather.interview\\nfix: state record gather.research\"}}"
                           ]
            warned <- succeeded =<< state bin repo ["next"]
            take 5 warned
                `shouldBe` [ "RUN one option below"
                           , "refused: ready.done - no such arrow out of gather"
                           , "fix: state record gather.enough"
                           , "fix: state record gather.interview"
                           , "fix: state record gather.research"
                           ]
            _ <- succeeded =<< state bin repo ["record", "gather.enough"]
            moved <- succeeded =<< state bin repo ["next"]
            moved `shouldSatisfy` (not . mentions "refused:")

        it
            "refuses an unknown event, listing the gather's picks and fixing it by state next, unlogged"
            $ \repo -> do
                _ <- drive bin repo [Record ["fuel.set", "balanced"]]
                before <- logLines bin repo
                refused <- state bin repo ["record", "gather.bogus"]
                after <- logLines bin repo
                (refused.code, refused.err, after - before)
                    `shouldBe` ( 2
                               ,
                                   [ "state record: no event gather.bogus - at gather the run takes gather.enough, gather.interview, gather.research, extend"
                                   , "fix: state next"
                                   ]
                               , 0
                               )

        it
            "refuses an unknown event with no run, listing every event and fixing it by the help"
            $ \repo -> do
                refused <- state bin repo ["record", "bogus"]
                ( refused.code
                    , map
                        ( Text.isPrefixOf
                            "state record: no event bogus - the events are gap, instructed, user_needed, research.spawned, "
                        )
                        (take 1 refused.err)
                    , drop 1 refused.err
                    )
                    `shouldBe` (2, [True], ["fix: state help"])

        it "takes a question's kind in any case" $ \repo -> do
            _ <- startedRun bin repo
            asked <-
                traverse
                    (\(kind, store) -> state bin repo ["ask", "--kind", kind, "which", store])
                    [("design", "store?"), ("DESIGN", "queue?"), ("Design", "cache?")]
            map (.code) asked `shouldBe` [0, 0, 0]

        it "refuses a ruling's unquoted words, telling to quote them" $ \repo -> do
            (w1, qid) <- childQuestion bin repo
            unquoted <-
                state
                    bin
                    w1
                    [ "rule"
                    , Text.unpack qid
                    , "--answer"
                    , "use"
                    , "Y"
                    , "--why"
                    , "it"
                    , "is"
                    , "simpler"
                    , "--cost"
                    , "none"
                    ]
            (unquoted.code, unquoted.err)
                `shouldBe` ( 2
                           ,
                               [ "state rule: --answer, --why and --cost - each takes one word: quote a longer one"
                               , "fix: state rule " <> qid <> " --answer \"<a>\" --why \"<w>\" --cost \"<c>\""
                               ]
                           )

        it "takes a ruling's quoted words as one answer, why and cost" $ \repo -> do
            (w1, qid) <- childQuestion bin repo
            _ <-
                succeeded
                    =<< state
                        bin
                        w1
                        [ "rule"
                        , Text.unpack qid
                        , "--answer"
                        , "use Y"
                        , "--why"
                        , "it is simpler"
                        , "--cost"
                        , "none"
                        ]
            shown <- succeeded =<< state bin w1 ["show"]
            shown
                `shouldContain` ["  Ruling " <> qid <> " Pick: use Y - it is simpler - none"]

        it
            "asks the user a Design question before the plan is confirmed, and rules on one after"
            $ \repo -> do
                let proposed =
                        throughDerisk <> [Planned, Record ["skip_refine.skip"], Record ["present.done"]]
                    askDesign what = succeeded =<< state bin repo ["ask", "--kind", "Design", "which", what]
                _ <- drive bin repo (Record ["fuel.set", "low"] : proposed)
                _ : planning <- askDesign "store?"
                _ <- driveOn bin repo [Record ["confirm.confirmed"]]
                asked : confirmed <- askDesign "queue?"
                let qid = Text.drop (Text.length "asked ") asked
                forward <- state bin repo ["forward", Text.unpack qid]
                _ <-
                    succeeded
                        =<< state
                            bin
                            repo
                            [ "rule"
                            , Text.unpack qid
                            , "--answer"
                            , "sqlite"
                            , "--why"
                            , "one file"
                            , "--cost"
                            , "none"
                            ]
                shown <- succeeded =<< state bin repo ["show"]
                ( map ("ASK user" `Text.isPrefixOf`) planning
                    , confirmed
                    , (forward.code, forward.err)
                    , filter (Text.isInfixOf ("Ruling " <> qid)) shown
                    )
                    `shouldBe` ( [True]
                               , ["ANSWER yourself"]
                               ,
                                   ( 2
                                   ,
                                       [ "state forward: a forward of Design to the user - the plan is confirmed: this run rules on it, the user reviews the PR"
                                       , "fix: state rule "
                                            <> qid
                                            <> " --answer \"<answer>\" --why \"<why>\" --cost \"<cost>\""
                                       ]
                                   )
                               , ["  Ruling " <> qid <> " Design: sqlite - one file - none"]
                               )

        it "refuses a question id that is not open, listing the open ones" $ \repo -> do
            run <- startedRun bin repo
            qid <- askedQid bin repo "Design" ["which", "store?"]
            refused <-
                traverse
                    (\raw -> state bin repo ["forward", raw])
                    ["q1", Text.unpack run <> ":99"]
            [ ( ran.code
              , drop 1 (Text.splitOn " - " (Text.concat (take 1 ran.err)))
              , drop 1 ran.err
              )
              | ran <- refused
              ]
                `shouldBe` replicate 2 (2, ["it is not open; open: " <> qid], ["fix: state pending"])

        it
            "keeps a file's snapshot past its deletion: handover re-registers the edited one, skips the deleted one"
            $ \repo -> do
                run <- Text.unpack <$> goalRun bin repo
                writeFile (repo.work </> "notes.md") "v1\n"
                writeFile (repo.work </> "b.md") "b\n"
                _ <-
                    succeeded
                        =<< state bin repo ["artifact", "notes.md", "--kind", "notes", "--tier", "useful"]
                _ <-
                    succeeded
                        =<< state bin repo ["artifact", "b.md", "--kind", "notes", "--tier", "useful"]
                writeFile (repo.work </> "notes.md") "v2\n"
                removeFile (repo.work </> "b.md")
                handedOver <-
                    succeeded =<< state bin repo contextHandover
                removeFile (repo.work </> "notes.md")
                newer <- succeeded =<< state bin repo ["artifact", "show", run <> ":5"]
                original <- succeeded =<< state bin repo ["artifact", "show", run <> ":4"]
                ( any ("skipped " `Text.isPrefixOf`) handedOver
                    , any
                        (Text.isSuffixOf "b.md: gone or unreadable, its last snapshot kept")
                        handedOver
                    , newer
                    , original
                    )
                    `shouldBe` (True, True, ["v2"], ["b"])

        it
            "resumes from a file's snapshot past its deletion: register, delete, hand over, resume, show"
            $ \repo -> do
                run <- goalRun bin repo
                let notes = repo.work </> "notes.md"
                writeFile notes "v1\n"
                _ <-
                    succeeded
                        =<< state bin repo ["artifact", "notes.md", "--kind", "notes", "--tier", "useful"]
                removeFile notes
                _ <-
                    succeeded =<< state bin repo contextHandover
                resumed <- succeeded =<< state bin repo ["resume"]
                shown <-
                    succeeded =<< state bin repo ["artifact", "show", Text.unpack run <> ":3"]
                ( filter (Text.isInfixOf "state artifact show") resumed
                    , filter (Text.isPrefixOf "  1. ") resumed
                    , shown
                    )
                    `shouldBe` ( ["  notes.md  ~1  state artifact show " <> run <> ":3"]
                               , ["  1. go on"]
                               , ["v1"]
                               )

        it "resumes a moved run at its new worktree" $ \repo -> do
            _ <- startedRun bin repo
            target <- worktree repo "target"
            top <- Text.strip . Text.pack <$> gitOut target ["rev-parse", "--show-toplevel"]
            _ <- succeeded =<< state bin repo ["move", target.work]
            resumed <- succeeded =<< state bin target ["resume"]
            filter (Text.isPrefixOf "  worktree: ") resumed
                `shouldBe` ["  worktree: " <> top <> "   repo: none"]

        it
            "takes a run over in a new worktree once its own is deleted: binds, writes, names the new worktree, restores its notes"
            $ \repo -> do
                old <- worktree repo "old"
                run <- goalRun bin old
                let plan = repo.notes </> "plan.md"
                writeFile plan "the plan\n"
                _ <-
                    succeeded
                        =<< state bin old ["artifact", plan, "--kind", "notes", "--tier", "useful"]
                _ <-
                    succeeded =<< state bin old contextHandover
                git repo ["worktree", "remove", "--force", old.work]
                removeFile plan
                new <- worktree repo "new"
                top <- Text.strip . Text.pack <$> gitOut new ["rev-parse", "--show-toplevel"]
                _ <- succeeded =<< hook hookBin new "begin" (typed new "engineer")

                printed <- succeeded =<< state bin new ["init", "--resume", Text.unpack run]
                let command = "state init --resume " <> Text.unpack run
                _ <- succeeded =<< hook hookBin new "bind" (ranShell new Null command printed)
                routed <- succeeded =<< hook hookBin new "route" (edited new Null)
                gap <- state bin new ["record", "gap", "--source", "harness", "a gap"]
                restored <- readFile plan

                ( take 2 printed
                    , filter (Text.isPrefixOf "  worktree: ") printed
                    , routed
                    , gap.code
                    , restored
                    )
                    `shouldBe` (
                                   [ "resumed " <> run
                                   , "run " <> run
                                   ]
                               , ["  worktree: " <> top <> "   repo: none"]
                               , []
                               , 0
                               , "the plan\n"
                               )

        it
            "takes one of two live runs over when both, their worktrees gone, resume into one worktree at once"
            $ \repo -> do
                a <- worktree repo "a"
                b <- worktree repo "b"
                runA <- startedIn bin a ["--notes", repo.root </> "notes-a"]
                runB <- startedIn bin b ["--notes", repo.root </> "notes-b"]
                git repo ["worktree", "remove", "--force", a.work]
                git repo ["worktree", "remove", "--force", b.work]
                target <- worktree repo "target"
                codes <- newIORef []
                let resume run = do
                        ran <- state bin target ["init", "--resume", Text.unpack run]
                        atomicModifyIORef' codes (\seen -> (ran.code : seen, ()))
                bothAtOnce (resume runA) (resume runB)
                sort <$> readIORef codes `shouldReturn` [0, 2]

        it
            "reopens a stopped run from another worktree: refused without --reopen, then kept at its own worktree, which it names, where it stopped"
            $ \repo -> do
                old <- worktree repo "old"
                run <- goalRun bin old
                going <- succeeded =<< state bin old ["next"]
                _ <-
                    succeeded =<< state bin old ["stop", "replan", "the", "plan", "is", "wrong"]
                new <- worktree repo "new"

                refused <- state bin new ["init", "--resume", Text.unpack run]
                printed <-
                    succeeded
                        =<< state
                            bin
                            new
                            ["init", "--resume", Text.unpack run, "--reopen", "the plan holds"]
                after <- succeeded =<< state bin old ["next"]
                rows <- dumpOf bin old run

                ( refused.code
                    , drop 1 refused.err
                    , take 1 printed
                    , [ kind
                      | row <- rows
                      , kind <- ["\"reopened\"", "\"worktree_moved\""]
                      , kind `Text.isInfixOf` row
                      ]
                    , take 1 after
                    )
                    `shouldBe` ( 2
                               ,
                                   [ "fix: state init --resume "
                                        <> run
                                        <> " --reopen \"<why>\" takes it over where it stopped"
                                   ]
                               , ["resumed " <> run]
                               , ["\"reopened\""]
                               , take 1 going
                               )
                printed `shouldContain` [nextIn old.work]

        it
            "keeps a 10x run in its run directory when its relayed lead resumes it from the worktree it was launched in, and routes its state calls there"
            $ \repo -> do
                let tenX = repo.root </> "tenx"
                createDirectory tenX
                git repo {work = tenX} ["init", "-q"]
                run <-
                    initBound
                        bin
                        hookBin
                        repo
                        Null
                        repo {work = tenX}
                        ["--notes", tenX, "--flow", "10x", "--goal", "ship it"]
                _ <- succeeded =<< state bin repo {work = tenX} contextHandover

                printed <- succeeded =<< state bin repo ["init", "--resume", Text.unpack run]
                let command = "state init --resume " <> Text.unpack run
                _ <- succeeded =<< hook hookBin repo "bind" (ranShell repo Null command printed)
                said <- succeeded =<< hook hookBin repo "route" (ranIn repo Null "state next")
                moved <- filter ("\"worktree_moved\"" `Text.isInfixOf`) <$> dumpOf bin repo run

                printed `shouldContain` [nextIn tenX]
                replyField "decision" said `shouldBe` Just "deny"
                replyField "reason" said
                    `shouldSatisfy` maybe
                        False
                        (("fix: cd " <> Text.pack tenX <> " && state next\n") `Text.isSuffixOf`)
                moved `shouldBe` []

        it
            "resumes a 10x's task engineer and its review child in their own worktrees, as the 10x's lead resumes it, all from another worktree"
            $ \repo -> do
                _ <-
                    startedIn bin repo ["--notes", repo.notes, "--flow", "10x", "--goal", "ship it"]
                w1 <- worktree repo "w1"
                _ <- brokenDown bin repo [(plainTask "t1" []) {worktree = shellPath w1.work}]
                let engineer = w1 {notes = repo.root </> "n1"}
                engineerRun <-
                    briefedInit bin repo ["brief", "engineer", "--task", "t1"] repo engineer.notes
                        >>= \case
                            [line, _, "next: state next"]
                                | Just run <- Text.stripPrefix "started " line -> pure run
                            other -> fail ("not started in its task's worktree: " <> show other)
                _ <- driveOn bin engineer [Override "spawn_review", Commit]
                (reviewRun, lead) <-
                    briefedChild
                        bin
                        engineer
                        ["brief", "review-lead"]
                        repo
                        (repo.root </> "review-notes")
                tenXRun <- runOf bin repo
                other <- worktree repo "other"

                resumed <-
                    traverse
                        (\run -> succeeded =<< state bin other ["init", "--resume", Text.unpack run])
                        [tenXRun, engineerRun, reviewRun]
                moved <-
                    traverse
                        ( \(at, run) -> filter ("\"worktree_moved\"" `Text.isInfixOf`) <$> dumpOf bin at run
                        )
                        [(repo, tenXRun), (w1, engineerRun), (lead, reviewRun)]

                [ [line | line <- printed, isJust (ownWorktreeNamed line)]
                  | printed <- resumed
                  ]
                    `shouldBe` [ [nextIn at]
                               | at <- [repo.work, w1.work, lead.work]
                               ]
                moved `shouldBe` [[], [], []]

        it "reopens a stopped run with no stale refusal of an event after its stop" $ \repo -> do
            run <- goalRun bin repo
            going <- succeeded =<< state bin repo ["next"]
            _ <-
                succeeded =<< state bin repo ["stop", "replan", "the", "plan", "is", "wrong"]
            late <- state bin repo ["record", "fuel.set", "balanced"]
            _ <-
                succeeded
                    =<< state
                        bin
                        repo
                        ["init", "--resume", Text.unpack run, "--reopen", "the plan holds"]
            after <- succeeded =<< state bin repo ["next"]
            (late.code, after) `shouldBe` (2, going)

        it
            "logs a plan.done whose plan may not be read, with no artifact, and names the path"
            $ \repo -> do
                _ <- drive bin repo (Record ["fuel.set", "balanced"] : throughDerisk)
                let plan = repo.work </> "plan.md"
                writeFile plan "the plan"
                setPermissions plan emptyPermissions
                ran <- succeeded =<< state bin repo ["record", "plan.done", plan]
                (take 1 ran, filter ("recorded " `Text.isPrefixOf`) ran)
                    `shouldBe` (
                                   [ "file_unreadable "
                                        <> Text.pack plan
                                        <> ": gone or unreadable, no artifact logged"
                                   ]
                               , ["recorded 7 plan.done -> skip_refine"]
                               )

        it
            "closes a researcher's child as it returns with its report, which has no token, so the waiting gather goes on to its notes"
            $ \repo -> do
                _ <-
                    drive
                        bin
                        repo
                        [ Record ["fuel.set", "balanced"]
                        , Record ["gather.research"]
                        , Spawn "researcher"
                        ]
                enough <- succeeded =<< state bin repo ["record", "gather.enough"]
                back <-
                    succeeded
                        =<< hook hookBin repo "handback" (reportedBack repo "researcher" researched)
                (recorded enough, back) `shouldSatisfy` \case
                    (["gather.enough -> gather/researchers"], [reply]) ->
                        all
                            (`Text.isInfixOf` reply)
                            [ "gather/research.handed_back -> gather/researchers"
                            , "span_ended -> gather/notes"
                            ]
                    _ -> False

        it "prints each record it advises with its arguments" $ \repo -> do
            _ <- drive bin repo (Record ["fuel.set", "balanced"] : throughDerisk)
            advice <- succeeded =<< state bin repo ["next"]
            take 1 advice `shouldBe` ["RUN state record plan.done <path>"]

        it "prints the run's id, then its id alone on the line a hook parses" $ \repo -> do
            started@[said, _, _] <-
                succeeded =<< state bin repo ["init", "--notes", repo.notes <> "/"]
            let run = Text.drop (Text.length "started ") said
            resumed <- succeeded =<< state bin repo ["init", "--notes", repo.notes]
            (started, resumed)
                `shouldBe` (
                               [ "started " <> run
                               , "run " <> run
                               , "next: state next"
                               ]
                           ,
                               [ "resumed " <> run
                               , "run " <> run
                               , "next: state next"
                               ]
                           )

        it "refuses another run over the worktree's unfinished one" $ \repo -> do
            run <- startedRun bin repo
            other <- state bin repo ["init", "--notes", repo.root </> "other"]
            (other.code, other.err)
                `shouldBe` ( 2
                           ,
                               [ "state init: --notes "
                                    <> Text.pack (repo.root </> "other")
                                    <> " - the worktree holds unfinished run "
                                    <> run
                                    <> " in "
                                    <> Text.pack repo.notes
                               , "fix: state next goes on with it, or state stop <reason> <why> ends it"
                               ]
                           )

        it "refuses a relative notes dir" $ \repo -> do
            relative <- state bin repo ["init", "--notes", "notes"]
            (relative.code, take 1 relative.err)
                `shouldBe` ( 2
                           ,
                               [ "state init: --notes notes - the notes dir is an absolute path of ASCII letters, digits and ._/@+-"
                               ]
                           )

        it "starts a run once per notes dir, and refuses one there after it stopped" $ \repo -> do
            run <- startedRun bin repo
            again <- succeeded =<< state bin repo ["init", "--notes", repo.notes]
            take 1 again `shouldBe` ["resumed " <> run]
            _ <-
                succeeded =<< state bin repo ["stop", "replan", "the", "plan", "is", "wrong"]
            refused <- state bin repo ["init", "--notes", repo.notes]
            (refused.code, drop 1 refused.err)
                `shouldBe` ( 2
                           ,
                               [ "fix: state init --resume "
                                    <> run
                                    <> " --reopen \"<why>\" takes it over where it stopped"
                               ]
                           )

        it
            "fixes a refused event by the arrows this Fuel takes, never a skip it refuses"
            $ \repo -> do
                _ <- drive bin repo toSimplifyPr
                refused <- state bin repo ["record", "await_ci.green"]
                (refused.code, refused.err)
                    `shouldBe` ( 2
                               ,
                                   [ "state record: await_ci.green - no such arrow out of simplify_pr"
                                   , "fix: state record simplify_pr.done"
                                   ]
                               )

        it "overrides to a named state" $ \repo -> do
            _ <- drive bin repo []
            moved <-
                succeeded
                    =<< state bin repo ["override", "spawn_review", "resume", "after", "a", "crash"]
            moved `shouldBe` ["recorded 2 overridden -> spawn_review", "next: state next"]
            shown <- succeeded =<< state bin repo ["show"]
            shown `shouldContain` ["step: spawn_review"]

        it "refuses an override to an unknown state, listing the states" $ \repo -> do
            _ <- drive bin repo []
            refused <- state bin repo ["override", "nowhere", "why"]
            (refused.code, refused.err)
                `shouldBe` ( 2
                           ,
                               [ "state override: override to nowhere - the flow has no single state of that name"
                               , "fix: state override \"<state>\" \"<why>\"  # one of: fuel gather gather/researchers gather/notes gather/research interview derisk derisk/researchers derisk/notes derisk/derisk_research derisk_interview plan skip_refine simplify_plan generalize_plan standards_plan align_plan present confirm adjust draft slice implement_slice implementers implement skip_refactor refactor spawn_review review judged pick fix_slice fixers fix re_review describe visual simplify_pr await_ci fix_pr ready gaps"
                               ]
                           )

        it
            "voids a line, the run replaying as if it was never logged, and refuses it voided again"
            $ \repo -> do
                _ <- drive bin repo []
                _ <-
                    succeeded
                        =<< state bin repo ["override", "review", "resume", "after", "a", "crash"]
                voided <-
                    succeeded =<< state bin repo ["void", "2", "overridden", "in", "error"]
                shown <- succeeded =<< state bin repo ["show"]
                again <- state bin repo ["void", "2", "again"]
                (voided, "step: review" `elem` shown, again.code, again.err)
                    `shouldBe` ( ["recorded 3 voided -> fuel", "next: state next"]
                               , False
                               , 2
                               ,
                                   [ "state void: seq 2 - no line the run replays has it: none does, it is voided, or it is a void"
                                   , "fix: state void \"<seq>\" \"<why>\"  # the seq of a line state dump prints"
                                   ]
                               )

        it
            "moves a run started in the wrong worktree: next and the agent's calls go there, not to the old one"
            $ \repo -> do
                run <- initBound bin hookBin repo Null repo ["--notes", repo.notes]
                target <- worktree repo "target"
                top <- Text.strip . Text.pack <$> gitOut target ["rev-parse", "--show-toplevel"]
                moved <- succeeded =<< state bin repo ["move", target.work]
                old <- state bin repo ["next"]
                there <- succeeded =<< state bin target ["show"]
                routedOld <-
                    succeeded =<< hook hookBin repo "route" (ranIn repo Null "state next")
                routedThere <-
                    succeeded
                        =<< hook
                            hookBin
                            repo
                            "route"
                            (ranIn repo Null ("cd " <> Text.pack target.work <> " && state next"))
                (moved, old.code, take 1 there, replyField "decision" routedOld, routedThere)
                    `shouldBe` ( ["moved " <> run <> " to " <> top, "next: state next"]
                               , 2
                               , ["run: " <> run <> " (engineer)"]
                               , Just "deny"
                               , []
                               )

        it
            "refuses a move to no worktree, to this worktree, and to one holding an unfinished run"
            $ \repo -> do
                _ <- startedRun bin repo
                target <- worktree repo "target"
                other <- startedIn bin target ["--notes", repo.root </> "other"]
                refused <-
                    traverse
                        (\dir -> state bin repo ["move", dir])
                        [repo.root, repo.work, target.work]
                map (\ran -> (ran.code, take 1 ran.err)) refused
                    `shouldBe` [
                                   ( 2
                                   ,
                                       [ "state move: "
                                            <> Text.pack repo.root
                                            <> " is in no git worktree - git finds none there"
                                       ]
                                   )
                               ,
                                   ( 2
                                   ,
                                       [ "state move: "
                                            <> Text.pack repo.work
                                            <> " - it is this worktree, which holds the run already"
                                       ]
                                   )
                               ,
                                   ( 2
                                   ,
                                       [ "state move: "
                                            <> Text.pack target.work
                                            <> " - the worktree holds unfinished run "
                                            <> other
                                            <> " in "
                                            <> Text.pack (repo.root </> "other")
                                       ]
                                   )
                               ]

        it "names a hand-edited bad event and appends nothing after it" $ \repo -> do
            _ <- drive bin repo []
            run <- runOf bin repo
            appendByHand repo run 2 olderEvent
            before <- storedRows repo run
            for_ [("next", []), ("show", []), ("record", ["fuel.set", "max"])] $ \(sub, args) -> do
                bad <- state bin repo (sub : args)
                (bad.code, bad.err)
                    `shouldBe` ( 2
                               ,
                                   [ "state "
                                        <> Text.pack sub
                                        <> ": run "
                                        <> run
                                        <> " has an event this state cannot read - seq 2, type fuel (schema_version 2)"
                                   , "fix: upgrade state"
                                   ]
                               )
            after <- storedRows repo run
            after `shouldBe` before

        it "dumps a row it cannot read raw, its columns as stored" $ \repo -> do
            _ <- drive bin repo []
            run <- runOf bin repo
            appendByHand repo run 2 olderEvent
            rows <- dumpOf bin repo run
            drop 1 rows
                `shouldBe` [ "{\"run_id\":\""
                                <> run
                                <> "\",\"seq\":2,\"schema_version\":2,\"type\":\"fuel\",\"time\":\"2025-11-21T00:00:00.000Z\",\"session_id\":null,\"head_sha\":null,\"hook_digest\":null,\"data\":{}}"
                           ]

        it
            "reads a store holding a retired chief run among others: sql and tasks work, the chief run folded to nothing"
            $ \repo -> do
                _ <- drive bin repo []
                run <- runOf bin repo
                SQLite.withConnection (storeOf repo) $ \c -> do
                    SQLite.execute_
                        c
                        "INSERT INTO runs (id, flow, notes_dir, created_at) VALUES ('chief-run', 'chief', '/elsewhere/chief-run','2025-11-21T00:00:00.000Z')"
                    -- Rebuild every projection from the log, as a newer kernel's first read does.
                    SQLite.execute_ c "DELETE FROM projection_versions"
                for_
                    ( zip
                        [1 ..]
                        [ OlderEvent
                            1
                            "started"
                            "{\"flow\":\"chief\",\"notes_dir\":\"/elsewhere/chief-run\",\"worktree\":\"/elsewhere\",\"principal\":{\"kind\":\"user\",\"shape\":{\"kind\":\"own_pr\"}},\"interface\":[]}"
                        , OlderEvent
                            1
                            "suspended"
                            "{\"request\":\"r1\",\"summary\":\"the architect gathers\"}"
                        , OlderEvent 1 "focused" "{\"request\":\"r2\"}"
                        ]
                    )
                    (uncurry (appendByHand repo "chief-run"))
                runs <-
                    succeeded
                        =<< state bin repo ["sql", "SELECT id, flow FROM runs ORDER BY created_at"]
                tasks <- succeeded =<< state bin repo ["tasks"]
                runs `shouldBe` ["id\tflow", "chief-run\tchief", run <> "\tengineer"]
                -- The id holds non-hex letters: a hex id such as "c1" can
                -- appear in the temp dir's random suffix that tasks prints.
                tasks `shouldSatisfy` (not . mentions "chief-run")

        it "reads a live run holding rows of the types retired with the chief flow" $ \repo -> do
            _ <- drive bin repo []
            run <- runOf bin repo
            for_
                ( zip
                    [2 ..]
                    [ OlderEvent
                        1
                        "suspended"
                        "{\"request\":\"r1\",\"summary\":\"the architect gathers\"}"
                    , OlderEvent 1 "focused" "{\"request\":\"r1\"}"
                    , OlderEvent 1 "target" "{}"
                    ]
                )
                (uncurry (appendByHand repo run))
            tasks <- state bin repo ["tasks"]
            (tasks.code, tasks.err) `shouldBe` (0, [])

        it
            "reads a store holding a review run of the retired tier, group and judge steps: report and dump work"
            $ \repo -> do
                _ <- drive bin repo []
                -- The rows ReplaySpec folds: resume's refusal of them is pinned there.
                rows <- Text.lines <$> Text.readFile "test/golden/replay/review-judged.jsonl"
                SQLite.withConnection (storeOf repo) $ \c ->
                    SQLite.execute_
                        c
                        "INSERT INTO runs (id, flow, notes_dir, created_at) VALUES ('old-review', 'review', '/elsewhere/old-review','2026-11-13T00:00:00.000Z')"
                for_ (zip [1 ..] rows) (uncurry (appendByHand repo "old-review") . fmap olderOf)
                reports <- traverse (\name -> state bin repo ["report", name]) ["runs", "steps"]
                [(ran.code, ran.err) | ran <- reports] `shouldBe` replicate 2 (0, [])
                oldRows <- dumpOf bin repo "old-review"
                length oldRows `shouldBe` length rows

        it "keeps kernel.db byte for byte, its runs written to kernel-v2.db" $ \repo -> do
            let old = takeDirectory (storeOf repo) </> "kernel.db"
                bytes = "SQLite format 3\NULan older kernel's store"
            createDirectoryIfMissing True (takeDirectory old)
            LBS8.writeFile old bytes
            _ <- drive bin repo []
            _ <-
                succeeded =<< state bin repo ["record", "gap", "--source", "harness", "a gap"]
            _ <- succeeded =<< state bin repo ["void", "2", "logged", "in", "error"]
            types <- loggedTypes bin repo
            stored <- doesFileExist (storeOf repo)
            kept <- LBS8.readFile old
            (types, stored, kept) `shouldBe` (["started", "gap", "voided"], True, bytes)

        it
            "logs a gap per Gap: line of a hand-back, telling a malformed one the allowed words, then shows them and resumes the open blocker, counting the rest"
            $ \repo -> do
                _ <-
                    drive
                        bin
                        repo
                        [ Record ["fuel.set", "balanced"]
                        , Record ["gather.research"]
                        , Spawn "researcher"
                        ]
                back <-
                    succeeded
                        =<< hook
                            hookBin
                            repo
                            "handback"
                            ( reportedBack
                                repo
                                "researcher"
                                ( researched
                                    <> "Gap: setup tool papercut slow grep\nGap: kernel blocker the fold drops a line\nGap: odd words\n"
                                )
                            )
                shown <- Text.unlines <$> (succeeded =<< state bin repo ["show"])
                resumed <- succeeded =<< state bin repo ["resume"]
                ( any ("gap -> " `Text.isInfixOf`) back
                    , any
                        ( Text.isInfixOf
                            ( "gap logged as harness other slowdown, its words not Gap: <source> <kind> <severity> <text>, "
                                <> "source harness|code|setup, kind kernel|prose|tool|permission|ci|process|other, severity blocker|slowdown|papercut"
                            )
                        )
                        back
                    , all
                        (`Text.isInfixOf` shown)
                        [ "setup tool papercut \"slow grep\""
                        , "harness kernel blocker \"the fold drops a line\""
                        , "by researcher"
                        ]
                    , drop
                        1
                        (dropWhile (not . ("open gaps (3, 1 blocker):" `Text.isPrefixOf`)) resumed)
                    )
                    `shouldSatisfy` \case
                        (True, True, True, blocker : rest : _) ->
                            " kernel blocker \"the fold drops a line\"" `Text.isSuffixOf` blocker
                                && rest == "  ... 2 more, none a blocker: state show"
                        _ -> False
                types <- loggedTypes bin repo
                length (filter (== "gap") types) `shouldBe` 3

        it
            "records an instruction, a need and a stopgap, each printing its row and the next command, then resumes them"
            $ \repo -> do
                _ <- drive bin repo []
                run <- runOf bin repo
                printed <-
                    traverse
                        (succeeded <=< state bin repo)
                        [ ["record", "instructed", "rule", "ask before you push"]
                        , ["record", "user_needed", "add the deploy key", "--url", keysUrl]
                        , ["record", "stopgap", "deploy.region", "\"eu\"", "--reason", "no typed row"]
                        ]
                resumed <- succeeded =<< state bin repo ["resume"]
                ( printed
                    , filter
                        ( \line -> any (`Text.isInfixOf` line) ["ask before", "deploy key", "deploy.region"]
                        )
                        resumed
                    )
                    `shouldBe` (
                                   [ ["recorded 2 instructed -> fuel", "next: state next"]
                                   , ["recorded 3 user_needed -> fuel", "next: state next"]
                                   , ["recorded 4 stopgap_set -> fuel", "next: state next"]
                                   ]
                               ,
                                   [ "  2 rule \"ask before you push\""
                                   , "  - do " <> run <> ":3 \"add the deploy key\" at " <> Text.pack keysUrl
                                   , "  " <> run <> ":4 run deploy.region \"eu\" - no typed row"
                                   ]
                               )

        it "owes the user a need that blocks a task until it is done" $ \repo -> do
            run <- tenXAtFanOut bin repo
            need <- (+ 1) . length <$> loggedTypes bin repo
            let needId = Text.unpack run <> ":" <> show need
                owed = filter ("  - do " `Text.isPrefixOf`)
            _ <-
                succeeded
                    =<< state bin repo ["record", "user_needed", "grant access", "--blocks", "t2"]
            open <- owed <$> (succeeded =<< state bin repo ["resume"])
            _ <- succeeded =<< state bin repo ["record", "user_needed", needId, "--done"]
            done <- owed <$> (succeeded =<< state bin repo ["resume"])
            (open, done)
                `shouldBe` (["  - do " <> Text.pack needId <> " \"grant access\" blocks t2"], [])

        it
            "closes a child's need from the parent's worktree, logging the close in the child only"
            $ \repo -> do
                parent <- tenXAtFanOut bin repo
                w1 <- worktree repo "w1"
                child <- childRun bin w1 parent "n1" "t1"
                need <- (+ 1) . length <$> loggedTypes bin w1
                _ <-
                    succeeded
                        =<< state bin w1 ["record", "user_needed", "grant access"]
                _ <-
                    succeeded
                        =<< state
                            bin
                            repo
                            ["record", "user_needed", Text.unpack child <> ":" <> show need, "--done"]
                let closes run =
                        length . filter ("\"type\":\"user_needed_done\"" `Text.isInfixOf`)
                            <$> dumpOf bin repo run
                closed <- traverse closes [child, parent]
                closed `shouldBe` [1, 0]

        it
            "refuses outside_run_tree the close of an unrelated run's need, writing nothing"
            $ \repo -> do
                mine <- startedRun bin repo
                w1 <- worktree repo "w1"
                other <- startedIn bin w1 ["--notes", repo.root </> "n1"]
                need <- (+ 1) . length <$> loggedTypes bin w1
                _ <- succeeded =<< state bin w1 ["record", "user_needed", "grant access"]
                let needId = other <> ":" <> Text.pack (show need)
                    logs = traverse (dumpOf bin repo) [mine, other]
                before' <- logs
                refused <-
                    state bin repo ["record", "user_needed", Text.unpack needId, "--done"]
                after <- logs
                (refused.code, refused.err, after == before')
                    `shouldBe` ( 2
                               ,
                                   [ "state record: outside_run_tree "
                                        <> needId
                                        <> " - no run of run "
                                        <> mine
                                        <> "'s tree has such a line"
                                   , "fix: state next  # the run has no open need"
                                   ]
                               , True
                               )

        it "resumes a stopgap until it is unset, and dumps both events" $ \repo -> do
            _ <- drive bin repo []
            run <- runOf bin repo
            let stopgapLines = filter ("a.b" `Text.isInfixOf`)
            _ <-
                succeeded
                    =<< state bin repo ["record", "stopgap", "a.b", "\"x\"", "--reason", "r"]
            set <- stopgapLines <$> (succeeded =<< state bin repo ["resume"])
            _ <-
                succeeded
                    =<< state bin repo ["record", "stopgap", "a.b", "--unset", "--reason", "r"]
            unset <- stopgapLines <$> (succeeded =<< state bin repo ["resume"])
            types <- loggedTypes bin repo
            dumped' <- dumpOf bin repo run
            ( set
                , unset
                , drop 1 types
                , length (filter ("\"value\":\"x\"" `Text.isInfixOf`) dumped')
                )
                `shouldBe` ( ["  " <> run <> ":2 run a.b \"x\" - r"]
                           , []
                           , ["stopgap_set", "stopgap_unset"]
                           , 1
                           )

        it "writes nothing for a stopgap with no reason or one a guardrail refuses" $ \repo -> do
            _ <- drive bin repo []
            before' <- loggedTypes bin repo
            codes <-
                traverse
                    (fmap (.code) . state bin repo . ("record" :) . ("stopgap" :))
                    [ ["a.b", "\"x\""]
                    , ["Bad.Key", "1", "--reason", "key grammar"]
                    , ["a.b", "{\"k\":1,\"k\":2}", "--reason", "repeated key"]
                    , ["a.b", "9007199254740992", "--reason", "big integer"]
                    , ["a.b", "\"\\ud800\"", "--reason", "lone surrogate"]
                    , ["a.b", "\"" <> replicate 1100 'x' <> "\"", "--reason", "too big"]
                    , ["a.b", "null", "--reason", "top-level null"]
                    ]
            after' <- loggedTypes bin repo
            (filter (== 0) codes, after') `shouldBe` ([], before')

        it "lists the verbs it always did" $ \repo -> do
            help <- succeeded =<< state bin repo ["--help"]
            pure (golden "usage/state.txt" (Text.unlines help))

        it "fixes a gap in a run that stopped, and refuses a closed gap gap_closed" $ \repo -> do
            _ <- drive bin repo []
            _ <-
                succeeded =<< state bin repo ["record", "gap", "--source", "harness", "a gap"]
            _ <- succeeded =<< state bin repo ["stop", "failed", "no", "access"]
            run <- runOf bin repo
            let gap = Text.unpack run <> ":2"
            _ <-
                succeeded
                    =<< state bin repo ["gap", "fixed", gap, "--pr", "https://github.com/o/r/pull/3"]
            again <- state bin repo ["gap", "wontfix", gap, "out", "of", "scope"]
            rows <- dumpOf bin repo run
            ( again.code
                , [ Text.takeWhile (/= ',') (snd (Text.breakOn "\"type\":" row))
                  | row <- drop 3 rows
                  ]
                , any ("\"code\":\"gap_closed\"" `Text.isInfixOf`) rows
                )
                `shouldBe` (2, ["\"type\":\"gap_fixed\"", "\"type\":\"refused\""], True)

        it
            "fixes a gap of another run from this worktree, logging the move in that run only"
            $ \repo -> do
                _ <- drive bin repo []
                _ <-
                    succeeded =<< state bin repo ["record", "gap", "--source", "harness", "a gap"]
                filer <- runOf bin repo
                w1 <- worktree repo "w1"
                mover <- startedIn bin w1 ["--notes", repo.root </> "w1-notes"]
                _ <-
                    succeeded
                        =<< state
                            bin
                            w1
                            [ "gap"
                            , "fixed"
                            , Text.unpack filer <> ":2"
                            , "--pr"
                            , "https://github.com/o/r/pull/3"
                            ]
                let fixes run =
                        length . filter ("\"type\":\"gap_fixed\"" `Text.isInfixOf`)
                            <$> dumpOf bin repo run
                moves <- traverse fixes [filer, mover]
                (filer /= mover, moves) `shouldBe` (True, [1, 0])

        it "tells a gap move naming a run the store lacks unknown_gap, logging nothing" $ \repo -> do
            _ <- drive bin repo []
            before <- logLines bin repo
            refused <-
                state
                    bin
                    repo
                    ["gap", "fixed", "nope:1", "--pr", "https://github.com/o/r/pull/3"]
            after <- logLines bin repo
            ( refused.code
                , any (": unknown_gap nope:1 - " `Text.isInfixOf`) refused.err
                , after - before
                )
                `shouldBe` (2, True, 0)

        it "refuses a gap whose evidence names no stored line unknown_event" $ \repo -> do
            _ <- drive bin repo []
            refused <-
                state
                    bin
                    repo
                    ["record", "gap", "--source", "harness", "--evidence", "nope:9", "a", "gap"]
            rows <- dumped bin repo
            (refused.code, any ("\"code\":\"unknown_event\"" `Text.isInfixOf`) rows)
                `shouldBe` (2, True)

        describe "reads and writes UTF-8 under LC_ALL=C" $ do
            it "records a gap's non-ASCII words and shows them unchanged" $ \repo -> do
                _ <- drive bin repo []
                _ <-
                    succeeded
                        =<< state
                            bin
                            (cLocale repo)
                            ["record", "gap", "--source", "harness", "--severity", "blocker", "café ✓ 日本"]
                shown <- succeeded =<< state bin (cLocale repo) ["show"]
                resumed <- succeeded =<< state bin (cLocale repo) ["resume"]
                ( any ("\"café ✓ 日本\"" `Text.isInfixOf`) shown
                    , any ("\"café ✓ 日本\"" `Text.isSuffixOf`) resumed
                    )
                    `shouldBe` (True, True)

            it
                "refuses an argument that is not UTF-8 by its position, exit 2, writing nothing"
                $ \repo -> do
                    _ <- drive bin repo []
                    before <- logLines bin repo
                    sh <- fromMaybe (error "no sh on PATH") <$> findExecutable "sh"
                    -- A raw byte reaches argv only through a shell: a Haskell String encodes it.
                    (exit, out, err) <-
                        readCreateProcessWithExitCode
                            ( proc
                                sh
                                ["-c", "exec \"$0\" record gap \"$(printf 'a\\377b')\" --source harness", bin]
                            )
                                { cwd = Just repo.work
                                , env = Just (cLocale repo).env
                                }
                            ""
                    after <- logLines bin repo
                    (exit, out, Text.lines (Text.pack err), after - before)
                        `shouldBe` ( ExitFailure 2
                                   , ""
                                   , ["state argv: argument 3 - not UTF-8", "fix: pass each argument as UTF-8"]
                                   , 0
                                   )

            -- A guard: stdin is read as bytes and decoded as UTF-8 already.
            it "keeps a hand-back's non-ASCII words piped on stdin" $ \repo -> do
                _ <-
                    drive
                        bin
                        repo
                        [ Record ["fuel.set", "balanced"]
                        , Record ["gather.research"]
                        , Spawn "researcher"
                        ]
                _ <-
                    succeeded
                        =<< hook
                            hookBin
                            (cLocale repo)
                            "handback"
                            (reportedBack repo "researcher" (researched <> "Gap: tool papercut café ✓ 日本\n"))
                shown <- succeeded =<< state bin (cLocale repo) ["show"]
                shown `shouldSatisfy` any ("tool papercut \"café ✓ 日本\"" `Text.isInfixOf`)

            it "starts a run in a worktree whose path git prints with non-ASCII bytes" $ \repo -> do
                w <- cLocale <$> worktree repo "café"
                run <- startedIn bin w ["--notes", repo.root </> "w-notes"]
                shown <- succeeded =<< state bin w ["show"]
                shown `shouldSatisfy` any (("run: " <> run) `Text.isPrefixOf`)

        for_ lawRuns $ \(name, setUp) ->
            it
                ( "prints the same next, show, tasks and resume of "
                    <> name
                    <> " with every projection table and view dropped; the next open brings them back"
                )
                $ \repo -> do
                    setUp bin repo
                    let deciding =
                            traverse
                                (fmap (\ran -> (ran.code, ran.out, ran.err)) . state bin repo)
                                [["next"], ["show"], ["tasks"], ["resume"]]
                        projected' =
                            SQLite.withConnection (storeOf repo) $ \c ->
                                (,)
                                    <$> projectionRows c
                                    <*> ( SQLite.query_
                                            c
                                            "SELECT name, sql FROM sqlite_schema WHERE type = 'view' ORDER BY name" ::
                                            IO [(Text, Text)]
                                        )
                    before <- deciding
                    (rows, views) <- projected'
                    SQLite.withConnection (storeOf repo) $ \c -> do
                        for_ views $ \(view, _) ->
                            SQLite.execute_ c (SQLite.Query ("DROP VIEW " <> view))
                        for_ ("projection_versions" : projectionTables) $ \table ->
                            SQLite.execute_ c (SQLite.Query ("DROP TABLE " <> table))
                    after <- deciding
                    rowsAfter <- projected'
                    (after, rowsAfter) `shouldBe` (before, (rows, views))
                    (rows, views) `shouldSatisfy` \(r, v) -> not (null r) && not (null v)

        it "loses no event of two state processes appending to one run at once" $ \repo -> do
            _ <- drive bin repo []
            before <- logLines bin repo
            let perProcess = 10
                -- Each call appends one event: a gap never moves the run.
                appending =
                    replicateM_
                        perProcess
                        (void (state bin repo ["record", "gap", "--source", "harness", "a gap"]))
            bothAtOnce appending appending
            seqs <- mapMaybe (column "seq") <$> dumped bin repo
            seqs `shouldBe` map (Number . fromIntegral) [1 .. before + 2 * perProcess]

        it
            "records a child's parent run, and the store lists it among the parent's children"
            $ \repo -> do
                parent <- tenXAtFanOut bin repo
                w1 <- worktree repo "w1"
                child <- childRun bin w1 parent "n1" "t1"
                listed <-
                    withStore
                        Unsynced
                        (storeOf repo)
                        (projected shipped)
                        (`Store.children` parent)
                listed `shouldBe` Right [child]

        it
            "answers one direct child's question from the architect's run, which forwards a Design; only that child resumes, its sibling runs on unaffected"
            $ \repo -> do
                parent <- startedIn bin repo ["--notes", repo.notes, "--flow", "architect"]
                w1 <- worktree repo "w1"
                w2 <- worktree repo "w2"
                asking <- directChild bin w1 parent "n1"
                sibling <- directChild bin w2 parent "n2"
                qid <- askedQid bin w1 "Design" ["which", "store?"]
                waiting <- succeeded =<< state bin w1 ["next"]
                moved <- succeeded =<< state bin w2 ["record", "fuel.set", "low"]
                siblingAsked <- succeeded =<< state bin w2 ["next"]
                pending <- succeeded =<< state bin repo ["pending"]

                _ <- succeeded =<< state bin repo ["answer", Text.unpack qid, "postgres"]
                resumed <- succeeded =<< state bin w1 ["next"]
                siblingRuled <- succeeded =<< state bin w2 ["next"]
                shownAsking <- succeeded =<< state bin w1 ["show"]
                shownSibling <- succeeded =<< state bin w2 ["show"]
                listed <-
                    withStore
                        Unsynced
                        (storeOf repo)
                        (projected shipped)
                        (`Store.children` parent)

                listed `shouldBe` Right [asking, sibling]
                take 1 waiting
                    `shouldSatisfy` all ("HANDBACK NEEDS_DECISION Design " `Text.isPrefixOf`)
                recorded moved `shouldBe` ["fuel.set -> gather"]
                pending `shouldSatisfy` mentions qid
                take 1 resumed `shouldBe` ["RUN state record fuel.set <fuel>"]
                shownAsking `shouldSatisfy` mentions (qid <> " Design: which store? - postgres")
                siblingRuled `shouldBe` siblingAsked
                shownSibling `shouldSatisfy` (not . mentions qid)

        describe "the review loop" $ do
            it "asks Stuck when rounds 1 and 2 pick the same row" $ \repo -> do
                _ <-
                    drive
                        bin
                        repo
                        ( atReview
                            <> childRound
                            <> fixed "f1"
                            <> reviewRound "f2" "1.blockers.1" []
                        )
                advice <- succeeded =<< state bin repo ["next"]
                take 1 advice
                    `shouldBe` ["ASK Stuck the fix loop repeats 1.blockers.1: go on, change course, or stop?"]

            it
                "offers a stuck loop's exit at fix once Stuck was asked and the live fix slice dropped, and takes it to describe with no override"
                $ \repo -> do
                    _ <-
                        drive
                            bin
                            repo
                            ( atReview
                                <> childRound
                                <> fixed "f1"
                                <> reviewRound "f2" "1.blockers.1" []
                                <> [AskUser "Stuck" ["stop?"], Slicing ["drop", "f2"]]
                            )
                    advice <- succeeded =<< state bin repo ["next"]
                    filter ("pick.final" `Text.isInfixOf`) advice
                        `shouldBe` [ "    state record pick.final [--row <label>]... [--verdict R<number>=<met|not-met|unverified>]... - on to describe"
                                   ]
                    exited <-
                        succeeded =<< state bin repo ["record", "pick.final", "--row", "1.blockers.1"]
                    recorded exited `shouldBe` ["pick.final -> describe"]

            it
                "refuses two fix slices for two picked rows, then fixes three rows by two parallel fixers, merged and joined, to a --fixes re-review"
                $ \repo -> do
                    _ <-
                        drive
                            bin
                            repo
                            ( atReview
                                <> [ Commit
                                   , ChildReview [] 3 []
                                   , fixSlice "f1" ["--row", "1.blockers.1"]
                                   , fixSlice "f2" ["--row", "1.blockers.2"]
                                   ]
                            )
                    refused <-
                        state
                            bin
                            repo
                            ["record", "pick.loop", "--row", "1.blockers.1", "--row", "1.blockers.2"]
                    picked <-
                        driveOn
                            bin
                            repo
                            [ Slicing ["change", "f2", "--row", "1.blockers.2", "--row", "1.blockers.3"]
                            , Record ["pick.loop"]
                            ]
                    sent <- succeeded =<< state bin repo ["next"]
                    joined <-
                        driveOn
                            bin
                            repo
                            [ Slicing ["spawned", "f1"]
                            , Slicing ["spawned", "f2"]
                            , Commit
                            , FixerHandback "f1" (const "READY\nDone.\nTouches: interface\n")
                            , Commit
                            , FixerHandback "f2" ready
                            , Merged "f1"
                            , Merged "f2"
                            , FixJoined
                            ]
                    advice <- succeeded =<< state bin repo ["next"]

                    (refused.code, refused.err)
                        `shouldBe` ( 2
                                   ,
                                       [ "state record: pick.loop - 2 fix slices for row 1.blockers.1, row 1.blockers.2: two problems or fewer take one, as a fixer's start costs more than the split saves"
                                       , "fix: state slice change f1 --row 1.blockers.1 --row 1.blockers.2 && state slice drop f2  # so one fix slice holds them all"
                                       ]
                                   )
                    picked `shouldBe` ["slice_changed -> pick", "pick.loop -> fixers"]
                    filter ("SPAWN " `Text.isPrefixOf`) sent
                        `shouldBe` [ "SPAWN fixer --slice f1 background: yes"
                                   , "SPAWN fixer --slice f2 background: yes"
                                   ]
                    joined
                        `shouldBe` [ "slice_spawned -> fixers"
                                   , "slice_spawned -> fixers"
                                   , "slice_handed_back -> fixers"
                                   , "slice_handed_back -> fixers"
                                   , "slice_merged -> fixers"
                                   , "slice_merged -> fix"
                                   , "fix.done -> re_review"
                                   ]
                    (take 1 advice, filter ("  fixers touched: " `Text.isPrefixOf`) advice)
                        `shouldBe` ( ["SPAWN review-lead background: yes"]
                                   , ["  fixers touched: interface - a --fixes review"]
                                   )

            it "refuses a pick.loop past Balanced's 6 re-reviews, then exits by pick.final" $ \repo -> do
                let rounds =
                        concat
                            [ pass <> fixed slice
                            | (slice, pass) <-
                                ("f1", childRound)
                                    : [ ("f" <> show n, reviewRound ("f" <> show n) ("R" <> show n) [])
                                      | n <- [2 .. 6 :: Int]
                                      ]
                            ]
                _ <- drive bin repo (atReview <> rounds <> [Handback "review-lead" reviewed])
                advice <- succeeded =<< state bin repo ["next"]
                (take 1 advice, filter ("  Re-reviews: " `Text.isPrefixOf`) advice)
                    `shouldBe` (
                                   [ "RUN state record pick.final [--row <label>]... [--verdict R<number>=<met|not-met|unverified>]..."
                                   ]
                               , ["  Re-reviews: 6 of 6 used, none left"]
                               )
                refused <- state bin repo ["record", "pick.loop", "--row", "R7"]
                (refused.code, refused.err)
                    `shouldBe` ( 2
                               ,
                                   [ "state record: the spend at pick - Re-reviews allows 6 at this Fuel, all spent"
                                   , "fix: state record pick.final  # with --row, --verdict as it needs"
                                   ]
                               )
                exited <- succeeded =<< state bin repo ["record", "pick.final"]
                recorded exited `shouldBe` ["pick.final -> describe"]

        describe "the read side: state report and state sql" $ do
            it "prints each report of a scripted run, a fixed header first" $ \repo -> do
                transcript <- drive bin repo balancedPath
                transcript `shouldBe` balancedTranscript
                _ <-
                    succeeded
                        =<< state
                            bin
                            repo
                            ["record", "gap", "--source", "harness", "the plan step was slow"]
                heads <-
                    traverse
                        (\name -> take 1 <$> (succeeded =<< state bin repo ["report", name]))
                        ["runs", "steps", "signals", "gaps", "waits"]
                heads
                    `shouldBe` map
                        (pure . Text.intercalate "\t")
                        [
                            [ "run_id"
                            , "parent_run_id"
                            , "flow"
                            , "status"
                            , "created_at"
                            , "last_event_at"
                            , "session_count"
                            , "event_count"
                            , "span_count"
                            , "input_tokens"
                            , "output_tokens"
                            , "open_gap_count"
                            , "signal_count"
                            ]
                        ,
                            [ "run_id"
                            , "step_visit_id"
                            , "step"
                            , "entered_at"
                            , "left_at"
                            , "duration_seconds"
                            , "agent_seconds"
                            ]
                        , ["run_id", "seq", "time", "session_id", "signal", "code", "detail"]
                        ,
                            [ "gap"
                            , "source"
                            , "kind"
                            , "severity"
                            , "area"
                            , "status"
                            , "fix_pr_url"
                            , "wont_fix_reason"
                            , "reporter_role"
                            , "text"
                            ]
                        ,
                            [ "run_id"
                            , "step"
                            , "visit_count"
                            , "duration_seconds"
                            , "agent_seconds"
                            , "rest_seconds"
                            ]
                        ]
                gaps <-
                    succeeded
                        =<< state bin repo ["report", "gaps", "--since", "2000-01-01T00:00:00+01:00"]
                map (take 5 . reverse . Text.splitOn "\t") (drop 1 gaps)
                    `shouldBe` [["the plan step was slow", "engineer", "\\N", "\\N", "open"]]
                runs <-
                    succeeded
                        =<< state bin repo ["report", "runs", "--since", "2999-01-01T00:00:00Z"]
                length runs `shouldBe` 1

            it
                "reports a run's tree by --run: its gaps and its child's, each with the source the newest event names"
                $ \repo -> do
                    parent <- startedIn bin repo ["--notes", repo.notes, "--flow", "architect"]
                    w1 <- worktree repo "w1"
                    child <- directChild bin w1 parent "n1"
                    _ <-
                        succeeded
                            =<< state bin repo ["record", "gap", "--source", "setup", "no", "ci", "cache"]
                    _ <-
                        succeeded
                            =<< state bin w1 ["record", "gap", "--source", "harness", "a", "flaky", "test"]
                    childGap <-
                        (succeeded =<< state bin repo ["report", "gaps", "--run", Text.unpack child]) >>= \case
                            [_, row] -> pure (Text.takeWhile (/= '\t') row)
                            other -> fail ("not one gap: " <> show other)
                    -- From the parent's worktree: the correction lands in the gap's own run.
                    _ <-
                        succeeded =<< state bin repo ["gap", "source", Text.unpack childGap, "code"]
                    tree <-
                        succeeded =<< state bin repo ["report", "gaps", "--run", Text.unpack parent]
                    runs <-
                        succeeded =<< state bin repo ["report", "runs", "--run", Text.unpack parent]
                    alone <-
                        succeeded =<< state bin repo ["report", "runs", "--run", Text.unpack child]
                    ( sort
                            [ (source, text)
                            | _ : source : rest <- map (Text.splitOn "\t") (drop 1 tree)
                            , text <- take 1 (reverse rest)
                            ]
                        , sort (map (Text.takeWhile (/= '\t')) (drop 1 runs))
                        , map (Text.takeWhile (/= '\t')) (drop 1 alone)
                        )
                        `shouldBe` ( [("code", "a flaky test"), ("setup", "no ci cache")]
                                   , sort [parent, child]
                                   , [child]
                                   )

            it
                "reports the gaps of a run the flow's graph refuses, rebuilt, and takes a gap's fix and source on it"
                $ \repo -> do
                    _ <- succeeded =<< state bin repo ["init", "--notes", repo.notes]
                    old <-
                        Text.readFile "test/golden/replay/engineer-finished-before-derisk-gaps.jsonl"
                    SQLite.withConnection (storeOf repo) $ \c -> do
                        SQLite.execute_
                            c
                            "INSERT INTO runs (id, flow, notes_dir, created_at) VALUES ('00010203', 'engineer', '/notes', '2026-11-13T00:00:00.000Z')"
                        -- Rebuild every projection from the log, as a newer kernel's first read does.
                        SQLite.execute_ c "DELETE FROM projection_versions"
                    for_ (Text.lines old) $ \line -> case Aeson.decodeStrictText line of
                        Just row
                            | Just (Number n) <- field "seq" row
                            , Just (String kind) <- field "type" row
                            , Just payload <- field "data" row ->
                                appendByHand
                                    repo
                                    "00010203"
                                    (truncate n)
                                    (OlderEvent 1 kind (decodeUtf8 (LBS8.toStrict (encode payload))))
                        _ -> expectationFailure ("not a dump line: " <> show line)
                    let gaps =
                            sort . mapMaybe (columns . Text.splitOn "\t") . drop 1
                                <$> (succeeded =<< state bin repo ["report", "gaps", "--run", "00010203"])
                        columns = \case
                            gap : source : _ : _ : _ : status : pr : _ -> Just [gap, source, status, pr]
                            _ -> Nothing
                    before <- gaps
                    _ <-
                        succeeded
                            =<< state
                                bin
                                repo
                                ["gap", "fixed", "00010203:23", "--pr", "https://github.com/o/r/pull/2"]
                    _ <- succeeded =<< state bin repo ["gap", "source", "00010203:9", "code"]
                    after <- gaps
                    (before, after)
                        `shouldBe` (
                                       [ ["00010203:23", "harness", "open", "\\N"]
                                       , ["00010203:27", "code", "open", "\\N"]
                                       , ["00010203:9", "harness", "open", "\\N"]
                                       ]
                                   ,
                                       [ ["00010203:23", "harness", "fixed", "https://github.com/o/r/pull/2"]
                                       , ["00010203:27", "code", "open", "\\N"]
                                       , ["00010203:9", "code", "open", "\\N"]
                                       ]
                                   )

            it "prints a SELECT as TSV, the schema with its comments" $ \repo -> do
                _ <- succeeded =<< state bin repo ["init", "--notes", repo.notes]
                ( succeeded
                        =<< state bin repo ["sql", "SELECT 'a' || char(9) || 'b' AS x, NULL AS y"]
                    )
                    `shouldReturn` ["x\ty", "a\\tb\t\\N"]
                schema <-
                    succeeded
                        =<< state bin repo ["sql", "SELECT sql FROM sqlite_schema WHERE name = 'runs'"]
                schema `shouldSatisfy` any ("-- One row per run." `Text.isInfixOf`)

            it "refuses every write, and an ATTACH read-write leaves the log as it was" $ \repo -> do
                _ <- succeeded =<< state bin repo ["init", "--notes", repo.notes]
                let events =
                        SQLite.withConnection (storeOf repo) $ \c ->
                            SQLite.query_ c "SELECT * FROM events ORDER BY run_id, seq" ::
                                IO [[SQLite.SQLData]]
                before <- events
                refused <-
                    traverse
                        (\sql -> state bin repo ["sql", sql])
                        [ "INSERT INTO runs (id) VALUES ('x')"
                        , "UPDATE events SET data = '{}'"
                        , "DELETE FROM events"
                        , "ATTACH 'file:" <> storeOf repo <> "?mode=rw' AS w; DELETE FROM w.events"
                        , "PRAGMA query_only = 0"
                        , "VACUUM INTO '" <> repo.root <> "/copy.db'"
                        ]
                map (\ran -> (ran.code, take 1 ran.err)) refused
                    `shouldBe` replicate
                        6
                        ( 2
                        ,
                            [ "state sql: sql_not_read_only - state sql runs a SELECT only: no write, ATTACH, PRAGMA or WITH RECURSIVE"
                            ]
                        )
                events `shouldReturn` before

            it
                "shows a stopgap set in state sql, drops its row once unset, and keeps both lines"
                $ \repo -> do
                    _ <- succeeded =<< state bin repo ["init", "--notes", repo.notes]
                    run <- runOf bin repo
                    let stopgaps =
                            succeeded =<< state bin repo ["sql", "select key, value, reason from stopgaps"]
                    _ <-
                        succeeded
                            =<< state bin repo ["record", "stopgap", "a.b", "\"x\"", "--reason", "r"]
                    stopgaps `shouldReturn` ["key\tvalue\treason", "a.b\t\"x\"\tr"]
                    _ <-
                        succeeded
                            =<< state bin repo ["record", "stopgap", "a.b", "--unset", "--reason", "done"]
                    stopgaps `shouldReturn` ["key\tvalue\treason"]
                    lines' <- dumpOf bin repo run
                    length (filter ("stopgap_" `Text.isInfixOf`) lines') `shouldBe` 2

            it
                "finds a note, a question and an artifact by label: in state sql, show, and the packet's load lines"
                $ \repo -> do
                    _ <- succeeded =<< state bin repo ["init", "--notes", repo.notes]
                    run <- runOf bin repo
                    before <- length <$> dumpOf bin repo run
                    let at n = run <> ":" <> Text.pack (show (before + n))
                    writeFile (repo.work </> "doc.md") "v1\n"
                    for_
                        [
                            [ "note"
                            , "--topic"
                            , "design"
                            , "--label"
                            , "design"
                            , "--label"
                            , "Idea"
                            , "--tier"
                            , "useful"
                            , "one"
                            , "store"
                            ]
                        , ["ask", "--kind", "Design", "--label", "design", "which", "store?"]
                        , ["artifact", "doc.md", "--kind", "plan", "--label", "code", "--tier", "core"]
                        , ["note", "--topic", "live", "--tier", "useful", "no", "label"]
                        ]
                        (succeeded <=< state bin repo)
                    noted <-
                        succeeded
                            =<< state
                                bin
                                repo
                                [ "sql"
                                , "select n.text from notes n join labels l on l.run_id = n.run_id and l.event_seq = n.id where l.label = 'design'"
                                ]
                    shown <- succeeded =<< state bin repo ["show"]
                    packet <- succeeded =<< state bin repo ["resume"]
                    counts <-
                        traverse
                            ( \sql ->
                                subtract 1 . length <$> (succeeded =<< state bin repo ["sql", Text.unpack sql])
                            )
                            ( mapMaybe
                                sqlLoaded
                                ( takeWhile
                                    ("  load: " `Text.isPrefixOf`)
                                    (drop 1 (dropWhile (not . ("labels: " `Text.isPrefixOf`)) packet))
                                )
                            )
                    ( noted
                        , takeWhile ("  " `Text.isPrefixOf`) (drop 1 (dropWhile (/= "labels:") shown))
                        , filter ("labels: " `Text.isPrefixOf`) packet
                        , counts
                        )
                        `shouldBe` ( ["text", "one store"]
                                   , ["  Idea: " <> at 1, "  code: " <> at 4, "  design: " <> at 1 <> ", " <> at 2]
                                   ,
                                       [ "labels: Idea 1 (last "
                                            <> at 1
                                            <> "), code 1 (last "
                                            <> at 4
                                            <> "), design 2 (last "
                                            <> at 2
                                            <> ")"
                                       ]
                                   , [1, 1, 2]
                                   )

        describe "tiers on notes and artifacts" $ do
            it
                "refuses a note with no tier and logs nothing; each fix logs it at its tier, a retier moves one, as state sql shows"
                $ \repo -> do
                    run <- goalRun bin repo
                    before <- dumpOf bin repo run
                    refused <- state bin repo ["note", "--topic", "traps", "it's \"cold\""]
                    unlogged <- dumpOf bin repo run
                    let fixes = mapMaybe (Text.stripPrefix "fix: ") refused.err
                        first = Text.pack (show (length before + 1))
                        tiers =
                            succeeded
                                =<< state
                                    bin
                                    repo
                                    ["sql", "select tier from notes where text = 'it''s \"cold\"' order by id"]
                    for_ fixes (succeeded <=< shellLine bin repo)
                    logged <- tiers
                    _ <-
                        succeeded =<< state bin repo ["retier", Text.unpack first, "--tier", "archive"]
                    moved <- tiers
                    (refused.code, unlogged == before, logged, moved)
                        `shouldBe` ( 2
                                   , True
                                   , ["tier", "core", "useful", "archive"]
                                   , ["tier", "archive", "useful", "archive"]
                                   )

            it
                "logs a plan.done's plan as core, and a handover's re-snapshot of it at its tier, with no --tier"
                $ \repo -> do
                    _ <- goalRun bin repo
                    _ <- driveOn bin repo (Record ["fuel.set", "balanced"] : throughDerisk)
                    plan <- writtenPlan repo
                    _ <- succeeded =<< state bin repo ["record", "plan.done", plan]
                    writeFile plan "a newer plan"
                    _ <-
                        succeeded
                            =<< state
                                bin
                                repo
                                contextHandover
                    tiers <-
                        succeeded
                            =<< state bin repo ["sql", "select kind, tier from artifacts order by id"]
                    tiers `shouldBe` ["kind\ttier", "plan\tcore", "plan\tcore"]

        describe "audit" $ do
            it "puts every ruling of a child run in show and in its hand-back" $ \repo -> do
                parent <- tenXAtFanOut bin repo
                w1 <- worktree repo "w1"
                child <- childRun bin w1 parent "child" "t1"
                qid <- askedQid bin w1 "Pick" ["which", "lib?"]
                let ruling = "Ruling " <> qid <> " Pick: zod - already used - none"
                _ <-
                    succeeded
                        =<< state
                            bin
                            w1
                            [ "rule"
                            , Text.unpack qid
                            , "--answer"
                            , "zod"
                            , "--why"
                            , "already used"
                            , "--cost"
                            , "none"
                            ]
                shown <- succeeded =<< state bin w1 ["show"]
                shown `shouldContain` ["rulings:", "  " <> ruling]
                forwarded <-
                    succeeded =<< state bin w1 ["ask", "--kind", "Design", "which", "store?"]
                forwarded `shouldContain` [ruling]
                stopped <- succeeded =<< state bin w1 ["stop", "failed", "no", "access"]
                stopped
                    `shouldBe` ["stopped", "HANDBACK FAILED no access", "Run: " <> child, ruling]

            it
                "lists a child's IMPORTANT ruling first, and merges its task like any other"
                $ \repo -> do
                    parent <- tenXAtFanOut bin repo
                    _ <- succeeded =<< state bin repo ["record", "spawning", "t1"]
                    w1 <- worktree repo "w1"
                    child <- childRun bin w1 parent "child" "t1"
                    routine <- askedQid bin w1 "Pick" ["which", "lib?"]
                    important <- askedQid bin w1 "Pick" ["which", "store?"]
                    for_
                        [
                            [ "rule"
                            , Text.unpack routine
                            , "--answer"
                            , "zod"
                            , "--why"
                            , "already used"
                            , "--cost"
                            , "none"
                            ]
                        ,
                            [ "rule"
                            , Text.unpack important
                            , "--important"
                            , "--answer"
                            , "sqlite"
                            , "--why"
                            , "one file"
                            , "--cost"
                            , "a migration"
                            ]
                        ]
                        (succeeded <=< state bin w1)
                    shown <- succeeded =<< state bin w1 ["show"]
                    let rulings = takeWhile ("  " `Text.isPrefixOf`) (drop 1 (dropWhile (/= "rulings:") shown))
                    _ <-
                        succeeded
                            =<< stateIn
                                bin
                                repo
                                ( Text.unpack
                                    (Text.unlines (["READY " <> prUrl, "Run: " <> child] <> map Text.strip rulings))
                                )
                                ["handback", "engineer"]
                    _ <-
                        succeeded =<< state bin repo ["record", "task", "t1", "merged", prUrlString]
                    rulings
                        `shouldBe` [ "  Ruling IMPORTANT " <> important <> " Pick: sqlite - one file - a migration"
                                   , "  Ruling " <> routine <> " Pick: zod - already used - none"
                                   ]

        describe "an engineer's slices" $ do
            it
                "plans slices at any step, logs a spawn recorded twice once, and refuses a cycle with a fix"
                $ \repo -> do
                    _ <- startedRun bin repo
                    for_
                        [ ["slice", "add", "s1", "Build", "the", "parser"]
                        , ["slice", "add", "s2", "--after", "s1", "Wire", "it", "in"]
                        , ["slice", "spawned", "s1"]
                        ]
                        (succeeded <=< state bin repo)
                    again <- succeeded =<< state bin repo ["slice", "spawned", "s1"]
                    fix <- fixOf bin repo ["slice", "change", "s1", "--after", "s2"]
                    followed bin fix repo ["slice", "change", "s1", "--after", "none"]
                    _ <- succeeded =<< state bin repo ["slice", "merged", "s1", replicate 40 'a']
                    types <- loggedTypes bin repo
                    (again, fix, filter ("slice_" `Text.isPrefixOf`) types)
                        `shouldBe` ( ["slice s1 spawned v1 already: nothing written", "next: state next"]
                                   , "state slice change s1 --after none  # so it waits on no slice of the cycle"
                                   , ["slice_added", "slice_added", "slice_spawned", "slice_changed", "slice_merged"]
                                   )

            it "refuses to drop a running slice until its stop is recorded" $ \repo -> do
                _ <- startedRun bin repo
                for_
                    [["slice", "add", "s1", "Build", "it"], ["slice", "spawned", "s1"]]
                    (succeeded <=< state bin repo)
                fix <- fixOf bin repo ["slice", "drop", "s1"]
                fix
                    `shouldBe` "state slice stopped s1 && state slice drop s1  # once its worker is stopped"
                followed bin fix repo ["slice", "stopped", "s1"]
                followed bin fix repo ["slice", "drop", "s1"]

        describe "a run's requirements" $
            it "stores each edit at schema version 1 and prints the live ones by id" $ \repo -> do
                _ <- startedRun bin repo
                for_
                    [ ["requirement", "add", "--source", "plan", "One"]
                    , ["requirement", "add", "--source", "security", "Two"]
                    , ["requirement", "change", "R1", "One", "again"]
                    , ["requirement", "drop", "R2"]
                    , ["requirement", "add", "--source", "decision", "Three"]
                    ]
                    (succeeded <=< state bin repo)
                file <- succeeded =<< state bin repo ["requirements"]
                rows <- dumped bin repo
                ( file
                    , [ (kind, column "schema_version" row)
                      | row <- rows
                      , Just (String kind) <- [column "type" row]
                      , "requirement_" `Text.isPrefixOf` kind
                      ]
                    )
                    `shouldBe` ( ["- R1 (v2): One again", "- R3 (v1): Three"]
                               , map
                                    (,Just (Number 1))
                                    [ "requirement_added"
                                    , "requirement_added"
                                    , "requirement_changed"
                                    , "requirement_dropped"
                                    , "requirement_added"
                                    ]
                               )

        describe "the 10x" $ do
            it
                "rules one child's question, forwards the other's Security question, and resumes both"
                $ \repo -> do
                    parent <- tenXAtFanOut bin repo
                    w1 <- worktree repo "w1"
                    w2 <- worktree repo "w2"
                    c1 <- childRun bin w1 parent "n1" "t1"
                    c2 <- childRun bin w2 parent "n2" "t2"
                    q1 <- Text.unpack <$> askedQid bin w1 "Design" ["which", "store?"]
                    q2 <- Text.unpack <$> askedQid bin w2 "Security" ["token", "in", "env?"]
                    _ <-
                        succeeded
                            =<< state
                                bin
                                repo
                                ["rule", q1, "--answer", "postgres", "--why", "already used", "--cost", "none"]
                    unfounded <-
                        state
                            bin
                            repo
                            ["rule", q2, "--answer", "yes", "--why", "fine", "--cost", "none"]
                    unfounded.code `shouldBe` 2
                    _ <- succeeded =<< state bin repo ["forward", q2]
                    first <- succeeded =<< state bin repo ["next"]
                    take 1 first
                        `shouldBe` [ "RESUME "
                                        <> c1
                                        <> " with the answer to "
                                        <> Text.pack q1
                                        <> ": postgres"
                                        <> resumeTail c1
                                   ]
                    _ <- succeeded =<< state bin repo ["record", "resumed", Text.unpack c1]
                    userHolds <- succeeded =<< state bin repo ["next"]
                    map
                        (("ASK Security " <> Text.pack q2 <> ": token in env? - ") `Text.isPrefixOf`)
                        (take 1 userHolds)
                        `shouldBe` [True]
                    _ <- succeeded =<< state bin repo ["answer", q2, "use", "a", "vault"]
                    second <- succeeded =<< state bin repo ["next"]
                    take 1 second
                        `shouldBe` [ "RESUME "
                                        <> c2
                                        <> " with the answer to "
                                        <> Text.pack q2
                                        <> ": use a vault"
                                        <> resumeTail c2
                                   ]
                    _ <- succeeded =<< state bin repo ["record", "resumed", Text.unpack c2]
                    twice <- state bin repo ["record", "resumed", Text.unpack c2]
                    twice.code `shouldBe` 2
                    -- Each answer was written down to the child that asked it.
                    shown1 <- succeeded =<< state bin w1 ["show"]
                    shown2 <- succeeded =<< state bin w2 ["show"]
                    shown1
                        `shouldSatisfy` mentions (Text.pack q1 <> " Design: which store? - postgres")
                    shown2
                        `shouldSatisfy` mentions (Text.pack q2 <> " Security: token in env? - use a vault")
                    -- The child's own answer, the same, adds nothing; another is refused.
                    _ <-
                        succeeded
                            =<< state bin w1 ["answer", q1, "postgres", "--by", Text.unpack parent]
                    other <- state bin w1 ["answer", q1, "sqlite", "--by", Text.unpack parent]
                    other.code `shouldBe` 2
                    relay bin repo ["HANDBACK READY " <> prUrl, "Run: " <> c1]
                    third <- succeeded =<< state bin repo ["next"]
                    take 1 third
                        `shouldBe` ["AWAIT children: tasks t2 - end your turn; each hand-back wakes you"]

            it
                "runs a parked task again once its child is resumed, and takes that child's hand-back"
                $ \repo -> do
                    parent <- startedIn bin repo ["--notes", repo.notes, "--flow", "10x"]
                    -- The only task: parked, it would settle the fan-out.
                    for_
                        (brokenDownTo [plainTask "t1" []] <> [["record", "spawning", "t1"]])
                        (succeeded <=< state bin repo)
                    w1 <- worktree repo "w1"
                    c1 <- childRun bin w1 parent "n1" "t1"
                    for_
                        [ ["record", "task", "t1", "parked", "its", "agent", "is", "lost"]
                        , ["record", "resumed", Text.unpack c1]
                        ]
                        (succeeded <=< state bin repo)
                    -- Parking settled the fan-out; the resume reopened it, to await its child.
                    awaited <- succeeded =<< state bin repo ["next"]
                    take 1 awaited
                        `shouldBe` ["AWAIT children: tasks t1 - end your turn; each hand-back wakes you"]
                    relay bin repo ["HANDBACK READY " <> prUrl, "Run: " <> c1]

            it "writes every ruling down to a child that asked two questions" $ \repo -> do
                parent <- tenXAtFanOut bin repo
                w1 <- worktree repo "w1"
                c1 <- childRun bin w1 parent "n1" "t1"
                q1 <- askedQid bin w1 "Design" ["which", "store?"]
                q2 <- askedQid bin w1 "Design" ["which", "queue?"]
                for_ [(q1, "postgres"), (q2, "kafka")] $ \(qid, answer) ->
                    succeeded
                        =<< state
                            bin
                            repo
                            ["rule", Text.unpack qid, "--answer", answer, "--why", "fine", "--cost", "none"]
                shown <- succeeded =<< state bin w1 ["show"]
                resumed <- succeeded =<< state bin repo ["next"]
                map
                    (`mentions` shown)
                    [ q1 <> " Design: which store? - postgres"
                    , q2 <> " Design: which queue? - kafka"
                    ]
                    `shouldBe` [True, True]
                -- Resumed once, with its latest question's answer: the earlier one is in its log.
                take 1 resumed
                    `shouldBe` ["RESUME " <> c1 <> " with the answer to " <> q2 <> ": kafka" <> resumeTail c1]

            it "asks the user its own breakdown Confirm, and refuses to rule on it" $ \repo -> do
                _ <- startedIn bin repo ["--notes", repo.notes, "--flow", "10x"]
                for_
                    [["override", "confirm", "the", "plan", "is", "written"]]
                    (succeeded <=< state bin repo)
                asked <-
                    succeeded
                        =<< state bin repo ["ask", "--kind", "Confirm", "start", "the", "breakdown?"]
                asked `shouldSatisfy` mentions "ASK user"
                ruled <-
                    state
                        bin
                        repo
                        [ "rule"
                        , Text.unpack (Text.drop (Text.length "asked ") (Text.concat (take 1 asked)))
                        , "--answer"
                        , "yes"
                        , "--why"
                        , "fits"
                        , "--cost"
                        , "none"
                        ]
                ruled.code `shouldBe` 2

            it "rules a child's task-plan Confirm" $ \repo -> do
                parent <- tenXAtFanOut bin repo
                w1 <- worktree repo "w1"
                c1 <- childRun bin w1 parent "n1" "t1"
                qid <- askedQid bin w1 "Confirm" ["the", "plan", "holds?"]
                _ <-
                    succeeded
                        =<< state
                            bin
                            repo
                            [ "rule"
                            , Text.unpack qid
                            , "--answer"
                            , "confirmed"
                            , "--why"
                            , "fits t1"
                            , "--cost"
                            , "none"
                            ]
                resume <- succeeded =<< state bin repo ["next"]
                take 1 resume
                    `shouldBe` [ "RESUME "
                                    <> c1
                                    <> " with the answer to "
                                    <> qid
                                    <> ": confirmed"
                                    <> resumeTail c1
                               ]

            it "refuses a task added with no base, naming the option" $ \repo -> do
                _ <- tenXAtFanOut bin repo
                baseless <-
                    state
                        bin
                        repo
                        ["task", "add", "fix", "Fix", "--branch", "fix", "--fuel", "balanced"]
                (baseless.code, baseless.err) `shouldSatisfy` \(code, err) -> code == 2 && mentions "--base" err

            it
                "breaks down by a task add each, then changes and drops a task, and show prints the plan"
                $ \repo -> do
                    run <- tenXAtFanOut bin repo
                    for_
                        [
                            [ "task"
                            , "change"
                            , "t2"
                            , "--title"
                            , "Task two"
                            , "--after"
                            , "none"
                            , "--qa"
                            , "yes"
                            ]
                        , taskAdd (plainTask "t3" ["t2"])
                        , ["task", "drop", "t1"]
                        ]
                        (succeeded <=< state bin repo)
                    shown <- succeeded =<< state bin repo ["show"]
                    resumed <- succeeded =<< state bin repo ["resume"]
                    brief <- succeeded =<< state bin repo ["brief", "engineer", "--task", "t2"]
                    events <-
                        eventsOf
                            ["task_added", "task_changed", "task_dropped", "breakdown.done"]
                            repo
                            run
                    ( filter ("task t" `Text.isInfixOf`) shown
                        , [ Text.words line
                          | line <- resumed
                          , any (`Text.isPrefixOf` Text.strip line) ["t1 ", "t2 ", "t3 "]
                          ]
                        , take 2 brief
                        , map fst events
                        )
                        `shouldBe` ( ["task t2: not started, tries 0", "task t3: not started, tries 0"]
                                   ,
                                       [ ["t2", "planned", "no", "on_default", "-", "-", "-"]
                                       , ["t3", "planned", "no", "on_default", "-", "-", "-", "after", "t2"]
                                       ]
                                   , ["Task: t2", "Title: Task two"]
                                   ,
                                       [ "task_added"
                                       , "task_added"
                                       , "breakdown.done"
                                       , "task_changed"
                                       , "task_added"
                                       , "task_dropped"
                                       ]
                                   )

            it "adds a task mid-run and spawns it" $ \repo -> do
                _ <- tenXAtFanOut bin repo
                _ <- succeeded =<< state bin repo (taskAdd (plainTask "fix" []))
                _ <- succeeded =<< state bin repo ["record", "spawning", "t1"]
                spawn <- succeeded =<< state bin repo ["next"]
                take 1 spawn `shouldBe` ["SPAWN engineer --task fix background: yes"]

            it
                "spawns a task once: next waits on it from the recorded spawn, before the child starts"
                $ \repo -> do
                    _ <- tenXAtFanOut bin repo
                    spawn <- succeeded =<< state bin repo ["next"]
                    take 1 spawn `shouldBe` ["SPAWN engineer --task t1 background: yes"]
                    _ <- succeeded =<< state bin repo ["record", "spawning", "t1"]
                    waits <- succeeded =<< state bin repo ["next"]
                    take 1 waits
                        `shouldBe` ["AWAIT children: tasks t1 - end your turn; each hand-back wakes you"]
                    twice <- state bin repo ["record", "spawning", "t1"]
                    twice.code `shouldBe` 2

            it
                "records a child's stop in its run once, a repeated next adding nothing, and triages it"
                $ \repo -> do
                    parent <- tenXAtFanOut bin repo
                    w1 <- worktree repo "w1"
                    c1 <- childRun bin w1 parent "n1" "t1"
                    _ <- succeeded =<< state bin w1 ["stop", "failed", "no", "access"]
                    once <- logLines bin repo
                    _ <- succeeded =<< state bin w1 ["next"]
                    again <- logLines bin repo
                    triage <- succeeded =<< state bin repo ["next"]
                    again `shouldBe` once
                    take 1 triage
                        `shouldBe` [ "RUN state retry t1 --why <why> | state retry t1 --reopen --why <why> | state ask --kind <kind> --from "
                                        <> c1
                                        <> " <question> - triage: FAILED no access"
                                   ]

            it
                "leaves a child's recorded hand-back be once its parent moved past the fan-out"
                $ \repo -> do
                    parent <- tenXAtFanOut bin repo
                    writeFile repo.prJson (pullRequest True "OPEN")
                    w1 <- worktree repo "w1"
                    _ <- childRun bin w1 parent "n1" "t1"
                    for_
                        [ ["override", "await_ci", "the", "test", "starts", "here"]
                        , ["record", "await_ci.green"]
                        , ["record", "ready.done", prUrlString]
                        , ["record", "gaps.done"]
                        ]
                        (succeeded <=< state bin w1)
                    _ <- succeeded =<< state bin w1 ["next"]
                    _ <-
                        succeeded
                            =<< state bin repo ["record", "task", "t2", "parked", "out", "of", "scope"]
                    _ <- succeeded =<< state bin repo ["next"]
                    once <- logLines bin repo
                    again <- succeeded =<< state bin w1 ["next"]
                    after <- logLines bin repo
                    (after, filter (Text.isPrefixOf "parent: ") again) `shouldBe` (once, [])

            it
                "tells a child its parent off the fan-out refused its hand-back, and the parent's next names it back there"
                $ \repo -> do
                    parent <- tenXAtFanOut bin repo
                    writeFile repo.prJson (pullRequest True "OPEN")
                    w1 <- worktree repo "w1"
                    c1 <- childRun bin w1 parent "n1" "t1"
                    for_
                        [ ["override", "await_ci", "the", "test", "starts", "here"]
                        , ["record", "await_ci.green"]
                        , ["record", "ready.done", prUrlString]
                        , ["record", "gaps.done"]
                        ]
                        (succeeded <=< state bin w1)
                    _ <-
                        succeeded
                            =<< state
                                bin
                                repo
                                ["override", "breakdown", "the", "test", "leaves", "the", "fan-out"]
                    refused <- succeeded =<< state bin w1 ["next"]
                    _ <-
                        succeeded =<< state bin repo ["override", "engineers", "the", "test", "returns"]
                    named <- succeeded =<< state bin repo ["next"]
                    refused `shouldSatisfy` mentions "parent: "
                    take 1 named `shouldBe` ["RUN state handback engineer"]
                    named
                        `shouldContain` [ "    state handback engineer - child "
                                            <> c1
                                            <> " ended, its hand-back unrecorded: pipe it in"
                                        ]

            it "triages a child's stop before it retries the task" $ \repo -> do
                parent <- tenXAtFanOut bin repo
                w1 <- worktree repo "w1"
                c1 <- childRun bin w1 parent "n1" "t1"
                relay bin repo ["HANDBACK BLOCKED no access to the registry", "Run: " <> c1]
                triage <- succeeded =<< state bin repo ["next"]
                take 1 triage
                    `shouldBe` [ "RUN state retry t1 --why <why> | state retry t1 --reopen --why <why> | state ask --kind <kind> --from "
                                    <> c1
                                    <> " <question> - triage: BLOCKED no access to the registry"
                               ]
                qid <-
                    askedQid
                        bin
                        repo
                        "Stuck"
                        ["--from", Text.unpack c1, "retry", "with", "a", "token?"]
                _ <-
                    succeeded
                        =<< state
                            bin
                            repo
                            [ "rule"
                            , Text.unpack qid
                            , "--answer"
                            , "retry"
                            , "--why"
                            , "first try"
                            , "--cost"
                            , "one try"
                            ]
                retry <- succeeded =<< state bin repo ["next"]
                take 1 retry `shouldBe` ["SPAWN engineer --task t1 background: yes"]

            it
                "offers a child's Stuck question no forward to the user once the plan is confirmed, and refuses one"
                $ \repo -> do
                    parent <- startedIn bin repo ["--notes", repo.notes, "--flow", "10x"]
                    for_
                        ( ["override", "confirm", "the", "plan", "is", "written"]
                            : ["record", "confirm.confirmed"]
                            : drop 1 (brokenDownTo [plainTask "t1" []])
                        )
                        (succeeded <=< state bin repo)
                    w1 <- worktree repo "w1"
                    c1 <- childRun bin w1 parent "n1" "t1"
                    relay bin repo ["HANDBACK BLOCKED no access to the registry", "Run: " <> c1]
                    qid <- askedQid bin repo "Stuck" ["--from", Text.unpack c1, "retry?"]
                    triage <- succeeded =<< state bin repo ["next"]
                    forward <- state bin repo ["forward", Text.unpack qid]
                    take 1 triage
                        `shouldBe` [ "RUN state rule "
                                        <> qid
                                        <> " --answer <answer> --why <why> --cost <cost> - Stuck "
                                        <> qid
                                        <> ": retry?"
                                   ]
                    (forward.code, take 1 forward.err)
                        `shouldBe` ( 2
                                   ,
                                       [ "state forward: a forward of Stuck to the user - the plan is confirmed: this run rules on it, the user reviews the PR"
                                       ]
                                   )

            it "retries a stopped child's task under a fresh notes dir, once" $ \repo -> do
                parent <- startedIn bin repo ["--notes", repo.notes, "--flow", "10x"]
                for_
                    (brokenDownTo [(plainTask "t1" []) {repo = Just (Event.Repo "o" "r")}])
                    (succeeded <=< state bin repo)
                first <- succeeded =<< state bin repo ["brief", "engineer", "--task", "t1"]
                w1 <- worktree repo "w1"
                c1 <- childRun bin w1 parent "n1" "t1"
                relay bin repo ["HANDBACK BLOCKED no access to the registry", "Run: " <> c1]
                retry <-
                    succeeded =<< state bin repo ["retry", "t1", "--why", "the token is set now"]
                spawn <- succeeded =<< state bin repo ["next"]
                w2 <- worktree repo "w2"
                c2 <- childRun bin w2 parent "n2" "t1"
                relay bin repo ["HANDBACK BLOCKED no access still", "Run: " <> c2]
                capped <- state bin repo ["retry", "t1", "--why", "once more"]
                triage <- succeeded =<< state bin repo ["next"]
                first
                    `shouldSatisfy` mentions ("state init --notes /tmp/engineer-o-r-t1/ --parent " <> parent)
                retry
                    `shouldSatisfy` mentions ("state init --notes /tmp/engineer-o-r-t1-t2/ --parent " <> parent)
                take 1 spawn `shouldBe` ["SPAWN engineer --task t1 background: yes"]
                (capped.code, take 1 capped.err)
                    `shouldBe` ( 2
                               ,
                                   [ "state retry: task t1 - 2 tries (children and reopens), its one retry is spent"
                                   ]
                               )
                take 1 triage
                    `shouldBe` [ "RUN state ask --kind <kind> --from "
                                    <> c2
                                    <> " <question> - triage: BLOCKED no access still"
                               ]

            it
                "reopens each stopped child of a stopped and reopened lead once, under its id"
                $ \repo -> do
                    (parent, children) <-
                        stoppedChildren bin hookBin repo ["k3", "k8", "p3", "p4", "p6", "p8", "p9"]
                    reopened <- for children $ \child ->
                        succeeded =<< state bin repo (reopenOf child.task)
                    childRows <- for children $ \child -> dumpOf bin child.at child.run
                    lead <- dumpOf bin repo parent
                    next <- succeeded =<< state bin repo ["next"]
                    ( [ mentions ("state init --resume " <> child.run) out
                        | (child, out) <- zip children reopened
                        ]
                        , map (length . filter ("\"reopened\"" `Text.isInfixOf`)) childRows
                        , [ child.run
                          | child <- children
                          , any
                                (\row -> "\"resumed\"" `Text.isInfixOf` row && child.run `Text.isInfixOf` row)
                                lead
                          ]
                        , take 1 next
                        )
                        `shouldBe` ( map (const True) children
                                   , map (const 1) children
                                   , map (.run) children
                                   , take
                                        1
                                        [ "RESUME "
                                            <> child.run
                                            <> " reopened: a fresh engineer with its spawn prompt"
                                            <> resumeTail child.run
                                        | child <- children
                                        ]
                                   )

            it
                "rejoins a reopened child where it stopped, and refuses it a second reopen of its own"
                $ \repo -> do
                    (_, [child]) <- stoppedChildren bin hookBin repo ["k3"]
                    _ <- succeeded =<< state bin repo (reopenOf child.task)
                    rejoined <-
                        succeeded =<< state bin child.at ["init", "--resume", Text.unpack child.run]
                    next <- succeeded =<< state bin child.at ["next"]
                    again <-
                        state
                            bin
                            child.at
                            ["init", "--resume", Text.unpack child.run, "--reopen", "once more"]
                    (again.code, drop 1 again.err, take 1 rejoined, next)
                        `shouldBe` ( 2
                                   , ["fix: state init --resume " <> child.run]
                                   , ["resumed " <> child.run]
                                   , child.going
                                   )

            it "holds a reopen run again: it writes nothing and prints the brief" $ \repo -> do
                (_, [child]) <- stoppedChildren bin hookBin repo ["k3"]
                _ <- succeeded =<< state bin repo (reopenOf child.task)
                lead <- logLines bin repo
                own <- length <$> dumpOf bin child.at child.run
                again <- succeeded =<< state bin repo (reopenOf child.task)
                after <-
                    (,) <$> logLines bin repo <*> (length <$> dumpOf bin child.at child.run)
                (mentions ("state init --resume " <> child.run) again, after)
                    `shouldBe` (True, (lead, own))

            it
                "holds a reopen run again after the lead recorded the child resumed: it prints the child's rejoin"
                $ \repo -> do
                    (_, [child]) <- stoppedChildren bin hookBin repo ["k3"]
                    _ <- succeeded =<< state bin repo (reopenOf child.task)
                    _ <- succeeded =<< state bin repo ["record", "resumed", Text.unpack child.run]
                    lead <- logLines bin repo
                    again <- succeeded =<< state bin repo (reopenOf child.task)
                    after <- logLines bin repo
                    ( mentions ("state init --resume " <> child.run) again
                        , mentions "state init --notes" again
                        , after
                        )
                        `shouldBe` (True, False, lead)

            it
                "reopens a stopped child whose stop the lead asked as Stuck first, as record resumed's fix says"
                $ \repo -> do
                    (_, [child]) <- stoppedChildren bin hookBin repo ["k3"]
                    _ <- askedQid bin repo "Stuck" ["--from", Text.unpack child.run, "reopen?"]
                    fix <- fixOf bin repo ["record", "resumed", Text.unpack child.run]
                    reopened <- succeeded =<< state bin repo (reopenOf child.task)
                    own <- dumpOf bin child.at child.run
                    ( fix
                        , mentions ("state init --resume " <> child.run) reopened
                        , length (filter ("\"reopened\"" `Text.isInfixOf`) own)
                        )
                        `shouldBe` ("state retry k3 --reopen --why <why>", True, 1)

            it "refuses a second reopen once the task's one retry is spent" $ \repo -> do
                (_, [child]) <- stoppedChildren bin hookBin repo ["k3"]
                _ <- succeeded =<< state bin repo (reopenOf child.task)
                _ <-
                    succeeded =<< state bin child.at ["init", "--resume", Text.unpack child.run]
                _ <- succeeded =<< state bin child.at ["stop", "replan", "still", "wrong"]
                capped <- state bin repo (reopenOf child.task)
                (capped.code, take 1 capped.err)
                    `shouldBe` ( 2
                               ,
                                   [ "state retry: task k3 - 2 tries (children and reopens), its one retry is spent"
                                   ]
                               )

            it "refuses a retry of a task with no stopped child to triage" $ \repo -> do
                _ <- childAtWork bin repo
                refused <- state bin repo ["retry", "t1", "--why", "a guess"]
                (refused.code, refused.err)
                    `shouldBe` ( 2
                               ,
                                   [ "state retry: task t1 - no stopped child of it awaits triage"
                                   , "fix: state next"
                                   ]
                               )

            it "lists, after a crash, the child still running and the question pending" $ \repo -> do
                parent <- tenXAtFanOut bin repo
                w1 <- worktree repo "w1"
                w2 <- worktree repo "w2"
                c1 <- childRun bin w1 parent "n1" "t1"
                c2 <- childRun bin w2 parent "n2" "t2"
                qid <- askedQid bin w2 "Design" ["which", "store?"]
                advice <- succeeded =<< state bin repo ["next"]
                qid `shouldSatisfy` ((c2 <> ":") `Text.isPrefixOf`)
                take 1 advice `shouldSatisfy` mentions ("state rule " <> qid)
                advice `shouldContain` ["  task t1: child " <> c1 <> " running, tries 1"]

            it
                "awaits CI a child hands back, then leaves the fan-out once the child is ready"
                $ \repo -> do
                    parent <- tenXAtFanOut bin repo
                    writeFile repo.prJson (pullRequest True "OPEN")
                    w1 <- worktree repo "w1"
                    _ <- childRun bin w1 parent "n1" "t1"
                    for_
                        [["override", "await_ci", "the", "test", "starts", "here"]]
                        (succeeded <=< state bin w1)
                    _ <- succeeded =<< state bin w1 ["next"]
                    _ <-
                        succeeded
                            =<< state bin repo ["record", "task", "t2", "parked", "out", "of", "scope"]
                    awaiting <- succeeded =<< state bin repo ["next"]
                    take 1 awaiting
                        `shouldBe` [ciAwaited]
                    for_ [["await_ci.green"], ["ready.done", prUrlString], ["gaps.done"]] $ \argv ->
                        succeeded =<< state bin w1 ("record" : argv)
                    _ <- succeeded =<< state bin w1 ["next"]
                    left <- succeeded =<< state bin repo ["next"]
                    recorded left `shouldBe` []
                    left `shouldSatisfy` mentions "AWAIT merge tasks t1"
                    left
                        `shouldSatisfy` mentions
                            "An epic child merges once reviewed and green, with no approval wait"
                    early <- state bin repo ["record", "merge.done", prUrlString]
                    early.code `shouldBe` 2
                    _ <-
                        succeeded =<< state bin repo ["record", "task", "t1", "merged", prUrlString]
                    done <- succeeded =<< state bin repo ["next"]
                    take 1 done `shouldBe` ["RUN one option below"]
                    done
                        `shouldContain` [ "  options:"
                                        , "    state record merge.done " <> prUrl <> " - on to gaps"
                                        , "    state record merge.next_round - back to gather, the round loop's next round"
                                        ]

            it
                "awaits a finished task's CI after a fixer's push, and leaves the fan-out only once it is in review"
                $ \repo -> do
                    parent <- tenXAtFanOut bin repo
                    w1 <- worktree repo "w1"
                    c1 <- childRun bin w1 parent "n1" "t1"
                    _ <-
                        succeeded
                            =<< stateIn
                                bin
                                repo
                                (Text.unpack (Text.unlines ["READY " <> prUrl, "Run: " <> c1]))
                                ["handback", "engineer"]
                    for_
                        [ ["task", "t1", "ci", prUrlString]
                        , ["task", "t2", "parked", "out", "of", "scope"]
                        ]
                        (succeeded <=< state bin repo . ("record" :))
                    waits <- succeeded =<< state bin repo ["next"]
                    (recorded waits, take 1 waits)
                        `shouldBe` ( []
                                   , [ciAwaited]
                                   )
                    _ <-
                        succeeded =<< state bin repo ["record", "task", "t1", "review", prUrlString]
                    left <- succeeded =<< state bin repo ["next"]
                    recorded left `shouldBe` []

            it
                "prints a line per task it can act on: the resume first, then a free task's spawn"
                $ \repo -> do
                    parent <- tenXAtFanOut bin repo
                    _ <- succeeded =<< state bin repo (taskAdd (plainTask "fix" []))
                    w1 <- worktree repo "w1"
                    c1 <- childRun bin w1 parent "n1" "t1"
                    qid <- askedQid bin w1 "Confirm" ["the", "plan", "holds?"]
                    _ <-
                        succeeded
                            =<< state
                                bin
                                repo
                                [ "rule"
                                , Text.unpack qid
                                , "--answer"
                                , "confirmed"
                                , "--why"
                                , "fits t1"
                                , "--cost"
                                , "none"
                                ]
                    advice <- succeeded =<< state bin repo ["next"]
                    take 3 advice
                        `shouldBe` [ "RESUME "
                                        <> c1
                                        <> " with the answer to "
                                        <> qid
                                        <> ": confirmed"
                                        <> resumeTail c1
                                   , "SPAWN engineer --task fix background: yes"
                                   , "  at engineers: children at work"
                                   ]

            it "runs from init to done, its child through the engineer flow" $ \repo -> do
                parent <- startedIn bin repo ["--notes", repo.notes, "--flow", "10x"]
                plan <- writtenPlan repo
                for_
                    [ ["gather.enough"]
                    , ["gather/notes.done"]
                    , ["derisk.enough"]
                    , ["derisk/notes.done"]
                    , ["plan.done", plan]
                    , ["skip_refine.run"]
                    , ["simplify_plan.done"]
                    , ["generalize_plan.done"]
                    , ["standards_plan.done"]
                    , ["align_plan.done"]
                    , ["present.done"]
                    , ["confirm.confirmed"]
                    ]
                    (succeeded <=< state bin repo . ("record" :))
                for_
                    [taskAdd ((plainTask "t1" []) {fuel = Low}), ["record", "breakdown.done"]]
                    (succeeded <=< state bin repo)
                spawn <- succeeded =<< state bin repo ["next"]
                take 1 spawn `shouldBe` ["SPAWN engineer --task t1 background: yes"]
                w1 <- worktree repo "w1"
                _ <- childRun bin w1 parent "n1" "t1"
                -- The task's Fuel is the child's from init: it records none.
                child <- driveOn bin w1 (drop 1 trivialPath)
                child `shouldBe` drop 1 trivialTranscript
                merging <- succeeded =<< state bin repo ["next"]
                recorded merging `shouldBe` []
                for_
                    [ ["task", "t1", "merged", prUrlString]
                    , ["merge.done", prUrlString]
                    , ["gaps.done"]
                    ]
                    (succeeded <=< state bin repo . ("record" :))
                done <- succeeded =<< state bin repo ["next"]
                take 1 done `shouldBe` ["DONE " <> prUrl]

            it
                "keeps a round's PR open, loops back to gather with fresh budgets, and respawns the task"
                $ \repo -> do
                    parent <- startedIn bin repo ["--notes", repo.notes, "--flow", "10x"]
                    writeFile repo.prJson (pullRequest True "OPEN")
                    plan <- writtenPlan repo
                    let
                        -- Up to confirm, Max's fifty questions asked.
                        questioned =
                            [ ["gather.enough"]
                            , ["gather/notes.done"]
                            , ["derisk.enough"]
                            , ["derisk/notes.done"]
                            , ["plan.done", plan]
                            , ["skip_refine.run"]
                            , ["simplify_plan.done"]
                            , ["generalize_plan.done"]
                            , ["standards_plan.done"]
                            , ["align_plan.done"]
                            , ["present.done"]
                            ]
                                <> concat (replicate 50 [["confirm.questions"], ["present.done"]])
                        -- A round's task, under a fresh id each round.
                        brokenDownAs task =
                            [taskAdd (roundTask task prUrl), ["record", "breakdown.done"]]
                    for_
                        (questioned <> [["confirm.confirmed"]])
                        (succeeded <=< state bin repo . ("record" :))
                    for_ (brokenDownAs "t1") (succeeded <=< state bin repo)
                    w1 <- worktree repo "w1"
                    _ <- childRun bin w1 parent "n1" "t1"
                    for_
                        [["override", "ready", "the", "test", "starts", "here"]]
                        (succeeded <=< state bin w1)
                    skipped <- succeeded =<< state bin w1 ["next"]
                    recorded skipped `shouldBe` ["ready.skipped -> gaps"]
                    for_ [["record", "gaps.done"], ["next"]] (succeeded <=< state bin w1)
                    merging <- succeeded =<< state bin repo ["next"]
                    recorded merging `shouldBe` []
                    merging
                        `shouldSatisfy` mentions
                            "state record merge.next_round - back to gather, the round loop's next round"
                    for_
                        (["merge.next_round"] : questioned)
                        (succeeded <=< state bin repo . ("record" :))
                    spent <- state bin repo ["record", "confirm.questions"]
                    spent.code `shouldBe` 2
                    _ <- succeeded =<< state bin repo ["record", "confirm.confirmed"]
                    for_ (brokenDownAs "t1r2") (succeeded <=< state bin repo)
                    respawn <- succeeded =<< state bin repo ["next"]
                    take 1 respawn `shouldBe` ["SPAWN engineer --task t1r2 background: yes"]

            it
                "runs another round on a task in review: spawns it under a fresh notes dir, refused while its child runs, kept on READY"
                $ \repo -> do
                    parent <- startedIn bin repo ["--notes", repo.notes, "--flow", "10x"]
                    writeFile repo.prJson (pullRequest True "OPEN")
                    for_
                        (brokenDownTo [(plainTask "t1" []) {repo = Just (Event.Repo "o" "r")}])
                        (succeeded <=< state bin repo)
                    w1 <- worktree repo "w1"
                    _ <- childRun bin w1 parent "n1" "t1"
                    for_
                        [ ["override", "ready", "the", "test", "starts", "here"]
                        , ["record", "ready.done", prUrlString]
                        , ["record", "gaps.done"]
                        ]
                        (succeeded <=< state bin w1)
                    _ <- succeeded =<< state bin w1 ["next"]
                    inReview <- succeeded =<< state bin repo ["next"]
                    recorded inReview `shouldBe` []
                    notPr <-
                        state
                            bin
                            repo
                            ["record", "task", "t1", "round", "https://example.com/o/r/pull/1"]
                    notPr.code `shouldBe` 2
                    _ <- succeeded =<< state bin repo ["record", "task", "t1", "round", prUrlString]
                    spawn <- succeeded =<< state bin repo ["next"]
                    take 1 spawn `shouldBe` ["SPAWN engineer --task t1 background: yes"]
                    brief <- succeeded =<< state bin repo ["brief", "engineer", "--task", "t1"]
                    brief
                        `shouldSatisfy` mentions ("state init --notes /tmp/engineer-o-r-t1-r1/ --parent " <> parent)
                    w2 <- worktree repo "w2"
                    _ <- childRun bin w2 parent "n2" "t1"
                    running <- state bin repo ["record", "task", "t1", "round", prUrlString]
                    running.code `shouldBe` 2
                    for_
                        [["override", "ready", "the", "test", "starts", "here"]]
                        (succeeded <=< state bin w2)
                    skipped <- succeeded =<< state bin w2 ["next"]
                    recorded skipped `shouldBe` ["ready.skipped -> gaps"]
                    for_ [["record", "gaps.done"], ["next"]] (succeeded <=< state bin w2)
                    kept <- succeeded =<< state bin repo ["next"]
                    recorded kept `shouldBe` []
                    shown <- succeeded =<< state bin repo ["show"]
                    shown `shouldSatisfy` mentions ("PR kept " <> prUrl)

            it
                "keeps an epic and its tasks' base, head and delivery, and resume prints them in order"
                $ \repo -> do
                    parent <- startedIn bin repo ["--notes", repo.notes, "--flow", "10x"]
                    _ <-
                        succeeded
                            =<< state
                                bin
                                repo
                                ["epic", "open", "limits", "--repo", "o/r", "--branch", "epic/limits"]
                    _ <-
                        brokenDown
                            bin
                            repo
                            [ (plainTask "t1" []) {base = OnEpic (epicNamed "limits")}
                            , plainTask "t2" ["t1"]
                            ]
                    _ <- succeeded =<< state bin repo ["record", "spawning", "t1"]
                    w1 <- worktree repo "w1"
                    c1 <- childRun bin w1 parent "n1" "t1"
                    relay bin repo ["HANDBACK READY " <> prUrl, "Run: " <> c1]
                    head' <- Text.strip . Text.pack <$> gitOut w1 ["rev-parse", "HEAD"]
                    let epicPr = "https://github.com/o/r/pull/40"
                    for_
                        [ ["record", "task", "head", "t1", Text.unpack head']
                        , ["task", "change", "t2", "--base", "on_task:t1"]
                        , ["record", "task", "t1", "delivered", prUrlString]
                        , ["epic", "ready", "limits", "--pr", epicPr]
                        ]
                        (succeeded <=< state bin repo)
                    resumed <- succeeded =<< state bin repo ["resume"]
                    takeWhile
                        (not . Text.isPrefixOf "child runs:")
                        (dropWhile (/= "owed to the user:") resumed)
                        `shouldBe` [ "owed to the user:"
                                   , "  - merge epic limits (ready_for_review, " <> Text.pack epicPr <> ")"
                                   , "epics:"
                                   , "  limits o/r epic/limits ready_for_review " <> Text.pack epicPr
                                   , "tasks (breakdown " <> parent <> ":5, in breakdown order):"
                                   , "  id  status     at_work  base            pr                             head     child run"
                                   , "  t1  delivered  no       on_epic:limits  "
                                        <> prUrl
                                        <> "  "
                                        <> Text.take 7 head'
                                        <> "  "
                                        <> c1
                                   , "  t2  planned    no       on_task:t1      -                              -        -          after t1"
                                   ]

        {- The reviewer's probes p2, p3 and p10: a 10x re-plans with its
        children at work, and starts a next round. -}
        describe "a re-plan with children at work" $ do
            it
                "takes a live child's hand-back, a merge and a held wake off the fan-out, then keeps the old breakdown as history"
                $ \repo -> do
                    parent <- tenXAtFanOut bin repo
                    let pr n = "https://github.com/o/r/pull/" <> show (n :: Int)
                    for_
                        [["record", "task", "t1", "merged", pr 1], ["record", "spawning", "t2"]]
                        (succeeded <=< state bin repo)
                    w2 <- worktree repo "w2"
                    c2 <- childRun bin w2 parent "n2" "t2"
                    _ <-
                        succeeded
                            =<< state bin repo ["override", "plan", "the", "user", "reshaped", "it"]
                    relay bin repo ["HANDBACK READY " <> Text.pack (pr 2), "Run: " <> c2]
                    for_
                        [ ["record", "task", "t2", "merged", pr 2]
                        , ["record", "held", "t2", pr 3]
                        , ["override", "breakdown", "a", "next", "round"]
                        , taskAdd (plainTask "t3" [])
                        , ["record", "breakdown.done"]
                        ]
                        (succeeded <=< state bin repo)
                    spawns <- succeeded =<< state bin repo ["next"]
                    shown <- succeeded =<< state bin repo ["show"]
                    resumed <- succeeded =<< state bin repo ["resume"]
                    workers <- eventsOf ["worker_handed_back"] repo parent
                    -- The old breakdown's merged tasks are history: only the new one's task is sent.
                    ( take 1 spawns
                        , filter (\line -> any (`Text.isInfixOf` line) ["task t", "replaced:"]) shown
                        , [ Text.unwords (take 2 (Text.words line))
                          | line <- resumed
                          , any (`Text.isPrefixOf` Text.strip line) ["tasks (", "t1 ", "t2 ", "t3 "]
                          ]
                        , length workers
                        )
                        `shouldBe` ( ["SPAWN engineer --task t3 background: yes"]
                                   ,
                                       [ "task t3: not started, tries 0"
                                       , "breakdown 4, replaced:"
                                       , "  task t1: not started, PR merged " <> Text.pack (pr 1) <> ", tries 0"
                                       , "  task t2: child "
                                            <> c2
                                            <> " finished: "
                                            <> Text.pack (pr 2)
                                            <> ", PR merged "
                                            <> Text.pack (pr 2)
                                            <> ", tries 1, held "
                                            <> Text.pack (pr 3)
                                       ]
                                   ,
                                       [ "tasks (breakdown"
                                       , "t1 merged"
                                       , "t2 merged"
                                       , "tasks (breakdown"
                                       , "t3 planned"
                                       ]
                                   , 0
                                   )

            it
                "takes a child's question and another's stop while the 10x re-plans, and a new spawn there"
                $ \repo -> do
                    parent <- tenXAtFanOut bin repo
                    _ <- succeeded =<< state bin repo ["record", "spawning", "t1"]
                    w1 <- worktree repo "w1"
                    c1 <- childRun bin w1 parent "n1" "t1"
                    _ <- succeeded =<< state bin repo ["record", "spawning", "t2"]
                    w2 <- worktree repo "w2"
                    _ <- childRun bin w2 parent "n2" "t2"
                    _ <- succeeded =<< state bin repo ["override", "plan", "reshaping"]
                    q1 <- askedQid bin w1 "Design" ["A", "or", "B?"]
                    _ <- succeeded =<< state bin w2 ["stop", "failed", "broke"]
                    _ <-
                        succeeded
                            =<< state
                                bin
                                repo
                                ["rule", Text.unpack q1, "--answer", "A", "--why", "simpler", "--cost", "none"]
                    _ <- succeeded =<< state bin repo ["retry", "t2", "--why", "a fresh agent"]
                    w3 <- worktree repo "w3"
                    c3 <- childRun bin w3 parent "n3" "t2"
                    child <- succeeded =<< state bin w1 ["show"]
                    shown <- succeeded =<< state bin repo ["show"]
                    ( mentions (q1 <> " Design: A or B? - A") child
                        , filter ("task t" `Text.isInfixOf`) shown
                        )
                        `shouldBe` ( True
                                   ,
                                       [ "task t1: child " <> c1 <> " waits to resume, tries 1"
                                       , "task t2: child " <> c3 <> " running, tries 2"
                                       ]
                                   )

            it
                "refuses a relayed hand-back at the breakdown as the child's, takes it back at the engineers, then breaks down anew"
                $ \repo -> do
                    parent <- tenXAtFanOut bin repo
                    _ <- succeeded =<< state bin repo ["record", "spawning", "t1"]
                    w1 <- worktree repo "w1"
                    c1 <- childRun bin w1 parent "n1" "t1"
                    _ <- succeeded =<< state bin repo ["override", "breakdown", "re-plan"]
                    let failed = Text.unpack (Text.unlines ["FAILED it died", "Run: " <> c1])
                    refused <- stateIn bin repo failed ["handback", "engineer"]
                    refused.err
                        `shouldBe` [ "state handback: breakdown.handed_back - the run is at breakdown: a child's spawn and hand-back are taken at engineers or off the fan-out"
                                   , "fix: state override engineers \"<why>\"  # then run the child's command again"
                                   ]
                    followed
                        bin
                        (Text.unwords (drop 1 (concatMap Text.words (drop 1 refused.err))))
                        repo
                        ["override", "engineers", "back", "to", "the", "fan-out"]
                    _ <- succeeded =<< stateIn bin repo failed ["handback", "engineer"]
                    for_
                        [ ["override", "breakdown", "re-plan"]
                        , taskAdd (plainTask "t3" [])
                        , ["record", "breakdown.done"]
                        ]
                        (succeeded <=< state bin repo)
                    workers <- eventsOf ["worker_handed_back"] repo parent
                    length workers `shouldBe` 0

            -- The reviewer's probe p6: a stack reordered in place.
            it
                "restacks a task onto a later one once its deps change, a cycle refused with no write"
                $ \repo -> do
                    parent <- tenXAtFanOut bin repo
                    let onT2 = ["task", "change", "t1", "--base", "on_task:t2"]
                    -- t2 depends on t1: t1 on t2's branch would build on itself.
                    _ <- fixOf bin repo onT2
                    refusedOnce <- eventsOf ["task_changed"] repo parent
                    for_
                        [ ["task", "change", "t2", "--base", "on_default", "--after", "none"]
                        , onT2 <> ["--after", "t2,t2"]
                        ]
                        (succeeded <=< state bin repo)
                    changed <- eventsOf ["task_changed"] repo parent
                    spawns <- succeeded =<< state bin repo ["next"]
                    resumed <- succeeded =<< state bin repo ["resume"]
                    ( length refusedOnce
                        , length changed
                        , take 1 spawns
                        , [ Text.words line
                          | line <- resumed
                          , any (`Text.isPrefixOf` Text.strip line) ["t1 ", "t2 "]
                          ]
                        )
                        `shouldBe` ( 0
                                   , 2
                                   , ["SPAWN engineer --task t2 background: yes"]
                                   ,
                                       [ ["t1", "planned", "no", "on_task:t2", "-", "-", "-", "after", "t2"]
                                       , ["t2", "planned", "no", "on_default", "-", "-", "-"]
                                       ]
                                   )

        describe "a tree of runs: a 10x under a 10x, an engineer under that" $ do
            it "climbs a question to the top and writes its one answer down to every run" $ \repo -> do
                Tree {mid, midRun, grand, grandRun} <- treeOfRuns bin repo
                qid <- askedQid bin grand "Design" ["which", "store?"]
                let q = Text.unpack qid
                midAsked <- succeeded =<< state bin mid ["next"]
                _ <- succeeded =<< state bin mid ["forward", q]
                topAsked <- succeeded =<< state bin repo ["next"]
                _ <-
                    succeeded
                        =<< state
                            bin
                            repo
                            ["rule", q, "--answer", "postgres", "--why", "already used", "--cost", "none"]
                topResume <- succeeded =<< state bin repo ["next"]
                midResume <- succeeded =<< state bin mid ["next"]
                shown <-
                    traverse (succeeded <=< \run -> state bin run ["show"]) [repo, mid, grand]
                -- The grandchild's own answer, the same, is taken and changes nothing.
                _ <-
                    succeeded
                        =<< state bin grand ["answer", q, "postgres", "--by", Text.unpack midRun]
                again <- succeeded =<< state bin grand ["show"]
                qid `shouldSatisfy` ((grandRun <> ":") `Text.isPrefixOf`)
                take 1 midAsked `shouldSatisfy` mentions ("state forward " <> qid)
                take 1 topAsked `shouldSatisfy` mentions ("state rule " <> qid)
                take 1 topResume
                    `shouldBe` [ "RESUME "
                                    <> midRun
                                    <> " with the answer to "
                                    <> qid
                                    <> ": postgres"
                                    <> resumeTail midRun
                               ]
                take 1 midResume
                    `shouldBe` [ "RESUME "
                                    <> grandRun
                                    <> " with the answer to "
                                    <> qid
                                    <> ": postgres"
                                    <> resumeTail grandRun
                               ]
                map (mentions (qid <> " Design")) shown `shouldBe` [True, True, True]
                map (mentions "postgres") shown `shouldBe` [True, True, True]
                Just again `shouldBe` lastMaybe shown

            it
                "starts the 10x child by a --flow 10x line, spawns in the foreground below the top, and climbs a grandchild's AWAIT ci to it"
                $ \repo -> do
                    Tree {mid, midSpawn, grand, grandFirst} <- treeOfRuns bin repo
                    brief <- succeeded =<< state bin repo ["brief", "10x", "--task", "t1"]
                    writeFile repo.prJson (pullRequest True "OPEN")
                    _ <-
                        succeeded
                            =<< state bin grand ["override", "simplify_plan", "the", "test", "starts", "here"]
                    grandSpawn <- succeeded =<< state bin grand ["next"]
                    _ <-
                        succeeded
                            =<< state bin grand ["override", "await_ci", "the", "test", "starts", "here"]
                    grandAwait <- succeeded =<< state bin grand ["next"]
                    midAwait <- succeeded =<< state bin mid ["next"]
                    topAwait <- succeeded =<< state bin repo ["next"]
                    lastMaybe brief `shouldSatisfy` any (" --flow 10x " `Text.isInfixOf`)
                    -- The task's Fuel is the grandchild's from init: it gathers at once, its researchers in the foreground.
                    take 1 grandFirst `shouldBe` ["RUN one option below"]
                    grandFirst
                        `shouldSatisfy` mentions "which spawns a researcher in the foreground"
                    map (take 1) [midSpawn, grandSpawn]
                        `shouldBe` [ ["SPAWN engineer --task g1 background: no"]
                                   , ["SPAWN simplify-plan background: no"]
                                   ]
                    map (take 1) [grandAwait, midAwait]
                        `shouldBe` replicate 2 ["HANDBACK AWAIT ci " <> prUrl]
                    take 1 topAwait
                        `shouldBe` [ciAwaited]

        describe "a child run's own worktree" $ do
            -- Pinned, so a fork the derivation stops finding fails here and is not silently untried.
            it "is tried at every fork whose children start a run of their own" $ \_ ->
                [ (flow, stateNameText (placeName place), roleText role, child)
                | (flow, place, role, child) <- childRunForks
                ]
                    `shouldBe` [ (EngineerFlow, "spawn_review", "review-lead", ReviewFlow)
                               , (TenXFlow, "spawn_engineers", "engineer", EngineerFlow)
                               , (ArchitectFlow, "review/review_code", "review-lead", ReviewFlow)
                               , (ArchitectFlow, "spawn_delegates", "engineer", EngineerFlow)
                               ]
            for_ childRunForks $ \(flow, place, role, child) ->
                it
                    ( "is made where a "
                        <> Text.unpack (flowText flow)
                        <> " run's "
                        <> Text.unpack (stateNameText (placeName place))
                        <> " brief starts a "
                        <> Text.unpack (flowText child)
                        <> " child, resumed there, and removed once it stops"
                    )
                    $ \repo -> do
                        let (reach, task) = reachingFork (graphOf flow) place
                        _ <-
                            startedIn
                                bin
                                repo
                                ["--notes", repo.notes, "--flow", Text.unpack (flowText flow)]
                        for_ reach (succeeded <=< state bin repo . map Text.unpack)
                        (run, own) <-
                            briefedChild
                                bin
                                repo
                                ( map
                                    Text.unpack
                                    (["brief", roleText role] <> task)
                                )
                                (initLineRunsIn child repo)
                                (repo.root </> "child")
                        home <- canonicalizePath (repo.root </> ".local" </> "state")
                        own.work `shouldBe` home </> "state" </> "worktrees" </> Text.unpack run
                        parentHead <- gitOut repo ["rev-parse", "HEAD"]
                        gitOut own ["rev-parse", "HEAD"] `shouldReturn` parentHead
                        resumed <- succeeded =<< state bin repo ["init", "--resume", Text.unpack run]
                        resumed `shouldContain` [nextIn own.work]
                        _ <- succeeded =<< state bin own ["stop", "failed", "the", "test", "ends", "it"]
                        doesDirectoryExist own.work `shouldReturn` False

            it
                "starts an architect's review-lead's review run by its brief from any directory, judging the architect's requirements in a worktree of its own, gone at its end"
                $ \repo -> do
                    _ <- startedIn bin repo ["--notes", repo.notes, "--flow", "architect"]
                    for_
                        [ ["record", "fuel.set", "low"]
                        , ["record", "architect.review"]
                        , ["requirement", "add", "--source", "decision", "A concern of the talk"]
                        ]
                        (succeeded <=< state bin repo)
                    (run, lead) <-
                        briefedChild
                            bin
                            repo
                            ["brief", "review-lead"]
                            repo {work = repo.root}
                            (repo.root </> "review-notes")
                    done <- reviewedIn bin lead ["R1"] 0 ["--verdict", "R1=met"]
                    take 2 done `shouldBe` ["HANDBACK READY R1=met findings: none", "Run: " <> run]
                    doesDirectoryExist lead.work `shouldReturn` False

            it
                "chains a 10x task's engineer and its review-lead's review run, each started by its brief from the 10x's directory"
                $ \repo -> do
                    _ <- startedIn bin repo ["--notes", repo.notes, "--flow", "10x"]
                    w1 <- worktree repo "w1"
                    _ <- brokenDown bin repo [(plainTask "t1" []) {worktree = shellPath w1.work}]
                    let engineer = w1 {notes = repo.root </> "n1"}
                    engineerRun <-
                        briefedInit bin repo ["brief", "engineer", "--task", "t1"] repo engineer.notes
                            >>= \case
                                [line, _, "next: state next"]
                                    | Just run <- Text.stripPrefix "started " line -> pure run
                                other -> fail ("not started in its task's worktree: " <> show other)
                    _ <- driveOn bin engineer [Override "spawn_review", Commit]
                    (run, lead) <-
                        briefedChild
                            bin
                            engineer
                            ["brief", "review-lead"]
                            repo
                            (repo.root </> "review-notes")
                    done <- reviewedIn bin lead [] 0 []
                    shown <- succeeded =<< state bin engineer ["show"]
                    take 2 done `shouldBe` ["HANDBACK READY findings: none", "Run: " <> run]
                    doesDirectoryExist lead.work `shouldReturn` False
                    take 1 shown `shouldBe` ["run: " <> engineerRun <> " (engineer)"]
                    shown `shouldContain` ["step: pick"]

            it
                "briefs an engineer's review run's first group to check for unasked scope, its requirements headed by the engineer's plan"
                $ \repo -> do
                    _ <- drive bin repo (Record ["fuel.set", "balanced"] : toImplement)
                    _ <-
                        succeeded
                            =<< state bin repo ["requirement", "add", "--source", "plan", "The change holds"]
                    engineer <- runOf bin repo
                    -- Of the diff from main: a PR's gather asks GitHub for its threads, which the fake gh lacks.
                    lead <-
                        state
                            bin
                            repo
                            [ "init"
                            , "--notes"
                            , repo.root </> "review-notes"
                            , "--parent"
                            , Text.unpack engineer
                            , "--flow"
                            , "review"
                            , "--base"
                            , "main"
                            ]
                            >>= succeeded
                            >>= \case
                                [_, _, next]
                                    | Just top <- ownWorktreeNamed next ->
                                        pure repo {work = Text.unpack top, notes = repo.root </> "review-notes"}
                                other -> fail ("not started in a worktree of its own: " <> show other)
                    for_
                        [ ["record", "fuel.set", "low"]
                        , ["next"]
                        , ["record", "review_plan.done", "code", "R1"]
                        ]
                        (succeeded <=< state bin lead)
                    brief <- succeeded =<< state bin lead ["brief", "reviewer", "--reviewer", "G1"]
                    listed <- succeeded =<< state bin lead ["requirements"]

                    filter ("Unasked scope: " `Text.isPrefixOf`) brief
                        `shouldSatisfy` ((== 1) . length)
                    take 1 listed `shouldBe` ["plan: " <> Text.pack (repo.notes </> "plan.md")]
                    listed `shouldContain` ["- R1 (v1): The change holds"]

            it
                "runs a user's review where it starts and keeps that worktree"
                $ \repo -> do
                    _ <-
                        startedIn bin repo ["--notes", repo.notes, "--flow", "review", "--base", "main"]
                    done <- strictlyReviewed bin repo
                    take 1 done `shouldBe` ["DONE R1=met findings: none"]
                    doesDirectoryExist repo.work `shouldReturn` True

            it
                "cuts a risk too long for review_plan's advice and names the state sql that prints it whole"
                $ \repo -> do
                    let facts = Text.replicate 2000 "the facts "
                    _ <-
                        startedIn bin repo ["--notes", repo.notes, "--flow", "review", "--base", "main"]
                    advice <- strictlyAtPlan bin repo ("READY\n" <> facts <> "\n")
                    let cut = filter (Text.isInfixOf " cut to fit, whole in: ") advice
                    rows <-
                        traverse
                            (\sql -> drop 1 <$> (succeeded =<< state bin repo ["sql", Text.unpack sql]))
                            (mapMaybe sqlLoaded cut)
                    ( map (Text.takeWhile (/= ' ')) cut
                        , [Text.takeWhile (/= '\t') row | row <- concat rows, facts `Text.isInfixOf` row]
                        )
                        `shouldBe` (["risk,"], ["risk"])

            it "syncs the PR a review names on a detached HEAD" $ \repo -> do
                git repo ["checkout", "-q", "--detach"]
                _ <-
                    startedIn
                        bin
                        repo
                        ["--notes", repo.notes, "--flow", "review", "--pr", roundUrlString]
                advice <- succeeded =<< state bin repo ["next"]
                filter (Text.isPrefixOf "  PR") advice
                    `shouldBe` ["  PR: " <> Text.pack roundUrlString <> " (ready)"]

        describe "brief" $ do
            it "gives a refactorer its step's task and the stop rule" $ \repo -> do
                _ <- drive bin repo []
                stopRule <- succeeded =<< state bin repo ["render", "stop-rule"]
                brief <-
                    succeeded =<< state bin repo ["brief", "refactorer", "--section", "refactor"]
                take 1 brief `shouldBe` ["## refactor"]
                brief `shouldSatisfy` (stopRule `isSuffixOf`)

            it
                "gives a fixer only the step the run is at, and a worker no command of the lead's"
                $ \repo -> do
                    _ <-
                        drive
                            bin
                            repo
                            ( atReview
                                <> [ Commit
                                   , ChildReview [] 1 []
                                   , Slicing ["add", "f1", "--row", "1.blockers.1", "Fix", "it"]
                                   , Record ["pick.loop"]
                                   ]
                            )
                    fixer <- succeeded =<< state bin repo ["brief", "fixer"]
                    filter ("## " `Text.isPrefixOf`) fixer `shouldBe` ["## fix_slice"]
                    for_
                        [ ("researcher", "research")
                        , ("implementer", "implement_slice")
                        , ("refactorer", "refactor")
                        , ("fixer", "fix_slice")
                        ]
                        $ \(role, step) -> do
                            brief <- succeeded =<< state bin repo ["brief", role, "--section", step]
                            brief
                                `shouldSatisfy` (not . any (\line -> any (`Text.isInfixOf` line) ["state record", "state brief"]))

            it "gives a review-lead the plan-wrong line, not the stop rule" $ \repo -> do
                _ <- drive bin repo []
                planWrong <- succeeded =<< state bin repo ["render", "plan-wrong"]
                stopRule <- succeeded =<< state bin repo ["render", "stop-rule"]
                brief <-
                    succeeded
                        =<< state bin repo ["brief", "review-lead", "--section", "review_code"]
                brief `shouldSatisfy` (planWrong `isSuffixOf`)
                brief `shouldSatisfy` (not . any (`elem` stopRule))

            it "prints a reviewer's hand-back block the kernel reads back" $ \repo -> do
                block <- succeeded =<< state bin repo ["render", "review-handback"]
                parseBlock
                    (Set.fromList exampleBlock.coverage)
                    (Map.keysSet exampleBlock.requirements)
                    (Text.unlines block)
                    `shouldBe` (exampleBlock, [])

            it "ends an engineer's brief with the line that starts its run under this one" $ \repo -> do
                run <- tenXAtFanOut bin repo
                brief <- succeeded =<< state bin repo ["brief", "engineer", "--task", "t1"]
                drop 1 (dropWhile (/= "") brief)
                    `shouldBe` ["state init --notes <dir> --parent " <> run <> " --task t1"]

            it
                "gives a run at no fan-out a brief to fill in, ending in the line that starts a child with no task, then its Fuel line"
                $ \repo -> do
                    parent <- startedIn bin repo ["--notes", repo.notes, "--flow", "architect"]
                    brief <- succeeded =<< state bin repo ["brief", "engineer"]
                    ( take 3 brief
                        , filter ("## " `Text.isPrefixOf`) brief
                        , drop (length brief - 2) brief
                        )
                        `shouldBe` ( ["Fuel: <low|balanced|max>", "Base: <branch>", "Branch: <branch>"]
                                   , ["## The user's words", "## Plan", "## Acceptance criteria"]
                                   ,
                                       [ "state init --notes <dir> --parent " <> parent
                                       , "Once init succeeds, record the Fuel line in a new call: state record fuel.set <level>."
                                       ]
                                   )

        describe "the hooks" $ do
            it "are silent in a worktree with no run" $ \repo -> do
                said <- hook hookBin repo "resume" (sessionStart repo)
                (said.code, said.out) `shouldBe` (0, [])

            it "tell a resumed session where its run stands" $ \repo -> do
                _ <- drive bin repo [Record ["fuel.set", "balanced"]]
                said <- succeeded =<< hook hookBin repo "resume" (sessionStart repo)
                said `shouldSatisfy` mentions "step: gather"

            it "record a hand-back seen twice once, appending what they recorded" $ \repo -> do
                _ <- drive bin repo (Record ["fuel.set", "balanced"] : atImplement)
                brief <- succeeded =<< state bin repo ["brief", "implementer", "--slice", "s1"]
                _ <-
                    succeeded
                        =<< hook
                            hookBin
                            repo
                            "spawn"
                            (spawnedWith repo "implementer" "i1" (Text.unlines brief))
                _ <-
                    succeeded
                        =<< hook hookBin repo "bind" (spawnResult repo Null "implementer" "i1")
                before <- logLines bin repo
                first <- succeeded =<< hook hookBin repo "handback" (implementerBack repo)
                once <- logLines bin repo
                again <- succeeded =<< hook hookBin repo "handback" (implementerBack repo)
                twice <- logLines bin repo
                first `shouldSatisfy` mentions "state: recorded"
                once `shouldSatisfy` (> before)
                (again, twice) `shouldBe` ([], once)

            it
                "and the lead recording one slice's spawn and hand-back log each once"
                $ \repo -> do
                    -- The lead records s1's spawn as it draws it ('atImplement').
                    _ <- drive bin repo (Record ["fuel.set", "balanced"] : atImplement)
                    drove <- length <$> loggedTypes bin repo
                    brief <- succeeded =<< state bin repo ["brief", "implementer", "--slice", "s1"]
                    _ <-
                        succeeded
                            =<< hook
                                hookBin
                                repo
                                "spawn"
                                (spawnedWith repo "implementer" "i1" (Text.unlines brief))
                    _ <-
                        succeeded
                            =<< hook hookBin repo "bind" (spawnResult repo Null "implementer" "i1")
                    _ <- succeeded =<< hook hookBin repo "handback" (implementerBack repo)
                    piped <-
                        succeeded
                            =<< stateIn
                                bin
                                repo
                                (Text.unpack (ready ""))
                                ["handback", "implementer", "--slice", "s1"]
                    types <- loggedTypes bin repo
                    (piped, drop drove types, length (filter (== "slice_spawned") types))
                        `shouldBe` ( ["slice s1 handed back v1 done already: nothing written", "next: state next"]
                                   , ["span_started", "slice_handed_back", "span_ended"]
                                   , 1
                                   )

            it
                "record a worker's commits in its slice's worktree, and the slice's size at its merge"
                $ \repo -> do
                    _ <- drive bin repo (Record ["fuel.set", "balanced"] : atImplement)
                    git repo ["worktree", "add", "-q", "-b", "s1", repo.root </> "s1"]
                    tree <- canonicalizePath (repo.root </> "s1")
                    let inTree = repo {work = tree}
                        headOf = fmap (takeWhile (/= '\n')) (gitOut inTree ["rev-parse", "HEAD"])
                    base <- headOf
                    _ <- succeeded =<< state bin repo ["slice", "worktree", "s1", tree]
                    brief <- succeeded =<< state bin repo ["brief", "implementer", "--slice", "s1"]
                    _ <-
                        succeeded
                            =<< hook
                                hookBin
                                repo
                                "spawn"
                                (spawnedWith repo "implementer" "i1" (Text.unlines brief))
                    _ <-
                        succeeded
                            =<< hook hookBin repo "bind" (spawnResult repo Null "implementer" "i1")
                    commitLine inTree
                    commitLine inTree
                    head' <- headOf
                    _ <- succeeded =<< hook hookBin repo "handback" (implementerBack repo)
                    _ <- succeeded =<< state bin repo ["slice", "merged", "s1", head']
                    spans <-
                        succeeded
                            =<< state
                                bin
                                repo
                                [ "sql"
                                , "SELECT step, worktree, base_revision, head_revision, no_op FROM v_spans WHERE agent_role = 'implementer'"
                                ]
                    merges <-
                        succeeded
                            =<< state
                                bin
                                repo
                                ["sql", "SELECT slice, files, lines_added, lines_removed FROM v_slice_merges"]
                    (spans, merges)
                        `shouldBe` (
                                       [ "step\tworktree\tbase_revision\thead_revision\tno_op"
                                       , Text.intercalate
                                            "\t"
                                            ["implementers", Text.pack tree, Text.pack base, Text.pack head', "0"]
                                       ]
                                   , ["slice\tfiles\tlines_added\tlines_removed", "s1\t1\t2\t0"]
                                   )

            it "record no checkout for a worker whose worktree is gone" $ \repo -> do
                _ <- drive bin repo (Record ["fuel.set", "balanced"] : atImplement)
                _ <-
                    succeeded =<< state bin repo ["slice", "worktree", "s1", repo.root </> "gone"]
                brief <- succeeded =<< state bin repo ["brief", "implementer", "--slice", "s1"]
                _ <-
                    succeeded
                        =<< hook
                            hookBin
                            repo
                            "spawn"
                            (spawnedWith repo "implementer" "i1" (Text.unlines brief))
                _ <-
                    succeeded
                        =<< hook hookBin repo "bind" (spawnResult repo Null "implementer" "i1")
                _ <- succeeded =<< hook hookBin repo "handback" (implementerBack repo)
                _ <- succeeded =<< state bin repo ["slice", "merged", "s1", replicate 40 'a']
                ( succeeded
                        =<< state
                            bin
                            repo
                            [ "sql"
                            , "SELECT worktree, base_revision, head_revision, (SELECT files FROM v_slice_merges) AS files FROM v_spans WHERE agent_role = 'implementer'"
                            ]
                    )
                    `shouldReturn` ["worktree\tbase_revision\thead_revision\tfiles", "\\N\t\\N\t\\N\t\\N"]

            it "record no head for a worker whose worktree is removed before it ends" $ \repo -> do
                _ <- drive bin repo (Record ["fuel.set", "balanced"] : atImplement)
                git repo ["worktree", "add", "-q", "-b", "s1", repo.root </> "s1"]
                tree <- canonicalizePath (repo.root </> "s1")
                _ <- succeeded =<< state bin repo ["slice", "worktree", "s1", tree]
                brief <- succeeded =<< state bin repo ["brief", "implementer", "--slice", "s1"]
                _ <-
                    succeeded
                        =<< hook
                            hookBin
                            repo
                            "spawn"
                            (spawnedWith repo "implementer" "i1" (Text.unlines brief))
                _ <-
                    succeeded
                        =<< hook hookBin repo "bind" (spawnResult repo Null "implementer" "i1")
                git repo ["worktree", "remove", "--force", tree]
                _ <- succeeded =<< hook hookBin repo "handback" (implementerBack repo)
                ( succeeded
                        =<< state
                            bin
                            repo
                            [ "sql"
                            , "SELECT worktree IS NOT NULL, head_revision, status_code FROM v_spans WHERE agent_role = 'implementer'"
                            ]
                    )
                    `shouldReturn` ["worktree IS NOT NULL\thead_revision\tstatus_code", "1\t\\N\tok"]

            it "are silent off the branch the draft PR bound the run to" $ \repo -> do
                _ <- drive bin repo (Record ["fuel.set", "balanced"] : atImplement)
                git repo ["checkout", "-q", "-b", "other"]
                said <- succeeded =<< hook hookBin repo "resume" (sessionStart repo)
                said `shouldBe` []

            it "are silent once the drafted PR is merged or closed" $ \repo -> do
                _ <- drive bin repo (Record ["fuel.set", "balanced"] : atImplement)
                _ <-
                    succeeded
                        =<< hook hookBin repo "bind" (spawnResult repo Null "implementer" "a1")
                before <- logLines bin repo
                for_ ["MERGED", "CLOSED"] $ \over -> do
                    writeFile repo.prJson (pullRequest False over)
                    resumed <- succeeded =<< hook hookBin repo "resume" (sessionStart repo)
                    handed <-
                        succeeded =<< hook hookBin repo "handback" (handedBack repo "implementer")
                    (resumed, handed) `shouldBe` ([], [])
                after <- logLines bin repo
                after `shouldBe` before

            it
                "name the record by hand on a log of another version, as they record nothing there"
                $ \repo -> do
                    run <- startedRun bin repo
                    replaceByHand repo run 1 2
                    said <-
                        succeeded =<< hook hookBin repo "spawn" (spawnedAs repo Null "researcher" "a1")
                    replyField "context" said
                        `shouldSatisfy` maybe False ("state handback <role>" `Text.isInfixOf`)

            it "tell an event they do not read, as context" $ \repo -> do
                _ <- drive bin repo []
                run <- runOf bin repo
                appendByHand repo run 2 olderEvent
                said <- succeeded =<< hook hookBin repo "resume" (sessionStart repo)
                said `shouldSatisfy` mentions "seq 2, type fuel (schema_version 2)"

            it "show a lead its context under a state call" $ \repo -> do
                _ <- drive bin repo [Record ["fuel.set", "balanced"]]
                let limitsFile = repo.root </> "context.json"
                    limited = exporting "AGENT_CONTEXT_LIMITS" limitsFile repo
                writeFile
                    limitsFile
                    "{\"main\":{\"warn\":300000,\"stop\":400000},\"roles\":{},\"other\":{\"warn\":300000,\"stop\":400000}}"
                said <-
                    succeeded
                        =<< hook
                            hookBin
                            limited
                            "context"
                            ( calledShell
                                repo
                                "state next"
                                (object ["tokens" .= (189000 :: Int), "previous" .= (180000 :: Int)])
                            )
                replyField "context" said
                    `shouldBe` Just "context 189k · handover 300k · room 111k\n"

            it
                "tell once that the log does not read, at a call that tells its context and crosses a limit"
                $ \repo -> do
                    run <- goalRun bin repo
                    seq' <- (+ 1) <$> logLines bin repo
                    appendByHand repo run seq' olderEvent
                    let limitsFile = repo.root </> "context.json"
                        limited = exporting "AGENT_CONTEXT_LIMITS" limitsFile repo
                    writeFile
                        limitsFile
                        "{\"main\":{\"warn\":300000,\"stop\":400000},\"roles\":{},\"other\":{\"warn\":300000,\"stop\":400000}}"
                    said <-
                        succeeded
                            =<< hook
                                hookBin
                                limited
                                "context"
                                ( leadCalled
                                    "s1"
                                    repo
                                    "h1"
                                    "shell"
                                    (commandInput "state handover --reason context --summary s --next \"go on\"")
                                    410000
                                )
                    fmap (Text.count "cannot read") (replyField "context" said)
                        `shouldBe` Just 1

            it
                "log the lead's context at its handover and its successor's at its resume, once each, with no limits set"
                $ \repo -> do
                    run <- boundGoalRun bin hookBin repo
                    let handover = "state handover --reason context --summary s --next \"go on\""
                        resume = "state init --resume " <> Text.unpack run
                    -- As a refused handover's would: no handed_over logged yet.
                    _ <-
                        succeeded
                            =<< hook
                                hookBin
                                repo
                                "context"
                                (leadCalled "s1" repo "h0" "shell" (commandInput handover) 140000)
                    _ <-
                        succeeded
                            =<< state
                                bin
                                repo
                                contextHandover
                    -- A call told twice, then a new call of the same command.
                    for_ ["h1", "h1", "h2"] $ \call ->
                        succeeded
                            =<< hook
                                hookBin
                                repo
                                "context"
                                (leadCalled "s1" repo call "shell" (commandInput handover) 150000)
                    _ <- resumedBy "s2" bin hookBin repo run
                    for_ ["r1", "r1", "r2"] $ \call ->
                        succeeded
                            =<< hook
                                hookBin
                                repo
                                "context"
                                (leadCalled "s2" repo call "shell" (commandInput resume) 20000)
                    shown <- succeeded =<< state bin repo ["show"]
                    rows <-
                        succeeded
                            =<< state
                                bin
                                repo
                                [ "sql"
                                , "SELECT type, data ->> '$.input_tokens' AS tokens FROM events WHERE type IN ('handover_context', 'resume_context') ORDER BY seq"
                                ]
                    (filter (Text.isInfixOf "context at ") shown, rows)
                        `shouldBe` (
                                       [ "  5 context at handover: 150000 tokens"
                                       , "  7 context at resume: 20000 tokens"
                                       ]
                                   , ["type\ttokens", "handover_context\t150000", "resume_context\t20000"]
                                   )

            it
                "log no context at a successor's handover when only its predecessor's handover logged"
                $ \repo -> do
                    run <- boundGoalRun bin hookBin repo
                    let handover = "state handover --reason context --summary s --next \"go on\""
                    -- s1 hands over, its context hook missed.
                    _ <-
                        succeeded
                            =<< state
                                bin
                                repo
                                contextHandover
                    _ <- resumedBy "s2" bin hookBin repo run
                    -- As s2's refused handover would: no handed_over of its own.
                    _ <-
                        succeeded
                            =<< hook
                                hookBin
                                repo
                                "context"
                                (leadCalled "s2" repo "h1" "shell" (commandInput handover) 90000)
                    eventsOf ["handover_context"] repo run `shouldReturn` []

            it
                "log a successor's context at a plain state resume"
                $ \repo -> do
                    run <- boundGoalRun bin hookBin repo
                    _ <-
                        succeeded
                            =<< state
                                bin
                                repo
                                contextHandover
                    _ <- resumedBy "s2" bin hookBin repo run
                    _ <-
                        succeeded
                            =<< hook
                                hookBin
                                repo
                                "context"
                                (leadCalled "s2" repo "r1" "shell" (commandInput "state resume") 20000)
                    eventsOf ["resume_context"] repo run
                        `shouldReturn` [("resume_context", object ["input_tokens" .= (20000 :: Int)])]

            it
                "log an artifact show of a stored file's seq as its load"
                $ \repo -> do
                    run <- goalRun bin repo
                    let plan = repo.notes </> "plan.md"
                    writeFile plan (replicate 400 'p')
                    seq' <- (+ 1) <$> logLines bin repo
                    _ <-
                        succeeded
                            =<< state bin repo ["artifact", plan, "--kind", "notes", "--tier", "useful"]
                    let shown = "state artifact show " <> Text.unpack run <> ":" <> show seq'
                    _ <-
                        succeeded
                            =<< hook
                                hookBin
                                repo
                                "context"
                                (leadCalled "s1" repo "a1" "shell" (commandInput shown) 90000)
                    eventsOf ["item_loaded"] repo run
                        `shouldReturn` [("item_loaded", object ["seq" .= seq', "tokens" .= (100 :: Int)])]

            it
                "log a read of an indexed file as its load, and nothing for a file no item indexes"
                $ \repo -> do
                    run <- goalRun bin repo
                    let plan = repo.notes </> "plan.md"
                        other = repo.notes </> "other.md"
                    writeFile plan (replicate 400 'p')
                    writeFile other "o\n"
                    seq' <- (+ 1) <$> logLines bin repo
                    _ <-
                        succeeded
                            =<< state bin repo ["artifact", plan, "--kind", "notes", "--tier", "useful"]
                    for_ [plan, other] $ \path ->
                        succeeded
                            =<< hook
                                hookBin
                                repo
                                "context"
                                ( leadCalled
                                    "s1"
                                    repo
                                    (Text.pack path)
                                    "read"
                                    (object ["file_path" .= path])
                                    90000
                                )
                    loaded <- eventsOf ["item_loaded"] repo run
                    shown <- succeeded =<< state bin repo ["show"]
                    (loaded, filter (Text.isInfixOf "loaded the item") shown)
                        `shouldBe` ( [("item_loaded", object ["seq" .= seq', "tokens" .= (100 :: Int)])]
                                   ,
                                       [ "  "
                                            <> Text.pack (show (seq' + 1))
                                            <> " loaded the item at seq "
                                            <> Text.pack (show seq')
                                            <> ", ~100 tokens"
                                       ]
                                   )

            it
                "log the sql the packet printed for a note as its load, and nothing for another query"
                $ \repo -> do
                    run <- goalRun bin repo
                    seq' <- (+ 1) <$> logLines bin repo
                    _ <-
                        succeeded
                            =<< state bin repo ["note", "--tier", "useful", "--topic", "traps", "a", "note"]
                    packet <- succeeded =<< state bin repo ["resume"]
                    let printedLoad =
                            [ Text.unpack (snd (Text.breakOn "state sql" l))
                            | l <- packet
                            , "state sql \"select text from notes" `Text.isInfixOf` l
                            ]
                    for_
                        ( zip
                            ["l1", "l2" :: Text]
                            (printedLoad <> ["state sql \"select text from notes\""])
                        )
                        $ \(call, command) ->
                            succeeded
                                =<< hook
                                    hookBin
                                    repo
                                    "context"
                                    (leadCalled "s1" repo call "shell" (commandInput command) 90000)
                    loaded <- eventsOf ["item_loaded"] repo run
                    (length printedLoad, loaded)
                        `shouldBe` (1, [("item_loaded", object ["seq" .= seq', "tokens" .= (2 :: Int)])])

            it
                "records a restart of the lead's resumed session, so its lost child is sent again"
                $ \repo -> do
                    c1 <- childAtWork bin repo
                    resumed <- succeeded =<< hook hookBin repo "resume" (sessionFrom "resume" repo)
                    resumed `shouldSatisfy` mentions "restarted"
                    lost <- succeeded =<< state bin repo ["next"]
                    take 1 lost
                        `shouldBe` [ "RESUME "
                                        <> c1
                                        <> " lost at a restart: a fresh engineer with its spawn prompt"
                                        <> resumeTail c1
                                   ]

            it "records no restart at a compaction, which keeps the lead's child" $ \repo -> do
                _ <- childAtWork bin repo
                compacted <-
                    succeeded =<< hook hookBin repo "resume" (sessionFrom "compact" repo)
                compacted `shouldSatisfy` (not . mentions "restarted")

            it "bind a cleared lead's new session to its run, and tell it the next step" $ \repo -> do
                _ <- drive bin repo [Record ["fuel.set", "balanced"]]
                run <- runOf bin repo
                -- /clear opens a new session: a new session id, the old one's run.
                cleared <-
                    succeeded =<< hook hookBin repo "resume" (sessionIn "s2" "clear" repo)
                rows <- storedRows repo run
                ( mentions "step: gather" cleared
                    , [ (session, field "source" payload)
                      | (_, _, "session_started", _, session, _, _, raw) <- rows
                      , Just payload <- [Aeson.decodeStrictText raw]
                      , field "source" payload == Just "clear"
                      ]
                    )
                    `shouldBe` (True, [(Just "s2", Just "clear")])

            it
                "records a restart when a new session's state init resumes the run, so its lost child is sent again"
                $ \repo -> do
                    let resumedIn session = do
                            printed <- succeeded =<< state bin repo ["init", "--notes", repo.notes]
                            succeeded
                                =<< hook
                                    hookBin
                                    repo
                                    "bind"
                                    ( ranShellIn
                                        session
                                        repo
                                        Null
                                        ("state init --notes " <> repo.notes)
                                        printed
                                    )
                    parent <- tenXAtFanOut bin repo
                    _ <- resumedIn "s1"
                    w1 <- worktree repo "w1"
                    c1 <- childRun bin w1 parent "n1" "t1"
                    sameSession <- resumedIn "s1"
                    newSession <- resumedIn "s2"
                    lost <- succeeded =<< state bin repo ["next"]
                    logged <- eventsOf ["restarted"] repo parent
                    (sameSession, newSession, length logged, take 1 lost)
                        `shouldBe` ( []
                                   , []
                                   , 1
                                   ,
                                       [ "RESUME "
                                            <> c1
                                            <> " lost at a restart: a fresh engineer with its spawn prompt"
                                            <> resumeTail c1
                                       ]
                                   )

            it "records no second restart at a startup, once no child is at work" $ \repo -> do
                _ <- childAtWork bin repo
                _ <- succeeded =<< hook hookBin repo "resume" (sessionFrom "resume" repo)
                again <- succeeded =<< hook hookBin repo "resume" (sessionFrom "startup" repo)
                again `shouldSatisfy` (not . mentions "restarted")

            it "exit 2 on stdin that is no hook event" $ \repo -> do
                said <- hook hookBin repo "resume" "not json"
                said.code `shouldBe` 2

            describe "log each subagent as a span" $ do
                it
                    "log 4 agents spawned in one message as 4 spans, each ended by its hand-back, a foreground one's made before its bind"
                    $ \repo -> do
                        run <- initBound bin hookBin repo Null repo ["--notes", repo.notes]
                        let explorer agent = worker agent "Explore"
                            spawn agent = succeeded =<< hook hookBin repo "spawn" (spawnedAs repo Null "Explore" agent)
                            bind agent =
                                succeeded =<< hook hookBin repo "bind" (spawnResult repo Null "Explore" agent)
                            handBack agent usage message =
                                succeeded
                                    =<< hook hookBin repo "handback" (reportedUsing repo (explorer agent) usage message)
                            tokens =
                                object
                                    [ "input_tokens" .= (1200 :: Int)
                                    , "output_tokens" .= (300 :: Int)
                                    , "context_peak_tokens" .= (900 :: Int)
                                    ]
                        for_ ["e1", "e2", "e3", "e4", "e1"] spawn
                        for_ ["e1", "e2", "e3"] bind
                        _ <- handBack "e1" tokens (ready "")
                        _ <- handBack "e1" tokens (ready "")
                        _ <- handBack "e2" Null "BLOCKED no access\n"
                        _ <- handBack "e3" Null researched
                        early <- handBack "e4" Null (ready "")
                        bound <- bind "e4"

                        spans <- spanEvents repo run
                        (early, bound) `shouldSatisfy` \case
                            ([], said) -> mentions "span_ended" said
                            _ -> False
                        map fst spans
                            `shouldBe` replicate 4 "span_started" <> replicate 4 "span_ended"
                        [ map (`field` payload) ["status_code", "handback_token", "handback"]
                          | ("span_ended", payload) <- spans
                          ]
                            `shouldBe` [ [Just "ok", Just "ready", Just (String (ready ""))]
                                       , [Just "ok", Just "blocked", Just "BLOCKED no access\n"]
                                       , [Just "ok", Just "ready", Just (String researched)]
                                       , [Just "ok", Just "ready", Just (String (ready ""))]
                                       ]
                        [ map
                            (`field` payload)
                            [ "input_tokens"
                            , "output_tokens"
                            , "cache_read_input_tokens"
                            , "context_peak_tokens"
                            ]
                          | ("span_ended", payload) <- take 5 spans
                          ]
                            `shouldBe` [[Just (Number 1200), Just (Number 300), Nothing, Just (Number 900)]]
                        ( succeeded
                                =<< state
                                    bin
                                    repo
                                    [ "sql"
                                    , "SELECT agent_role, count(*) AS spans, max(context_peak_tokens) AS peak FROM spans GROUP BY agent_role"
                                    ]
                            )
                            `shouldReturn` ["agent_role\tspans\tpeak", "Explore\t4\t900"]
                        [field "brief" payload | ("span_started", payload) <- take 1 spans]
                            `shouldBe` [Just "state brief"]

                it "end a span its agent stops with no hand-back in error, and no span twice" $ \repo -> do
                    run <- initBound bin hookBin repo Null repo ["--notes", repo.notes]
                    for_ ["e5", "e6"] $ \agent -> do
                        _ <-
                            succeeded =<< hook hookBin repo "spawn" (spawnedAs repo Null "Explore" agent)
                        succeeded =<< hook hookBin repo "bind" (spawnResult repo Null "Explore" agent)
                    _ <-
                        succeeded
                            =<< hook
                                hookBin
                                repo
                                "handback"
                                (reportedBy repo (worker "e6" "Explore") (ready ""))
                    for_ ["e5", "e6"] $ \agent ->
                        succeeded
                            =<< hook hookBin repo "stop" (stoppedWith repo (worker agent "Explore") [agent])

                    spans <- spanEvents repo run
                    [ map
                        (`field` payload)
                        ["span", "status_code", "error_type", "handback_token", "handback"]
                      | ("span_ended", payload) <- spans
                      ]
                        `shouldBe` [ [Just (Number 4), Just "ok", Nothing, Just "ready", Just (String (ready ""))]
                                   , [Just (Number 3), Just "error", Just "no_handback", Nothing, Nothing]
                                   ]

                it
                    "ends a span on the closing message its agent stops with, which its real hand-back replaces"
                    $ \repo -> do
                        run <- initBound bin hookBin repo Null repo ["--notes", repo.notes]
                        _ <-
                            succeeded =<< hook hookBin repo "spawn" (spawnedAs repo Null "Explore" "e7")
                        _ <-
                            succeeded =<< hook hookBin repo "bind" (spawnResult repo Null "Explore" "e7")
                        let explorer = worker "e7" "Explore"
                            stop message =
                                succeeded
                                    =<< hook hookBin repo "stop" (stoppedSaying repo explorer ["e7"] message)
                        _ <- stop "The codec is in Codec.hs."
                        closed <- spanEvents repo run
                        _ <-
                            succeeded
                                =<< hook hookBin repo "handback" (reportedBy repo explorer (ready ""))
                        -- Claude stops the agent once more after its hand-back: that ends no span.
                        _ <- stop Null
                        replaced <- spanEvents repo run
                        let ends events =
                                [ map
                                    (`field` payload)
                                    ["status_code", "error_type", "final_message", "handback"]
                                | ("span_ended", payload) <- events
                                ]
                        (ends closed, ends replaced)
                            `shouldBe` ( [[Just "error", Just "no_handback", Just "The codec is in Codec.hs.", Nothing]]
                                       ,
                                           [ [Just "error", Just "no_handback", Just "The codec is in Codec.hs.", Nothing]
                                           , [Just "ok", Nothing, Nothing, Just (String (ready ""))]
                                           ]
                                       )
                        ( succeeded
                                =<< state
                                    bin
                                    repo
                                    ["sql", "SELECT status_code, handback IS NOT NULL AS said FROM spans"]
                            )
                            `shouldReturn` ["status_code\tsaid", "ok\t1"]

                it
                    "keep each worker's model and provider on its span, and the lead's in its session"
                    $ \repo -> do
                        _ <- initBound bin hookBin repo Null repo ["--notes", repo.notes]
                        _ <-
                            succeeded
                                =<< hook
                                    hookBin
                                    repo
                                    "resume"
                                    ( hookEvent
                                        repo
                                        Null
                                        [ "event" .= String "sessionStart"
                                        , "source" .= String "compact"
                                        , "request_model" .= String "claude-opus-5-5"
                                        , "provider_name" .= String "anthropic"
                                        ]
                                    )
                        let spawn child provider =
                                succeeded
                                    =<< hook
                                        hookBin
                                        repo
                                        "spawn"
                                        ( hookEvent
                                            repo
                                            Null
                                            ( [ "event" .= String "beforeTool"
                                              , "tool" .= String "delegate"
                                              , "call" .= spawnCall child
                                              , "input"
                                                    .= object
                                                        [ "subagent_type" .= String "Explore"
                                                        , "prompt" .= String "state brief"
                                                        , "model" .= String "deepseek-v4"
                                                        ]
                                              , "history" .= ([] :: [Text])
                                              , "usage" .= Null
                                              ]
                                                <> provider
                                            )
                                        )
                        _ <- spawn "e1" ["provider_name" .= String "deepseek"]
                        _ <- spawn "e2" ["provider_name" .= Null]
                        _ <- spawn "e3" []
                        let sql query = succeeded =<< state bin repo ["sql", query]
                        sql "SELECT request_model, provider_name FROM spans ORDER BY id"
                            `shouldReturn` [ "request_model\tprovider_name"
                                           , "deepseek-v4\tdeepseek"
                                           , "deepseek-v4\t\\N"
                                           , "deepseek-v4\t\\N"
                                           ]
                        sql "SELECT request_model, provider_name FROM v_sessions"
                            `shouldReturn` ["request_model\tprovider_name", "claude-opus-5-5\tanthropic"]

                it
                    "keep the model the lead's session started with before its run in its session"
                    $ \repo -> do
                        _ <-
                            succeeded
                                =<< hook
                                    hookBin
                                    repo
                                    "resume"
                                    ( hookEvent
                                        repo
                                        Null
                                        [ "event" .= String "sessionStart"
                                        , "source" .= String "startup"
                                        , "request_model" .= String "deepseek-v4-pro"
                                        , "provider_name" .= String "deepseek"
                                        ]
                                    )
                        _ <- initBound bin hookBin repo Null repo ["--notes", repo.notes]

                        ( succeeded
                                =<< state bin repo ["sql", "SELECT request_model, provider_name FROM v_sessions"]
                            )
                            `shouldReturn` ["request_model\tprovider_name", "deepseek-v4-pro\tdeepseek"]

                it
                    "records failed agents' errors in their session's run, ending their spans, a foreground one's at its bind, then the session's end"
                    $ \repo -> do
                        run <- initBound bin hookBin repo Null repo ["--notes", repo.notes]
                        for_ ["e7", "e8"] $ \agent ->
                            succeeded =<< hook hookBin repo "spawn" (spawnedAs repo Null "Explore" agent)
                        let bind agent =
                                succeeded =<< hook hookBin repo "bind" (spawnResult repo Null "Explore" agent)
                            erred agent =
                                succeeded
                                    =<< hook
                                        hookBin
                                        repo
                                        "stop"
                                        (erredWith repo (worker agent "Explore") "invalid_request" "no such model")
                        _ <- bind "e7"
                        failed <- traverse erred ["e7", "e8"]
                        -- A foreground agent fails before its spawner's hook links it: its bind ends its span.
                        _ <- bind "e8"
                        ended <- succeeded =<< hook hookBin repo "stop" (sessionEndedFor repo "exited")
                        observed <- eventsOf ["span_ended", "agent_error", "session_ended"] repo run
                        (failed, ended, map fst observed)
                            `shouldBe` ( [[], []]
                                       , []
                                       , ["agent_error", "span_ended", "agent_error", "span_ended", "session_ended"]
                                       )
                        ( [field "agent" payload | ("agent_error", payload) <- observed]
                            , [field "error_type" payload | ("span_ended", payload) <- observed]
                            , [payload | ("session_ended", payload) <- observed]
                            )
                            `shouldBe` ( [Just "e7", Just "e8"]
                                       , [Just "no_handback", Just "no_handback"]
                                       , [object ["reason" .= String "exited", "context_peak_tokens" .= (180000 :: Int)]]
                                       )
                        take 1 [payload | ("agent_error", payload) <- observed]
                            `shouldBe` [ object
                                            [ "agent" .= String "e7"
                                            , "error_type" .= String "invalid_request"
                                            , "detail" .= String "no such model"
                                            ]
                                       ]

                it
                    "records the watchdog's waits the lead's stop names in its session's run, oldest first"
                    $ \repo -> do
                        run <- initBound bin hookBin repo Null repo ["--notes", repo.notes]
                        let waited from to tries status =
                                object
                                    [ "start_time" .= String from
                                    , "end_time" .= String to
                                    , "attempts" .= (tries :: Int)
                                    , "http_response_status_code" .= (status :: Int)
                                    ]
                            waits =
                                [ waited "2026-12-04T00:18:11.717Z" "2026-12-04T03:50:04.135Z" 425 429
                                , waited "2026-12-04T03:52:00.000Z" "2026-12-04T03:52:30.500Z" 2 529
                                ]
                        stopped <-
                            succeeded =<< hook hookBin repo "stop" (stoppedAfter repo Null [] Null waits)
                        quiet <- succeeded =<< hook hookBin repo "stop" (stoppedWith repo Null [])
                        observed <- eventsOf ["watchdog_wait"] repo run
                        (stopped, quiet, observed)
                            `shouldBe` ([], [], map ("watchdog_wait",) waits)

                it "logs the observations of a hook fired twice once" $ \repo -> do
                    run <- initBound bin hookBin repo Null repo ["--notes", repo.notes]
                    let wait =
                            object
                                [ "start_time" .= String "2026-12-04T00:18:11.717Z"
                                , "end_time" .= String "2026-12-04T00:20:04.135Z"
                                , "attempts" .= (3 :: Int)
                                , "http_response_status_code" .= (529 :: Int)
                                ]
                        twice input = replicateM_ 2 (succeeded =<< hook hookBin repo "stop" input)
                    twice (stoppedAfter repo Null [] Null [wait])
                    twice (sessionEndedFor repo "exited")
                    map fst <$> eventsOf ["watchdog_wait", "session_ended"] repo run
                        `shouldReturn` ["watchdog_wait", "session_ended"]

                it "arms no sleeper without a run, logging nothing" $ \repo -> do
                    armed <- state bin repo ["wake", "arm"]
                    (armed.code, armed.err) `shouldBe` (1, ["no run here: no lead to wake"])

                it
                    "arms the lead's sleeper and lets a fresh run's lead sleep, both listed in state show"
                    $ \repo -> do
                        run <- initBound bin hookBin repo Null repo ["--notes", repo.notes]
                        armed <- state bin repo ["wake", "arm"]
                        checked <- state bin repo ["wake", "check"]
                        shown <- succeeded =<< state bin repo ["show"]
                        observed <- eventsOf ["wake_armed", "wake_checked"] repo run
                        ( (armed.code, armed.out)
                            , (checked.code, checked.out)
                            , [Text.dropWhile (/= 'w') line | line <- shown, "wake " `Text.isInfixOf` line]
                            , observed
                            )
                            `shouldBe` ( (0, ["wake armed: wakes the lead past 30m quiet"])
                                       , (0, ["wake checked: slept (recent), quiet 0m"])
                                       ,
                                           [ "wake armed: wakes the lead past 30m quiet"
                                           , "wake checked: slept (recent), quiet 0m"
                                           ]
                                       ,
                                           [ ("wake_armed", object ["after_seconds" .= (1800 :: Int)])
                                           ,
                                               ( "wake_checked"
                                               , object
                                                    [ "decision" .= String "slept"
                                                    , "reason" .= String "recent"
                                                    , "quiet_seconds" .= (0 :: Int)
                                                    ]
                                               )
                                           ]
                                       )

                it "runs each state sql load line the resume packet prints, each returning rows" $ \repo -> do
                    _ <- initBound bin hookBin repo Null repo ["--notes", repo.notes]
                    _ <-
                        succeeded =<< hook hookBin repo "spawn" (spawnedAs repo Null "Explore" "e7")
                    _ <-
                        succeeded =<< hook hookBin repo "bind" (spawnResult repo Null "Explore" "e7")
                    _ <-
                        succeeded
                            =<< hook
                                hookBin
                                repo
                                "handback"
                                (reportedBy repo (worker "e7" "Explore") (ready ""))
                    _ <-
                        succeeded
                            =<< state bin repo ["note", "--topic", "traps", "--tier", "useful", "it's \"cold\""]
                    for_ ["v1\n", "v2\n"] $ \text -> do
                        writeFile (repo.work </> "plan $1.md") text
                        succeeded
                            =<< state bin repo ["artifact", "plan $1.md", "--kind", "plan", "--tier", "core"]
                    loads <- mapMaybe sqlLoaded <$> (succeeded =<< state bin repo ["resume"])
                    -- Each through state sql itself: its rows, under its header.
                    counts <-
                        traverse
                            ( \sql ->
                                subtract 1 . length <$> (succeeded =<< state bin repo ["sql", Text.unpack sql])
                            )
                            loads
                    (length loads, counts) `shouldBe` (2, [1, 1])

                it
                    "log the session of a run its state init made mid-session once, and its transcript at a handover"
                    $ \repo -> do
                        Text.writeFile (transcriptOf repo) "{}\n"
                        run <-
                            initBound
                                bin
                                hookBin
                                repo
                                Null
                                repo
                                ["--notes", repo.notes, "--goal", "ship it"]
                        resumed <- succeeded =<< state bin repo ["init", "--notes", repo.notes]
                        _ <-
                            succeeded
                                =<< hook
                                    hookBin
                                    repo
                                    "bind"
                                    (ranShell repo Null ("state init --notes " <> repo.notes) resumed)
                        _ <-
                            succeeded =<< state bin repo contextHandover

                        logged <- eventsOf ["session_started", "artifact"] repo run
                        ( [field "source" payload | ("session_started", payload) <- logged]
                            , [ (field "artifact_kind" payload, field "location" payload >>= field "path")
                              | ("artifact", payload) <- logged
                              ]
                            )
                            `shouldBe` ( [Just "init"]
                                       , [(Just "transcript", Just (String (Text.pack (transcriptOf repo))))]
                                       )

                it "leave no event of a scripted session without its session id" $ \repo -> do
                    -- The env STATE_SESSION as the Claude adapter's SessionStart exports it.
                    let session = exporting "STATE_SESSION" "s1" repo
                    run <-
                        initBound
                            bin
                            hookBin
                            session
                            Null
                            session
                            ["--notes", repo.notes, "--goal", "ship it"]
                    _ <- succeeded =<< state bin session ["record", "fuel.set", "balanced"]
                    _ <-
                        succeeded
                            =<< hook hookBin session "spawn" (spawnedAs session Null "Explore" "e1")
                    _ <-
                        succeeded
                            =<< hook hookBin session "bind" (spawnResult session Null "Explore" "e1")
                    _ <-
                        succeeded
                            =<< hook
                                hookBin
                                session
                                "handback"
                                (reportedBy session (worker "e1" "Explore") (ready ""))
                    _ <-
                        succeeded =<< state bin session contextHandover

                    rows <- storedRows repo run
                    ( length rows > 5
                        , [ (kind, sessionId)
                          | (_, _, kind, _, sessionId, _, _, _) <- rows
                          , sessionId /= Just "s1"
                          ]
                        )
                        `shouldBe` (True, [])

            describe "name the directory a relayed successor starts in" $ do
                it "name where the run's lead was launched, a worktree apart from the run's" $ \repo -> do
                    launched <- handedOverLaunchedApart bin hookBin repo

                    relayed <- succeeded =<< state bin repo relaySuccessor

                    relayed `shouldSatisfy` elem ("successor dir: " <> Text.pack launched.work)

                it "name the run's worktree once the launch worktree is gone" $ \repo -> do
                    launched <- handedOverLaunchedApart bin hookBin repo
                    git repo ["worktree", "remove", launched.work]

                    relayed <- succeeded =<< state bin repo relaySuccessor

                    relayed `shouldSatisfy` elem ("successor dir: " <> Text.pack repo.work)

            describe "bind each agent to its run, wherever its hooks fire" $ do
                it
                    "record the main session's worker spawn and hand-back in the run its init bound it to"
                    $ \repo -> do
                        run <- initBound bin hookBin repo Null repo ["--notes", repo.notes]
                        _ <- succeeded =<< state bin repo ["record", "fuel.set", "balanced"]
                        _ <- succeeded =<< state bin repo ["record", "gather.research"]

                        said <- workerAt hookBin repo Null "w1"

                        said `shouldSatisfy` mentions ("run " <> run <> ": recorded event")
                        loggedTypes bin repo
                            `shouldReturnContaining` ["gather/research.spawned", "gather/research.handed_back"]

                it "record a 10x session's, whose run is outside the repo its hooks fire in" $ \repo -> do
                    let tenX = repo.root </> "tenx"
                    createDirectory tenX
                    git repo {work = tenX} ["init", "-q"]
                    run <-
                        initBound
                            bin
                            hookBin
                            repo
                            Null
                            repo {work = tenX}
                            ["--notes", tenX, "--flow", "10x"]
                    _ <- succeeded =<< state bin repo {work = tenX} ["record", "gather.research"]

                    said <- workerAt hookBin repo Null "w1"

                    said `shouldSatisfy` mentions ("run " <> run <> ": recorded event")
                    loggedTypes bin repo {work = tenX}
                        `shouldReturnContaining` ["gather/research.spawned", "gather/research.handed_back"]

                it
                    "record a child engineer's worker spawn in its own run, not its parent's, at depth 1"
                    $ \repo -> do
                        (engineer, w1) <- childEngineer bin hookBin repo
                        _ <- succeeded =<< state bin w1 ["record", "gather.research"]
                        before <- logLines bin repo

                        said <-
                            succeeded
                                =<< hook hookBin repo "spawn" (spawnedAs repo engineer "researcher" "w2")

                        after <- logLines bin repo
                        said `shouldSatisfy` mentions "gather/research.spawned"
                        loggedTypes bin w1 `shouldReturnContaining` ["gather/research.spawned"]
                        after `shouldBe` before

                it
                    "record a depth-2 worker's hand-back made before its spawner's hook bound it, as a foreground one is"
                    $ \repo -> do
                        (engineer, w1) <- childEngineer bin hookBin repo
                        _ <- succeeded =<< state bin w1 ["record", "gather.research"]
                        _ <-
                            succeeded
                                =<< hook hookBin repo "spawn" (spawnedAs repo engineer "researcher" "w2")

                        early <-
                            succeeded
                                =<< hook
                                    hookBin
                                    repo
                                    "handback"
                                    (reportedBy repo (worker "w2" "researcher") researched)
                        bound <-
                            succeeded
                                =<< hook hookBin repo "bind" (spawnResult repo engineer "researcher" "w2")

                        early `shouldBe` []
                        bound `shouldSatisfy` mentions "state: recorded"
                        loggedTypes bin w1
                            `shouldReturnContaining` ["gather/research.spawned", "gather/research.handed_back"]

                it
                    "record a depth-2 worker's hand-back made after its spawner's hook bound it, as a background one is"
                    $ \repo -> do
                        (engineer, w1) <- childEngineer bin hookBin repo
                        _ <- succeeded =<< state bin w1 ["record", "gather.research"]
                        _ <-
                            succeeded
                                =<< hook hookBin repo "spawn" (spawnedAs repo engineer "researcher" "w2")

                        _ <-
                            succeeded
                                =<< hook hookBin repo "bind" (spawnResult repo engineer "researcher" "w2")
                        back <-
                            succeeded
                                =<< hook
                                    hookBin
                                    repo
                                    "handback"
                                    (reportedBy repo (worker "w2" "researcher") researched)

                        back `shouldSatisfy` mentions "state: recorded"
                        loggedTypes bin w1
                            `shouldReturnContaining` ["gather/research.spawned", "gather/research.handed_back"]

                it
                    "hold a child engineer's hand-back while its worker is at work, and hand it back once the worker returned"
                    $ \repo -> do
                        (engineer, w1) <- childEngineer bin hookBin repo
                        _ <-
                            succeeded
                                =<< state bin w1 ["override", "await_ci", "the", "test", "starts", "here"]
                        _ <-
                            succeeded
                                =<< hook hookBin repo "spawn" (spawnedAs repo engineer "researcher" "r1")
                        _ <-
                            succeeded
                                =<< hook hookBin repo "bind" (spawnResult repo engineer "researcher" "r1")
                        before <- logLines bin repo

                        held <- succeeded =<< state bin w1 ["next"]
                        heldUp <- logLines bin repo
                        _ <-
                            succeeded
                                =<< hook
                                    hookBin
                                    repo
                                    "handback"
                                    (reportedBy repo (worker "r1" "researcher") researched)
                        released <- succeeded =<< state bin w1 ["next"]
                        after <- logLines bin repo

                        take 1 held
                            `shouldBe` [ "AWAIT worker researcher (spawned at event 5) - end your turn; its hand-back wakes you"
                                       ]
                        held
                            `shouldSatisfy` mentions
                                "state handback: researcher (spawned at event 5) is still at work - its hand-back is not recorded"
                        heldUp `shouldBe` before
                        take 1 released `shouldSatisfy` mentions "HANDBACK AWAIT ci"
                        after `shouldSatisfy` (> before)

                it
                    "record a child engineer's own hand-back in its parent's log by its state call, its hand-back hook adding nothing"
                    $ \repo -> do
                        (engineer, w1) <- childEngineer bin hookBin repo

                        _ <- succeeded =<< state bin w1 ["stop", "failed", "no", "access"]
                        once <- logLines bin repo
                        hooked <-
                            succeeded
                                =<< hook hookBin repo "handback" (reportedBy repo engineer "FAILED no access\n")
                        after <- logLines bin repo

                        loggedTypes bin repo `shouldReturnContaining` ["handed_back"]
                        (hooked, after) `shouldBe` ([], once)

                it
                    "record a child engineer's handover in its parent's log, whose next resumes it as a fresh engineer"
                    $ \repo -> do
                        (engineer, w1) <- childEngineer bin hookBin repo

                        said <-
                            succeeded
                                =<< state
                                    bin
                                    w1
                                    ["handover", "--reason", "user", "--summary", "s", "--next", "go on"]
                        -- The hand-back the handover prints, recorded by the parent's hook.
                        let handback =
                                take 2 (drop 1 (dropWhile (not . Text.isPrefixOf "hand back these lines") said))
                        _ <-
                            succeeded
                                =<< hook hookBin repo "handback" (reportedBy repo engineer (Text.unlines handback))
                        advised <- succeeded =<< state bin repo ["next"]

                        loggedTypes bin repo `shouldReturnContaining` ["gone"]
                        take 1 advised
                            `shouldSatisfy` mentions "handed over (user): a fresh engineer with its spawn prompt"

            describe "route each agent's state calls to its run" $ do
                it
                    "deny a child engineer's state call from its parent's checkout, naming the cd to its own worktree"
                    $ \repo -> do
                        (engineer, w1) <- childEngineer bin hookBin repo
                        top <- Text.strip . Text.pack <$> gitOut w1 ["rev-parse", "--show-toplevel"]

                        said <-
                            succeeded =<< hook hookBin repo "route" (ranIn repo engineer "state next")

                        replyField "decision" said `shouldBe` Just "deny"
                        replyField "reason" said
                            `shouldSatisfy` maybe False (("fix: cd " <> top <> " && state next\n") `Text.isSuffixOf`)

                it "let a child engineer's state call run once it cds to its own worktree" $ \repo -> do
                    (engineer, w1) <- childEngineer bin hookBin repo

                    said <-
                        succeeded
                            =<< hook
                                hookBin
                                repo
                                "route"
                                (ranIn repo engineer ("cd " <> Text.pack w1.work <> " && state next"))

                    said `shouldBe` []

                it "let an agent bound to no run call state anywhere" $ \repo -> do
                    _ <- drive bin repo []

                    said <-
                        succeeded
                            =<< hook hookBin repo "route" (ranIn repo (worker "e9" "engineer") "state next")

                    said `shouldBe` []

            describe "hold a lead's writes until its run starts" $ do
                it "deny a typed /engineer's edit before its state init, naming the init" $ \repo -> do
                    _ <- succeeded =<< hook hookBin repo "begin" (typed repo "engineer")

                    said <- succeeded =<< hook hookBin repo "route" (edited repo Null)

                    replyField "decision" said `shouldBe` Just "deny"
                    replyField "reason" said
                        `shouldSatisfy` maybe
                            False
                            ( "fix: state init --notes \"/tmp/engineer-<owner>-<repo>-<slug>/\"\n"
                                `Text.isSuffixOf`
                            )

                it
                    "deny a typed /engineer's edit in a worktree whose live run binds no session, naming the init that resumes it"
                    $ \repo -> do
                        run <- startedRun bin repo
                        _ <- succeeded =<< hook hookBin repo "begin" (typed repo "engineer")

                        said <- succeeded =<< hook hookBin repo "route" (edited repo Null)

                        replyField "reason" said
                            `shouldSatisfy` maybe
                                False
                                ( ( "fix: state init --resume "
                                        <> run
                                        <> "  # takes run "
                                        <> run
                                        <> " over and binds this session; run state init alone: it binds you only when its call succeeds, and a piped or filtered init binds none\nfix: state init --notes \"/tmp/engineer-<owner>-<repo>-<slug>/\"  # a new run\n"
                                  )
                                    `Text.isSuffixOf`
                                )

                it
                    "let a typed /engineer edit once the init the deny names resumed the live run and bound it"
                    $ \repo -> do
                        run <- startedRun bin repo
                        _ <- succeeded =<< hook hookBin repo "begin" (typed repo "engineer")
                        let argv = ["--notes", repo.notes]
                            command = "cd " <> repo.work <> " && state init " <> unwords argv
                        printed <- succeeded =<< state bin repo ("init" : argv)
                        _ <- succeeded =<< hook hookBin repo "bind" (ranShell repo Null command printed)

                        said <- succeeded =<< hook hookBin repo "route" (edited repo Null)

                        (take 1 printed, said) `shouldBe` (["resumed " <> run], [])

                it
                    "deny a typed /10x-engineer's commit before its state init, naming the 10x's init"
                    $ \repo -> do
                        _ <- succeeded =<< hook hookBin repo "begin" (typed repo "10x-engineer")

                        said <-
                            succeeded =<< hook hookBin repo "route" (ranIn repo Null "git commit -m x")

                        replyField "decision" said `shouldBe` Just "deny"
                        replyField "reason" said
                            `shouldSatisfy` maybe False ("fix: state init --notes \"$PWD\" --flow 10x" `Text.isInfixOf`)

                it
                    "deny the edit of a root session started as review-lead before its state init, naming the review's init"
                    $ \repo -> do
                        said <-
                            succeeded
                                =<< hook hookBin repo "route" (startedAs "review-lead" (edited repo Null))

                        replyField "decision" said `shouldBe` Just "deny"
                        replyField "reason" said
                            `shouldSatisfy` maybe
                                False
                                ( "fix: state init --notes \"/tmp/review-<owner>-<repo>-<slug>/\" --flow review --pr \"<pr-url>\"\n"
                                    `Text.isSuffixOf`
                                )

                it "let a root review-lead edit once its state init bound it" $ \repo -> do
                    _ <-
                        initBound
                            bin
                            hookBin
                            repo
                            Null
                            repo
                            ["--notes", repo.notes, "--flow", "review", "--base", "main"]

                    said <-
                        succeeded
                            =<< hook hookBin repo "route" (startedAs "review-lead" (edited repo Null))

                    said `shouldBe` []

                it
                    "let a root session started as a role that leads no flow edit, as OpenCode's build"
                    $ \repo -> do
                        said <-
                            succeeded =<< hook hookBin repo "route" (startedAs "build" (edited repo Null))

                        said `shouldBe` []

                it "log the goal typed with /engineer as its run's goal, which the packet shows" $ \repo -> do
                    _ <-
                        succeeded
                            =<< hook hookBin repo "begin" (typedWith repo "engineer" (String "fix  the build"))
                    _ <- initBound bin hookBin repo Null repo ["--notes", repo.notes]

                    resumed <- succeeded =<< state bin repo ["resume"]

                    filter (Text.isPrefixOf "goal: ") resumed `shouldBe` ["goal: fix  the build"]

                it "log a spawned engineer's brief as its run's goal, which the packet shows" $ \repo -> do
                    parent <- tenXAtFanOut bin repo
                    _ <-
                        succeeded =<< hook hookBin repo "spawn" (spawnedAs repo Null "engineer" "e1")
                    _ <-
                        succeeded =<< hook hookBin repo "bind" (spawnResult repo Null "engineer" "e1")
                    w1 <- worktreeAt repo (repo.work </> ".claude" </> "worktrees" </> "w1") "w1"
                    _ <-
                        initBound
                            bin
                            hookBin
                            repo
                            (worker "e1" "engineer")
                            w1
                            ["--notes", repo.root </> "n1", "--parent", Text.unpack parent, "--task", "t1"]

                    resumed <- succeeded =<< state bin w1 ["resume"]

                    filter (Text.isPrefixOf "goal: ") resumed `shouldBe` ["goal: state brief"]

                it "refuse a handover with no goal, then take it once the goal is logged" $ \repo -> do
                    _ <- startedRun bin repo
                    before' <- logLines bin repo

                    refused <- state bin repo contextHandover
                    after <- logLines bin repo
                    _ <-
                        succeeded =<< state bin repo ["record", "instructed", "goal", "fix the build"]
                    taken <- succeeded =<< state bin repo contextHandover

                    ( refused.code
                        , filter (Text.isPrefixOf "fix: ") refused.err
                        , after
                        , drop 1 taken
                        )
                        `shouldBe` ( 2
                                   , ["fix: state record instructed goal '<the user's request, word for word>'"]
                                   , before'
                                   , ["next: state next"]
                                   )

                it
                    "refuse an unreviewed context handover, showing the index, then take it by its fix line as written"
                    $ \repo -> do
                        _ <- drive bin repo []
                        _ <-
                            succeeded =<< state bin repo ["record", "instructed", "goal", "fix the build"]
                        before' <- logLines bin repo

                        refused <-
                            state
                                bin
                                repo
                                [ "handover"
                                , "--reason"
                                , "context"
                                , "--summary"
                                , "it's half done"
                                , "--next"
                                , "go on"
                                ]
                        after <- logLines bin repo
                        taken <- case [fix | line <- refused.err, Just fix <- [Text.stripPrefix "fix: " line]] of
                            [fix] -> succeeded =<< shellLine bin repo fix
                            fixes -> fail ("not one fix line: " <> show fixes)

                        ( refused.code
                            , any (Text.isPrefixOf "core [") refused.err
                            , after
                            , any (Text.isPrefixOf "handover ") taken
                            )
                            `shouldBe` (2, True, before', True)

                it "let a typed /engineer edit and commit once its state init bound it" $ \repo -> do
                    _ <- succeeded =<< hook hookBin repo "begin" (typed repo "engineer")
                    _ <- initBound bin hookBin repo Null repo ["--notes", repo.notes]

                    said <-
                        traverse
                            (succeeded <=< hook hookBin repo "route")
                            [edited repo Null, ranIn repo Null "git add . && git commit -m x"]

                    said `shouldBe` [[], []]

                it "deny an unbound spawned engineer's push, pointing at its prompt's init line" $ \repo -> do
                    said <-
                        succeeded
                            =<< hook
                                hookBin
                                repo
                                "route"
                                (ranIn repo (worker "e9" "engineer") "git push -u origin HEAD")

                    replyField "decision" said `shouldBe` Just "deny"
                    replyField "reason" said
                        `shouldSatisfy` maybe
                            False
                            ("fix: run the `state init` line in your prompt, as written\n" `Text.isSuffixOf`)

                it
                    "deny a subagent's state init that would start a user's run, naming --parent, then --child with no parent run"
                    $ \repo -> do
                        said <-
                            succeeded
                                =<< hook
                                    hookBin
                                    repo
                                    "route"
                                    ( ranIn
                                        repo
                                        (worker "e9" "engineer")
                                        ("state init --notes " <> Text.pack repo.notes)
                                    )

                        replyField "decision" said `shouldBe` Just "deny"
                        replyField "reason" said
                            `shouldSatisfy` maybe
                                False
                                ( "fix: rerun it with --parent <run> from your brief, plus --task <id> under a fan-out; with no parent run, with --child\n"
                                    `Text.isSuffixOf`
                                )

                it
                    "let a subagent init with --child or --parent, and a top-level session with neither"
                    $ \repo -> do
                        let notes = "state init --notes " <> Text.pack repo.notes
                        said <-
                            traverse
                                (succeeded <=< hook hookBin repo "route")
                                [ ranIn repo (worker "e9" "engineer") (notes <> " --child")
                                , ranIn repo (worker "e9" "engineer") (notes <> " --parent r1 --task t1")
                                , ranIn repo Null notes
                                ]

                        said `shouldBe` [[], [], []]

                it "never gate a plain session or an implementer" $ \repo -> do
                    said <-
                        traverse
                            (succeeded <=< hook hookBin repo "route")
                            [ edited repo Null
                            , ranIn repo Null "git commit -m x"
                            , edited repo (worker "i1" "implementer")
                            ]

                    said `shouldBe` [[], [], []]

            describe "tell how work begins" $ do
                let twoSlices =
                        Record ["fuel.set", "balanced"]
                            : toSliceStep
                                <> [ Slicing ["add", "s1", "Build", "one"]
                                   , Slicing ["add", "s2", "Build", "two"]
                                   , Record ["slice.done"]
                                   ]
                    sliceBrief repo slice = succeeded =<< state bin repo ["brief", "implementer", "--slice", slice]
                    spawnSlice repo agent brief =
                        succeeded
                            =<< hook
                                hookBin
                                repo
                                "spawn"
                                (spawnedWith repo "implementer" agent (Text.unlines brief))
                    begin repo agent =
                        replyField "context"
                            <$> ( succeeded
                                    =<< hook hookBin repo "begin" (agentStarted repo (worker agent "implementer"))
                                )
                it "tell a spawned engineer its run starts at its prompt's init line" $ \repo -> do
                    said <-
                        succeeded
                            =<< hook hookBin repo "begin" (agentStarted repo (worker "e1" "engineer"))

                    replyField "context" said
                        `shouldSatisfy` maybe False ("the `state init` line" `Text.isInfixOf`)

                it
                    "give two implementers spawned one at a time each its own slice, kept when one resumes"
                    $ \repo -> do
                        _ <- drive bin repo twoSlices
                        [one, two] <- traverse (sliceBrief repo) ["s1", "s2"]

                        _ <- spawnSlice repo "i1" one
                        first <- begin repo "i1"
                        _ <- spawnSlice repo "i2" two
                        resumed <- begin repo "i1"
                        second <- begin repo "i2"

                        [first, resumed, second] `shouldBe` map (Just . Text.unlines) [one, one, two]

                it
                    "give an implementer started while two slices are open the state brief --self line, which lists both"
                    $ \repo -> do
                        _ <- drive bin repo twoSlices
                        [one, two] <- traverse (sliceBrief repo) ["s1", "s2"]
                        _ <- spawnSlice repo "i1" one
                        _ <- spawnSlice repo "i2" two

                        said <- begin repo "i1"
                        refused <- state bin repo ["brief", "--self"]

                        said `shouldSatisfy` maybe False ("`state brief --self`" `Text.isInfixOf`)
                        filter ("fix: " `Text.isPrefixOf`) refused.err
                            `shouldBe` [ "fix: state brief implementer --slice s1"
                                       , "fix: state brief implementer --slice s2"
                                       ]

                it "tell a typed /engineer it begins with state" $ \repo -> do
                    said <- succeeded =<< hook hookBin repo "begin" (typed repo "engineer")

                    replyField "context" said
                        `shouldSatisfy` maybe False ("`state init ...`" `Text.isInfixOf`)

-- | One call of the binary: its exit code and its output, line by line.
data Ran = Ran {code :: Int, out :: [Text], err :: [Text]}

state :: FilePath -> Repo -> [String] -> IO Ran
state bin repo = stateIn bin repo ""

{- | Every call's store is a throwaway temp one, so it skips the fsyncs that
would cost each call ~4ms.
-}
stateIn :: FilePath -> Repo -> String -> [String] -> IO Ran
stateIn bin repo stdin argv = do
    (exit, out, err) <-
        readCreateProcessWithExitCode
            (proc bin ("--store-durability" : "unsynced" : argv))
                { cwd = Just repo.work
                , env = Just repo.env
                }
            stdin
    let code = case exit of
            ExitSuccess -> 0
            ExitFailure n -> n
    pure (Ran code (Text.lines (Text.pack out)) (Text.lines (Text.pack err)))

-- | One @state-hook <name>@ call, fed the hook event on stdin.
hook :: FilePath -> Repo -> String -> String -> IO Ran
hook bin repo name stdin = stateIn bin repo stdin [name]

sessionStart :: Repo -> String
sessionStart = sessionFrom "startup"

-- | The lead's session starting for this reason: startup, resume, compact or clear.
sessionFrom :: Text -> Repo -> String
sessionFrom = sessionIn "s1"

-- | 'sessionFrom' in this session.
sessionIn :: Text -> Text -> Repo -> String
sessionIn session source repo =
    hookEventIn
        session
        repo
        Null
        [ "event" .= String "sessionStart"
        , "source" .= String source
        , "request_model" .= Null
        ]

-- | A subagent of this role hands back @READY@.
handedBack :: Repo -> Text -> String
handedBack repo role = reportedBack repo role (ready "")

-- | Implementer @i1@ hands back @READY@: its id apart from @a1@, a researcher the drives spawn.
implementerBack :: Repo -> String
implementerBack repo = reportedBy repo (worker "i1" "implementer") (ready "")

-- | A subagent of this role hands back this message.
reportedBack :: Repo -> Text -> Text -> String
reportedBack repo role = reportedBy repo (worker "a1" role)

-- | This subagent hands back this message, its hook firing in the repo's worktree.
reportedBy :: Repo -> Value -> Text -> String
reportedBy repo agent = reportedUsing repo agent Null

-- | This subagent hands back this message, having used these tokens (@Null@: unknown).
reportedUsing :: Repo -> Value -> Value -> Text -> String
reportedUsing repo agent usage message =
    hookEvent
        repo
        agent
        [ "event" .= String "beforeTool"
        , "tool" .= String "handback"
        , "call" .= Null
        , "input" .= object ["message" .= String message]
        , "history" .= ([] :: [Text])
        , "usage" .= usage
        ]

-- | This agent stops, these agents running in its session.
stoppedWith :: Repo -> Value -> [Text] -> String
stoppedWith repo agent running = stoppedSaying repo agent running Null

-- | 'stoppedWith', the agent leaving this closing message (@Null@: none).
stoppedSaying :: Repo -> Value -> [Text] -> Value -> String
stoppedSaying repo agent running message = stoppedAfter repo agent running message []

-- | 'stoppedSaying', after these watchdog waits in its last turn.
stoppedAfter :: Repo -> Value -> [Text] -> Value -> [Value] -> String
stoppedAfter repo agent running message waits =
    hookEvent
        repo
        agent
        [ "event" .= String "agentStop"
        , "running" .= running
        , "usage" .= Null
        , "final_message" .= message
        , "waits" .= waits
        ]

-- | This agent's request failing for good, of this neutral kind, with this text.
erredWith :: Repo -> Value -> Text -> Text -> String
erredWith repo agent kind detail =
    hookEvent
        repo
        agent
        ["event" .= String "agentError", "error_type" .= kind, "detail" .= detail]

-- | The session ending for this neutral reason, its lead's context peak 180000 tokens.
sessionEndedFor :: Repo -> Text -> String
sessionEndedFor repo reason =
    hookEvent
        repo
        Null
        [ "event" .= String "sessionEnded"
        , "reason" .= reason
        , "context_peak_tokens" .= (180000 :: Int)
        ]

-- | The run's span events, each its type and payload, in log order.
spanEvents :: Repo -> Text -> IO [(Text, Value)]
spanEvents = eventsOf ["span_started", "span_ended"]

-- | The run's events of these types, each its type and payload, in log order.
eventsOf :: [Text] -> Repo -> Text -> IO [(Text, Value)]
eventsOf kinds repo run =
    ( \rows ->
        [ (kind, payload)
        | (_, _, kind, _, _, _, _, raw) <- rows
        , kind `elem` kinds
        , Just payload <- [Aeson.decodeStrictText raw]
        ]
    )
        <$> storedRows repo run

-- | A key of a JSON object; none of any other value.
field :: Aeson.Key -> Value -> Maybe Value
field key = \case
    Object fields -> KeyMap.lookup key fields
    _ -> Nothing

-- | A subagent, by its id and role, as the hook payload names it.
worker :: Text -> Text -> Value
worker agentId role = object ["id" .= agentId, "role" .= role]

-- | The lead spawns a subagent @a1@ of this role.
spawned :: Repo -> Text -> String
spawned repo role = spawnedAs repo Null role "a1"

-- | The lead spawns a subagent of this role that will be this child, with this prompt.
spawnedWith :: Repo -> Text -> Text -> Text -> String
spawnedWith repo role child prompt =
    hookEvent
        repo
        Null
        [ "event" .= String "beforeTool"
        , "tool" .= String "delegate"
        , "call" .= spawnCall child
        , "input" .= object ["subagent_type" .= role, "prompt" .= prompt]
        , "history" .= ([] :: [Text])
        , "usage" .= Null
        ]

{- | This agent (the lead: @Null@) spawns a subagent of this role that will
be this child, by the call 'spawnCall' names.
-}
spawnedAs :: Repo -> Value -> Text -> Text -> String
spawnedAs repo agent role child =
    hookEvent
        repo
        agent
        [ "event" .= String "beforeTool"
        , "tool" .= String "delegate"
        , "call" .= spawnCall child
        , "input" .= object ["subagent_type" .= role, "prompt" .= String "state brief"]
        , "history" .= ([] :: [Text])
        , "usage" .= Null
        ]

{- | The tool call spawning this child: its spawn and its result share it.
Named by the child, which the harness tells only in the result, so a test
pairs the two.
-}
spawnCall :: Text -> Text
spawnCall child = "toolu_" <> child

{- | This agent's spawn of a subagent of this role done, its result naming the
subagent's id: a PostToolUse on Agent (contract/fixtures/live-run.json).
-}
spawnResult :: Repo -> Value -> Text -> Text -> String
spawnResult repo agent role child =
    hookEvent
        repo
        agent
        [ "event" .= String "afterTool"
        , "tool" .= String "delegate"
        , "call" .= spawnCall child
        , "input"
            .= object
                [ "description" .= String "a worker"
                , "prompt" .= String "state brief"
                , "subagent_type" .= role
                , "run_in_background" .= False
                ]
        , "output"
            .= object ["status" .= String "completed", "agentId" .= child, "agentType" .= role]
        , "context" .= Null
        ]

{- | @cd <dir> && state init <args>@, run in @dir@ by this agent, whose hooks
fire in @at@'s worktree; then its PostToolUse on Bash binds it. The run's id.
-}
initBound ::
    FilePath -> FilePath -> Repo -> Value -> Repo -> [String] -> IO Text
initBound bin hookBin at agent dir argv = do
    printed <- succeeded =<< state bin dir ("init" : argv)
    let command = "cd " <> dir.work <> " && state init " <> unwords argv
    _ <- succeeded =<< hook hookBin at "bind" (ranShell at agent command printed)
    case printed of
        [line, _, "next: state next"] | Just run <- Text.stripPrefix "started " line -> pure run
        other -> fail ("not started: " <> show other)

-- | This agent's shell command done, printing these lines: a PostToolUse on Bash.
ranShell :: Repo -> Value -> String -> [Text] -> String
ranShell = ranShellIn "s1"

-- | 'ranShell' in this session.
ranShellIn :: Text -> Repo -> Value -> String -> [Text] -> String
ranShellIn session repo agent command printed = shellDone session repo agent command printed Null

{- | The lead's call of this tool, by this call id, with this input, done in
this session at this context size.
-}
leadCalled :: Text -> Repo -> Text -> Text -> Value -> Int -> String
leadCalled session repo call tool input tokens =
    hookEventIn
        session
        repo
        Null
        [ "event" .= String "afterTool"
        , "tool" .= tool
        , "call" .= call
        , "input" .= input
        , "output" .= object []
        , "context" .= object ["tokens" .= tokens]
        ]

-- | 'goalRun', its @state init@ bound to the lead's session @s1@: the run's id.
boundGoalRun :: FilePath -> FilePath -> Repo -> IO Text
boundGoalRun bin hookBin repo =
    initBound
        bin
        hookBin
        repo
        Null
        repo
        ["--notes", repo.notes, "--goal", "ship the fix"]

{- | @state init --resume@ of this run by this session, bound to it by its
hook: what it printed.
-}
resumedBy :: Text -> FilePath -> FilePath -> Repo -> Text -> IO [Text]
resumedBy session bin hookBin repo run = do
    printed <- succeeded =<< state bin repo ["init", "--resume", Text.unpack run]
    let command = "state init --resume " <> Text.unpack run
    _ <-
        succeeded
            =<< hook hookBin repo "bind" (ranShellIn session repo Null command printed)
    pure printed

-- | A shell call's input: its command.
commandInput :: String -> Value
commandInput command = object ["command" .= command]

-- | The lead's shell command done, printing nothing, at this context size.
calledShell :: Repo -> String -> Value -> String
calledShell repo command = shellDone "s1" repo Null command []

-- | This agent's shell command done in this session, printing these lines, at this context size.
shellDone :: Text -> Repo -> Value -> String -> [Text] -> Value -> String
shellDone session repo agent command printed context =
    hookEventIn
        session
        repo
        agent
        [ "event" .= String "afterTool"
        , "tool" .= String "shell"
        , "call" .= Null
        , "input"
            .= object ["command" .= command, "description" .= String "start the run"]
        , "output"
            .= object
                [ "stdout" .= Text.unlines printed
                , "stderr" .= String ""
                , "interrupted" .= False
                ]
        , "context" .= context
        ]

{- | This agent spawns a researcher @w@, bound by the spawn's PostToolUse, which
hands back its report; every hook fires in the repo's worktree. What the
hand-back's hook replied.
-}
workerAt :: FilePath -> Repo -> Value -> Text -> IO [Text]
workerAt hookBin repo agent w = do
    _ <-
        succeeded =<< hook hookBin repo "spawn" (spawnedAs repo agent "researcher" w)
    _ <-
        succeeded =<< hook hookBin repo "bind" (spawnResult repo agent "researcher" w)
    succeeded
        =<< hook
            hookBin
            repo
            "handback"
            (reportedBy repo (worker w "researcher") researched)

{- | A 10x run at its fan-out in the repo's worktree, and the engineer @e1@ it
spawned for task @t1@, whose hooks fire in the 10x's worktree: it ran its
brief's @cd <w1> && state init ...@ there, its notes in @n1@. The engineer,
and its worktree @w1@.
-}
childEngineer :: FilePath -> FilePath -> Repo -> IO (Value, Repo)
childEngineer bin hookBin repo = do
    parent <- tenXAtFanOut bin repo
    -- Inside the parent's checkout, as Claude Code puts a worktree: a path prefix of none.
    w1 <- worktreeAt repo (repo.work </> ".claude" </> "worktrees" </> "w1") "w1"
    let engineer = worker "e1" "engineer"
    _ <-
        initBound
            bin
            hookBin
            repo
            engineer
            w1
            ["--notes", repo.root </> "n1", "--parent", Text.unpack parent, "--task", "t1"]
    pure (engineer, w1)

-- | The event types the worktree's run holds.
loggedTypes :: FilePath -> Repo -> IO [Text]
loggedTypes bin repo =
    (\rows -> [kind | Just (String kind) <- map (column "type") rows])
        <$> dumped bin repo

-- | A column of a row as @state dump@ prints it.
column :: Text -> Text -> Maybe Value
column key row =
    Aeson.decodeStrictText row >>= \case
        Object columns -> KeyMap.lookup (Key.fromText key) columns
        _ -> Nothing

-- | The worktree's run's rows as @state dump@ prints them, one JSON object a line.
dumped :: FilePath -> Repo -> IO [Text]
dumped bin repo = runOf bin repo >>= dumpOf bin repo

-- | A run's rows as @state dump@ prints them.
dumpOf :: FilePath -> Repo -> Text -> IO [Text]
dumpOf bin repo run = succeeded =<< state bin repo ["dump", Text.unpack run]

-- | The worktree's run's id, as @state show@ names it.
runOf :: FilePath -> Repo -> IO Text
runOf bin repo =
    (succeeded =<< state bin repo ["show"]) >>= \case
        shown : _
            | Just named <- Text.stripPrefix "run: " shown ->
                pure (Text.takeWhile (/= ' ') named)
        other -> fail ("no run shown: " <> show other)

{- | The query of a packet line's @state sql "<query>"@, its shell
escapes undone: what @state sql@ would be handed.
-}
sqlLoaded :: Text -> Maybe Text
sqlLoaded packetLine = case Text.breakOn "state sql \"" packetLine of
    (_, "") -> Nothing
    (_, found) ->
        unescaped <$> (Text.stripSuffix "\"" =<< Text.stripPrefix "state sql \"" found)
  where
    unescaped raw = case Text.breakOn "\\" raw of
        (done, rest) -> case Text.uncons (Text.drop 1 rest) of
            Just (c, more) -> done <> Text.singleton c <> unescaped more
            Nothing -> done

{- | The run store's file: the environment's @XDG_STATE_HOME@ is the repo's
own, never the user's.
-}
storeOf :: Repo -> FilePath
storeOf repo = repo.root </> ".local" </> "state" </> "state" </> "kernel-v2.db"

-- | An event row written by hand, at this seq, as another kernel would write it.
appendByHand :: Repo -> Text -> Int -> OlderEvent -> IO ()
appendByHand repo run n (OlderEvent version kind payload) = SQLite.withConnection (storeOf repo) $ \c ->
    SQLite.execute
        c
        "INSERT INTO events (run_id, seq, schema_version, type, time, data) VALUES (?, ?, ?, ?, ?, ?)"
        (run, n, version, kind, "2025-11-21T00:00:00.000Z" :: Text, payload)

{- | An event row's payload version rewritten by hand, at this seq, as
another kernel's store would hold it: its append-only trigger dropped first.
-}
replaceByHand :: Repo -> Text -> Int -> Int -> IO ()
replaceByHand repo run n version = SQLite.withConnection (storeOf repo) $ \c -> do
    SQLite.execute_ c "DROP TRIGGER events_no_update"
    SQLite.execute
        c
        "UPDATE events SET schema_version = ? WHERE run_id = ? AND seq = ?"
        (version, run, n)

-- | The run's rows as stored, every column but SQLite's position.
storedRows ::
    Repo ->
    Text ->
    IO [(Int, Int, Text, Text, Maybe Text, Maybe Text, Maybe Text, Text)]
storedRows repo run = SQLite.withConnection (storeOf repo) $ \c ->
    SQLite.query
        c
        "SELECT seq, schema_version, type, time, session_id, head_sha, hook_digest, data FROM events WHERE run_id = ? ORDER BY seq"
        (SQLite.Only run)

-- | An event row's payload version, type and data.
data OlderEvent = OlderEvent Int Text Text

-- | The version, type and data of a @state dump@ line.
olderOf :: Text -> OlderEvent
olderOf line = case Aeson.decodeStrictText line of
    Just (Object row)
        | Just (Number version) <- KeyMap.lookup "schema_version" row
        , Just (String kind) <- KeyMap.lookup "type" row
        , Just payload <- KeyMap.lookup "data" row ->
            OlderEvent (round version) kind (decodeUtf8 (LBS8.toStrict (encode payload)))
    _ -> error ("not a dump line: " <> Text.unpack line)

-- | An event of payload version 2, which this kernel does not read.
olderEvent :: OlderEvent
olderEvent = OlderEvent 2 "fuel" "{}"

-- | Each expected entry is in the list.
shouldReturnContaining :: IO [Text] -> [Text] -> IO ()
shouldReturnContaining act expected = act >>= \got -> for_ expected (\e -> got `shouldContain` [e])

-- | This agent's shell command about to run, its hook firing in the repo's worktree.
ranIn :: Repo -> Value -> Text -> String
ranIn repo agent command =
    hookEvent
        repo
        agent
        [ "event" .= String "beforeTool"
        , "tool" .= String "shell"
        , "call" .= Null
        , "input" .= object ["command" .= command]
        , "history" .= ([] :: [Text])
        , "usage" .= Null
        ]

-- | The lead typing @/<skill>@.
typed :: Repo -> Text -> String
typed repo skill = typedWith repo skill Null

-- | The lead typing @/<skill> <args>@, the args as the harness gives them.
typedWith :: Repo -> Text -> Value -> String
typedWith repo skill args =
    hookEvent
        repo
        Null
        ["event" .= String "promptExpansion", "skill" .= skill, "args" .= args]

-- | This agent (the lead: @Null@) about to edit a file.
edited :: Repo -> Value -> String
edited repo agent =
    hookEvent
        repo
        agent
        [ "event" .= String "beforeTool"
        , "tool" .= String "edit"
        , "call" .= Null
        , "input" .= object ["file_path" .= String "README.md"]
        , "history" .= ([] :: [Text])
        , "usage" .= Null
        ]

-- | The lead's event, its root session started as this role (@claude --agent <role>@): its @lead_role@.
startedAs :: Text -> String -> String
startedAs role event = case Aeson.decodeStrictText (Text.pack event) of
    Just (Object fields) ->
        Text.unpack . decodeUtf8 . LBS8.toStrict . encode $
            Object (KeyMap.insert "lead_role" (String role) fields)
    _ -> error ("no hook event: " <> event)

-- | This subagent starting, its hook firing in the repo's worktree.
agentStarted :: Repo -> Value -> String
agentStarted repo agent = hookEvent repo agent ["event" .= String "agentStart"]

-- | A text field of the reply a hook printed.
replyField :: Aeson.Key -> [Text] -> Maybe Text
replyField key said = case Aeson.decodeStrictText (Text.concat said) of
    Just (Object fields) | Just (String value) <- KeyMap.lookup key fields -> Just value
    _ -> Nothing

-- | The session's transcript, as Claude Code names it: a file of the test's own, none until a test writes it.
transcriptOf :: Repo -> FilePath
transcriptOf repo = repo.root </> "s1.jsonl"

{- | The neutral hook event of the lead's (a @Null@ agent) or a subagent's
Claude Code session in the worktree, which it was launched in.
-}
hookEvent :: Repo -> Value -> [Pair] -> String
hookEvent = hookEventIn "s1"

-- | 'hookEvent' fired in this session.
hookEventIn :: Text -> Repo -> Value -> [Pair] -> String
hookEventIn session repo agent fields =
    -- aeson's bytes are UTF-8: as characters, they reach stdin as written.
    Text.unpack . decodeUtf8 . LBS8.toStrict . encode $
        object
            ( [ "session" .= String session
              , "cwd" .= repo.work
              , "agent" .= agent
              , "lead_role" .= Null
              , "harness" .= String "claude-code"
              , "transcript_path" .= transcriptOf repo
              , "launch_dir" .= repo.work
              ]
                <> fields
            )

mentions :: Text -> [Text] -> Bool
mentions needle = any (needle `Text.isInfixOf`)

logLines :: FilePath -> Repo -> IO Int
logLines bin repo = length <$> dumped bin repo

-- | The output of a call that must succeed.
succeeded :: Ran -> IO [Text]
succeeded ran
    | ran.code == 0 = pure ran.out
    | otherwise =
        []
            <$ expectationFailure
                ("exit " <> show ran.code <> ": " <> Text.unpack (Text.unlines ran.err))

-- | @init@ in the worktree's notes; the run's id.
startedRun :: FilePath -> Repo -> IO Text
startedRun bin repo = startedIn bin repo ["--notes", repo.notes]

-- | What a launcher asks before it starts a successor.
relaySuccessor :: [String]
relaySuccessor =
    [ "relay"
    , "successor"
    , "--session-name"
    , "engineer 1"
    , "--tmux-session"
    , "r1"
    , "--platform"
    , "linux"
    ]

{- | A run in the repo's worktree, handed over, whose lead was launched in a
worktree apart: that worktree.
-}
handedOverLaunchedApart :: FilePath -> FilePath -> Repo -> IO Repo
handedOverLaunchedApart bin hookBin repo = do
    launched <- worktreeAt repo (repo.root </> "launched") "launched"
    _ <-
        initBound
            bin
            hookBin
            launched
            Null
            repo
            ["--notes", repo.notes, "--goal", "ship it"]
    _ <- succeeded =<< state bin repo contextHandover
    pure launched

-- | 'startedRun' with the user's goal, as a handover needs one.
goalRun :: FilePath -> Repo -> IO Text
goalRun bin repo = startedIn bin repo ["--notes", repo.notes, "--goal", "ship the fix"]

-- | @init@ with these arguments; the run's id.
startedIn :: FilePath -> Repo -> [String] -> IO Text
startedIn bin repo argv =
    (succeeded =<< state bin repo ("init" : argv)) >>= \case
        [line, _, "next: state next"] | Just run <- Text.stripPrefix "started " line -> pure run
        other -> fail ("not started: " <> show other)

{- | The runs the projection law holds on, each set up in a fresh repo: an
engineer's that ran its path, with a gap and a stopgap, and a 10x's at its
fan-out, with tasks.
-}
lawRuns :: [(String, FilePath -> Repo -> IO ())]
lawRuns =
    [
        ( "an engineer run"
        , \bin repo -> do
            -- A stopgap is work, which a finished run refuses; a gap logs.
            _ <-
                drive
                    bin
                    repo
                    (Record ["stopgap", "a.b", "\"x\"", "--reason", "r"] : balancedPath)
            void
                ( succeeded
                    =<< state
                        bin
                        repo
                        ["record", "gap", "--source", "harness", "the plan step was slow"]
                )
        )
    , ("a 10x run at its fan-out", \bin repo -> void (tenXAtFanOut bin repo))
    ]

{- | A 10x run at its fan-out with tasks @t1@ and @t2@, @t2@ depending on
@t1@; the run's id.
-}
tenXAtFanOut :: FilePath -> Repo -> IO Text
tenXAtFanOut bin repo = do
    run <- startedIn bin repo ["--notes", repo.notes, "--flow", "10x"]
    for_
        (brokenDownTo [plainTask "t1" [], plainTask "t2" ["t1"]])
        (succeeded <=< state bin repo)
    pure run

-- | A child of a lead: its task, its worktree, its run's id, and its next action before it stopped.
data Stopped = Stopped {task :: Text, at :: Repo, run :: Text, going :: [Text]}

{- | A 10x lead shaped like 168e3d54 once its session died: an engineer
worker spawned on the lead and a child run per task, the lead's session
restarted, each child stopped to re-plan, then the lead stopped and
reopened. The lead's id and its stopped children.
-}
stoppedChildren ::
    FilePath -> FilePath -> Repo -> [Text] -> IO (Text, [Stopped])
stoppedChildren bin hookBin repo tasks = do
    parent <- startedIn bin repo ["--notes", repo.notes, "--flow", "10x"]
    for_
        (brokenDownTo [plainTask task [] | task <- tasks])
        (succeeded <=< state bin repo)
    children <- for tasks $ \task -> do
        let engineer = "e-" <> task
        _ <-
            succeeded
                =<< hook hookBin repo "spawn" (spawnedAs repo Null "engineer" engineer)
        _ <-
            succeeded
                =<< hook hookBin repo "bind" (spawnResult repo Null "engineer" engineer)
        at <- worktree repo ("w-" <> Text.unpack task)
        run <- childRun bin at parent ("n-" <> Text.unpack task) task
        Stopped task at run <$> (succeeded =<< state bin at ["next"])
    _ <- succeeded =<< hook hookBin repo "resume" (sessionFrom "resume" repo)
    for_ children $ \child -> succeeded =<< state bin child.at ["stop", "replan", "the", "lead", "died"]
    _ <- succeeded =<< state bin repo ["stop", "replan", "the", "lead", "died"]
    _ <-
        succeeded
            =<< state
                bin
                repo
                ["init", "--resume", Text.unpack parent, "--reopen", "a new epic goes on"]
    pure (parent, children)

-- | The lead's reopen of this task's stopped child.
reopenOf :: Text -> [String]
reopenOf task = ["retry", Text.unpack task, "--reopen", "--why", "the plan holds"]

-- | The child run a parent's brief starts for this task, its notes in @dir@ under the repo's root; its id.
childRun :: FilePath -> Repo -> Text -> FilePath -> Text -> IO Text
childRun bin repo parent dir task =
    startedIn
        bin
        repo
        [ "--notes"
        , repo.root </> dir
        , "--parent"
        , Text.unpack parent
        , "--task"
        , Text.unpack task
        ]

-- | A direct child of a parent at no fan-out, its notes in @dir@ under the repo's root; its id.
directChild :: FilePath -> Repo -> Text -> FilePath -> IO Text
directChild bin repo parent dir =
    startedIn
        bin
        repo
        ["--notes", repo.root </> dir, "--parent", Text.unpack parent]

-- | A 10x run at its fan-out with task t1's child started in its own worktree; the child's run id.
childAtWork :: FilePath -> Repo -> IO Text
childAtWork bin repo = do
    parent <- tenXAtFanOut bin repo
    w1 <- worktree repo "w1"
    childRun bin w1 parent "n1" "t1"

-- | A child run of a 10x fan-out in its own worktree, asking a Pick; that worktree and the question's id.
childQuestion :: FilePath -> Repo -> IO (Repo, Text)
childQuestion bin repo = do
    parent <- tenXAtFanOut bin repo
    w1 <- worktree repo "w1"
    _ <- childRun bin w1 parent "n1" "t1"
    (w1,) <$> askedQid bin w1 "Pick" ["which", "lib?"]

{- | Three runs, each in its own worktree and notes: the top 10x at its
fan-out, a 10x child on its task t1, at its own fan-out, and an engineer
grandchild on the child's task g1. Each child starts by its parent's brief
line.
-}
data Tree = Tree
    { top :: Text
    , mid :: Repo
    , midRun :: Text
    , midSpawn :: [Text]
    , grand :: Repo
    , grandRun :: Text
    , grandFirst :: [Text]
    }

treeOfRuns :: FilePath -> Repo -> IO Tree
treeOfRuns bin repo = do
    top <- startedIn bin repo ["--notes", repo.notes, "--flow", "10x"]
    _ <- brokenDown bin repo [(plainTask "t1" []) {flow = TenXFlow}]
    w1 <- worktree repo "w1"
    let mid = w1 {notes = repo.root </> "n1"}
    midRun <- briefedRun bin repo "10x" "t1" mid
    midSpawn <- brokenDown bin mid [plainTask "g1" []]
    w2 <- worktree repo "w2"
    let grand = w2 {notes = repo.root </> "n2"}
    grandRun <- briefedRun bin mid "engineer" "g1" grand
    grandFirst <- succeeded =<< state bin grand ["next"]
    pure Tree {top, mid, midRun, midSpawn, grand, grandRun, grandFirst}

-- | A 10x run's breakdown of these tasks, agreed and recorded; the @next@ after it.
brokenDown :: FilePath -> Repo -> [Task] -> IO [Text]
brokenDown bin repo tasks = do
    for_ (brokenDownTo tasks) (succeeded <=< state bin repo)
    succeeded =<< state bin repo ["next"]

-- | The calls that record an agreed breakdown of these tasks ('breakdownArgs').
brokenDownTo :: [Task] -> [[String]]
brokenDownTo = map (map Text.unpack) . breakdownArgs

-- | The child run the parent's brief for this role and task starts in the child's notes, by the brief's init line; its id.
briefedRun :: FilePath -> Repo -> String -> String -> Repo -> IO Text
briefedRun bin parent role task child = do
    brief <- succeeded =<< state bin parent ["brief", role, "--task", task]
    case map Text.unpack . Text.words <$> lastMaybe brief of
        Just ("state" : "init" : flags) ->
            startedIn
                bin
                child
                [if flag == "<dir>" then child.notes else flag | flag <- flags]
        other -> fail ("no init line: " <> show other)

{- | The child run the parent's brief starts, by these @state@ arguments,
from this directory ('briefedInit'). The child's id, and the worktree of its
own its @cd@ line names, where it runs.
-}
briefedChild ::
    FilePath -> Repo -> [String] -> Repo -> FilePath -> IO (Text, Repo)
briefedChild bin parent briefArgs from notes =
    briefedInit bin parent briefArgs from notes >>= \case
        [line, _, next]
            | Just run <- Text.stripPrefix "started " line
            , Just top <- ownWorktreeNamed next ->
                pure (run, parent {work = Text.unpack top, notes})
        other -> fail ("not started in a worktree of its own: " <> show other)

{- | What the parent's brief's one @state init@ line prints, run as written
by @sh@ from this directory, its @<dir>@ these notes and its @<branch>@
@main@: a line that names where it starts works from any directory.
-}
briefedInit :: FilePath -> Repo -> [String] -> Repo -> FilePath -> IO [Text]
briefedInit bin parent briefArgs from notes = do
    said <- succeeded =<< state bin parent briefArgs
    line <- case filter ("state init " `Text.isInfixOf`) said of
        [one] ->
            pure
                (Text.replace "<dir>" (Text.pack notes) (Text.replace "<branch>" "main" one))
        _ -> fail ("not one init line: " <> show said)
    succeeded =<< shellLine bin from line

{- | A shell line run by @sh@ in the repo's worktree, @state@ on its @PATH@
as the binary with the calls' store durability ('stateIn').
-}
shellLine :: FilePath -> Repo -> Text -> IO Ran
shellLine bin repo line = do
    sh <- fromMaybe (error "no sh on PATH") <$> findExecutable "sh"
    let dir = repo.root </> "state-bin"
    createDirectoryIfMissing False dir
    writeExecutable (dir </> "state") . unlines $
        ["#!" <> sh, "exec '" <> bin <> "' --store-durability unsynced \"$@\""]
    (exit, out, err) <-
        readCreateProcessWithExitCode
            (proc sh ["-c", Text.unpack line])
                { cwd = Just repo.work
                , env =
                    Just
                        [ (name, if name == "PATH" then dir <> ":" <> value else value)
                        | (name, value) <- repo.env
                        ]
                }
            ""
    let code = case exit of
            ExitSuccess -> 0
            ExitFailure n -> n
    pure (Ran code (Text.lines (Text.pack out)) (Text.lines (Text.pack err)))

{- | Every fork a run of each flow reaches whose children each start a run
of their own, as the brief's init line starts it ('View.forkedFlowOf'):
child runs, or agents whose role leads a flow, as the architect's
review-leads. The run's flow, the fork's place, the children's role and
their flow.
-}
childRunForks :: [(FlowName, Place, AgentRole, FlowName)]
childRunForks =
    [ (flow, place, role, child)
    | flow <- [minBound .. maxBound]
    , let g = graphOf flow
    , place <- Map.keys g.groupStates
    , Just runner <- [Fold.forkingRunner g (At place)]
    , let role = runnerRole runner
    , Just child <- [View.forkedFlowOf g (At place) role]
    ]

{- | How a run of this graph gets to the fork at this place, and what
@state brief@ then takes: a fan-out's fork by its breakdown of task @t1@,
whose brief it names; any other by an override.
-}
reachingFork :: OpenGraph -> Place -> ([[Text]], [Text])
reachingFork g place = case Fold.childFork g place of
    Just (_, scoped)
        | scoped.fan `elem` fanOuts ->
            let breakdown = stateNameText (qualify place.scope (breakdownName scoped.fan))
             in (
                    [ ["override", breakdown, "the", "plan", "is", "agreed"]
                    , taskAddArgs (plainTask "t1" [])
                    , ["record", breakdown <> ".done"]
                    ]
                , ["--task", "t1"]
                )
    _ ->
        ( [["override", stateNameText (placeName place), "the", "test", "starts", "here"]]
        , []
        )

{- | Where the lead runs a child's init line of this flow, from this repo:
a review run's line names the parent's worktree and cds there, so it runs
from outside it; any other starts where it runs, in the parent's worktree.
-}
initLineRunsIn :: FlowName -> Repo -> Repo
initLineRunsIn child repo = case child of
    ReviewFlow -> repo {work = repo.root}
    EngineerFlow -> repo
    TenXFlow -> repo
    ArchitectFlow -> repo

lastMaybe :: [a] -> Maybe a
lastMaybe = foldl (\_ line -> Just line) Nothing

-- | The fix a refused command prints, after what it refused and why.
fixOf :: FilePath -> Repo -> [String] -> IO Text
fixOf bin repo argv =
    state bin repo argv >>= \case
        Ran 2 [] [_, line] | Just fix <- Text.stripPrefix "fix: " line -> pure fix
        other ->
            fail
                ("not refused with a fix: " <> show (argv, other.code, other.out, other.err))

-- | A command the fix names by its verb, run in this worktree: it succeeds.
followed :: FilePath -> Text -> Repo -> [String] -> IO ()
followed bin fix repo argv = do
    take 1 argv
        `shouldSatisfy` all (\verb -> ("state " <> Text.pack verb) `Text.isInfixOf` fix)
    void (succeeded =<< state bin repo argv)

-- | @state ask --kind <kind> <question>@; the id it prints.
askedQid :: FilePath -> Repo -> String -> [String] -> IO Text
askedQid bin repo kind question = do
    asked : _ <- succeeded =<< state bin repo (["ask", "--kind", kind] <> question)
    pure (Text.drop (Text.length "asked ") asked)

-- | The plan the lead writes to the notes dir; its path.
writtenPlan :: Repo -> IO FilePath
writtenPlan repo = plan <$ writeFile plan "the plan"
  where
    plan = repo.notes </> "plan.md"

-- | @state task add@ of this task, every option given ('taskAddArgs').
taskAdd :: Task -> [String]
taskAdd = map Text.unpack . taskAddArgs

-- | A worktree of its own on a new branch, as a child runs in; the repo as seen from it.
worktree :: Repo -> String -> IO Repo
worktree repo name = worktreeAt repo (repo.root </> name) name

-- | The repo's calls under the C locale, whose charset is ASCII.
cLocale :: Repo -> Repo
cLocale = exporting "LC_ALL" "C"

-- | A worktree at this path, on a new branch of this name.
worktreeAt :: Repo -> FilePath -> String -> IO Repo
worktreeAt repo path name = do
    git repo ["worktree", "add", "-q", "-b", name, path]
    pure repo {work = path}

-- | Records in the parent a hand-back a child made by hand, not by its state, as the 10x pipes it in.
relay :: FilePath -> Repo -> [Text] -> IO ()
relay bin parent output = case dropWhile (not . ("HANDBACK " `Text.isPrefixOf`)) output of
    handback : run : _
        | Just report <- Text.stripPrefix "HANDBACK " handback ->
            void
                ( succeeded
                    =<< stateIn
                        bin
                        parent
                        (Text.unpack (Text.unlines [report, run]))
                        ["handback", "engineer"]
                )
    _ -> expectationFailure ("no hand-back in " <> show output)

-- | What a scenario does between two @state next@ calls.
data Act
    = Record [String]
    | -- | A role's hand-back on stdin, given the worktree's HEAD.
      Handback String (Text -> Text)
    | -- | A commit of one changed line.
      Commit
    | -- | The draft PR the scripted @gh@ reports from now on: @next@ records @draft.done@ from it.
      OpenPr
    | Override String
    | -- | The lead spawns a subagent of this role, as the spawn hook sees it.
      Spawn Text
    | -- | A subagent of this role hands back this message, as the hand-back hook sees it.
      HandsBack Text Text
    | -- | The lead asks the user a question of this kind, and the user answers it.
      AskUser String [String]
    | -- | The lead writes its plan to the notes dir and records @plan.done@.
      Planned
    | -- | @state slice@ with these arguments.
      Slicing [String]
    | -- | This slice's implementer's hand-back on stdin, given the worktree's HEAD.
      SliceHandback String (Text -> Text)
    | -- | This fix slice's fixer's hand-back on stdin, given the worktree's HEAD.
      FixerHandback String (Text -> Text)
    | -- | The lead merged this slice's branch: @state slice merged@ at the worktree's HEAD.
      Merged String
    | -- | The lead merged every fix slice: @state record fix.done@ at the worktree's HEAD.
      FixJoined
    | {- | A child review run of the run, with no hook: its requirement
      groups, the findings it keeps, then its triage's other arguments
      ('childReview').
      -}
      ChildReview [String] Int [String]

-- | An architect's engineer prompt picked to spawn on and written to the notes dir: the run is at the fork, no confirm.
spawnsOnPrompt :: Repo -> [Act]
spawnsOnPrompt repo =
    [ Record ["architect.prompt"]
    , Record ["prompt_kind.engineer"]
    , Record ["prompt_how.spawn"]
    , Record ["spawn/brief.written", repo.notes </> "prompt-store.md"]
    ]

{- | Starts the run, then each act and a @state next@ after it, every call
exiting 0. The @recorded@ lines they print, without their sequence numbers:
the run's path, the steps @next@ records itself included.
-}
drive :: FilePath -> Repo -> [Act] -> IO [Text]
drive bin repo acts = startedRun bin repo *> driveOn bin repo acts

-- | 'drive' on a run started already, such as a child its parent's brief started.
driveOn :: FilePath -> Repo -> [Act] -> IO [Text]
driveOn bin repo acts = do
    first <- next
    rest <- traverse (\act -> (<>) <$> perform act <*> next) acts
    pure (recorded (concat (first : rest)))
  where
    next = succeeded =<< state bin repo ["next"]
    perform = \case
        Record argv -> succeeded =<< state bin repo ("record" : argv)
        Handback role report -> do
            sha <- Text.strip . Text.pack <$> gitOut repo ["rev-parse", "HEAD"]
            succeeded =<< stateIn bin repo (Text.unpack (report sha)) ["handback", role]
        Commit -> [] <$ commitLine repo
        OpenPr -> [] <$ writeFile repo.prJson (pullRequest True "OPEN")
        Override to ->
            succeeded =<< state bin repo ["override", to, "the", "test", "starts", "here"]
        -- The spawn's PreToolUse, then its PostToolUse, which binds the worker.
        Spawn role ->
            (<>)
                <$> hooked "spawn" (spawned repo role)
                <*> hooked "bind" (spawnResult repo Null role "a1")
        HandsBack role message -> hooked "handback" (reportedBack repo role message)
        AskUser kind question -> do
            asked <- succeeded =<< state bin repo (["ask", "--kind", kind] <> question)
            case concatMap Text.words (take 1 asked) of
                ["asked", qid] -> succeeded =<< state bin repo ["answer", Text.unpack qid, "yes"]
                _ -> [] <$ expectationFailure ("no question asked: " <> show asked)
        Planned -> do
            path <- writtenPlan repo
            succeeded =<< state bin repo ["record", "plan.done", path]
        Slicing argv -> succeeded =<< state bin repo ("slice" : argv)
        SliceHandback slice report -> slicedBack "implementer" slice report
        FixerHandback slice report -> slicedBack "fixer" slice report
        Merged slice -> do
            sha <- Text.strip . Text.pack <$> gitOut repo ["rev-parse", "HEAD"]
            succeeded =<< state bin repo ["slice", "merged", slice, Text.unpack sha]
        FixJoined -> do
            sha <- Text.strip . Text.pack <$> gitOut repo ["rev-parse", "HEAD"]
            succeeded =<< state bin repo ["record", "fix.done", Text.unpack sha]
        ChildReview groups kept judgement -> [] <$ childReview bin repo groups kept judgement
    slicedBack role slice report = do
        sha <- Text.strip . Text.pack <$> gitOut repo ["rev-parse", "HEAD"]
        succeeded
            =<< stateIn
                bin
                repo
                (Text.unpack (report sha))
                ["handback", role, "--slice", slice]
    -- The context a hook replies with, line by line, as the CLI prints it.
    hooked name event = do
        hookBin <- getEnv "STATE_HOOK_BIN"
        said <- succeeded =<< hook hookBin repo name event
        pure (concatMap contextLines said)
    contextLines reply =
        maybe
            []
            (map (unstated . aboutNoRun) . Text.lines)
            (replyField "context" [reply])

{- | A child review run of the worktree's run, at its review fork, with no
hook: started by its brief's init line, run as written in the parent's
worktree, then reviewed ('reviewedIn') in the worktree of its own that
init names. Its @state next@ past @handback@ hands it back, which settles
the parent's await, and removes that worktree.
-}
childReview :: FilePath -> Repo -> [String] -> Int -> [String] -> IO ()
childReview bin repo groups kept judgement = do
    (_, lead) <-
        briefedChild
            bin
            repo
            ["brief", "review-lead"]
            repo
            (repo.root </> "review-notes")
    _ <- reviewedIn bin lead groups kept judgement
    doesDirectoryExist lead.work `shouldReturn` False

{- | The review run here, past its start: at Low, moved past its gather,
on a code tier, these requirement groups recorded, each reviewer it plants
sent and handed back by the lead's records, its blockers reviewer raising
this many findings ('childHandback'), triaged with these @triage.done@
arguments, each finding kept, then @handback.done@; what its @state next@
then prints.
-}
reviewedIn :: FilePath -> Repo -> [String] -> Int -> [String] -> IO [Text]
reviewedIn bin lead groups kept judgement = do
    let run = succeeded <=< state bin lead
    mapM_
        run
        [ ["record", "fuel.set", "low"]
        , ["override", "review_plan", "the sources are gathered"]
        , ["record", "review_plan.done", "code"] <> groups
        ]
    tasks <- run ["tasks"]
    let reviewers = map Text.unpack (plantedReviewers tasks)
    mapM_ (\reviewer -> run ["reviewer", "spawned", reviewer]) reviewers
    mapM_
        ( \reviewer ->
            succeeded
                =<< stateIn
                    bin
                    lead
                    (Text.unpack (childHandback kept tasks (Text.pack reviewer)))
                    [ "handback"
                    , Text.unpack (reviewerRole (Text.pack reviewer))
                    , "--reviewer"
                    , reviewer
                    ]
        )
        reviewers
    mapM_
        run
        [ ["record", "triage.done"] <> map Text.unpack (keeping kept) <> judgement
        , ["record", "handback.done"]
        ]
    run ["next"]

{- | A review run the user started here, past its start, moved by legal
moves alone, as a strict run must be: at Low, its gather ended by its
records, one requirement R1 in one group, on a code tier, each reviewer it
plants spawned and handed back clean by its hooks, triaged with
R1 met, then @handback.done@;
what its @state next@ then prints.
-}
strictlyReviewed :: FilePath -> Repo -> IO [Text]
strictlyReviewed bin repo = do
    hookBin <- getEnv "STATE_HOOK_BIN"
    let run = succeeded <=< state bin repo
        hooked name = succeeded <=< hook hookBin repo name
    _ <- strictlyAtPlan bin repo "READY\nThe facts.\n"
    -- A review with no parent plans on a live requirement.
    _ <- run ["requirement", "add", "--source", "plan", "The change holds"]
    _ <- run ["record", "review_plan.done", "code", "R1"]
    tasks <- run ["tasks"]
    for_ (plantedReviewers tasks) $ \reviewer -> do
        let role = reviewerRole reviewer
            agent = "a-" <> reviewer
        _ <-
            hooked
                "spawn"
                (spawnedWith repo role agent ("Reviewer: " <> reviewer <> "\nReview it.\n"))
        _ <- hooked "bind" (spawnResult repo Null role agent)
        hooked
            "handback"
            (reportedBy repo (worker agent role) (childHandback 0 tasks reviewer))
    mapM_
        run
        [["record", "triage.done", "--verdict", "R1=met"], ["record", "handback.done"]]
    run ["next"]

{- | A review run the user started here, past its start, at Low, moved by
legal moves alone to @review_plan@: its risk loop's skeptic hands back
this report by its hooks, a strict review planning on research. What its
@state next@ then prints.
-}
strictlyAtPlan :: FilePath -> Repo -> Text -> IO [Text]
strictlyAtPlan bin repo report = do
    hookBin <- getEnv "STATE_HOOK_BIN"
    let run = succeeded <=< state bin repo
        hooked name = succeeded <=< hook hookBin repo name
    mapM_ run [["record", "fuel.set", "low"], ["next"], ["record", "risk.research"]]
    _ <- hooked "spawn" (spawnedWith repo "skeptic" "a-skeptic" "Research it.\n")
    _ <- hooked "bind" (spawnResult repo Null "skeptic" "a-skeptic")
    _ <- hooked "handback" (reportedBy repo (worker "a-skeptic" "skeptic") report)
    mapM_ run [["record", "risk.enough"], ["record", "risk/notes.done"]]
    run ["next"]

unstated :: Text -> Text
unstated line = fromMaybe line (Text.stripPrefix "state: " line)

-- | A hook's line without the run it names, @run <id>: @.
aboutNoRun :: Text -> Text
aboutNoRun line = case Text.stripPrefix "run " line of
    Just rest
        | (_, after) <- Text.breakOn ": " rest
        , not (Text.null after) ->
            Text.drop 2 after
    _ -> line

-- | A context handover, its index reviewed.
contextHandover :: [String]
contextHandover =
    [ "handover"
    , "--reason"
    , "context"
    , "--summary"
    , "s"
    , "--next"
    , "go on"
    , "--reviewed"
    ]

{- | The @recorded <seq> <event> -> <state>@ lines of an output, and a hook's
@recorded event <seq> ...@ of a child's spawn or hand-back, without their
sequence numbers.
-}
recorded :: [Text] -> [Text]
recorded = concatMap $ \line -> case Text.words line of
    ["recorded", _, event, "->", at] -> [event <> " -> " <> at]
    ["recorded", "event", _, event, "->", at] -> [event <> " -> " <> at]
    _ -> []

-- | A researcher's report as its skill shapes it: no token on line 1.
researched :: Text
researched = "The Index, ranked\n1. src/State.hs:12 - the fold\n"

-- | From the start through the draft PR, a first commit on it, one slice built and merged.
toImplement :: [Act]
toImplement = atImplement <> built

-- | One slice drawn, its implementer sent, done and merged: from @slice@ past the slices' await.
oneSlice :: [Act]
oneSlice = drawn <> built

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

-- | From the start to the slices' await: the draft PR, a first commit, one slice drawn and its implementer sent.
atImplement :: [Act]
atImplement = toSliceStep <> drawn

-- | From the start to @slice@: the plan confirmed, the draft PR and a first commit on it.
toSliceStep :: [Act]
toSliceStep =
    [ Record ["gather.research"]
    , Spawn "researcher"
    , Record ["gather.interview"]
    , AskUser "Scope" ["which", "scope?"]
    , Record ["interview.asked"]
    , HandsBack "researcher" researched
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

-- | The gather, then derisk, ended with no researcher open: each await goes on by itself to its notes, then on to @plan@.
throughDerisk :: [Act]
throughDerisk =
    [ Record ["gather.enough"]
    , Record ["gather/notes.done"]
    , Record ["derisk.enough"]
    , Record ["derisk/notes.done"]
    ]

-- | A Balanced run to its first Simplify of the PR.
toSimplifyPr :: [Act]
toSimplifyPr =
    Record ["fuel.set", "balanced"]
        : toImplement
            <> [ ChildReview [] 1 []
               , Record ["pick.final"]
               , Handback "pr-describer" ready
               , Handback "pr-visualizer" ready
               ]

balancedPath :: [Act]
balancedPath =
    toSimplifyPr
        <> [ Handback "pr-simplifier" simplified
           , Record ["await_ci.green"]
           , Record ["ready.done", prUrlString]
           , Record ["gaps.done"]
           ]

balancedTranscript :: [Text]
balancedTranscript =
    [ "fuel.set -> gather"
    , "gather.research -> gather/research"
    , "gather/research.spawned -> gather"
    , "gather.interview -> interview"
    , "interview.asked -> gather"
    , "gather/research.handed_back -> gather"
    , "span_ended -> gather"
    , "gather.enough -> gather/notes"
    , "gather/notes.done -> derisk"
    , "derisk.enough -> derisk/notes"
    , "derisk/notes.done -> plan"
    ]
        <> refinedTranscript
        <> ["confirm.confirmed -> draft"]
        <> oneSliceTranscript
        <> [ "skip_refactor.skip -> spawn_review"
           , "pick.final -> describe"
           , "describe.done -> visual"
           , "visual.done -> simplify_pr"
           , "simplify_pr.done -> await_ci"
           , "await_ci.green -> ready"
           , "ready.done -> gaps"
           , "gaps.done -> out"
           ]

-- | Balanced, its child review clean: the pick takes final, so no fix loop.
cleanPath :: [Act]
cleanPath =
    Record ["fuel.set", "balanced"]
        : toImplement
            <> [ ChildReview [] 0 []
               , Record ["pick.final"]
               , Handback "pr-describer" ready
               , Handback "pr-visualizer" ready
               , Handback "pr-simplifier" simplified
               , Record ["await_ci.green"]
               , Record ["ready.done", prUrlString]
               , Record ["gaps.done"]
               ]

cleanTranscript :: [Text]
cleanTranscript =
    [ "fuel.set -> gather"
    , "gather.research -> gather/research"
    , "gather/research.spawned -> gather"
    , "gather.interview -> interview"
    , "interview.asked -> gather"
    , "gather/research.handed_back -> gather"
    , "span_ended -> gather"
    , "gather.enough -> gather/notes"
    , "gather/notes.done -> derisk"
    , "derisk.enough -> derisk/notes"
    , "derisk/notes.done -> plan"
    ]
        <> refinedTranscript
        <> ["confirm.confirmed -> draft"]
        <> oneSliceTranscript
        <> [ "skip_refactor.skip -> spawn_review"
           , "pick.final -> describe"
           , "describe.done -> visual"
           , "visual.done -> simplify_pr"
           , "simplify_pr.done -> await_ci"
           , "await_ci.green -> ready"
           , "ready.done -> gaps"
           , "gaps.done -> out"
           ]

-- | Low, a trivial task: the agent gathers nothing, skips the proposal and the refactor, so no hand-back of theirs.
trivialPath :: [Act]
trivialPath =
    Record ["fuel.set", "low"]
        : throughDerisk
            <> [ Planned
               , Record ["skip_refine.skip"]
               , Record ["present.done"]
               , Record ["confirm.confirmed"]
               , OpenPr
               , Commit
               ]
            <> oneSlice
            <> [ Record ["skip_refactor.skip"]
               , ChildReview [] 0 []
               , Record ["pick.final"]
               , Handback "pr-describer" ready
               , Handback "pr-visualizer" ready
               , Handback "pr-simplifier" simplified
               , Record ["await_ci.green"]
               , Record ["ready.done", prUrlString]
               , Record ["gaps.done"]
               ]

trivialTranscript :: [Text]
trivialTranscript =
    [ "fuel.set -> gather"
    , "gather.enough -> gather/notes"
    , "gather/notes.done -> derisk"
    , "derisk.enough -> derisk/notes"
    , "derisk/notes.done -> plan"
    , "artifact -> plan"
    , "plan.done -> skip_refine"
    , "skip_refine.skip -> present"
    , "present.done -> confirm"
    , "confirm.confirmed -> draft"
    ]
        <> oneSliceTranscript
        <> [ "skip_refactor.skip -> spawn_review"
           , "pick.final -> describe"
           , "describe.done -> visual"
           , "visual.done -> simplify_pr"
           , "simplify_pr.done -> await_ci"
           , "await_ci.green -> ready"
           , "ready.done -> gaps"
           , "gaps.done -> out"
           ]

{- | 'trivialPath' as a round on 'roundUrlString': no draft PR opened, as
GitHub has the round's, and no ready, which the round skips, then its gaps.
-}
roundPath :: [Act]
roundPath =
    take 9 trivialPath
        <> drop 10 (take (length trivialPath - 2) trivialPath)
        <> [Record ["gaps.done"]]

-- | The PR a user's round names, which the scripted @gh@ reports by URL alone.
roundUrlString :: String
roundUrlString = "https://github.com/o/r/pull/7"

-- | Balanced, moved to the review's fork by override.
atReview :: [Act]
atReview = [Record ["fuel.set", "balanced"], Override "spawn_review"]

{- | The child review run's round: it keeps one finding, its row
('childFindings'), and the lead's pick, typing none, takes its judgement:
a loop on the row, fixed by fix slice @f1@.
-}
childRound :: [Act]
childRound =
    [ Commit
    , ChildReview [] 1 []
    , fixSlice "f1" ["--row", "1.blockers.1"]
    , Record ["pick.loop"]
    ]

{- | A re-review back with its rows, and the lead's picks: a loop on this
row, fixed by this fix slice.
-}
reviewRound :: String -> String -> [String] -> [Act]
reviewRound slice label verdicts =
    [ Commit
    , Handback "review-lead" reviewed
    , fixSlice slice ["--row", label]
    , Record (["pick.loop", "--row", label] <> verdicts)
    ]

-- | A fix slice of this id drawn at the pick, fixing these problems as @--row@ and @--unmet@ flags.
fixSlice :: String -> [String] -> Act
fixSlice slice problems = Slicing (["add", slice] <> problems <> ["Fix", "it"])

-- | This fix slice's fixer sent, done and merged, then the fix's join: from the fixers' await to @re_review@.
fixed :: String -> [Act]
fixed slice =
    [Slicing ["spawned", slice], FixerHandback slice ready, Merged slice, FixJoined]

prUrl :: Text
prUrl = Text.pack prUrlString

prUrlString :: String
prUrlString = "https://github.com/o/r/pull/1"

-- | The top lead's CI wait on 'prUrl', as @state next@ prints it.
ciAwaited :: Text
ciAwaited =
    "AWAIT ci "
        <> prUrl
        <> " - run `pr-ci-wait "
        <> prUrl
        <> "` as a background shell task; its last line names the outcome"

-- | The branch's PR as @gh pr view --json@ prints it: draft or not, and its GitHub state.
pullRequest :: Bool -> String -> String
pullRequest isDraft prState =
    "{\"url\":\""
        <> prUrlString
        <> "\",\"baseRefName\":\"main\",\"baseRefOid\":\""
        <> replicate 40 '0'
        <> "\",\"headRefName\":\"feat\",\"isDraft\":"
        <> (if isDraft then "true" else "false")
        <> ",\"state\":\""
        <> prState
        <> "\"}"

-- | A temp worktree, its notes, the file the scripted @gh@ reads, and the environment of every call.
data Repo = Repo
    { root :: FilePath
    , work :: FilePath
    , notes :: FilePath
    , prJson :: FilePath
    , env :: [(String, String)]
    }

-- | This repo with this environment variable set to this value, for every call.
exporting :: String -> String -> Repo -> Repo
exporting name value Repo {root, work, notes, prJson, env} =
    Repo
        { root
        , work
        , notes
        , prJson
        , env = (name, value) : [kv | kv@(other, _) <- env, other /= name]
        }

withRepo :: (Repo -> IO ()) -> IO ()
withRepo test = withSystemTempDirectory "state-e2e" $ \root -> do
    inherited <- getEnvironment
    sh <- fromMaybe (error "no sh on PATH") <$> findExecutable "sh"
    let bin = root </> "bin"
        prJson = root </> "pr.json"
        path = bin <> maybe "" (":" <>) (lookup "PATH" inherited)
        pinned =
            [ ("PATH", path)
            , ("HOME", root)
            , ("XDG_STATE_HOME", root </> ".local" </> "state")
            , ("GIT_CONFIG_NOSYSTEM", "1")
            , ("GIT_AUTHOR_NAME", "e2e")
            , ("GIT_AUTHOR_EMAIL", "e2e@example.com")
            , ("GIT_COMMITTER_NAME", "e2e")
            , ("GIT_COMMITTER_EMAIL", "e2e@example.com")
            , -- ctx's store, own to the test: a darwin build shares /tmp.
              ("CTX_STORE", root </> "ctx")
            ]
        -- An agent session running the suite exports these; a test needing
        -- one sets it with `exporting`.
        outer = ["AGENT_RELAY", "STATE_SESSION", "AGENT_CONTEXT_LIMITS"]
        repo =
            Repo
                { root
                , work = root </> "work"
                , notes = root </> "notes"
                , prJson
                , env =
                    pinned
                        <> [kv | kv@(name, _) <- inherited, name `notElem` map fst pinned <> outer]
                }
    createDirectory bin
    -- `gh pr view [<url>] --json ...` as gh answers it: the PR a URL names, open
    -- for review on the branch; else the branch's PR, or none, and no branch's
    -- on a detached HEAD.
    writeExecutable (bin </> "gh") . unlines $
        [ "#!" <> sh
        , "case \"$3\" in https://*) printf '{\"url\":\"%s\",\"baseRefName\":\"main\",\"baseRefOid\":\"%s\",\"headRefName\":\"feat\",\"isDraft\":false,\"state\":\"OPEN\"}' \"$3\" \"$(git rev-parse main)\"; exit 0;; esac"
        , "if ! git symbolic-ref -q HEAD >/dev/null; then echo 'could not determine current branch: failed to run git: not on any branch' >&2; exit 1; fi"
        , "if [ -f '" <> prJson <> "' ]; then cat '" <> prJson <> "'"
        , "else echo 'no pull requests found for branch \"feat\"' >&2; exit 1; fi"
        ]
    git repo {work = root} ["init", "-q", "--bare", "origin.git"]
    git repo {work = root} ["init", "-q", "-b", "main", "work"]
    git repo ["commit", "-q", "--allow-empty", "-m", "base"]
    git repo ["remote", "add", "origin", root </> "origin.git"]
    git repo ["push", "-q", "origin", "main"]
    git repo ["checkout", "-q", "-b", "feat"]
    test repo

writeExecutable :: FilePath -> String -> IO ()
writeExecutable file content = do
    writeFile file content
    setPermissions file . setOwnerExecutable True =<< getPermissions file

-- | Appends a line to one file and commits it: one changed line each time.
commitLine :: Repo -> IO ()
commitLine repo = do
    appendFile (repo.work </> "change.txt") "line\n"
    git repo ["add", "change.txt"]
    git repo ["commit", "-q", "-m", "change"]

git :: Repo -> [String] -> IO ()
git repo = void . gitOut repo

gitOut :: Repo -> [String] -> IO String
gitOut repo argv =
    readCreateProcessWithExitCode
        (proc "git" argv) {cwd = Just repo.work, env = Just repo.env}
        ""
        >>= \case
            (ExitSuccess, out, _) -> pure out
            (ExitFailure _, _, err) -> fail ("git " <> unwords argv <> ": " <> err)

-- | Where the user adds a deploy key by hand.
keysUrl :: String
keysUrl = "https://github.com/o/r/settings/keys"
