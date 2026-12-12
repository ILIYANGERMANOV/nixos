{- | @state@'s commands over the test doubles: what each prints, its exit and
the log it writes. The e2e specs prove the same over a real repo and binary.
-}
module State.Cli.Shell.MainSpec (spec) where

import Control.Monad ((<=<))
import Data.Entity.Event (EventRow (..))
import Data.Foldable (for_)
import Data.IORef (IORef, modifyIORef', readIORef)
import Data.List (isSuffixOf)
import Data.Map.Strict qualified as Map
import Data.Maybe (listToMaybe)
import Data.Text (Text)
import Data.Text qualified as Text
import Data.Text.Encoding (encodeUtf8)
import Data.Traversable (for)
import Hedgehog (cover, evalIO, forAll, (===))
import Hedgehog.Gen qualified as Gen
import Hedgehog.Range qualified as Range
import State.Category.Fuel (Fuel (Max))
import State.Cli.Command (help)
import State.Cli.Render qualified as Render
import State.Cli.Shell.World
import State.Protocol.Advice (PrView (..), Readiness (..))
import State.Run.Ask qualified as Ask
import State.Run.Codec (eventType)
import State.Run.Event (
    Asking (..),
    Base (..),
    Branch (..),
    Child (..),
    ChildTask (..),
    Envelope (..),
    Event (Asked, HandedBack, Observed, Spawned, Spawning, TaskHead, WorktreeMoved),
    FlowName (TenXFlow),
    PlanCall (..),
    Repo (..),
    SessionId (..),
    Task (..),
    TaskId (..),
    TaskRef (..),
 )
import State.Run.EventGen (absolutePath, epicNamed)
import State.Run.Id (Key (..), numberedText)
import State.Run.Observation (ErrorKind (..), Observation (..))
import State.Run.RunGen (
    breakdownArgs,
    loadSteps,
    plainTask,
    refinedTranscript,
    resumeTail,
    roundTask,
    taskAddArgs,
 )
import State.Show (timeText, tshow)
import State.Step.Artifact (Sha (..), shellPath)
import State.Step.Ship (Sing (SimplifyPR))
import State.Table qualified as Table
import System.FilePath ((</>))
import Test.Hspec (
    Spec,
    before,
    describe,
    it,
    runIO,
    shouldBe,
    shouldContain,
    shouldReturn,
    shouldSatisfy,
 )
import Test.Hspec.Hedgehog (hedgehog)

spec :: Spec
spec = describe "state over the doubles" $ do
    table <- runIO loadSteps
    before newWorld $ do
        describe "init" $ do
            it
                "starts a run with an id from the entropy, and its log, naming its notes dir and worktree"
                $ \world -> do
                    ran <- state world ["init", "--notes", "/notes"]

                    (ran.code, ran.out, ran.err)
                        `shouldBe` (0, ["started 00010203", "run 00010203", "next: state next"], [])
                    loggedEvents world `shouldReturn` ["started"]

            it "resumes the run whichever way its notes dir is spelled" $ \world -> do
                run <- startedRun world

                again <- succeeded =<< state world ["init", "--notes", "/notes/"]
                dotted <- succeeded =<< state world ["init", "--notes", "/./notes"]

                (again, dotted)
                    `shouldBe` ( ["resumed " <> run, "run " <> run, "next: state next"]
                               , ["resumed " <> run, "run " <> run, "next: state next"]
                               )

            it "refuses another run over the worktree's unfinished one" $ \world -> do
                run <- startedRun world

                refused <- state world ["init", "--notes", "/other"]
                shown <- succeeded =<< state world ["show"]

                (refused.code, refused.out, refused.err)
                    `shouldBe` ( 2
                               , []
                               ,
                                   [ "state init: --notes /other - the worktree holds unfinished run "
                                        <> run
                                        <> " in /notes"
                                   , "fix: state next goes on with it, or state stop <reason> <why> ends it"
                                   ]
                               )
                take 1 shown `shouldBe` ["run: " <> run <> " (engineer)"]

            it
                "starts an engineer, 10x or architect run in a free worktree, only the 10x past its Fuel at Balanced"
                $ \_ ->
                    for_
                        [ ([], ["started"])
                        , (["--flow", "10x"], ["started", "fuel.set"])
                        , (["--flow", "architect"], ["started"])
                        ]
                        $ \(flag, begun) -> do
                            fresh <- newWorld

                            ran <- state fresh (["init", "--notes", "/notes"] <> flag)

                            events <- loggedEvents fresh
                            (ran.code, ran.out, ran.err, events)
                                `shouldBe` ( 0
                                           , ["started 00010203", "run 00010203", "next: state next"]
                                           , []
                                           , begun
                                           )

            it
                "refuses an engineer, 10x or architect init over a run"
                $ \_ -> do
                    let flags = [[], ["--flow", "10x"], ["--flow", "architect"]]
                    for_ [(held, flag) | held <- flags, flag <- flags] $ \(held, flag) -> do
                        fresh <- newWorld
                        run <- startedIn fresh held

                        refused <- state fresh (["init", "--notes", "/other"] <> flag)

                        (refused.code, refused.out, refused.err)
                            `shouldBe` ( 2
                                       , []
                                       ,
                                           [ "state init: --notes /other - the worktree holds unfinished run "
                                                <> run
                                                <> " in /notes"
                                           , "fix: state next goes on with it, or state stop <reason> <why> ends it"
                                           ]
                                       )

            it "starts a run in another notes dir once the worktree's run stopped" $ \world -> do
                _ <- startedRun world
                _ <- succeeded =<< state world ["stop", "replan", "the", "plan", "is", "wrong"]

                ran <- state world ["init", "--notes", "/other"]

                (ran.code, ran.out)
                    `shouldBe` (0, ["started 04050607", "run 04050607", "next: state next"])

            it
                "starts a run once per notes dir, and refuses one there after it stopped, telling how to reopen it"
                $ \world -> do
                    run <- startedRun world
                    again <- succeeded =<< state world ["init", "--notes", Text.pack notes]
                    _ <- succeeded =<< state world ["stop", "replan", "the", "plan", "is", "wrong"]

                    refused <- state world ["init", "--notes", "/notes"]

                    again
                        `shouldBe` ["resumed " <> run, "run " <> run, "next: state next"]
                    (refused.code, refused.err)
                        `shouldBe` ( 2
                                   ,
                                       [ "state init: --notes /notes, run "
                                            <> run
                                            <> " - it stopped: replan the plan is wrong, so it works in no worktree"
                                       , "fix: state init --resume "
                                            <> run
                                            <> " --reopen \"<why>\" takes it over where it stopped"
                                       ]
                                   )

            it "refuses a run in a notes dir whose run finished" $ \world -> do
                _ <- drive world trivialPath
                shown : _ <- succeeded =<< state world ["show"]
                let run = Text.takeWhile (/= ' ') (Text.drop (Text.length "run: ") shown)

                refused <- state world ["init", "--notes", Text.pack notes]

                (refused.code, refused.err)
                    `shouldBe` ( 2
                               ,
                                   [ "state init: --notes "
                                        <> Text.pack notes
                                        <> ", run "
                                        <> run
                                        <> " - it finished, so it works in no worktree"
                                   , "fix: state init --notes <a new dir> starts a new run"
                                   ]
                               )

            it "stamps each line with the clock, HEAD and the session STATE_SESSION names" $ \world -> do
                modifyIORef'
                    world
                    (\w -> w {env = Map.insert "STATE_SESSION" "s9" w.env, commits = 3})

                _ <- startedRun world

                [line] <- logged world
                w <- readIORef world
                (line.ts, line.head, line.session)
                    `shouldBe` (w.clock, Just (headOf 3), Just (SessionId "s9"))

            it "is an outage, exit 1, when the disk fails" $ \world -> do
                storeDown world

                ran <- state world ["init", "--notes", "/notes"]

                ran.code `shouldBe` 1
                take 1 ran.err
                    `shouldSatisfy` all ("state init: a disk or git failure - " `Text.isPrefixOf`)

            it "refuses outside a git work tree, with exit 2" $ \world -> do
                modifyIORef'
                    world
                    ( \w ->
                        w
                            { gitDir = Left "git rev-parse --absolute-git-dir: fatal: not a git repository"
                            }
                    )

                ran <- state world ["init", "--notes", "/notes"]

                (ran.code, ran.err)
                    `shouldBe` ( 2
                               ,
                                   [ "state init: not inside a git work tree - git rev-parse --absolute-git-dir: fatal: not a git repository"
                                   , "fix: cd <worktree>; state keeps one run per worktree"
                                   ]
                               )

        describe "next" $ do
            it "runs the engineer flow at Balanced from init to its end" $ \world -> do
                transcript <- drive world balancedPath

                done <- succeeded =<< state world ["next"]

                transcript `shouldBe` balancedTranscript
                take 5 done
                    `shouldBe` [ "DONE " <> prUrl
                               , "  at the end: the flow is done"
                               , "  fuel: balanced"
                               , "  changed lines: 1"
                               , "  PR: " <> prUrl <> " (draft)"
                               ]

            it "logs the skips a Low run's agent records for a trivial task" $ \world -> do
                transcript <- drive world trivialPath

                done <- succeeded =<< state world ["next"]

                transcript `shouldBe` trivialTranscript
                take 1 done `shouldBe` ["DONE " <> prUrl]

            for_ ["balanced", "max"] $ \fuel ->
                it ("walks the refine passes, then present, to confirm at " <> Text.unpack fuel) $ \world -> do
                    transcript <-
                        drive
                            world
                            ([Record ["fuel.set", fuel]] <> throughDerisk <> [Planned] <> refinePasses)

                    drop 5 transcript `shouldBe` refinedTranscript

            -- The agent's call, a fact line of next: never recorded for it, so at Low the agent runs the proposal, and Confirm is asked all the same.
            -- A Confirm asked once the plan is confirmed stays with the run.
            for_
                [ ("low", lowSkips, ranProposal)
                , ("balanced", [], toImplement)
                , ("max", [], toImplement)
                ]
                $ \(fuel, skips, acts) ->
                    it
                        ( "leaves the refine passes and refactor to the agent only at Low, and asks Confirm, at "
                            <> Text.unpack fuel
                        )
                        $ \world -> do
                            outs <- driveOut world (Record ["fuel.set", fuel] : acts)
                            _ : confirm <-
                                succeeded =<< state world ["ask", "--kind", "Confirm", "the", "plan", "holds?"]

                            let said = concat outs
                            ( filter ("skip it when the task is trivial" `Text.isInfixOf`) said
                                , filter ("ASK Confirm" `Text.isPrefixOf`) said
                                , confirm
                                )
                                `shouldBe` ( skips
                                           , ["ASK Confirm the presented plan: confirmed, or adjusted, or questions?"]
                                           , ["ANSWER yourself"]
                                           )

            it "prints each record it advises with its arguments" $ \world -> do
                _ <- drive world (Record ["fuel.set", "balanced"] : throughDerisk)

                advice <- succeeded =<< state world ["next"]

                take 1 advice `shouldBe` ["RUN state record plan.done <path>"]

            it "goes on without GitHub when gh cannot be read, saying why" $ \world -> do
                _ <- startedRun world
                modifyIORef' world (\w -> w {pr = PrViewTimedOut 10})

                advice <- succeeded =<< state world ["next"]

                advice `shouldContain` ["  PR sync skipped - gh pr view timed out after 10s"]

            it
                "names no stall while the run, its open span and its child logged within 30 minutes"
                $ \world -> do
                    parent <- tenXAtFanOut world
                    _ <- childRun world parent "/child" "t1"
                    atWorktree world "/work"
                    editLog world (appendSpan "researcher")
                    later world (30 * 60)

                    advice <- succeeded =<< state world ["next"]

                    filter ("no events" `Text.isInfixOf`) advice `shouldBe` []

            it "names the run, its open span and its running child quiet past 30 minutes" $ \world -> do
                parent <- tenXAtFanOut world
                child <- childRun world parent "/child" "t1"
                atWorktree world "/work"
                editLog world (appendSpan "researcher")
                [opened] <- map (.seq) . take 1 . reverse <$> logged world
                later world (31 * 60)

                advice <- succeeded =<< state world ["next"]

                filter ("no events" `Text.isInfixOf`) advice
                    `shouldBe` [ "  the run: no events for 31m - check its workers; if stuck, state handover"
                               , "  researcher span " <> tshow opened <> ": no events for 31m"
                               , "  child " <> child <> ": no events for 31m"
                               ]

            it "names the run quiet past 30 minutes though it logged an observation since" $ \world -> do
                _ <- startedRun world
                later world (31 * 60)
                _ <- state world ["wake", "check"]

                advice <- succeeded =<< state world ["next"]

                filter ("no events" `Text.isInfixOf`) advice
                    `shouldBe` ["  the run: no events for 31m - check its workers; if stuck, state handover"]

            it "says a usage limit stopped the lead when the run logged nothing since" $ \world -> do
                _ <- startedRun world
                editLog
                    world
                    (appendEventAfter 60 (Observed (AgentErrored Main RateLimited "limit")))
                [stoppedAt] <- map (.ts) . take 1 . reverse <$> logged world

                advice <- succeeded =<< state world ["next"]

                filter ("usage limit" `Text.isInfixOf`) advice
                    `shouldBe` [ "  a usage limit stopped the lead at "
                                    <> timeText stoppedAt
                                    <> "; go on with the step below"
                               ]

            it "says no usage limit stopped the lead once the run logged after it" $ \world -> do
                _ <- startedRun world
                editLog
                    world
                    (appendEventAfter 60 (Observed (AgentErrored Main RateLimited "limit")))
                later world 120
                _ <- succeeded =<< state world ["record", "fuel.set", "balanced"]

                advice <- succeeded =<< state world ["next"]

                filter ("usage limit" `Text.isInfixOf`) advice `shouldBe` []

            it "says the changed lines are unknown when origin lacks the PR's base" $ \world -> do
                _ <- drive world [Record ["fuel.set", "balanced"]]
                modifyIORef' world (\w -> w {pr = prOn "gone" IsDraft})
                Sha head' <- headOf . (.commits) <$> readIORef world

                advice <- succeeded =<< state world ["next"]

                advice
                    `shouldSatisfy` any
                        ( ( "  changed lines unknown - git diff --numstat -M origin/gone..."
                                <> head'
                                <> ": "
                          )
                            `Text.isPrefixOf`
                        )

            it "refuses with no run in the worktree, with exit 2" $ \world -> do
                ran <- state world ["next"]

                (ran.code, ran.err)
                    `shouldBe` ( 2
                               ,
                                   [ "state next: no run in this worktree - no state init ran here"
                                   , "fix: state init --notes \"/tmp/engineer-<owner>-<repo>-<slug>/\""
                                   ]
                               )

            it "names the command run in the worktree of the run its session is bound to" $ \world -> do
                _ <- boundRun world
                addWorktree world "/elsewhere"
                cdInto world "/elsewhere"

                ran <- state world ["record", "fuel.set", "max"]

                (ran.code, ran.err)
                    `shouldBe` ( 2
                               ,
                                   [ "state record: no run in this worktree - no state init ran here"
                                   , "fix: cd /work && state record fuel.set max"
                                   ]
                               )

            it "names the init that takes over the session's run once its worktree is gone" $ \world -> do
                addWorktree world "/wt"
                cdInto world "/wt"
                run <- boundRun world
                cdInto world "/work"
                removeWorktree world "/wt"

                ran <- state world ["next"]

                ran.err `shouldBe` noRunWith ("state init --resume " <> run)

            for_
                [ ("engineer", "state init --notes \"/tmp/engineer-<owner>-<repo>-<slug>/\"")
                ,
                    ( "10x-engineer"
                    , "state init --notes \"$PWD\" --flow 10x  # in the run directory Intake or Resume names"
                    )
                ,
                    ( "architect"
                    , "state init --notes \"/tmp/architect-<owner>-<repo>-<slug>/\" --flow architect"
                    )
                ]
                $ \(skill, fix) ->
                    it
                        ("names the init of the lead skill " <> Text.unpack skill <> " its session began")
                        $ \world -> do
                            _ <- succeeded =<< hook world "begin" (typedSkill skill Nothing)
                            sessionExported world

                            ran <- state world ["next"]

                            ran.err `shouldBe` noRunWith fix

            it "names a hand-edited bad line and appends nothing after it" $ \world -> do
                _ <- drive world []
                run <- runOf world
                editLog world appendUnread
                before' <- logRows world

                for_ [("next", []), ("show", []), ("record", ["fuel.set", "max"])] $ \(sub, args) -> do
                    bad <- state world (sub : args)
                    (bad.code, map (fst . Text.breakOn " - ") bad.err)
                        `shouldBe` ( 2
                                   ,
                                       [ "state " <> sub <> ": run " <> run <> " has an event this state cannot read"
                                       , "fix: upgrade state"
                                       ]
                                   )
                after <- logRows world
                after `shouldBe` before'

            it "names the recovery for a newer state's log: upgrade state" $ \world -> do
                _ <- drive world []
                run <- runOf world
                editLog
                    world
                    newerStart

                old <- state world ["next"]

                (old.code, old.err)
                    `shouldBe` ( 2
                               ,
                                   [ "state next: run "
                                        <> run
                                        <> " has an event this state cannot read - seq 1, type started (schema_version 2)"
                                   , "fix: upgrade state"
                                   ]
                               )

        describe "record" $ do
            it
                "refuses an event with no arrow: exit 2, a fix line, the refusal logged, and next warns"
                $ \world -> do
                    _ <- drive world [Record ["fuel.set", "balanced"]]

                    refused <- state world ["record", "ready.done", prUrl]

                    (refused.code, refused.out, refused.err)
                        `shouldBe` ( 2
                                   , []
                                   ,
                                       [ "state record: ready.done - no such arrow out of gather"
                                       , "fix: state record gather.enough"
                                       , "fix: state record gather.interview"
                                       , "fix: state record gather.research"
                                       ]
                                   )
                    events <- loggedEvents world
                    last events `shouldBe` "refused"
                    warned <- succeeded =<< state world ["next"]
                    take 5 warned
                        `shouldBe` [ "RUN one option below"
                                   , "refused: ready.done - no such arrow out of gather"
                                   , "fix: state record gather.enough"
                                   , "fix: state record gather.interview"
                                   , "fix: state record gather.research"
                                   ]
                    shown <- succeeded =<< state world ["show"]
                    -- Each fix its own line of show's, behind one fix:.
                    filter (\line -> any (`Text.isPrefixOf` line) ["refused: ", "fix: "]) shown
                        `shouldBe` drop 1 (take 5 warned)

            it
                "fixes a refused event by the arrows this Fuel takes, never a skip it refuses"
                $ \world -> do
                    _ <- drive world toSimplifyPr

                    refused <- state world ["record", "await_ci.green"]

                    (refused.code, refused.err)
                        `shouldBe` ( 2
                                   ,
                                       [ "state record: await_ci.green - no such arrow out of simplify_pr"
                                       , "fix: state record simplify_pr.done"
                                       ]
                                   )

            it "appends the event and prints it with where the run is now" $ \world -> do
                _ <- startedRun world

                ran <- state world ["record", "fuel.set", "max"]

                (ran.code, ran.out, ran.err)
                    `shouldBe` (0, ["recorded 2 fuel.set -> gather", "next: state next"], [])
                loggedEvents world `shouldReturn` ["started", "fuel.set"]

            it
                "refuses a surplus argument to an event with its own usage, not the whole help"
                $ \world -> do
                    _ <- startedRun world

                    ran <- state world ["record", "simplify_plan.done", "extra"]

                    (ran.code, take 3 ran.err)
                        `shouldBe` (2, ["Invalid argument `extra'", "", "Usage: state record simplify_plan.done"])

            it "names a usage error with exit 2, lists the events and writes nothing" $ \world -> do
                _ <- startedRun world

                ran <- state world ["record"]

                (ran.code, take 1 ran.err) `shouldBe` (2, ["Missing: EVENT"])
                ran.err `shouldSatisfy` any (Text.isPrefixOf "  fuel.set ")
                loggedEvents world `shouldReturn` ["started"]

        describe "handback" $ do
            it "records a role's hand-back from stdin" $ \world -> do
                _ <-
                    drive world ([Record ["fuel.set", "balanced"]] <> throughDerisk <> [Planned])

                ran <- stateIn world "READY\nDone.\n" ["handback", "simplify-plan"]

                (ran.code, ran.err) `shouldBe` (0, [])
                recorded ran.out `shouldBe` ["simplify_plan.done -> generalize_plan"]

            it
                "records a simplify-plan's report from stdin, which opens with no token"
                $ \world -> do
                    _ <-
                        drive world ([Record ["fuel.set", "balanced"]] <> throughDerisk <> [Planned])

                    ran <-
                        stateIn
                            world
                            "# Plan (simplify proposal)\n## Goals\n"
                            ["handback", "simplify-plan"]

                    (ran.code, ran.err) `shouldBe` (0, [])
                    recorded ran.out `shouldBe` ["simplify_plan.done -> generalize_plan"]

            it "advises a worker's BLOCKED for triage until the run asks it as its own" $ \world -> do
                _ <- drive world ([Record ["fuel.set", "balanced"]] <> atImplement)
                _ <-
                    succeeded
                        =<< stateIn
                            world
                            "BLOCKED no access\n"
                            ["handback", "implementer", "--slice", "s1"]

                blocked <- succeeded =<< state world ["next"]
                asked : _ <-
                    succeeded
                        =<< state
                            world
                            [ "ask"
                            , "--kind"
                            , "Pick"
                            , "--from"
                            , "implementer"
                            , "retry"
                            , "with"
                            , "a"
                            , "token?"
                            ]
                _ <-
                    succeeded
                        =<< state
                            world
                            [ "rule"
                            , Text.drop (Text.length "asked ") asked
                            , "--answer"
                            , "retry"
                            , "--why"
                            , "token granted"
                            , "--cost"
                            , "none"
                            ]
                ruled <- succeeded =<< state world ["next"]

                take 1 blocked
                    `shouldBe` [ "RUN state ask --kind <kind> --from implementer <question> - triage: BLOCKED no access"
                               ]
                ruled `shouldSatisfy` (not . any ("triage: BLOCKED no access" `Text.isInfixOf`))

            it
                "refuses a hand-back with no token on line 1, its fix piping it again with one"
                $ \world -> do
                    _ <- drive world ([Record ["fuel.set", "balanced"]] <> atImplement)

                    ran <- stateIn world "Done, all green.\n" ["handback", "implementer"]

                    ran.code `shouldBe` 2
                    drop 1 ran.err
                        `shouldBe` ["fix: state handback implementer < <the hand-back, a token added as line 1>"]

            it
                "refuses a Touches line with words after its areas, its fix piping it again with bare names"
                $ \world -> do
                    _ <- drive world ([Record ["fuel.set", "balanced"]] <> atImplement)
                    untouched <- loggedEvents world

                    ran <-
                        stateIn
                            world
                            "READY\nTouches: interface (the parser)\n"
                            ["handback", "implementer"]

                    (ran.code, drop 1 ran.err)
                        `shouldBe` ( 2
                                   ,
                                       [ "fix: state handback implementer < <the hand-back, its Touches: line bare names only, comma-separated: interface, data-model, auth or none>"
                                       ]
                                   )
                    loggedEvents world `shouldReturn` untouched

            it
                "refuses a Simplify hand-back with Simplified: on line 1, its fix showing the trailer last with the head sha"
                $ \world -> do
                    _ <- drive world toSimplifyPr
                    Sha sha <- headOf . (.commits) <$> readIORef world
                    untouched <- loggedEvents world

                    ran <-
                        stateIn
                            world
                            (encodeUtf8 ("READY Simplified: " <> sha <> "\n"))
                            ["handback", "pr-simplifier"]

                    -- The shape comes from the simplify_pr task (flows/steps.nix), so the
                    -- refusal and the task cannot drift apart.
                    let asked = snd (Text.breakOnEnd "Hand back " (Table.row table SimplifyPR).task)
                        shape =
                            Text.replace
                                "<head sha>"
                                sha
                                (Text.dropWhileEnd (== '.') (Text.filter (/= '`') asked))
                    (ran.code, drop 1 ran.err)
                        `shouldBe` (2, ["fix: state handback pr-simplifier < <the hand-back, " <> shape <> ">"])
                    loggedEvents world `shouldReturn` untouched

            it "refuses a hand-back that is not UTF-8, with exit 2" $ \world -> do
                _ <- startedRun world

                ran <- stateIn world "READY\n\xff\n" ["handback", "researcher"]

                (ran.code, ran.err)
                    `shouldBe` (2, ["state handback: the hand-back - stdin is not UTF-8", "fix: state help"])
                loggedEvents world `shouldReturn` ["started"]

            it "refuses a role the flows do not know, with exit 2" $ \world -> do
                _ <- startedRun world

                ran <- stateIn world "READY\n" ["handback", "nobody"]

                ran.code `shouldBe` 2
                take 1 ran.err `shouldSatisfy` all ("state handback: " `Text.isPrefixOf`)

        describe "override" $ do
            it "names the PR ready.done recorded in a run that skipped its draft" $ \world -> do
                _ <-
                    drive
                        world
                        [ Record ["fuel.set", "balanced"]
                        , Override "ready"
                        , Record ["ready.done", prUrl]
                        , Record ["gaps.done"]
                        ]

                done <- succeeded =<< state world ["next"]

                take 1 done `shouldBe` ["DONE " <> prUrl]

            it "overrides to a named state, which show then names" $ \world -> do
                _ <- drive world []

                moved <-
                    succeeded
                        =<< state world ["override", "spawn_review", "resume", "after", "a", "crash"]

                moved `shouldBe` ["recorded 2 overridden -> spawn_review", "next: state next"]
                shown <- succeeded =<< state world ["show"]
                shown `shouldContain` ["step: spawn_review"]

            it "refuses an override to an unknown state, listing the states" $ \world -> do
                _ <- drive world []

                refused <- state world ["override", "nowhere", "why"]

                (refused.code, refused.err)
                    `shouldBe` ( 2
                               ,
                                   [ "state override: override to nowhere - the flow has no single state of that name"
                                   , "fix: state override \"<state>\" \"<why>\"  # one of: fuel gather gather/researchers gather/notes gather/research interview derisk derisk/researchers derisk/notes derisk/derisk_research derisk_interview plan skip_refine simplify_plan generalize_plan standards_plan align_plan present confirm adjust draft slice implement_slice implementers implement skip_refactor refactor spawn_review review judged pick fix_slice fixers fix re_review describe visual simplify_pr await_ci fix_pr ready gaps"
                                   ]
                               )

            it "needs a state and why" $ \world -> do
                ran <- state world ["override", "review"]

                (ran.code, take 1 ran.err) `shouldBe` (2, ["Missing: <why>"])

        describe "void" $ do
            it "voids a line, the run replaying as if it was never logged" $ \world -> do
                _ <- drive world []
                _ <-
                    succeeded
                        =<< state world ["override", "review", "resume", "after", "a", "crash"]

                voided <- succeeded =<< state world ["void", "2", "overridden", "in", "error"]
                shown <- succeeded =<< state world ["show"]

                (voided, "step: review" `elem` shown)
                    `shouldBe` (["recorded 3 voided -> fuel", "next: state next"], False)

            it "voids a gap by the seq state show lists it with" $ \world -> do
                let gapsOf =
                        map Text.strip
                            . takeWhile ("  " `Text.isPrefixOf`)
                            . drop 1
                            . dropWhile (/= "gaps:")
                    -- The quoted text after the seq, kind and severity.
                    textOf = Text.takeWhile (/= '"') . Text.drop 1 . Text.dropWhile (/= '"')
                _ <- drive world []
                _ <- succeeded =<< state world ["record", "gap", "--source", "harness", "one"]
                _ <- succeeded =<< state world ["record", "gap", "--source", "harness", "two"]
                listed <- gapsOf <$> (succeeded =<< state world ["show"])

                _ <-
                    succeeded
                        =<< state
                            world
                            ( ["void"]
                                <> take 1 (map (Text.takeWhile (/= ' ')) listed)
                                <> ["recorded", "in", "error"]
                            )
                shown <- gapsOf <$> (succeeded =<< state world ["show"])

                (map textOf listed, map textOf shown) `shouldBe` (["one", "two"], ["two"])

            it
                "refuses a seq no line the run replays has, and the started line, which the run needs"
                $ \world -> do
                    _ <- drive world []

                    unknown <- state world ["void", "9", "why"]
                    first <- state world ["void", "1", "why"]

                    map (\ran -> (ran.code, ran.err)) [unknown, first]
                        `shouldBe` [
                                       ( 2
                                       ,
                                           [ "state void: seq 9 - no line the run replays has it: none does, it is voided, or it is a void"
                                           , "fix: state void \"<seq>\" \"<why>\"  # the seq of a line state dump prints"
                                           ]
                                       )
                                   ,
                                       ( 2
                                       ,
                                           [ "state void: the void of 1 - it is the run's started line: the log without it has no run"
                                           , "fix: state next  # the run keeps its started line"
                                           ]
                                       )
                                   ]

        describe "move" $ do
            let sessionBindings = "/home/.local/state/state/bindings/s1"
            it
                "moves the run to another worktree, its notes kept, its agents' bindings left be as they name only the run"
                $ \world -> do
                    run <- startedRun world
                    putFile world (sessionBindings </> "main") ("run " <> run <> "\n")
                    putFile world (sessionBindings </> "a1") "run ffff0000\n"
                    addWorktree world "/target"

                    moved <- succeeded =<< state world ["move", "/target"]
                    old <- state world ["show"]
                    atWorktree world "/target"
                    shown <- succeeded =<< state world ["show"]
                    kept <- traverse (fileBytes world . (sessionBindings </>)) ["main", "a1"]

                    (moved, old.code, take 1 shown)
                        `shouldBe` ( ["moved " <> run <> " to /target", "next: state next"]
                                   , 2
                                   , ["run: " <> run <> " (engineer)"]
                                   )
                    kept
                        `shouldBe` [ Just (encodeUtf8 ("run " <> run <> "\n"))
                                   , Just "run ffff0000\n"
                                   ]

            it "logs worktree_moved with the new git top and origin's repo" $ \world -> do
                _ <- startedRun world
                modifyIORef' world (\w -> w {origin = Just "git@github.com:o/r.git"})
                addWorktree world "/target"

                _ <- succeeded =<< state world ["move", "/target"]

                events <- logged world
                map (.event) (take 1 (reverse events))
                    `shouldBe` [WorktreeMoved (absolutePath "/target") (Just (Repo "o" "r"))]

            it
                "refuses an init in the worktree a run moved from, naming the take-over"
                $ \world -> do
                    run <- startedRun world
                    putFile world (sessionBindings </> "main") ("run " <> run <> "\n")
                    addWorktree world "/target"
                    _ <- succeeded =<< state world ["move", "/target"]

                    again <- state world ["init", "--notes", "/notes"]
                    atWorktree world "/target"
                    resumed <- succeeded =<< state world ["init", "--notes", "/notes"]

                    (again.code, again.err)
                        `shouldBe` ( 2
                                   ,
                                       [ "state init: --notes /notes - unfinished run "
                                            <> run
                                            <> " keeps them in /target"
                                       , "fix: state init --resume " <> run
                                       ]
                                   )
                    take 1 resumed `shouldBe` ["resumed " <> run]

            it
                "refuses an init in notes an unfinished run keeps in another worktree, and starts one over a finished run's"
                $ \world -> do
                    run <- startedRun world
                    addWorktree world "/target"
                    atWorktree world "/target"

                    held <- state world ["init", "--notes", "/notes"]
                    atWorktree world "/work"
                    _ <- succeeded =<< state world ["stop", "failed", "no", "access"]
                    atWorktree world "/target"
                    started <- succeeded =<< state world ["init", "--notes", "/notes"]

                    (held.code, held.err)
                        `shouldBe` ( 2
                                   ,
                                       [ "state init: --notes /notes - unfinished run "
                                            <> run
                                            <> " keeps them in /work"
                                       , "fix: state init --resume " <> run
                                       ]
                                   )
                    take 1 started `shouldSatisfy` all ("started " `Text.isPrefixOf`)

            it
                "refuses a target in no worktree, this worktree, and one holding an unfinished run"
                $ \world -> do
                    run <- startedRun world
                    addWorktree world "/target"
                    atWorktree world "/target"
                    other <- startedIn world ["--notes", "/other"]
                    atWorktree world "/work"

                    refused <-
                        traverse
                            (\target -> state world ["move", target])
                            ["/nowhere", "/work", "/target"]
                    shown <- succeeded =<< state world ["show"]

                    map (\ran -> (ran.code, take 1 ran.err)) refused
                        `shouldBe` [ (2, ["state move: /nowhere is in no git worktree - git finds none there"])
                                   , (2, ["state move: /work - it is this worktree, which holds the run already"])
                                   ,
                                       ( 2
                                       ,
                                           [ "state move: /target - the worktree holds unfinished run "
                                                <> other
                                                <> " in /other"
                                           ]
                                       )
                                   ]
                    take 1 shown `shouldBe` ["run: " <> run <> " (engineer)"]

        describe "init --resume" $ do
            it
                "keeps a file its notes dir holds over the run's snapshot, as it may be newer"
                $ \world -> do
                    run <- startedRun world
                    putFile world "/notes/plan.md" "the plan\n"
                    _ <-
                        succeeded
                            =<< state
                                world
                                ["artifact", "/notes/plan.md", "--kind", "notes", "--tier", "useful"]
                    putFile world "/notes/plan.md" "a newer plan\n"

                    resumed <- succeeded =<< state world ["init", "--resume", run]

                    filter ("restored " `Text.isPrefixOf`) resumed `shouldBe` []
                    fileBytes world "/notes/plan.md" `shouldReturn` Just "a newer plan\n"

            it "restores no file the run registered outside its notes dir" $ \world -> do
                run <- startedRun world
                putFile world "/work/plan.md" "the plan\n"
                _ <-
                    succeeded
                        =<< state world ["artifact", "/work/plan.md", "--kind", "notes", "--tier", "useful"]
                removeFile world "/work/plan.md"

                resumed <- succeeded =<< state world ["init", "--resume", run]

                filter ("restored " `Text.isPrefixOf`) resumed `shouldBe` []
                fileBytes world "/work/plan.md" `shouldReturn` Nothing

            it "refuses a stopped run without --reopen, telling how to reopen it" $ \world -> do
                run <- startedRun world
                _ <- succeeded =<< state world ["stop", "replan", "the", "plan", "is", "wrong"]

                refused <- state world ["init", "--resume", run]

                (refused.code, refused.err)
                    `shouldBe` ( 2
                               ,
                                   [ "state init: run "
                                        <> run
                                        <> " - it stopped: replan the plan is wrong, so it works in no worktree"
                                   , "fix: state init --resume "
                                        <> run
                                        <> " --reopen \"<why>\" takes it over where it stopped"
                                   ]
                               )

            it
                "reopens a stopped run in place, and state next goes on where it stopped"
                $ \world -> do
                    run <- startedRun world
                    going <- succeeded =<< state world ["next"]
                    _ <- succeeded =<< state world ["stop", "replan", "the", "plan", "is", "wrong"]
                    stopped <- loggedEvents world

                    resumed <-
                        succeeded
                            =<< state world ["init", "--resume", run, "--reopen", "the plan holds"]
                    after <- succeeded =<< state world ["next"]

                    take 1 resumed `shouldBe` ["resumed " <> run]
                    drop (length stopped) <$> loggedEvents world
                        `shouldReturn` ["reopened"]
                    take 1 after `shouldBe` take 1 going

            it "brings a stopped run's pending, forwarded and parked questions back" $ \world -> do
                run <- startedRun world
                _ <- state world ["ask", "--kind", "Fact", "which", "store", "is", "used?"]
                _ <- state world ["ask", "--kind", "Design", "which", "store?"]
                [asked, _] <-
                    succeeded =<< state world ["ask", "--kind", "Pick", "which", "rows?"]
                _ <-
                    succeeded
                        =<< state
                            world
                            [ "answer"
                            , Text.drop (Text.length "asked ") asked
                            , "--park"
                            , "after"
                            , "the"
                            , "release"
                            ]
                held <- succeeded =<< state world ["show"]
                _ <- succeeded =<< state world ["stop", "blocked", "no", "access"]

                _ <-
                    succeeded
                        =<< state world ["init", "--resume", run, "--reopen", "access granted"]
                after <- succeeded =<< state world ["show"]

                after `shouldBe` held
                after
                    `shouldContain` [ "pending:"
                                    , "  " <> run <> ":2 Fact to triage from this run: which store is used?"
                                    , "  " <> run <> ":3 Design forwarded from this run: which store?"
                                    , "  "
                                        <> run
                                        <> ":5 Pick parked (after the release) from this run: which rows?"
                                    ]

            it "refuses --reopen of a live run, telling how to take it over" $ \world -> do
                run <- startedRun world

                refused <- state world ["init", "--resume", run, "--reopen", "why not"]

                (refused.code, refused.err)
                    `shouldBe` ( 2
                               ,
                                   [ "state init: the reopen - the run did not stop: it goes on as it is"
                                   , "fix: state init --resume " <> run
                                   ]
                               )
                drop 1 <$> loggedEvents world `shouldReturn` ["refused"]

            it "refuses --reopen of a finished run" $ \world -> do
                _ <- drive world trivialPath
                shown : _ <- succeeded =<< state world ["show"]
                let run = Text.takeWhile (/= ' ') (Text.drop (Text.length "run: ") shown)

                refused <- state world ["init", "--resume", run, "--reopen", "one more go"]

                (refused.code, refused.err)
                    `shouldBe` ( 2
                               ,
                                   [ "state init: the event - the run finished: it takes no more work"
                                   , "fix: state init --notes \"<notes>\"  # a new run, in a new notes dir"
                                   ]
                               )

        describe "the review loop" $ do
            it "asks Stuck when rounds 1 and 2 pick the same row" $ \world -> do
                _ <-
                    drive
                        world
                        ( atReview
                            <> childRound
                            <> fixed "f1"
                            <> reviewRound "f2" "1.blockers.1"
                        )

                advice <- succeeded =<< state world ["next"]

                take 1 advice
                    `shouldBe` ["ASK Stuck the fix loop repeats 1.blockers.1: go on, change course, or stop?"]

            it "refuses a pick.loop past Balanced's 6 re-reviews, then exits by pick.final" $ \world -> do
                let rounds =
                        concat
                            [ pass <> fixed slice
                            | (slice, pass) <-
                                ("f1", childRound)
                                    : [ ("f" <> row, reviewRound ("f" <> row) row)
                                      | row <- ["R2", "R3", "R4", "R5", "R6"]
                                      ]
                            ]
                _ <- drive world (atReview <> rounds <> [Handback "review-lead" reviewed])

                advice <- succeeded =<< state world ["next"]
                refused <- state world ["record", "pick.loop", "--row", "R7"]
                exited <- succeeded =<< state world ["record", "pick.final"]

                (take 1 advice, filter ("  Re-reviews: " `Text.isPrefixOf`) advice)
                    `shouldBe` (
                                   [ "RUN state record pick.final [--row <label>]... [--verdict R<number>=<met|not-met|unverified>]..."
                                   ]
                               , ["  Re-reviews: 6 of 6 used, none left"]
                               )
                (refused.code, refused.err)
                    `shouldBe` ( 2
                               ,
                                   [ "state record: the spend at pick - Re-reviews allows 6 at this Fuel, all spent"
                                   , "fix: state record pick.final  # with --row, --verdict as it needs"
                                   ]
                               )
                recorded exited `shouldBe` ["pick.final -> describe"]

        it "puts every ruling of a child run in show and in its hand-back" $ \world -> do
            parent <- tenXAtFanOut world
            child <- childRun world parent "/child" "t1"
            [asked, _] <-
                succeeded =<< state world ["ask", "--kind", "Pick", "which", "lib?"]
            let qid = Text.drop (Text.length "asked ") asked
                ruling = "Ruling " <> qid <> " Pick: zod - already used - none"
            _ <-
                succeeded
                    =<< state
                        world
                        ["rule", qid, "--answer", "zod", "--why", "already used", "--cost", "none"]

            shown <- succeeded =<< state world ["show"]
            forwarded <-
                succeeded =<< state world ["ask", "--kind", "Design", "which", "store?"]
            stopped <- succeeded =<< state world ["stop", "failed", "no", "access"]

            shown `shouldContain` ["rulings:", "  " <> ruling]
            forwarded `shouldContain` [ruling]
            stopped
                `shouldBe` ["stopped", "HANDBACK FAILED no access", "Run: " <> child, ruling]

        it
            "hands a --child run's forwarded question back to its caller, never to the user"
            $ \world -> do
                _ <- startedIn world ["--child"]

                asked <-
                    succeeded =<< state world ["ask", "--kind", "Design", "which", "store?"]
                again <- succeeded =<< state world ["next"]

                map (take 1) [drop 1 asked, again]
                    `shouldSatisfy` all (all ("HANDBACK NEEDS_DECISION Design " `Text.isPrefixOf`))
                filter ("ASK user" `Text.isPrefixOf`) (asked <> again) `shouldBe` []

        it
            "tells a --child run resumed with its caller's answer how to record it, as no parent log does"
            $ \world -> do
                _ <- startedIn world ["--child"]
                asked : _ <-
                    succeeded =<< state world ["ask", "--kind", "Design", "which", "store?"]
                let qid = Text.drop (Text.length "asked ") asked

                waiting <- succeeded =<< state world ["next"]
                _ <- succeeded =<< state world ["answer", qid, "postgres"]
                answered <- succeeded =<< state world ["next"]

                waiting
                    `shouldContain` ["  resumed with the answer: state answer " <> qid <> " <answer>"]
                filter ("HANDBACK " `Text.isPrefixOf`) (take 1 answered) `shouldBe` []

        it
            "adopts an architect's confirmed design before its next ask, once: its Design question goes to the user"
            $ \world -> do
                _ <- startedIn world ["--flow", "architect"]
                _ <-
                    driveOn
                        world
                        ( [ Record ["fuel.set", "balanced"]
                          , Record ["architect.finalize"]
                          , Record ["derisk.enough"]
                          , Record ["derisk/notes.done"]
                          , Planned
                          ]
                            <> refinePasses
                        )
                -- No next after the confirm: the ask is the first command to meet it.
                _ <- succeeded =<< state world ["record", "confirm.confirmed"]
                adopted : asked <-
                    succeeded
                        =<< state world ["ask", "--kind", "Design", "--to", "user", "which", "store?"]
                _ <-
                    succeeded
                        =<< state world ["ask", "--kind", "Design", "--to", "user", "which", "queue?"]
                _ <- succeeded =<< state world ["next"]

                map (Text.isPrefixOf "ASK user") (drop 1 asked) `shouldBe` [True]
                adopted `shouldSatisfy` ("adopt.done -> deliver" `Text.isSuffixOf`)
                length . filter (== "adopt.done") <$> loggedEvents world `shouldReturn` 1

        it
            "asks a question its row answers of the user in one command, with --to user, as the turn's final text"
            $ \world -> do
                _ <- startedRun world

                askedLine : asked <-
                    succeeded
                        =<< state world ["ask", "--kind", "Pick", "--to", "user", "which", "rows?"]
                let qid = Text.drop (Text.length "asked ") askedLine

                asked
                    `shouldBe` [ "ASK user: notify the user, then write the question as your final text, with no tool call after it; then state answer "
                                    <> qid
                                    <> " <answer>"
                               ]
                reverse . take 2 . reverse <$> loggedEvents world
                    `shouldReturn` ["asked", "forwarded"]

        it
            "records a reply none of a Pick's options covers, saying it may be a new request"
            $ \world -> do
                _ <- startedRun world
                asked : _ <-
                    succeeded
                        =<< state world ["ask", "--kind", "Pick", "--to", "user", "which", "store?"]
                let qid = Text.drop (Text.length "asked ") asked

                answered <-
                    succeeded =<< state world ["answer", qid, "--other", "add", "a", "CLI", "first"]
                shown <- succeeded =<< state world ["show"]

                answered `shouldBe` ["answered " <> qid, Ask.replyNote]
                shown
                    `shouldContain` [ "answered:"
                                    , "  " <> qid <> " Pick: which store? - add a CLI first (" <> Ask.replyNote <> ")"
                                    ]

        for_ ["Design", "Scope"] $ \kind ->
            it
                ( "records a free-text reply to a "
                    <> Text.unpack kind
                    <> " question as only recorded, no new request"
                )
                $ \world -> do
                    _ <- startedRun world
                    [asked, _] <-
                        succeeded =<< state world ["ask", "--kind", kind, "which", "store?"]
                    let qid = Text.drop (Text.length "asked ") asked

                    answered <-
                        succeeded =<< state world ["answer", qid, "--other", "add", "a", "CLI", "first"]
                    shown <- succeeded =<< state world ["show"]
                    advised <- succeeded =<< state world ["next"]

                    (answered, filter (Text.isInfixOf Ask.replyNote) (shown <> advised))
                        `shouldBe` (["answered " <> qid], [])
                    shown
                        `shouldContain` ["answered:", "  " <> qid <> " " <> kind <> ": which store? - add a CLI first"]

        it
            "refuses to park a question in triage its row must answer itself, as it refuses its answer"
            $ \world -> do
                _ <- startedRun world
                [asked, _] <-
                    succeeded
                        =<< state world ["ask", "--kind", "Fact", "which", "store", "is", "used?"]
                let qid = Text.drop (Text.length "asked ") asked
                triaged <- loggedEvents world

                parked <- state world ["answer", qid, "--park", "after", "the", "release"]

                parked.code `shouldBe` 2
                drop (length triaged) <$> loggedEvents world `shouldReturn` ["refused"]

        it "forwards a question in triage before it parks it" $ \world -> do
            _ <- startedRun world
            [asked, _] <-
                succeeded =<< state world ["ask", "--kind", "Pick", "which", "rows?"]
            let qid = Text.drop (Text.length "asked ") asked
            triaged <- loggedEvents world

            _ <-
                succeeded =<< state world ["answer", qid, "--park", "after", "the", "release"]

            drop (length triaged) <$> loggedEvents world
                `shouldReturn` ["forwarded", "parked"]

        it "shows a forwarded question with the answer that came down for it" $ \world -> do
            _ <- startedRun world
            [asked, _] <-
                succeeded =<< state world ["ask", "--kind", "Design", "which", "store?"]
            let qid = Text.drop (Text.length "asked ") asked
            _ <- succeeded =<< state world ["answer", qid, "postgres"]

            shown <- succeeded =<< state world ["show"]

            shown
                `shouldContain` ["answered:", "  " <> qid <> " Design: which store? - postgres"]

        it "refuses the same open question from the same asker, naming the open one" $ \world -> do
            _ <- startedRun world
            [asked, _] <-
                succeeded =<< state world ["ask", "--kind", "Design", "which", "store?"]
            let qid = Text.drop (Text.length "asked ") asked

            again <- state world ["ask", "--kind", "Design", "which", "store?"]
            pending <- succeeded =<< state world ["pending"]

            (again.code, again.err)
                `shouldBe` ( 2
                           , ["state ask: the question - it is open already as " <> qid, "fix: state next"]
                           )
            pending `shouldBe` [qid <> " Design forwarded from this run: which store?"]

        it
            "refuses a question answered already, printing its answer and logging nothing"
            $ \world -> do
                _ <- startedRun world
                [asked, _] <-
                    succeeded =<< state world ["ask", "--kind", "Design", "which", "store?"]
                let qid = Text.drop (Text.length "asked ") asked
                _ <- succeeded =<< state world ["answer", qid, "postgres"]
                before' <- loggedEvents world

                again <- state world ["ask", "--kind", "Design", "which", "store?"]

                (again.code, again.err)
                    `shouldBe` ( 2
                               ,
                                   [ "state ask: the question - it is answered already as " <> qid <> ": postgres"
                                   , "fix: state next"
                                   ]
                               )
                loggedEvents world `shouldReturn` before'

        describe "a question's qid" $ do
            it "numbers the run's own question by the seq of the line that asks it" $ \world -> do
                _ <- drive world ([Record ["fuel.set", "balanced"]] <> atImplement)

                qid <- askedQId world ["--kind", "Pick", "which", "rows?"]

                ownAsked <$> logged world `shouldReturn` [(qid, qid)]

            it "numbers a worker's question the run asks by the seq of its line" $ \world -> do
                _ <- drive world ([Record ["fuel.set", "balanced"]] <> atImplement)

                qid <-
                    askedQId world ["--kind", "Pick", "--from", "implementer", "which", "rows?"]

                ownAsked <$> logged world `shouldReturn` [(qid, qid)]

            it "numbers a worker's stuck hand-back by the seq of the line asking it" $ \world -> do
                _ <- drive world ([Record ["fuel.set", "balanced"]] <> atImplement)

                _ <-
                    succeeded
                        =<< stateIn
                            world
                            "NEEDS_DECISION stuck: the same test fails\n"
                            ["handback", "implementer", "--slice", "s1"]

                map (uncurry (==)) . ownAsked <$> logged world `shouldReturn` [True]

            it
                "numbers a forked worker's stuck hand-back by the seq of its line, after the line closing its child"
                $ \world -> do
                    _ <- drive world ([Record ["fuel.set", "balanced"]] <> take 2 toImplement)

                    _ <-
                        succeeded
                            =<< stateIn
                                world
                                "NEEDS_DECISION stuck: two sources disagree\n"
                                ["handback", "researcher"]

                    map (uncurry (==)) . ownAsked <$> logged world `shouldReturn` [True]

            it "refuses a ruling whose basis names no line, logging no ruling" $ \world -> do
                _ <- drive world ([Record ["fuel.set", "balanced"]] <> atImplement)
                qid <- askedQId world ["--kind", "Pick", "which", "rows?"]

                ran <-
                    state
                        world
                        [ "rule"
                        , qid
                        , "--answer"
                        , "all"
                        , "--why"
                        , "the user said"
                        , "--cost"
                        , "none"
                        , "--basis"
                        , "h:00000000deadbeef"
                        ]

                (ran.code, ran.err)
                    `shouldBe` ( 2
                               ,
                                   [ "state rule: unknown_basis - the basis h:00000000deadbeef names no line this run logged"
                                   , "fix: state rule "
                                        <> qid
                                        <> " --answer \"<answer>\" --why \"<why>\" --cost \"<cost>\" --basis \"obvious:<why>\"  # or --basis with the id of the line that answered it"
                                   ]
                               )
                filter (== "ruled") <$> loggedEvents world `shouldReturn` []

            it "numbers a retry's question by the seq of the line that asks it" $ \world -> do
                parent <- tenXAtFanOut world
                child <- childRun world parent "/child" "t1"
                atWorktree world "/work"
                _ <-
                    succeeded
                        =<< stateIn
                            world
                            ("BLOCKED no access\nRun: " <> encodeUtf8 child)
                            ["handback", "engineer", "--child", child]

                _ <- succeeded =<< state world ["retry", "t1", "--why", "the token is set now"]

                map (uncurry (==)) . ownAsked <$> logged world `shouldReturn` [True]

            it "finishes a reopen a crash cut after the child's reopened, writing that once" $ \world -> do
                parent <- tenXAtFanOut world
                child <- childRun world parent "/child" "t1"
                _ <- succeeded =<< state world ["stop", "replan", "the", "lead", "died"]
                atWorktree world "/work"
                stopped <- length <$> loggedEvents world
                let reopen = state world ["retry", "t1", "--reopen", "--why", "the plan holds"]
                _ <- succeeded =<< reopen
                -- The crash: the lead's records of the reopen never landed.
                editLog world (take stopped)

                rerun <- succeeded =<< reopen

                lead <- drop stopped <$> loggedEvents world
                own <- filter (== "reopened") <$> loggedEventsIn world "/child"
                (any (("state init --resume " <> child) `Text.isInfixOf`) rerun, lead, own)
                    `shouldBe` (True, ["asked", "ruled", "resumed"], ["reopened"])

            it "numbers_every_own_question_the_kernel_logs_by_the_seq_of_its_line" $ \_ -> hedgehog $ do
                writes <-
                    forAll (Gen.list (Range.linear 1 10) (Gen.element [minBound .. maxBound]))
                asked <- evalIO $ do
                    world <- newWorld
                    _ <- drive world ([Record ["fuel.set", "balanced"]] <> take 2 toImplement)
                    for_ (zip [1 :: Int ..] writes) $ \(i, write) ->
                        let text = Text.pack (show i)
                         in case write of
                                Note -> state world ["note", "--topic", "t", "--tier", "useful", text]
                                OwnAsk -> state world ["ask", "--kind", "Pick", "q" <> text <> "?"]
                                AskFrom ->
                                    state
                                        world
                                        ["ask", "--kind", "Pick", "--from", "researcher", "q" <> text <> "?"]
                                Stuck ->
                                    stateIn
                                        world
                                        (encodeUtf8 ("NEEDS_DECISION stuck: s" <> text <> "\n"))
                                        ["handback", "researcher"]
                                Spawn -> state world ["record", "gather/research.spawned"]
                                Next -> state world ["next"]
                    ownAsked <$> logged world
                cover 30 "a question" (not (null asked))
                map fst asked === map snd asked

        describe "the 10x" $ do
            it "spawns the first task, the second waiting on it" $ \world -> do
                _ <- tenXAtFanOut world

                advised <- succeeded =<< state world ["next"]

                take 1 advised `shouldBe` ["SPAWN engineer --task t1 background: yes"]

            it
                "spawns a --child 10x's tasks in the foreground, as a subagent cannot wait on the background"
                $ \world -> do
                    _ <- tenXAtFanOutBy world ["--child"] [plainTask "t1" []]

                    advised <- succeeded =<< state world ["next"]

                    take 1 advised `shouldBe` ["SPAWN engineer --task t1 background: no"]

            it "spawns a task's child as the role leading its task's flow" $ \world -> do
                _ <- tenXAtFanOutOf world [(plainTask "t1" []) {flow = TenXFlow}]

                advised <- succeeded =<< state world ["next"]

                take 1 advised `shouldBe` ["SPAWN 10x --task t1 background: yes"]

            it
                "logs a child's spawn in its parent's log once, a retried init joining the same run"
                $ \world -> do
                    parent <- tenXAtFanOut world

                    child <- childRun world parent "/child" "t1"
                    again <-
                        succeeded
                            =<< state world ["init", "--notes", "/child", "--parent", parent, "--task", "t1"]

                    again
                        `shouldBe` [ "resumed " <> child
                                   , "run " <> child
                                   , "next: state next"
                                   ]
                    filter (== "spawned") <$> loggedEvents world `shouldReturn` ["spawned"]

            it
                "logs a child's spawn in its parent's log once a retried init resumes a child its parent never took"
                $ \world -> do
                    parent <- tenXAtFanOut world
                    child <- childRun world parent "/child" "t1"
                    -- As when the child's run started but the write to its parent's log failed.
                    editLog world (filter (\row -> row.eventType /= ("spawned" :: Text)))

                    again <-
                        succeeded
                            =<< state world ["init", "--notes", "/child", "--parent", parent, "--task", "t1"]
                    _ <-
                        succeeded
                            =<< state world ["init", "--notes", "/child", "--parent", parent, "--task", "t1"]

                    take 1 again `shouldBe` ["resumed " <> child]
                    filter (== "spawned") <$> loggedEvents world `shouldReturn` ["spawned"]

            it "starts a child on the flow its parent's fan-out runs" $ \world -> do
                parent <- tenXAtFanOut world

                child <- childRun world parent "/child" "t1"
                shown <- succeeded =<< state world ["show"]

                take 1 shown `shouldBe` ["run: " <> child <> " (engineer)"]

            it "refuses a child --flow other than its task's, logging no spawn" $ \world -> do
                parent <- tenXAtFanOut world
                atWorktree world childWorktree

                refused <-
                    state
                        world
                        [ "init"
                        , "--notes"
                        , "/child"
                        , "--flow"
                        , "10x"
                        , "--parent"
                        , parent
                        , "--task"
                        , "t1"
                        ]

                (refused.code, refused.err)
                    `shouldBe` ( 2
                               ,
                                   [ "state init: --flow 10x - task t1 runs the engineer flow"
                                   , "fix: state brief engineer --task t1, in the parent's worktree, prints the init line"
                                   ]
                               )
                filter (== "spawned") <$> loggedEvents world `shouldReturn` []

            it "starts a 10x child for a task whose flow is 10x, --flow named or not" $ \world -> do
                parent <-
                    tenXAtFanOutOf
                        world
                        [(plainTask "t1" []) {flow = TenXFlow}, (plainTask "t2" []) {flow = TenXFlow}]
                atWorktree world childWorktree
                named <-
                    succeeded
                        =<< state
                            world
                            [ "init"
                            , "--notes"
                            , "/child"
                            , "--flow"
                            , "10x"
                            , "--parent"
                            , parent
                            , "--task"
                            , "t1"
                            ]
                namedShown <- succeeded =<< state world ["show"]
                atWorktree world "/other-work"
                _ <-
                    succeeded
                        =<< state world ["init", "--notes", "/other", "--parent", parent, "--task", "t2"]
                unnamedShown <- succeeded =<< state world ["show"]

                map (Text.takeWhile (/= ' ')) named `shouldBe` ["started", "run", "next:"]
                map (take 1) [namedShown, unnamedShown]
                    `shouldSatisfy` all (all (" (10x)" `Text.isSuffixOf`))

            it "refuses an engineer child for a task whose flow is 10x" $ \world -> do
                parent <- tenXAtFanOutOf world [(plainTask "t1" []) {flow = TenXFlow}]
                atWorktree world childWorktree

                refused <-
                    state
                        world
                        [ "init"
                        , "--notes"
                        , "/child"
                        , "--flow"
                        , "engineer"
                        , "--parent"
                        , parent
                        , "--task"
                        , "t1"
                        ]

                (refused.code, refused.err)
                    `shouldBe` ( 2
                               ,
                                   [ "state init: --flow engineer - task t1 runs the 10x flow"
                                   , "fix: state brief 10x --task t1, in the parent's worktree, prints the init line"
                                   ]
                               )

            it
                "starts a child at its task's Fuel, so its first next is the step, in the foreground"
                $ \world -> do
                    parent <- tenXAtFanOutOf world [(plainTask "t1" []) {fuel = Max}]
                    _ <- childRun world parent "/child" "t1"

                    advised <- succeeded =<< state world ["next"]

                    take 1 advised `shouldBe` ["RUN one option below"]
                    advised
                        `shouldSatisfy` any ("which spawns a researcher in the foreground" `Text.isInfixOf`)
                    -- The child runs at its task's Max: one researcher per group, no count.
                    filter ("Researchers: " `Text.isInfixOf`) advised
                        `shouldBe` ["  Researchers: 0 used, one per group"]

            it "starts a child whose --flow names its parent's fan-out's" $ \world -> do
                parent <- tenXAtFanOut world
                atWorktree world childWorktree

                accepted <-
                    state
                        world
                        [ "init"
                        , "--notes"
                        , "/child"
                        , "--flow"
                        , "engineer"
                        , "--parent"
                        , parent
                        , "--task"
                        , "t1"
                        ]

                (accepted.code, map (Text.takeWhile (/= ' ')) accepted.out)
                    `shouldBe` (0, ["started", "run", "next:"])

            it "refuses a child for a task the parent's breakdown lacks, logging no spawn" $ \world -> do
                parent <- tenXAtFanOut world
                atWorktree world childWorktree

                refused <-
                    state world ["init", "--notes", "/child", "--parent", parent, "--task", "t9"]

                (refused.code, refused.err)
                    `shouldBe` ( 2
                               ,
                                   [ "state init: --task t9 - task t9 is not in the breakdown"
                                   , "fix: state brief engineer, in the parent's worktree, prints the init line"
                                   ]
                               )
                filter (== "spawned") <$> loggedEvents world `shouldReturn` []

            it "refuses a child its parent cannot take, leaving its worktree no run" $ \world -> do
                parent <- startedRun world
                atWorktree world childWorktree

                ran <-
                    state world ["init", "--notes", "/child", "--parent", parent, "--task", "t1"]
                shown <- state world ["show"]

                (ran.code, shown.code) `shouldBe` (2, 2)
                take 1 shown.err
                    `shouldBe` ["state show: no run in this worktree - no state init ran here"]

            it
                "records a child's hand-back that names its run, and refuses one that does not"
                $ \world -> do
                    parent <- tenXAtFanOut world
                    child <- childRun world parent "/child" "t1"
                    atWorktree world "/work"

                    unnamed <- stateIn world "READY https://pr/1\n" ["handback", "engineer"]
                    named <-
                        stateIn
                            world
                            (encodeUtf8 ("READY https://pr/1\nRun: " <> child <> "\n"))
                            ["handback", "engineer"]

                    unnamed.code `shouldBe` 2
                    (named.code, recorded named.out)
                        `shouldBe` (0, ["handed_back -> engineers", "task -> engineers"])

            it
                "hands a child's question up once, however its log grew before next delivered it again"
                $ \world -> do
                    parent <- tenXAtFanOut world
                    _ <- childRun world parent "/child" "t1"
                    _ <- succeeded =<< state world ["ask", "--kind", "Design", "which", "store?"]
                    once <- loggedEvents world
                    _ <- succeeded =<< state world ["record", "gather.research"]

                    again <- succeeded =<< state world ["next"]

                    take 1 again
                        `shouldSatisfy` all ("HANDBACK NEEDS_DECISION Design " `Text.isPrefixOf`)
                    again `shouldSatisfy` (not . any ("parent: " `Text.isPrefixOf`))
                    loggedEvents world `shouldReturn` once

            it
                "refuses a child's own answer to the question its parent answers, telling it to hand the question back"
                $ \world -> do
                    parent <- tenXAtFanOut world
                    _ <- childRun world parent "/child" "t1"
                    qid <- askedQId world ["--kind", "Scope", "which", "scope?"]
                    before' <- loggedEvents world

                    own <- state world ["answer", qid, "yes"]

                    (own.code, own.err)
                        `shouldBe` ( 2
                                   ,
                                       [ "state answer: the answer to "
                                            <> qid
                                            <> " - the parent run "
                                            <> parent
                                            <> " answers it"
                                       , "fix: hand it back as state next prints; the parent's answer comes down to this run"
                                       ]
                                   )
                    loggedEvents world `shouldReturn` before'

            -- Both refine the plan; a decided one is then neither presented nor confirmed.
            for_
                [ (ChildConfirms, init refinedTranscript)
                , (ParentDecided, refinedTranscript <> ["confirm.confirmed -> draft"])
                ]
                $ \(plan, transcript) ->
                    it
                        ( "refines a child's plan, then passes it per its task's plan call, asking its parent nothing: "
                            <> show plan
                        )
                        $ \world -> do
                            parent <- tenXAtFanOutOf world [(plainTask "t1" []) {plan}]
                            _ <- childRun world parent "/child" "t1"
                            _ <- succeeded =<< state world ["record", "gather.enough"]
                            _ <- succeeded =<< state world ["record", "gather/notes.done"]
                            _ <- succeeded =<< state world ["record", "derisk.enough"]
                            _ <- succeeded =<< state world ["record", "derisk/notes.done"]
                            putFile world "/child/plan.md" "the plan"
                            planned <- succeeded =<< state world ["record", "plan.done", "/child/plan.md"]
                            advised <- succeeded =<< state world ["next"]
                            passed <- driveOn world (take 4 refinePasses)

                            recorded (planned <> advised <> concat passed) `shouldBe` transcript
                            filter (== "asked") <$> loggedEvents world `shouldReturn` []

            it
                "resumes a child that asked, was resumed, then lost its agent as a fresh agent, with the answer"
                $ \world -> do
                    parent <- tenXAtFanOut world
                    _ <- succeeded =<< state world ["record", "spawning", "t1"]
                    child <- childRun world parent "/child" "t1"
                    qid <- askedQId world ["--kind", "Design", "--to", "user", "which", "store?"]
                    atWorktree world "/work"
                    _ <- succeeded =<< state world ["answer", qid, "postgres"]
                    _ <- succeeded =<< state world ["record", "resumed", child]
                    _ <-
                        succeeded =<< state world ["record", "gone", child, "its", "session", "closed"]

                    advised <- succeeded =<< state world ["next"]

                    take 1 advised
                        `shouldBe` [ "RESUME "
                                        <> child
                                        <> " released: its session closed: a fresh engineer with its spawn prompt and the answer to "
                                        <> qid
                                        <> ": postgres"
                                        <> resumeTail child
                                   ]

            it
                "resumes a child that asked, was resumed, then handed its run over as a fresh agent, with the answer"
                $ \world -> do
                    parent <- tenXAtFanOut world
                    _ <- succeeded =<< state world ["record", "spawning", "t1"]
                    child <- childRun world parent "/child" "t1"
                    qid <- askedQId world ["--kind", "Design", "--to", "user", "which", "store?"]
                    atWorktree world "/work"
                    _ <- succeeded =<< state world ["answer", qid, "postgres"]
                    _ <- succeeded =<< state world ["record", "resumed", child]
                    atWorktree world childWorktree
                    _ <-
                        succeeded
                            =<< state
                                world
                                ["handover", "--reason", "user", "--summary", "s", "--next", "go on"]
                    atWorktree world "/work"

                    advised <- succeeded =<< state world ["next"]

                    take 1 advised
                        `shouldBe` [ "RESUME "
                                        <> child
                                        <> " handed over (user): a fresh engineer with its spawn prompt and the answer to "
                                        <> qid
                                        <> ": postgres"
                                        <> resumeTail child
                                   ]

            it "drops a parked task's forwarded question from pending and next" $ \world -> do
                parent <- tenXAtFanOut world
                _ <- childRun world parent "/child" "t1"
                _ <- succeeded =<< state world ["ask", "--kind", "Design", "which", "store?"]
                atWorktree world "/work"
                asked <- succeeded =<< state world ["pending"]

                _ <-
                    succeeded
                        =<< state world ["record", "task", "t1", "parked", "out", "of", "scope"]
                pending <- succeeded =<< state world ["pending"]
                advised <- succeeded =<< state world ["next"]

                asked `shouldSatisfy` any ("which store?" `Text.isSuffixOf`)
                pending `shouldBe` []
                advised `shouldSatisfy` (not . any ("which store?" `Text.isInfixOf`))

            it
                "writes the top's answer down to every run below, each resuming the next with it"
                $ \world -> do
                    (_, mid, grand) <- threeLevels world
                    qid <- climbed world

                    answered <- succeeded =<< state world ["answer", qid, "postgres"]
                    topNext <- succeeded =<< state world ["next"]
                    atWorktree world midWorktree
                    midNext <- succeeded =<< state world ["next"]
                    atWorktree world grandWorktree
                    grandShown <- succeeded =<< state world ["show"]

                    answered `shouldBe` ["answered " <> qid]
                    take 1 topNext
                        `shouldBe` [ "RESUME "
                                        <> mid
                                        <> " with the answer to "
                                        <> qid
                                        <> ": postgres"
                                        <> resumeTail mid
                                   ]
                    take 1 midNext
                        `shouldBe` [ "RESUME "
                                        <> grand
                                        <> " with the answer to "
                                        <> qid
                                        <> ": postgres"
                                        <> resumeTail grand
                                   ]
                    grandShown
                        `shouldContain` ["answered:", "  " <> qid <> " Design: which store? - postgres"]
                    answersIn world `shouldReturn` [1, 1, 1]

            it
                "tells an answer it could not write down, and a retry lands it once in every run below"
                $ \world -> do
                    (_, mid, grand) <- threeLevels world
                    qid <- climbed world
                    editLogIn world grandNotes appendUnread

                    failed <- succeeded =<< state world ["answer", qid, "it's postgres"]
                    editLogIn world grandNotes lessUnread
                    retried <- succeeded =<< state world ["answer", qid, "it's postgres"]

                    drop 1 failed `shouldSatisfy` \case
                        [why, fix] ->
                            ("child " <> grand <> ": ") `Text.isPrefixOf` why
                                && fix
                                    == "fix: cd "
                                        <> Text.pack grandWorktree
                                        <> " && state answer "
                                        <> qid
                                        <> " 'it'\\''s postgres' --by "
                                        <> mid
                        _ -> False
                    retried `shouldBe` ["answered " <> qid]
                    answersIn world `shouldReturn` [1, 1, 1]

            it
                "names the cd into the worktree the store places the asking child at, for an answer it could not write down"
                $ \world -> do
                    (_, mid, _) <- threeLevels world
                    qid <- climbed world
                    atWorktree world grandWorktree
                    addWorktree world "/grand work"
                    _ <- succeeded =<< state world ["move", "/grand work"]
                    atWorktree world "/work"
                    editLogIn world grandNotes appendUnread

                    failed <- succeeded =<< state world ["answer", qid, "postgres"]

                    drop 2 failed
                        `shouldBe` ["fix: cd '/grand work' && state answer " <> qid <> " postgres --by " <> mid]

            it "takes the same answer again, appending nothing to any run" $ \world -> do
                _ <- threeLevels world
                qid <- climbed world
                _ <- succeeded =<< state world ["answer", qid, "postgres"]

                same <- succeeded =<< state world ["answer", qid, "postgres"]

                same `shouldBe` ["answered " <> qid]
                answersIn world `shouldReturn` [1, 1, 1]

            it "refuses another answer to a question it holds an answer to" $ \world -> do
                _ <- threeLevels world
                qid <- climbed world
                _ <- succeeded =<< state world ["answer", qid, "postgres"]

                other <- state world ["answer", qid, "sqlite"]

                (other.code, other.err)
                    `shouldBe` ( 2
                               ,
                                   [ "state answer: another answer to "
                                        <> qid
                                        <> " - it was answered already: postgres"
                                   , "fix: state next  # the first answer stands"
                                   ]
                               )

            describe "a direct child, of a parent at no fan-out" $ do
                it "is refused by a parent at a fan-out: it takes one of its tasks" $ \world -> do
                    parent <- tenXAtFanOut world
                    atWorktree world childWorktree

                    refused <- state world ["init", "--notes", "/child", "--parent", parent]

                    (refused.code, refused.err)
                        `shouldBe` ( 2
                                   ,
                                       [ "state init: --parent "
                                            <> parent
                                            <> " - its run is at a fan-out: a child takes one of its tasks"
                                       , "fix: state brief engineer, in the parent's worktree, prints the init line"
                                       ]
                                   )
                    filter (== "spawned") <$> loggedEvents world `shouldReturn` []

                it
                    "writes a grandchild's question, forwarded by the middle run and ruled at the top, down to the grandchild"
                    $ \world -> do
                        _ <- directLevels world
                        qid <- askedQId world ["--kind", "Design", "which", "store?"]
                        atWorktree world midWorktree
                        _ <- succeeded =<< state world ["forward", qid]
                        atWorktree world "/work"
                        pending <- succeeded =<< state world ["pending"]

                        ruled <-
                            succeeded
                                =<< state
                                    world
                                    ["rule", qid, "--answer", "postgres", "--why", "already used", "--cost", "none"]
                        atWorktree world grandWorktree
                        grandShown <- succeeded =<< state world ["show"]

                        pending `shouldSatisfy` any ("which store?" `Text.isSuffixOf`)
                        ruled `shouldBe` ["ruled " <> qid]
                        grandShown
                            `shouldContain` ["answered:", "  " <> qid <> " Design: which store? - postgres"]
                        answersIn world `shouldReturn` [0, 1, 1]

                it
                    "answers a child's question in triage with state answer, forwarding and answering in one, down to the grandchild"
                    $ \world -> do
                        _ <- directLevels world
                        qid <- askedQId world ["--kind", "Design", "which", "store?"]
                        atWorktree world midWorktree
                        _ <- succeeded =<< state world ["forward", qid]
                        atWorktree world "/work"
                        triaging <- loggedEvents world

                        answered <- succeeded =<< state world ["answer", qid, "postgres"]
                        closed <- loggedEvents world

                        answered `shouldBe` ["answered " <> qid]
                        drop (length triaging) closed `shouldBe` ["forwarded", "answered"]
                        answersIn world `shouldReturn` [1, 1, 1]

                it
                    "parks a child's question from the parent: the grandchild's next says so, the parent goes on, a later answer closes it"
                    $ \world -> do
                        _ <- directLevels world
                        qid <- askedQId world ["--kind", "Design", "which", "store?"]
                        atWorktree world midWorktree
                        _ <- succeeded =<< state world ["forward", qid]
                        atWorktree world "/work"

                        parked <-
                            succeeded =<< state world ["answer", qid, "--park", "after", "the", "release"]
                        topNext <- succeeded =<< state world ["next"]
                        atWorktree world grandWorktree
                        grandNext <- succeeded =<< state world ["next"]
                        atWorktree world "/work"
                        _ <- succeeded =<< state world ["answer", qid, "postgres"]
                        atWorktree world grandWorktree
                        grandAnswered <- succeeded =<< state world ["next"]

                        parked `shouldBe` ["parked " <> qid]
                        take 1 topNext `shouldSatisfy` (not . any ("PARKED" `Text.isPrefixOf`))
                        take 1 grandNext
                            `shouldBe` ["PARKED " <> qid <> " after the release - end your turn"]
                        take 1 grandAnswered `shouldSatisfy` (not . any ("PARKED" `Text.isPrefixOf`))
                        answersIn world `shouldReturn` [1, 1, 1]

                it
                    "tells a child its parked question stays open until the parent's answer comes down"
                    $ \world -> do
                        (_, mid, _) <- directLevels world
                        qid <- askedQId world ["--kind", "Design", "which", "store?"]
                        atWorktree world midWorktree
                        _ <- succeeded =<< state world ["forward", qid]
                        atWorktree world "/work"
                        _ <-
                            succeeded =<< state world ["answer", qid, "--park", "after", "the", "release"]
                        atWorktree world grandWorktree

                        grandNext <- succeeded =<< state world ["next"]

                        grandNext
                            `shouldContain` ["  it stays open until the parent run " <> mid <> " answers it"]

                it "ruling_answering_or_parking_one_child_question_changes_no_other_child_log" $ \_ -> hedgehog $ do
                    children <- forAll (Gen.int (Range.linear 2 4))
                    asker <- forAll (Gen.int (Range.linear 1 children))
                    -- The parent's command on the asker's question, its words after the qid, and the one event it writes down there.
                    (command, rest, written) <-
                        forAll . Gen.element $
                            [
                                ( "rule"
                                , ["--answer", "postgres", "--why", "already used", "--cost", "none"]
                                , "answered"
                                )
                            , ("answer", ["postgres"], "answered")
                            , ("answer", ["--other", "add", "a", "CLI"], "answered")
                            , ("answer", ["--park", "after", "the", "release"], "parked")
                            ]
                    (asked, ruled) <- evalIO $ do
                        world <- newWorld
                        parent <- startedIn world ["--flow", "10x"]
                        qids <- for [1 .. children] $ \i -> do
                            atWorktree world (directWorktree i)
                            _ <-
                                startedIn world ["--notes", Text.pack (directNotes i), "--parent", parent]
                            askedQId world ["--kind", "Design", "which", "store?"]
                        asked <- traverse (loggedIn world . directNotes) [1 .. children]
                        atWorktree world "/work"
                        for_ [qid | (i, qid) <- zip [1 ..] qids, i == asker] $ \qid ->
                            succeeded =<< state world ([command, qid] <> rest)
                        ruled <- traverse (loggedIn world . directNotes) [1 .. children]
                        pure (asked, ruled)
                    let others = filter ((/= asker) . fst) . zip [1 ..]
                        grown =
                            [ map (eventType . (.event)) (drop (length b) a)
                            | (i, b, a) <- zip3 [1 ..] asked ruled
                            , i == asker
                            ]
                    others ruled === others asked
                    grown === [[written]]

            it "shows each task, its PR and what is held" $ \world -> do
                _ <- tenXAtFanOut world
                for_
                    [ ["task", "t1", "review", prUrl]
                    , ["held", "t2", "https://github.com/o/r/issues/9"]
                    ]
                    $ \argv -> succeeded =<< state world ("record" : argv)

                shown <- succeeded =<< state world ["show"]

                shown
                    `shouldContain` [ "task t1: not started, PR review " <> prUrl <> ", tries 0"
                                    , "task t2: not started, tries 0, held https://github.com/o/r/issues/9"
                                    ]

            it "clears a held wake once acted on, keeping the others" $ \world -> do
                _ <- tenXAtFanOut world
                for_
                    [ ["held", "t2", "https://pr/2#a"]
                    , ["held", "t2", "https://pr/2#b"]
                    , ["acted", "t2", "https://pr/2#a"]
                    ]
                    $ \argv -> succeeded =<< state world ("record" : argv)

                shown <- succeeded =<< state world ["show"]

                shown `shouldContain` ["task t2: not started, tries 0, held https://pr/2#b"]

            it
                "names the breakdown's seq on the spawn, the child's spawned and its hand-back"
                $ \world -> do
                    parent <- tenXAtFanOut world
                    _ <- succeeded =<< state world ["record", "spawning", "t1"]
                    _ <- childRun world parent "/child" "t1"
                    _ <- state world ["stop", "failed", "no", "access"]

                    envelopes <- logged world

                    -- A breakdown is named by its first task's add.
                    let breakdownAt = [e.seq | e <- envelopes, eventType e.event == "task_added"]
                        refs =
                            [("spawning" :: Text, ref) | Spawning ref <- map (.event) envelopes]
                                <> [("spawned", ref) | Spawned (Child _ (Tasked ref) _) <- map (.event) envelopes]
                                <> [("handed_back", ref) | HandedBack _ (Just ref) _ <- map (.event) envelopes]
                    [(name, ref.task, Just ref.breakdown) | (name, ref) <- refs]
                        `shouldBe` [ (name, TaskId "t1", listToMaybe breakdownAt)
                                   | name <- ["spawning", "spawned", "handed_back"]
                                   ]

            it
                "moves an epic along its table, printing its row, and refuses every other move"
                $ \world -> do
                    _ <- startedIn world ["--flow", "10x"]
                    let epic argv = (\ran -> (ran.code, ran.out, ran.err)) <$> state world ("epic" : argv)
                        refusedWith what why fix = (2, [], ["state epic: " <> what <> " - " <> why, "fix: " <> fix])
                        row = "epic limits o/r epic/limits "
                        replacement = prUrl <> "1"

                    ranAll <-
                        traverse
                            epic
                            [ ["ready", "limits", "--pr", prUrl]
                            , ["open", "limits", "--repo", "o/r", "--branch", "epic/limits"]
                            , ["open", "limits", "--repo", "o/r", "--branch", "epic/limits"]
                            , ["merged", "limits"]
                            , ["ready", "limits", "--pr", prUrl]
                            , ["ready", "limits", "--pr", replacement]
                            , ["merged", "limits"]
                            , ["merged", "limits"]
                            , ["ready", "limits", "--pr", prUrl]
                            ]

                    ranAll
                        `shouldBe` [ refusedWith
                                        "unknown_epic"
                                        "the run never opened epic limits"
                                        "state epic open limits --repo \"<owner>/<repo>\" --branch \"<branch>\""
                                   ,
                                       ( 0
                                       ,
                                           [ row <> "open"
                                           , "next: state task add <id> <title> --base on_epic:limits --branch <branch> --fuel <fuel>, once per task built on it"
                                           ]
                                       , []
                                       )
                                   , refusedWith
                                        "epic_exists"
                                        "the run opened epic limits already"
                                        "state next  # the epic stays open"
                                   , refusedWith
                                        "epic_not_ready"
                                        "epic limits is not ready for review: it is open still"
                                        "state epic ready limits --pr \"<pr-url>\"  # once its final PR is open"
                                   ,
                                       ( 0
                                       , [row <> "ready_for_review " <> prUrl, "tasks on it: none", "next: state next"]
                                       , []
                                       )
                                   , -- A replacement final PR, after the first one closed.

                                       ( 0
                                       ,
                                           [ row <> "ready_for_review " <> replacement
                                           , "tasks on it: none"
                                           , "next: state next"
                                           ]
                                       , []
                                       )
                                   , (0, [row <> "merged " <> replacement, "next: state next"], [])
                                   , -- Merged already: the goal holds.
                                     (0, [row <> "merged " <> replacement, "next: state next"], [])
                                   , refusedWith
                                        "epic_not_open"
                                        "epic limits merged already: a merged epic takes no new final PR"
                                        "state epic open \"<id>\" --repo \"<owner>/<repo>\" --branch \"<branch>\"  # a next epic"
                                   ]

            it
                "refuses a breakdown on an epic the run never opened, then takes it once opened"
                $ \world -> do
                    _ <- startedIn world ["--flow", "10x"]
                    let added = taskAddArgs ((plainTask "t1" []) {base = OnEpic (epicNamed "limits")})
                    _ <-
                        succeeded
                            =<< state world ["override", "breakdown", "the", "plan", "is", "agreed"]

                    refused <- state world added
                    _ <-
                        succeeded
                            =<< state
                                world
                                ["epic", "open", "limits", "--repo", "o/r", "--branch", "epic/limits"]
                    taken <- traverse (state world) [added, ["record", "breakdown.done"]]

                    (refused.code, take 1 refused.err, map (.code) taken)
                        `shouldBe` (2, ["state task: unknown_epic - the run never opened epic limits"], [0, 0])

            it "records a task's head as its row, and refuses a short sha" $ \world -> do
                _ <- tenXAtFanOut world
                let sha = Text.replicate 4 "0123456789"

                ran <- succeeded =<< state world ["record", "task", "head", "t1", sha]
                short <- state world ["record", "task", "head", "t1", "0123456"]
                envelopes <- logged world

                ran `shouldBe` ["task t1 head " <> sha, "next: state next"]
                (short.code, take 1 short.err)
                    `shouldBe` ( 2
                               ,
                                   [ "state record: record task - 0123456 is not a full commit sha, 40 or 64 lowercase hex characters"
                                   ]
                               )
                [ref.task | TaskHead ref _ <- map (.event) envelopes] `shouldBe` [TaskId "t1"]

            it
                "changes a task's base for its brief, and refuses a base closing a cycle or on no epic"
                $ \world -> do
                    _ <- tenXAtFanOut world
                    let rebase task base = state world ["task", "change", task, "--base", base]

                    changed <- succeeded =<< rebase "t2" "on_task:t1"
                    brief <- succeeded =<< state world ["brief", "engineer", "--task", "t2"]
                    refusals <-
                        traverse
                            (fmap (\ran -> (ran.code, take 1 ran.err)) . uncurry rebase)
                            [("t1", "on_task:t2"), ("t1", "on_epic:nope"), ("t9", "on_default")]

                    take 1 changed `shouldSatisfy` all ("task_changed" `Text.isInfixOf`)
                    drop 1 changed `shouldBe` ["next: state next"]
                    brief `shouldContain` ["Base: on_task:t1"]
                    refusals
                        `shouldBe` [
                                       ( 2
                                       ,
                                           [ "state task: task_cycle - tasks t1 t2 would build on each other in a cycle, by their bases and dependencies"
                                           ]
                                       )
                                   , (2, ["state task: unknown_epic - the run never opened epic nope"])
                                   , (2, ["state task: unknown_task - task t9 is not in the breakdown"])
                                   ]

            it "briefs a task built on an epic with the epic's branch as its base" $ \world -> do
                _ <- tenXAtFanOut world
                _ <-
                    succeeded
                        =<< state world ["epic", "open", "toy", "--repo", "o/r", "--branch", "epic/toy"]
                _ <- succeeded =<< state world ["task", "change", "t1", "--base", "on_epic:toy"]

                brief <- succeeded =<< state world ["brief", "engineer", "--task", "t1"]

                filter ("Base: " `Text.isPrefixOf`) brief `shouldBe` ["Base: epic/toy"]

            it "records a task delivered, its PR left open, as its status" $ \world -> do
                _ <- tenXAtFanOut world

                _ <- succeeded =<< state world ["record", "task", "t1", "delivered", prUrl]
                shown <- succeeded =<< state world ["show"]

                shown
                    `shouldSatisfy` any
                        ( \l ->
                            "task t1: " `Text.isPrefixOf` l && ("PR delivered " <> prUrl) `Text.isInfixOf` l
                        )

            it "briefs an engineer with its task's fields, then its init line" $ \world -> do
                run <- tenXAtFanOut world

                brief <- succeeded =<< state world ["brief", "engineer", "--task", "t2"]

                brief
                    `shouldBe` [ "Task: t2"
                               , "Title: Task t2"
                               , "Fuel: Balanced"
                               , "Base: on_default"
                               , "Branch: t2"
                               , "Depends on: t1"
                               , "QA: no"
                               , "Heavy: yes"
                               , "Security-sensitive: none"
                               , ""
                               , "state init --notes <dir> --parent " <> run <> " --task t2"
                               ]

            it "briefs a 10x task's init line with its flow, whichever lead role asks" $ \world -> do
                run <- tenXAtFanOutOf world [(plainTask "t1" []) {flow = TenXFlow}]

                briefs <-
                    traverse
                        (\role -> succeeded =<< state world ["brief", role, "--task", "t1"])
                        ["engineer", "10x"]

                map (drop 10) briefs
                    `shouldBe` replicate
                        2
                        ["state init --notes <dir> --flow 10x --parent " <> run <> " --task t1"]

            it
                "briefs an engineer to rejoin the child run its task waits on, never a new one"
                $ \world -> do
                    parent <-
                        tenXAtFanOutOf
                            world
                            [ (plainTask "t1" [])
                                { branch = Branch "feat/x"
                                , repo = Just (Repo "o" "r")
                                , worktree = shellPath "/wt/t1"
                                }
                            ]
                    child <- childRun world parent "/child" "t1"
                    _ <- askedQId world ["--kind", "Design", "which", "store?"]
                    atWorktree world "/work"

                    brief <- succeeded =<< state world ["brief", "engineer", "--task", "t1"]

                    drop 10 brief `shouldBe` ["cd /wt/t1 && state init --resume " <> child]

            it "briefs an engineer to init in its task's worktree and its repo's notes dir" $ \world -> do
                run <-
                    tenXAtFanOutOf
                        world
                        [ (plainTask "t1" [])
                            { branch = Branch "feat/x"
                            , repo = Just (Repo "o" "r")
                            , worktree = shellPath "/wt/t1"
                            }
                        ]

                brief <- succeeded =<< state world ["brief", "engineer", "--task", "t1"]

                drop 10 brief
                    `shouldBe` [ "cd /wt/t1 && state init --notes /tmp/engineer-o-r-feat-x/ --parent "
                                    <> run
                                    <> " --task t1"
                               ]

            it
                "briefs an engineer a notes dir whose branch slug holds nothing a shell reads"
                $ \world -> do
                    run <-
                        tenXAtFanOutOf
                            world
                            [ (plainTask "t1" [])
                                { branch = Branch "feat/x;rm -rf $(y)`z`|w"
                                , repo = Just (Repo "o" "r")
                                }
                            ]

                    brief <- succeeded =<< state world ["brief", "engineer", "--task", "t1"]

                    drop 10 brief
                        `shouldBe` [ "state init --notes /tmp/engineer-o-r-feat-x-rm--rf---y--z--w/ --parent "
                                        <> run
                                        <> " --task t1"
                                   ]

            it "briefs a round task with the PR it stays on" $ \world -> do
                _ <- tenXAtFanOutOf world [roundTask "t1" prUrl]

                brief <- succeeded =<< state world ["brief", "engineer", "--task", "t1"]

                filter ("Round on PR: " `Text.isPrefixOf`) brief
                    `shouldBe` ["Round on PR: " <> prUrl]

            it "refuses to brief an engineer for a task the breakdown lacks" $ \world -> do
                _ <- tenXAtFanOut world

                ran <- state world ["brief", "engineer", "--task", "t9"]

                ran.code `shouldBe` 2

        describe "brief" $ do
            it "gives a refactorer its step's task and the stop rule" $ \world -> do
                _ <- drive world []

                stopRule <- succeeded =<< state world ["render", "stop-rule"]
                brief <-
                    succeeded =<< state world ["brief", "refactorer", "--section", "refactor"]

                take 1 brief `shouldBe` ["## refactor"]
                brief `shouldSatisfy` (stopRule `isSuffixOf`)

            it "gives each PR-body writer and the ci-fixer the stop rule" $ \world -> do
                _ <- drive world []

                stopRule <- succeeded =<< state world ["render", "stop-rule"]
                briefs <-
                    traverse
                        (\(role, step) -> succeeded =<< state world ["brief", role, "--section", step])
                        [ ("pr-describer", "describe")
                        , ("pr-visualizer", "visual")
                        , ("pr-simplifier", "simplify_pr")
                        , ("ci-fixer", "fix_pr")
                        ]

                briefs `shouldSatisfy` all (stopRule `isSuffixOf`)

            it
                "gives a fixer only the step the run is at, and a worker no command of the lead's"
                $ \world -> do
                    _ <-
                        drive
                            world
                            ( atReview
                                <> [ Commit
                                   , ChildReview [] 1 []
                                   , Slicing ["add", "f1", "--row", "1.blockers.1", "Fix", "it"]
                                   , Record ["pick.loop"]
                                   ]
                            )

                    fixer <- succeeded =<< state world ["brief", "fixer"]
                    workers <-
                        traverse
                            (\(role, step) -> succeeded =<< state world ["brief", role, "--section", step])
                            [ ("researcher", "research")
                            , ("implementer", "implement_slice")
                            , ("refactorer", "refactor")
                            , ("fixer", "fix_slice")
                            ]

                    filter ("## " `Text.isPrefixOf`) fixer `shouldBe` ["## fix_slice"]
                    concat workers
                        `shouldSatisfy` (not . any (\line -> any (`Text.isInfixOf` line) ["state record", "state brief"]))

            it
                "briefs an architect's engineer child to record its Fuel line after its init line"
                $ \world -> do
                    _ <- startedIn world ["--flow", "architect"]

                    engineer <- succeeded =<< state world ["brief", "engineer"]

                    afterInit engineer
                        `shouldBe` ( False
                                   ,
                                       [ "Once init succeeds, record the Fuel line in a new call: state record fuel.set <level>."
                                       ]
                                   )

            it "briefs an architect's 10x child that it runs at Max, after its init line" $ \world -> do
                _ <- startedIn world ["--flow", "architect"]

                tenX <- succeeded =<< state world ["brief", "10x"]

                afterInit tenX
                    `shouldBe` (False, ["Your run starts past fuel, at Max: record no fuel.set."])

            it "gives a review-lead the plan-wrong line, not the stop rule" $ \world -> do
                _ <- drive world []

                planWrong <- succeeded =<< state world ["render", "plan-wrong"]
                stopRule <- succeeded =<< state world ["render", "stop-rule"]
                brief <-
                    succeeded =<< state world ["brief", "review-lead", "--section", "review_code"]

                brief `shouldSatisfy` (planWrong `isSuffixOf`)
                brief `shouldSatisfy` (not . any (`elem` stopRule))

            it "refuses a step runner at no step it runs, with a fix line per step it runs" $ \world -> do
                _ <- drive world []

                refused <- state world ["brief", "review-lead"]

                (refused.code, refused.err)
                    `shouldBe` ( 2
                               ,
                                   [ "state brief: brief review-lead - the run is at no step the role runs: name the step its prompt works"
                                   , "fix: state brief review-lead --section re_review"
                                   , "fix: state brief review-lead --section review_code"
                                   ]
                               )

            it "refuses a section the role does not run, naming its sections" $ \world -> do
                _ <- drive world []

                refused <- state world ["brief", "reviewer", "--section", "implement"]

                (refused.code, refused.err)
                    `shouldBe` ( 2
                               ,
                                   [ "state brief: section implement - the role's sections are review_group"
                                   , "fix: state brief reviewer --section <step>"
                                   ]
                               )

        describe "render" $ do
            it "prints a block of the flow without a run" $ \world -> do
                ran <- state world ["render", "stop-rule"]

                (ran.code, ran.out, ran.err) `shouldBe` (0, Text.lines Render.stopRule, [])

            it "prints each flow's init line, as the hooks name it" $ \world -> do
                ran <-
                    traverse
                        (\flow -> state world ["render", "init", "--flow", flow])
                        ["engineer", "10x"]

                [(r.code, r.out) | r <- ran]
                    `shouldBe` [ (0, ["state init --notes \"/tmp/engineer-<owner>-<repo>-<slug>/\""])
                               , (0, ["state init --notes \"$PWD\" --flow 10x"])
                               ]

            it "refuses a block it does not know, with exit 2" $ \world -> do
                ran <- state world ["render", "nowhere"]

                ran.code `shouldBe` 2
                take 1 ran.err `shouldSatisfy` all ("state render: " `Text.isPrefixOf`)

        describe "reviewers" $ do
            it
                "prints the locked reviewers of a Fuel, tier, facts and groups, without a run"
                $ \world -> do
                    ran <-
                        traverse
                            (state world)
                            [ ["reviewers", "--fuel", "balanced", "--tier", "sensitive", "--changes-model"]
                            , ["reviewers", "--fuel", "balanced", "--tier", "code", "--groups", "1"]
                            , ["reviewers", "--fuel", "low", "--tier", "code", "--trivial"]
                            ]

                    [(r.code, r.out) | r <- ran]
                        `shouldBe` [
                                       ( 0
                                       ,
                                           [ "locked reviewers: house-rules, blockers (deep), regressions, data-model"
                                           ]
                                       )
                                   , (0, ["locked reviewers: house-rules, blockers"])
                                   , (0, ["locked reviewers: house-rules"])
                                   ]

            it
                "refuses a tier it does not know, a sensitive one called trivial, or a sweep hit off docs-only, with exit 2"
                $ \world -> do
                    ran <-
                        traverse
                            (state world)
                            [ ["reviewers", "--fuel", "max", "--tier", "risky"]
                            , ["reviewers", "--fuel", "low", "--tier", "sensitive", "--trivial"]
                            , ["reviewers", "--fuel", "max", "--tier", "code", "--sweep-hit"]
                            ]

                    map (.code) ran `shouldBe` [2, 2, 2]

        describe "usage" $ do
            it "prints help with no command, as help and --help do" $ \world -> do
                ran <- traverse (state world) [[], ["help"], ["--help"]]

                [(r.code, r.out, r.err) | r <- ran]
                    `shouldBe` replicate 3 (0, Text.lines (help table), [])

            it "prints its version with --version, exit 0" $ \world -> do
                ran <- state world ["--version"]

                (ran.code, ran.out, ran.err) `shouldBe` (0, ["0.8.0"], [])

            it "prints a command's help on stdout, exit 0" $ \world -> do
                ran <- state world ["record", "--help"]

                (ran.code, take 1 ran.out, ran.err)
                    `shouldBe` (0, ["Usage: state record EVENT"], [])

            it "refuses a command it does not know, with exit 2" $ \world -> do
                ran <- state world ["nowhere"]

                (ran.code, take 1 ran.err, ran.out)
                    `shouldBe` (2, ["Invalid argument `nowhere'"], [])

            it "is an outage, exit 1, without the step table STATE_STEPS names" $ \world -> do
                modifyIORef' world (\w -> w {env = Map.delete "STATE_STEPS" w.env})

                ran <- state world ["next"]

                (ran.code, ran.err)
                    `shouldBe` ( 1
                               ,
                                   [ "state steps: STATE_STEPS is not set - it names the flows' step table"
                                   , "fix: run the installed state, which sets it"
                                   ]
                               )

{- | A top 10x at its fan-out over a 10x task, that task's 10x child at its
own fan-out, and an engineer grandchild under it, each in its own worktree;
later calls run in the grandchild's. The three runs' ids, top first.
-}
threeLevels :: IORef World -> IO (Text, Text, Text)
threeLevels world = do
    top <- tenXAtFanOutOf world [(plainTask "t1" []) {flow = TenXFlow}]
    atWorktree world midWorktree
    mid <-
        startedIn world ["--notes", Text.pack midNotes, "--parent", top, "--task", "t1"]
    mapM_ (succeeded <=< state world) (breakdownArgs [plainTask "t1" []])
    atWorktree world grandWorktree
    grand <-
        startedIn
            world
            ["--notes", Text.pack grandNotes, "--parent", mid, "--task", "t1"]
    pure (top, mid, grand)

{- | A 10x run at no fan-out, an engineer its direct child, and an engineer
that one's direct child, each in its own worktree; later calls run in the
grandchild's. Their ids, top first.
-}
directLevels :: IORef World -> IO (Text, Text, Text)
directLevels world = do
    top <- startedIn world ["--flow", "10x"]
    atWorktree world midWorktree
    mid <- startedIn world ["--notes", Text.pack midNotes, "--parent", top]
    atWorktree world grandWorktree
    grand <- startedIn world ["--notes", Text.pack grandNotes, "--parent", mid]
    pure (top, mid, grand)

-- | The notes and worktree of the i-th direct child.
directNotes, directWorktree :: Int -> FilePath
directNotes i = "/direct-" <> show i
directWorktree i = "/direct-work-" <> show i

{- | The grandchild asks a Design question, the middle run forwards it, and
the top forwards it to the user; later calls run in the top's worktree.
Its qid.
-}
climbed :: IORef World -> IO Text
climbed world = do
    qid <- askedQId world ["--kind", "Design", "which", "store?"]
    atWorktree world midWorktree
    _ <- succeeded =<< state world ["forward", qid]
    atWorktree world "/work"
    _ <- succeeded =<< state world ["forward", qid]
    pure qid

{- | Each question of the run's own the log asks: its qid, and the id of the
line asking it.
-}
ownAsked :: [Envelope] -> [(Text, Text)]
ownAsked envelopes =
    [ (Ask.qidText qid, numberedText envelope.run envelope.seq)
    | envelope <- envelopes
    , Asked asking _ <- [envelope.event]
    , let qid@(Ask.QId asker _) = asking.question.qid
    , asker == envelope.run
    ]

-- | A write of the run's, as an agent makes it: one that asks a question, or one between.
data Write = Note | OwnAsk | AskFrom | Stuck | Spawn | Next
    deriving stock (Bounded, Enum, Show)

-- | How many answers each run's log holds, top first.
answersIn :: IORef World -> IO [Int]
answersIn world =
    traverse
        (fmap (length . filter (== "answered")) . loggedEventsIn world)
        [notes, midNotes, grandNotes]

midNotes, grandNotes, midWorktree, grandWorktree :: FilePath
midNotes = "/mid"
grandNotes = "/grand"
midWorktree = "/mid-work"
grandWorktree = "/grand-work"

balancedTranscript :: [Text]
balancedTranscript =
    [ "fuel.set -> gather"
    , "gather.research -> gather/research"
    , "gather/research.spawned -> gather"
    , "gather/research.handed_back -> gather"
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
               , Record ["ready.done", prUrl]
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

-- | What next says a Low run's agent may skip, at the refine passes and refactor.
lowSkips :: [Text]
lowSkips =
    [ "  Low: skip it when the task is trivial: state record skip_refine.skip"
    , "  Low: skip it when the task is trivial: state record skip_refactor.skip"
    ]

-- | Whether a brief line before its init line names fuel.set, and the lines after the init line.
afterInit :: [Text] -> (Bool, [Text])
afterInit brief = (any ("fuel.set" `Text.isInfixOf`) heading, drop 1 rest)
  where
    (heading, rest) = break ("state init" `Text.isPrefixOf`) brief

-- | 'toImplement' with the proposal's run recorded by the agent, as at Low, where the kernel leaves it the skip.
ranProposal :: [Act]
ranProposal = planned <> [Record ["skip_refine.run"]] <> proposed
  where
    (planned, proposed) = splitAt 8 toImplement

{- | The child review run's round: it keeps one finding, its row
('childFindings'), and the lead's pick, typing none, takes its judgement:
a loop on the row, drawn as fix slice f1.
-}
childRound :: [Act]
childRound =
    [ Commit
    , ChildReview [] 1 []
    , fixSlice "f1" ["--row", "1.blockers.1"]
    , Record ["pick.loop"]
    ]

-- | A re-review back with its rows, and the lead's pick: a loop on this row, drawn as the fix slice of this id.
reviewRound :: Text -> Text -> [Act]
reviewRound slice label =
    [ Commit
    , Handback "review-lead" reviewed
    , fixSlice slice ["--row", label]
    , Record ["pick.loop", "--row", label]
    ]

-- | @state next@'s refusal with no run in the worktree, and its fix.
noRunWith :: Text -> [Text]
noRunWith fix =
    ["state next: no run in this worktree - no state init ran here", "fix: " <> fix]
