module State.Review.BodyKindSpec (spec) where

import State.Review.BodyKind (BodyKind (..), Reader (..), readBy)
import Test.Hspec (Spec, describe, it, shouldBe)

spec :: Spec
spec = describe "State.Review.BodyKind" $ do
    it
        "has the lead at review_plan read the PR body, risk, rules, code context, linked issue and similar PRs, in that order"
        $ readBy PlanLead
            `shouldBe` [PrBody, Risk, RepoRules, CodeContext, LinkedIssue, SimilarPrs]

    it "has a reviewer read every kind but similar PRs, in the same order" $
        readBy ReviewerSlot
            `shouldBe` [PrBody, Risk, RepoRules, CodeContext, LinkedIssue, EarlierThreads]
