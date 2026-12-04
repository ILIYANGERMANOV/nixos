{- | Where a run works, and whether it may work at a worktree. The log
places a run: its start's worktree, then its last move ('placeOf'). A
worktree holds at most one live run, so a start, a take-over or a move into
a worktree another live run holds is refused. The shell decides each under
the store's write lock, over the live runs it read there in the same
transaction.

A child run started where a live run holds the worktree works in a worktree
of its own ('place'), at a path its id alone derives ('childWorktree'):
creating, removing and resuming it compute the path, never store it.
-}
module State.Run.Place (
    Liveness (..),
    liveness,
    Held (..),
    Relocation (..),
    Refusal (..),
    relocate,
    heldBy,
    Placement (..),
    place,
    StateHome (..),
    childWorktree,
) where

import Data.Text (Text)
import State.Artifact (AbsPath, absPath, absPathText, pathComponent)
import State.Run.Ask (Parent (..), Principal (..))
import State.Run.Codec (reasonText)
import State.Run.Event (RunId, Stop (..))
import State.Run.Fold (RunState, Standing (..), standingOf)
import State.Run.Id (runIdText)
import System.FilePath ((</>))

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

{- | A live run at a worktree other than this run, if any: a run may start,
or come, only where none is.
-}
heldBy :: RunId -> [Held] -> Maybe Held
heldBy run live = case filter ((/= run) . (.run)) live of
    other : _ -> Just other
    [] -> Nothing

{- | Where a new run starts: at this worktree; in a worktree of its own, as
a child where a live run holds this one; or nowhere, as another live run
holds it.
-}
data Placement = Here | Own | Refuse Held
    deriving stock (Eq, Show)

{- | Where a run its principal starts goes, given the live run at this
worktree ('heldBy'). A parent's child, or a caller's (@--child@, whose
caller's run may hold it), gets its own worktree; a child of a parent
other than the holder, or the user's run, is refused.
-}
place :: Principal -> Maybe Held -> Placement
place principal = \case
    Nothing -> Here
    Just held -> case principal of
        ByRole parent _ _ -> if parent.run == held.run then Own else Refuse held
        ByCaller _ -> Own
        ByUser _ -> Refuse held

{- | The kernel's directory, its symlinks resolved, as git names a worktree
top by its resolved path (@rev-parse --show-toplevel@): a path under it
compares equal to the top git reports there.
-}
newtype StateHome = StateHome AbsPath
    deriving stock (Eq, Show)

{- | The worktree of a child run its own: @<stateHome>/worktrees/<run>@, out
of the repo, so no tidy-up of the repo's worktrees takes it. 'Nothing' for
an id that is no single path component (a minted id always is).
-}
childWorktree :: StateHome -> RunId -> Maybe AbsPath
childWorktree (StateHome home) run =
    absPath . ((absPathText home </> "worktrees") </>)
        =<< pathComponent (runIdText run)
