-- | A reviewer's rule: the name its findings keep across rounds.
module State.Review.ReviewerSpec (spec) where

import Data.Text qualified as Text
import State.Review.Reviewer (Lane (..), ReviewerId (..), ruleText)
import Test.Hspec (Spec, describe, it, shouldBe)

spec :: Spec
spec = describe "State.Review.Reviewer" $ do
    describe "ruleText" $ do
        it "names a lane's rule by the lane and every group's as requirements" $
            map ruleText [LaneId HouseRulesLane, GroupId 2, GroupId 7]
                `shouldBe` ["house-rules", "requirements", "requirements"]

        it "holds no slash, which SARIF reserves for a sub-rule" $
            filter
                (Text.isInfixOf "/")
                (map ruleText (GroupId 1 : map LaneId [minBound .. maxBound]))
                `shouldBe` []
