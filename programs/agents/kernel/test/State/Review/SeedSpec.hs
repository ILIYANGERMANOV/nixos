-- | The seed rule's laws: today's pragmatic-review rule, over every Fuel, tier and fact.
module State.Review.SeedSpec (spec) where

import Hedgehog (Gen, PropertyT, forAll, (===))
import Hedgehog.Gen qualified as Gen
import Hedgehog.Range qualified as Range
import State.Category.Fuel (Fuel (..))
import State.Review.Reviewer (Depth (..), LockedReviewer (..))
import State.Review.Seed (
    DiffFacts (..),
    GroupCount (..),
    Tier (..),
    lockedReviewers,
    noFacts,
 )
import Test.Hspec (Spec, describe, it, shouldBe)
import Test.Hspec.Hedgehog (hedgehog)

spec :: Spec
spec = describe "lockedReviewers" $ do
    it "seeds blockers on code and sensitive diffs, but a trivial one at Low"
        . hedgehog
        $ do
            (fuel, tier, facts, groups) <- seeding
            let seeded = lockedReviewers fuel tier facts groups
                sweptAlone = fuel == Low && facts.trivial && tier == Code
            case tier of
                DocsOnly -> pure ()
                Code -> any isBlockers seeded === not sweptAlone
                Sensitive -> any isBlockers seeded === True

    it "seeds a deep blockers exactly on a sensitive diff" . hedgehog $ do
        (fuel, tier, facts, groups) <- seeding
        (Blockers Deep `elem` lockedReviewers fuel tier facts groups)
            === (tier == Sensitive)

    it "seeds all four lanes at Max on code and sensitive diffs" . hedgehog $ do
        (_, _, facts, groups) <- seeding
        tier <- forAll (Gen.element [Code, Sensitive])
        map laneName (lockedReviewers Max tier facts groups)
            === ["blockers", "regressions", "house-rules", "tests"]

    it "seeds none on a trivial docs-only or code diff at Low" . hedgehog $ do
        (_, _, facts, groups) <- seeding
        tier <- forAll (Gen.element [DocsOnly, Code])
        lockedReviewers Low tier facts {trivial = True} groups === []

    it "seeds at Low on a diff that is not trivial as at Balanced" . hedgehog $ do
        (_, tier, facts, groups) <- seeding
        lockedReviewers Low tier facts {trivial = False} groups
            === lockedReviewers Balanced tier facts {trivial = False} groups

    describe "at Balanced" $ do
        it "seeds regressions on code only with no requirement group" $
            ( lockedReviewers Balanced Code noFacts (GroupCount 0)
            , lockedReviewers Balanced Code noFacts (GroupCount 1)
            )
                `shouldBe` ([Blockers Standard, Regressions], [Blockers Standard])

        it "seeds house-rules on a model change and tests on a test change" $
            lockedReviewers
                Balanced
                Sensitive
                noFacts {changesModel = True, changesTests = True}
                (GroupCount 2)
                `shouldBe` [Blockers Deep, HouseRules, Tests]

        it
            "seeds on docs-only blockers on a sweep hit and house-rules on a model change"
            $ ( lockedReviewers Balanced DocsOnly noFacts (GroupCount 0)
              , lockedReviewers
                    Balanced
                    DocsOnly
                    noFacts {changesModel = True, sweepHit = True}
                    (GroupCount 0)
              )
                `shouldBe` ([], [Blockers Standard, HouseRules])

    it "seeds house-rules on docs-only at Max, and blockers on a sweep hit" $
        ( lockedReviewers Max DocsOnly noFacts (GroupCount 0)
        , lockedReviewers Max DocsOnly noFacts {sweepHit = True} (GroupCount 0)
        )
            `shouldBe` ([HouseRules], [Blockers Standard, HouseRules])

seeding :: (Monad m) => PropertyT m (Fuel, Tier, DiffFacts, GroupCount)
seeding =
    (,,,)
        <$> forAll Gen.enumBounded
        <*> forAll Gen.enumBounded
        <*> forAll genFacts
        <*> forAll (GroupCount <$> Gen.integral (Range.linear 0 5))

genFacts :: Gen DiffFacts
genFacts = DiffFacts <$> Gen.bool <*> Gen.bool <*> Gen.bool <*> Gen.bool

isBlockers :: LockedReviewer -> Bool
isBlockers = \case
    Blockers _ -> True
    Regressions -> False
    HouseRules -> False
    Tests -> False

laneName :: LockedReviewer -> String
laneName = \case
    Blockers _ -> "blockers"
    Regressions -> "regressions"
    HouseRules -> "house-rules"
    Tests -> "tests"
