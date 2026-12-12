{- | @state requirement add|change|drop@ and @state requirements@ over the
test doubles: the kernel allocates each id, a change is the next version, a
dropped id is never taken again, and the file lists the live ones.
-}
module State.Cli.Shell.RequirementSpec (spec) where

import Data.IORef (IORef)
import Data.Map.Strict qualified as Map
import Data.Set qualified as Set
import Data.Text (Text)
import State.Cli.Shell.World
import State.Requirement (Version (..))
import State.Run.Event (
    Envelope (..),
    Judgement (Met),
    Picks (..),
    VerdictKey (Keyed),
    stepTook,
 )
import State.Run.EventGen (requirementId)
import State.Step.Review (Outcome (PickFinal))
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
        _ <- requirement world ["add", "--source", "decision", "Three"]
        requirementsFile world `shouldReturn` ["- R1 (v1): One", "- R3 (v1): Three"]

    it "prints no requirements before any is added" $ \world -> do
        _ <- startedRun world
        requirementsFile world `shouldReturn` ["no requirements"]

    describe "writes nothing for an edit whose goal holds, and says so" $ do
        it "a change to the text it has" $ \world -> do
            _ <- startedRun world
            _ <- requirement world ["add", "--source", "plan", "One"]
            unwritten world ["change", "R1", "One"]
                `shouldReturn` [ "requirement R1 at this text already: nothing written"
                               , "next: state next"
                               ]

        it "a drop of a dropped requirement" $ \world -> do
            _ <- startedRun world
            _ <- requirement world ["add", "--source", "plan", "One"]
            _ <- requirement world ["drop", "R1"]
            unwritten world ["drop", "R1"]
                `shouldReturn` ["requirement R1 dropped already: nothing written", "next: state next"]

    describe "refuses, logging only the refusal" $ do
        it "a change of an id the run never took" $ \world -> do
            _ <- startedRun world
            refusedWith world ["change", "R1", "One"]
                `shouldReturn` ( 2
                               ,
                                   [ "state requirement: R1 - the run has no requirement of this id"
                                   , "fix: state requirement add --source plan \"<text>\"  # only if R1 was meant as a new requirement"
                                   ]
                               )

        it "a change of a dropped requirement" $ \world -> do
            _ <- startedRun world
            _ <- requirement world ["add", "--source", "plan", "One"]
            _ <- requirement world ["drop", "R1"]
            refusedWith world ["change", "R1", "Two"]
                `shouldReturn` ( 2
                               ,
                                   [ "state requirement: R1 - it was dropped: a dropped requirement takes no change and no verdict"
                                   , "fix: state requirement add --source plan \"<text>\"  # a new requirement in its place"
                                   ]
                               )

    it "refuses an id spelled other than R<n> before reading the run" $ \world -> do
        _ <- startedRun world
        ran <- state world ["requirement", "drop", "R01"]
        (ran.code, take 1 ran.err)
            `shouldBe` ( 2
                       ,
                           [ "state requirement: requirement R01 - a requirement's id is R<number>, as state requirements prints it"
                           ]
                       )

    describe "verdicts by id at a pick" $ do
        it
            "keys a verdict at the requirement's version now, and takes a pick judging every live one"
            $ \world -> do
                atPick world ["One", "Two"]
                _ <- requirement world ["change", "R1", "One", "again"]
                _ <- requirement world ["drop", "R2"]
                picked <-
                    succeeded =<< state world ["record", "pick.final", "--verdict", "R1=met"]
                events <- map (.event) <$> logged world
                recorded picked `shouldBe` ["pick.final -> describe"]
                drop (length events - 1) events
                    `shouldBe` [ stepTook
                                    ( PickFinal
                                        (Picks Set.empty (Map.singleton (Keyed (requirementId 1) (Version 2)) Met))
                                    )
                               ]

        it "refuses a pick while a live requirement lacks a verdict, naming each" $ \world -> do
            atPick world ["One", "Two", "Three"]
            refusedPick world ["refused"] ["--verdict", "R2=not-met"]
                `shouldReturn` ( 2
                               ,
                                   [ "state record: the verdicts recorded - live requirements lack a verdict at their version now: R1 R3"
                                   , "fix: state record pick.final --verdict R1=\"<verdict>\" --verdict R3=\"<verdict>\"  # with the other flags it had"
                                   ]
                               )

        it "refuses a verdict on an id the run never took" $ \world -> do
            atPick world ["One"]
            refusedPick world [] ["--verdict", "R1=met", "--verdict", "R2=met"]
                `shouldReturn` ( 2
                               ,
                                   [ "state record: R2 - the run has no requirement of this id"
                                   , "fix: state requirement add --source plan \"<text>\"  # only if R2 was meant as a new requirement"
                                   ]
                               )

        it "refuses a verdict on a dropped requirement" $ \world -> do
            atPick world ["One", "Two"]
            _ <- requirement world ["drop", "R2"]
            refusedPick world [] ["--verdict", "R1=met", "--verdict", "R2=met"]
                `shouldReturn` ( 2
                               ,
                                   [ "state record: R2 - it was dropped: a dropped requirement takes no change and no verdict"
                                   , "fix: state requirement add --source plan \"<text>\"  # a new requirement in its place"
                                   ]
                               )

        it "refuses a verdict keyed by text, as logs before ids held them" $ \world -> do
            atPick world []
            ran <- state world ["record", "pick.final", "--verdict", "tests pass=met"]
            (ran.code, take 1 ran.err)
                `shouldBe` ( 2
                           , ["state record: record pick.final - tests pass=met is not R<number>=<verdict>"]
                           )

{- | At the review's second pick, past a child review that judged none, a
fix and a re-review: its verdicts are the lead's, the first pick's the
child's. With these requirements added from the plan, R1 on.
-}
atPick :: IORef World -> [Text] -> IO ()
atPick world texts = do
    _ <-
        drive
            world
            ( atReview
                <> [ Commit
                   , ChildReview [] 1 []
                   , fixSlice "f1" ["--row", "1.blockers.1"]
                   , Record ["pick.loop"]
                   ]
                <> fixed "f1"
                <> [Commit, Handback "review-lead" reviewed]
            )
    mapM_ (\text -> requirement world ["add", "--source", "plan", text]) texts

{- | A refused @state record pick.final@: its exit code and stderr, once
checked that the log took these events and nothing more: the refusal the
fold met, none for an id the shell could not key.
-}
refusedPick :: IORef World -> [Text] -> [Text] -> IO (Int, [Text])
refusedPick world written argv = do
    before' <- loggedEvents world
    ran <- state world (["record", "pick.final"] <> argv)
    loggedEvents world `shouldReturn` (before' <> written)
    pure (ran.code, ran.err)

-- | One @state requirement@ call that must succeed: its output.
requirement :: IORef World -> [Text] -> IO [Text]
requirement world argv = succeeded =<< state world ("requirement" : argv)

-- | @state requirements@, which must succeed: the file's lines.
requirementsFile :: IORef World -> IO [Text]
requirementsFile world = succeeded =<< state world ["requirements"]

-- | A @state requirement@ call that succeeds and logs nothing: its output.
unwritten :: IORef World -> [Text] -> IO [Text]
unwritten world argv = do
    before' <- loggedEvents world
    ran <- requirement world argv
    loggedEvents world `shouldReturn` before'
    pure ran

{- | A refused @state requirement@ call: its exit code and stderr, once
checked that the log took the refusal and nothing more.
-}
refusedWith :: IORef World -> [Text] -> IO (Int, [Text])
refusedWith world argv = do
    before' <- loggedEvents world
    ran <- state world ("requirement" : argv)
    loggedEvents world `shouldReturn` (before' <> ["refused"])
    pure (ran.code, ran.err)
