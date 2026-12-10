{- | How a run's lead hands its run on to a fresh session when its context
fills (#649), decided from the run's log alone:

@
context warn limit   drain_started       handover mode: owed spawns, then researchers alone ('spawnRefusal')
no agent at work     handover            drain_finished, then the handover (@state handover@)
state relay          successor_launched, or relay_refused ('relay')
successor started    session_started, then predecessor_ended
context stop limit   hard_stop_crossed   past its hard stop: the lead hands over and relays now
@

Handover mode starts at the warn limit and may run past it: the hard stop
lies far beyond (@hooks/context.json@), and is no dead stop either. A lead
that reaches it is told again to hand over and run the launcher.

A drain lasts from a @drain_started@ to the next handover. Handover mode
('Mode') belongs to the session that drained and lasts until it ends: its
successor, or a session resumed by hand after a drain with no handover, is a
new session and leads until its own warn limit. While it drains, it still
spawns the agent of each task it recorded @spawning@ before ('owing'): the
drain waits on that task. A relay lets one successor
start per handover, and none once the run stopped (@state stop@, the kill
switch), finished, or started 'maxRestarts' successors: the user then
resumes by hand. The 10x runs at most 'maxChildLeads' child leads at once.
-}
module State.Protocol.Relay (
    Relay (..),
    relay,
    Ending (..),
    launchLine,
    endingCommand,
    relayLogged,
    predecessorEnded,
    origin,
    restarts,
    maxRestarts,
    Drain (..),
    AtWork (..),
    draining,
    Mode (..),
    Handing (..),
    modeOf,
    Owing (..),
    owing,
    spawnRefusal,
    spawnsInHandover,
    spawnHeldText,
    unadmittedText,
    drainRule,
    drainFix,
    handoverCommand,
    maxChildLeads,
    childLeadsAtWork,
    childLeadTasks,
    childLeadRoom,
    Limits (..),
    ContextLimits (..),
    limitsFor,
    Crossing (..),
    crossings,
    reached,
    crossedStep,
    crossingText,
    contextLine,
) where

import Data.Aeson (FromJSON (..), withObject, (.:))
import Data.Aeson.Types (Parser)
import Data.List (find, genericLength)
import Data.List.NonEmpty (NonEmpty, nonEmpty)
import Data.Map.Strict (Map)
import Data.Map.Strict qualified as Map
import Data.Maybe (fromMaybe, isJust, isNothing, listToMaybe)
import Data.Set qualified as Set
import Data.Text (Text)
import Numeric.Natural (Natural, minusNaturalMaybe)
import State.Artifact (AbsPath)
import State.Category.Flow (AgentRole (..))
import State.Protocol.Record (failedCommand, failedHandback, goneCommand)
import State.Role (leads)
import State.Run.Event (
    Envelope (..),
    Event (
        HandedOver,
        Restarted,
        SelfResumed,
        SessionStarted,
        SpanStarted,
        Spawning
    ),
    Session (..),
    SessionId,
    SpanStart (..),
    TaskId,
    TaskRef (..),
 )
import State.Run.Fold (RunState (..), Standing (..), Worker)
import State.Run.SelfResume (
    Launch (..),
    RelayRefusal (..),
    SelfResume (..),
    SpawnRefusal (..),
    Successor,
    Tokens (..),
 )
import State.Run.Strictness (Strictness)
import State.Run.Tier (tierChoice)
import State.Run.Work (Work (..))
import State.Show (tshow)

-- | What @state relay@ decides: a successor of this restart may start, it may not and why, or nothing waits to be relayed.
data Relay = Relay Natural | Refuse RelayRefusal | NothingToRelay
    deriving stock (Eq, Show)

{- | Whether an agent of the run is at work, and which: the 10x's child
leads, or a step's workers. A successor would lose them, so the lead waits
for them.
-}
data Drain = Drained | Busy (NonEmpty AtWork)
    deriving stock (Eq, Show)

-- | An agent of the run at work: a step's worker, or a child lead on its task.
data AtWork = WorkerAtWork Worker | ChildLeadAtWork TaskId
    deriving stock (Eq, Show)

{- | How a session that handed its run over ends: a launcher (@AGENT_RELAY@)
starts its successor session and ends this one, the user resumes a run they
started with its resume prompt (@/engineer resume <run>@), or the session
just ends and its caller resumes it (a spawned lead).
-}
data Ending = Launches Text | UserResumes Text | EndsByHand
    deriving stock (Eq, Show)

{- | The line that runs the launcher: @<launcher> <run> <restart> '<prompt>'@,
the prompt the successor starts with (@/engineer resume <run>@). The
launcher names the successor after the run and its restart, and asks
@state relay successor@ before it starts one. The prompt holds no quote.
-}
launchLine :: Text -> Text -> Natural -> Text -> Text
launchLine launcher run restart prompt =
    launcher <> " " <> run <> " " <> tshow restart <> " '" <> prompt <> "'"

-- | The successors a run may start, one per handover: the next handover asks the user.
maxRestarts :: Natural
maxRestarts = 50

-- | The child leads (engineers) a 10x runs at once.
maxChildLeads :: Natural
maxChildLeads = 10

-- | The child leads (the 10x's engineers) at work across the run's fan-outs.
childLeadsAtWork :: RunState -> Natural
childLeadsAtWork = genericLength . childLeadTasks

-- | The tasks of the child leads at work across the run's fan-outs.
childLeadTasks :: RunState -> [TaskId]
childLeadTasks state = [task | fan <- Map.elems state.fans, task <- Set.toList fan.atWork]

-- | How many more child leads may start now, under 'maxChildLeads'.
childLeadRoom :: RunState -> Natural
childLeadRoom state = maxChildLeads - min maxChildLeads (childLeadsAtWork state)

{- | The relay of a run that stands so, with its agents so, from its log: a
successor per handover not yet relayed, while the run goes on, no agent is
at work, and its restart, this handover's number, is at most 'maxRestarts'. The kill switch is
checked first, so a stopped run never relays.
-}
relay :: Standing -> Drain -> [Event] -> Relay
relay standing drain events = case (standing, unrelayed, drain) of
    (RunStopped _, _, _) -> Refuse StoppedRun
    (RunFinished, _, _) -> Refuse FinishedRun
    (RunActive, False, _) -> NothingToRelay
    (RunActive, True, _) | count > maxRestarts -> Refuse RestartCap
    (RunActive, True, Busy _) -> Refuse AgentsAtWork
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

{- | Where the run's lead was launched, its successor's directory: the
launch dir of the run's first @session_started@ that names one. Every
session's row names its own launch dir, and only the first counts, so a
resumed run keeps it: @origin (a <> b) = origin a <|> origin b@. That first
row is the bind at @state init@, a best-effort hook: when it is missed, a
later session's launch dir is the origin. A run whose harness names none has
no origin.
-}
origin :: [Event] -> Maybe AbsPath
origin events =
    listToMaybe
        [dir | SessionStarted session <- events, Just dir <- [session.launchDir]]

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
        HardStopCrossed _ -> Nothing
        DrainStarted _ -> Just Drain
        SpawnRefused _ _ -> Nothing
        DrainFinished -> Nothing
        SuccessorLaunched _ -> Just Launched
        RelayRefused why -> Just (RefusedRelay why)
        PredecessorEnded -> Just Ended

-- | The marks since the newest handover, newest first.
sinceHandover :: [Mark] -> [Mark]
sinceHandover = takeWhile (/= Handed)

{- | Where the caller's session stands in a self-resume: it leads, it drains
for its handover, or it handed the run over and has yet to end. The last two
are handover mode: the session that crossed its warn limit stays in it
until it ends, so it starts no big work after its handover either. Any
other session leads.
-}
data Mode = Leads | HandsOver Handing
    deriving stock (Eq, Show)

-- | Where a session in handover mode stands: before its handover, or after it.
data Handing = Drains | HandedOn
    deriving stock (Eq, Show)

{- | The caller session's 'Mode', from the run's log (oldest first): once
it logged a @drain_started@ itself, draining until a handover follows its
newest one, then handed over. A caller with no session cannot be told from the one that
drained, so it knows only the run's drain.
-}
modeOf :: Maybe SessionId -> [Envelope] -> Mode
modeOf session logged = case session of
    Nothing
        | draining (map (.event) logged) -> HandsOver Drains
        | otherwise -> Leads
    Just own -> case break (drainedBy (Just own)) (reverse logged) of
        (_, []) -> Leads
        (since, _ : _)
            | any (handedOver . (.event)) since -> HandsOver HandedOn
            | otherwise -> HandsOver Drains
  where
    handedOver event = not (null [() | HandedOver _ <- [event]])

-- | The envelope is a @drain_started@ of this session; with none, of any.
drainedBy :: Maybe SessionId -> Envelope -> Bool
drainedBy session envelope =
    maybe True ((== envelope.session) . Just) session
        && not (null [() | SelfResumed (DrainStarted _) <- [envelope.event]])

{- | Whether the session's drain still owes a spawn, and to which tasks,
oldest first: a task recorded @spawning@ before the drain started waits on
the agent the lead sends it, and the drain waits on that task, so its spawn
is no new work.
-}
data Owing = Owes (NonEmpty TaskId) | OwesNone
    deriving stock (Eq, Show)

{- | The session's 'Owing', from the run's log (oldest first): each task
recorded @spawning@ before its newest @drain_started@ owes one spawn, and
each spawn of the lead that is no researcher's pays the oldest debt. The
hook asking about a spawn leaves out that spawn's own span. A @spawning@
since the drain is new work, so it owes none; a restart frees every task's
worker, so it clears them all. The spawn hook sees only a role, never the
task, so a spawn matches a record by count, not by task.
-}
owing :: Maybe SessionId -> [Envelope] -> Owing
owing session logged = maybe OwesNone Owes (nonEmpty (foldl' owe [] tallies))
  where
    drainAt =
        maybe 0 fst (listToMaybe (reverse (filter (drainedBy session . snd) indexed)))
    indexed = zip [0 :: Int ..] logged
    tallies =
        [ tally
        | (at, envelope) <- indexed
        , tally <- tallyOf (at < drainAt) envelope.event
        ]
    owe :: [TaskId] -> Tally -> [TaskId]
    owe owed = \case
        Records task -> owed <> [task]
        Pays -> drop 1 owed
        Clears -> []

-- | What an event does to a drain's debt of spawns ('owing').
data Tally = Records TaskId | Pays | Clears

{- | The event's 'Tally', before the drain or since it: a @spawning@ owes
only before it; a spawn the lead made itself (its span under no other)
pays, a researcher's apart.
-}
tallyOf :: Bool -> Event -> [Tally]
tallyOf beforeDrain event =
    [Records ref.task | beforeDrain, Spawning ref <- [event]]
        <> [ Pays
           | SpanStarted start <- [event]
           , isNothing start.parent
           , not (spawnsInHandover (Just start.role))
           ]
        <> [Clears | Restarted <- [event]]

{- | Why the lead may not spawn this role, in this mode, its drain owing so,
and with these child leads at work: in handover mode, any but a researcher,
unless the drain owes the spawn; no child lead past the cap.
-}
spawnRefusal ::
    Mode -> Owing -> Natural -> Maybe AgentRole -> Maybe SpawnRefusal
spawnRefusal mode owed leadsAtWork role = case mode of
    Leads -> capped
    HandsOver Drains -> case owed of
        Owes _ -> capped
        OwesNone -> held
    HandsOver HandedOn -> held
  where
    held = if spawnsInHandover role then capped else Just Draining
    capped
        | isJust (leads =<< role) && leadsAtWork >= maxChildLeads = Just AtCap
        | otherwise = Nothing

{- | Whether a lead in handover mode may spawn this role: a researcher may
find what the handover needs; every other role is new work a fresh session
would lose.
-}
spawnsInHandover :: Maybe AgentRole -> Bool
spawnsInHandover = (== Just (AgentRole "researcher"))

{- | Why a spawn is denied, and the fix, as the route hook tells the lead
in this mode, its session ending so: before its handover, drain and record
it; after it, the line that ends the session, as @state next@ names it. The
spawn hook tells a spawn its spawner run does not admit the same way.
-}
spawnHeldText :: Strictness -> Mode -> Ending -> SpawnRefusal -> Text
spawnHeldText strictness mode ending = \case
    Draining -> case mode of
        HandsOver HandedOn ->
            let (command, why) = endingCommand ending
             in "state: the lead handed its run over, its context past its handover limit: it starts no new work\nfix: run `"
                    <> command
                    <> "` in Bash, as written: "
                    <> why
        HandsOver Drains -> drainingText
        -- 'spawnRefusal' holds no spawn as draining while the session leads.
        Leads -> drainingText
    AtCap ->
        "state: "
            <> tshow maxChildLeads
            <> " child leads are at work, the most at once\nfix: wait for one to hand back, then spawn"
    SpawnerOnly -> spawnerOnlyText
    NotReady -> notReadyText
  where
    drainingText =
        "state: the lead hands its run over, its context past its handover limit: "
            <> drainRule
            <> "\nfix: "
            <> drainFix strictness

{- | Why the spawn hook denies a spawn its spawner run does not admit
("State.Protocol.Ready"'s @admit@), and the fix: none for a relay's
refusal, which the route hook tells.
-}
unadmittedText :: SpawnRefusal -> Maybe Text
unadmittedText = \case
    Draining -> Nothing
    AtCap -> Nothing
    SpawnerOnly -> Just spawnerOnlyText
    NotReady -> Just notReadyText

spawnerOnlyText :: Text
spawnerOnlyText =
    "state: this run's spawns are started by its spawner tool alone: a spawn call of your own is denied\nfix: run `state next`: each SPAWN line names the tool that starts it"

notReadyText :: Text
notReadyText =
    "state: the run's ready list holds no such spawn now: not its role, not what its brief assigns, or one past how many may start\nfix: run `state next --json` and start only the spawns it lists"

{- | What a lead that drains may spawn, as every drain text says it: the
spawns its drain owes ('owing'), then a researcher alone. A text that only
forbade new work read as forbidding the owed spawn too, so a lead never made
it and the drain waited on it forever (#669). Once handed over, the lead
spawns a researcher alone, so its texts keep their own words.
-}
drainRule :: Text
drainRule =
    "spawn what is already recorded as owed (each task recorded spawning), then nothing new but a researcher"

{- | How a lead in handover mode ends its drain: its successor session takes
on the work it holds back. An agent that ended with no hand-back no hook
saw is released as the run's strictness says ('failedHandback'), or the
drain never ends.
-}
drainFix :: Strictness -> Text
drainFix strictness =
    "let the agents at work hand back, run "
        <> quotedHandover
        <> " unless it is recorded, then run what `state next` prints: it ends this session. Release an agent that ended with no hand-back: a worker with `"
        <> failedHandback strictness (failedCommand "state handback <role>")
        <> "`, a child lead with `"
        <> goneCommand "<child run>"
        <> "`"

{- | The command that ends a session that handed its run over, and what
running it means: the launch line, else @state show@ and who resumes.
-}
endingCommand :: Ending -> (Text, Text)
endingCommand = \case
    Launches line ->
        ( line
        , "the handover is recorded: this starts the successor session, which takes the run on, then ends this one"
        )
    UserResumes prompt ->
        ( "state show"
        , "the handover is recorded: end this session and tell the user to resume the run in a fresh one with `"
            <> prompt
            <> "`"
        )
    EndsByHand ->
        ( "state show"
        , "the handover is recorded: end this session, a fresh one takes the run on"
        )

-- | The command a lead in handover mode records its handover with.
handoverCommand :: Text
handoverCommand =
    "state handover --reason context --summary \"<where the work stands>\" --next \"<the next step>\""

quotedHandover :: Text
quotedHandover = "`" <> handoverCommand <> "`"

-- | A caller's context limits: hand over from the warn limit, a hard stop past it.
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

-- | A limit a lead's context crossed: the warn limit, or the hard stop.
data Crossing = WarnCrossed | StopCrossed
    deriving stock (Eq, Show, Enum, Bounded)

{- | The limits a context is at or past, in order: none below the warn
limit. A hook reads no log below it.
-}
reached :: Limits -> Tokens -> [Crossing]
reached limits tokens =
    [WarnCrossed | tokens >= limits.warn] <> [StopCrossed | tokens >= limits.stop]

{- | The limits a session's context is at or past whose crossing it has not
logged yet, from the run's log: each logged once per session. Level, not
edge, triggered: a call the hook read stale or never saw (a failed tool
runs no after-tool hook) leaves the crossing to the next call past it.
A successor session logs its own.
-}
crossings :: Limits -> Tokens -> Maybe SessionId -> [Envelope] -> [Crossing]
crossings limits tokens session logged =
    filter (`notElem` loggedBefore) (reached limits tokens)
  where
    loggedBefore =
        [ crossing
        | envelope <- logged
        , envelope.session == session
        , SelfResumed step <- [envelope.event]
        , Just crossing <- [crossingOf step]
        ]

-- | The crossing a self-resume step logs, if it logs one ('crossedStep').
crossingOf :: SelfResume -> Maybe Crossing
crossingOf = \case
    DrainStarted _ -> Just WarnCrossed
    HardStopCrossed _ -> Just StopCrossed
    SpawnRefused _ _ -> Nothing
    DrainFinished -> Nothing
    SuccessorLaunched _ -> Nothing
    RelayRefused _ -> Nothing
    PredecessorEnded -> Nothing

-- | What a crossing tells the lead.
crossingText :: Crossing -> Text
crossingText = \case
    WarnCrossed ->
        "state: context past its handover limit: handover mode, the run drains for its handover: "
            <> drainRule
            <> "; let the agents at work hand back and record them, `state note "
            <> tierChoice
            <> "` what a fresh session needs, then run "
            <> quotedHandover
            <> " and the line `state next` names: a successor session takes the run on\n"
    StopCrossed ->
        "state: context past its hard stop: hand over now, never stop dead. Once no agent is at work run "
            <> quotedHandover
            <> " unless it is recorded, then the line `state next` names: it starts the successor session and ends this one\n"

{- | A lead's context against its limits, as it sees it under a @state@ call.
Below the handover (warn) limit, the room left to it:
@context 77k · handover 300k · room 223k@. From the limit on, where 'reached'
starts the drain, the drain and the hard stop instead:
@context 312k · draining · hard stop 600k@.

Each in whole k (1000 tokens), floored as the context guard shows it, so
context and room add up to the handover. The limits are whole k, as
@hooks/context.json@ sets them, so room below the limit is at least 1k.
-}
contextLine :: Limits -> Tokens -> Text
contextLine limits context
    | WarnCrossed `notElem` reached limits context
    , -- Below the limit the context's k is at most the limit's: always Just.
      Just room <- kilo limits.warn `minusNaturalMaybe` kilo context =
        "context "
            <> k context
            <> " · handover "
            <> k limits.warn
            <> " · room "
            <> tshow room
            <> "k\n"
    | otherwise =
        "context " <> k context <> " · draining · hard stop " <> k limits.stop <> "\n"
  where
    k tokens = tshow (kilo tokens) <> "k"
    kilo (Tokens count) = count `div` 1000

-- | The step a crossing at this size logs: the warn limit starts the drain.
crossedStep :: Tokens -> Crossing -> SelfResume
crossedStep tokens = \case
    WarnCrossed -> DrainStarted tokens
    StopCrossed -> HardStopCrossed tokens
