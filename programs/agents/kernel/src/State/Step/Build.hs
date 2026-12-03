{-# LANGUAGE TypeData #-}

{- | The steps that build the plan into a diff: open the draft PR, slice the
plan into implementers' briefs, implement each slice, join the slices'
diffs, refactor; then decide whether the slices go round again.
-}
module State.Step.Build (
    BuildStep (..),
    Sing (..),
    Outcome (..),
) where

import State.Category.Meter (Meter (..), Spend (..))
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

type data BuildStep = Draft | SliceS | ImplementSlice | Implement | Refactor | Feedback

instance StepSet BuildStep where
    type Raises s = '[]

    type Sig Draft = '( 'Plan, 'Nothing, 'Plan)
    type Sig SliceS = '( 'Plan, 'Nothing, 'List 'Plan)
    type Sig ImplementSlice = '( 'Plan, 'Nothing, 'Diff)
    type Sig Implement = '( 'List 'Diff, 'Nothing, 'Diff)
    type Sig Refactor = '( 'Diff, 'Nothing, 'Diff)

    -- Again: the edited slices are built once more, from the plan. Done: the diff goes on.
    type
        Sig Feedback =
            '( 'Diff, 'Nothing, 'Sum '[ '("again", 'Plan), '("done", 'Diff)])

    data Sing s where
        Draft :: Sing Draft
        SliceS :: Sing SliceS
        ImplementSlice :: Sing ImplementSlice
        Implement :: Sing Implement
        Refactor :: Sing Refactor
        Feedback :: Sing Feedback

    data Outcome s l where
        DraftDone :: DraftPr -> Outcome Draft 'Continued
        -- \| The plan is drawn as slices (@state slice add@): at least one is live.
        SliceDone :: Outcome SliceS 'Continued
        -- \| An implementer built its slice: the forked child's own done, which no parent records.
        ImplementSliceDone :: Outcome ImplementSlice 'Continued
        -- \| The slices' diffs joined, a pure join no one records. Old logs hold it, at the last merge's commit.
        ImplementDone :: Commit -> Outcome Implement 'Continued
        RefactorDone :: Sha -> Outcome Refactor 'Continued
        -- \| The feedback loop's back-arrow: the edited slices are built again, from @slice@.
        FeedbackAgain :: Outcome Feedback ('Took "again")
        -- \| Every live slice is merged: the diff leaves the loop.
        FeedbackDone :: Outcome Feedback ('Took "done")

    layerSteps =
        [ SomeStep Draft
        , SomeStep SliceS
        , SomeStep ImplementSlice
        , SomeStep Implement
        , SomeStep Refactor
        , SomeStep Feedback
        ]
      where
        _listsEvery :: Sing (s :: BuildStep) -> ()
        _listsEvery = \case
            Draft -> ()
            SliceS -> ()
            ImplementSlice -> ()
            Implement -> ()
            Refactor -> ()
            Feedback -> ()

    stepName =
        StateName . \case
            Draft -> "draft"
            SliceS -> "slice"
            ImplementSlice -> "implement_slice"
            Implement -> "implement"
            Refactor -> "refactor"
            Feedback -> "feedback"

    outcomes = \case
        Draft -> Continues (OutcomeName "done")
        SliceS -> Continues (OutcomeName "done")
        ImplementSlice -> ChildDone (OutcomeName "done")
        Implement -> PureJoin (OutcomeName "done")
        Refactor -> Continues (OutcomeName "done")
        Feedback -> Branches

    pack = \case
        o@(DraftDone _) -> packed Draft o
        o@SliceDone -> packed SliceS o
        o@ImplementSliceDone -> packed ImplementSlice o
        o@(ImplementDone _) -> packed Implement o
        o@(RefactorDone _) -> packed Refactor o
        o@FeedbackAgain -> packed Feedback o
        o@FeedbackDone -> packed Feedback o

    encodeOutcome = \case
        DraftDone draft -> draftData draft
        SliceDone -> mempty
        ImplementSliceDone -> mempty
        ImplementDone commit -> commitData commit
        RefactorDone sha -> headData sha
        FeedbackAgain -> mempty
        FeedbackDone -> mempty

    decoders =
        [ Decoder Draft (fmap DraftDone . draftOf)
        , Decoder SliceS (const (pure SliceDone))
        , Decoder ImplementSlice (const (pure ImplementSliceDone))
        , Decoder Implement (fmap ImplementDone . commitOf)
        , Decoder Refactor (fmap RefactorDone . headOf)
        , Decoder Feedback (const (pure FeedbackAgain))
        , Decoder Feedback (const (pure FeedbackDone))
        ]

deriving stock instance Show (Sing (s :: BuildStep))
deriving stock instance Show (Outcome (s :: BuildStep) l)
deriving stock instance Eq (Outcome (s :: BuildStep) l)

-- | Each re-entry of the feedback loop: another round of slice, implement, refactor and review.
instance Meter Feedback where
    meterName Feedback = "Feedback re-entries"
    spends Feedback = \case
        Ends _ FeedbackAgain -> 1
        Ends _ FeedbackDone -> 0
        Asks -> 0
