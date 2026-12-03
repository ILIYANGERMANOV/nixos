{- | @state requirement add|change|drop@ and @state requirements@ over the
test doubles: the kernel allocates each id, a change is the next version, a
dropped id is never taken again, and the file lists the live ones.
-}
module State.Cli.Shell.RequirementSpec (spec) where

import Data.IORef (IORef)
import Data.Text (Text)
import State.Cli.Shell.World
import Test.Hspec (Spec, before, describe, it, shouldBe, shouldReturn)

spec :: Spec
spec = describe "a run's requirements over the doubles" $ before newWorld $ do
    it
        "prints each edit's requirement, its id allocated by the kernel, then the file"
        $ \world -> do
            _ <- startedRun world
            added <-
                requirement world ["add", "--source", "plan", "The", "API", "returns", "404"]
            changed <- requirement world ["change", "R1", "The", "API", "returns", "410"]
            second <-
                requirement world ["add", "--source", "decision", "No", "new", "table"]
            dropped <- requirement world ["drop", "R1"]
            (take 1 added, take 1 changed, take 1 second, take 1 dropped)
                `shouldBe` ( ["R1 (v1): The API returns 404"]
                           , ["R1 (v2): The API returns 410"]
                           , ["R2 (v1): No new table"]
                           , ["R1 dropped"]
                           )
            requirementsFile world `shouldReturn` ["- R2 (v1): No new table"]

    it "takes a fresh id after a drop, never the dropped one" $ \world -> do
        _ <- startedRun world
        _ <- requirement world ["add", "--source", "plan", "One"]
        _ <- requirement world ["add", "--source", "plan", "Two"]
        _ <- requirement world ["drop", "R2"]
        _ <- requirement world ["add", "--source", "feedback", "Three"]
        requirementsFile world `shouldReturn` ["- R1 (v1): One", "- R3 (v1): Three"]

    it "prints no requirements before any is added" $ \world -> do
        _ <- startedRun world
        requirementsFile world `shouldReturn` ["no requirements"]

    describe "refuses, logging only the refusal" $ do
        it "a change to the text it has" $ \world -> do
            _ <- startedRun world
            _ <- requirement world ["add", "--source", "plan", "One"]
            refusedWith world ["change", "R1", "One"]
                `shouldReturn` ( 2
                               ,
                                   [ "state requirement: R1 - its text is this one already: a change is a new text"
                                   , "fix: state requirements prints its text now"
                                   ]
                               )

        it "a change of an id the run never took" $ \world -> do
            _ <- startedRun world
            refusedWith world ["change", "R1", "One"]
                `shouldReturn` ( 2
                               ,
                                   [ "state requirement: R1 - the run has no requirement of this id"
                                   , "fix: state requirements lists the live ones by id"
                                   ]
                               )

        it "a drop of a dropped requirement" $ \world -> do
            _ <- startedRun world
            _ <- requirement world ["add", "--source", "plan", "One"]
            _ <- requirement world ["drop", "R1"]
            refusedWith world ["drop", "R1"]
                `shouldReturn` ( 2
                               ,
                                   [ "state requirement: R1 - it was dropped, and a dropped requirement changes no more"
                                   , "fix: state requirements, then state requirement add --source plan|decision|security|feedback \"<text>\" for a new one"
                                   ]
                               )

    it "refuses an id spelled other than R<n> before reading the run" $ \world -> do
        _ <- startedRun world
        ran <- state world ["requirement", "drop", "R01"]
        (ran.code, take 1 ran.err)
            `shouldBe` ( 2
                       ,
                           [ "state requirement: requirement R01 - a requirement's id is R<n>, as state requirements prints it"
                           ]
                       )

-- | One @state requirement@ call that must succeed: its output.
requirement :: IORef World -> [Text] -> IO [Text]
requirement world argv = succeeded =<< state world ("requirement" : argv)

-- | @state requirements@, which must succeed: the file's lines.
requirementsFile :: IORef World -> IO [Text]
requirementsFile world = succeeded =<< state world ["requirements"]

{- | A refused @state requirement@ call: its exit code and stderr, once
checked that the log took the refusal and nothing more.
-}
refusedWith :: IORef World -> [Text] -> IO (Int, [Text])
refusedWith world argv = do
    before' <- loggedEvents world
    ran <- state world ("requirement" : argv)
    loggedEvents world `shouldReturn` (before' <> ["refused"])
    pure (ran.code, ran.err)
