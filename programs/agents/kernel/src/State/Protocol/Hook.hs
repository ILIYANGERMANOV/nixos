{- | The hooks that keep a run's record as the agents work, without the model
remembering to (#360's hooks contract): the neutral hook event in
(programs/agents/hooks/agent_hook.py), what the run is asked, and the reply out.

@
resume    sessionStart          records session_started, and restarted for a fresh or resumed session; context: show and next
spawn     beforeTool delegate   records span_started, and a slice's worker sent when its brief names the slice; to the lead, context: next, and a warning off the advice
                                denies, in a spawner's run, a spawn its ready list does not admit, recording spawn_refused
handback  beforeTool handback   records span_ended and a worker's hand-back, an implementer's for the slice its span's brief names; context: what it recorded
bind      afterTool shell       binds the agent to the run its @state init@ started or resumed; records session_started when another session bound it last
          afterTool delegate    links a subagent to its span, binds a worker to its spawner's run; records a hand-back or stop it made first
route     beforeTool shell      denies a @state@ command aimed at another run than the agent's
                                denies one of a session whose run another session took over since
          beforeTool edit,      denies an unbound lead's write: an edit, a commit, a push, a PR
          write, delegate       opened or merged, a spawn
begin     agentStart            context: how a spawned lead begins, or a worker's brief
          promptExpansion       context: how a typed lead skill begins; marks the agent a lead
          beforeTool skill      context: how a called lead skill begins; marks the agent a lead
stop      agentStop             records span_ended with no hand-back, and a child run's agent ended so, its children absent from those running too;
                                its watchdog waits as watchdog_wait in the runs the session is bound to
          afterTool stopAgent   records the stopped agent's span and child run ended so, and its slice's worker stopped
          agentError            records agent_error in the runs the session is bound to, and a subagent's span and child run ended as at its stop
          sessionEnded          records session_ended in the runs the session is bound to
context   afterTool             records drain_started and hard_stop_crossed as a lead's context crosses its limits
@

Each finds the caller's run through its binding ("State.Protocol.Binding"),
and its reply names the run it acted on; @begin@ reads no run, and @stop@
says nothing at an agent's stop, as any context there keeps the agent going.

@route@ denies a @state@ call at another run than the one the agent is
bound to, a lead's write before its run exists, and a lead's spawn its run
holds ("State.Protocol.Relay"). @spawn@ denies, in a run whose spawner starts
its spawns, a lead's spawn the ready list does not admit
("State.Protocol.Ready"'s @admit@): it decides and logs that in one write, so
two starts of one slot never both pass. None rewrites a call:
what a hook says is context, a refusal or an error too (fail open and tell);
auto mode denies a call a hook rewrote. Only the lead steers: a subagent's
spawn or question is ignored, but a hand-back, which only a subagent makes. A child run's hand-back is its own
@state@'s to record in its parent's run, so the hook leaves it be.
-}
module State.Protocol.Hook (
    HookName (..),
    hookName,
    hookPurpose,
    HookEvent (..),
    Call (..),
    Caller (..),
    callOf,
    ToolCallId (..),
    Origin (..),
    Spawn (..),
    Agent (..),
    Tool (..),
    StartSource (..),
    Opened (..),
    sessionOf,
    initSession,
    Claim (..),
    latestClaim,
    awaitsTakeOver,
    parseHookEvent,
    Job (..),
    Want (..),
    Called (..),
    Bind (..),
    Begin (..),
    End (..),
    LeadSkill (..),
    Typed (..),
    typedOf,
    leadSkill,
    leadSkillName,
    flowSkill,
    Gate (..),
    wants,
    keyOf,
    Delivery (..),
    delivery,
    aboutRun,
    aboutKnown,
    silent,
    offAdvice,
    followedAt,
    spawnedBeside,
    tracked,
    atWork,
    spawnedAt,
    opensChild,
    hookSources,
    spanStartedSource,
    spanEndedSource,
    spanReplacedSource,
    sliceSentSource,
    selfResumeSource,
    observedSource,
    handbackRefusedSource,
    sliceStoppedSource,
    spanOfCall,
    spanStartOf,
    trackedRole,
    restartOf,
    drainOf,
    loggedAlready,
    Reply (..),
    replyOf,
    toldOf,
    encodeReply,
) where

import Control.Monad (guard)
import Data.Aeson (
    Object,
    Value (..),
    eitherDecode,
    encode,
    object,
    withObject,
    (.:),
    (.:?),
    (.=),
 )
import Data.Aeson.Key qualified as Key
import Data.Aeson.KeyMap qualified as KeyMap
import Data.Aeson.Types (Parser, parseEither)
import Data.ByteString.Lazy qualified as LBS
import Data.Foldable qualified as Foldable
import Data.List (find)
import Data.List.NonEmpty (NonEmpty, nonEmpty, toList)
import Data.Maybe (fromMaybe, isJust, listToMaybe)
import Data.Set qualified as Set
import Data.Text (Text)
import Data.Text qualified as Text
import GHC.Records (HasField (..))
import Numeric.Natural (Natural)
import State.Artifact (AbsPath, absPath)
import State.Category.Flow (ScopePath)
import State.Category.Graph (
    Edge (..),
    Metered (..),
    Node (..),
    OpenGraph (..),
    Place (..),
    outOf,
 )
import State.Category.Step (
    Sing,
    SomeOutcome (..),
    SomeStep (..),
    StateName,
    stepName,
 )
import State.FlowName (LedFlow (..))
import State.Protocol.Advice (Readiness (..), pickInto)
import State.Protocol.Binding (
    AgentId (..),
    Key (..),
    Slot,
    SpanLink,
    bindingIn,
 )
import State.Protocol.Relay (AtWork (..), Drain (..), childLeadTasks)
import State.Role (drawnOutcomes, leads)
import State.Run.Codec (
    ijsonNatural,
    modelOf,
    responseModelOf,
    usageOf,
    watchdogWaitOf,
 )
import State.Run.Event (
    AgentRole (..),
    Branch,
    Checkout,
    DraftPr (..),
    Envelope (..),
    Event (HandedOver, Restarted, SessionStarted, Took),
    Harness,
    Model (..),
    Provider (..),
    Response (..),
    RunId,
    Session (..),
    SessionId,
    Source (..),
    SpanId (..),
    SpanStart (..),
    Verbatim,
    namedModel,
    noTokens,
    parseHarness,
    parseSessionId,
    parseVerbatim,
    roleText,
    runIdText,
    tookEvent,
    tookIn,
 )
import State.Run.Fold (
    Open (..),
    RunState (..),
    Worker (..),
    forks,
    leadsChildRuns,
    ledger,
    over,
    unvoided,
 )
import State.Run.Id (digestOf)
import State.Run.Observation (
    ErrorKind,
    Observation,
    SessionEndReason,
    WatchdogWait,
    errorKindText,
    observationLine,
    observationType,
    sessionEndReasonText,
 )
import State.Run.SelfResume (SelfResume, Tokens (..), selfResumeType)
import State.Run.Trigger (StartSource (..), Trigger (..), startSourceName)
import State.Run.Work (Kind (..))
import State.Run.Work.Slice qualified as Slice
import State.Step.Build (Outcome (DraftDone))
import State.Step.Build qualified as Build
import State.Step.Catalog (AnyOutcome (..), AnyStep (..), Layer (..))
import State.Step.Fan qualified as Fan
import State.Step.Gather qualified as Gather
import State.Step.Ticket qualified as Ticket
import State.Table (Steps, agentRoles, checker, familyOf, stepsRunBy)
import System.FilePath (normalise, (</>))

data HookName
    = ResumeHook
    | SpawnHook
    | HandbackHook
    | BindHook
    | RouteHook
    | BeginHook
    | StopHook
    | ContextHook
    deriving stock (Eq, Show, Enum, Bounded)

-- | As @kernel/hooks.nix@ names them on the command line.
hookName :: HookName -> Text
hookName = \case
    ResumeHook -> "resume"
    SpawnHook -> "spawn"
    HandbackHook -> "handback"
    BindHook -> "bind"
    RouteHook -> "route"
    BeginHook -> "begin"
    StopHook -> "stop"
    ContextHook -> "context"

-- | What the hook does, as @state-hook --help@ lists it.
hookPurpose :: HookName -> Text
hookPurpose = \case
    ResumeHook -> "At session start: prints the run and its next action"
    SpawnHook -> "Before a delegate: next, and a warning off the advice"
    HandbackHook -> "Before a hand-back: records it, printing the record"
    BindHook -> "After a shell or delegate: binds the agent to its run"
    RouteHook -> "Denies a state call off its run, a write before init"
    BeginHook -> "At a spawn or a lead skill: how its work begins"
    StopHook -> "At a stop, error or session end: records what ended"
    ContextHook ->
        "After a tool: shows a lead its context under a state call, records it past its limits"

{- | One event of the neutral contract. @history@ and @context@ are required,
never read. A tool's call carries the harness's id of it, when it gives one; a
hand-back and a stop what the agent's own requests got back.
-}
data HookEvent
    = SessionStart Call Opened
    | {- | The tool's call, its input, a spawn's model and its provider
      ('spawnModel'), what a hand-back's requests got back (none reported
      for any other tool), and who made the call.
      -}
      BeforeTool Call Tool (Maybe ToolCallId) Object (Maybe Model) Response Origin
    | {- | The tool's call, its input, its output as the client gave it, and
      the context the agent's newest model call sent, when the client knows it.
      -}
      AfterTool Call Tool (Maybe ToolCallId) Object Value (Maybe Tokens)
    | -- | A subagent starts, before its first turn.
      AgentStart Call
    | {- | A typed @/name@ expanded to its skill or command, by that name, and
      the words typed after it, verbatim: none when the harness gives none, or
      they are not the person's own.
      -}
      PromptExpansion Call Text (Maybe Text)
    | {- | The caller stops, and the agents still running in its session: its
      own id is among them when it is a subagent, so it is never read for it.
      What its own requests got back, and its closing message, when
      it left one: no hand-back, but what the lead may pipe in. Last, the
      harness's watchdog waits in its last turn, oldest first.
      -}
      AgentStop Call [AgentId] Response (Maybe Text) [WatchdogWait]
    | {- | The caller's request failed for good, of this kind, with the
      harness's error text: it stops with no hand-back, and no 'AgentStop'
      follows.
      -}
      AgentError Call ErrorKind Text
    | {- | The caller's session ended, and why, with the most context one of
      its main agent's requests sent, when the harness reports it.
      -}
      SessionEnded Call SessionEndReason (Maybe Natural)
    deriving stock (Eq, Show)

{- | A hook's caller; a hook naming an empty session names none. The harness
running the session, the session's transcript and the directory it was
launched in, each when the harness names one.
-}
data Call = Call
    { session :: Maybe SessionId
    , cwd :: FilePath
    , caller :: Caller
    , harness :: Harness
    , transcript :: Maybe AbsPath
    , launchDir :: Maybe AbsPath
    }
    deriving stock (Eq, Show)

{- | Who makes a hook's call: the lead's root session, by the role it was
started as (@claude --agent review-lead@, the wire's @lead_role@) if any, or
a spawned subagent. One field, so no subagent names a lead's role.
-}
data Caller = Root (Maybe AgentRole) | SpawnedAgent Agent
    deriving stock (Eq, Show)

-- | The subagent making the call; the lead is none.
instance HasField "agent" Call (Maybe Agent) where
    getField call = case call.caller of
        Root _ -> Nothing
        SpawnedAgent agent -> Just agent

callOf :: HookEvent -> Call
callOf = \case
    SessionStart call _ -> call
    BeforeTool call _ _ _ _ _ _ -> call
    AfterTool call _ _ _ _ _ -> call
    AgentStart call -> call
    PromptExpansion call _ _ -> call
    AgentStop call _ _ _ _ -> call
    AgentError call _ _ -> call
    SessionEnded call _ _ -> call

{- | The harness's id of one tool call (OpenTelemetry's
@gen_ai.tool.call.id@): a spawn's before and after events share it.
-}
newtype ToolCallId = ToolCallId Text
    deriving stock (Eq, Show)

{- | Who made a tool's call, as the wire's @origin@ names it: the agent
itself (@agent@, the wire's default), or the harness's spawner tool
(@spawner@), which starts a run's spawns for its lead. Only the harness sets
it, in no field of the call's input, so no agent can claim the spawner's.
-}
data Origin = ByAgentCall | BySpawnerTool
    deriving stock (Eq, Show, Enum, Bounded)

-- | As the wire spells it.
originName :: Origin -> Text
originName = \case
    ByAgentCall -> "agent"
    BySpawnerTool -> "spawner"

-- | The subagent making the call; the lead is none. Either field is absent when its agent gives none.
data Agent = Agent {agentId :: Maybe AgentId, role :: Maybe AgentRole}
    deriving stock (Eq, Show)

-- | @vocabulary.json@'s tools, in its order.
data Tool
    = Shell
    | Read
    | Edit
    | Write
    | Delegate
    | HandbackTool
    | Web
    | Skill
    | StopAgent
    | Other
    deriving stock (Eq, Show, Enum, Bounded)

-- | What a session start tells beside its caller: why it started, and the model it asked for.
data Opened = Opened {source :: StartSource, model :: Maybe Model}
    deriving stock (Eq, Show)

-- | The session as its run keeps it ('SessionStarted').
sessionOf :: Call -> Opened -> Session
sessionOf call opened =
    Session
        { harness = call.harness
        , transcript = call.transcript
        , launchDir = call.launchDir
        , trigger = ByHarness opened.source
        , model = opened.model
        }

{- | The session a bind by @state init@ starts on its run: the caller's, by
its own facts and the model its session started with, unless the caller
names no session or the run's latest bind is the caller's already
('latestClaim'). A bind after another session's takes the run over from it,
so it is logged again.
-}
initSession ::
    (Foldable t) => Call -> Maybe Model -> t Envelope -> Maybe Session
initSession call model logged = case call.session of
    Just session
        | ((.session) <$> latestClaim logged) /= Just session ->
            Just
                Session
                    { harness = call.harness
                    , transcript = call.transcript
                    , launchDir = call.launchDir
                    , trigger = ByInit
                    , model
                    }
    _ -> Nothing

{- | A bind of a session to the run ('initSession'): the session, and the
seq that logged it. A session that only started in the run's worktree,
unbound, claims nothing.
-}
data Claim = Claim {session :: SessionId, seq :: Natural}
    deriving stock (Eq, Show)

-- | The run's latest bind: the session that leads the run now, if any did bind.
latestClaim :: (Foldable t) => t Envelope -> Maybe Claim
latestClaim logged =
    listToMaybe
        ( reverse
            [ Claim session envelope.seq
            | envelope <- Foldable.toList logged
            , SessionStarted started <- [envelope.event]
            , isBind started.trigger
            , Just session <- [envelope.session]
            ]
        )
  where
    isBind = \case
        ByInit -> True
        ByHarness _ -> False

{- | Whether the caller must take the run over before it drives it: the
session that bound the run last handed it over since, so the run waits for
a successor's own @state init --resume@, which logs the restart that tells
the advice its agents are gone. Its predecessor and a caller of no known
session are never held: a missed hook or env never blocks.
-}
awaitsTakeOver :: (Foldable t) => Maybe SessionId -> t Envelope -> Bool
awaitsTakeOver caller logged = case (caller, latestClaim logged) of
    (Just session, Just claim) ->
        session /= claim.session
            && or
                [ envelope.seq > claim.seq
                | envelope <- Foldable.toList logged
                , HandedOver _ <- [envelope.event]
                ]
    (Just _, Nothing) -> False
    (Nothing, _) -> False

-- | The event on stdin; an unknown event, tool or source is an error, as in @agent_hook.py@.
parseHookEvent :: LBS.ByteString -> Either Text HookEvent
parseHookEvent input = either (Left . Text.pack) Right $ do
    value <- eitherDecode input
    flip parseEither value $ withObject "hook event" $ \o -> do
        call <-
            Call . parseSessionId
                <$> o .: "session"
                <*> o .: "cwd"
                <*> (callerOf =<< ((,) <$> o .: "agent" <*> o .: "lead_role"))
                <*> (o .: "harness" >>= harnessOf)
                <*> (o .: "transcript_path" >>= traverse (absolute "transcript_path"))
                <*> (o .: "launch_dir" >>= traverse (absolute "launch_dir"))
        (o .: "event" :: Parser Text) >>= \case
            "sessionStart" ->
                SessionStart call
                    <$> ( Opened
                            <$> (o .: "source" >>= named "source" startSourceName)
                            -- The key is required, as @agent_hook.py@ sends it; null is none.
                            <*> ((o .: "request_model" :: Parser (Maybe Text)) *> modelOf o)
                        )
            "beforeTool" -> do
                _ <- o .: "history" :: Parser [Text]
                toolInput <- o .: "input"
                BeforeTool call
                    <$> tool o
                    <*> toolCall o
                    <*> pure toolInput
                    <*> spawnModel o toolInput
                    <*> response o
                    -- Left out or null is the agent's own, as @agent_hook.py@ reads it.
                    <*> (o .:? "origin" >>= maybe (pure ByAgentCall) (named "origin" originName))
            "afterTool" ->
                AfterTool call
                    <$> tool o
                    <*> toolCall o
                    <*> o .: "input"
                    <*> o .: "output"
                    <*> (o .: "context" >>= traverse (withObject "context" contextSize))
            "agentStart" -> pure (AgentStart call)
            "promptExpansion" -> PromptExpansion call <$> o .: "skill" <*> o .: "args"
            "agentStop" ->
                AgentStop call . map AgentId
                    <$> o .: "running"
                    <*> response o
                    <*> o .: "final_message"
                    <*> (o .: "waits" >>= traverse (withObject "watchdog wait" watchdogWaitOf))
            "agentError" ->
                AgentError call
                    <$> (o .: "error_type" >>= named "error_type" errorKindText)
                    <*> o .: "detail"
            "sessionEnded" ->
                SessionEnded call
                    <$> (o .: "reason" >>= named "reason" sessionEndReasonText)
                    <*> (o .: "context_peak_tokens" >>= traverse ijsonNatural)
            other ->
                fail
                    ( "no event "
                        <> Text.unpack other
                        <> ": sessionStart, beforeTool, afterTool, agentStart, promptExpansion, agentStop, agentError or sessionEnded"
                    )
  where
    tool o = o .: "tool" >>= named "tool" toolName
    contextSize c = Tokens <$> c .: "tokens"
    toolCall o = fmap ToolCallId <$> o .: "call"
    -- A usage left out, or a count left out of it, is not reported, never 0.
    response o =
        Response
            <$> (o .: "usage" >>= maybe (pure noTokens) (withObject "usage" usageOf))
            <*> responseModelOf o
    -- Both keys are required, as @agent_hook.py@ sends them; null is none.
    callerOf = \case
        (Null, role) -> pure (Root (AgentRole <$> role))
        (value, Nothing) ->
            withObject
                "agent"
                ( \a ->
                    SpawnedAgent
                        <$> (Agent . fmap AgentId <$> a .: "id" <*> (fmap AgentRole <$> a .: "role"))
                )
                value
        (_, Just _) -> fail "lead_role names the lead's role: a subagent's event names none"
    harnessOf raw = maybe (fail "no harness: empty") pure (parseHarness raw)
    -- Not absolute is no path the contract allows: refused, as an unknown source is.
    absolute key raw =
        maybe
            (fail ("no absolute normalised " <> key <> " " <> raw))
            pure
            (absPath raw)
    named :: (Enum a, Bounded a) => String -> (a -> Text) -> Text -> Parser a
    named what name raw =
        maybe
            (fail ("no " <> what <> " " <> Text.unpack raw))
            pure
            (lookup raw [(name x, x) | x <- [minBound .. maxBound]])

{- | A beforeTool's spawn model: its @input.model@, and its @provider_name@,
a key left out or @null@ none. A provider with no model is refused
('namedModel'), as @agent_hook.py@'s @parse_spawn_provider@ does.
-}
spawnModel :: Object -> Object -> Parser (Maybe Model)
spawnModel o input = do
    provider <- o .:? "provider_name"
    case namedModel (textAt "model" input) (Provider <$> provider) of
        Right model -> pure model
        Left (Provider alone) ->
            fail ("provider_name " <> Text.unpack alone <> " names no input.model")

toolName :: Tool -> Text
toolName = \case
    Shell -> "shell"
    Read -> "read"
    Edit -> "edit"
    Write -> "write"
    Delegate -> "delegate"
    HandbackTool -> "handback"
    Web -> "web"
    Skill -> "skill"
    StopAgent -> "stopAgent"
    Other -> "other"

{- | What a hook does: ask the caller's run, bind an agent to its run, route
a call to the agent's run, or tell how work begins.
-}
data Job = Asks Want | Binds Bind | Routes Gate | Begins Begin | Ends End
    deriving stock (Eq, Show)

{- | A call @route@ weighs: a shell command (its text), or a write no run may
miss. An edit or write carries its file, joined to the caller's directory
when relative; 'Nothing' when its input names none.
-}
data Gate
    = RunsShell Text
    | Edits (Maybe FilePath)
    | Writes (Maybe FilePath)
    | -- | A spawn, of the role its input names, if any, by its call, if named.
      Spawns (Maybe AgentRole) (Maybe ToolCallId)
    deriving stock (Eq, Show)

-- | What a hook asks of the worktree's run.
data Want
    = -- | Why the session started.
      ResumeRun Opened
    | {- | The role the lead spawns, when its input names one, the span it
      starts, when its call makes one, and who made the call.
      -}
      SpawnRole (Maybe AgentRole) (Maybe Spawn) Origin
    | -- | A subagent's spawn: only the span it starts.
      StartsSpan Spawn
    | {- | A step runner's hand-back ('trackedRole'): its message, who sent it,
      its role, and what its own requests got back.
      -}
      HandedBack Text Agent AgentRole Response
    | -- | Any other subagent's hand-back, its message and what its requests got back: only its span ends.
      SpanHandback Text Response
    | {- | A lead's context after a tool's call ran, and what it ran: the run
      records the limits it crossed, and the lead sees its context.
      -}
      ContextGrew (Maybe ToolCallId) Called Tokens
    deriving stock (Eq, Show)

{- | What a tool's call ran: a shell call's command, a read's file, else
only its tool.
-}
data Called = CalledShell Text | CalledRead AbsPath | CalledTool Tool
    deriving stock (Eq, Show)

{- | A subagent spawned, as its spawn call names it: the call, its role, its
brief in full, and the model it asks for, if any.
-}
data Spawn = Spawn
    { toolCall :: ToolCallId
    , role :: AgentRole
    , brief :: Text
    , model :: Maybe Model
    }
    deriving stock (Eq, Show)

data Bind
    = -- | The caller to the run its @state init@ printed.
      BindSelf RunId
    | {- | A subagent the caller spawned, by its agent id: linked to the span
      its spawn call started, and, a flow role's worker, by its role, bound to
      the caller's run.
      -}
      BindSpawned AgentId (Maybe ToolCallId) (Maybe AgentRole)
    deriving stock (Eq, Show)

-- | Whose work begins, and where its text goes.
data Begin
    = -- | A spawned lead (an engineer, a 10x), which leads a run of its own.
      SpawnedLead
    | -- | A spawned step runner.
      SpawnedWorker AgentRole
    | -- | A lead skill typed as @/name@, and what its words ask: context beside the prompt.
      TypedSkill LeadSkill (Maybe Typed)
    | -- | A lead skill the agent called: context beside the call.
      CalledSkill LeadSkill
    deriving stock (Eq, Show)

{- | What ends with an agent: its span, and the child run it leads, if it
handed nothing back ("State.Cli.Shell"'s @agentEnded@).
-}
data End
    = {- | The caller stopped, by its key (the lead's is 'Main'), and the agents
      still running: its children absent from them ended too. What its own
      requests got back, and its closing message, if any: a subagent's span
      ends on it; the lead has no span. The watchdog's waits in its last turn.
      -}
      Stops Key [AgentId] Response (Maybe Text) [WatchdogWait]
    | -- | The caller stopped this agent.
      StopsAgent AgentId
    | {- | The caller, by its key, failed for good, of this kind, with this
      text: it stopped with no hand-back.
      -}
      Fails Key ErrorKind Text
    | -- | The caller's session ended, and why, with its main agent's context peak.
      EndsSession SessionEndReason (Maybe Natural)
    deriving stock (Eq, Show)

{- | What the hook asks of the run, 'Nothing' when it has nothing to do: a
subagent's spawn or question, or a hand-back the run does not follow (a
reviewer's goes to its review-lead). A hook at an event it is not declared on
is an error.
-}
wants :: Steps -> HookName -> HookEvent -> Either Text (Maybe Job)
wants steps hook event = case hook of
    ResumeHook -> case event of
        SessionStart call opened -> Right (lead call (ResumeRun opened))
        BeforeTool {} -> undeclared
        AfterTool {} -> undeclared
        AgentStart _ -> undeclared
        PromptExpansion {} -> undeclared
        AgentStop {} -> undeclared
        AgentError {} -> undeclared
        SessionEnded {} -> undeclared
    -- Every spawn in a run starts a span; only the lead's is a step of its flow.
    SpawnHook -> case event of
        BeforeTool call _ toolCall input model _ origin ->
            Right $ case lead call (SpawnRole role spawn origin) of
                Just job -> Just job
                Nothing -> Asks . StartsSpan <$> spawn
          where
            role = AgentRole <$> textAt "subagent_type" input
            spawn =
                Spawn
                    <$> toolCall
                    <*> role
                    <*> textAt "prompt" input
                    <*> pure model
        SessionStart {} -> undeclared
        AfterTool {} -> undeclared
        AgentStart _ -> undeclared
        PromptExpansion {} -> undeclared
        AgentStop {} -> undeclared
        AgentError {} -> undeclared
        SessionEnded {} -> undeclared
    -- Every subagent's hand-back ends its span; a step runner's is also its run's ('trackedRole').
    HandbackHook -> case event of
        BeforeTool call _ _ input _ response _ -> Right $ case (call.agent, textAt "message" input) of
            (Just agent, Just message) -> Just . Asks $ case trackedRole steps agent of
                Just role -> HandedBack message agent role response
                Nothing -> SpanHandback message response
            _ -> Nothing
        SessionStart {} -> undeclared
        AfterTool {} -> undeclared
        AgentStart _ -> undeclared
        PromptExpansion {} -> undeclared
        AgentStop {} -> undeclared
        AgentError {} -> undeclared
        SessionEnded {} -> undeclared
    BindHook -> case event of
        AfterTool _ tool toolCall input output _ -> Right (Binds <$> bindOf steps tool toolCall input output)
        SessionStart {} -> undeclared
        BeforeTool {} -> undeclared
        AgentStart _ -> undeclared
        PromptExpansion {} -> undeclared
        AgentStop {} -> undeclared
        AgentError {} -> undeclared
        SessionEnded {} -> undeclared
    RouteHook -> case event of
        BeforeTool call tool toolCall input _ _ _ ->
            Right $
                Routes <$> case tool of
                    Shell -> RunsShell <$> textAt "command" input
                    Edit -> Just (Edits (fileOf call input))
                    Write -> Just (Writes (fileOf call input))
                    Delegate -> Just (Spawns (AgentRole <$> textAt "subagent_type" input) toolCall)
                    Read -> Nothing
                    HandbackTool -> Nothing
                    Web -> Nothing
                    Skill -> Nothing
                    StopAgent -> Nothing
                    Other -> Nothing
        SessionStart {} -> undeclared
        AfterTool {} -> undeclared
        AgentStart _ -> undeclared
        PromptExpansion {} -> undeclared
        AgentStop {} -> undeclared
        AgentError {} -> undeclared
        SessionEnded {} -> undeclared
    BeginHook -> case event of
        AgentStart call -> Right (Begins <$> (spawnedBegin steps =<< (.role) =<< call.agent))
        PromptExpansion _ skill args ->
            Right
                ( (\typedLead -> Begins (TypedSkill typedLead (typedOf =<< args)))
                    <$> leadSkill skill
                )
        BeforeTool _ tool _ input _ _ _ ->
            Right
                ( Begins . CalledSkill
                    <$> (guard (tool == Skill) *> textAt "skill" input >>= leadSkill)
                )
        SessionStart {} -> undeclared
        AfterTool {} -> undeclared
        AgentStop {} -> undeclared
        AgentError {} -> undeclared
        SessionEnded {} -> undeclared
    StopHook -> case event of
        AgentStop call running response message waits ->
            Right (Just (Ends (Stops (keyOf call.agent) running response message waits)))
        AgentError call kind detail -> Right (Just (Ends (Fails (keyOf call.agent) kind detail)))
        SessionEnded _ reason peak -> Right (Just (Ends (EndsSession reason peak)))
        -- The id of the agent a call stopped is in its input, as @agent_hook.py@ passes it.
        AfterTool _ tool _ input _ _ ->
            Right
                ( Ends . StopsAgent . AgentId
                    <$> (guard (tool == StopAgent) *> textAt "task_id" input)
                )
        SessionStart {} -> undeclared
        BeforeTool {} -> undeclared
        AgentStart _ -> undeclared
        PromptExpansion {} -> undeclared
    ContextHook -> case event of
        AfterTool call tool toolCall input _ size ->
            Right (lead call . ContextGrew toolCall (calledOf call tool input) =<< size)
        SessionStart {} -> undeclared
        BeforeTool {} -> undeclared
        AgentStart _ -> undeclared
        PromptExpansion {} -> undeclared
        AgentStop {} -> undeclared
        AgentError {} -> undeclared
        SessionEnded {} -> undeclared
  where
    lead call want = if isLead steps call.agent then Just (Asks want) else Nothing
    undeclared = Left ("state-hook " <> hookName hook <> " does not run at " <> eventName)
    eventName = case event of
        SessionStart _ _ -> "sessionStart"
        BeforeTool {} -> "beforeTool"
        AfterTool {} -> "afterTool"
        AgentStart _ -> "agentStart"
        PromptExpansion {} -> "promptExpansion"
        AgentStop {} -> "agentStop"
        AgentError {} -> "agentError"
        SessionEnded {} -> "sessionEnded"

{- | How a spawned agent begins: a role that leads a flow runs its own
run, a step runner or a member of its family its steps; any other agent is
no business of the flows.
-}
spawnedBegin :: Steps -> AgentRole -> Maybe Begin
spawnedBegin steps spawned = case leads spawned of
    Just _ -> Just SpawnedLead
    Nothing
        | tracked steps spawned -> Just (SpawnedWorker spawned)
        | otherwise -> Nothing

{- | What the words typed after a lead skill ask: to take a run over
(@/engineer resume <run>@, or @/10x-engineer resume@ for its newest run), or
a new run's goal, word for word. A take-over is never a goal: its run keeps
the one it started with.
-}
data Typed = Resume | Goal Verbatim
    deriving stock (Eq, Show)

{- | What these typed words ask; 'Nothing' for blank ones. Any words led by
@resume@ are a take-over: the skill reads its run id, not the kernel.
-}
typedOf :: Text -> Maybe Typed
typedOf args = case Text.words args of
    "resume" : _ -> Just Resume
    _ -> Goal <$> parseVerbatim args

{- | The skills a lead's run begins under, as the skill catalog names them
(@programs/agents/skills/custom@): the engineer's, the 10x's and the architect's.

Typed here, as no source names them apart: the step table's @skills@ (which
the kernel does not read) puts them on the leads' inline steps, and a flow's
name is not its skill's (the @10x@ flow runs under @10x-engineer@).
-}
data LeadSkill = EngineerSkill | TenXSkill | ArchitectSkill
    deriving stock (Eq, Show, Enum, Bounded)

-- | The lead skill a name names; 'Nothing' for any other skill.
leadSkill :: Text -> Maybe LeadSkill
leadSkill name = find ((== name) . leadSkillName) [minBound ..]

leadSkillName :: LeadSkill -> Text
leadSkillName = \case
    EngineerSkill -> "engineer"
    TenXSkill -> "10x-engineer"
    ArchitectSkill -> "architect"

-- | The lead skill a led flow's run begins under: a fresh session resumes the run with it.
flowSkill :: LedFlow -> LeadSkill
flowSkill = \case
    Engineer -> EngineerSkill
    TenX -> TenXSkill
    Architect -> ArchitectSkill

{- | What a tool's result binds: a shell command that ran @state init@ binds
its caller to the run init printed, a rerun (a resume) again; a spawn links
its subagent to its span, and binds a flow role's worker, which never inits.
A lead spawned (an engineer) binds itself by its own init, in its own
worktree; any other role is no worker of the run, never under its gates.
-}
bindOf :: Steps -> Tool -> Maybe ToolCallId -> Object -> Value -> Maybe Bind
bindOf steps tool toolCall input output = case tool of
    Shell
        | Just command <- textAt "command" input
        , "state init" `Text.isInfixOf` command ->
            BindSelf <$> (bindingIn =<< textAt "stdout" =<< outputObject)
        | otherwise -> Nothing
    Delegate ->
        (\child -> BindSpawned (AgentId child) toolCall worker)
            <$> (textAt "agentId" =<< outputObject)
      where
        worker = case AgentRole <$> textAt "subagent_type" input of
            Just role | inFlows steps role -> Just role
            _ -> Nothing
    Read -> Nothing
    Edit -> Nothing
    Write -> Nothing
    HandbackTool -> Nothing
    Web -> Nothing
    Skill -> Nothing
    StopAgent -> Nothing
    Other -> Nothing
  where
    outputObject = case output of
        Object o -> Just o
        _ -> Nothing

-- | Whose binding a call reads: a subagent's own, else the session's.
keyOf :: Maybe Agent -> Key
keyOf = \case
    Just Agent {agentId = Just agent} -> AgentKey agent
    -- The adapter gives a lead started as an agent (@--agent@) no agent at all.
    Just Agent {agentId = Nothing} -> Main
    Nothing -> Main

-- | Where a want goes: to the caller's run, or into its slot's stash to wait for its binding.
data Delivery = ToRun | Stash Slot
    deriving stock (Eq, Show)

{- | A subagent's hand-back seen before its spawner's hook bound it (a step
runner's) or linked its span (any other's) waits in its stash, which that hook
replays; every other want goes to the caller's run. A subagent with no slot
(no store) has nowhere to wait: its run is none.
-}
delivery ::
    Want -> Key -> Maybe Slot -> Maybe RunId -> Maybe SpanLink -> Delivery
delivery want key slot bound linked = case want of
    HandedBack {} -> waits bound
    SpanHandback {} -> waits linked
    ResumeRun _ -> ToRun
    SpawnRole {} -> ToRun
    StartsSpan _ -> ToRun
    ContextGrew {} -> ToRun
  where
    waits :: Maybe a -> Delivery
    waits found = case (key, found) of
        (AgentKey _, Nothing) -> maybe ToRun Stash slot
        (AgentKey _, Just _) -> ToRun
        (Main, _) -> ToRun

-- | A hook's text, naming the run it acted on; nothing said is nothing.
aboutRun :: RunId -> Text -> Text
aboutRun run said
    | Text.null said = said
    | otherwise = "run " <> runIdText run <> ": " <> said

-- | A hook's text, naming the run when one is known: none is before the hook found it.
aboutKnown :: Maybe RunId -> Text -> Text
aboutKnown = maybe id aboutRun

-- | The file a read, edit or write names, joined to the caller's directory: an absolute one stays as it is.
fileOf :: Call -> Object -> Maybe FilePath
fileOf call input = (call.cwd </>) . Text.unpack <$> textAt "file_path" input

{- | What a call of this tool with this input ran. A read's file is
normalised, so it equals an artifact's path ('AbsPath'); a @..@ or a
symlink stays as written.
-}
calledOf :: Call -> Tool -> Object -> Called
calledOf call tool input = case tool of
    Shell -> maybe (CalledTool Shell) CalledShell (textAt "command" input)
    Read ->
        maybe (CalledTool Read) CalledRead (absPath . normalise =<< fileOf call input)
    Edit -> CalledTool tool
    Write -> CalledTool tool
    Delegate -> CalledTool tool
    HandbackTool -> CalledTool tool
    Web -> CalledTool tool
    Skill -> CalledTool tool
    StopAgent -> CalledTool tool
    Other -> CalledTool tool

textAt :: Text -> Object -> Maybe Text
textAt key input = case KeyMap.lookup (Key.fromText key) input of
    Just (String text) -> Just text
    _ -> Nothing

{- | The lead is no subagent, or one whose role the flows do not know: the
engineer a 10x spawns runs its own flow. A review-lead spawning reviewers is a
worker.
-}
isLead :: Steps -> Maybe Agent -> Bool
isLead steps = \case
    Nothing -> True
    Just agent -> maybe True (not . inFlows steps) agent.role

-- | Whether a flow spawns this role's family: a step's runner, or one spawned beside the advice.
inFlows :: Steps -> AgentRole -> Bool
inFlows steps role = familyOf steps role `elem` (agentRoles steps <> beside)

{- | A role whose hand-back this hook reads: one of a step's runner's
family. Its spawn is logged, so the lead hands back only once it returned; a
reviewer or checker spawned beside reports to its spawner alone.
-}
tracked :: Steps -> AgentRole -> Bool
tracked steps role = familyOf steps role `elem` agentRoles steps

{- | The agent's role, when its family runs a step, whose hand-back the run
reads ('tracked'): its own role, which the hand-back records.
-}
trackedRole :: Steps -> Agent -> Maybe AgentRole
trackedRole steps agent = case agent.role of
    Just role | tracked steps role -> Just role
    _ -> Nothing

{- | The run's workers of a tracked role, oldest first: those the lead hands
back and restarts after. A span of another role, an Explore agent's, holds
neither.
-}
atWork :: Steps -> RunState -> [Worker]
atWork steps state = filter (tracked steps . (.role)) state.workers

{- | Whether the run records this step runner's hand-back: one also spawned
beside the advice, or leading the run's child runs, while the run is at a step
the role runs, or while the flow forks its step and the run's 'ledger' has a
child of its role open, wherever the run is. A child run records its own in
its parent's run, so its lead's own hand-back past that child's await is no
step's: it ends the lead's span alone (a review-lead's, once the run is at pick).
-}
followedAt :: Steps -> OpenGraph -> RunState -> AgentRole -> Bool
followedAt steps g state role =
    not (spawnedBeside steps role || leadsChildRuns g (familyOf steps role))
        || or
            [ stepName s == place.name
            | At place <- [state.at]
            , AnyStep _ (SomeStep s) <- runs
            ]
        || ( any ((== familyOf steps role) . (.family)) (ledger g state)
                && or
                    [ stepName s == metered.step
                    | metered <- forks g state
                    , AnyStep _ (SomeStep s) <- runs
                    ]
           )
  where
    runs = stepsRunBy steps role

{- | What a lead's spawn of this role records: at a fork of the step the
role runs, the spawn of a child the group then waits for. At a place one
pick leads from into that fork, the pick and then the spawn: each spawn
leads back there, so parallel spawns in one message each record theirs.
The spawn hook carries no child id, so a spawn seen twice records twice:
none is deduplicated.
-}
spawnedAt :: Steps -> OpenGraph -> Node -> AgentRole -> [Event]
spawnedAt steps g at spawned = case at of
    At place ->
        fromMaybe [] . listToMaybe $
            [ [event]
            | AnyStep l (SomeStep s) <- runs
            , stepName s == place.name
            , Just event <- [opening place.scope l s]
            ]
                <> [ [Took place.scope pick, event]
                   | AnyStep l (SomeStep s) <- runs
                   , (into, Edge {to = At forking}) <- outOf place g.edges
                   , forking.name == stepName s
                   , pickInto g at forking == Just into
                   , pick <- take 1 [o | o <- drawnOutcomes, tookEvent place.scope o == into]
                   , Just event <- [opening forking.scope l s]
                   ]
    Out -> []
    Exit -> []
  where
    runs = stepsRunBy steps spawned

-- | Whether a lead's spawn of this step's role records the step's spawn: 'spawnedAt's rule, scope aside.
opensChild :: Layer k -> Sing (s :: k) -> Bool
opensChild l s = isJust (opening mempty l s)

-- | The event of a step's spawn of a child: only an action that opens children has one.
opening :: ScopePath -> Layer k -> Sing (s :: k) -> Maybe Event
opening scope l s = case l of
    GatherLayer -> case s of
        Gather.Research -> Just (tookIn scope Gather.ResearchSpawned)
        Gather.Interview -> Nothing
        Gather.DeriskResearch -> Just (tookIn scope Gather.DeriskResearchSpawned)
        Gather.DeriskInterview -> Nothing
        Gather.Discuss -> Nothing
        Gather.Notes -> Nothing
    PlanLayer -> Nothing
    BuildLayer -> Nothing
    ReviewLayer -> Nothing
    ReviewRunLayer -> Nothing
    ShipLayer -> Nothing
    TicketLayer -> case s of
        Ticket.ReviewCode -> Just (tookIn scope Ticket.ReviewCodeSpawned)
        Ticket.WriteTicket -> Nothing
        Ticket.Explain -> Nothing
        Ticket.Doc -> Nothing
        Ticket.Brief -> Nothing
    FanLayer -> Nothing
    PickLayer -> Nothing
    FuelLayer -> Nothing

{- | Spawned beside the advised role, never instead of it: a reviewer a
re-review's review-lead spawns for large fixes, a fact-gap researcher, a
checker for the full check.
-}
beside :: [AgentRole]
beside = [Fan.reviewer, Fan.researcher, checker]

-- | Whether this role's family is spawned beside the advised role ('beside').
spawnedBeside :: Steps -> AgentRole -> Bool
spawnedBeside steps role = familyOf steps role `elem` beside

{- | The hooks stay silent on a run that is over, bound by its draft PR to
another branch than HEAD's (@Nothing@: a detached HEAD), or whose drafted PR
GitHub reports merged or closed (@Nothing@: no PR read).
-}
silent ::
    Maybe Branch -> Maybe Readiness -> NonEmpty Envelope -> RunState -> Bool
silent headBranch readiness envelopes state =
    over state
        || maybe
            False
            (\bound -> Just bound /= headBranch || prOver)
            (boundBranch envelopes)
  where
    prOver = case readiness of
        Just IsMerged -> True
        Just IsClosed -> True
        Just IsDraft -> False
        Just IsReady -> False
        Nothing -> False

-- | The branch of the run's latest draft PR not voided, as GitHub reported it.
boundBranch :: NonEmpty Envelope -> Maybe Branch
boundBranch envelopes = case [ draft.branch
                             | Envelope
                                { event = Took _ (AnyOutcome BuildLayer (SomeOutcome _ _ (DraftDone draft)))
                                } <-
                                reverse (fst (unvoided (toList envelopes)))
                             ] of
    branch : _ -> Just branch
    [] -> Nothing

{- | The warning on a spawn off the advice: a flow role whose family is
neither the advised role's nor one spawned beside it. Slices run one after
another, so at a slices' await a slice's worker spawns while the advice
names another slice's merge, and at the refactor a slice's implementer
while it names the refactorer. A role outside the flows (Explore, Plan) is no step of the run.
-}
offAdvice :: Steps -> Node -> AgentRole -> AgentRole -> Maybe Text
offAdvice steps at advised spawned
    | not (inFlows steps spawned) = Nothing
    | family == familyOf steps advised || spawnedBeside steps spawned = Nothing
    | Set.member family Slice.kind.workers
        && atStep ((== Just Fan.Slices) . Fan.awaitedNamed) =
        Nothing
    | family == Fan.implementer && atStep (== stepName Build.Refactor) = Nothing
    | otherwise =
        Just
            ( "state: the advice is SPAWN "
                <> roleText advised
                <> ", not "
                <> roleText spawned
            )
  where
    family = familyOf steps spawned
    atStep named = case at of
        At place -> named place.name
        Out -> False
        Exit -> False

{- | What a session start records: a fresh or resumed session lost every
agent the lead had at work, its workers too, so the advice sends them again;
a compacted or cleared one lost none, as Claude Code keeps background agents
across both. A run with no agent at work records nothing.
-}
restartOf :: Steps -> StartSource -> RunState -> Maybe Event
restartOf steps source state = case source of
    Startup -> lost
    Resumed -> lost
    Compact -> Nothing
    Clear -> Nothing
  where
    lost = case drainOf steps state of
        Drained -> Nothing
        Busy _ -> Just Restarted

-- | The agents the run's lead sent that are at work: a step's workers, then the child leads of its fan-outs.
drainOf :: Steps -> RunState -> Drain
drainOf steps state =
    maybe Drained Busy . nonEmpty $
        map WorkerAtWork (atWork steps state)
            <> map ChildLeadAtWork (childLeadTasks state)

{- | The ids of a hook's records, one per event it appends, in order: a hash
of the run, the agent and its message, so the same hand-back seen twice
appends once (#360 call 18).
-}
hookSources :: RunId -> Agent -> AgentRole -> Text -> [Source]
hookSources run agent (AgentRole role) message =
    [ Hook
        ( digestOf
            [ runIdText run
            , maybe "" (.agentIdText) agent.agentId
            , role
            , message
            , Text.pack (show n)
            ]
        )
    | n <- [0 :: Int ..]
    ]

{- | The id of a hand-back's refusal ('State.Run.Observation.HandbackRefused'):
logged once per message, apart from 'hookSources', so a later replay of the
same message is never read as logged already ('loggedAlready').
-}
handbackRefusedSource :: RunId -> Maybe AgentId -> AgentRole -> Text -> Source
handbackRefusedSource run agent (AgentRole role) message =
    Hook
        ( digestOf
            [ runIdText run
            , maybe "" (.agentIdText) agent
            , role
            , message
            , "handback_refused"
            ]
        )

{- | The id of a span's start: a hash of the run and the call that spawned
it, so a spawn hook fired twice logs once and calls spawned in one message
log one each.
-}
spanStartedSource :: RunId -> ToolCallId -> Source
spanStartedSource run (ToolCallId toolCall) =
    Hook (digestOf [runIdText run, toolCall, "span_started"])

-- | The id of a span's end, however it ended: a span ends once, whichever hook fired first.
spanEndedSource :: RunId -> SpanId -> Source
spanEndedSource run ended =
    Hook (digestOf [runIdText run, Text.pack (show ended.spanSeq), "span_ended"])

{- | The id of a real hand-back's end replacing the hand-back-less end a
span had ('State.Run.Fold.endSpan'): logged once, as the first end is.
-}
spanReplacedSource :: RunId -> SpanId -> Source
spanReplacedSource run ended =
    Hook (digestOf [runIdText run, Text.pack (show ended.spanSeq), "span_replaced"])

{- | The id of a self-resume step a tool's call logged: logged once,
however often its hook fires. A call with no id logs it as the CLI does.
-}
selfResumeSource :: RunId -> Maybe ToolCallId -> SelfResume -> Source
selfResumeSource run toolCall step = case toolCall of
    Just (ToolCallId made) -> Hook (digestOf [runIdText run, made, selfResumeType step])
    Nothing -> Cli

{- | The id of an observation a tool's call logged, by what it observed:
logged once, however often its hook fires. A call with no id logs it as the
CLI does.
-}
observedSource :: RunId -> Maybe ToolCallId -> Observation -> Source
observedSource run toolCall seen = case toolCall of
    Just (ToolCallId made) ->
        Hook
            (digestOf [runIdText run, made, observationType seen, observationLine seen])
    Nothing -> Cli

-- | The id of a slice's worker sent by a spawn call: logged once, however often the spawn hook fires.
sliceSentSource :: RunId -> ToolCallId -> Source
sliceSentSource run (ToolCallId toolCall) =
    Hook (digestOf [runIdText run, toolCall, "slice_spawned"])

-- | The id of a slice's worker stopped with its span: logged once, as the span's end is.
sliceStoppedSource :: RunId -> SpanId -> Source
sliceStoppedSource run stopped =
    Hook
        (digestOf [runIdText run, Text.pack (show stopped.spanSeq), "slice_stopped"])

-- | The span this call started in these lines, if it did ('spanStartedSource').
spanOfCall :: (Foldable t) => RunId -> ToolCallId -> t Envelope -> Maybe SpanId
spanOfCall run toolCall logged =
    SpanId . (.seq)
        <$> find ((== spanStartedSource run toolCall) . (.source)) logged

{- | A span's start: the spawn, with its role's family, by the harness the
session runs on, under the span of its spawner, if any, at the step the run
is at, in the checkout the shell read before the lock.
-}
spanStartOf ::
    Steps -> Harness -> Maybe SpanId -> StateName -> Checkout -> Spawn -> SpanStart
spanStartOf steps harness parent step checkout spawn =
    SpanStart
        { role = spawn.role
        , family = familyOf steps spawn.role
        , harness
        , brief = spawn.brief
        , parent
        , model = spawn.model
        , step = Just step
        , checkout
        }

{- | A hand-back the log holds already: its first record's id is logged. The
hook then records nothing, not even a refusal of the step it moved past.
-}
loggedAlready :: NonEmpty Envelope -> [Source] -> Bool
loggedAlready envelopes = \case
    first : _ -> any (\envelope -> envelope.source == first) envelopes
    [] -> False

-- | What a hook prints: nothing, or the result of its event.
data Reply
    = Quiet
    | -- | @beforeTool@'s context.
      Allow Text
    | -- | @beforeTool@'s refusal of the call, and why: @route@'s, and @spawn@'s in a spawner's run.
      Deny Text
    | -- | The context of every other event.
      Note Text
    deriving stock (Eq, Show)

-- | The reply carrying what the run said; an empty text is nothing to say.
replyOf :: Job -> Text -> Reply
replyOf job said
    | Text.null said = Quiet
    | otherwise = toldOf job said

-- | Context only: what a refusal or an error says, never a deny.
toldOf :: Job -> Text -> Reply
toldOf job said = case job of
    Asks (ResumeRun _) -> Note said
    Asks (SpawnRole {}) -> Allow said
    Asks (StartsSpan _) -> Allow said
    Asks (HandedBack {}) -> Allow said
    Asks (SpanHandback {}) -> Allow said
    Asks (ContextGrew {}) -> Note said
    Binds _ -> Note said
    Routes _ -> Allow said
    Begins SpawnedLead -> Note said
    Begins (SpawnedWorker _) -> Note said
    Begins (TypedSkill _ _) -> Note said
    Begins (CalledSkill _) -> Allow said
    -- Any context at an agent's stop keeps it going: a failure there is told nowhere.
    Ends (Stops {}) -> Quiet
    Ends (StopsAgent _) -> Note said
    -- The harness drops what a hook says at an error or a session's end.
    Ends (Fails {}) -> Quiet
    Ends (EndsSession {}) -> Quiet

-- | @agent_hook.py@'s @emit_result@: nothing when there is nothing to say.
encodeReply :: Reply -> Maybe LBS.ByteString
encodeReply = \case
    Quiet -> Nothing
    Allow context ->
        Just (encode (object ["decision" .= ("allow" :: Text), "context" .= context]))
    Deny reason -> Just (encode (object ["decision" .= ("deny" :: Text), "reason" .= reason]))
    Note context -> Just (encode (object ["context" .= context]))
