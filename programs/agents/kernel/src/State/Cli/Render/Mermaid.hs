{- | A flow's graph as a Mermaid state diagram, one transition per edge,
labelled with its outcome ('eventLabel'). Fuel and skips are marks on the term, not in the
graph (#351), so the diagram is the same in every mode.
-}
module State.Cli.Render.Mermaid (mermaid) where

import Data.Map.Strict (Map)
import Data.Map.Strict qualified as Map
import Data.Maybe (isJust, mapMaybe)
import Data.Set qualified as Set
import Data.Text (Text)
import Data.Text qualified as Text
import State.Category.Flow (Runner (..))
import State.Category.Graph (
    Edge (..),
    GroupAt (..),
    GroupOf (..),
    Node (..),
    OpenGraph (..),
    Place (..),
    eventLabel,
    placeName,
    places,
 )
import State.Category.Step (StateName (..), stateNameText)
import State.Step.Fan (awaitedNamed)

{- | In the graph's order, which is the term's: a block's states before the
next block's. 'Out' and 'Exit' are both ends, @[*]@, told apart by the label.
A scoped state, whose id is not its name, is declared first, labelled with its name.
The states a 'Look' marks are classed after the edges, so a flow without one
draws only its states and edges.
-}
mermaid :: OpenGraph -> Text
mermaid g =
    Text.unlines $
        ["stateDiagram-v2", "  direction TB"]
            <> [ "  state \"" <> name <> "\" as " <> ident place
               | place <- Set.toList (places g)
               , let StateName name = placeName place
               , ident place /= name
               ]
            <> ["  [*] --> " <> ident g.inPort]
            <> [ "  " <> ident from <> " --> " <> node edge.to <> ": " <> eventLabel from event
               | ((from, event), edge) <- Map.toList g.edges
               ]
            <> [ "  classDef " <> lookName look <> " " <> lookStyle look
               | look <- Map.keys marked
               ]
            <> [ "  class " <> Text.intercalate "," (ident <$> states) <> " " <> lookName look
               | (look, states) <- Map.toList marked
               ]
  where
    marked = looks g
    node = \case
        At place -> ident place
        Out -> "[*]"
        Exit -> "[*]"

{- | A state's id: its name, which the graph holds once
('State.Category.Graph.SameState'). An id takes no @/@, so a scope's is
spelled @__@, which no step's name holds.
-}
ident :: Place -> Text
ident place = Text.replace "/" "__" (stateNameText (placeName place))

{- | What sets a state apart in the diagram, one per state: Mermaid has no
rule for which of two classes on a state wins, so a state that both
schedules and runs child runs has its own.
-}
data Look
    = -- | A fork or await whose group runs a ready-set over a work graph ('awaitedNamed').
      Scheduler
    | -- | A fork or await whose children are child runs ('ChildRuns').
      SubFlow
    | SchedulerSubFlow
    | -- | A pure join, which the kernel passes by itself.
      Join
    deriving stock (Eq, Ord, Show)

{- | The marked states by look, each in the graph's order. A group schedules
when its await does, which 'awaitedNamed' tells by the await's own name, as
the fold does: a scope prefixes the group's name, never its states'.
-}
looks :: OpenGraph -> Map Look [Place]
looks g =
    Map.fromListWith
        (flip (<>))
        ( mapMaybe
            (\(place, at) -> (,[place]) <$> groupLook (groupOf at))
            (Map.toList g.groupStates)
            <> [(Join, [place]) | place <- Map.keys g.joins]
        )
  where
    scheduled =
        Set.fromList
            [ group.group
            | (place, Awaiting group) <- Map.toList g.groupStates
            , isJust (awaitedNamed place.name)
            ]
    groupLook group = runnerLook (group.group `Set.member` scheduled) group.runner
    groupOf = \case
        Forking group -> group
        Awaiting group -> group

-- | A plain fan-out, of agents without a work graph, keeps the plain look.
runnerLook :: Bool -> Runner -> Maybe Look
runnerLook scheduler runner = case (scheduler, runner) of
    (True, Agents _) -> Just Scheduler
    (True, ChildRuns _) -> Just SchedulerSubFlow
    (False, ChildRuns _) -> Just SubFlow
    (False, Agents _) -> Nothing

-- | Short, as each names a @class@ line.
lookName :: Look -> Text
lookName = \case
    Scheduler -> "scheduler"
    SubFlow -> "subflow"
    SchedulerSubFlow -> "schedsub"
    Join -> "join"

{- | Each look that fills its state sets its text colour too, readable on
GitHub's light and dark themes alike. A sub-flow keeps the theme's fill and
text, so it sets no colour: its dashed border is its look.
-}
lookStyle :: Look -> Text
lookStyle = \case
    Scheduler -> schedulerFill <> ",stroke:#2563eb,stroke-width:2px," <> schedulerText
    SubFlow -> subFlowStroke
    SchedulerSubFlow -> schedulerFill <> "," <> schedulerText <> "," <> subFlowStroke
    Join -> "fill:#fde68a,stroke:#b45309,stroke-width:2px,color:#451a03"
  where
    schedulerFill = "fill:#dbeafe"
    schedulerText = "color:#1e3a8a"
    subFlowStroke = "stroke:#9333ea,stroke-width:3px,stroke-dasharray:6 4"
