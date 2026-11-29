{- | When the main session clears its context and goes on (#473): the decision
a driver acts on at each turn's end (@state relay@), and the spawns the main
session may no longer make once its context passed the warning.

A generation is the run's events since its latest session start
('generation'). Once a generation is warned ('ContextWarned'), the main
session drains: its own spawns are refused ('spawnRefusal'), its running
agents finish. Drained, it is asked once for its handover ('RelayNudge'),
then cleared ('RelayClear'), with a handover or without one: the run's facts
are the handover. Subagents are never warned here, refused nor cleared. A
run that is over takes none of it: its hooks are silent, its relay idle.
-}
module State.Protocol.Relay (
    Relay (..),
    Drain (..),
    relayOf,
    warningOf,
    spawnRefusalOf,
    relay,
    drainOf,
    relayLine,
    clearPrompt,
    warning,
    spawnRefusal,
) where

import Data.Text (Text)
import State.Protocol.Binding (Key (..))
import State.Run.Event (
    Envelope,
    Event (ContextWarned, HandedOver, Nudged),
    RunId,
    runIdText,
 )
import State.Run.Fold (
    Pending (..),
    RunState (..),
    Waits (..),
    generation,
    over,
 )

-- | The relay of the run, replayed to this state from these lines.
relayOf :: RunState -> [Envelope] -> Relay
relayOf state logged
    | over state = RelayIdle
    | otherwise = relay state.run (drainOf state) (generation logged)

-- | The warning the context hook records for the main session in the run, if any.
warningOf :: RunState -> [Envelope] -> Maybe Event
warningOf state logged
    | over state = Nothing
    | otherwise = warning (generation logged)

-- | Why the run refuses the caller's spawn, if it does.
spawnRefusalOf :: Key -> RunState -> [Envelope] -> Maybe Text
spawnRefusalOf key state logged
    | over state = Nothing
    | otherwise = spawnRefusal key (generation logged)

-- | What the driver does at a turn's end: nothing, send the agent this text, or clear and send this prompt.
data Relay = RelayIdle | RelayNudge Text | RelayClear Text
    deriving stock (Eq, Show)

{- | Whether the main session may clear: 'Busy' while an agent it spawned is
at work or a question waits for its answer, as a clear would lose them.
-}
data Drain = Drained | Busy
    deriving stock (Eq, Show)

{- | The relay of a generation's events: idle until warned or while busy;
then a nudge, once, unless the agent handed over since the warning; then the clear.
-}
relay :: RunId -> Drain -> [Event] -> Relay
relay run drain events = case (since, drain) of
    (Nothing, _) -> RelayIdle
    (Just _, Busy) -> RelayIdle
    (Just after, Drained)
        | any handsOver after -> RelayClear (clearPrompt run)
        | otherwise -> RelayNudge nudgeText
  where
    since = case break isWarning events of
        (_, _ : after) -> Just after
        (_, []) -> Nothing
    -- A nudge already sent counts as a handover: the agent was asked once.
    handsOver event = not (null ([() | HandedOver _ <- [event]] <> [() | Nudged <- [event]]))

{- | What holds the clear back in this run: an open span, or a question
awaiting a ruling or an answer. A parked one waits for a later answer by
choice, so it holds nothing back: the next generation sees it pending.
-}
drainOf :: RunState -> Drain
drainOf state = case (state.workers, filter awaited state.pending) of
    ([], []) -> Drained
    _ -> Busy
  where
    awaited pending = case pending.waits of
        ForTriage -> True
        ForAnswer -> True
        ForLater _ -> False

-- | @state relay@'s line: @idle@, @nudge <text>@ or @clear <prompt>@.
relayLine :: Relay -> Text
relayLine = \case
    RelayIdle -> "idle\n"
    RelayNudge text -> "nudge " <> text <> "\n"
    RelayClear prompt -> "clear " <> prompt <> "\n"

-- | The prompt the next generation starts from: the run's facts, not the cleared conversation.
clearPrompt :: RunId -> Text
clearPrompt run = "Resume run " <> runIdText run <> ": run `state resume`, then `state next`."

nudgeText :: Text
nudgeText =
    "Context is past its warning and no agent is at work: hand the run over now. Run `"
        <> handoverCommand
        <> "`, then end your turn. The session then clears and resumes the run."

handoverCommand :: Text
handoverCommand =
    "state handover --reason context --summary \"<where the work stands>\" --next \"<the next step>\""

{- | The event the context hook records for the main session: a warning,
once a generation, so a hook firing again appends nothing.
-}
warning :: [Event] -> Maybe Event
warning events = if any isWarning events then Nothing else Just ContextWarned

{- | Why the caller may not spawn: the main session in a warned generation
lets its running agents finish, then hands over. A subagent spawns as ever.
-}
spawnRefusal :: Key -> [Event] -> Maybe Text
spawnRefusal key events = case (key, any isWarning events) of
    (Main, True) ->
        Just
            ( "state: context is past its warning, so this session spawns no more agents. Let the running agents finish, then run `"
                <> handoverCommand
                <> "`."
            )
    (Main, False) -> Nothing
    (AgentKey _, _) -> Nothing

isWarning :: Event -> Bool
isWarning event = not (null [() | ContextWarned <- [event]])
