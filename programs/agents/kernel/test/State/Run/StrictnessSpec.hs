-- | Who starts a run's spawns: its lead, or the harness's spawner in a strict run.
module State.Run.StrictnessSpec (spec) where

import Data.Set qualified as Set
import State.FlowName (LedFlow (..))
import State.Run.Ask (Link (..), Op (..), Parent (..), Principal (..))
import State.Run.Event (Start (..))
import State.Run.EventGen (absolutePath, runId)
import State.Run.Strictness (Spawning (..), spawning)
import State.Step.Artifact (
    Branch (..),
    PlanCall (..),
    ReviewTarget (..),
    RunFlow (..),
    Shape (..),
 )
import Test.Hspec (Spec, describe, it, shouldBe)

spec :: Spec
spec = describe "State.Run.Strictness" $
    describe "spawning" $ do
        it "hands a strict run's spawns to the spawner its harness gives it" $
            spawning (review (ByUser OwnPr) [Hooks, Spawner]) `shouldBe` SpawnerSpawns

        it "leaves a strict run's spawns to its lead when its harness gives no spawner" $
            spawning (review (ByUser OwnPr) [Hooks]) `shouldBe` LeadSpawns

        it
            "leaves a lenient child review's spawns to its lead, though a spawner is there"
            $ spawning (review child [Spawner]) `shouldBe` LeadSpawns

        it
            "leaves a user's engineer run's spawns to its lead, though a spawner is there"
            $ spawning (started (Leads Engineer) (ByUser OwnPr) [Spawner])
                `shouldBe` LeadSpawns
  where
    review = started (Reviews (ReviewsFrom (Branch "main")))
    child = ByRole (Parent (runId "r7f2") Direct) OwnPr ChildConfirms

started :: RunFlow -> Principal -> [Op] -> Start
started flow principal ops =
    Start
        { flow
        , notes = "notes"
        , principal
        , interface = Set.fromList ops
        , worktree = absolutePath "/work"
        , repo = Nothing
        , deadline = Nothing
        }
