{- | The ready list: the spawns a run takes now, as @state next --json@
prints them for a harness's spawner to start. Built from the same advice
'State.Protocol.Advice.spawnsOf' reads for @state next@'s SPAWN lines, so
the two cannot part.
-}
module State.Protocol.Ready (
    Listed (..),
    listed,
    allowance,
    readyJson,
) where

import Data.Aeson (Value, object, (.=))
import Data.Map.Strict qualified as Map
import Data.Maybe (listToMaybe)
import Data.Text (Text)
import Data.Time (UTCTime)
import Numeric.Natural (Natural)
import State.Category.Flow (Name, scopeNames)
import State.Category.Graph (Metered (..), Node (..), OpenGraph, Place (..))
import State.Category.Meter (Limit (..))
import State.Category.Step (stepName)
import State.Protocol.Advice (
    Advice,
    AdvisedSpawn (..),
    Assignment,
    assignmentId,
    assignmentKind,
    spawnsOf,
 )
import State.Run.Event (
    AgentRole,
    Envelope,
    Start (..),
    childDeadline,
    roleText,
 )
import State.Run.Fold (
    Budget (..),
    RunState (..),
    budgets,
    researcherRoles,
    respawnsLeft,
 )
import State.Run.Strictness (
    Spawning (..),
    Strictness (..),
    spawning,
    strictness,
 )
import State.Step.Fan (skeptic)
import State.Step.Gather (Sing (DeriskResearch))

-- | One spawn of the ready list.
data Listed
    = -- | One agent of this role, on its task, slice or reviewer.
      OnAssignment AgentRole Assignment
    | {- | Agents of this role the step the run is at spawns, as many as
      the 'Limit' lets start now.
      -}
      OfStep AgentRole Limit
    deriving stock (Eq, Show)

{- | Each spawn the advice takes now ('spawnsOf'). A step's spawn carries
how many may start now ('allowance'); at a pre-mortem's research its
skeptic starts first, alone, as its step's lead text says.
-}
listed :: OpenGraph -> [Envelope] -> RunState -> Start -> Advice -> [Listed]
listed g logged state start = map entry . spawnsOf start
  where
    entry spawn = case spawn.assignment of
        Just assignment -> OnAssignment spawn.role assignment
        Nothing -> ofStep spawn.role
    ofStep role = case state.at of
        At place
            | place.name == stepName DeriskResearch
            , skeptic `notElem` foldMap (researcherRoles logged) (loopOf place) ->
                OfStep skeptic (allowance (left budget) (Just 1))
            | otherwise ->
                OfStep role (allowance (left budget) (respawnsLeft logged =<< loopOf place))
          where
            budget =
                listToMaybe
                    [b | (metered, b) <- Map.toList (budgets g state), metered.place == place]
        -- 'advise' spawns for a step only where the run stands at one.
        Out -> OfStep role (left Nothing)
        Exit -> OfStep role (left Nothing)
    -- A research loop's step stands in the loop's scope: its innermost name.
    loopOf :: Place -> Maybe Name
    loopOf place = listToMaybe (reverse (scopeNames place.scope))

{- | What a step's budget leaves: one per group where the plan counts
them, else one, as a step with no budget moves on at its spawn.
-}
left :: Maybe Budget -> Limit
left = \case
    Nothing -> UpTo 1
    Just b -> maybe PerGroup (\most -> UpTo (most - min most b.spent)) b.allows

{- | How many agents a step's spawn may start now: what its budget leaves,
never past the respawns left, if any are charged.
-}
allowance :: Limit -> Maybe Natural -> Limit
allowance leaves = \case
    Nothing -> leaves
    Just charged -> case leaves of
        UpTo n -> UpTo (min n charged)
        PerGroup -> UpTo charged

{- | The ready list as @state next --json@ prints it, for a run started at
this time, each spawn with its kernel-rendered brief:

> {"version": 1,
>  "spawning": "lead" | "spawner",
>  "strict": true | false,
>  "deadline": "<RFC 3339 UTC>" | null,
>  "spawns": [{"role": "reviewer",
>              "assignment": {"kind": "task" | "slice" | "reviewer", "id": "<id>"} | null,
>              "allowed": <count> | null,
>              "brief": "<text>"}]}

@spawning@ says who starts the spawns ('Spawning'); @deadline@ is when
each spawn must have ended ('childDeadline'), none for a run with no
deadline. An entry with no assignment is the step's own spawn and alone
carries @allowed@: how many may start now, null for one per group, which
the kernel does not count.
-}
readyJson :: Start -> UTCTime -> [(Listed, Text)] -> Value
readyJson start startedAt entries =
    object
        [ "version" .= (1 :: Int)
        , "spawning" .= spawningText (spawning start)
        , "strict" .= (strictness start == Strict)
        , "deadline" .= (childDeadline startedAt <$> start.deadline)
        , "spawns" .= map entryJson entries
        ]
  where
    spawningText = \case
        LeadSpawns -> "lead" :: Text
        SpawnerSpawns -> "spawner"
    entryJson (entry, brief) =
        object $
            ("brief" .= brief) : case entry of
                OnAssignment role assignment ->
                    ["role" .= roleText role, "assignment" .= assignmentJson assignment]
                OfStep role most ->
                    [ "role" .= roleText role
                    , "assignment" .= (Nothing :: Maybe Value)
                    , "allowed" .= case most of
                        UpTo n -> Just n
                        PerGroup -> Nothing
                    ]
    assignmentJson assignment =
        object ["kind" .= assignmentKind assignment, "id" .= assignmentId assignment]
