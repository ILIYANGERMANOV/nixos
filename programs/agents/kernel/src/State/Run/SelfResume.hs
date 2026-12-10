{- | The steps of a self-resume, as the run's log records them: a lead past
its context limit drains, hands over, and a successor session takes the run
on (#649). Each is logged so a reader of @state show@ or @state sql@ sees
where a reset spent its time.

The fold takes each as a no-op ("State.Run.Fold"), in any run state. Only
"State.Protocol.Relay" reads them back from the log: a drain started and no
handover since holds the lead's spawns, and a successor launched since the
latest handover holds the next relay.
-}
module State.Run.SelfResume (
    SelfResume (..),
    selfResumeType,
    selfResumeLine,
    Tokens (..),
    SpawnRefusal (..),
    spawnRefusalText,
    RelayRefusal (..),
    relayRefusalText,
    Successor (..),
    Launch (..),
) where

import Data.Text (Text)
import Numeric.Natural (Natural)
import State.Category.Flow (AgentRole (..))
import State.Show (tshow)
import State.Step.Artifact (NonBlank, nonBlankText)

data SelfResume
    = {- | The lead's context crossed its hard stop, past its warn limit: it is
      warned to hand over and relay now, never to stop dead.
      -}
      HardStopCrossed Tokens
    | {- | The lead's context crossed its warn limit: handover mode. It
      spawns nothing more but researchers and waits for its agents at work,
      then hands over.
      -}
      DrainStarted Tokens
    | -- | A spawn the kernel denied, of the role its call names if any, and why.
      SpawnRefused (Maybe AgentRole) SpawnRefusal
    | -- | The drain is over: no agent was at work when the lead handed over.
      DrainFinished
    | -- | The relay let a successor session start: the launcher starts it next.
      SuccessorLaunched Launch
    | -- | The relay refused a successor, and why.
      RelayRefused RelayRefusal
    | -- | The predecessor session ended, after its successor started.
      PredecessorEnded
    deriving stock (Eq, Show)

{- | Tokens of context: what a model call sent, or an estimate of what a
text costs to load ("State.Cli.Packet").
-}
newtype Tokens = Tokens {tokenCount :: Natural}
    deriving stock (Eq, Ord, Show)

{- | Why a spawn is denied: the lead drains, ten leads of child runs are at
work, or, in a run whose spawner starts its spawns
('State.Run.Strictness.SpawnerSpawns'), the lead's own spawn call made it,
or the ready list ("State.Protocol.Ready") holds no such spawn now.
-}
data SpawnRefusal = Draining | AtCap | SpawnerOnly | NotReady
    deriving stock (Eq, Show, Enum, Bounded)

spawnRefusalText :: SpawnRefusal -> Text
spawnRefusalText = \case
    Draining -> "draining"
    AtCap -> "at_cap"
    SpawnerOnly -> "spawner_only"
    NotReady -> "not_ready"

{- | Why no successor may start: the run stopped or finished, an agent is
still at work, or the run restarted as often as it may.
-}
data RelayRefusal = StoppedRun | FinishedRun | AgentsAtWork | RestartCap
    deriving stock (Eq, Show, Enum, Bounded)

relayRefusalText :: RelayRefusal -> Text
relayRefusalText = \case
    StoppedRun -> "stopped"
    FinishedRun -> "finished"
    AgentsAtWork -> "agents_at_work"
    RestartCap -> "restart_cap"

-- | A successor as the launcher names it: its Remote Control session name, its tmux session, the platform it starts on.
data Successor = Successor {name :: NonBlank, tmux :: NonBlank, platform :: NonBlank}
    deriving stock (Eq, Show)

-- | A successor let start, and the run's restart it is, counted from 1.
data Launch = Launch {successor :: Successor, restart :: Natural}
    deriving stock (Eq, Show)

-- | A step's event type, as the log and @state sql@'s @events.type@ spell it.
selfResumeType :: SelfResume -> Text
selfResumeType = \case
    HardStopCrossed _ -> "hard_stop_crossed"
    DrainStarted _ -> "drain_started"
    SpawnRefused _ _ -> "spawn_refused"
    DrainFinished -> "drain_finished"
    SuccessorLaunched _ -> "successor_launched"
    RelayRefused _ -> "relay_refused"
    PredecessorEnded -> "predecessor_ended"

-- | A step as @state show@ lists it: one line.
selfResumeLine :: SelfResume -> Text
selfResumeLine = \case
    HardStopCrossed tokens -> "hard stop crossed at " <> tokensText tokens
    DrainStarted tokens -> "drain started at " <> tokensText tokens
    SpawnRefused role why ->
        "spawn"
            <> foldMap (\(AgentRole named) -> " of " <> named) role
            <> " refused: "
            <> spawnRefusalText why
    DrainFinished -> "drain finished"
    SuccessorLaunched launch ->
        "successor launched: restart "
            <> tshow launch.restart
            <> ", session "
            <> nonBlankText launch.successor.name
            <> ", tmux "
            <> nonBlankText launch.successor.tmux
            <> ", "
            <> nonBlankText launch.successor.platform
    RelayRefused why -> "relay refused: " <> relayRefusalText why
    PredecessorEnded -> "predecessor ended"
  where
    tokensText tokens = tshow tokens.tokenCount <> " tokens"
