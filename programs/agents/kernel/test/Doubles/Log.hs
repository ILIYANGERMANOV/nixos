{- | Run logs in memory, each run's events as the store keeps them: one
@events@ row each, read and written through the same mapping
("Effects.Log"'s 'decision'), so they fail and read as the real ones do. As
in the store, a run exists once its start is written, with the @runs@ row
that start gives, and its children and notes are read from that row alone.
Events for a run never started that do not start it throw, and so do events
whose seqs do not follow the log's or whose hook digest the run holds
already. Blobs are the store's, not a run's: one per key, the first kept.
The lock is the single-threaded run itself.
-}
module Doubles.Log (
    Runs,
    Access (..),
    noRuns,
    withAccess,
    runLogInMemory,
    rowsOf,
    editRows,
    written,
) where

import Data.Containers.ListUtils (nubOrd)
import Data.Entity.Blob (BlobRow (..))
import Data.Entity.Event (EventRow (..))
import Data.Entity.Run (RunRow (..))
import Data.Field qualified as Field
import Data.Foldable (for_, toList)
import Data.Functor ((<&>))
import Data.List (sortOn)
import Data.List.NonEmpty (NonEmpty (..))
import Data.Map.Strict (Map)
import Data.Map.Strict qualified as Map
import Data.Maybe (fromMaybe, listToMaybe, mapMaybe)
import Data.Ord (Down (..))
import Data.Payload.Event (dumpLine)
import Data.Payload.Upcast (Upcasts)
import Data.Projection.Registry qualified as Registry
import Data.Projection.Runs (StatusCase (ActiveCase), statusName)
import Data.Table (Insert (..), Value (SqlText))
import Data.Text (Text)
import Data.Text qualified as Text
import Effectful (Eff, (:>))
import Effectful.Dispatch.Dynamic (interpret)
import Effectful.Exception (throwIO)
import Effectful.State.Static.Local (State, get, put)
import Effects.Log (
    Appending,
    Log (..),
    Logged (..),
    Unread,
    blobRead,
    decision,
    firstOf,
    loggedUntil,
 )
import Effects.Store.Events (Batch (..), Write (..), misnumbered, placingTypes)
import State.Run.Event (
    Envelope (..),
    Event (Started),
    ReviewTarget (ReviewsPr),
    RunFlow (Reviews),
    RunId,
    Start (flow),
    runIdText,
 )

{- | Each run as the store keeps it, in the order they started, as the
store's rowid keeps them, and the store's blobs by key.
-}
data Runs = Runs Access [(RunId, Kept)] (Map Text BlobRow)

{- | Whether the store takes writes: read-only, every lock throws, as a full
disk or a lock held past the wait fails the real store's.
-}
data Access = Writable | ReadOnly

{- | A run's @runs@ row as its start wrote it, its rows in seq order, and
where its @run_states@ row places it, as the store's own last append
projected it: a hand edit leaves it be, as it leaves the store's projections.
-}
data Kept = Kept {index :: RunRow, rows :: [EventRow], placed :: Maybe Placed}

{- | A @run_states@ row's worktree and status, and how many events the
store held once the batch with the run's placing event was appended: the
order of that event's @events.position@.
-}
data Placed = Placed {worktree :: Text, status :: Text, since :: Int}

-- | A writable store with no run.
noRuns :: Runs
noRuns = Runs Writable [] Map.empty

-- | The same runs, writable or not.
withAccess :: Access -> Runs -> Runs
withAccess access (Runs _ kept blobs) = Runs access kept blobs

runLogInMemory :: (State Runs :> es) => Upcasts -> Eff (Log : es) a -> Eff es a
runLogInMemory upcasts = interpret $ \_ -> \case
    Exists run -> any ((== run) . fst) . rowsOf <$> get
    FirstEvent run -> firstOf upcasts . rowsIn run <$> get
    Rows run -> map dumpLine . rowsIn run <$> get
    ReadUntil run k -> loggedUntil upcasts k . rowsIn run <$> get
    Locked run decide -> lockedIn upcasts run (const decide)
    LockedAt worktree run decide ->
        lockedIn upcasts run $ \store ->
            decide
                [ (other, loggedUntil upcasts Nothing (rowsIn other store))
                | other <- activeIn worktree store
                ]
    ReadBlob key ->
        get >>= \(Runs _ _ blobs) ->
            either
                (throwIO . userError)
                pure
                (blobRead key (Map.lookup (Field.encode Field.sha256 key) blobs))
    Children run -> indexed (\index -> index.parentRunId == Just (runIdText run)) <$> get
    InNotes notes -> indexed (\index -> index.notesDir == Text.pack notes) <$> get
    ActiveAt worktree -> activeIn worktree <$> get
    LastAt worktree ->
        fmap fst . listToMaybe . sortOn (Down . (.since) . snd) . placedIn worktree
            <$> get
    PlaceOf run ->
        get <&> \(Runs _ kept _) -> case lookup run kept of
            Just Kept {placed = Just at} -> Just (Text.unpack at.worktree)
            _ -> Nothing
    LatestReviewOf pr ->
        get <&> \store ->
            listToMaybe
                ( reverse
                    [ run
                    | (run, rows) <- rowsOf store
                    , Just (Right Envelope {event = Started start}) <- [firstOf upcasts rows]
                    , start.flow == Reviews (ReviewsPr pr)
                    ]
                )
    -- SQLite computes these: their specs run the real store (#552), never this double.
    Report _ _ -> throwIO (userError "the in-memory store has no SQL: reports run on SQLite")
    Sql _ ->
        throwIO (userError "the in-memory store has no SQL: state sql runs on SQLite")

-- | One decision under the lock, which is a write lock, as the real store's BEGIN IMMEDIATE is.
lockedIn ::
    (State Runs :> es) =>
    Upcasts -> RunId -> (Runs -> Either Unread Logged -> (Appending, a)) -> Eff es a
lockedIn upcasts run decide =
    get >>= \case
        Runs ReadOnly _ _ -> throwIO (userError "the run store is read-only")
        store@(Runs Writable _ _) -> do
            let (write, result) = decision upcasts (decide store) (rowsIn run store)
            for_ write $ \new ->
                either
                    (throwIO . userError)
                    (put . projected upcasts run new.write)
                    (written run new store)
            pure result

{- | The runs whose @run_states@ row places them at this worktree, with that
row, in the order they started.
-}
placedIn :: FilePath -> Runs -> [(RunId, Placed)]
placedIn worktree (Runs _ kept _) =
    [ (run, at)
    | (run, Kept {placed = Just at}) <- kept
    , at.worktree == Text.pack worktree
    ]

{- | The store with the run's @run_states@ row folded anew from its rows, as
the store's append replaces it after this write: none for rows that do not
fold. A write with a placing event ('placingTypes') places the run anew.
-}
projected :: Upcasts -> RunId -> Write -> Runs -> Runs
projected upcasts run write (Runs access kept blobs) =
    Runs
        access
        [ (found, if found == run then k {placed = placement k} else k)
        | (found, k) <- kept
        ]
        blobs
  where
    since k
        | any ((`elem` placingTypes) . (.eventType)) (writtenRows write) =
            sum [length other.rows | (_, other) <- kept]
        | otherwise = maybe 0 (.since) k.placed
    writtenRows = \case
        Append rows -> toList rows
        Start _ rows -> toList rows
    placement k =
        listToMaybe
            [ Placed at status (since k)
            | Right Logged {events = first : rest} <- [loggedUntil upcasts Nothing k.rows]
            , Insert {table = "run_states", values} <- Registry.rows (first :| rest)
            , Just (SqlText at) <- [lookup "worktree" (toList values)]
            , Just (SqlText status) <- [lookup "status" (toList values)]
            ]

-- | The runs 'placedIn' this worktree and active.
activeIn :: FilePath -> Runs -> [RunId]
activeIn worktree store =
    [ run | (run, at) <- placedIn worktree store, at.status == statusName ActiveCase
    ]

-- | The rows of every run.
rowsOf :: Runs -> [(RunId, [EventRow])]
rowsOf (Runs _ kept _) = [(run, k.rows) | (run, k) <- kept]

-- | The run's rows edited by hand, as a store's rows are; its @runs@ row kept, the store writable again.
editRows :: RunId -> ([EventRow] -> [EventRow]) -> Runs -> Runs
editRows run edit (Runs _ kept blobs) =
    Runs
        Writable
        [ (found, if found == run then Kept k.index (edit k.rows) k.placed else k)
        | (found, k) <- kept
        ]
        blobs

{- | The store with this batch to the run, as the store's own append writes
it under the lock, the store writable again; or why the store refuses it,
as its constraints do. A blob whose key is stored already is left as it is.
-}
written :: RunId -> Batch -> Runs -> Either String Runs
written run Batch {write, blobs = new} (Runs _ kept blobs) = case (lookup run kept, write) of
    (Nothing, Start index rows) ->
        (\logged -> Runs Writable (kept <> [(run, Kept index logged Nothing)]) stored)
            <$> appended [] rows
    (Just k, Append rows) ->
        (\logged -> editRows run (const logged) (Runs Writable kept stored))
            <$> appended k.rows rows
    (Nothing, Append _) -> Left "events for a run never started"
    (Just _, Start _ _) -> Left "the run was started already"
  where
    -- Map.union keeps the left one: the blob stored first.
    stored = Map.union blobs (Map.fromList [(row.sha256, row) | row <- new])

-- | The run's rows with these after them, held to the store's keys: seq and hook digest.
appended :: [EventRow] -> NonEmpty EventRow -> Either String [EventRow]
appended logged new = case misnumbered (length logged) new of
    Just why -> Left why
    Nothing
        | length (nubOrd digests) /= length digests ->
            Left "UNIQUE constraint failed: events.run_id, events.hook_digest"
        | otherwise -> Right whole
  where
    whole = logged <> toList new
    digests = mapMaybe (.hookDigest) whole

rowsIn :: RunId -> Runs -> [EventRow]
rowsIn run = fromMaybe [] . lookup run . rowsOf

-- | The runs whose @runs@ row holds, oldest first, as the store's rowid orders them.
indexed :: (RunRow -> Bool) -> Runs -> [RunId]
indexed holds (Runs _ kept _) = [run | (run, k) <- kept, holds k.index]
