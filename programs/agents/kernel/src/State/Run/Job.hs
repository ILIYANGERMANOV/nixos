{- | A worker's job: what of its role's brief an open worker of the run
works, read off its span ('Fold.workers'), and which job an agent that asks
holds. A spawned agent's start and a worker's @state brief --self@ name no
spawn (the harness gives neither the spawn's prompt nor its call), so the
job is resolved from the run: the one open worker that fits, else none or
several, which the asker picks from by the id its prompt names.
-}
module State.Run.Job (
    BriefPart (..),
    Job (..),
    Seeker (..),
    Found (..),
    jobsOf,
    found,
) where

import Data.Maybe (isJust)
import Data.Set (Set)
import Data.Set qualified as Set
import State.Category.Flow (AgentRole)
import State.Category.Step (StateName)
import State.Review.Reviewer (ReviewerId)
import State.Run.Fold (Worker (..), WorkerNode (..))
import State.Run.Id (SliceId, SpanId (..))
import State.Step.Artifact (TaskId)

{- | What of a role's brief to print: all of it, with a child engineer's
task, an implementer's slice, a reviewer's reviewer, or one step's section.
-}
data BriefPart
    = Whole (Maybe TaskId)
    | OfSlice SliceId
    | OfReviewer ReviewerId
    | Section StateName
    deriving stock (Eq, Show)

{- | An open worker's job: its span, its role, and the part of its role's
brief it works, none when its brief names no node and its role runs no
step where the run is.
-}
data Job = Job {spanId :: SpanId, role :: AgentRole, part :: Maybe BriefPart}
    deriving stock (Eq, Show)

{- | Who asks which job is theirs: an agent at its start, by its role and
the spans other agents hold; or a worker's own @state brief --self@, which
knows neither.
-}
data Seeker = Starting AgentRole (Set SpanId) | Self
    deriving stock (Eq, Show)

-- | The jobs that fit a seeker: none, one, or two and more.
data Found = NoJob | OneJob Job | Jobs Job Job [Job]
    deriving stock (Eq, Show)

{- | The run's open workers as jobs, oldest first, given the step a role
runs where the run is: a slice's worker works the slice, a reviewer's the
reviewer, any other that step.
-}
jobsOf :: (AgentRole -> Maybe StateName) -> [Worker] -> [Job]
jobsOf stepOf = map job
  where
    job worker = Job (SpanId worker.spawnedAt) worker.role $ case worker.node of
        OnSlice slice -> Just (OfSlice slice)
        OnReviewer reviewer -> Just (OfReviewer reviewer)
        OnNoNode -> Section <$> stepOf worker.role

{- | The jobs a seeker may hold: a starting agent the open spans of its role
no other agent holds, so it never takes a held one; @--self@ every job with
a part to print.
-}
found :: Seeker -> [Job] -> Found
found seeker jobs = case filter fits jobs of
    [] -> NoJob
    [one] -> OneJob one
    first : second : rest -> Jobs first second rest
  where
    fits job = case seeker of
        Starting role held -> job.role == role && Set.notMember job.spanId held
        Self -> isJust job.part
