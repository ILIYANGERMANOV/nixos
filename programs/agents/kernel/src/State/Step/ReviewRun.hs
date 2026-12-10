{-# LANGUAGE TypeData #-}

{- | The steps of a review run ("State.Flow.Block"'s 'State.Flow.Block.reviewRun'):
the shell gathers the sources, the review-lead plans the review (the diff's
tier and the requirement groups), a reviewer reviews each group, the lead
triages their findings and hands back once.
-}
module State.Step.ReviewRun (
    ReviewRunStep (..),
    Sing (..),
    Outcome (..),
    contextLoop,
    riskLoop,
    researchLoops,
    loopSource,
) where

import Data.Aeson (Object, (.:), (.:?), (.=))
import Data.Aeson.Types (Parser)
import Data.Bool (bool)
import Data.List.NonEmpty (NonEmpty)
import Data.Map.Strict (Map)
import State.Category.Flow (Name)
import State.Category.Meter (Meter (..), Spend (..))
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
    Judgement,
    NonBlank,
    VerdictKey,
    nonBlankText,
    parseNonBlank,
    requirementGroupData,
    requirementGroupOf,
    verdictsData,
    verdictsOf,
 )

type data ReviewRunStep = GatherSources | ReviewPlanS | ReviewGroup | TriageS | HandBack

instance StepSet ReviewRunStep where
    type Raises s = '[]

    type Sig GatherSources = '( 'Ctx, 'Nothing, 'Ctx)
    type Sig ReviewPlanS = '( 'Ctx, 'Nothing, 'List 'Diff)
    type Sig ReviewGroup = '( 'Diff, 'Nothing, 'Findings)
    type Sig TriageS = '( 'List 'Findings, 'Just 'Findings, 'Ctx)
    type Sig HandBack = '( 'Findings, 'Nothing, 'Findings)

    data Sing s where
        GatherSources :: Sing GatherSources
        ReviewPlanS :: Sing ReviewPlanS
        ReviewGroup :: Sing ReviewGroup
        TriageS :: Sing TriageS
        HandBack :: Sing HandBack

    data Outcome s l where
        {- \| Every source the shell reads is logged, in the same write
        ("State.Review.Gather"): @state next@ takes it, no lead records it.
        -}
        GatherSourcesDone :: Outcome GatherSources 'Continued
        {- \| The diff's tier and the facts the seed rule reads
        ("State.Review.Seed"), and the requirement groups the lead drew, each
        one reviewer's: they partition the live requirements
        ("State.Requirement"). The kernel plants the reviewers in its write.
        -}
        ReviewPlanDone ::
            Tiered -> [NonEmpty RequirementId] -> Outcome ReviewPlanS 'Continued
        -- \| A reviewer handed back its findings: the forked child's own done, which no parent records.
        ReviewGroupDone :: Outcome ReviewGroup 'Continued
        {- \| Every finding decided, by the @triaged@ events logged in the same
        write, and a verdict per live requirement. The judgement's rows are
        the log's kept findings ('State.Run.Fold.picksFrom').
        -}
        TriageDone :: Map VerdictKey Judgement -> Outcome TriageS 'Exited
        -- \| Back to the plan: the groups no longer partition the live requirements.
        TriageRegroup :: Outcome TriageS 'Continued
        -- \| The hand-back, with the lead's assessment the posted review shows, when given.
        HandBackDone :: Maybe NonBlank -> Outcome HandBack 'Continued

    layerSteps =
        [ SomeStep GatherSources
        , SomeStep ReviewPlanS
        , SomeStep ReviewGroup
        , SomeStep TriageS
        , SomeStep HandBack
        ]
      where
        _listsEvery :: Sing (s :: ReviewRunStep) -> ()
        _listsEvery = \case
            GatherSources -> ()
            ReviewPlanS -> ()
            ReviewGroup -> ()
            TriageS -> ()
            HandBack -> ()

    stepName =
        StateName . \case
            GatherSources -> "gather"
            -- Not @plan@, the engineer's step, nor @review@, the engineer's historical one.
            ReviewPlanS -> "review_plan"
            ReviewGroup -> "review_group"
            TriageS -> "triage"
            HandBack -> "handback"

    outcomes = \case
        GatherSources -> Continues (OutcomeName "done")
        ReviewPlanS -> Continues (OutcomeName "done")
        ReviewGroup -> ChildDone (OutcomeName "done")
        TriageS -> ExitsOr (OutcomeName "done") (OutcomeName "regroup")
        HandBack -> Continues (OutcomeName "done")

    pack = \case
        o@GatherSourcesDone -> packed GatherSources o
        o@(ReviewPlanDone _ _) -> packed ReviewPlanS o
        o@ReviewGroupDone -> packed ReviewGroup o
        o@(TriageDone _) -> packed TriageS o
        o@TriageRegroup -> packed TriageS o
        o@(HandBackDone _) -> packed HandBack o

    encodeOutcome = \case
        GatherSourcesDone -> mempty
        ReviewPlanDone (Tiered tier facts) groups ->
            "tier" .= tierText tier
                <> "changes_model" .= facts.changesModel
                <> "changes_tests" .= facts.changesTests
                <> "sweep_hit" .= (sweepOf tier == SweepHit)
                <> "trivial" .= (triviality tier == Trivial)
                <> "groups" .= map requirementGroupData groups
        ReviewGroupDone -> mempty
        TriageDone verdicts -> verdictsData verdicts
        TriageRegroup -> mempty
        HandBackDone assessment -> foldMap (("assessment" .=) . nonBlankText) assessment

    decoders =
        [ Decoder GatherSources (const (pure GatherSourcesDone))
        , Decoder ReviewPlanS reviewPlanOf
        , Decoder ReviewGroup (const (pure ReviewGroupDone))
        , Decoder TriageS (fmap TriageDone . verdictsOf)
        , Decoder TriageS (const (pure TriageRegroup))
        , Decoder HandBack handBackOf
        ]

reviewPlanOf :: Object -> Parser (Outcome ReviewPlanS 'Continued)
reviewPlanOf o =
    ReviewPlanDone
        <$> tierOf o
        <*> (o .: "groups" >>= traverse requirementGroupOf)

{- | A tier drops the @sweep_hit@ or @trivial@ it cannot carry
('tierNamed'), as the retired @tier.done@ did.
-}
tierOf :: Object -> Parser Tiered
tierOf o =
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

handBackOf :: Object -> Parser (Outcome HandBack 'Continued)
handBackOf o =
    HandBackDone
        <$> ( o .:? "assessment"
                >>= traverse
                    (maybe (fail "an assessment is one line, not blank") pure . parseNonBlank)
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

-- | The research loops of a review's gather, in the order it runs them.
researchLoops :: [Name]
researchLoops = [contextLoop, riskLoop]

-- | The source a loop of a review's gather writes from its researchers' hand-backs.
loopSource :: Name -> Maybe BodyKind
loopSource loop
    | loop == contextLoop = Just CodeContext
    | loop == riskLoop = Just Risk
    | otherwise = Nothing

-- | A regroup: each @triage.regroup@ spends one.
instance Meter TriageS where
    meterName TriageS = "Regroups"
    spends TriageS = \case
        Ends _ TriageRegroup -> 1
        Ends _ (TriageDone _) -> 0
        Asks -> 0

deriving stock instance Show (Sing (s :: ReviewRunStep))
deriving stock instance Show (Outcome (s :: ReviewRunStep) l)
deriving stock instance Eq (Outcome (s :: ReviewRunStep) l)
