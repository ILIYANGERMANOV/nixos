{-# LANGUAGE TypeData #-}

{- | The steps of a review run ("State.Flow.Role.Review"): the review-lead
tiers the diff, groups the requirements, awaits its reviewers, judges their
findings and hands back once.
-}
module State.Step.ReviewRun (
    ReviewRunStep (..),
    Sing (..),
    Outcome (..),
) where

import Data.Aeson (Object, (.:), (.=))
import Data.Aeson.Types (Parser)
import Data.Bool (bool)
import Data.List.NonEmpty (NonEmpty)
import State.Category.Step
import State.Category.Ty (TyOf (..))
import State.Requirement.Id (RequirementId)
import State.Review.Seed (
    DiffFacts (..),
    Sweep (..),
    Tiered (..),
    Triviality (..),
    sweepOf,
    tierNamed,
    tierText,
    triviality,
 )
import State.Step.Artifact (
    Picks,
    picksData,
    picksOf,
    requirementGroupData,
    requirementGroupOf,
 )

type data ReviewRunStep = TierS | GroupS | AwaitReviewers | Judge | HandBack

instance StepSet ReviewRunStep where
    type Raises s = '[]

    type Sig TierS = '( 'Ctx, 'Nothing, 'Diff)
    type Sig GroupS = '( 'Diff, 'Nothing, 'Diff)
    type Sig AwaitReviewers = '( 'Diff, 'Nothing, 'Findings)
    type Sig Judge = '( 'Findings, 'Nothing, 'Findings)
    type Sig HandBack = '( 'Findings, 'Nothing, 'Findings)

    data Sing s where
        TierS :: Sing TierS
        GroupS :: Sing GroupS
        AwaitReviewers :: Sing AwaitReviewers
        Judge :: Sing Judge
        HandBack :: Sing HandBack

    data Outcome s l where
        -- \| The diff's tier and the facts the seed rule reads ("State.Review.Seed").
        TierDone :: Tiered -> Outcome TierS 'Continued
        {- \| The requirement groups the lead drew, each one reviewer's: they
        partition the live requirements ("State.Requirement").
        -}
        GroupDone :: [NonEmpty RequirementId] -> Outcome GroupS 'Continued
        AwaitReviewersDone :: Outcome AwaitReviewers 'Continued
        -- \| The findings the lead keeps, as rows, and a verdict per live requirement.
        JudgeDone :: Picks -> Outcome Judge 'Continued
        HandBackDone :: Outcome HandBack 'Continued

    layerSteps =
        [ SomeStep TierS
        , SomeStep GroupS
        , SomeStep AwaitReviewers
        , SomeStep Judge
        , SomeStep HandBack
        ]
      where
        _listsEvery :: Sing (s :: ReviewRunStep) -> ()
        _listsEvery = \case
            TierS -> ()
            GroupS -> ()
            AwaitReviewers -> ()
            Judge -> ()
            HandBack -> ()

    -- Not @reviewers@: the architect's review scope awaits a group of that name.
    stepName =
        StateName . \case
            TierS -> "tier"
            GroupS -> "group"
            AwaitReviewers -> "await_reviewers"
            Judge -> "judge"
            HandBack -> "handback"

    outcomes = \case
        TierS -> Continues (OutcomeName "done")
        GroupS -> Continues (OutcomeName "done")
        AwaitReviewers -> Continues (OutcomeName "done")
        Judge -> Continues (OutcomeName "done")
        HandBack -> Continues (OutcomeName "done")

    pack = \case
        o@(TierDone _) -> packed TierS o
        o@(GroupDone _) -> packed GroupS o
        o@AwaitReviewersDone -> packed AwaitReviewers o
        o@(JudgeDone _) -> packed Judge o
        o@HandBackDone -> packed HandBack o

    encodeOutcome = \case
        TierDone (Tiered tier facts) ->
            "tier" .= tierText tier
                <> "changes_model" .= facts.changesModel
                <> "changes_tests" .= facts.changesTests
                <> "sweep_hit" .= (sweepOf tier == SweepHit)
                <> "trivial" .= (triviality tier == Trivial)
        GroupDone groups -> "groups" .= map requirementGroupData groups
        AwaitReviewersDone -> mempty
        JudgeDone picks -> picksData picks
        HandBackDone -> mempty

    decoders =
        [ Decoder TierS tierOf
        , Decoder GroupS groupsOf
        , Decoder AwaitReviewers (const (pure AwaitReviewersDone))
        , Decoder Judge (fmap JudgeDone . picksOf)
        , Decoder HandBack (const (pure HandBackDone))
        ]

groupsOf :: Object -> Parser (Outcome GroupS 'Continued)
groupsOf o = o .: "groups" >>= fmap GroupDone . traverse requirementGroupOf

{- | The keys as before 'Sweep' and 'Triviality' moved into the tier, so
no upcaster: a tier drops the @sweep_hit@ or @trivial@ it cannot carry
('tierNamed').
-}
tierOf :: Object -> Parser (Outcome TierS 'Continued)
tierOf o =
    fmap TierDone $
        Tiered
            <$> ( tierNamed . bool SweepClean SweepHit
                    <$> o .: "sweep_hit"
                    <*> (bool NotTrivial Trivial <$> o .: "trivial")
                    <*> o .: "tier"
                    >>= maybe (fail "no such tier") pure
                )
            <*> ( DiffFacts
                    <$> o .: "changes_model"
                    <*> o .: "changes_tests"
                )

deriving stock instance Show (Sing (s :: ReviewRunStep))
deriving stock instance Show (Outcome (s :: ReviewRunStep) l)
deriving stock instance Eq (Outcome (s :: ReviewRunStep) l)
