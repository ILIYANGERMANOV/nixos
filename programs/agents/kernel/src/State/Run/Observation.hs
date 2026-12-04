{- | What a run's log records only to tell what happened and where the time
went: the VISION law "a run is observable". An observation changes nothing
the run knows ("State.Run.Fold" takes each as a no-op, in any run state, a
stopped run too) and nothing the next action is.

The pattern, for a new observation:

* a case here, its data in nominal types and closed SUMs, never a bare
  string for a kind;
* its own wire type in 'observationType', version 1, and its payload in
  "Data.Payload.Event" ('Data.Payload.Event.eventData', 'Data.Payload.Event.eventOf');
* a generator in @test/State/Run/EventGen.hs@ and a payload golden
  @test/golden/payload/<type>.json@ with one line per case of its unions.

Old logs hold none, so replay is unchanged; an old binary reads one as
@Unknown@. @state sql@ queries them in @events@; @state show@ lists them.
-}
module State.Run.Observation (
    Observation (..),
    observationType,
    observationLine,
    AgentKey (..),
    ErrorKind (..),
    errorKindText,
    SessionEndReason (..),
    sessionEndReasonText,
    WatchdogWait (start, end, attempts, status),
    watchdogWait,
    Attempts (attemptCount),
    parseAttempts,
    HttpStatus (statusCode),
    parseHttpStatus,
) where

import Data.Text (Text)
import Data.Text qualified as Text
import Data.Time (UTCTime)
import Numeric.Natural (Natural)
import State.Run.Id (AgentId (..))
import State.Show (timeText)

data Observation
    = {- | An agent's request failed for good, of this kind, with the
      harness's error text: no hand-back follows.
      -}
      AgentErrored AgentKey ErrorKind Text
    | {- | A harness session bound to the run ended, and why, with the most
      context one of its main agent's requests sent ('Nothing' when the
      harness did not report it).
      -}
      SessionEnded SessionEndReason (Maybe Natural)
    | -- | The harness's watchdog retried a failing request until it went through.
      WatchdogWaited WatchdogWait
    deriving stock (Eq, Show)

-- | An observation's event type, as the log and @state sql@'s @events.type@ spell it.
observationType :: Observation -> Text
observationType = \case
    AgentErrored {} -> "agent_error"
    SessionEnded {} -> "session_ended"
    WatchdogWaited _ -> "watchdog_wait"

-- | An observation as @state show@ lists it: one line.
observationLine :: Observation -> Text
observationLine = \case
    AgentErrored agent kind detail ->
        "agent error "
            <> errorKindText kind
            <> " ("
            <> agentKeyText agent
            <> ")"
            <> case Text.words detail of
                [] -> ""
                said -> ": " <> Text.unwords said
    SessionEnded reason _ -> "session ended: " <> sessionEndReasonText reason
    WatchdogWaited wait ->
        "watchdog wait "
            <> timeText wait.start
            <> " to "
            <> timeText wait.end
            <> ", "
            <> Text.pack (show wait.attempts.attemptCount)
            <> " attempts, HTTP "
            <> Text.pack (show wait.status.statusCode)
  where
    agentKeyText = \case
        MainAgent -> "main agent"
        SubagentId agent -> "subagent " <> agent.agentIdText

-- | Which agent of the session: its main agent, which has no id, or a subagent by its id.
data AgentKey = MainAgent | SubagentId AgentId
    deriving stock (Eq, Show)

{- | Why a request failed, in no harness's words: the adapter maps its
harness's error to one, and an error it does not know to 'UnknownError'.
-}
data ErrorKind
    = RateLimited
    | AuthFailed
    | AccountBlocked
    | InvalidRequest
    | ServerError
    | OutputLimit
    | UnknownError
    deriving stock (Eq, Show, Enum, Bounded)

-- | As the log spells it, OpenTelemetry's @error.type@.
errorKindText :: ErrorKind -> Text
errorKindText = \case
    RateLimited -> "rate_limited"
    AuthFailed -> "auth_failed"
    AccountBlocked -> "account_blocked"
    InvalidRequest -> "invalid_request"
    ServerError -> "server_error"
    OutputLimit -> "output_limit"
    UnknownError -> "unknown"

-- | Why a session ended: the user cleared it, resumed another, logged out or exited, or else.
data SessionEndReason
    = EndedByClear
    | EndedByResume
    | EndedByLogout
    | EndedByExit
    | EndedOtherwise
    deriving stock (Eq, Show, Enum, Bounded)

-- | As the log spells it.
sessionEndReasonText :: SessionEndReason -> Text
sessionEndReasonText = \case
    EndedByClear -> "cleared"
    EndedByResume -> "resumed"
    EndedByLogout -> "logged_out"
    EndedByExit -> "exited"
    EndedOtherwise -> "other"

{- | One wait of the watchdog: from its first failed attempt to the reply
that ended it, how many attempts failed, and the HTTP status the last one
got. Its end is never before its start ('watchdogWait').
-}
data WatchdogWait = WatchdogWait
    { start :: UTCTime
    , end :: UTCTime
    , attempts :: Attempts
    , status :: HttpStatus
    }
    deriving stock (Eq, Show)

-- | A wait, unless it ends before it starts.
watchdogWait ::
    UTCTime -> UTCTime -> Attempts -> HttpStatus -> Maybe WatchdogWait
watchdogWait from to tries got
    | to < from = Nothing
    | otherwise = Just (WatchdogWait from to tries got)

-- | How many attempts failed: at least one.
newtype Attempts = Attempts {attemptCount :: Natural}
    deriving stock (Eq, Show)

parseAttempts :: Natural -> Maybe Attempts
parseAttempts n = if n == 0 then Nothing else Just (Attempts n)

-- | An HTTP response's status code, a three-digit 100 to 599 (RFC 9110 s15).
newtype HttpStatus = HttpStatus {statusCode :: Natural}
    deriving stock (Eq, Show)

parseHttpStatus :: Natural -> Maybe HttpStatus
parseHttpStatus n = if n >= 100 && n <= 599 then Just (HttpStatus n) else Nothing
