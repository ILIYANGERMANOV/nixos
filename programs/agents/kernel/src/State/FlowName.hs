{- | The name of a flow a run follows. A leaf, so a breakdown's task can name
its flow without importing the flows themselves: "State.Role" re-exports it
with each flow's definition.
-}
module State.FlowName (
    FlowName (..),
    LedFlow (..),
    ledFlow,
    ledOf,
    defaultLed,
    defaultFlow,
    flowText,
    namedFlowText,
    fixedFuel,
) where

import Data.Text (Text)
import State.Category.Fuel (Fuel (Balanced))

{- | The Fuel a flow runs at whoever starts it: the 10x picks each task's
Fuel and runs at Balanced itself, so its user is asked none. The chief has
none: each request, the first too, records its own at its Fuel step.
-}
fixedFuel :: FlowName -> Maybe Fuel
fixedFuel = \case
    TenXFlow -> Just Balanced
    ChiefFlow -> Nothing
    EngineerFlow -> Nothing
    ArchitectFlow -> Nothing
    ReviewFlow -> Nothing

{- | A flow a run follows. Each but the review flow is named after the role
that leads it: the review-lead leads @review@ ("State.Role").
-}
data FlowName = EngineerFlow | TenXFlow | ArchitectFlow | ChiefFlow | ReviewFlow
    deriving stock (Eq, Show, Enum, Bounded)

{- | A flow its role leads: every flow but the review flow, whose run
reviews a target instead ("State.Step.Artifact" 'RunFlow').
-}
data LedFlow = Engineer | TenX | Architect | Chief
    deriving stock (Eq, Show, Enum, Bounded)

ledFlow :: LedFlow -> FlowName
ledFlow = \case
    Engineer -> EngineerFlow
    TenX -> TenXFlow
    Architect -> ArchitectFlow
    Chief -> ChiefFlow

-- | The led flow a name is, unless it names the review flow.
ledOf :: FlowName -> Maybe LedFlow
ledOf = \case
    EngineerFlow -> Just Engineer
    TenXFlow -> Just TenX
    ArchitectFlow -> Just Architect
    ChiefFlow -> Just Chief
    ReviewFlow -> Nothing

-- | The flow a run, or a breakdown's task, follows when none is named.
defaultLed :: LedFlow
defaultLed = Engineer

-- | 'defaultLed', named.
defaultFlow :: FlowName
defaultFlow = ledFlow defaultLed

-- | Its wire name: @--flow@'s and the step table's.
flowText :: FlowName -> Text
flowText = \case
    EngineerFlow -> "engineer"
    TenXFlow -> "10x"
    ArchitectFlow -> "architect"
    ChiefFlow -> "chief"
    ReviewFlow -> "review"

{- | Its wire name, unless it is 'defaultFlow', which a line or an encoding
leaves out so it reads as it did before flows.
-}
namedFlowText :: FlowName -> Maybe Text
namedFlowText flow
    | flow == defaultFlow = Nothing
    | otherwise = Just (flowText flow)
