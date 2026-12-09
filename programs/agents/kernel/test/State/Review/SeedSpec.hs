-- | The seed rule's laws: today's review-lead rule, over every Fuel, tier and fact.
module State.Review.SeedSpec (spec) where

import Data.Foldable (toList)
import Data.List.NonEmpty (NonEmpty (..))
import Hedgehog (PropertyT, assert, forAll, (===))
import Hedgehog.Gen qualified as Gen
import Hedgehog.Range qualified as Range
import State.Category.Fuel (Fuel (..))
import State.Review.Reviewer (
    Depth (..),
    Lane (..),
    LockedReviewer (..),
    laneOf,
 )
import State.Review.Seed (
    DiffFacts (..),
    GroupCount (..),
    Sweep (..),
    Tier (..),
    Triviality (..),
    lockedReviewers,
    noFacts,
 )
import State.Run.EventGen (genFacts, genTier)
import Test.Hspec (Spec, describe, it, shouldBe)
import Test.Hspec.Hedgehog (hedgehog)

spec :: Spec
spec = describe "lockedReviewers" $ do
    it "seeds house-rules exactly once, at the head, at every Fuel and tier"
        . hedgehog
        $ do
            (fuel, tier, facts, groups) <- seeding
            let seeded = toList (lockedReviewers fuel tier facts groups)
            take 1 seeded === [HouseRules]
            length (filter (== HouseRules) seeded) === 1

    it "seeds blockers on code and sensitive diffs, but a trivial one at Low"
        . hedgehog
        $ do
            (fuel, tier, facts, groups) <- seeding
            let seeded = lockedReviewers fuel tier facts groups
            case tier of
                DocsOnly _ _ -> pure ()
                Code trivial -> any isBlockers seeded === (fuel /= Low || trivial == NotTrivial)
                Sensitive -> any isBlockers seeded === True

    it "seeds a deep blockers exactly on a sensitive diff" . hedgehog $ do
        (fuel, tier, facts, groups) <- seeding
        (Blockers Deep `elem` lockedReviewers fuel tier facts groups)
            === (tier == Sensitive)

    it "seeds all six lanes at Max on code and sensitive diffs" . hedgehog $ do
        (_, _, facts, groups) <- seeding
        tier <- forAll (Gen.element [Code NotTrivial, Code Trivial, Sensitive])
        fmap laneOf (lockedReviewers Max tier facts groups)
            === HouseRulesLane
                :| [ BlockersLane
                   , RegressionsLane
                   , DataModelLane
                   , ScreamLane
                   , TestsLane
                   ]

    it "seeds data-model and scream together or not at all" . hedgehog $ do
        (fuel, tier, facts, groups) <- seeding
        let modelLanes = [DataModelLane, ScreamLane]
            seeded =
                filter
                    (`elem` modelLanes)
                    (map laneOf (toList (lockedReviewers fuel tier facts groups)))
        assert (seeded `elem` [[], modelLanes])

    it "seeds house-rules alone on a trivial docs-only or code diff at Low"
        . hedgehog
        $ do
            (_, _, facts, groups) <- seeding
            sweep <- forAll Gen.enumBounded
            tier <- forAll (Gen.element [DocsOnly sweep Trivial, Code Trivial])
            lockedReviewers Low tier facts groups === HouseRules :| []

    it "seeds at Low on a diff that is not trivial as at Balanced" . hedgehog $ do
        (_, _, facts, groups) <- seeding
        sweep <- forAll Gen.enumBounded
        tier <-
            forAll (Gen.element [DocsOnly sweep NotTrivial, Code NotTrivial, Sensitive])
        lockedReviewers Low tier facts groups
            === lockedReviewers Balanced tier facts groups

    describe "at Balanced" $ do
        it "seeds regressions on code only with no requirement group" $
            ( lockedReviewers Balanced (Code NotTrivial) noFacts (GroupCount 0)
            , lockedReviewers Balanced (Code NotTrivial) noFacts (GroupCount 1)
            )
                `shouldBe` ( HouseRules :| [Blockers Standard, Regressions]
                           , HouseRules :| [Blockers Standard]
                           )

        it "seeds the model lanes on a model change and tests on a test change" $
            lockedReviewers
                Balanced
                Sensitive
                noFacts {changesModel = True, changesTests = True}
                (GroupCount 2)
                `shouldBe` HouseRules :| [Blockers Deep, DataModel, Scream, Tests]

        it
            "seeds on docs-only blockers on a sweep hit, the model lanes on a model change"
            $ ( lockedReviewers Balanced (DocsOnly SweepClean NotTrivial) noFacts (GroupCount 0)
              , lockedReviewers
                    Balanced
                    (DocsOnly SweepHit NotTrivial)
                    noFacts {changesModel = True}
                    (GroupCount 0)
              )
                `shouldBe` ( HouseRules :| []
                           , HouseRules :| [Blockers Standard, DataModel, Scream]
                           )

    it "seeds the model lanes on docs-only at Max, and blockers on a sweep hit" $
        ( lockedReviewers Max (DocsOnly SweepClean NotTrivial) noFacts (GroupCount 0)
        , lockedReviewers
            Max
            (DocsOnly SweepHit NotTrivial)
            noFacts
            (GroupCount 0)
        )
            `shouldBe` ( HouseRules :| [DataModel, Scream]
                       , HouseRules :| [Blockers Standard, DataModel, Scream]
                       )

seeding :: (Monad m) => PropertyT m (Fuel, Tier, DiffFacts, GroupCount)
seeding =
    (,,,)
        <$> forAll Gen.enumBounded
        <*> forAll genTier
        <*> forAll genFacts
        <*> forAll (GroupCount <$> Gen.integral (Range.linear 0 5))

isBlockers :: LockedReviewer -> Bool
isBlockers = \case
    Blockers _ -> True
    Regressions -> False
    HouseRules -> False
    DataModel -> False
    Scream -> False
    Tests -> False
