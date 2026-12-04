{- | How a run's lead hands its run on to a fresh session when its context
fills (#649), decided from the run's log alone:

@
context warn limit   context_warned   the lead prepares its handover
context final limit  drain_started    the lead spawns nothing more ('spawnRefusal')
no agent at work     handover         drain_finished, then the handover ('handoverDrain')
state relay          successor_launched, or relay_refused ('relay')
successor started    session_started, then predecessor_ended
@

A drain lasts from a @drain_started@ to the next handover. A relay lets one
successor start per handover, and none once the run stopped (@state stop@,
the kill switch), finished, or restarted 'maxRestarts' times: the user then
resumes by hand. The 10x runs at most 'maxChildLeads' child leads at once.
-}
module State.Protocol.Relay (
    Relay (..),
    relay,
    relayLogged,
    predecessorEnded,
    restarts,
    maxRestarts,
    Drain (..),
    draining,
    spawnRefusal,
    spawnHeldText,
    maxChildLeads,
    childLeadsAtWork,
    childLeadRoom,
    ContextSize (..),
    Limits (..),
    ContextLimits (..),
    limitsFor,
    Crossing (..),
    crossings,
    crossedStep,
    crossingText,
) where

import Data.Aeson (FromJSON (..), withObject, (.:))
import Data.Aeson.Types (Parser)
import Data.List (find)
import Data.Map.Strict (Map)
import Data.Map.Strict qualified as Map
import Data.Maybe (fromMaybe, isJust, listToMaybe)
import Data.Set qualified as Set
import Data.Text (Text)
import Numeric.Natural (Natural)
import State.Category.Flow (AgentRole (..))
import State.Role (leads)
import State.Run.Event (Event (HandedOver, SelfResumed))
import State.Run.Fold (RunState (..), Standing (..))
import State.Run.SelfResume (
    Launch (..),
    RelayRefusal (..),
    SelfResume (..),
    SpawnRefusal (..),
    Successor,
    Tokens (..),
 )
import State.Run.Work (Work (..))
import State.Show (tshow)

-- | What @state relay@ decides: a successor of this restart may start, it may not and why, or nothing waits to be relayed.
data Relay = Relay Natural | Refuse RelayRefusal | NothingToRelay
    deriving stock (Eq, Show)

{- | Whether an agent of the run is at work: the 10x's child leads, or a
step's workers. A successor would lose them, so the lead waits for them.
-}
data Drain = Drained | Busy
    deriving stock (Eq, Show)

-- | The handovers a run may relay: the next asks the user.
maxRestarts :: Natural
maxRestarts = 50

-- | The child leads (engineers) a 10x runs at once.
maxChildLeads :: Natural
maxChildLeads = 10

-- | The child leads (the 10x's engineers) at work across the run's fan-outs.
childLeadsAtWork :: RunState -> Natural
childLeadsAtWork state = sum (fromIntegral . Set.size . (.atWork) <$> state.fans)

-- | How many more child leads may start now, under 'maxChildLeads'.
childLeadRoom :: RunState -> Natural
childLeadRoom state = maxChildLeads - min maxChildLeads (childLeadsAtWork state)

{- | The relay of a run that stands so, with its agents so, from its log: a
successor per handover not yet relayed, while the run goes on, no agent is
at work, and it restarted fewer than 'maxRestarts' times. The kill switch is
checked first, so a stopped run never relays.
-}
relay :: Standing -> Drain -> [Event] -> Relay
relay standing drain events = case (standing, unrelayed, drain) of
    (RunStopped _, _, _) -> Refuse StoppedRun
    (RunFinished, _, _) -> Refuse FinishedRun
    (RunActive, False, _) -> NothingToRelay
    (RunActive, True, _) | count >= maxRestarts -> Refuse RestartCap
    (RunActive, True, Busy) -> Refuse AgentsAtWork
    (RunActive, True, Drained) -> Relay count
  where
    count = restarts events
    unrelayed = Handed `elem` newest && Launched `notElem` sinceHandover newest
    newest = marksOf events

{- | What a relay logs: the launch it allows, or its refusal, once per
handover, so a launcher asked again and again logs it once.
-}
relayLogged :: Successor -> Relay -> [Event] -> [SelfResume]
relayLogged successor decided events = case decided of
    Relay n -> [SuccessorLaunched (Launch successor n)]
    NothingToRelay -> []
    Refuse why
        | Just why == lastRefusal -> []
        | otherwise -> [RelayRefused why]
  where
    lastRefusal =
        listToMaybe [refused | RefusedRelay refused <- sinceHandover (marksOf events)]

-- | What @state relay ended@ logs: the predecessor's end, once per successor launched.
predecessorEnded :: [Event] -> [SelfResume]
predecessorEnded events =
    [ PredecessorEnded
    | find (`elem` [Launched, Ended]) (marksOf events)
        == Just Launched
    ]

-- | The run's restarts: its handovers, one successor each.
restarts :: [Event] -> Natural
restarts = fromIntegral . length . filter (== Handed) . marksOf

{- | Whether the run's lead drains: a @drain_started@ with no handover
after it. The successor's own drain starts at its own limit.
-}
draining :: [Event] -> Bool
draining events = find (`elem` [Handed, Drain]) (marksOf events) == Just Drain

-- | A line of the log a relay reads.
data Mark = Handed | Drain | Launched | RefusedRelay RelayRefusal | Ended
    deriving stock (Eq)

-- | The log's marks, newest first.
marksOf :: [Event] -> [Mark]
marksOf events =
    reverse
        ( concat
            ( [ [Handed | HandedOver _ <- [event]]
                    <> [mark | SelfResumed step <- [event], Just mark <- [markOf step]]
              | event <- events
              ]
            )
        )
  where
    markOf = \case
        ContextWarned _ -> Nothing
        DrainStarted _ -> Just Drain
        SpawnRefused _ _ -> Nothing
        DrainFinished -> Nothing
        SuccessorLaunched _ -> Just Launched
        RelayRefused why -> Just (RefusedRelay why)
        PredecessorEnded -> Just Ended

-- | The marks since the newest handover, newest first.
sinceHandover :: [Mark] -> [Mark]
sinceHandover = takeWhile (/= Handed)

{- | Why the lead may not spawn this role, from its run's log and the child
leads at work: none while it drains, and no child lead past the cap.
-}
spawnRefusal :: [Event] -> Natural -> Maybe AgentRole -> Maybe SpawnRefusal
spawnRefusal events leadsAtWork role
    | draining events = Just Draining
    | isJust (leads =<< role) && leadsAtWork >= maxChildLeads = Just AtCap
    | otherwise = Nothing

-- | Why a spawn is denied, and the fix, as the route hook tells the lead.
spawnHeldText :: SpawnRefusal -> Text
spawnHeldText = \case
    Draining ->
        "state: the run drains for its handover, its lead's context past its final limit: it spawns no agent\nfix: wait for the agents at work to hand back, then run "
            <> handoverCommand
    AtCap ->
        "state: "
            <> tshow maxChildLeads
            <> " child leads are at work, the most at once\nfix: wait for one to hand back, then spawn"

handoverCommand :: Text
handoverCommand =
    "`state handover --reason context --summary \"<where the work stands>\" --next \"<the next step>\"`"

{- | Tokens of context: what the newest model call sent, and what the last
earlier one that ran a tool sent (@agent_hook.py@'s @context@).
-}
data ContextSize = ContextSize {tokens :: Tokens, previous :: Maybe Tokens}
    deriving stock (Eq, Show)

-- | A caller's context limits: warn once, then hand over.
data Limits = Limits {warn :: Tokens, stop :: Tokens}
    deriving stock (Eq, Show)

{- | @hooks/context.json@: the main session's limits, a role's own, and any
other role's. The context guard reads the same file.
-}
data ContextLimits = ContextLimits
    { main :: Limits
    , roles :: Map Text Limits
    , other :: Limits
    }
    deriving stock (Eq, Show)

instance FromJSON ContextLimits where
    parseJSON = withObject "context limits" $ \o ->
        ContextLimits
            <$> (o .: "main" >>= limitsOf)
            <*> (o .: "roles" >>= traverse limitsOf)
            <*> (o .: "other" >>= limitsOf)
      where
        limitsOf = withObject "limits" $ \l -> Limits <$> tokensAt l "warn" <*> tokensAt l "stop"
        tokensAt l key = Tokens <$> (l .: key :: Parser Natural)

-- | The limits of a caller: the main session's, else its role's, else other.
limitsFor :: ContextLimits -> Maybe AgentRole -> Limits
limitsFor limits = \case
    Nothing -> limits.main
    Just (AgentRole role) -> fromMaybe limits.other (Map.lookup role limits.roles)

-- | A limit a lead's context crossed: the warn limit, or the final one.
data Crossing = WarnCrossed | StopCrossed
    deriving stock (Eq, Show, Enum, Bounded)

{- | The limits a context crossed since its previous call, in order: none
when it crossed none. With no earlier call, the newest one is a crossing,
as the context guard counts it.
-}
crossings :: Limits -> ContextSize -> [Crossing]
crossings limits size =
    [WarnCrossed | crossed limits.warn] <> [StopCrossed | crossed limits.stop]
  where
    crossed limit = maybe True (< limit) size.previous && size.tokens >= limit

-- | What a crossing tells the lead.
crossingText :: Crossing -> Text
crossingText = \case
    WarnCrossed ->
        "state: context past its warn limit: prepare the run's handover, `state note` what a fresh agent needs\n"
    StopCrossed ->
        "state: context past its final limit: the run drains for its handover. Spawn nothing, let the agents at work hand back and record them, then run "
            <> handoverCommand
            <> ": a fresh session takes the run on\n"

-- | The step a crossing at this size logs.
crossedStep :: Tokens -> Crossing -> SelfResume
crossedStep tokens = \case
    WarnCrossed -> ContextWarned tokens
    StopCrossed -> DrainStarted tokens
