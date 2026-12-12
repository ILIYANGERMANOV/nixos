{- | The engineer's slice as a kind of work ("State.Run.Work"): the slices
the lead plans, a worker sent to each as a span of the lead's session (an
implementer, or a fixer for a fix slice), and the merge of each slice's
branch into the PR branch.

A slice moves Planned, Running, Done, Merged. Only the merge is recorded as
a status, at the slice's live brief version; the rest is read off its
workers: Running while one runs, Done once one completed the live version.
A slice waits on the slices it names merged, as GitHub Actions' @needs@
waits for success, and is settled once merged or dropped: a Done slice
waits on the lead's merge, and takes no worker meanwhile.

The lead adds, changes and drops slices at any step. A change once a
worker was sent makes the brief's next version, so a merge of the older one
no longer settles the slice. A worker's hand-back ends its attempt at the
version its @Brief:@ line names: an older one's leaves the live version
open, for a successor.
-}
module State.Run.Work.Slice (
    SliceWork,
    Merged (..),
    roleOf,
    liveFixes,
    dropCommand,
    kind,
    retries,
    successors,
    sliceText,
    added,
    changed,
    dropped,
    moved,
    holds,
    liveVersion,
    briefedAt,
    briefHead,
    briefLine,
    briefSlice,
    sliceWorked,
    briefVersion,
    parseVersion,
    worktreeOf,
    revisionsIn,
    Standing (..),
    Sending (..),
    Spent (..),
    Count (..),
    standing,
) where

import Control.Monad (mfilter)
import Data.Bifunctor (first)
import Data.Foldable (toList)
import Data.List.NonEmpty (NonEmpty)
import Data.List.NonEmpty qualified as NonEmpty
import Data.Map.Strict (Map)
import Data.Map.Strict qualified as Map
import Data.Maybe (listToMaybe, mapMaybe)
import Data.Set qualified as Set
import Data.Text (Text)
import Data.Text qualified as Text
import Data.Text.Read qualified as Text.Read
import Numeric.Natural (Natural)
import State.Artifact (AbsPath)
import State.Category.Flow (AgentRole (..))
import State.Category.Fuel (Fuel, PerFuel (..), atFuel)
import State.Run.Event (
    Checkout (..),
    ChildTask (..),
    Envelope (..),
    Event (SpanEnded),
    Label (..),
    Problem (..),
    Sha,
    Slice (..),
    SliceEnding (..),
    SliceId,
    SliceJob (..),
    SliceMove (..),
    SpanId,
    SpanStart (..),
    spansOf,
 )
import State.Run.Id (parseSliceId, sliceIdText)
import State.Run.Work (
    AsSpan (..),
    Attempt (..),
    Closed (..),
    Edit (..),
    Ending (..),
    InFlight (..),
    Kind (..),
    Life (..),
    Releases (..),
    Respawns (..),
    Revision (..),
    Settling (..),
    SpanRefusal (SpanGraph),
    Stamp (..),
    Work,
 )
import State.Run.Work qualified as Work
import State.Show (tshow)
import State.Step.Fan qualified as Fan

{- | Its notes are each slice's worktree, as the lead last cut it
('WorktreeCut').
-}
type SliceWork = Work SliceId Slice Merged (Map SliceId AbsPath)

-- | The slice's branch merged into the PR branch, which was at this commit then.
newtype Merged = Merged Sha
    deriving stock (Eq, Show)

{- | The worker a slice's job takes: an implementer builds, a fixer fixes
what a review pick found.
-}
roleOf :: SliceJob -> AgentRole
roleOf = \case
    Builds -> Fan.implementer
    Fixes _ -> Fan.fixer

{- | One job of each shape, so the slice's workers derive from 'roleOf'.
The match in @listed@ breaks the build until a new job is listed here too.
-}
everyJob :: [SliceJob]
everyJob = [Builds, Fixes (pure (Row (Label "")))]
  where
    _listed :: SliceJob -> ()
    _listed = \case
        Builds -> ()
        Fixes _ -> ()

{- | The plan's fix slices not yet settled, in its order, each with the
problems it fixes: a merged or dropped one is no longer live.
-}
liveFixes :: SliceWork -> [(SliceId, NonEmpty Problem)]
liveFixes work =
    [ (slice.id, problems)
    | slice <- Work.nodesOf kind work
    , not (Work.settledAt kind work slice.id)
    , Fixes problems <- [slice.job]
    ]

-- | The command that drops this slice from the plan.
dropCommand :: SliceId -> Text
dropCommand slice = "state slice drop " <> sliceIdText slice

{- | A worker per slice, of the role its job takes ('roleOf'), as a span.
Its caps by Fuel: live slices per plan, retries of a version and successors
of a version ('retries', 'successors').
-}
kind :: Kind AsSpan SliceId Slice Merged
kind =
    Kind
        { noun = "slice"
        , workers = Set.fromList (map roleOf everyJob)
        , runsAs =
            AsSpan
                { respawns = PerVersion {retries, successors}
                , perPlan = PerFuel {low = 36, balanced = 48, max = Work.perPlanAtMax}
                , inFlight = Unbounded
                }
        , key = (.id)
        , after = (.deps)
        , buildsOn = const []
        , withAfter = \deps slice -> slice {deps}
        , -- A span is no child run: no child takes a slice.
          childNode = const Untasked
        , settles = \(Merged _) -> OnceIdle
        , finishedAs = Awaited
        , enables = \(Merged _) -> True
        , releases = OnDone
        , seed = []
        }

-- | A slice version's retries by Fuel: its workers sent after one failed or was stopped.
retries :: PerFuel Natural
retries = PerFuel {low = 1, balanced = 2, max = 5}

-- | A slice version's successors by Fuel: its workers sent after one handed it over unfinished.
successors :: PerFuel Natural
successors = PerFuel {low = 3, balanced = 6, max = 20}

-- | A slice as the lead reads it: @slice S1@.
sliceText :: SliceId -> Text
sliceText = ((kind.noun <> " ") <>) . sliceIdText

{- | A slice added at seq @n@ joins the plan, last: refused under an id the
plan has or had, naming a slice it lacks, or past the plan's cap at this Fuel.
-}
added ::
    Fuel -> Natural -> Slice -> SliceWork -> Either (SpanRefusal SliceId) SliceWork
added = Work.grow kind

{- | The slice of its id is this one from here on, at any step: refused for a
slice the plan lacks, a dependency it lacks, or a cycle.
-}
changed :: Slice -> SliceWork -> Either (SpanRefusal SliceId) SliceWork
changed slice = first SpanGraph . Work.edit kind (Change slice)

{- | The slice leaves the plan, its id never used again: refused while its
worker runs unstopped, or a live slice waits on it.
-}
dropped :: SliceId -> SliceWork -> Either (SpanRefusal SliceId) SliceWork
dropped = Work.dropSpan kind

{- | A worker sent to the slice or stopped ('Work.sent', 'Work.halt'), the
slice merged at its live version, this write's stamp deciding over an
earlier merge of it, or its worktree cut, the latest one kept.
-}
moved ::
    Fuel ->
    Stamp ->
    SliceId ->
    SliceMove ->
    SliceWork ->
    Either (SpanRefusal SliceId) SliceWork
moved fuel stamp slice move work = case move of
    WorkerSent version -> Work.sent kind fuel slice (Revision version) work
    WorkerStopped -> first SpanGraph (Work.halt kind slice work)
    WorkerEnded version ending _ ->
        Work.ended kind slice (Revision version) (endingOf ending) work
    SliceMerged sha _ ->
        Work.record stamp slice (Work.versionOf work slice) (Merged sha) work
            <$ first SpanGraph (Work.known kind slice work)
    WorktreeCut worktree ->
        work {Work.notes = Map.insert slice worktree work.notes}
            <$ first SpanGraph (Work.known kind slice work)

{- | The move holds already on a live slice, so recording it again logs
nothing: a worker's move leaves the slice's work as it is ('moved'), or
the slice merged at this commit. A slice the plan lacks holds nothing: the
record is refused.
-}
holds :: Fuel -> SliceId -> SliceMove -> SliceWork -> Bool
holds fuel slice move work = case (Work.known kind slice work, move) of
    (Left _, _) -> False
    -- A merge writes its stamp even at the same commit, so its status decides.
    (Right _, SliceMerged sha _) -> Work.statusOf work slice == Just (Merged sha)
    (Right _, WorkerSent _) -> unchanged
    (Right _, WorkerStopped) -> unchanged
    (Right _, WorkerEnded {}) -> unchanged
    (Right _, WorktreeCut _) -> unchanged
  where
    -- Only a merge reads the stamp.
    unchanged = moved fuel (Stamp 0) slice move work == Right work

-- | A hand-back's ending as the work graph counts it.
endingOf :: SliceEnding -> Ending
endingOf = \case
    BriefDone -> Completed
    BriefFailed -> Failed
    BriefHandedOver -> HandedOver

-- | The slice's brief version a worker sent now is briefed at.
liveVersion :: SliceWork -> SliceId -> Natural
liveVersion work slice = case Work.versionOf work slice of
    Revision version -> version

{- | The version a hand-back that names none is for: the one its latest
running worker was briefed at, else the live one.
-}
briefedAt :: SliceWork -> SliceId -> Natural
briefedAt work slice = case runningAt work slice of
    Just (Revision version) -> version
    Nothing -> liveVersion work slice

{- | The version the slice's newest running worker was briefed at: a
restart's runs beside the old one until its stop.
-}
runningAt :: SliceWork -> SliceId -> Maybe Revision
runningAt work slice =
    listToMaybe
        [ attempt.briefed
        | attempt <- reverse (Work.attemptsOf work slice)
        , attempt.life == Runs
        ]

{- | The lines an implementer's brief opens with: the slice it works and
the version of the slice's brief, which its hand-back names on a @Brief:@
line. The spawn and hand-back hooks read them back ('briefSlice',
'briefVersion') from the spawn's prompt.
-}
briefHead :: SliceId -> Natural -> [Text]
briefHead slice version = ["Slice: " <> sliceIdText slice, briefLine version]

-- | The @Brief: v<n>@ line naming this version, in a brief and a hand-back ('parseVersion').
briefLine :: Natural -> Text
briefLine version = "Brief: v" <> tshow version

{- | The slice a worker of this family works, by its first @Slice: <id>@
line ('briefHead'), whichever slice worker's family it is: with the plan in
hand, 'sliceWorked' checks the slice's job takes it.
-}
briefSlice :: AgentRole -> Text -> Maybe SliceId
briefSlice =
    Work.briefNode kind "Slice:" (either (const Nothing) Just . parseSliceId)

{- | The slice a worker of this family works by its brief ('briefSlice'),
unless the plan holds that slice for another role's job ('roleOf'). A slice
the plan lacks is still named, so its record is refused by name.
-}
sliceWorked :: SliceWork -> AgentRole -> Text -> Maybe SliceId
sliceWorked work family brief =
    mfilter
        (all ((== family) . roleOf . (.job)) . Work.lookupNode kind work)
        (briefSlice family brief)

-- | The version a prompt's @Brief: v<n>@ line names, its first such line ('briefHead').
briefVersion :: Text -> Maybe Natural
briefVersion = listToMaybe . mapMaybe parseVersion . Work.linesAfter "Brief:"

-- | A brief version as a @Brief:@ line spells it: @v@ and a number from 1.
parseVersion :: Text -> Maybe Natural
parseVersion raw = case Text.Read.decimal <$> Text.stripPrefix "v" (Text.strip raw) of
    Just (Right (version, "")) | version > 0 -> Just version
    _ -> Nothing

-- | The slice's worktree as the lead last cut it ('moved').
worktreeOf :: SliceWork -> SliceId -> Maybe AbsPath
worktreeOf work slice = Map.lookup slice work.notes

{- | The commits the slice's workers worked from and to, in these lines: its
first worker's base and the head its last ended worker left. None until
both are known. A worker steered here by a rebase brings the rebase's
commits along.
-}
revisionsIn :: (Foldable t) => SliceId -> t Envelope -> Maybe (Sha, Sha)
revisionsIn slice logged =
    (,)
        <$> listToMaybe [base | (_, InRepo _ base) <- workers]
        <*> listToMaybe
            ( reverse
                [ head'
                | line <- toList logged
                , SpanEnded span' _ _ (Just head') <- [line.event]
                , span' `elem` map fst workers
                ]
            )
  where
    workers :: [(SpanId, Checkout)]
    workers =
        [ (span', start.checkout)
        | (span', start) <- spansOf logged
        , briefSlice start.family start.brief == Just slice
        ]

{- | Where a live slice stands, as the lead acts on it at @implement@. Its
brief's live version is 'liveVersion'.
-}
data Standing
    = -- | Its branch merged into the PR branch at this commit.
      MergedAt Sha
    | -- | A worker completed its live version: the lead merges its branch.
      Built
    | -- | A worker runs on its live version.
      RunsLive
    | -- | A worker runs on an older version: its brief changed since.
      RunsStale
    | -- | It waits on these slices to merge.
      Waits (NonEmpty SliceId)
    | -- | A worker may be sent to it now.
      Sendable Sending
    | -- | No worker may be sent to its live version at the run's Fuel.
      Spent Spent
    deriving stock (Eq, Show)

-- | The worker a slice takes now.
data Sending
    = -- | Its first.
      Fresh
    | {- | One for the live version after a worker took an older one, from
      that worker's commit.
      -}
      Rebriefed
    | -- | Another after a worker of the live version failed or was stopped.
      Retry Count
    | {- | Another after a worker of the live version handed it over
      unfinished, from its commit.
      -}
      Successor Count
    deriving stock (Eq, Show)

-- | Which cap of the live version is spent, and its size at the run's Fuel.
data Spent = RetriesOut Natural | SuccessorsOut Natural | AttemptsOut Natural
    deriving stock (Eq, Show)

-- | The how-manyth retry or successor this one is, of the cap at the run's Fuel.
data Count = Count {nth :: Natural, cap :: Natural}
    deriving stock (Eq, Show)

-- | Where the slice stands in its plan at this Fuel.
standing :: Fuel -> SliceWork -> Slice -> Standing
standing fuel work slice =
    case ( Work.statusOf work slice.id
         , Work.closed kind fuel work slice.id live
         , runningAt work slice.id
         , NonEmpty.nonEmpty (filter (not . Work.enabled kind work) slice.deps)
         ) of
        (Just (Merged sha), _, _, _) -> MergedAt sha
        (Nothing, Just VersionCompleted, _, _) -> Built
        (Nothing, _, Just briefed, _)
            | briefed == live -> RunsLive
            | otherwise -> RunsStale
        (Nothing, _, Nothing, Just deps) -> Waits deps
        (Nothing, Just RetriesSpent, Nothing, Nothing) -> Spent (RetriesOut retryCap)
        (Nothing, Just SuccessorsSpent, Nothing, Nothing) -> Spent (SuccessorsOut successorCap)
        -- A slice's workers are capped per version: it never spends a cap in all.
        (Nothing, Just (AttemptsSpent most), Nothing, Nothing) -> Spent (AttemptsOut most)
        (Nothing, Nothing, Nothing, Nothing) -> Sendable sending
  where
    live = Work.versionOf work slice.id
    attempts = Work.attemptsOf work slice.id
    retryCap = atFuel fuel retries
    successorCap = atFuel fuel successors
    sending = case (reverse (Work.endingsAt work slice.id live), attempts) of
        (ending : _, _)
            | Work.retried ending ->
                Retry (Count (Work.retriesAt work slice.id live) retryCap)
            | otherwise ->
                Successor (Count (Work.successorsAt work slice.id live) successorCap)
        ([], []) -> Fresh
        ([], _ : _) -> Rebriefed
