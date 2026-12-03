{-# LANGUAGE TypeData #-}

{- | A flow that branches, for the tests only: no role runs it, so its steps are
in no catalog, no @steps.nix@ row and no wire format. Triage sizes a diff:
a small one is described as it is, a big one is planned again. Sort sizes
it by its exit, a sum, or sorts again: a loop of it exits by either label.
-}
module State.Flow.Triage (
    TriageStep (..),
    -- Named, not @(..)@: a data family's @(..)@ would export every layer's constructors in scope here.
    Sing (Triage, Sort),
    Outcome (TriageSmall, TriageBig, SortSmall, SortBig, SortAgain),
    triaged,
    TriagedS,
) where

import State.Category.Flow (Branch (..), Branches (..), Flow (..), Shape (..))
import State.Category.Meter (Meter (..), Spend (..))
import State.Category.Step
import State.Category.Ty (TyOf (..))
import State.Step.Artifact (Sha, headData, headOf)
import State.Step.Build (BuildStep (..), Sing (..))
import State.Step.Ship (ShipStep (..), Sing (..))

type data TriageStep = Triage | Sort

instance StepSet TriageStep where
    type Raises s = '[]

    type
        Sig Triage =
            '( 'Diff, 'Nothing, 'Sum '[ '("small", 'Diff), '("big", 'Plan)])
    type
        Sig Sort =
            '( 'Diff, 'Just ('Sum '[ '("small", 'Diff), '("big", 'Plan)]), 'Diff)

    data Sing s where
        Triage :: Sing Triage
        Sort :: Sing Sort

    data Outcome s l where
        TriageSmall :: Sha -> Outcome Triage ('Took "small")
        TriageBig :: Sha -> Outcome Triage ('Took "big")
        SortSmall :: Sha -> Outcome Sort ('ExitedAs "small")
        SortBig :: Sha -> Outcome Sort ('ExitedAs "big")
        SortAgain :: Sha -> Outcome Sort 'Continued

    layerSteps = [SomeStep Triage, SomeStep Sort]

    stepName = \case
        Triage -> StateName "triage"
        Sort -> StateName "sort"

    outcomes = \case
        Triage -> Branches
        Sort -> ExitsOneOf (OutcomeName "again")

    pack = \case
        o@(TriageSmall _) -> packed Triage o
        o@(TriageBig _) -> packed Triage o
        o@(SortSmall _) -> packed Sort o
        o@(SortBig _) -> packed Sort o
        o@(SortAgain _) -> packed Sort o

    encodeOutcome = \case
        TriageSmall sha -> headData sha
        TriageBig sha -> headData sha
        SortSmall sha -> headData sha
        SortBig sha -> headData sha
        SortAgain sha -> headData sha

    decoders =
        [ Decoder Triage (fmap TriageSmall . headOf)
        , Decoder Triage (fmap TriageBig . headOf)
        , Decoder Sort (fmap SortSmall . headOf)
        , Decoder Sort (fmap SortBig . headOf)
        , Decoder Sort (fmap SortAgain . headOf)
        ]

deriving stock instance Show (Sing (s :: TriageStep))
deriving stock instance Show (Outcome (s :: TriageStep) l)
deriving stock instance Eq (Outcome (s :: TriageStep) l)

-- | Each sort again spends a round: what bounds a loop of it.
instance Meter Sort where
    meterName Sort = "Sorts"
    spends Sort = \case
        Ends _ (SortAgain _) -> 1
        Ends _ (SortSmall _) -> 0
        Ends _ (SortBig _) -> 0
        Asks -> 0

-- | The big branch is scoped: a flow names each state once, and both branches describe.
triaged :: Flow TriagedS 'Diff 'Nothing 'PR
triaged =
    Do Triage
        :> Case
            ( #small
                :-> Do Describe
                :& #big
                :-> Scope "big" (Do ImplementSlice :> Do Refactor :> Do Describe)
                :& End
            )

type TriagedS =
    DoS Triage
        :>> CaseS
                '[DoS Describe, ScopeS (DoS ImplementSlice :>> DoS Refactor :>> DoS Describe)]
