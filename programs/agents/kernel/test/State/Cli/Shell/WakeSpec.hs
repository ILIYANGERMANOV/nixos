{- | @state wake arm@ and @state wake check@ over the doubles, the clock
fixed: a sleeper armed as the lead's turn ends, and its check.
-}
module State.Cli.Shell.WakeSpec (spec) where

import Data.Foldable (for_)
import Data.IORef (modifyIORef')
import Data.Text qualified as Text
import State.Cli.Shell.World
import State.Run.Event (Event (Observed))
import State.Run.Id (Key (..))
import State.Run.Observation (ErrorKind (..), Observation (..))
import Test.Hspec (Spec, before, describe, it, shouldBe)

spec :: Spec
spec = describe "a lead's wake over the doubles" $ before newWorld $ do
    describe "state wake arm" $ do
        it "arms a sleeper for a live run, logged" $ \world -> do
            _ <- startedRun world

            armed <- state world ["wake", "arm"]
            events <- loggedEvents world

            ((armed.code, armed.out), take 1 (reverse events))
                `shouldBe` ((0, ["wake armed: wakes the lead past 30m quiet"]), ["wake_armed"])

        it "arms none without a run, exit 1" $ \world -> do
            armed <- state world ["wake", "arm"]

            (armed.code, armed.err) `shouldBe` (1, ["no run here: no lead to wake"])

        it "arms none for a stopped run, logging nothing" $ \world -> do
            run <- startedRun world
            _ <- succeeded =<< state world ["stop", "failed", "no", "access"]
            before' <- loggedEvents world

            armed <- state world ["wake", "arm"]
            after' <- loggedEvents world

            ((armed.code, armed.err), after')
                `shouldBe` ((1, ["run " <> run <> " is stopped: no lead to wake"]), before')

    -- Exit 2 wakes the lead with stderr as its prompt: a failure, a BadInput
    -- one included, must never pass for a wake.
    it "fails outside a git work tree with exit 1, never a wake's 2" $ \world -> do
        modifyIORef' world (\w -> w {gitDir = Left "fatal: not a git repository"})

        for_ ["arm", "check"] $ \step -> do
            ran <- state world ["wake", step]

            (ran.code, take 1 ran.err)
                `shouldBe` (1, ["state wake: not inside a git work tree - fatal: not a git repository"])

    describe "state wake ended" $ do
        it
            "names a child the lead spawned that handed back since the arm, logging nothing"
            $ \world -> do
                _ <- drive world atResearch
                child <- spawnedResearcher world
                _ <- succeeded =<< state world ["wake", "arm"]
                _ <- succeeded =<< hook world "handback" (handedBack "researcher")
                before' <- loggedEvents world

                ended <- state world ["wake", "ended"]
                after' <- loggedEvents world

                ((ended.code, ended.out), after')
                    `shouldBe` ((0, ["span " <> child <> " ended since the wake armed"]), before')

        it "names none, exit 1, when its child handed back before the arm" $ \world -> do
            _ <- drive world atResearch
            _ <- spawnedResearcher world
            _ <- succeeded =<< hook world "handback" (handedBack "researcher")
            _ <- succeeded =<< state world ["wake", "arm"]
            run <- runOf world

            ended <- state world ["wake", "ended"]

            (ended.code, ended.err)
                `shouldBe` (1, ["run " <> run <> ": no span the lead spawned ended since the wake armed"])

    describe "state wake check" $ do
        it "lets the lead of a run that logged within 30 minutes sleep, logged" $ \world -> do
            _ <- startedRun world
            later world (30 * 60)

            checked <- state world ["wake", "check"]
            events <- loggedEvents world

            ((checked.code, checked.out), take 1 (reverse events))
                `shouldBe` ((0, ["wake checked: slept (recent), quiet 30m"]), ["wake_checked"])

        it "wakes the lead of a run quiet past 30 minutes, once" $ \world -> do
            _ <- startedRun world
            later world (31 * 60)

            woke <- state world ["wake", "check"]
            later world 60
            again <- state world ["wake", "check"]

            ((woke.code, woke.err), (again.code, again.out))
                `shouldBe` ( (2, ["No run event for 31m. Run state next."])
                           , (0, ["wake checked: slept (recent), quiet 1m"])
                           )

        it "wakes the lead again once quiet past 30 minutes after its last wake" $ \world -> do
            _ <- startedRun world
            later world (31 * 60)
            _ <- state world ["wake", "check"]
            later world (31 * 60)

            again <- state world ["wake", "check"]

            (again.code, again.err)
                `shouldBe` (2, ["No run event for 31m. Run state next."])

        it "wakes a lead a usage limit stopped, saying the next wake retries" $ \world -> do
            _ <- startedRun world
            editLog
                world
                ( appendEventAfter
                    60
                    (Observed (AgentErrored Main RateLimited "You've hit your limit"))
                )
            later world (31 * 60)

            woke <- state world ["wake", "check"]

            (woke.code, woke.err)
                `shouldBe` ( 2
                           ,
                               [ "No run event for 31m. Run state next. A usage limit stopped the last turn; if it stops again, the next wake retries."
                               ]
                           )

        it "lets the lead of a stopped run sleep, logged" $ \world -> do
            _ <- startedRun world
            _ <- succeeded =<< state world ["stop", "failed", "no", "access"]
            later world (90 * 60)

            checked <- state world ["wake", "check"]

            (checked.code, checked.out)
                `shouldBe` (0, ["wake checked: slept (run_ended), quiet 90m"])

        it "lists its arming and checks in state show" $ \world -> do
            _ <- startedRun world
            _ <- succeeded =<< state world ["wake", "arm"]
            later world (31 * 60)
            _ <- state world ["wake", "check"]

            shown <- succeeded =<< state world ["show"]

            filter (`elem` wakeLines) (map (Text.dropWhile (/= 'w')) shown)
                `shouldBe` wakeLines
  where
    -- The lead spawns a researcher, as its hooks record it; its span's seq, counted from 1.
    spawnedResearcher world = do
        _ <- succeeded =<< hook world "spawn" (spawned "researcher")
        _ <- hook world "bind" (spawnResult "researcher")
        Text.pack . show . (+ 1) . length . takeWhile (/= "span_started")
            <$> loggedEvents world
    wakeLines =
        [ "wake armed: wakes the lead past 30m quiet"
        , "wake checked: woke (silent), quiet 31m"
        ]
