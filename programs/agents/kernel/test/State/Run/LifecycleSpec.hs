-- | The lifecycle table: which events a run takes in each standing.
module State.Run.LifecycleSpec (spec) where

import Hedgehog (Gen, assert, forAll, (===))
import Hedgehog.Gen qualified as Gen
import State.Run.Event (Event (..), Stop (..), StopReason (..))
import State.Run.EventGen (genEvent, genGap, genStanding, genStop)
import State.Run.Lifecycle
import Test.Hspec (Spec, describe, it, shouldBe)
import Test.Hspec.Hedgehog (hedgehog)

spec :: Spec
spec = describe "State.Run.Lifecycle" $ do
    it "has one row for each effect in each standing" $
        [ ((effect, standing), transition effect standing)
        | effect <- [Logs, Works, Stops halt, Reopens]
        , standing <- [RunActive, RunStopped stop, RunFinished]
        ]
            `shouldBe` [ ((Logs, RunActive), Right RunActive)
                       , ((Logs, RunStopped stop), Right (RunStopped stop))
                       , ((Logs, RunFinished), Right RunFinished)
                       , ((Works, RunActive), Right RunActive)
                       , ((Works, RunStopped stop), Left (AfterStop stop))
                       , ((Works, RunFinished), Left AfterFinish)
                       , ((Stops halt, RunActive), Right (RunStopped halt))
                       , ((Stops halt, RunStopped stop), Left (AfterStop stop))
                       , ((Stops halt, RunFinished), Left AfterFinish)
                       , ((Reopens, RunActive), Left NotStopped)
                       , ((Reopens, RunStopped stop), Right RunActive)
                       , ((Reopens, RunFinished), Left AfterFinish)
                       ]

    it "logs a fact in any standing, leaving it as it stood" . hedgehog $ do
        standing <- forAll genStanding
        transition Logs standing === Right standing

    it "logs a harness gap in any standing, as it logs the gap's moves"
        . hedgehog
        $ do
            gap <- forAll genGap
            effectOf (Gapped gap) === Logs

    it "takes a stopped run back to live on a reopen, whatever stopped it"
        . hedgehog
        $ do
            stopped <- forAll genStop
            transition Reopens (RunStopped stopped) === Right RunActive

    it "never leaves a finished run" . hedgehog $ do
        effect <- forAll genEffect
        assert
            (transition effect RunFinished `elem` [Right RunFinished, Left AfterFinish])

    it "gives only a stop its stop, and only a reopen a reopen" . hedgehog $ do
        event <- forAll genEvent
        case (event, effectOf event) of
            (Stopped stopped, effect) -> effect === Stops stopped
            (Reopened _, effect) -> effect === Reopens
            (_, effect) -> assert (effect `elem` [Logs, Works])
  where
    stop = Stop Blocked "the base is red"
    halt = Stop Failed "the tests fail"

genEffect :: Gen Effect
genEffect = Gen.choice [pure Logs, pure Works, Stops <$> genStop, pure Reopens]
