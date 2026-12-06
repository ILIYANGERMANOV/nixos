{- | A refusal's fix runs as written: the run reaches the refusal, the test
takes its @fix:@ line, fills the agent's own slots and runs it in the same
world, each command in turn, a @cd@ moving the later ones: each exits 0.

The refusals run here are the risky ones: a fix of several commands or in
another worktree, a fix carrying a value the run checks (a question's id, a
seq, a run's id, a gap's), and each refusal whose fix is to go on with the
run. Every other fix is parse-checked over a sample per code (CodeSpec).
-}
module State.Cli.Shell.FixSpec (spec) where

import Control.Monad (void, (<=<))
import Data.Aeson (Value (..), decodeStrictText)
import Data.Aeson.KeyMap qualified as KeyMap
import Data.Foldable (for_)
import Data.IORef (IORef)
import Data.Text (Text)
import Data.Text qualified as Text
import Data.Text.Encoding (encodeUtf8)
import State.Cli.Route (Segment (..), segments)
import State.Cli.Shell.World
import State.Protocol.Record (Slot (..))
import State.Protocol.SlotFill (fillWith, filler)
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
            -- Seq 5 adds t1, seq 6 t2 after it: the agent reads the 6 off state dump.
            fixes <- refusedWith world "void_breaks" ["void", "5", "a", "wrong", "task"]
            for_ (take 1 fixes) $
                ranFilled world (\case SeqSlot -> "6"; other -> filler other)

        it
            "outside the run's worktree: the call run in the worktree of the session's run"
            $ \world -> do
                _ <- boundRun world
                addWorktree world "/elsewhere"
                cdInto world "/elsewhere"
                fixes <- fixesOf world ["record", "fuel.set", "max"]
                fixes `shouldBe` ["cd /work && state record fuel.set max"]
                for_ fixes (ranAsWritten world)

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
            _ <- succeeded =<< state world ["record", "gap", "a", "gap"]
            fixedAfter world "unknown_gap" ["gap", "wontfix", run <> ":2", "out of scope"]

    describe "at a 10x's fan-out, the 10x's own refusals" $ do
        it
            "at_work: its child running, the run goes on; its child stopped, its task retried"
            $ \world -> do
                parent <- tenXAtFanOut world
                _ <- succeeded =<< state world ["record", "spawning", "t1"]
                _ <- childRun world parent "/child" "t1"
                atWorktree world "/work"
                fixes <- refusedWith world "at_work" ["record", "spawning", "t1"]
                length fixes `shouldBe` 2
                for_ (take 1 fixes) (ranAsWritten world)
                -- Its condition: the child's stop, recorded in the child's worktree.
                atWorktree world childWorktree
                _ <- succeeded =<< state world ["stop", "failed", "the", "agent", "died"]
                atWorktree world "/work"
                for_ (drop 1 fixes) (ranAsWritten world)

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
                            (encodeUtf8 (Text.unlines ["READY " <> prUrl, "Run: " <> child]))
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

        it "unknown_child: the run goes on" $ \world -> do
            _ <- tenXAtFanOut world
            fixedAfter world "unknown_child" ["record", "resumed", "deadbeef"]

    describe "an uncoded refusal: each command its fix names runs" $ do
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
                qid <- askedQId world ["--kind", "Stuck", "--from", second, "once", "more?"]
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
            fixes `shouldBe` ["state retry t1 --reopen --why <w>"]
            named world fixes ["retry", "t1", "--reopen", "--why", "the plan holds"]

    describe "going on with the run: state next" $ do
        it "answered_otherwise" $ \world -> do
            _ <- startedRun world
            qid <- askedQId world ["--kind", "Design", "which?"]
            _ <- succeeded =<< state world ["answer", qid, "yes"]
            fixedAfter world "answered_otherwise" ["answer", qid, "no"]

        it "not_at_fan" $ \world -> do
            _ <- startedRun world
            fixedAfter world "not_at_fan" (taskAddArgs (plainTask "t1" []))

        it "nothing_to_extend" $ \world -> do
            _ <- driveOut world (Record ["fuel.set", "balanced"] : toSliceStep)
            fixedAfter world "nothing_to_extend" ["record", "extend", "more", "time"]

        it "no_open_need" $ \world -> do
            run <- startedRun world
            fixedAfter world "no_open_need" ["record", "user_needed", run <> ":9", "--done"]

        it "outside_run_tree" $ \world -> do
            _ <- startedRun world
            fixedAfter
                world
                "outside_run_tree"
                ["record", "user_needed", "abcdef01:3", "--done"]

        describe "in a review" $ do
            it "reviewer_locked" $ \world -> do
                grouped world
                fixedAfter world "reviewer_locked" ["reviewer", "drop", "blockers"]

            it "unknown_reviewer" $ \world -> do
                grouped world
                fixedAfter world "unknown_reviewer" ["reviewer", "drop", "G9"]

            it "unstopped" $ \world -> do
                grouped world
                _ <- succeeded =<< state world ["reviewer", "spawned", "G1"]
                fixedAfter world "unstopped" ["reviewer", "drop", "G1"]

            it "reviewer_dropped" $ \world -> do
                grouped world
                _ <- succeeded =<< state world ["reviewer", "drop", "G1"]
                fixedAfter world "reviewer_dropped" ["reviewer", "spawned", "G1"]

-- | @state rule@ of this question, every flag it needs given.
ruling :: Text -> [Text]
ruling qid = ["rule", qid, "--answer", "yes", "--why", "it fits", "--cost", "none"]

-- | A review at its reviewers' fan-out: blockers and G1, of R1 and R2, planted.
grouped :: IORef World -> IO ()
grouped world = do
    _ <- startedIn world ["--flow", "review", "--pr", prUrl]
    for_
        [["record", "fuel.set", "balanced"], ["record", "tier.done", "code"]]
        (succeeded <=< state world)
    addRequirements world
    _ <- succeeded =<< state world ["record", "group.done", "R1,R2"]
    pure ()

-- | The call refused with this code, then its first fix line run as written.
fixedAfter :: IORef World -> Text -> [Text] -> IO ()
fixedAfter world code argv =
    refusedWith world code argv >>= \case
        fix : _ -> ranAsWritten world fix
        [] -> pure ()

{- | 'fixesOf' a call refused with this code: the run logs it, or a refusal
the run never logs names it first in what it refused.
-}
refusedWith :: IORef World -> Text -> [Text] -> IO [Text]
refusedWith world code argv = do
    (said, fixes) <- refusal world argv
    logged' <- loggedCode world
    (logged', said)
        `shouldSatisfy` \(inLog, what) -> inLog == Just code || (": " <> code <> " ") `Text.isInfixOf` what
    pure fixes

-- | The fix lines of a refused call, each as written: one at least.
fixesOf :: IORef World -> [Text] -> IO [Text]
fixesOf world = fmap snd . refusal world

-- | A call's refusal: its first line, what it refused and why, then its fix lines.
refusal :: IORef World -> [Text] -> IO (Text, [Text])
refusal world argv = do
    ran <- state world argv
    case (ran.code, ran.err) of
        (2, said : printed)
            | fixes@(_ : _) <-
                [fix | line <- printed, Just fix <- [Text.stripPrefix "fix: " line]] ->
                pure (said, fixes)
        _ ->
            ("", [])
                <$ expectationFailure
                    ("not refused with a fix: " <> show (argv, ran.code, ran.err))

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

ranAsWritten :: IORef World -> Text -> IO ()
ranAsWritten world = ranFilled world filler

{- | The fix line run as a shell runs it, the agent's own slots filled so:
each command in turn must exit 0, and a @cd@ moves the commands after it.
-}
ranFilled :: IORef World -> (Slot -> Text) -> Text -> IO ()
ranFilled world value fix = case segments (fillWith value fix) of
    Just found@(_ : _) -> for_ found $ \segment -> case segment.tokens of
        ["cd", dir] -> cdInto world (Text.unpack dir)
        "state" : argv -> void (succeeded =<< state world argv)
        _ -> expectationFailure ("neither cd nor state: " <> show segment.written)
    _ -> expectationFailure ("no command in " <> show fix)

{- | A command an uncoded fix names by its first words, which a placeholder
outside the 'Slot's keeps from running as written: it succeeds.
-}
named :: IORef World -> [Text] -> [Text] -> IO ()
named world fixes argv = do
    fixes
        `shouldSatisfy` any (Text.isInfixOf ("state " <> Text.unwords (take 1 argv)))
    void (succeeded =<< state world argv)
