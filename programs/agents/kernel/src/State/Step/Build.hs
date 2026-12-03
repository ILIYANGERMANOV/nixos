{-# LANGUAGE TypeData #-}

{- | The steps that build the plan into a diff: open the draft PR, slice the
plan into implementers' briefs, implement each slice, join the slices'
diffs, refactor.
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

type data BuildStep = Draft | SliceS | ImplementSlice | Implement | Refactor

instance StepSet BuildStep where
    type Raises s = '[]

    type Sig Draft = '( 'Plan, 'Nothing, 'Plan)
    type Sig SliceS = '( 'Plan, 'Nothing, 'List 'Plan)
    type Sig ImplementSlice = '( 'Plan, 'Nothing, 'Diff)
    type Sig Implement = '( 'List 'Diff, 'Nothing, 'Diff)
    type Sig Refactor = '( 'Diff, 'Nothing, 'Diff)

    data Sing s where
        Draft :: Sing Draft
        SliceS :: Sing SliceS
        ImplementSlice :: Sing ImplementSlice
        Implement :: Sing Implement
        Refactor :: Sing Refactor

    data Outcome s l where
        DraftDone :: DraftPr -> Outcome Draft 'Continued
        -- \| The plan is drawn as slices (@state slice add@): at least one is live.
        SliceDone :: Outcome SliceS 'Continued
        -- \| An implementer built its slice: the forked child's own done, which no parent records.
        ImplementSliceDone :: Commit -> Outcome ImplementSlice 'Continued
        -- \| The slices' diffs joined, a pure join no one records. Old logs hold it, at the last merge's commit.
        ImplementDone :: Commit -> Outcome Implement 'Continued
        RefactorDone :: Sha -> Outcome Refactor 'Continued

    layerSteps =
        [ SomeStep Draft
        , SomeStep SliceS
        , SomeStep ImplementSlice
        , SomeStep Implement
        , SomeStep Refactor
        ]
      where
        _listsEvery :: Sing (s :: BuildStep) -> ()
        _listsEvery = \case
            Draft -> ()
            SliceS -> ()
            ImplementSlice -> ()
            Implement -> ()
            Refactor -> ()

    stepName =
        StateName . \case
            Draft -> "draft"
            SliceS -> "slice"
            ImplementSlice -> "implement_slice"
            Implement -> "implement"
            Refactor -> "refactor"

    outcomes = \case
        Draft -> Continues (OutcomeName "done")
        SliceS -> Continues (OutcomeName "done")
        ImplementSlice -> Continues (OutcomeName "done")
        Implement -> PureJoin (OutcomeName "done")
        Refactor -> Continues (OutcomeName "done")

    pack = \case
        o@(DraftDone _) -> packed Draft o
        o@SliceDone -> packed SliceS o
        o@(ImplementSliceDone _) -> packed ImplementSlice o
        o@(ImplementDone _) -> packed Implement o
        o@(RefactorDone _) -> packed Refactor o

    encodeOutcome = \case
        DraftDone draft -> draftData draft
        SliceDone -> mempty
        ImplementSliceDone commit -> commitData commit
        ImplementDone commit -> commitData commit
        RefactorDone sha -> headData sha

    decoders =
        [ Decoder Draft (fmap DraftDone . draftOf)
        , Decoder SliceS (const (pure SliceDone))
        , Decoder ImplementSlice (fmap ImplementSliceDone . commitOf)
        , Decoder Implement (fmap ImplementDone . commitOf)
        , Decoder Refactor (fmap RefactorDone . headOf)
        ]

deriving stock instance Show (Sing (s :: BuildStep))
deriving stock instance Show (Outcome (s :: BuildStep) l)
deriving stock instance Eq (Outcome (s :: BuildStep) l)
