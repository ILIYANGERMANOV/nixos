{- | The 10x flow of #351: agree on a plan, break it into tasks, run an
engineer per task, and merge their PRs into one. A round that leaves its PRs
open loops back to agree on the next round's plan, in the same run.
-}
module State.Flow.Role.TenX (tenX, TenXS) where

import State.Category.Effect (Eff (PickE), Handler (PickHandler))
import State.Category.Flow (
    CapTarget (..),
    Flow (..),
    Group (..),
    Runner (..),
    Shape (..),
 )
import State.Category.Meter (AtCap (..))
import State.Category.Ty (TyOf (..))
import State.Flow.Block (AgreeS, agree)
import State.Flow.Combinator (ParallelS, parallel, upToByFuel)
import State.Flow.Role.Engineer (EngineerS, engineer)
import State.FlowName (FlowName (EngineerFlow))
import State.Step.Fan (
    FanStep (Breakdown, Merge),
    Sing (Breakdown, Merge),
    engineers,
 )
import State.Step.Fuel (FuelStep (Fuel), Sing (Fuel))
import State.Step.Ship (ShipStep (Gaps), Sing (Gaps))

{- | Each @next_round@ spends a round, so a stuck loop ends: Max's cap only
guards a runaway loop. @gaps@ runs once, after the last round, over the
whole run: its own gaps and every child engineer's.
-}
tenX :: Flow (HandleS PickE TenXS) 'Ctx 'Nothing 'PR
tenX =
    Handle
        PickHandler
        ( Do Fuel
            :> Loop
                "round"
                ( agree
                    :> Do (Breakdown engineers)
                    :> parallel (Group engineers (ChildRuns EngineerFlow)) engineer
                    :> Capped (upToByFuel 9 15 50) Stop (Step (Merge engineers))
                )
            :> Do Gaps
        )

type TenXS =
    DoS Fuel
        :>> LoopS
                ( AgreeS
                    :>> DoS Breakdown
                    :>> ParallelS (HandleS PickE EngineerS)
                    :>> CappedS (DoS Merge)
                )
        :>> DoS Gaps
