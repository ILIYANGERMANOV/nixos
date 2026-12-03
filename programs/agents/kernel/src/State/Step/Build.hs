{-# LANGUAGE TypeData #-}

{- | The steps that build the plan into a diff: open the draft PR, slice the
plan into implementers' briefs, implement them, refactor.
-}
module State.Step.Build (
    BuildStep (..),
    Sing (..),
    Outcome (..),
) where

import State.Category.Step
import State.Category.Ty (TyOf (..))
import State.Step.Artifact (
    Commit,
    DraftPr,
    Sha,
    commitData,
    commitOf,
    draftData,
    draftOf,
    headData,
    headOf,
 )

type data BuildStep = Draft | SliceS | Implement | Refactor

instance StepSet BuildStep where
    type Raises s = '[]

    type Sig Draft = '( 'Plan, 'Nothing, 'Plan)
    type Sig SliceS = '( 'Plan, 'Nothing, 'Plan)
    type Sig Implement = '( 'Plan, 'Nothing, 'Diff)
    type Sig Refactor = '( 'Diff, 'Nothing, 'Diff)

    data Sing s where
        Draft :: Sing Draft
        SliceS :: Sing SliceS
        Implement :: Sing Implement
        Refactor :: Sing Refactor

    data Outcome s l where
        DraftDone :: DraftPr -> Outcome Draft 'Continued
        -- \| The plan is drawn as slices (@state slice add@): at least one is live.
        SliceDone :: Outcome SliceS 'Continued
        -- \| Every live slice merged into the PR branch, at this commit: the
        --        slices' await ends.
        --
        ImplementDone :: Commit -> Outcome Implement 'Continued
        RefactorDone :: Sha -> Outcome Refactor 'Continued

    layerSteps =
        [SomeStep Draft, SomeStep SliceS, SomeStep Implement, SomeStep Refactor]
      where
        _listsEvery :: Sing (s :: BuildStep) -> ()
        _listsEvery = \case
            Draft -> ()
            SliceS -> ()
            Implement -> ()
            Refactor -> ()

    stepName =
        StateName . \case
            Draft -> "draft"
            SliceS -> "slice"
            Implement -> "implement"
            Refactor -> "refactor"

    outcomes = \case
        Draft -> Continues (OutcomeName "done")
        SliceS -> Continues (OutcomeName "done")
        Implement -> Continues (OutcomeName "done")
        Refactor -> Continues (OutcomeName "done")

    pack = \case
        o@(DraftDone _) -> packed Draft o
        o@SliceDone -> packed SliceS o
        o@(ImplementDone _) -> packed Implement o
        o@(RefactorDone _) -> packed Refactor o

    encodeOutcome = \case
        DraftDone draft -> draftData draft
        SliceDone -> mempty
        ImplementDone commit -> commitData commit
        RefactorDone sha -> headData sha

    decoders =
        [ Decoder Draft (fmap DraftDone . draftOf)
        , Decoder SliceS (const (pure SliceDone))
        , Decoder Implement (fmap ImplementDone . commitOf)
        , Decoder Refactor (fmap RefactorDone . headOf)
        ]

deriving stock instance Show (Sing (s :: BuildStep))
deriving stock instance Show (Outcome (s :: BuildStep) l)
deriving stock instance Eq (Outcome (s :: BuildStep) l)
