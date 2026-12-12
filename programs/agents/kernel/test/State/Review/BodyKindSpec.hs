module State.Review.BodyKindSpec (spec) where

import State.Review.BodyKind (BodyKind (..), Reader (..), readBy)
import Test.Hspec (Spec, describe, it, shouldBe)

spec :: Spec
spec = describe "State.Review.BodyKind" $ do
    it
        "has the lead at review_plan read the PR body, risk, rules, code context and linked issue, in that order"
        $ readBy PlanLead `shouldBe` [PrBody, Risk, RepoRules, CodeContext, LinkedIssue]

    it "has a reviewer read every kind, in the same order" $
        readBy ReviewerSlot `shouldBe` [minBound .. maxBound]
