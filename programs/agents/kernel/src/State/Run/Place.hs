{- | Where a run works, and whether it may work at a worktree. The log
places a run: its start's worktree, then its last move ('placeOf'). A
worktree holds at most one live run, so a start, a take-over or a move into
a worktree another live run holds is refused. The shell decides each under
the store's write lock, over the live runs it read there in the same
transaction.
-}
module State.Run.Place (
    Liveness (..),
    liveness,
    Held (..),
    Relocation (..),
    Refusal (..),
    relocate,
    heldBy,
) where

import Data.Text (Text)
import State.Artifact (AbsPath)
import State.Run.Codec (reasonText)
import State.Run.Event (RunId, Stop (..))
import State.Run.Fold (RunState, Standing (..), standingOf)

-- | Whether a run goes on, or why it ended.
data Liveness = Live | Ended Text
    deriving stock (Eq, Show)

liveness :: RunState -> Liveness
liveness state = case standingOf state of
    RunActive -> Live
    RunStopped stop -> Ended ("stopped: " <> reasonText stop.reason <> " " <> stop.why)
    RunFinished -> Ended "finished"

-- | A live run at a worktree, and its notes dir, which a refusal names.
data Held = Held {run :: RunId, notes :: FilePath}
    deriving stock (Eq, Show)

-- | What placing a run at a worktree does: nothing, as it is there; a move there; or nothing, refused.
data Relocation = Stays | Moves | Refused Refusal
    deriving stock (Eq, Show)

-- | Why a run may not work at a worktree.
data Refusal
    = -- | The run ended, saying why: an ended run works nowhere.
      RunEnded Text
    | -- | Another live run is at the worktree.
      HeldBy Held
    deriving stock (Eq, Show)

{- | The run, by its liveness and the worktree its log places it at, placed
at this worktree, given the live runs there: a take-over or a move.
-}
relocate :: RunId -> Liveness -> AbsPath -> AbsPath -> [Held] -> Relocation
relocate run alive at top live = case (alive, heldBy run live) of
    (Ended why, _) -> Refused (RunEnded why)
    (Live, Just other) -> Refused (HeldBy other)
    (Live, Nothing) -> if at == top then Stays else Moves

{- | The live run at a worktree other than this one, if any: a run may start,
or come, only where none is.
-}
heldBy :: RunId -> [Held] -> Maybe Held
heldBy run live = case filter ((/= run) . (.run)) live of
    other : _ -> Just other
    [] -> Nothing
