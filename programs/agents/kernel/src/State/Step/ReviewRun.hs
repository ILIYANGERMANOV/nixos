{-# LANGUAGE TypeData #-}

{- | The steps of a review run ("State.Flow.Role.Review"): the review-lead
tiers the diff, groups the requirements, a reviewer reviews each group,
the lead judges their findings and hands back once.
-}
module State.Step.ReviewRun (
    ReviewRunStep (..),
    Sing (..),
    Outcome (..),
    contextLoop,
    riskLoop,
    loopSource,
) where

import Data.Aeson (Object, (.:), (.=))
import Data.Aeson.Types (Parser)
import Data.Bool (bool)
import Data.List.NonEmpty (NonEmpty)
import State.Category.Flow (Name)
import State.Category.Step
import State.Category.Ty (TyOf (..))
import State.Requirement.Id (RequirementId)
import State.Review.BodyKind (BodyKind (..))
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

type data ReviewRunStep = GatherSources | TierS | GroupS | ReviewGroup | Judge | HandBack

instance StepSet ReviewRunStep where
    type Raises s = '[]

    type Sig GatherSources = '( 'Ctx, 'Nothing, 'Ctx)
    type Sig TierS = '( 'Ctx, 'Nothing, 'Diff)
    type Sig GroupS = '( 'Diff, 'Nothing, 'List 'Diff)
    type Sig ReviewGroup = '( 'Diff, 'Nothing, 'Findings)
    type Sig Judge = '( 'List 'Findings, 'Nothing, 'Findings)
    type Sig HandBack = '( 'Findings, 'Nothing, 'Findings)

    data Sing s where
        GatherSources :: Sing GatherSources
        TierS :: Sing TierS
        GroupS :: Sing GroupS
        ReviewGroup :: Sing ReviewGroup
        Judge :: Sing Judge
        HandBack :: Sing HandBack

    data Outcome s l where
        {- \| Every source the shell reads is logged, in the same write
        ("State.Review.Gather"): @state next@ takes it, no lead records it.
        -}
        GatherSourcesDone :: Outcome GatherSources 'Continued
        -- \| The diff's tier and the facts the seed rule reads ("State.Review.Seed").
        TierDone :: Tiered -> Outcome TierS 'Continued
        {- \| The requirement groups the lead drew, each one reviewer's: they
        partition the live requirements ("State.Requirement").
        -}
        GroupDone :: [NonEmpty RequirementId] -> Outcome GroupS 'Continued
        -- \| A reviewer handed back its findings: the forked child's own done, which no parent records.
        ReviewGroupDone :: Outcome ReviewGroup 'Continued
        -- \| The findings the lead keeps, as rows, and a verdict per live requirement.
        JudgeDone :: Picks -> Outcome Judge 'Continued
        HandBackDone :: Outcome HandBack 'Continued

    layerSteps =
        [ SomeStep GatherSources
        , SomeStep TierS
        , SomeStep GroupS
        , SomeStep ReviewGroup
        , SomeStep Judge
        , SomeStep HandBack
        ]
      where
        _listsEvery :: Sing (s :: ReviewRunStep) -> ()
        _listsEvery = \case
            GatherSources -> ()
            TierS -> ()
            GroupS -> ()
            ReviewGroup -> ()
            Judge -> ()
            HandBack -> ()

    stepName =
        StateName . \case
            GatherSources -> "gather"
            TierS -> "tier"
            GroupS -> "group"
            ReviewGroup -> "review_group"
            Judge -> "judge"
            HandBack -> "handback"

    outcomes = \case
        GatherSources -> Continues (OutcomeName "done")
        TierS -> Continues (OutcomeName "done")
        GroupS -> Continues (OutcomeName "done")
        ReviewGroup -> ChildDone (OutcomeName "done")
        Judge -> Continues (OutcomeName "done")
        HandBack -> Continues (OutcomeName "done")

    pack = \case
        o@GatherSourcesDone -> packed GatherSources o
        o@(TierDone _) -> packed TierS o
        o@(GroupDone _) -> packed GroupS o
        o@ReviewGroupDone -> packed ReviewGroup o
        o@(JudgeDone _) -> packed Judge o
        o@HandBackDone -> packed HandBack o

    encodeOutcome = \case
        GatherSourcesDone -> mempty
        TierDone (Tiered tier facts) ->
            "tier" .= tierText tier
                <> "changes_model" .= facts.changesModel
                <> "changes_tests" .= facts.changesTests
                <> "sweep_hit" .= (sweepOf tier == SweepHit)
                <> "trivial" .= (triviality tier == Trivial)
        GroupDone groups -> "groups" .= map requirementGroupData groups
        ReviewGroupDone -> mempty
        JudgeDone picks -> picksData picks
        HandBackDone -> mempty

    decoders =
        [ Decoder GatherSources (const (pure GatherSourcesDone))
        , Decoder TierS tierOf
        , Decoder GroupS groupsOf
        , Decoder ReviewGroup (const (pure ReviewGroupDone))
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

{- | The research loop of a review's gather whose researchers read the code
around the change: their hand-backs become its @code_context@.
-}
contextLoop :: Name
contextLoop = "context"

{- | The pre-mortem loop of a review's gather, its last: the skeptic's and
its researchers' hand-backs become its @risk@, and its notes end the gather.
-}
riskLoop :: Name
riskLoop = "risk"

-- | The source a loop of a review's gather writes from its researchers' hand-backs.
loopSource :: Name -> Maybe BodyKind
loopSource loop
    | loop == contextLoop = Just CodeContext
    | loop == riskLoop = Just Risk
    | otherwise = Nothing

deriving stock instance Show (Sing (s :: ReviewRunStep))
deriving stock instance Show (Outcome (s :: ReviewRunStep) l)
deriving stock instance Eq (Outcome (s :: ReviewRunStep) l)
