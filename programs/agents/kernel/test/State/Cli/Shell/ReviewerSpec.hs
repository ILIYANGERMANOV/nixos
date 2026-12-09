{- | A review run's reviewers over the test doubles: @state show@ and
@state tasks@ list each live one, by id, origin and lifecycle.
-}
module State.Cli.Shell.ReviewerSpec (spec) where

import Data.IORef (IORef)
import Data.List.NonEmpty (NonEmpty (..))
import Data.Text (Text)
import Data.Text qualified as Text
import State.Cli.Shell.World
import State.Review.Reviewer (
    Depth (Deep),
    LockedReviewer (Blockers, Tests),
    Reviewer (..),
    ReviewerId (GroupId),
 )
import State.Review.Slot (ShardRef (WholeDiff), Slot (..), wholeDiff)
import State.Run.Event (Event (ReviewerDropped, ReviewerPlanted))
import State.Run.EventGen (requirementId)
import Test.Hspec (Spec, before, describe, it, shouldBe, shouldNotContain)

spec :: Spec
spec = describe "a run's reviewers over the doubles" $ before newWorld $ do
    it "state show lists each live reviewer under reviewers" $ \world -> do
        planted world
        shown <- succeeded =<< state world ["show"]
        sectionOf "reviewers:" shown
            `shouldBe` [ "reviewers:"
                       , "  blockers (locked, deep): planned"
                       , "  tests (locked): planned"
                       , "  G2 (group of R2 R3): planned"
                       ]

    it "state tasks lists each live reviewer after the notes" $ \world -> do
        planted world
        listed <- succeeded =<< state world ["tasks"]
        filter ("reviewer " `Text.isPrefixOf`) listed
            `shouldBe` [ "reviewer blockers (locked, deep): planned"
                       , "reviewer tests (locked): planned"
                       , "reviewer G2 (group of R2 R3): planned"
                       ]

    it "lists no reviewers for a run that has none" $ \world -> do
        _ <- startedRun world
        shown <- succeeded =<< state world ["show"]
        shown `shouldNotContain` ["reviewers:"]

-- | A started run whose log planted two locked reviewers and two groups, then dropped G1.
planted :: IORef World -> IO ()
planted world = do
    _ <- startedRun world
    editLog world $
        appendEvent (ReviewerDropped (Slot (GroupId 1) WholeDiff))
            . appendEvent
                (ReviewerPlanted (wholeDiff (Grouped 2 (requirementId 2 :| [requirementId 3]))))
            . appendEvent (ReviewerPlanted (wholeDiff (Grouped 1 (requirementId 1 :| []))))
            . appendEvent (ReviewerPlanted (wholeDiff (Locked Tests)))
            . appendEvent (ReviewerPlanted (wholeDiff (Locked (Blockers Deep))))

-- | The section titled so, and its indented lines.
sectionOf :: Text -> [Text] -> [Text]
sectionOf title = takeSection . dropWhile (/= title)
  where
    takeSection = \case
        heading : rest -> heading : takeWhile ("  " `Text.isPrefixOf`) rest
        [] -> []
