{- | Whether a run keeps its escape hatches (ADR 0026). A review run the
user starts (CI, @/review@, a dry run) is strict: nothing but its hooks and
its graph's edges move it, so @state override@, @state void@, a spawn
recorded by hand and a piped hand-back are refused. Every other run, a
child review under a parent included, keeps them. Derived from the run's
start, never stored: no flow reads it (law Principal-blind), only the
commands that refuse a hatch and the lines that would offer one.
-}
module State.Run.Strictness (
    Strictness (..),
    strictness,
    Spawning (..),
    spawning,
    Hatch (..),
    outcomeHatch,
    byHand,
) where

import Data.Set qualified as Set
import State.Category.Step (OutcomeName, handedBackOutcome, spawnedOutcome)
import State.Run.Ask (Op (Spawner), Principal (..))
import State.Run.Event (Start (..))
import State.Step.Artifact (RunFlow (..))

data Strictness = Lenient | Strict
    deriving stock (Eq, Show, Enum, Bounded)

{- | A move by hand that a strict run closes, as its hooks or its graph's
edges make that move. The CLI tells which a command is
('State.Cli.Command.hatchOf').
-}
data Hatch
    = -- | @state override@: a move outside the graph's edges.
      Override
    | -- | @state void@: a logged line undone.
      Void
    | -- | A worker's spawn recorded by hand, which the spawn hook records.
      HandSpawn
    | {- | A worker's hand-back given by hand, which the hand-back hook
      records: piped into @state handback@, a lead's FAILED line too.
      -}
      PipedHandback
    deriving stock (Eq, Show, Enum, Bounded)

-- | The hatch a step's outcome of this name is when recorded by hand: its spawn or its hand-back.
outcomeHatch :: OutcomeName -> Maybe Hatch
outcomeHatch outcome
    | outcome == spawnedOutcome = Just HandSpawn
    | outcome == handedBackOutcome = Just PipedHandback
    | otherwise = Nothing

{- | Whether a run of this strictness records an outcome of this name by
hand, so a line it prints may name it: a strict run leaves a step's spawn
and hand-back to its hooks.
-}
byHand :: Strictness -> OutcomeName -> Bool
byHand strict outcome = case (strict, outcomeHatch outcome) of
    (Lenient, _) -> True
    (Strict, Just _) -> False
    (Strict, Nothing) -> True

-- | Strict for a review run the user started; lenient for every other run.
strictness :: Start -> Strictness
strictness start = case (start.flow, start.principal) of
    (Reviews _, ByUser _) -> Strict
    (Reviews _, ByRole {}) -> Lenient
    (Reviews _, ByCaller _) -> Lenient
    (Leads _, _) -> Lenient

{- | Who starts a run's spawns: its lead, by the harness's own spawn tool,
or, in a strict run whose harness gives it one ('Spawner'), the spawner,
which starts exactly the spawns the kernel lists, so nothing the lead writes
starts or briefs one.
-}
data Spawning = LeadSpawns | SpawnerSpawns
    deriving stock (Eq, Show, Enum, Bounded)

spawning :: Start -> Spawning
spawning start = case (strictness start, Set.member Spawner start.interface) of
    (Strict, True) -> SpawnerSpawns
    (Strict, False) -> LeadSpawns
    (Lenient, _) -> LeadSpawns
