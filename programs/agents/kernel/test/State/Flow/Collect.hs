{-# LANGUAGE TypeData #-}

{- | A pure join, for the tests only: the laws of a pure join need one
before a flow marks its own. Like "State.Flow.Attend", it is in no
catalog, no @steps.nix@ row and no wire format.
-}
module State.Flow.Collect (
    CollectStep (..),
    -- Named, not @(..)@: a data family's @(..)@ would export every layer's constructors in scope here.
    Sing (Collect),
    Outcome (Collected),
    implementers,
) where

import State.Category.Flow (AgentRole (..), Group (..))
import State.Category.Step
import State.Category.Ty (TyOf (..))
import State.Step.Fan qualified as Fan

type data CollectStep = Collect

instance StepSet CollectStep where
    type Raises s = '[]

    type Sig Collect = '( 'List 'Diff, 'Nothing, 'Diff)

    data Sing s where
        Collect :: Sing Collect

    data Outcome s l where
        Collected :: Outcome Collect 'Continued

    layerSteps = [SomeStep Collect]

    stepName Collect = StateName "collect"

    outcomes Collect = PureJoin (OutcomeName "done")

    pack = \case
        o@Collected -> packed Collect o

    encodeOutcome = \case
        Collected -> mempty

    decoders = [Decoder Collect (const (pure Collected))]

-- | A group of diffs: what a 'Collect' joins after its await.
implementers :: Group 'Diff
implementers = Group Fan.implementers (AgentRole "implementer")

deriving stock instance Show (Sing (s :: CollectStep))
deriving stock instance Show (Outcome (s :: CollectStep) l)
deriving stock instance Eq (Outcome (s :: CollectStep) l)
