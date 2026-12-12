{- | A refusal's fix runs as written: the run reaches the refusal, the test
takes its @fix:@ line, fills the agent's own slots and runs it in the same
world, each command in turn, a @cd@ moving the later ones: each exits 0.

The refusals run here are the risky ones: a fix of several commands or in
another worktree, a fix carrying a value the run checks (a question's id, a
seq, a run's id, a gap's), and each refusal whose fix is to go on with the
run that a call reaches; the rest of those are named, with why, as never
reached. Every other fix is parse-checked over a sample per code (CodeSpec).
-}
module State.Cli.Shell.FixSpec (spec) where

import Control.Monad (replicateM_, void, (<=<))
import Data.Aeson (Value (..), decodeStrictText)
import Data.Aeson.KeyMap qualified as KeyMap
import Data.ByteString (ByteString)
import Data.Foldable (for_)
import Data.IORef (IORef, modifyIORef')
import Data.List (nub, sort)
import Data.Text (Text)
import Data.Text qualified as Text
import Data.Text.Encoding (encodeUtf8)
import State.Cli.CodeSpec (continues)
import State.Cli.Route (Segment (..), segments)
import State.Cli.Shell.World
import State.Protocol.Record (Slot (..))
import State.Protocol.SlotFill (filler)
import State.Run.RunGen (plainTask, taskAddArgs)
import Test.Hspec (
    Spec,
    before,
    describe,
    expectationFailure,
    it,
    shouldBe,
    shouldReturn,
    shouldSatisfy,
 )

spec :: Spec
spec = describe "a refusal's fix line, run as written" $ before newWorld $ do
    describe "of several commands, or in another worktree" $ do
        it "no_task_added: a task added, then the breakdown done" $ \world -> do
            _ <- startedIn world ["--flow", "10x"]
            _ <-
                succeeded
                    =<< state world ["override", "breakdown", "the", "plan", "is", "agreed"]
            fixedAfter world "no_task_added" ["record", "breakdown.done"]

        it "task_needed: the task built on it moved off, then it dropped" $ \world -> do
            _ <- tenXAtFanOut world
            fixedAfter world "task_needed" ["task", "drop", "t1"]

        it "slice_needed: the slice waiting on it moved off, then it dropped" $ \world -> do
            _ <-
                driveOut
                    world
                    ( Record ["fuel.set", "balanced"]
                        : toSliceStep
                            <> [ Slicing ["add", "s1", "one"]
                               , Slicing ["add", "s2", "--after", "s1", "two"]
                               ]
                    )
            fixedAfter world "slice_needed" ["slice", "drop", "s1"]

        it "unstopped: the slice's implementer stopped, then it dropped" $ \world -> do
            _ <- driveOut world (Record ["fuel.set", "balanced"] : atImplement)
            fixedAfter world "unstopped" ["slice", "drop", "s1"]

        it "void_breaks: the later line that needs it voided, then it" $ \world -> do
            _ <-
                tenXAtFanOutOf
                    world
                    [plainTask "t0" [], plainTask "t1" [], plainTask "t2" ["t1"]]
            -- Seq 5 adds t1, seq 6 t2 after it: the fix names 6 itself.
            fixedAfter world "void_breaks" ["void", "5", "a", "wrong", "task"]

        it
            "outside the run's worktree: the call run in the worktree of the session's run"
            $ \world -> do
                _ <- boundRun world
                addWorktree world "/elsewhere"
                cdInto world "/elsewhere"
                fixes <- fixesOf world ["record", "fuel.set", "max"]
                fixes `shouldBe` ["cd /work && state record fuel.set max"]
                for_ fixes (ranAsWritten world)

        it "a chained init: the init alone, after its cd" $ \world -> do
            addWorktree world "/elsewhere"
            said <-
                hook
                    world
                    "route"
                    ( stateCall
                        ( "cd /elsewhere && state init --notes "
                            <> Text.pack notes
                            <> " && state next"
                        )
                    )
            let fixes = fixLines (maybe [] Text.lines (denialOf said))
            fixes
                `shouldBe` [ "cd /elsewhere && state init --notes /notes  # run state init alone: it binds you only when its call succeeds; then follow the lines it prints"
                           ]
            for_ fixes (ranAsWritten world)

    describe "the requirement groups no partition: regrouped at review_plan" $ do
        let judged = ["record", "triage.done", "--verdict", "R1=met", "--verdict", "R2=met"]
        it "requirement_ungrouped: a requirement added after the groups" $ \world -> do
            judging world
            _ <-
                succeeded =<< state world ["requirement", "add", "--source", "plan", "Three"]
            fixedAfter world "requirement_ungrouped" (judged <> ["--verdict", "R3=met"])

        it "grouped_not_live: a grouped requirement dropped" $ \world -> do
            judging world
            _ <- succeeded =<< state world ["requirement", "drop", "R2"]
            fixedAfter
                world
                "grouped_not_live"
                ["record", "triage.done", "--verdict", "R1=met"]

        {- Past review_plan, the groups are the planted reviewers': a regroup
        drops each old one (Reviewer.hs), so no two overlap. Only
        review_plan.done itself overlaps them, at review_plan, where the fix
        needs no override. -}
        it "groups_overlap: at review_plan, one requirement in two groups" $ \world -> do
            groupedIn world ["R1,R2"]
            _ <- succeeded =<< state world ["override", "review_plan", "regroup"]
            fixedAfter
                world
                "groups_overlap"
                ["record", "review_plan.done", "code", "R1,R2", "R2"]

        it "too_many_groups: the Fuel lowered under the groups' count, then regrouped" $ \world -> do
            groupedIn world twoGroups
            -- Fuel is set only at its step: the run moved there and back.
            for_
                [ ["override", "fuel", "less", "time"]
                , ["record", "fuel.set", "low"]
                , ["override", "review_plan", "regroup"]
                ]
                (succeeded <=< state world)
            fixedAfter
                world
                "too_many_groups"
                (["record", "review_plan.done", "code"] <> twoGroups)

        it
            "takes triage.done on groups planned before the Fuel was lowered: only a plan is capped"
            $ \world -> do
                judgingIn world twoGroups
                for_
                    [ ["override", "fuel", "less", "time"]
                    , ["record", "fuel.set", "low"]
                    , ["override", "triage", "the", "reviews", "are", "in"]
                    ]
                    (succeeded <=< state world)
                triaged <-
                    state
                        world
                        ( ["record", "triage.done"]
                            <> concat
                                [["--verdict", "R" <> Text.pack (show i) <> "=met"] | i <- [1 .. 6 :: Int]]
                        )

                (triaged.code, triaged.err) `shouldBe` (0, [])

    describe "carrying a value the run checks" $ do
        it "already_forwarded: the forwarded question answered" $ \world -> do
            _ <- startedRun world
            qid <- askedQId world ["--kind", "Design", "which?"]
            fixedAfter world "already_forwarded" (ruling qid)

        it "is_parked: the parked question answered" $ \world -> do
            _ <- startedRun world
            qid <- askedQId world ["--kind", "Design", "which?"]
            _ <- succeeded =<< state world ["answer", qid, "--park", "later"]
            fixedAfter world "is_parked" (ruling qid)

        it "must_answer: a Fact ruled on here" $ \world -> do
            _ <- startedRun world
            qid <- askedQId world ["--kind", "Fact", "what?"]
            fixedAfter world "must_answer" ["forward", qid]

        it "may_not_rule: a Security question sent up" $ \world -> do
            _ <- startedRun world
            qid <- askedQId world ["--kind", "Pick", "which?"]
            fixedAfter world "may_not_rule" (ruling qid <> ["--raise", "security"])

        it "no_basis: the Security ruling given its basis" $ \world -> do
            _ <- tenXAtFanOut world
            qid <- askedQId world ["--kind", "Pick", "which?"]
            fixedAfter world "no_basis" (ruling qid <> ["--raise", "security"])

        it "unknown_basis: the ruling given a basis that holds" $ \world -> do
            _ <- tenXAtFanOut world
            qid <- askedQId world ["--kind", "Pick", "which?"]
            run <- runOf world
            fixedAfter
                world
                "unknown_basis"
                (ruling qid <> ["--raise", "security", "--basis", run <> ":99"])

        it "confirmed_rules: past the plan's confirm, the question ruled on here" $ \world -> do
            _ <- driveOut world (Record ["fuel.set", "balanced"] : toSliceStep)
            qid <- askedQId world ["--kind", "Pick", "which?"]
            fixedAfter world "confirmed_rules" ["forward", qid]

        it "not_above: the answer by whoever started the run" $ \world -> do
            _ <- startedRun world
            qid <- askedQId world ["--kind", "Design", "which?"]
            fixedAfter world "not_above" ["answer", qid, "yes", "--by", "abcdef01"]

        it "not_voidable: a line the run replays voided" $ \world -> do
            _ <- tenXAtFanOutOf world [plainTask "t1" [], plainTask "t2" []]
            -- Seq 5 adds t2, which no line needs: the agent reads it off state dump.
            fixes <- refusedWith world "not_voidable" ["void", "99", "a", "wrong", "line"]
            for_ (take 1 fixes) $
                ranFilled world (\case SeqSlot -> "5"; other -> filler other)

        it "not_stopped: the live run taken over as it is" $ \world -> do
            run <- startedRun world
            fixedAfter
                world
                "not_stopped"
                ["init", "--resume", run, "--reopen", "it stopped"]

        it "after_stop: the stopped run reopened" $ \world -> do
            _ <- tenXAtFanOut world
            _ <- succeeded =<< state world ["stop", "failed", "the", "plan", "broke"]
            fixedAfter world "after_stop" ["record", "task", "t1", "parked", "later"]

        it "unknown_gap: the run's open gap moved on" $ \world -> do
            _ <- tenXAtFanOut world
            run <- runOf world
            _ <-
                succeeded =<< state world ["record", "gap", "--source", "harness", "a", "gap"]
            fixedAfter world "unknown_gap" ["gap", "wontfix", run <> ":2", "out of scope"]

        it "unknown_gap: a PR URL holding ; and & still moves the gap as one command" $ \world -> do
            _ <- tenXAtFanOut world
            run <- runOf world
            _ <-
                succeeded =<< state world ["record", "gap", "--source", "harness", "a", "gap"]
            fixes <-
                refusedWith
                    world
                    "unknown_gap"
                    ["gap", "proposed", run <> ":9", "--pr", "https://github.com/o/r/pull/1;x&y"]
            map (fmap length . segments) fixes `shouldBe` [Just 1]
            for_ fixes (ranAsWritten world)

    describe "at a 10x's fan-out, the 10x's own refusals" $ do
        it
            "at_work: its child running, the run goes on; its agent gone, released; its child stopped, its task retried"
            $ \world -> do
                parent <- tenXAtFanOut world
                _ <- succeeded =<< state world ["record", "spawning", "t1"]
                child <- childRun world parent "/child" "t1"
                atWorktree world "/work"
                fixes <- refusedWith world "at_work" ["record", "spawning", "t1"]
                length fixes `shouldBe` 3
                fixes `shouldSatisfy` any (Text.isPrefixOf ("state record gone " <> child))
                for_ (take 2 fixes) (ranAsWritten world)
                -- Its condition: the child's stop, recorded in the child's worktree.
                atWorktree world childWorktree
                _ <- succeeded =<< state world ["stop", "failed", "the", "agent", "died"]
                atWorktree world "/work"
                for_ (drop 2 fixes) (ranAsWritten world)

        it "busy: back to engineers, then the breakdown edited in place" $ \world -> do
            _ <- tenXAtFanOut world
            for_
                [["record", "spawning", "t1"], ["override", "breakdown", "re-plan"]]
                (succeeded <=< state world)
            fixedAfter world "busy" (taskAddArgs (plainTask "t3" []))
            -- The edits its comment names.
            for_
                [ taskAddArgs (plainTask "t3" [])
                , ["task", "change", "t3", "--base", "on_task:t1", "--after", "t1"]
                , ["task", "drop", "t3"]
                , ["record", "task", "t2", "parked", "dropped"]
                ]
                (succeeded <=< state world)

        it "stop_untriaged: a question from the stopped child" $ \world -> do
            parent <- tenXAtFanOut world
            _ <- succeeded =<< state world ["record", "spawning", "t1"]
            _ <- childRun world parent "/child" "t1"
            _ <- succeeded =<< state world ["stop", "failed", "one"]
            atWorktree world "/work"
            fixedAfter world "stop_untriaged" ["record", "spawning", "t1"]

        it "awaits_user: the retry waits for the answer to its child's question" $ \world -> do
            parent <- tenXAtFanOut world
            _ <- succeeded =<< state world ["record", "spawning", "t1"]
            child <- childRun world parent "/child" "t1"
            _ <- succeeded =<< state world ["stop", "failed", "one"]
            atWorktree world "/work"
            qid <- askedQId world ["--kind", "Stuck", "--from", child, "retry?"]
            _ <- succeeded =<< state world ["forward", qid]
            fixedAfter world "awaits_user" ["record", "spawning", "t1"]

        it
            "task_merged: the same merge again writes nothing; another move goes on with the run"
            $ \world -> do
                _ <- tenXAtFanOut world
                let merge = ["record", "task", "t1", "merged", prUrl]
                _ <- succeeded =<< state world merge
                merged <- loggedEvents world
                again <- succeeded =<< state world merge
                again
                    `shouldBe` ["task t1 merged " <> prUrl <> " already: nothing written", "next: state next"]
                loggedEvents world `shouldReturn` merged
                fixedAfter world "task_merged" ["record", "task", "t1", "review", prUrl]

        it
            "no_edge at engineers: no await's done; an unknown event's hand-back piped in"
            $ \world -> do
                parent <- tenXAtFanOut world
                _ <- succeeded =<< state world ["record", "spawning", "t1"]
                child <- childRun world parent "/child" "t1"
                atWorktree world "/work"
                fixedAfter world "no_edge" ["record", "breakdown.done"]
                -- Uncoded, its fix names a role: the 10x pipes the child's hand-back in.
                unknown <- fixesOf world ["record", "engineers.done"]
                unknown `shouldBe` ["state handback <role>"]
                _ <-
                    succeeded
                        =<< stateIn
                            world
                            (readyFrom child)
                            ["handback", "engineer"]
                pure ()

        it "the epic's refusals: each fixed by the move its stage takes" $ \world -> do
            _ <- tenXAtFanOut world
            fixedAfter world "unknown_epic" ["epic", "merged", "auth"]
            fixedAfter
                world
                "epic_exists"
                ["epic", "open", "auth", "--repo", "o/r", "--branch", "epic/auth"]
            fixedAfter world "epic_not_ready" ["epic", "merged", "auth"]
            _ <- succeeded =<< state world ["epic", "merged", "auth"]
            fixedAfter world "epic_not_open" ["epic", "ready", "auth", "--pr", prUrl]

        it "epic_unmerged: the run ends once its epic merged" $ \world -> do
            parent <- tenXAtFanOutOf world [plainTask "t1" []]
            _ <- succeeded =<< state world ["record", "spawning", "t1"]
            child <- childRun world parent "/child" "t1"
            atWorktree world "/work"
            _ <- succeeded =<< stateIn world (readyFrom child) ["handback", "engineer"]
            _ <- succeeded =<< state world ["record", "task", "t1", "merged", prUrl]
            _ <-
                succeeded
                    =<< state world ["epic", "open", "auth", "--repo", "o/r", "--branch", "epic/auth"]
            _ <- succeeded =<< state world ["epic", "ready", "auth", "--pr", prUrl]
            fixedAfter world "epic_unmerged" ["record", "merge.done", prUrl]
            _ <- succeeded =<< state world ["record", "merge.done", prUrl]
            pure ()

        it "task_cycle: a base change on none of the cycle" $ \world -> do
            _ <- tenXAtFanOut world
            fixedAfter world "task_cycle" ["task", "change", "t1", "--base", "on_task:t2"]

        it "unknown_task: the task the breakdown lacks added" $ \world -> do
            _ <- tenXAtFanOut world
            fixedAfter world "unknown_task" ["task", "change", "t9", "--base", "on_default"]

        it
            "task_id_taken: a task added under a dropped task's id, then under a fresh one"
            $ \world -> do
                _ <- tenXAtFanOut world
                _ <- succeeded =<< state world ["task", "drop", "t2"]
                fixedAfter world "task_id_taken" (taskAddArgs (plainTask "t2" []))

    describe "an uncoded refusal: each command its fix names runs" $ do
        it
            "an unreviewed context handover: its own command with --reviewed, a two-line summary kept one line"
            $ \world -> do
                _ <- startedIn world ["--goal", "ship the fix"]
                fixes <-
                    fixesOf
                        world
                        [ "handover"
                        , "--reason"
                        , "context"
                        , "--summary"
                        , "it's half\ndone"
                        , "--next"
                        , "finish"
                        ]
                for_ fixes (ranAsWritten world)

        it
            "a context handover before the warn limit, an agent at work: state next, naming the agent, keeps leading"
            $ \world -> do
                _ <- drive world atResearch
                _ <- succeeded =<< hook world "spawn" (spawned "researcher")
                _ <- hook world "bind" (spawnResult "researcher")
                _ <- succeeded =<< state world ["record", "instructed", "goal", "build it"]
                fixes <-
                    fixesOf
                        world
                        ["handover", "--reason", "context", "--summary", "s", "--next", "go on"]
                fixes
                    `shouldSatisfy` any (\fix -> all (`Text.isInfixOf` fix) ["keep leading", "researcher"])
                for_ fixes (ranAsWritten world)

        it
            "a context handover while the run drains, an agent at work: state next naming handover mode and the agent, then its FAILED hand-back"
            $ \world -> do
                _ <- drive world atResearch
                _ <- succeeded =<< hook world "spawn" (spawned "researcher")
                _ <- hook world "bind" (spawnResult "researcher")
                drained world
                _ <- succeeded =<< state world ["record", "instructed", "goal", "build it"]
                let handover = reviewedHandover "s"
                fixes <- fixesOf world handover
                fixes
                    `shouldSatisfy` any (\fix -> all (`Text.isInfixOf` fix) ["handover mode", "researcher"])
                [ take 3 segment.tokens
                  | Just found <- map segments fixes
                  , segment <- found
                  , take 1 segment.tokens == ["state"]
                  ]
                    `shouldBe` [["state", "next"], ["state", "handback", "researcher"]]
                for_ fixes (ranAsWritten world)
                -- Its worker's hand-back piped in, the handover drains past it.
                void (succeeded =<< state world handover)

        it
            "a context handover while the run drains, a child lead at work: naming handover mode and its task"
            $ \world -> do
                parent <- tenXAtFanOut world
                _ <- succeeded =<< state world ["record", "spawning", "t1"]
                child <- childRun world parent "/child" "t1"
                atWorktree world "/work"
                drained world
                _ <- succeeded =<< state world ["record", "instructed", "goal", "build it"]
                fixes <- fixesOf world (reviewedHandover "s")
                fixes
                    `shouldSatisfy` any (\fix -> all (`Text.isInfixOf` fix) ["handover mode", "task t1"])
                fixes `shouldSatisfy` any (Text.isPrefixOf ("state record gone " <> child))
                for_ fixes (ranAsWritten world)
                -- Its child released, the handover drains past it.
                void (succeeded =<< state world (reviewedHandover "s"))

        it
            "an AWAIT of what no parent waits on, from a tasked child: its agent released"
            $ \world -> do
                parent <- tenXAtFanOut world
                _ <- succeeded =<< state world ["record", "spawning", "t1"]
                child <- childRun world parent "/child" "t1"
                atWorktree world "/work"
                -- Its own handover, not yet heard here, and an AWAIT of nothing known.
                refused <-
                    traverse
                        ( \line1 ->
                            refusal
                                world
                                (encodeUtf8 (Text.unlines [line1, "Run: " <> child]))
                                ["handback", "engineer"]
                        )
                        ["AWAIT handover context", "AWAIT handover context full"]
                for_ refused $ \(said, fixes) -> do
                    said `shouldSatisfy` Text.isInfixOf "only ci or merge is awaited"
                    fixes `shouldSatisfy` any (Text.isPrefixOf ("state record gone " <> child))
                for_ (take 1 refused) $ \(_, fixes) -> for_ fixes (ranAsWritten world)

        it
            "a spent retry: the stopped child's Stuck question, forwarded to the user, then a new spawn"
            $ \world -> do
                parent <- tenXAtFanOut world
                _ <- succeeded =<< state world ["record", "spawning", "t1"]
                _ <- childRun world parent "/child" "t1"
                _ <- succeeded =<< state world ["stop", "failed", "one"]
                atWorktree world "/work"
                _ <- succeeded =<< state world ["retry", "t1", "--why", "again"]
                atWorktree world "/child-two"
                second <-
                    startedIn
                        world
                        ["--notes", "/child-two-notes", "--parent", parent, "--task", "t1"]
                _ <- succeeded =<< state world ["stop", "failed", "two"]
                atWorktree world "/work"
                fixes <- fixesOf world ["retry", "t1", "--why", "a third"]
                fixes
                    `shouldSatisfy` any (Text.isInfixOf ("state ask --kind Stuck --from " <> second))
                (qid, advice) <-
                    askedWithAdvice world ["--kind", "Stuck", "--from", second, "once", "more?"]
                -- The Stuck row answers only while no retry was spent: forward alone is offered.
                ( any (Text.isInfixOf "state forward ") advice
                    , any (Text.isInfixOf "state rule") advice
                    )
                    `shouldBe` (True, False)
                -- The Stuck question with its retry spent is the user's: its ruling's fix forwards it.
                fixes `shouldSatisfy` any (Text.isInfixOf "state forward ")
                fixedAfter world "may_not_rule" (ruling qid)
                early <- state world ["record", "spawning", "t1"]
                early.code `shouldBe` 2
                _ <- succeeded =<< state world ["answer", qid, "retry", "with", "a", "hint"]
                named world fixes ["record", "spawning", "t1"]

        it "a stopped child recorded resumed: its reopen" $ \world -> do
            parent <- tenXAtFanOut world
            _ <- succeeded =<< state world ["record", "spawning", "t1"]
            child <- childRun world parent "/child" "t1"
            _ <- succeeded =<< state world ["stop", "failed", "one"]
            atWorktree world "/work"
            fixes <- fixesOf world ["record", "resumed", child]
            fixes `shouldBe` ["state retry t1 --reopen --why <why>"]
            named world fixes ["retry", "t1", "--reopen", "--why", "the plan holds"]

    describe "going on with the run: state next" $ do
        for_ goingOn $ \(code, refusedThenFixed) ->
            it (Text.unpack code) (refusedThenFixed code)

        it "every code whose fix may be state next: run here, or named as never reached" $ \_ ->
            sort (map fst goingOn <> ranAbove <> map fst neverReached)
                `shouldBe` sort continues

{- | Each code of 'continues' a call reaches that no section above runs: the
call refused with it, then its first fix line run as written.
-}
goingOn :: [(Text, Text -> IORef World -> IO ())]
goingOn =
    [
        ( "answered_otherwise"
        , \code world -> do
            _ <- startedRun world
            qid <- askedQId world ["--kind", "Design", "which?"]
            _ <- succeeded =<< state world ["answer", qid, "yes"]
            fixedAfter world code ["answer", qid, "no"]
        )
    ,
        ( "shard_outside_plan"
        , \code world -> do
            _ <- startedRun world
            fixedAfter
                world
                code
                [ "shard"
                , "add"
                , "api"
                , "--title"
                , "the API"
                , "--why"
                , "it changes"
                , "--assign"
                , "src/Api.hs"
                ]
        )
    ,
        ( "owner_outside_plan"
        , \code world -> do
            _ <- startedRun world
            fixedAfter world code ["cause", "C1", "--owner", "blockers"]
        )
    ,
        ( "strict_hatch"
        , \code world -> do
            _ <- startedIn world ["--flow", "review", "--pr", prUrl]
            fixedAfter world code ["override", "review_plan", "the sources are gathered"]
        )
    ,
        ( "unready_research"
        , \code world -> do
            modifyIORef' world onGitHub
            _ <- startedIn world ["--flow", "review", "--pr", prUrl]
            for_
                [["record", "fuel.set", "balanced"], ["next"], ["record", "risk.research"]]
                (succeeded <=< state world)
            fixedAfter world code ["record", "risk.enough"]
        )
    ,
        ( "shard_reviewed"
        , \code world -> do
            _ <- startedIn world lenientReview
            _ <-
                succeeded
                    =<< state world ["override", "review_plan", "the sources are gathered"]
            addRequirements world
            for_
                [
                    [ "shard"
                    , "add"
                    , "api"
                    , "--title"
                    , "the API"
                    , "--why"
                    , "it changes"
                    , "--assign"
                    , "src/Api.hs"
                    ]
                , ["record", "review_plan.done", "code", "R1,R2"]
                , ["override", "review_plan", "regroup the requirements"]
                ]
                (succeeded <=< state world)
            fixedAfter world code ["shard", "drop", "api"]
        )
    ,
        ( "nothing_to_defer"
        , \code world -> do
            atPlanWithDiff "balanced" world []
            fixedAfter world code ["shard", "defer", "docs", "--why", "no such files"]
        )
    ,
        ( "deferred_twice"
        , \code world -> do
            atPlanWithDiff "balanced" world ["src/Api.hs"]
            _ <- succeeded =<< state world ["shard", "defer", "src", "--why", "a fixture"]
            fixedAfter world code ["shard", "defer", "src", "--why", "another reason"]
        )
    ,
        ( "unknown_finding"
        , \code world -> do
            judging world
            fixedAfter
                world
                code
                [ "record"
                , "triage.done"
                , "--decide"
                , "1.blockers.1=kept:minor:other"
                , "--verdict"
                , "R1=met"
                , "--verdict"
                , "R2=met"
                ]
        )
    ,
        ( "unknown_concern"
        , \code world -> do
            judging world
            fixedAfterIn world code raisedBlock ["concern", "raise", "1.blockers.c1"]
        )
    ,
        ( "concern_settled"
        , \code world -> do
            concerning world
            _ <-
                succeeded =<< stateIn world raisedBlock ["concern", "raise", "1.blockers.c1"]
            fixedAfterIn world code raisedBlock ["concern", "raise", "1.blockers.c1"]
        )
    ,
        ( "unknown_cause"
        , \code world -> do
            -- A review whose skeptics never handed back lists no cause.
            atPlanWithDiff "balanced" world []
            fixedAfter world code ["cause", "C1", "--owner", "blockers"]
        )
    ,
        ( "not_at_fan"
        , \code world -> do
            _ <- startedRun world
            fixedAfter world code (taskAddArgs (plainTask "t1" []))
        )
    ,
        ( "void_breaks"
        , \code world -> do
            _ <- startedRun world
            -- Seq 1 is the run's started line.
            fixedAfter world code ["void", "1", "the", "wrong", "run"]
        )
    ,
        ( "nothing_to_extend"
        , \code world -> do
            _ <- driveOut world (Record ["fuel.set", "balanced"] : toSliceStep)
            fixedAfter world code ["record", "extend", "more", "time"]
        )
    ,
        ( "no_open_need"
        , \code world -> do
            run <- startedRun world
            fixedAfter world code ["record", "user_needed", run <> ":9", "--done"]
        )
    ,
        ( "outside_run_tree"
        , \code world -> do
            _ <- startedRun world
            fixedAfter world code ["record", "user_needed", "abcdef01:3", "--done"]
        )
    ,
        ( "not_skippable"
        , \code world -> do
            _ <-
                driveOut
                    world
                    (toSimplifyPr <> [Handback "pr-simplifier" simplified, Record ["await_ci.green"]])
            -- A run on its own PR never skips ready: only a round on an existing PR does.
            fixedAfter world code ["record", "ready.skipped", prUrl]
        )
    ,
        ( "out_of_budget"
        , \code world -> do
            _ <-
                driveOut
                    world
                    ( Record ["fuel.set", "low"]
                        : throughDerisk
                            <> [Planned, Record ["skip_refine.skip"], Record ["present.done"]]
                            <> concat (replicate 10 [Record ["confirm.questions"], Record ["present.done"]])
                    )
            fixedAfter world code ["record", "confirm.questions"]
        )
    ,
        ( "asked_twice"
        , \code world -> do
            parent <- tenXAtFanOut world
            _ <- succeeded =<< state world ["record", "spawning", "t1"]
            child <- childRun world parent "/child" "t1"
            qid <- askedQId world ["--kind", "Design", "--to", "user", "which?"]
            atWorktree world "/work"
            -- The child's question reached the parent as it was asked: its hand-back asks it again.
            fixedAfterIn
                world
                code
                ( encodeUtf8
                    (Text.unlines ["NEEDS_DECISION Design " <> qid <> ": which?", "Run: " <> child])
                )
                ["handback", "engineer"]
        )
    ,
        ( "still_running"
        , \code world -> do
            parent <- tenXAtFanOutOf world [plainTask "t1" []]
            _ <- succeeded =<< state world ["record", "spawning", "t1"]
            _ <- childRun world parent "/child" "t1"
            atWorktree world "/work"
            fixedAfter world code ["task", "drop", "t1"]
        )
    ,
        ( "unknown_child"
        , \code world -> do
            _ <- tenXAtFanOut world
            fixedAfter world code ["record", "resumed", "deadbeef"]
        )
    ,
        ( "untasked_child"
        , \code world -> do
            parent <- delegating world
            child <- untaskedChild world parent
            atWorktree world "/work"
            fixedAfter world code ["record", "gone", child, "it", "ended"]
        )
    ,
        ( "child_over"
        , \code world -> do
            parent <- tenXAtFanOut world
            _ <- succeeded =<< state world ["record", "spawning", "t1"]
            child <- childRun world parent "/child" "t1"
            atWorktree world "/work"
            _ <- succeeded =<< stateIn world (readyFrom child) ["handback", "engineer"]
            fixedAfter world code ["record", "resumed", child]
        )
    ,
        ( "unmerged"
        , \code world -> do
            parent <- tenXAtFanOutOf world [plainTask "t1" []]
            _ <- succeeded =<< state world ["record", "spawning", "t1"]
            child <- childRun world parent "/child" "t1"
            atWorktree world "/work"
            _ <- succeeded =<< stateIn world (readyFrom child) ["handback", "engineer"]
            fixedAfter world code ["record", "merge.done", prUrl]
        )
    ,
        ( "not_live"
        , \code world -> do
            _ <- driveOut world (Record ["fuel.set", "balanced"] : atImplement)
            fixedAfterIn
                world
                code
                "READY\nDone.\nBrief: v9\n"
                ["handback", "implementer", "--slice", "s1"]
        )
    ,
        ( "reviewer_locked"
        , \code world -> do
            grouped world
            fixedAfter world code ["reviewer", "drop", "blockers"]
        )
    ,
        ( "unknown_reviewer"
        , \code world -> do
            grouped world
            fixedAfter world code ["reviewer", "drop", "G9"]
        )
    ,
        ( "unstopped"
        , \code world -> do
            grouped world
            _ <- succeeded =<< state world ["reviewer", "spawned", "G1"]
            fixedAfter world code ["reviewer", "drop", "G1"]
        )
    ,
        ( "reviewer_dropped"
        , \code world -> do
            grouped world
            _ <- succeeded =<< state world ["reviewer", "drop", "G1"]
            fixedAfter world code ["reviewer", "spawned", "G1"]
        )
    ,
        ( "version_done"
        , \code world -> do
            grouped world
            tasks <- succeeded =<< state world ["tasks"]
            reviewerEnded world 1 (encodeUtf8 (cleanHandback tasks "G1"))
            fixedAfter world code ["reviewer", "spawned", "G1"]
        )
    ,
        ( "out_of_attempts"
        , \code world -> do
            -- A reviewer takes 4 workers in all, however each ended.
            grouped world
            reviewerEnded world 2 "FAILED\nIt broke.\n"
            reviewerEnded world 2 "AWAIT ci\nWaiting.\n"
            fixedAfter world code ["reviewer", "spawned", "G1"]
        )
    ,
        ( "ended_already"
        , \code world -> do
            grouped world
            reviewerEnded world 1 "FAILED\nIt broke.\n"
            fixedAfterIn
                world
                code
                "AWAIT ci\nWaiting.\n"
                ["handback", "requirement-reviewer", "--reviewer", "G1"]
        )
    ]

-- | The codes of 'continues' a section above runs, each with the value or worktree its fix needs.
ranAbove :: [Text]
ranAbove =
    [ "epic_exists"
    , "unknown_gap"
    , "at_work"
    , "awaits_user"
    , "busy"
    , "task_merged"
    , "no_edge"
    ]

{- | The codes of 'continues' no call reaches, each with why: the fold's
refusal guards a log the shell never writes so.
-}
neverReached :: [(Text, Text)]
neverReached =
    [
        ( "started_twice"
        , "init on a notes dir that holds a run resumes it: a log gets one started line"
        )
    ,
        ( "still_open"
        , "an await's done is the run's own move: the shell refuses <await>.done, uncoded, before the fold"
        )
    ,
        ( "not_pending"
        , "the shell refuses a question not open first (openQid), uncoded, before the fold"
        )
    ,
        ( "never_asked_of"
        , "only the User rung is never asked a kind, Fact, and no flow's role is on that rung"
        )
    ,
        ( "spawned_twice"
        , "only a child's own init logs its spawn, under the fresh id it just made"
        )
    , ("unsettled", "nothing builds it: Work.leave, its only maker, no step calls")
    ,
        ( "out_of_retries"
        , "a reviewer's workers are capped in all (out_of_attempts), and a slice's fix re-plans it"
        )
    ,
        ( "out_of_successors"
        , "a reviewer's workers are capped in all (out_of_attempts), and a slice's fix re-plans it"
        )
    ,
        ( "reviewer_exists"
        , "the kernel plants reviewers: a lane's is kept, a group's numbered past every group the plan had"
        )
    ,
        ( "span_not_open"
        , "every writer of a span's end asks endSpan first, which ends only an open span"
        )
    ,
        ( "finding_id_taken"
        , "no command writes a review event yet"
        )
    ,
        ( "shard_id_taken"
        , "no command writes a review event yet"
        )
    ,
        ( "unknown_shard"
        , "no command writes a review event yet"
        )
    ,
        ( "mixed_shards"
        , "no command writes a review event yet"
        )
    ,
        ( "gathered_twice"
        , "no command writes a review event yet"
        )
    ,
        ( "gather_incomplete"
        , "no step checks a gather is complete yet"
        )
    ,
        ( "not_this_round"
        , "no command raises a finding yet: k6 parses the reviewers' findings"
        )
    ]

-- | Reviewer G1 sent a worker, then handed back so, this many times.
reviewerEnded :: IORef World -> Int -> ByteString -> IO ()
reviewerEnded world times report =
    replicateM_ times $ do
        _ <- succeeded =<< state world ["reviewer", "spawned", "G1"]
        succeeded
            =<< stateIn world report ["handback", "requirement-reviewer", "--reviewer", "G1"]

-- | A child's READY hand-back with its PR, as its parent's lead pipes it in.
readyFrom :: Text -> ByteString
readyFrom child = encodeUtf8 (Text.unlines ["READY " <> prUrl, "Run: " <> child])

-- | @state rule@ of this question, every flag it needs given.
ruling :: Text -> [Text]
ruling qid = ["rule", qid, "--answer", "yes", "--why", "it fits", "--cost", "none"]

-- | A review at its reviewers' fan-out: blockers and G1, of R1 and R2, planted.
grouped :: IORef World -> IO ()
grouped world = groupedIn world ["R1,R2"]

{- | 'grouped' into these groups, in a review a subagent started: it keeps
the hatches whose fix lines these cases run, which a strict run refuses. A
requirement is added for each id the groups name, so they name R1 to Rn.
-}
groupedIn :: IORef World -> [Text] -> IO ()
groupedIn world groups = do
    _ <- startedIn world lenientReview
    for_
        [ ["record", "fuel.set", "balanced"]
        , ["override", "review_plan", "the sources are gathered"]
        ]
        (succeeded <=< state world)
    requirementsAdded world (length (nub (concatMap (Text.splitOn ",") groups)))
    _ <-
        succeeded =<< state world (["record", "review_plan.done", "code"] <> groups)
    pure ()

-- | Two groups of six requirements: Balanced allows two, Low one.
twoGroups :: [Text]
twoGroups = ["R1,R2,R3", "R4,R5,R6"]

-- | The init of a review of the PR a subagent starts (@--child@): not strict, so it keeps its hatches.
lenientReview :: [Text]
lenientReview = ["--child", "--flow", "review", "--pr", prUrl]

-- | A review at its triage: 'grouped', each reviewer handed back.
judging :: IORef World -> IO ()
judging world = judgingIn world ["R1,R2"]

-- | 'judging' of these groups.
judgingIn :: IORef World -> [Text] -> IO ()
judgingIn world groups = handedBackIn world groups (const "")

{- | 'judging', but blockers' hand-back ends on a line the kernel does not
read: its concern @1.blockers.c1@.
-}
concerning :: IORef World -> IO ()
concerning world =
    handedBackIn world ["R1,R2"] $ \case
        "blockers" -> "the check is gone\n"
        _ -> ""

-- | 'groupedIn', then each planted reviewer's clean hand-back, ending on its line here.
handedBackIn :: IORef World -> [Text] -> (Text -> Text) -> IO ()
handedBackIn world groups unread = do
    groupedIn world groups
    tasks <- succeeded =<< state world ["tasks"]
    for_ (plantedReviewers tasks) $ \reviewer -> do
        _ <- succeeded =<< state world ["reviewer", "spawned", reviewer]
        succeeded
            =<< stateIn
                world
                (encodeUtf8 (cleanHandback tasks reviewer <> unread reviewer))
                ["handback", reviewerRole reviewer, "--reviewer", reviewer]

-- | A finding block the lead raises from blockers' concern.
raisedBlock :: ByteString
raisedBlock =
    encodeUtf8
        ( Text.unlines
            [ "F1 src/Lib.hs:1 Major the check is gone"
            , "   a blank input reaches the write"
            , "   Fix: check the input again"
            ]
        )

-- | The call refused with this code, then its first fix line run as written.
fixedAfter :: IORef World -> Text -> [Text] -> IO ()
fixedAfter world code = fixedAfterIn world code ""

-- | 'fixedAfter' of a call fed this on stdin.
fixedAfterIn :: IORef World -> Text -> ByteString -> [Text] -> IO ()
fixedAfterIn world code input argv =
    refusedWithIn world code input argv >>= \case
        fix : _ -> ranAsWritten world fix
        [] -> pure ()

{- | 'fixesOf' a call refused with this code: the run logs it, or a refusal
the run never logs names it first in what it refused.
-}
refusedWith :: IORef World -> Text -> [Text] -> IO [Text]
refusedWith world code = refusedWithIn world code ""

-- | 'refusedWith' of a call fed this on stdin.
refusedWithIn :: IORef World -> Text -> ByteString -> [Text] -> IO [Text]
refusedWithIn world code input argv = do
    (said, fixes) <- refusal world input argv
    logged' <- loggedCode world
    (logged', said)
        `shouldSatisfy` \(inLog, what) -> inLog == Just code || (": " <> code <> " ") `Text.isInfixOf` what
    pure fixes

-- | The code of the refusal the worktree's run logged last, if its last line is one.
loggedCode :: IORef World -> IO (Maybe Text)
loggedCode world = do
    run <- runShown world
    rows <- succeeded =<< state world ["dump", run]
    pure $ case decodeStrictText =<< lastOf rows of
        Just (Object row)
            | Just (String "refused") <- KeyMap.lookup "type" row
            , Just (Object note) <- KeyMap.lookup "data" row
            , Just (String code) <- KeyMap.lookup "code" note ->
                Just code
        _ -> Nothing
  where
    lastOf = foldl (\_ row -> Just row) Nothing

-- | The id of the run of the worktree calls run in, as @state show@ names it.
runShown :: IORef World -> IO Text
runShown world =
    (succeeded =<< state world ["show"]) >>= \case
        shown : _
            | Just named' <- Text.stripPrefix "run: " shown ->
                pure (Text.takeWhile (/= ' ') named')
        other -> "" <$ expectationFailure ("no run shown: " <> show other)

{- | A command an uncoded fix names by its first words, which a placeholder
outside the 'Slot's keeps from running as written: it succeeds.
-}
named :: IORef World -> [Text] -> [Text] -> IO ()
named world fixes argv = do
    fixes
        `shouldSatisfy` any (Text.isInfixOf ("state " <> Text.unwords (take 1 argv)))
    void (succeeded =<< state world argv)
