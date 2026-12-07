{-# LANGUAGE TypeData #-}

{- | The steps that build the plan into a diff: open the draft PR, slice the
plan into implementers' briefs, implement each slice, join the slices'
diffs, cut the diff to what the plan asks, refactor.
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

type data BuildStep = Draft | SliceS | ImplementSlice | Implement | Cleanup | Refactor

instance StepSet BuildStep where
    type Raises s = '[]

    type Sig Draft = '( 'Plan, 'Nothing, 'Plan)
    type Sig SliceS = '( 'Plan, 'Nothing, 'List 'Plan)
    type Sig ImplementSlice = '( 'Plan, 'Nothing, 'Diff)
    type Sig Implement = '( 'List 'Diff, 'Nothing, 'Diff)
    type Sig Cleanup = '( 'Diff, 'Nothing, 'Diff)
    type Sig Refactor = '( 'Diff, 'Nothing, 'Diff)

    data Sing s where
        Draft :: Sing Draft
        SliceS :: Sing SliceS
        ImplementSlice :: Sing ImplementSlice
        Implement :: Sing Implement
        Cleanup :: Sing Cleanup
        Refactor :: Sing Refactor

    data Outcome s l where
        DraftDone :: DraftPr -> Outcome Draft 'Continued
        -- \| The plan is drawn as slices (@state slice add@): at least one is live.
        SliceDone :: Outcome SliceS 'Continued
        -- \| An implementer built its slice: the forked child's own done, which no parent records.
        ImplementSliceDone :: Outcome ImplementSlice 'Continued
        -- \| The slices' diffs joined, a pure join no one records. Old logs hold it, at the last merge's commit.
        ImplementDone :: Commit -> Outcome Implement 'Continued
        -- \| The cleaned branch's head: what the plan does not ask for is deleted, or nothing was.
        CleanupDone :: Sha -> Outcome Cleanup 'Continued
        RefactorDone :: Sha -> Outcome Refactor 'Continued

    layerSteps =
        [ SomeStep Draft
        , SomeStep SliceS
        , SomeStep ImplementSlice
        , SomeStep Implement
        , SomeStep Cleanup
        , SomeStep Refactor
        ]
      where
        _listsEvery :: Sing (s :: BuildStep) -> ()
        _listsEvery = \case
            Draft -> ()
            SliceS -> ()
            ImplementSlice -> ()
            Implement -> ()
            Cleanup -> ()
            Refactor -> ()

    stepName =
        StateName . \case
            Draft -> "draft"
            SliceS -> "slice"
            ImplementSlice -> "implement_slice"
            Implement -> "implement"
            Cleanup -> "cleanup"
            Refactor -> "refactor"

    outcomes = \case
        Draft -> Continues (OutcomeName "done")
        SliceS -> Continues (OutcomeName "done")
        ImplementSlice -> ChildDone (OutcomeName "done")
        Implement -> PureJoin (OutcomeName "done")
        Cleanup -> Continues (OutcomeName "done")
        Refactor -> Continues (OutcomeName "done")

    pack = \case
        o@(DraftDone _) -> packed Draft o
        o@SliceDone -> packed SliceS o
        o@ImplementSliceDone -> packed ImplementSlice o
        o@(ImplementDone _) -> packed Implement o
        o@(CleanupDone _) -> packed Cleanup o
        o@(RefactorDone _) -> packed Refactor o

    encodeOutcome = \case
        DraftDone draft -> draftData draft
        SliceDone -> mempty
        ImplementSliceDone -> mempty
        ImplementDone commit -> commitData commit
        CleanupDone sha -> headData sha
        RefactorDone sha -> headData sha

    decoders =
        [ Decoder Draft (fmap DraftDone . draftOf)
        , Decoder SliceS (const (pure SliceDone))
        , Decoder ImplementSlice (const (pure ImplementSliceDone))
        , Decoder Implement (fmap ImplementDone . commitOf)
        , Decoder Cleanup (fmap CleanupDone . headOf)
        , Decoder Refactor (fmap RefactorDone . headOf)
        ]

deriving stock instance Show (Sing (s :: BuildStep))
deriving stock instance Show (Outcome (s :: BuildStep) l)
deriving stock instance Eq (Outcome (s :: BuildStep) l)
