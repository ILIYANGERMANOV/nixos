module State.Flow.BlockSpec (spec) where

import Data.Map.Strict qualified as Map
import Data.Set qualified as Set
import State.Category.Flow (Branches (End))
import State.Category.Fuel (
    Fuel (..),
    PerFuel (..),
    SkipWhen (..),
    always,
    atFuel,
 )
import State.Category.Graph (Cap (..), OpenGraph (..), graph)
import State.Category.Meter (AtCap (..), Limit (..), someMeterName)
import State.Flow.Block (
    agree,
    build,
    derisk,
    describe,
    fixReReview,
    gather,
    propose,
    review,
    reviewCore,
    reviewRun,
    risk,
    ship,
 )
import State.Flow.Role.Engineer (engineer)
import State.Step.Catalog (termSkips)
import Test.Hspec (Spec, it, shouldBe)
import Test.Hspec qualified as Hspec

spec :: Spec
spec = Hspec.describe "State.Flow.Block" $ do
    it "builds every flow" $
        [ name
        | (name, Left _) <-
            [ ("agree", graph agree)
            , ("gather", graph gather)
            , ("derisk", graph derisk)
            , ("risk", graph (risk "risk" Stop End))
            , ("reviewRun", graph reviewRun)
            , ("reviewCore", graph reviewCore)
            , ("propose", graph propose)
            , ("build", graph build)
            , ("fixReReview", graph fixReReview)
            , ("review", graph review)
            , ("describe", graph describe)
            , ("ship", graph ship)
            ]
        ]
            `shouldBe` ([] :: [String])

    {- Each cap keeps today's rounds as spends: a round after the first is
    an adjusted plan, a question about the plan, a fix of a red CI, a re-review.
    -}
    it "caps each loop's metered step, and says what a spend past it does" $
        Map.fromList
            . map (\cap -> (someMeterName cap.meter, (cap.limit, cap.atCap)))
            . Map.elems
            . (.caps)
            <$> graph engineer
            `shouldBe` Right
                ( Map.fromList
                    [ ("Researchers", (PerFuel (UpTo 1) (UpTo 10) PerGroup, Extend))
                    , ("Interview questions", (UpTo <$> PerFuel 15 60 200, Extend))
                    , -- Half the gather's researchers and the plan's questions, at least 1 and 5.
                      ("Derisk researchers", (PerFuel (UpTo 1) (UpTo 5) PerGroup, Extend))
                    , ("Derisk questions", (UpTo <$> PerFuel 5 10 25, Extend))
                    , ("Plan rounds", (UpTo <$> PerFuel 5 10 30, Stop))
                    , ("Questions", (UpTo <$> PerFuel 10 20 50, Extend))
                    , ("Re-reviews", (UpTo <$> PerFuel 1 6 8, Refuse))
                    , ("CI fixes", (always (UpTo 5), Stop))
                    ]
                )

    -- Research is no skip: the gather's agent chooses it, or enough.
    it "leaves the plan's refine passes and the refactor skippable at Low only" $
        [(level, skippableAt level) | level <- [minBound .. maxBound]]
            `shouldBe` [ (Low, Set.fromList ["refactor", "refine"])
                       , (Balanced, Set.empty)
                       , (Max, Set.empty)
                       ]
  where
    skippableAt level =
        Set.fromList
            [name | (name, when) <- termSkips engineer, atFuel level when == Skippable]
