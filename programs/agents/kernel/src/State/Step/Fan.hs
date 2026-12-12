{-# LANGUAGE TypeData #-}
{-# LANGUAGE UndecidableInstances #-}

{- | The 10x's steps around a fan-out: break the plan into tasks, then,
after its 'State.Flow.Combinator.parallel' of engineers, merge the PRs into one, or
end the round for the next. Each names its fan-out, so a run's fan-outs keep
their own tasks and children.
-}
module State.Step.Fan (
    FanStep (..),
    Sing (..),
    Outcome (..),
    engineers,
    fanOuts,
    breakdownName,
    mergeName,
    fanOf,
    fanNamed,
    Awaited (..),
    implementers,
    implementer,
    fixers,
    fixer,
    reviewAgents,
    reviewer,
    reviewLead,
    researcher,
    skeptic,
    awaitedNamed,
    awaitsSlices,
) where

import Data.List (find)
import Data.Text (Text)
import State.Category.Effect qualified as Effect
import State.Category.Flow (AgentRole (..), Name, nameText, namedState)
import State.Category.Meter (Meter (..), Spend (..))
import State.Category.Step
import State.Category.Ty (TyOf (..))
import State.Step.Artifact (
    BreakdownTasks,
    Url,
    breakdownTasksData,
    breakdownTasksOf,
    urlData,
    urlOf,
 )

type data FanStep = Breakdown | Merge

instance StepSet FanStep where
    type Raises Breakdown = '[]

    -- This layer's step 'Merge' shares its name with 'Effect.Waiting''s, so that one is qualified.
    type Raises Merge = '[ 'Effect.Awaits 'Effect.Merge]

    type Sig Breakdown = '( 'Plan, 'Nothing, 'List 'Ctx)
    type Sig Merge = '( 'List 'PR, 'Just 'PR, 'Ctx)

    data Sing s where
        Breakdown :: Name -> Sing Breakdown
        Merge :: Name -> Sing Merge

    data Outcome s l where
        -- \| The plan is agreed: its tasks are the ones added at this step, or listed in a legacy event.
        BreakdownDone :: Name -> BreakdownTasks -> Outcome Breakdown 'Continued
        -- \| The one PR the merge left: the run ends.
        MergeDone :: Name -> Url -> Outcome Merge 'Exited
        -- \| The round ends with its PRs merged, parked or kept: the next one starts at gathering.
        MergeNextRound :: Name -> Outcome Merge 'Continued

    layerSteps = concat [[SomeStep (Breakdown fan), SomeStep (Merge fan)] | fan <- fanOuts]
      where
        _listsEvery :: Sing (s :: FanStep) -> ()
        _listsEvery = \case
            Breakdown _ -> ()
            Merge _ -> ()

    stepName = \case
        Breakdown fan -> breakdownName fan
        Merge fan -> mergeName fan

    outcomes = \case
        Breakdown _ -> Continues (OutcomeName "done")
        Merge _ -> ExitsOr (OutcomeName "done") (OutcomeName "next_round")

    pack = \case
        o@(BreakdownDone fan _) -> packed (Breakdown fan) o
        o@(MergeDone fan _) -> packed (Merge fan) o
        o@(MergeNextRound fan) -> packed (Merge fan) o

    encodeOutcome = \case
        BreakdownDone _ tasks -> breakdownTasksData tasks
        MergeDone _ url -> urlData url
        MergeNextRound _ -> mempty

    decoders =
        concat
            [ [ Decoder
                    (Breakdown fan)
                    (fmap (BreakdownDone fan) . breakdownTasksOf)
              , Decoder (Merge fan) (fmap (MergeDone fan) . urlOf)
              , Decoder (Merge fan) (const (pure (MergeNextRound fan)))
              ]
            | fan <- fanOuts
            ]

deriving stock instance Show (Sing (s :: FanStep))
deriving stock instance Show (Outcome (s :: FanStep) l)
deriving stock instance Eq (Outcome (s :: FanStep) l)

-- | The 10x's own fan-out: the engineers, one per task.
engineers :: Name
engineers = "engineers"

{- | Every fan-out a run may hold, so the log's decoders know each one's
events. Its order is the one the step table and the generators list.
-}
fanOuts :: [Name]
fanOuts = [engineers]

-- | The state of the fan-out's breakdown, before its 'State.Flow.Combinator.parallel'.
breakdownName :: Name -> StateName
breakdownName = fanStepName "breakdown"

-- | The state of the fan-out's merge, after its 'State.Flow.Combinator.parallel'.
mergeName :: Name -> StateName
mergeName = fanStepName "merge"

{- | The engineers' breakdown and merge keep their bare names, @breakdown@
and @merge@, as the 10x skill names them; another fan-out's are prefixed with
its own name, as state names are unique.
-}
fanStepName :: Text -> Name -> StateName
fanStepName step fan
    | fan == engineers = StateName step
    | otherwise = StateName (nameText fan <> "_" <> step)

-- | The fan-out whose state this is: its breakdown, its await or its merge.
fanOf :: StateName -> Maybe Name
fanOf name =
    find
        (\fan -> name `elem` [breakdownName fan, namedState fan, mergeName fan])
        fanOuts

-- | The fan-out whose 'State.Category.Flow.Await' state, named by its group, this is.
fanNamed :: StateName -> Maybe Name
fanNamed name = find ((== name) . namedState) fanOuts

{- | The work nodes an await's group waits on beyond its open workers:
a fan-out's tasks, the engineer's slices or a review run's reviewers.
'State.Run.Fold.awaitedOpen' reads each from its own work.
-}
data Awaited = Tasks Name | Slices | Reviewers
    deriving stock (Eq, Show)

-- | The engineer's group of implementers, one per slice: its await waits on the slices.
implementers :: Name
implementers = "implementers"

-- | The role of each of 'implementers': the worker of a slice that builds.
implementer :: AgentRole
implementer = AgentRole "implementer"

-- | The engineer's group of fixers, one per fix slice: its await waits on the slices.
fixers :: Name
fixers = "fixers"

{- | The role that fixes what a review found: the worker of a slice that
fixes, and the 10x's for a PR's requested changes. Its hand-back names
what it touched.
-}
fixer :: AgentRole
fixer = AgentRole "fixer"

{- | A review run's group of reviewers: its await waits on the reviewers.
Not @reviewers@: the architect's group of review leads holds that name.
-}
reviewAgents :: Name
reviewAgents = "review_agents"

-- | The role of each of 'reviewAgents': the worker of a reviewer.
reviewer :: AgentRole
reviewer = AgentRole "reviewer"

-- | The lead of a review run, and the role of each of the architect's group of reviewers.
reviewLead :: AgentRole
reviewLead = AgentRole "review-lead"

-- | The role of each of a research loop's researchers ("State.Flow.Block").
researcher :: AgentRole
researcher = AgentRole "researcher"

{- | The researcher a pre-mortem spawns first ("State.Flow.Block"'s
'State.Flow.Block.risk'): of the researchers' family (@flows/steps.nix@).
-}
skeptic :: AgentRole
skeptic = AgentRole "skeptic"

-- | The work the 'State.Category.Flow.Await' state, named by its group, waits on: none for another group.
awaitedNamed :: StateName -> Maybe Awaited
awaitedNamed name = snd <$> find ((== name) . namedState . fst) awaits
  where
    awaits =
        [(fan, Tasks fan) | fan <- fanOuts]
            <> [(implementers, Slices), (fixers, Slices), (reviewAgents, Reviewers)]

-- | Whether the state is a slices' await: of the implementers, or of the fixers.
awaitsSlices :: StateName -> Bool
awaitsSlices name = awaitedNamed name == Just Slices

-- | Each round that leaves its PRs open: another round of the fan-out.
instance Meter Merge where
    meterName (Merge _) = "Rounds"
    spends (Merge _) = \case
        Ends _ (MergeNextRound _) -> 1
        Ends _ (MergeDone _ _) -> 0
        Asks -> 0
