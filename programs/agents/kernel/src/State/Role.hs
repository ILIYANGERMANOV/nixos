{- | The roles that lead a flow: each names its flow, runs it, and stands on a
rung of the chain a question climbs. A role is a named flow with a rung; the
other agents (researchers, implementers, fixers) are workers that run one step
and lead nothing, so they are no entry here. Adding a role is a 'FlowName'
constructor, its 'flowText' and its 'role' arm; @flows/steps.nix@ names it in a row's
@flows@, which "State.Table" checks against 'roles'.

The steps the roles' flows draw that no layer lists: each pick, with
its labels, and each skip. Their events carry no data, so each outcome is
its own reader.
-}
module State.Role (
    FlowName (..),
    defaultFlow,
    flowText,
    RoleDef (..),
    SomeFlow (..),
    flowOut,
    Rung (..),
    AgentRole (..),
    role,
    graphOf,
    roles,
    leads,
    ledBy,
    runnerRole,
    roleText,
    drawnSteps,
    drawnOutcomes,
    drawnDecoders,
    SkipHere (..),
    skipHere,
    fuelTakes,
    isPick,
) where

import Control.Monad (mfilter)
import Data.Aeson (Object)
import Data.Aeson.Types (Parser)
import Data.Function (on)
import Data.List (find, nubBy)
import Data.Maybe (listToMaybe)
import State.Category.Effect (Handler (..), Unhandled)
import State.Category.Flow (
    AgentRole (..),
    Effects,
    Flow (..),
    Runner (..),
    roleText,
 )
import State.Category.Fuel (
    Fuel,
    PerFuel,
    SkipWhen (Never),
    atFuel,
 )
import State.Category.Graph (OpenGraph, graph)
import State.Category.Step (
    EventName (..),
    SomeStep (..),
    StateName (..),
    StepSet (stepName),
 )
import State.Category.Ty (KnownTy (..), NotSum, TyOf (..), TyVal)
import State.Flow.Role.Architect (architect)
import State.Flow.Role.Engineer (engineer)
import State.Flow.Role.Review (reviewRun)
import State.Flow.Role.TenX (tenX)
import State.FlowName (FlowName (..), defaultFlow, flowText)
import State.Step.Catalog (
    AnyOutcome,
    AnyStep (..),
    Layer (FuelLayer, PickLayer),
    flowOutcomes,
    historicalSteps,
    outcome,
    outcomeEvent,
    termSteps,
 )
import State.Step.Fan qualified as Fan
import State.Step.Fuel (Outcome (Running, Skipping), Sing (Skip))

{- | A rung of the chain a question climbs; the user is the top. The
review-lead's rung is its own: a review never asks the user (P17), so its
lead keeps every question an engineer's lead would forward.
-}
data Rung = Worker | Lead | ReviewLead | Orchestrator | User
    deriving stock (Eq, Show, Enum, Bounded)

-- | A role that leads a flow: its wire name, its flow, and its rung.
data RoleDef = RoleDef {name :: AgentRole, flow :: SomeFlow, rung :: Rung}

{- | A whole flow, whatever it ends in: a PR, a plan, a ticket. It exits
nowhere and handles every effect its steps raise, else it does not compile.
-}
data SomeFlow where
    SomeFlow ::
        (KnownTy o, NotSum o, Unhandled (Effects s) ~ '[]) =>
        Flow s 'Ctx 'Nothing o -> SomeFlow

-- | What the flow ends in.
flowOut :: SomeFlow -> TyVal
flowOut (SomeFlow (_ :: Flow s 'Ctx 'Nothing o)) = tyVal @o

-- | Each flow's graph glues, as its test holds: a clash here is a bug.
graphOf :: FlowName -> OpenGraph
graphOf flowName = case (role flowName).flow of
    SomeFlow flow -> either (error . ("the flow does not glue: " <>) . show) id (graph flow)

{- | A named flow's handler, @Handle PickHandler@, removes only its picks: its
questions stay open, so a flow nested in another (a forked engineer)
raises them to the enclosing flow. They bubble up to the
run's root, where the principal answers them: handled here once, as the
flow is registered. So are its waits on a PR's CI or merge, which only a
flow that ships PRs raises.
-}
role :: FlowName -> RoleDef
role flowName = case flowName of
    EngineerFlow ->
        RoleDef
            (AgentRole (flowText flowName))
            (SomeFlow (Handle AskHandler (Handle AwaitHandler engineer)))
            Lead
    TenXFlow ->
        RoleDef
            (AgentRole (flowText flowName))
            (SomeFlow (Handle AskHandler (Handle AwaitHandler tenX)))
            Orchestrator
    ArchitectFlow ->
        RoleDef
            (AgentRole (flowText flowName))
            (SomeFlow (Handle AskHandler (Handle AwaitHandler architect)))
            Lead
    ReviewFlow ->
        RoleDef
            Fan.reviewLead
            (SomeFlow (Handle AskHandler (Handle AwaitHandler reviewRun)))
            ReviewLead

roles :: [RoleDef]
roles = map role [minBound .. maxBound]

{- | The flow a role leads once spawned; a worker leads none. A spawned
review-lead is still the engineer's or the architect's worker: it leads a
review run only by its own @state init --flow review@, or at a fork whose
group it runs, which its fork names, not its role.
-}
leads :: AgentRole -> Maybe FlowName
leads agent = mfilter spawnedLeading (ledBy agent)
  where
    spawnedLeading = \case
        EngineerFlow -> True
        TenXFlow -> True
        ArchitectFlow -> True
        ReviewFlow -> False

-- | The flow whose runs this role leads, spawned or not; a worker's role leads none.
ledBy :: AgentRole -> Maybe FlowName
ledBy agent = find ((== agent) . (.name) . role) [minBound .. maxBound]

{- | The role of a group's children: the agents', or the role that leads
each child run's flow.
-}
runnerRole :: Runner -> AgentRole
runnerRole = \case
    Agents agent -> agent
    ChildRuns flowName -> (role flowName).name

{- | Once per name: two flows drawing one name draw one step, or the step
table's check finds two readers of one event.
-}
drawnSteps :: [AnyStep]
drawnSteps =
    nubBy
        ((==) `on` nameOf)
        [step | RoleDef {flow = SomeFlow flow} <- roles, step <- termSteps flow]
  where
    nameOf (AnyStep _ (SomeStep s)) = stepName s

-- | Each drawn step's outcomes, in the flows' order.
drawnOutcomes :: [AnyOutcome]
drawnOutcomes = concatMap flowOutcomes drawnSteps

{- | A reader per drawn outcome, and per historical pick's, keyed by its
event as 'State.Step.Catalog.outcomeDecoders' are: an old log's pick still
reads, while 'drawnOutcomes' keeps it unrecordable.
-}
drawnDecoders :: [(EventName, Object -> Parser AnyOutcome)]
drawnDecoders =
    [ (outcomeEvent o, const (pure o))
    | o <- drawnOutcomes <> concatMap flowOutcomes historicalSteps
    ]

-- | A skip step: the levels that skip its block, and its two outcomes.
data SkipHere = SkipHere
    { when :: PerFuel SkipWhen
    , skips :: AnyOutcome
    , runs :: AnyOutcome
    }

-- | The skip step of this name, when the flows draw one.
skipHere :: StateName -> Maybe SkipHere
skipHere name =
    listToMaybe
        [ SkipHere when (outcome (Skipping s)) (outcome (Running s))
        | AnyStep FuelLayer (SomeStep s@(Skip _ when)) <- drawnSteps
        , stepName s == name
        ]

-- | Whether a run at this Fuel takes the event out of the state: a skip its level never makes is no way on.
fuelTakes :: Fuel -> StateName -> EventName -> Bool
fuelTakes fuel name event = case skipHere name of
    Just skip
        | atFuel fuel skip.when == Never ->
            event.outcome /= (outcomeEvent skip.skips).outcome
    _ -> True

-- | Whether the flows draw a pick of this name: the agent picks its branch by label.
isPick :: StateName -> Bool
isPick name = or [stepName s == name | AnyStep PickLayer (SomeStep s) <- drawnSteps]
