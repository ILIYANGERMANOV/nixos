{- | Every projection the store keeps, each with its rows function: a new
group of tables is one module under "Data.Projection" and one entry in
'groups'. A run's rows in all of them come from one trace of its log.
-}
module Data.Projection.Registry (projections, views, rows) where

import Data.List.NonEmpty (NonEmpty (..))
import Data.Projection (Insert, Projection)
import Data.Projection.Context qualified as Context
import Data.Projection.Feedback qualified as Feedback
import Data.Projection.Gaps qualified as Gaps
import Data.Projection.Questions qualified as Questions
import Data.Projection.Review qualified as Review
import Data.Projection.Runs qualified as Runs
import Data.Projection.Spans qualified as Spans
import Data.Projection.Tasks qualified as Tasks
import Data.Projection.Views (views)
import State.Role (graphOf)
import State.Run.Event (Envelope (..), Start (..), runFlowName)
import State.Run.Fold (RunState, runStart, trace, traceLenient)

groups :: [(Projection, Reads, NonEmpty (Envelope, RunState) -> [Insert])]
groups =
    [ (Runs.projection, StepsToo, Runs.rows)
    , (Tasks.projection, StepsToo, Tasks.rows)
    , (Questions.projection, GraphFree, Questions.rows)
    , (Gaps.projection, GraphFree, Gaps.rows)
    , (Context.projection, StepsToo, Context.rows)
    , (Spans.projection, GraphFree, Spans.rows)
    , (Feedback.projection, GraphFree, Feedback.rows)
    , (Review.projection, GraphFree, Review.rows)
    ]

{- | What a group's rows read of a trace: lines that need no edge of the
flow's graph alone, which a log the graph has changed under since still
tells ('traceLenient'), or where the run is and what its steps decided too.
-}
data Reads = GraphFree | StepsToo

projections :: [Projection]
projections = [projection | (projection, _, _) <- groups]

{- | A run's rows in every projection, from its log as the fold reads it,
under the flow its first line starts. A log the fold refuses has rows in
the 'GraphFree' groups alone, from its lenient trace: none if that refuses too.
-}
rows :: NonEmpty Envelope -> [Insert]
rows logged@(first :| _) = case runStart first.event of
    Nothing -> []
    Just start ->
        let g = graphOf (runFlowName start.flow)
         in case trace g logged of
                Right lines' -> concat [rowsOf lines' | (_, _, rowsOf) <- groups]
                Left _ -> either (const []) graphFreeRows (traceLenient g logged)
  where
    graphFreeRows lines' = concat [rowsOf lines' | (_, needs, rowsOf) <- groups, graphFree needs]
    graphFree = \case
        GraphFree -> True
        StepsToo -> False
