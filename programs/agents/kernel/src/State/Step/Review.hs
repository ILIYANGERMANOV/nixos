{-# LANGUAGE TypeData #-}

{- | The steps of the review block: join the child review run's findings,
then, while they hold rows, pick the rows to fix, fix each fix slice, join
the fixes and re-review them. 'Review' is historical.
-}
module State.Step.Review (
    ReviewStep (..),
    Sing (..),
    Outcome (..),
    skillDryRun,
) where

import Data.Text (Text)
import State.Category.Fuel (PerFuel (..))
import State.Category.Meter (Meter (..), Spend (..))
import State.Category.Step
import State.Category.Ty (TyOf (..))
import State.Step.Artifact (
    Commit,
    Picks,
    Sha,
    commitData,
    commitOf,
    headData,
    headOf,
    picksData,
    picksOf,
 )

type data ReviewStep = Review | Judged | PickRows | FixSlice | Fix | ReReview

instance StepSet ReviewStep where
    type Raises s = '[]

    type Sig Review = '( 'Diff, 'Just 'Diff, 'Findings)
    type Sig Judged = '( 'List 'Findings, 'Nothing, 'Findings)
    type Sig PickRows = '( 'Findings, 'Just 'Diff, 'List 'Findings)
    type Sig FixSlice = '( 'Findings, 'Nothing, 'Diff)
    type Sig Fix = '( 'List 'Diff, 'Nothing, 'Diff)
    type Sig ReReview = '( 'Diff, 'Just 'Diff, 'Findings)

    data Sing s where
        {- \| Historical: the engineer's own first review, before the review
        block forked a child review run. No flow draws it, so 'layerSteps'
        leaves it out; its outcomes still decode, and an old log's replay
        ("State.Run.Fold"'s @reviewedInline@).
        -}
        Review :: Sing Review
        Judged :: Sing Judged
        PickRows :: Sing PickRows
        FixSlice :: Sing FixSlice
        Fix :: Sing Fix
        ReReview :: Sing ReReview

    data Outcome s l where
        ReviewClean :: Sha -> Outcome Review 'Exited
        ReviewRows :: Sha -> Outcome Review 'Continued
        -- \| The child review's findings joined, a pure join no one records.
        JudgedDone :: Outcome Judged 'Continued
        PickFinal :: Picks -> Outcome PickRows 'Exited
        PickLoop :: Picks -> Outcome PickRows 'Continued
        -- \| A fixer fixed its slice: the forked child's own done, which no parent records.
        FixSliceDone :: Outcome FixSlice 'Continued
        -- \| The fix slices' branches merged: the lead records the PR branch's head.
        FixDone :: Commit -> Outcome Fix 'Continued
        ReReviewClean :: Sha -> Outcome ReReview 'Exited
        ReReviewRows :: Sha -> Outcome ReReview 'Continued

    layerSteps =
        [ SomeStep Judged
        , SomeStep PickRows
        , SomeStep FixSlice
        , SomeStep Fix
        , SomeStep ReReview
        ]
      where
        _listsEvery :: Sing (s :: ReviewStep) -> ()
        _listsEvery = \case
            -- Historical: no flow draws it.
            Review -> ()
            Judged -> ()
            PickRows -> ()
            FixSlice -> ()
            Fix -> ()
            ReReview -> ()

    stepName =
        StateName . \case
            Review -> "review"
            Judged -> "judged"
            PickRows -> "pick"
            FixSlice -> "fix_slice"
            Fix -> "fix"
            ReReview -> "re_review"

    outcomes = \case
        Review -> ExitsOr (OutcomeName "clean") (OutcomeName "rows")
        Judged -> PureJoin (OutcomeName "done")
        PickRows -> ExitsOr (OutcomeName "final") (OutcomeName "loop")
        FixSlice -> ChildDone (OutcomeName "done")
        Fix -> Continues (OutcomeName "done")
        ReReview -> ExitsOr (OutcomeName "clean") (OutcomeName "rows")

    pack = \case
        o@(ReviewClean _) -> packed Review o
        o@(ReviewRows _) -> packed Review o
        o@JudgedDone -> packed Judged o
        o@(PickFinal _) -> packed PickRows o
        o@(PickLoop _) -> packed PickRows o
        o@FixSliceDone -> packed FixSlice o
        o@(FixDone _) -> packed Fix o
        o@(ReReviewClean _) -> packed ReReview o
        o@(ReReviewRows _) -> packed ReReview o

    encodeOutcome = \case
        ReviewClean sha -> headData sha
        ReviewRows sha -> headData sha
        JudgedDone -> mempty
        PickFinal picks -> picksData picks
        PickLoop picks -> picksData picks
        FixSliceDone -> mempty
        FixDone commit -> commitData commit
        ReReviewClean sha -> headData sha
        ReReviewRows sha -> headData sha

    decoders =
        [ Decoder Review (fmap ReviewClean . headOf)
        , Decoder Review (fmap ReviewRows . headOf)
        , Decoder Judged (const (pure JudgedDone))
        , Decoder PickRows (fmap PickFinal . picksOf)
        , Decoder PickRows (fmap PickLoop . picksOf)
        , Decoder FixSlice (const (pure FixSliceDone))
        , Decoder Fix (fmap FixDone . commitOf)
        , Decoder ReReview (fmap ReReviewClean . headOf)
        , Decoder ReReview (fmap ReReviewRows . headOf)
        ]

deriving stock instance Show (Sing (s :: ReviewStep))
deriving stock instance Show (Outcome (s :: ReviewStep) l)
deriving stock instance Eq (Outcome (s :: ReviewStep) l)

-- | A re-review round: each @pick.loop@ buys one.
instance Meter PickRows where
    meterName PickRows = "Re-reviews"
    spends PickRows = \case
        Ends _ (PickLoop _) -> 1
        Ends _ (PickFinal _) -> 0
        Asks -> 0

{- | Which skill change gets a dry run in the first fix round, at each
level: a fresh @skill-dry-run@ agent walks the changed skill on a toy task,
and the pick refuses rows the child did not find, so its rows go in the
fixer's brief.
-}
skillDryRun :: PerFuel Text
skillDryRun =
    PerFuel "new or rewritten skill" "new or rewritten skill" "any skill change"
