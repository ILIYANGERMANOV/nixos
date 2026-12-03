{- | The user's feedback re-entering an engineer run (@state feedback@). The
run goes back to slice off its edges, as a round's task reopens its
fan-out, and slice, implement, refactor, a fresh child review, describe and
ready follow on the drawn edges. No state draws it: the user gives it at
any state past implement, a finished run's included.

A run takes a few re-entries by its Fuel ('reentries'). At the cap the user
says whether to go on, and an @extend@ grants them afresh, as it grants
every budget the user may extend.
-}
module State.Run.Feedback (
    reentries,
    Refusal (..),
    reentry,
    usedUp,
) where

import Data.Map.Strict qualified as Map
import Data.Set qualified as Set
import Numeric.Natural (Natural)
import State.Category.Fuel (Fuel, PerFuel (..), atFuel)
import State.Category.Graph (
    GroupAt (..),
    Node (..),
    OpenGraph (..),
    Place (..),
    places,
    reachable,
 )
import State.Category.Step (StepSet (stepName))
import State.FlowName (FlowName (..))
import State.Run.Event (RunFlow, runFlowName)
import State.Step.Build (Sing (Implement, SliceS))

-- | The feedback re-entries a run takes by Fuel before the user is asked whether to go on.
reentries :: PerFuel Natural
reentries = PerFuel {low = 2, balanced = 5, max = 20}

-- | Why the user's feedback does not re-enter the run where it is.
data Refusal
    = -- | Not an engineer run: its flow has no slice to go back to.
      NotEngineer
    | -- | No slice is implemented yet: the plan still takes the feedback as a requirement.
      BeforeImplement
    | {- | At an await, the child review's among them: the run never leaves
      one while a child works.
      -}
      AtAwait
    | -- | The run's re-entries at its Fuel, this many, all spent.
      UsedUp Natural
    deriving stock (Eq, Show)

{- | The slice state feedback sends the run back to, from where it is, with
this many re-entries spent since its start or the last extend; or why not.
-}
reentry ::
    OpenGraph -> RunFlow -> Fuel -> Natural -> Node -> Either Refusal Place
reentry g flow fuel spent at = case runFlowName flow of
    EngineerFlow -> case (named (stepName SliceS), named (stepName Implement)) of
        ([slice], [implement]) -> slice <$ (reentersFrom implement >> underCap)
        -- A bug, not a refusal: the engineer flow draws one slice and one implement.
        _ -> error "the engineer graph draws no single slice and implement"
    TenXFlow -> Left NotEngineer
    ArchitectFlow -> Left NotEngineer
    ChiefFlow -> Left NotEngineer
    ReviewFlow -> Left NotEngineer
  where
    named name = filter (\place -> place.name == name) (Set.toList (places g))
    -- Every state a walk from implement reaches is past it: no edge leads back before it.
    reentersFrom implement = case at of
        At place
            | Just (Awaiting _) <- Map.lookup place g.groupStates -> Left AtAwait
            | place /= implement && Set.member place (reachable implement g.edges) ->
                Right ()
            | otherwise -> Left BeforeImplement
        Out -> Right ()
        Exit -> Right ()
    underCap
        | usedUp fuel spent = Left (UsedUp (atFuel fuel reentries))
        | otherwise = Right ()

-- | Whether this many re-entries spend the run's at its Fuel: the next one asks the user first.
usedUp :: Fuel -> Natural -> Bool
usedUp fuel spent = spent >= atFuel fuel reentries
