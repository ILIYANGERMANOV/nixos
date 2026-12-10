module State.Protocol.ReadySpec (spec) where

import Data.Maybe (isJust)
import Hedgehog (assert, cover, forAll)
import Hedgehog.Gen qualified as Gen
import Hedgehog.Range qualified as Range
import State.Category.Meter (Limit (..), limitAtMost)
import State.Protocol.Ready (allowance)
import Test.Hspec (Spec, describe, it, shouldBe)
import Test.Hspec.Hedgehog (hedgehog)

spec :: Spec
spec = describe "a step's spawns allowed now" $ do
    it
        "is what the budget leaves while no respawn is charged, and a count once one is"
        $ ( allowance PerGroup Nothing
          , allowance PerGroup (Just 3)
          , allowance (UpTo 2) Nothing
          )
            `shouldBe` (PerGroup, UpTo 3, UpTo 2)

    it "law: never past what the budget leaves, nor past the respawns left"
        . hedgehog
        $ do
            leaves <-
                forAll (Gen.choice [pure PerGroup, UpTo <$> Gen.integral (Range.linear 0 12)])
            charged <- forAll (Gen.maybe (Gen.integral (Range.linear 0 4)))
            let allowed = allowance leaves charged
            cover 10 "charged" (isJust charged)
            cover 10 "one per group" (leaves == PerGroup)
            assert (allowed `limitAtMost` leaves)
            assert (all (\n -> allowed `limitAtMost` UpTo n) charged)
