{- | A run's log, by its id: its first event and its raw rows read without
the write lock, and every write one read-decide-append under it, so two writers never number an
event alike. The real one is the kernel's run store ("Effects.Store.Events"),
which keeps rows: this module maps them to the domain and back through
"Data.Payload.Event", for the store and the test double alike.
-}
module Effects.Log (
    Log (..),
    exists,
    firstEvent,
    rows,
    dumpedRow,
    readUntil,
    locked,
    appending,
    appendingAt,
    Appending (..),
    eventsOnly,
    blob,
    Logged (..),
    Unread (..),
    children,
    inNotes,
    activeAt,
    lastAt,
    placeOf,
    latestReviewOf,
    report,
    sql,
    runLogIO,
    Upcasts,
    shipped,
    firstOf,
    loggedUntil,
    decision,
    blobRead,
    projected,
) where

import Control.Exception (throwIO)
import Data.Bifunctor (bimap, first)
import Data.Entity.Blob (BlobRow)
import Data.Entity.Event (EventRow (..))
import Data.Field qualified as Field
import Data.Int (Int64)
import Data.List (genericLength)
import Data.List.NonEmpty (NonEmpty (..), nonEmpty)
import Data.Maybe (listToMaybe, mapMaybe)
import Data.Payload.Blob (blobOf, blobRow)
import Data.Payload.Event (
    Decoded (..),
    RetiredEvent (..),
    UnknownEvent (..),
    decodeRow,
    dumpLine,
    eventRow,
    runRow,
 )
import Data.Payload.Upcast (Upcasts, shipped)
import Data.Projection (Projections (..))
import Data.Projection.Gaps qualified as Gaps
import Data.Projection.Registry qualified as Registry
import Data.Projection.Runs (StatusCase (ActiveCase), statusName)
import Data.Set (Set)
import Data.Set qualified as Set
import Data.Text (Text)
import Data.Text qualified as Text
import Data.Tsv (tsv)
import Effectful (
    Dispatch (Dynamic),
    DispatchOf,
    Eff,
    Effect,
    IOE,
    liftIO,
    (:>),
 )
import Effectful.Dispatch.Dynamic (interpret, send)
import Effectful.Error.Static (Error, throwError)
import Effects.Environment (Environment, lookupEnv)
import Effects.Store.Connection (Durability, OpenRefusal, Store (..), withStore)
import Effects.Store.Events (Batch (..), Write (..))
import Effects.Store.Events qualified as Store
import Effects.Store.Report qualified as Report
import Effects.Store.Sql qualified as Sql
import Numeric.Natural (Natural)
import State.Artifact (Blob, Sha256, digestText)
import State.Cli.Query (Report (..), SqlRefusal (..), Window (..))
import State.Protocol.Binding (runStore)
import State.Run.Event (
    Envelope,
    EventId (..),
    RunId,
    Url (..),
    parseRunId,
    runIdText,
 )

data Log :: Effect where
    Exists :: RunId -> Log m Bool
    -- | The run's first row the fold reads, decoded, without the write lock.
    FirstEvent :: RunId -> Log m (Maybe (Either Unread Envelope))
    -- | The run's rows raw, one JSON Lines line each, without the write lock.
    Rows :: RunId -> Log m [Text]
    -- | The run's log as the fold reads it, its rows up to this seq if one is given, without the write lock.
    ReadUntil :: RunId -> Maybe Natural -> Log m (Either Unread Logged)
    Locked :: RunId -> (Either Unread Logged -> (Appending, a)) -> Log m a
    LockedAt ::
        FilePath ->
        RunId ->
        ([(RunId, Either Unread Logged)] -> Either Unread Logged -> (Appending, a)) ->
        Log m a
    -- | The blob stored under this key, if any: across runs, as content is stored once.
    ReadBlob :: Sha256 -> Log m (Maybe Blob)
    Children :: RunId -> Log m [RunId]
    InNotes :: FilePath -> Log m [RunId]
    ActiveAt :: FilePath -> Log m [RunId]
    LastAt :: FilePath -> Log m (Maybe RunId)
    PlaceOf :: RunId -> Log m (Maybe FilePath)
    LatestReviewOf :: Url -> Log m (Maybe RunId)
    {- | A fixed report over every run, as TSV. Only the real store answers
    it, as SQLite computes it (#552 s9): the in-memory double has no SQL.
    -}
    Report :: Report -> Window -> Log m Text
    -- | One read-only SELECT's rows as TSV, or why it does not run. Only the real store answers it.
    Sql :: Text -> Log m (Either SqlRefusal Text)

type instance DispatchOf Log = Dynamic

{- | A run's log as the fold reads it: its events, without the rows of a
retired type, whose hook ids stay seen, and the count of every row, so the
next event takes seq @rows + 1@ after a retired row too.
-}
data Logged = Logged {events :: [Envelope], seen :: Set EventId, rows :: Natural}
    deriving stock (Eq, Show)

{- | What one decision appends: its events, and the blobs of the files they
register. A blob rides only with events: with none, nothing is written.
-}
data Appending = Appending {events :: [Envelope], blobs :: [Blob]}
    deriving stock (Eq, Show)

-- | What appends these events and no blob.
eventsOnly :: [Envelope] -> Appending
eventsOnly events = Appending events []

-- | A row this state cannot read, which refuses every append to its run.
data Unread = Unread {seq :: Int64, eventType :: Text, schemaVersion :: Int64}
    deriving stock (Eq, Show)

-- | Whether the run was started.
exists :: (Log :> es) => RunId -> Eff es Bool
exists = send . Exists

-- | The run's first event, or the row it cannot read, if it was started.
firstEvent :: (Log :> es) => RunId -> Eff es (Maybe (Either Unread Envelope))
firstEvent = send . FirstEvent

{- | The run's rows as they are stored, one line each in seq order, a row of
any type or version included: none for a run never started.
-}
rows :: (Log :> es) => RunId -> Eff es [Text]
rows = send . Rows

-- | The row this event is stored as, one line as 'rows' reads it back.
dumpedRow :: Envelope -> Text
dumpedRow = dumpLine . eventRow

{- | The run's log as the fold reads it, read in one statement without the
lock: its first @k@ rows when @k@ is given, so a row it cannot read after
them refuses nothing, as a store of only those rows holds none. None for a
run never started.
-}
readUntil ::
    (Log :> es) => RunId -> Maybe Natural -> Eff es (Either Unread Logged)
readUntil run = send . ReadUntil run

{- | The run's log, locked for one decision: @decide@ gets the log so far,
or the first row it cannot read, and returns the events to append. The lock lasts
until they are written. Events for a run never started that do not start it
throw.
-}
locked ::
    (Log :> es) =>
    RunId -> (Either Unread Logged -> ([Envelope], a)) -> Eff es a
locked run decide = appending run (first eventsOnly . decide)

-- | 'locked', where the decision appends blobs beside its events, in the same transaction.
appending ::
    (Log :> es) =>
    RunId -> (Either Unread Logged -> (Appending, a)) -> Eff es a
appending run = send . Locked run

{- | 'appending', @decide@ also given the log of each run 'activeAt' this
worktree, read under the same lock: two decisions over one worktree never
both find it free (ADR 0014).
-}
appendingAt ::
    (Log :> es) =>
    FilePath ->
    RunId ->
    ([(RunId, Either Unread Logged)] -> Either Unread Logged -> (Appending, a)) ->
    Eff es a
appendingAt worktree run = send . LockedAt worktree run

{- | The blob stored under this key, if any. A stored blob whose content
does not hash to its key throws: the store was edited, an outage.
-}
blob :: (Log :> es) => Sha256 -> Eff es (Maybe Blob)
blob = send . ReadBlob

-- | The runs started as children of this one, oldest first.
children :: (Log :> es) => RunId -> Eff es [RunId]
children = send . Children

-- | The runs started in this notes dir, oldest first.
inNotes :: (Log :> es) => FilePath -> Eff es [RunId]
inNotes = send . InNotes

{- | The runs whose projection places them at this worktree's top, by
their start and last move, still active, oldest first. The projection is
the fold of the binary that last wrote the run: a run whose log no longer
replays may be listed.
-}
activeAt :: (Log :> es) => FilePath -> Eff es [RunId]
activeAt = send . ActiveAt

{- | Of the runs placed at this worktree's top, active or not, the one
placed there last: its start or its move here was appended last.
-}
lastAt :: (Log :> es) => FilePath -> Eff es (Maybe RunId)
lastAt = send . LastAt

{- | The worktree the run's projection places it at: none for a run the
store lacks or has no projection of.
The projection is the fold of the binary that last wrote the run, so a run
whose log this binary cannot read is still placed.
-}
placeOf :: (Log :> es) => RunId -> Eff es (Maybe FilePath)
placeOf = send . PlaceOf

{- | Of the review runs started on this PR, the one started last, as the
store's rowid orders them. The PR is compared as @state init --pr@ stored
it: 'State.Step.Artifact.parsePrUrl' admits one spelling of each PR.
-}
latestReviewOf :: (Log :> es) => Url -> Eff es (Maybe RunId)
latestReviewOf = send . LatestReviewOf

-- | A fixed report's rows in this window, as TSV with a header.
report :: (Log :> es) => Report -> Window -> Eff es Text
report kind = send . Report kind

-- | One read-only SELECT's rows as TSV with a header, or why it does not run.
sql :: (Log :> es) => Text -> Eff es (Either SqlRefusal Text)
sql = send . Sql

{- | The log in the run store the environment names ('runStore'), opened for
each operation at this durability, its rows read through these upcasts. A
file that is not this kernel's store is an 'OpenRefusal'. A store error, such
as a lock still held after the wait, or no store at all, throws an
'IOException': an outage the shell tells.
-}
runLogIO ::
    (Environment :> es, Error OpenRefusal :> es, IOE :> es) =>
    Upcasts -> Durability -> Eff (Log : es) a -> Eff es a
runLogIO upcasts durability = interpret $ \_ op -> do
    path <- runStore <$> lookupEnv "XDG_STATE_HOME" <*> lookupEnv "HOME"
    case path of
        Nothing ->
            liftIO
                ( throwIO
                    (userError "no run store: neither XDG_STATE_HOME nor HOME is an absolute path")
                )
        Just db ->
            liftIO (withStore durability db (projected upcasts) (onStore upcasts db op))
                >>= either throwError pure

onStore :: Upcasts -> FilePath -> Log m a -> Store -> IO a
onStore upcasts path op store = case op of
    Exists run -> Store.exists store (runIdText run)
    FirstEvent run -> firstOf upcasts <$> Store.rows store (runIdText run)
    Rows run -> map dumpLine <$> Store.rows store (runIdText run)
    ReadUntil run k -> loggedUntil upcasts k <$> Store.rows store (runIdText run)
    Locked run decide -> Store.locked store (runIdText run) (decision upcasts decide)
    LockedAt worktree run decide ->
        Store.lockedAt
            store
            active
            (Text.pack worktree)
            (runIdText run)
            runIdIn
            ( \beside ->
                decision
                    upcasts
                    (decide [(other, loggedOf upcasts logged) | (other, logged) <- beside])
            )
    ReadBlob key ->
        Store.blob store (Field.encode Field.sha256 key)
            >>= either (throwIO . userError) pure . blobRead key
    Children run -> Store.children store (runIdText run) >>= runIds
    InNotes notes -> Store.inNotes store (Text.pack notes) >>= runIds
    ActiveAt worktree -> Store.placedAt store active (Text.pack worktree) >>= runIds
    LastAt worktree -> Store.lastAt store (Text.pack worktree) >>= traverse runIdIn
    PlaceOf run -> fmap Text.unpack <$> Store.placeOf store (runIdText run)
    LatestReviewOf (Url pr) -> Store.latestReviewOf store pr >>= traverse runIdIn
    -- Read on a second, read-only connection once the open made the projections current.
    Report kind window ->
        Sql.readOnly path $ \ro -> tsv <$> reportOf kind ro (filterOf window)
    Sql text -> Sql.readOnly path $ \ro -> bimap refusal tsv <$> Sql.select ro text []
  where
    active = statusName ActiveCase
    reportOf = \case
        RunsReport -> Report.runs Gaps.openStatuses
        StepsReport -> Report.steps
        SignalsReport -> Report.signals
        GapsReport -> Report.gaps
        FeedbackReport -> Report.feedback
        WaitsReport -> Report.waits
    filterOf window =
        Report.Filter
            { since = Field.encode Field.time <$> window.since
            , run = runIdText <$> window.run
            }
    refusal = \case
        Sql.NotReadOnly -> SqlNotReadOnly
        Sql.NotOneStatement -> SqlNotOneStatement
        Sql.Failed why -> SqlError why

{- | The projections the store keeps, a run's rows in them folded from its
rows read through these upcasts: none for a run with a row it cannot read
(#552 s9, D15), whose raw rows @state dump@ still prints.
-}
projected :: Upcasts -> Projections
projected upcasts =
    Projections
        { projections = Registry.projections
        , views = Registry.views
        , refold =
            either (const []) (maybe [] Registry.rows . nonEmpty . (.events))
                . loggedOf upcasts
        }

{- | The first of a run's rows the fold reads, decoded: a retired row is
skipped, as the fold skips it.
-}
firstOf :: Upcasts -> [EventRow] -> Maybe (Either Unread Envelope)
firstOf upcasts =
    listToMaybe . mapMaybe (\row -> readable row (decodeRow upcasts row))
  where
    readable row = \case
        Known e -> Just (Right e)
        Retired _ -> Nothing
        Unknown u -> Just (Left (unread row u))

-- | The row this state cannot read, named by its seq and type.
unread :: EventRow -> UnknownEvent -> Unread
unread row u =
    Unread {seq = row.seq, eventType = u.eventType, schemaVersion = u.schemaVersion}

{- | A domain decision over a run's rows: it gets the log, or the first row
that does not read, and its events become the write.
-}
decision ::
    Upcasts ->
    (Either Unread Logged -> (Appending, a)) ->
    [EventRow] ->
    (Maybe Batch, a)
decision upcasts decide logged =
    first batchOf (decide (loggedOf upcasts logged))
  where
    batchOf new =
        (\events -> Batch (writeOf events) (map blobRow new.blobs))
            <$> nonEmpty new.events

{- | The blob of the row stored under this key, or why the row is none: its
content does not hash to its key.
-}
blobRead :: Sha256 -> Maybe BlobRow -> Either String (Maybe Blob)
blobRead key = traverse $ \row -> case blobOf row of
    Just found -> Right found
    Nothing ->
        Left
            ( "the blob stored under "
                <> Text.unpack (digestText key)
                <> " does not hash to its key: the store was edited"
            )

-- | The log of a run's rows up to this seq if one is given: cut before any row is read.
loggedUntil :: Upcasts -> Maybe Natural -> [EventRow] -> Either Unread Logged
loggedUntil upcasts k =
    loggedOf upcasts
        . maybe id (\n -> takeWhile ((<= toInteger n) . toInteger . (.seq))) k

loggedOf :: Upcasts -> [EventRow] -> Either Unread Logged
loggedOf upcasts logged = case [unread row u | (row, Unknown u) <- decoded] of
    bad : _ -> Left bad
    [] ->
        Right
            Logged
                { events = [e | (_, Known e) <- decoded]
                , seen =
                    Set.fromList
                        [Hashed d | (_, Retired RetiredEvent {digest = Just d}) <- decoded]
                , rows = genericLength logged
                }
  where
    decoded = [(row, decodeRow upcasts row) | row <- logged]

-- | The rows of these events: with the run's @runs@ row when they start it.
writeOf :: NonEmpty Envelope -> Write
writeOf new@(head1 :| _) = case runRow head1 of
    Just run -> Start run (fmap eventRow new)
    Nothing -> Append (fmap eventRow new)

runIds :: [Text] -> IO [RunId]
runIds = traverse runIdIn

runIdIn :: Text -> IO RunId
runIdIn raw =
    maybe
        ( throwIO
            (userError ("the store holds a run id that does not parse: " <> Text.unpack raw))
        )
        pure
        (parseRunId raw)
