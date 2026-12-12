{- | A review as its run's log holds it: the sources gathered, the shards
the diff is split into, the files each reviewer read, the findings raised
and the lead's latest decision on each. The fold's transitions over it, and
the view the posted review shows ("State.Review.Render").
-}
module State.Review.Log (
    ReviewLog (..),
    empty,
    Logged (..),
    RaisedIn (..),
    Raise (..),
    raisedConcern,
    currentRound,
    Triage (..),
    Refusal (..),
    gathered,
    gatherComplete,
    planned,
    plannable,
    maxShardFiles,
    waitsOn,
    shardDropped,
    deferred,
    deferrable,
    skip,
    toPlan,
    toCover,
    slotShards,
    planHolds,
    unassigned,
    covers,
    Remaining (..),
    remaining,
    uncovered,
    freshFindingIds,
    judged,
    handedBack,
    shardPath,
    shardOrder,
    OrderedShard (..),
    reviewed,
    raised,
    raisedBy,
    raiseFrom,
    LoggedConcern (..),
    ConcernState (..),
    concerned,
    concernDropped,
    causeOwned,
    openConcerns,
    triaged,
    TriageRefusal (..),
    LineAtHead (..),
    discards,
    falsePositives,
    triageRefusal,
    reviewedHead,
    Settled,
    decided,
    settled,
    untriaged,
    Staffing (..),
    SlotStanding (..),
    reviewView,
    shortfalls,
    diffOf,
    diffFiles,
    hunks,
    ShardRef (..),
    shardRefText,
    Shard (..),
    ShardScope (..),
    ReadOf (..),
    SourceOrigin (..),
    researchOrigin,
    shardsWait,
    sourceOriginText,
    Source (..),
    SourceKind (..),
    sourceKind,
    sourceKindText,
    BodyKind (..),
    bodyKindText,
    Diff (..),
    DiffFile (..),
    Change (..),
    ChangeCase (..),
    changeCase,
    changeCaseText,
) where

import Data.Either (partitionEithers)
import Data.Foldable (maximumBy, toList, traverse_)
import Data.Graph (flattenSCC, stronglyConnComp)
import Data.List.NonEmpty (NonEmpty (..), nonEmpty)
import Data.Map.Strict (Map)
import Data.Map.Strict qualified as Map
import Data.Maybe (fromMaybe, listToMaybe, mapMaybe)
import Data.Ord (comparing)
import Data.Set (Set)
import Data.Set qualified as Set
import Data.Text (Text)
import Data.Text qualified as Text
import State.Category.Fuel (Fuel)
import State.LineCounts (Lines)
import State.Requirement.Id (RequirementId)
import State.Review.BodyKind (BodyKind (..), bodyKindText)
import State.Review.Cause (CauseId, Listing, Owner, noListing)
import State.Review.Cause qualified as Cause
import State.Review.Finding (
    Category (Requirement),
    ConcernId (..),
    Coverage (..),
    Decision (..),
    Discard (..),
    DiscardReason (..),
    DropReason (..),
    FileAt (..),
    Finding (..),
    FindingId (..),
    FindingNo,
    Line,
    LineCount,
    Path,
    Round,
    Shortfall (..),
    Undecided (..),
    enoughCoverage,
    findingNoPast,
    findingNosPast,
    firstRound,
    newDecision,
    nextRound,
    parseNewDecision,
    parsePath,
    pastEnd,
    pathText,
 )
import State.Review.Handback (Concern)
import State.Review.Render (Hunk, Hunks, ReviewView (..), RunFacts)
import State.Review.Reviewer (ReviewerId (..))
import State.Review.Seed (Tiered, reachOf)
import State.Review.Skip (Filter, Skip (..))
import State.Review.Slot (ShardRef (..), Slot (..), shardRefText, slotReads)
import State.Run.Id (ShardId, SpanId, seamsShard)
import State.Step.Artifact (Branch, Judgement, NonBlank, Sha, Url)

-- | A review run's log of its review: empty before its first review event.
data ReviewLog = ReviewLog
    { sources :: Map SourceKind (SourceOrigin, Source)
    -- ^ Each kind gathered once a round: only 'gathered' writes it, so a key matches its source's kind.
    , plan :: Map ShardId Shard
    -- ^ The shards the lead split the diff into: none when it reviews the diff whole.
    , deferred :: Map Path NonBlank
    -- ^ The paths whose files of the diff the lead left out of the plan, and why ('skip').
    , coverage :: Map Slot (Set Path)
    -- ^ The files each reviewer read in each shard it reviewed.
    , rejected :: Map Slot NonBlank
    -- ^ Why the kernel rejected each slot's latest hand-back: none once a later one is taken ('handedBack').
    , found :: Map FindingId Logged
    , concerns :: Map ConcernId LoggedConcern
    -- ^ What reviewers' hand-backs said that the kernel did not read: apart from 'found', as a concern has no place nor severity.
    , judged :: Map RequirementId (Judgement, NonBlank)
    -- ^ The latest reviewer's judgement of each requirement, and its reason.
    , causes :: Listing
    -- ^ The causes the risk's skeptics listed: none in a log older than causes.
    , owners :: Map CauseId Owner
    -- ^ The latest owner the lead gave each listed cause ('causeOwned').
    }
    deriving stock (Eq, Show)

empty :: ReviewLog
empty =
    ReviewLog
        { sources = Map.empty
        , plan = Map.empty
        , deferred = Map.empty
        , coverage = Map.empty
        , rejected = Map.empty
        , found = Map.empty
        , concerns = Map.empty
        , judged = Map.empty
        , causes = noListing
        , owners = Map.empty
        }

-- | A reviewer's concern as its hand-back left it, in the slot it came from, and how the lead settled it.
data LoggedConcern = LoggedConcern {slot :: Slot, concern :: Concern, settling :: ConcernState}
    deriving stock (Eq, Show)

{- | Where the lead stands on a concern: not settled yet, settled by the
findings it raised from it, or discarded for a reason, as a new finding is.
-}
data ConcernState = Open | RaisedAs (NonEmpty FindingId) | DroppedFor Discard
    deriving stock (Eq, Show)

-- | A finding as raised, where it was raised, and the lead's call on it.
data Logged = Logged {finding :: Finding FindingId, place :: RaisedIn, triage :: Triage}
    deriving stock (Eq, Show)

{- | Where a finding was raised: in a shard this round, or by an earlier
round, the latest that posted it, as gather reads it back from the PR.
This round's names the span of the reviewer's worker that raised it, as
the writer knew it: none for one the lead raised from a concern, a
hand-back piped in by hand or an older log. An earlier round's names no
span of this run.
-}
data RaisedIn = ThisRound ShardRef (Maybe SpanId) | PostedIn Round
    deriving stock (Eq, Show)

{- | Who raised a finding: a reviewer or an earlier round, where it says
('RaisedIn'); or the lead, from the concern of this number that the
finding's own reviewer left in its round. That concern's slot is its place,
so no raise can name a place or a concern that contradicts the other.
-}
data Raise = At RaisedIn | FromConcern FindingNo
    deriving stock (Eq, Show)

-- | The concern a raise 'FromConcern' this number names, of the finding's round and reviewer.
raisedConcern :: FindingId -> FindingNo -> ConcernId
raisedConcern fid = ConcernId fid.round fid.reviewer

-- | The lead's latest call on a finding: a re-triage replaces it.
data Triage = Untriaged | Triaged Decision
    deriving stock (Eq, Show)

data Refusal
    = -- | A decision on a finding the review never raised.
      UnknownFinding FindingId
    | -- | Another finding under an id a finding holds already: an id is raised once.
      FindingTaken FindingId
    | -- | Another shard under an id a shard holds already: an id is planned once.
      ShardTaken ShardId
    | {- | A file read or a finding raised in a shard the lead never planned,
      or a shard planned after one it has not.
      -}
      UnknownShard ShardId
    | -- | A shard dropped while these shards wait on it: they are dropped first.
      ShardNeeded ShardId (NonEmpty ShardId)
    | {- | A shard dropped while these live reviewers' slots sit on it: a
      locked one is never dropped, so it stays.
      -}
      ShardReviewed ShardId (NonEmpty Slot)
    | -- | A plan that leaves these files of the diff to plan ('toPlan') in no shard.
      Unassigned (NonEmpty Path)
    | -- | A plan assigning these paths, which cover no file of the diff.
      Unmatched (NonEmpty Path)
    | -- | A plan of these two or more shards with no 'seamsShard' to review where they meet.
      SeamsMissing (NonEmpty Shard)
    | {- | A shard that 'startsFirst' planned after named shards: it starts
      with the first reviewers, so it names none. The name predates
      headless reviews, whose shards all start first.
      -}
      SeamsAfter Shard
    | -- | A shard planned after 'seamsShard', which reviews alongside every shard: none waits on it.
      AfterSeams Shard
    | -- | A 'seamsShard' planned tests-only: it reviews where shards meet, whole.
      SeamsTests Shard
    | {- | A read of these files of the diff to plan ('toPlan'), more than
      'maxShardFiles': a shard's, or the whole diff's while no shard is
      planned. Its reviewers could not read them all.
      -}
      ShardTooLarge ReadOf (NonEmpty Path)
    | -- | A shard porting code from these paths, neither in the checkout nor deleted by the diff.
      PortsMissing Shard (NonEmpty Path)
    | -- | A deferral of a path that covers no file of the diff a reviewer would read ('toCover').
      NothingToDefer Path
    | -- | A deferral of a path deferred already for another reason: a path is deferred once.
      DeferredTwice Path
    | {- | A review that reads the diff whole and in planned shards: a
      whole-diff read or finding once a shard is planned, or a shard planned
      after one.
      -}
      MixedShards
    | -- | Another source of a kind the round gathered already, of either origin: a kind is gathered once.
      GatheredTwice SourceKind
    | -- | A gather that ends with these kinds of source missing: a review reads every kind.
      GatherIncomplete (NonEmpty SourceKind)
    | {- | A finding raised this round under an id of another round: a
      finding raised now is the current round's.
      -}
      NotThisRound FindingId
    | {- | A finding raised this round dropped as fixed or refuted: nothing
      changed since it was raised, so the lead keeps it or rejects it.
      -}
      NotNew FindingId
    | -- | A triage or hand-back while these findings or concerns have no decision: the review decides each.
      Unsettled (NonEmpty Undecided)
    | -- | A raise from or a drop of a concern no reviewer's hand-back left.
      UnknownConcern ConcernId
    | -- | A raise from or a drop of a concern the lead settled already: it is settled once.
      ConcernSettled ConcernId
    | -- | An owner given to a cause the review's skeptics never listed.
      UnknownCause CauseId
    deriving stock (Eq, Show)

{- | The source joins the log under its kind. The same source of the same
origin again, as a retried write logs it, is a no-op.
-}
gathered :: SourceOrigin -> Source -> ReviewLog -> Either Refusal ReviewLog
gathered origin source log' =
    (\sources -> log' {sources})
        <$> loggedOnce (GatheredTwice kind) id kind (origin, source) log'.sources
  where
    kind = sourceKind source

-- | Refused, naming them, while any kind of source is missing: a gather is total.
gatherComplete :: ReviewLog -> Either Refusal ()
gatherComplete log' =
    case nonEmpty (filter (`Map.notMember` log'.sources) [minBound .. maxBound]) of
        Nothing -> Right ()
        Just missing -> Left (GatherIncomplete missing)

{- | A shard joins the plan, after shards the plan holds, unless a file was
read or a finding raised in the whole diff. The same shard again is a
no-op. As each waits only on shards planned before it, and 'seamsShard' on
none ('waitsOn'), the plan has no cycle.
-}
planned :: Shard -> ReviewLog -> Either Refusal ReviewLog
planned shard log'
    | readWhole = Left MixedShards
    | otherwise =
        (\plan -> log' {plan})
            <$> loggedOnce (ShardTaken shard.id) id shard.id shard log'.plan
            <* traverse_ (\after -> inPlan (Planned after) log'.plan) shard.after
  where
    readWhole =
        any ((== WholeDiff) . (.shard)) (Map.keys log'.coverage)
            || any (wholeDiff . (.place)) log'.found
    wholeDiff = \case
        ThisRound ref _ -> ref == WholeDiff
        PostedIn _ -> False

{- | Refused for a shard @state shard add@ must not plan: one that
'startsFirst' after named shards, a shard after 'seamsShard', a tests-only
'seamsShard', one covering more than 'maxShardFiles' files of the diff to
plan ('shardFiles'), or one porting from a path neither in the checkout,
as the caller read it (@onDisk@), nor covering a file the diff deletes.
Checked as the shard is added, never in the fold, so an older log, whose
shards named any @--after@ and held any number of files, replays.
-}
plannable :: (Path -> Bool) -> Shard -> ReviewLog -> Either Refusal ()
plannable onDisk shard log'
    | startsFirst log' shard.id, not (null shard.after) = Left (SeamsAfter shard)
    | seamsShard `elem` shard.after = Left (AfterSeams shard)
    | shard.id == seamsShard, TestsOnly <- shard.scope = Left (SeamsTests shard)
    | Just missing <- nonEmpty (filter (not . ported) shard.ports) =
        Left (PortsMissing shard missing)
    | otherwise = readable (ReadShard shard) (shardFiles log' shard)
  where
    ported path = onDisk path || any (covers path) deleted
    deleted = [file.path | file <- diffFiles log', file.change == Deleted]

{- | Whether a shard starts with the first reviewers, so @state shard add@
refuses its @--after@: 'seamsShard' always, any shard where 'shardsWait'
does not hold.
-}
startsFirst :: ReviewLog -> ShardId -> Bool
startsFirst log' shard = shard == seamsShard || not (shardsWait log')

{- | Whether this review's shards may wait on the findings of others
(@--after@): only under an engineer run, whose research it inherits
('researchOrigin'). A headless review's waiting slots cost minutes and
kept no finding (#838), so there every shard starts first.
-}
shardsWait :: ReviewLog -> Bool
shardsWait log' = case researchOrigin log' of
    Inherited -> True
    Gathered -> False

{- | Refused when a read holds more than 'maxShardFiles' files. A deferral
only shrinks a read, as none is undone, so a read that fits stays so.
-}
readable :: ReadOf -> [Path] -> Either Refusal ()
readable read' files = case nonEmpty files of
    Just some | length some > maxShardFiles -> Left (ShardTooLarge read' some)
    _ -> Right ()

-- | What one reviewer reads whole: the diff while no shard is planned, or a shard.
data ReadOf = ReadWhole | ReadShard Shard
    deriving stock (Eq, Show)

{- | The most files of the diff a shard covers: a reviewer reads its whole
shard within its tool-call budget and still follows related code.
-}
maxShardFiles :: Int
maxShardFiles = 12

{- | The shards a planned shard waits on: none for 'seamsShard', whatever
@after@ an older kernel stored for it, so it starts with the first
reviewers; else its own @after@.
-}
waitsOn :: Shard -> [ShardId]
waitsOn shard
    | shard.id == seamsShard = []
    | otherwise = shard.after

{- | The shard leaves the plan, refused while another waits on it or any of
these live reviewers' slots sits on it. Dropping one the plan lacks holds
already.
-}
shardDropped :: [Slot] -> ShardId -> ReviewLog -> Either Refusal ReviewLog
shardDropped live shard log' =
    case ( nonEmpty
            [ other.id
            | other <- Map.elems log'.plan
            , shard `elem` waitsOn other
            ]
         , nonEmpty [slot | slot <- live, slot.shard == Planned shard]
         ) of
        (Just waiting, _) -> Left (ShardNeeded shard waiting)
        (Nothing, Just sitting) -> Left (ShardReviewed shard sitting)
        (Nothing, Nothing) -> Right log' {plan = Map.delete shard log'.plan}

{- | The diff's files under the path leave the plan for this reason
('skip'). The same deferral again is a no-op; another reason for the path
is refused, so any order of the deferrals gives the same log.
-}
deferred :: Path -> NonBlank -> ReviewLog -> Either Refusal ReviewLog
deferred path reason log' =
    (\deferred' -> log' {deferred = deferred'})
        <$> loggedOnce (DeferredTwice path) id path reason log'.deferred

{- | Refused for a deferral @state shard defer@ must not log: of a path that
covers no file a reviewer would read ('toCover'). Checked as it is recorded,
never in the fold, so every log replays.
-}
deferrable :: Path -> ReviewLog -> Either Refusal ()
deferrable path log'
    | any (covers path) (toCover log') = Right ()
    | otherwise = Left (NothingToDefer path)

{- | Why the file is out of the plan, if it is: a filter's mark first, else
the reason of the longest deferred path covering it ('covers'). Paths that
cover one file differ in length, so the order of the deferrals never
matters.
-}
skip :: Map Path NonBlank -> DiffFile -> Maybe Skip
skip deferrals file = case file.filtered of
    Just kind -> Just (Filtered kind)
    Nothing ->
        Deferred . snd . maximumBy (comparing (Text.length . pathText . fst))
            <$> nonEmpty
                [entry | entry@(path, _) <- Map.toList deferrals, covers path file.path]

{- | The diff's files the lead plans shards over: none out of the plan
('skip'), nor deleted, which holds no line to read.
-}
toPlan :: ReviewLog -> [Path]
toPlan log' =
    [ file.path
    | file <- diffFiles log'
    , file.change /= Deleted
    , Nothing <- [skip log'.deferred file]
    ]

{- | The diff's files a review's coverage counts: none a filter marked, nor
deleted. A deferred file counts, so deferring never raises coverage.
-}
toCover :: ReviewLog -> [Path]
toCover log' =
    [ file.path
    | file <- diffFiles log'
    , file.change /= Deleted
    , Nothing <- [file.filtered]
    ]

-- | The files to plan ('toPlan') the shard's assigned paths cover.
shardFiles :: ReviewLog -> Shard -> [Path]
shardFiles log' shard = filter (\path -> any (`covers` path) shard.assigned) (toPlan log')

{- | The planned shards a slot reads, its own first: a paired lane's next
shard too ('slotReads'). None for the whole diff or a shard the plan lacks.
-}
slotShards :: ReviewLog -> Slot -> Maybe (NonEmpty Shard)
slotShards log' slot =
    traverse
        planned'
        ( slotReads
            (reachOf slot.reviewer)
            [ordered.ref | ordered <- toList (shardOrder log')]
            slot.shard
        )
  where
    planned' = \case
        Planned shard -> Map.lookup shard log'.plan
        WholeDiff -> Nothing

{- | The laws a plan of shards keeps as its reviewers are planted: every
file of the diff in some shard, every path assigned covering a file of it,
and a plan of two or more holding 'seamsShard'. A plan of no shard
reviews the whole diff, so it holds while one reviewer reads it whole
('maxShardFiles'); a review that gathered no diff index has no file to
cover. Checked as @review_plan.done@ is recorded, never in the fold, so
every log replays.
-}
planHolds :: ReviewLog -> Either Refusal ()
planHolds log' = case Map.elems log'.plan of
    [] -> readable ReadWhole (toPlan log')
    shards@(first : rest) -> diffCovered shards *> seamsPlanned (first :| rest)
  where
    diffCovered shards = case diffOf log' of
        Just diff ->
            refusedFor Unmatched (unmatched diff.files shards)
                *> refusedFor Unassigned (unassigned (toPlan log') shards)
        Nothing -> Right ()
    seamsPlanned shards = case shards of
        _ :| _ : _ | seamsShard `notElem` fmap (.id) shards -> Left (SeamsMissing shards)
        _ -> Right ()
    refusedFor refusal = maybe (Right ()) (Left . refusal) . nonEmpty

{- | The files of the diff to plan ('toPlan') that no shard's assigned path
covers ('covers'). Shards may overlap.
-}
unassigned :: [Path] -> [Shard] -> [Path]
unassigned files shards =
    [ path
    | path <- files
    , not (any (any (`covers` path) . (.assigned)) shards)
    ]

-- | The paths assigned that cover no file of the diff, generated or not.
unmatched :: [DiffFile] -> [Shard] -> [Path]
unmatched files shards =
    [ assigned
    | shard <- shards
    , assigned <- toList shard.assigned
    , not (any (covers assigned . (.path)) files)
    ]

{- | An assigned path covers a file: the file itself, or a directory
holding it, at a @/@ boundary as a git pathspec does, so @api@ covers
@api/x.hs@ and never @apix.hs@.
-}
covers :: Path -> Path -> Bool
covers assigned file =
    pathText assigned == pathText file
        || (pathText assigned <> "/") `Text.isPrefixOf` pathText file

{- | A path a shard assigns or reads, as the lead writes it: relative to the
repository's root, a trailing @/@ dropped. Refused with an empty segment
(a leading @/@ or @//@), a @.@ or a @..@ one, or what 'parsePath' refuses.
-}
shardPath :: Text -> Maybe Path
shardPath raw
    | any (`elem` ["", ".", ".."]) (Text.splitOn "/" trimmed) = Nothing
    | otherwise = parsePath trimmed
  where
    trimmed = fromMaybe raw (Text.stripSuffix "/" raw)

{- | The review's shards in dependency order, each with its scope, after
the shards it waits on and with them: the whole diff alone while the plan
has none.
-}
shardOrder :: ReviewLog -> NonEmpty OrderedShard
shardOrder log' =
    case nonEmpty
        ( concatMap
            flattenSCC
            ( stronglyConnComp
                [ ( OrderedShard (Planned shard.id) shard.scope (map Planned waits)
                  , shard.id
                  , waits
                  )
                | shard <- Map.elems log'.plan
                , let waits = waitsOn shard
                ]
            )
        ) of
        Nothing -> OrderedShard WholeDiff Whole [] :| []
        Just ordered -> ordered

-- | A shard as 'shardOrder' lists it: its slot reference, scope and the shards it waits on.
data OrderedShard = OrderedShard
    { ref :: ShardRef
    , shardScope :: ShardScope
    , waitsFor :: [ShardRef]
    }
    deriving stock (Eq, Show)

{- | The round this review is: one past the latest round that posted on the
PR, its summary or an earlier finding, else the first. An older kernel's log
holds no summary round, so it counts the findings' alone.
-}
currentRound :: ReviewLog -> Round
currentRound log' =
    maybe
        firstRound
        nextRound
        ( maximumMay
            ( [posted | Logged {place = PostedIn posted} <- Map.elems log'.found]
                <> [posted | Just diff <- [diffOf log'], Just posted <- [diff.lastPosted]]
            )
        )
  where
    maximumMay = fmap maximum . nonEmpty

-- | The diff the round gathered, once it has.
diffOf :: ReviewLog -> Maybe Diff
diffOf log' = case Map.lookup DiffIndexKind log'.sources of
    Just (_, DiffIndex diff) -> Just diff
    Just (_, Body _ _) -> Nothing
    Nothing -> Nothing

{- | The reviewer read the file in the shard: the whole diff while none is
planned, or a planned one. Coverage is a set: any order or repeat of the same reads gives the
same coverage.
-}
reviewed ::
    ReviewerId -> ShardRef -> Path -> ReviewLog -> Either Refusal ReviewLog
reviewed reviewer shard path log' =
    log'
        { coverage =
            Map.insertWith
                Set.union
                (Slot reviewer shard)
                (Set.singleton path)
                log'.coverage
        }
        <$ inPlan shard log'.plan

{- | Whether a slot's next attempt is told the files left to read: a locked
lane's slot on a planned shard reads every file assigned it, so a successor
takes what its attempts left ('remaining'). A requirement group's slot and a
lane reading the whole diff never hand over: they read what their calls
allow, and their coverage is taken as they claim it.
-}
data Remaining = NeverHandsOver | Remaining (Set Path)
    deriving stock (Eq, Show)

{- | The files the slot's attempts have left to read, if it hands over
('Remaining'): each file to plan of its shards ('shardFiles'), less every
file an attempt of the slot read. A slot on a shard the plan lacks never
hands over.
-}
remaining :: Slot -> ReviewLog -> Remaining
remaining slot log' = case (slot.reviewer, slotShards log' slot) of
    (LaneId _, Just shards) ->
        Remaining
            ( Set.fromList (foldMap (shardFiles log') shards)
                `Set.difference` Map.findWithDefault Set.empty slot log'.coverage
            )
    (LaneId _, Nothing) -> NeverHandsOver
    (GroupId _, _) -> NeverHandsOver

{- | The ids this round's findings of the reviewer take next, ascending from
one past the highest it holds in any shard or attempt: numbered in order,
an attempt's findings keep the reviewer's numbers unique and dense.
-}
freshFindingIds :: ReviewerId -> ReviewLog -> [FindingId]
freshFindingIds reviewer log' =
    map
        (FindingId round' reviewer)
        ( findingNosPast
            [ fid.n
            | fid <- Map.keys log'.found
            , fid.round == round'
            , fid.reviewer == reviewer
            ]
        )
  where
    round' = currentRound log'

{- | A reviewer's judgement of a requirement in its slot, and why, from here
on: the latest wins. Refused, as a read is, in a shard the plan lacks.
-}
judged ::
    Slot ->
    RequirementId ->
    Judgement ->
    NonBlank ->
    ReviewLog ->
    Either Refusal ReviewLog
judged slot rid judgement reason log' =
    log' {judged = Map.insert rid (judgement, reason) log'.judged}
        <$ inPlan slot.shard log'.plan

{- | A slot's attempt ended on a hand-back, rejected for this reason, if it
was: the slot's next attempt reads it ('State.Review.Packet.packet').
-}
handedBack :: Slot -> Maybe NonBlank -> ReviewLog -> ReviewLog
handedBack slot rejection log' =
    log' {rejected = Map.alter (const rejection) slot log'.rejected}

{- | The finding joins the log untriaged: raised by a reviewer in a shard
this round, the whole diff while none is planned or a planned one, or
posted by an earlier round, which no shard of this one holds. The same
finding raised the same way again, as a retried write logs it, is a no-op:
it keeps its decision.
-}
raised :: RaisedIn -> Finding FindingId -> ReviewLog -> Either Refusal ReviewLog
raised raisedIn finding log' =
    inThisRound
        *> ( (\found -> log' {found})
                <$> loggedOnce
                    (FindingTaken finding.id)
                    (\logged -> (logged.finding, logged.place))
                    finding.id
                    (Logged finding raisedIn Untriaged)
                    log'.found
           )
  where
    inThisRound = case raisedIn of
        ThisRound shard _
            | finding.id.round /= currentRound log' -> Left (NotThisRound finding.id)
            | otherwise -> inPlan shard log'.plan
        PostedIn _ -> Right ()

{- | The finding joins the log as the raise says: as 'raised' logs it, or
from a concern in its slot's shard, which settles the concern
('raisedFrom'), by no span. Refused for a concern no hand-back left.
-}
raisedBy :: Raise -> Finding FindingId -> ReviewLog -> Either Refusal ReviewLog
raisedBy raise finding log' = case raise of
    At raisedIn -> raised raisedIn finding log'
    FromConcern n -> case Map.lookup cid log'.concerns of
        Nothing -> Left (UnknownConcern cid)
        Just logged ->
            raised (ThisRound logged.slot.shard Nothing) finding log'
                >>= raisedFrom cid finding.id
      where
        cid = raisedConcern finding.id n

{- | The findings the lead raises from an open concern, as 'raisedBy' logs
each: under its reviewer's next ids this round. Refused for a concern no
hand-back left, and for one settled already: a concern settles once, so a
second raise or a retried one changes nothing.
-}
raiseFrom ::
    ConcernId ->
    NonEmpty (Finding a) ->
    ReviewLog ->
    Either Refusal [(Raise, Finding FindingId)]
raiseFrom cid findings log' = case Map.lookup cid log'.concerns of
    Nothing -> Left (UnknownConcern cid)
    Just logged -> case logged.settling of
        Open ->
            Right
                [ (FromConcern cid.n, finding)
                | finding <-
                    zipWith (<$) (freshFindingIds logged.slot.reviewer log') (toList findings)
                ]
        RaisedAs _ -> Left (ConcernSettled cid)
        DroppedFor _ -> Left (ConcernSettled cid)

{- | The finding joins the findings the lead raised from the concern,
which settles it. Each finding of one raise joins it, and the same again is
a no-op: a second raise is refused before it is logged ('raiseFrom').
Refused for a concern no hand-back left, or one dropped.
-}
raisedFrom :: ConcernId -> FindingId -> ReviewLog -> Either Refusal ReviewLog
raisedFrom cid fid = settlingConcern cid $ \case
    Open -> Right (RaisedAs (fid :| []))
    RaisedAs fids
        | fid `elem` fids -> Right (RaisedAs fids)
        | otherwise -> Right (RaisedAs (fids <> (fid :| [])))
    DroppedFor _ -> Left (ConcernSettled cid)

{- | A slot's hand-back left this concern: it joins the log open, under the
reviewer's next concern number this round.
-}
concerned :: Slot -> Concern -> ReviewLog -> ReviewLog
concerned slot concern log' =
    log'
        { concerns =
            Map.insert
                (ConcernId round' slot.reviewer (findingNoPast taken))
                (LoggedConcern slot concern Open)
                log'.concerns
        }
  where
    round' = currentRound log'
    taken =
        [ cid.n
        | cid <- Map.keys log'.concerns
        , cid.round == round'
        , cid.reviewer == slot.reviewer
        ]

-- | The lead drops the open concern for a reason. Refused for a concern no hand-back left, or one settled.
concernDropped ::
    ConcernId -> Discard -> ReviewLog -> Either Refusal ReviewLog
concernDropped cid reason = settlingConcern cid $ \case
    Open -> Right (DroppedFor reason)
    RaisedAs _ -> Left (ConcernSettled cid)
    DroppedFor _ -> Left (ConcernSettled cid)

{- | The lead gives a listed cause this owner, in place of any before.
Refused for a cause the skeptics never listed.
-}
causeOwned :: CauseId -> Owner -> ReviewLog -> Either Refusal ReviewLog
causeOwned cid owner log'
    | cid `elem` map (.id) (Cause.causes log'.causes) =
        Right log' {owners = Map.insert cid owner log'.owners}
    | otherwise = Left (UnknownCause cid)

-- | The concern's state moved so; refused for a concern no hand-back left.
settlingConcern ::
    ConcernId ->
    (ConcernState -> Either Refusal ConcernState) ->
    ReviewLog ->
    Either Refusal ReviewLog
settlingConcern cid move log' = case Map.lookup cid log'.concerns of
    Nothing -> Left (UnknownConcern cid)
    Just logged ->
        (\settling -> log' {concerns = Map.insert cid logged {settling} log'.concerns})
            <$> move logged.settling

-- | Refused unless the shard is the whole diff of an empty plan, or one the plan holds.
inPlan :: ShardRef -> Map ShardId Shard -> Either Refusal ()
inPlan ref plan = case ref of
    WholeDiff
        | Map.null plan -> Right ()
        | otherwise -> Left MixedShards
    Planned shard
        | Map.member shard plan -> Right ()
        | otherwise -> Left (UnknownShard shard)

{- | The lead's call on the finding from here on: the latest wins, every
call stays in the log. A call on a finding raised this round parses as a
'NewDecision', and the parsed call is the one logged: nothing changed since
the finding was raised, so it is never fixed nor refuted.
-}
triaged :: FindingId -> Decision -> ReviewLog -> Either Refusal ReviewLog
triaged fid decision log' = case Map.lookup fid log'.found of
    Nothing -> Left (UnknownFinding fid)
    Just logged ->
        (\call -> log' {found = Map.insert fid logged {triage = Triaged call} log'.found})
            <$> case logged.place of
                ThisRound _ _ -> maybe (Left (NotNew fid)) (Right . newDecision) (parseNewDecision decision)
                PostedIn _ -> Right decision

{- | Why a triage's decisions do not hold, checked by the command before it
logs them: the fold takes any, so every log replays.
-}
data TriageRefusal
    = -- | A finding kept as showing this requirement not met, which is no live requirement the review checks.
      NoLiveRequirement Undecided RequirementId
    | -- | A duplicate of this finding, which neither this triage nor an earlier one keeps.
      DuplicateNotKept Undecided FindingId
    | -- | A false positive whose path holds no file at the reviewed head.
      NoFileAtHead Undecided Path
    | -- | A false positive whose line is past the end of its file, this long at the reviewed head.
      PastFileEnd Undecided Path Line LineCount
    deriving stock (Eq, Show)

-- | A false positive's evidence, beside its file at the reviewed head as git reads it.
data LineAtHead = LineAtHead {target :: Undecided, path :: Path, line :: Line, file :: FileAt}
    deriving stock (Eq, Show)

-- | Each discard of a triage's decisions on findings and its drops of concerns, in order.
discards ::
    [(FindingId, Decision)] -> [(ConcernId, Discard)] -> [(Undecided, Discard)]
discards findings concerns =
    [(OnFinding fid, discard) | (fid, Dropped (Discarded discard)) <- findings]
        <> [(OnConcern cid, discard) | (cid, discard) <- concerns]

-- | Each false positive's evidence the discards name, which the command reads at the reviewed head.
falsePositives :: [(Undecided, Discard)] -> [(Undecided, Path, Line)]
falsePositives given =
    [(target, path, line) | (target, Discard (FalsePositive path line) _) <- given]

{- | The first decision of a triage that does not hold, if any: a keep
whose requirement is not one of the live ones the review checks, as a
verdict's must be; a duplicate whose finding the triage's own decisions,
the last on it winning, or else the log, do not keep; or a false positive
whose line is not at the reviewed head. As a kept finding is never a
duplicate, no chain of duplicates cycles.
-}
triageRefusal ::
    -- | The live requirements the review checks, by id.
    [RequirementId] ->
    ReviewLog ->
    [(FindingId, Decision)] ->
    [(ConcernId, Discard)] ->
    [LineAtHead] ->
    Maybe TriageRefusal
triageRefusal live log' findings concerns atHead =
    listToMaybe
        ( [ NoLiveRequirement (OnFinding fid) rid
          | (fid, Kept _ (Requirement rid)) <- findings
          , rid `notElem` live
          ]
            <> [ DuplicateNotKept target original
               | (target, Discard (Duplicate original) _) <- discards findings concerns
               , not (kept original)
               ]
            <> mapMaybe missing atHead
        )
  where
    kept fid = case lookup fid (reverse findings) of
        Just decision -> keeps decision
        Nothing -> case (.triage) <$> Map.lookup fid log'.found of
            Just (Triaged decision) -> keeps decision
            Just Untriaged -> False
            Nothing -> False
    keeps = \case
        Kept _ _ -> True
        Dropped _ -> False
    missing checked = case checked.file of
        Absent -> Just (NoFileAtHead checked.target checked.path)
        Present count
            | pastEnd count checked.line ->
                Just (PastFileEnd checked.target checked.path checked.line count)
            | otherwise -> Nothing

-- | The commit the review's diff ends at, as gather read it: none before gather, or in a log an older kernel wrote.
reviewedHead :: ReviewLog -> Maybe Sha
reviewedHead log' = diffOf log' >>= (.headSha)

{- | A review with a decision on every finding: built by 'settled' alone,
so the findings it holds are each decided.
-}
newtype Settled = Settled [(Finding FindingId, Decision)]
    deriving stock (Eq, Show)

-- | Each finding with the lead's decision on it, by id.
decided :: Settled -> [(Finding FindingId, Decision)]
decided (Settled findings) = findings

{- | Refused, naming them, while any finding or concern has no decision: a
review decides each, its findings first.
-}
settled :: ReviewLog -> Either Refusal Settled
settled log' =
    case partitionEithers (map decision (Map.elems log'.found)) of
        (undecided, findings) ->
            case nonEmpty (map OnFinding undecided <> map (OnConcern . fst) (openConcerns log')) of
                Nothing -> Right (Settled findings)
                Just open -> Left (Unsettled open)
  where
    decision logged = case logged.triage of
        Untriaged -> Left logged.finding.id
        Triaged call -> Right (logged.finding, call)

-- | The concerns the lead has not settled yet, by id: the ones 'settled' names after the findings.
openConcerns :: ReviewLog -> [(ConcernId, LoggedConcern)]
openConcerns log' =
    [ (cid, logged)
    | (cid, logged) <- Map.toList log'.concerns
    , case logged.settling of
        Open -> True
        RaisedAs _ -> False
        DroppedFor _ -> False
    ]

-- | The findings with no decision yet, by id: the ones 'settled' names.
untriaged :: ReviewLog -> [Finding FindingId]
untriaged log' =
    [ logged.finding
    | logged <- Map.elems log'.found
    , case logged.triage of
        Untriaged -> True
        Triaged _ -> False
    ]

{- | The entry under its key, logged once: the same again, as compared, is a
no-op, another under the key is refused.
-}
loggedOnce ::
    (Ord k, Eq a) =>
    Refusal -> (v -> a) -> k -> v -> Map k v -> Either Refusal (Map k v)
loggedOnce taken compared key new entries = case Map.lookup key entries of
    Nothing -> Right (Map.insert key new entries)
    Just old
        | compared old == compared new -> Right entries
        | otherwise -> Left taken

{- | What the run's work says of its review, which the log does not hold:
whether the lead planned it, and how its reviewers' slots stand.
-}
data Staffing = Staffing
    { tiered :: Maybe Tiered
    -- ^ The plan step's tier: none when an override went past the step.
    , live :: [(Slot, SlotStanding)]
    -- ^ The slots no drop took, in the plan's order, each as it stands.
    }
    deriving stock (Eq, Show)

-- | How a live slot stands: one case each, so no slot both failed and waits.
data SlotStanding
    = -- | A worker settled it.
      LiveSettled
    | -- | Its retries or successors are spent, none settled it.
      LiveFailed
    | -- | No worker settled it yet, and one may still.
      LiveUnsettled
    deriving stock (Eq, Show)

{- | The view the posted review shows: the PR, the fuel, the run's facts,
the lead's assessment, the requirements' verdicts and the review's staffing,
given, and the rest, the round too, from the log. A verdict shows the reason
of the latest reviewer that judged its requirement ('judged'), alone when
none did. Refused, as
'settled' is, while any finding or concern has no decision: the review shows
a decision on each, so no 'Shortfall' names an undecided one.
-}
reviewView ::
    Url ->
    Fuel ->
    RunFacts ->
    Maybe NonBlank ->
    Map RequirementId Judgement ->
    Staffing ->
    ReviewLog ->
    Either Refusal ReviewView
reviewView pr fuel ran assessment verdicts staffing log' =
    ( \review ->
        ReviewView
            { round = currentRound log'
            , pr
            , fuel
            , ran
            , assessment
            , findings = decided review
            , discardedConcerns =
                [ (logged.concern, discard)
                | logged@LoggedConcern {settling = DroppedFor discard} <- Map.elems log'.concerns
                ]
            , requirements =
                Map.mapWithKey (\rid j -> (j, snd <$> Map.lookup rid log'.judged)) verdicts
            , checked
            , uncovered = uncovered (map fst staffing.live) log'
            , toCover = Set.fromList (toCover log')
            , skipped =
                [ (file.path, why)
                | file <- diffFiles log'
                , not (any (Set.member file.path) checked)
                , Just why <- [skip log'.deferred file]
                ]
            , filesRead
            , shortfalls = shortfalls staffing (filesRead <$ diffOf log')
            }
    )
        <$> settled log'
  where
    -- The diff's files alone: a file read for context is no changed file checked.
    checked =
        Set.intersection (Set.fromList (map (.path) (diffFiles log')))
            <$> Map.mapKeysWith Set.union (.reviewer) log'.coverage
    filesRead = coverageOf (Set.unions checked) log'

{- | Each way the review falls short of the data a verdict needs, in order:
no plan, each failed and each unsettled reviewer once, no diff gathered, or
too few of its files read ('enoughCoverage'). None: the kept findings and the
requirement verdicts judge it. A gathered diff with no file to review is
read whole; one never gathered is not.
-}
shortfalls :: Staffing -> Maybe Coverage -> [Shortfall]
shortfalls staffing diffRead =
    [NoPlan | Nothing <- [staffing.tiered]]
        <> map SlotFailed (reviewersOf LiveFailed)
        <> map SlotUnsettled (reviewersOf LiveUnsettled)
        <> case diffRead of
            Nothing -> [NoDiff]
            Just coverage -> [LowCoverage coverage | not (enoughCoverage coverage)]
  where
    reviewersOf standing =
        Set.toAscList
            ( Set.fromList
                [slot.reviewer | (slot, stands) <- staffing.live, stands == standing]
            )

-- | How many of the diff's files to cover ('toCover') are among those read.
coverageOf :: Set Path -> ReviewLog -> Coverage
coverageOf read' log' =
    Coverage
        { read = fromIntegral (Set.size (Set.intersection read' toCover'))
        , total = fromIntegral (Set.size toCover')
        }
  where
    toCover' = Set.fromList (toCover log')

{- | The files each aspect's slots, of those given, leave unread
('remaining'), the packet's rule too: no aspect with none left.
-}
uncovered :: [Slot] -> ReviewLog -> Map ReviewerId (Set Path)
uncovered slots log' =
    Map.filter
        (not . Set.null)
        ( Map.fromListWith
            Set.union
            [ (slot.reviewer, files) | slot <- slots, Remaining files <- [remaining slot log']
            ]
        )

-- | Each file's hunks in the diff the round gathered: none before it has.
hunks :: ReviewLog -> Hunks
hunks log' = Map.fromList [(file.path, file.hunks) | file <- diffFiles log']

diffFiles :: ReviewLog -> [DiffFile]
diffFiles = maybe [] (.files) . diffOf

{- | A part of the diff the lead gives its own reviewers: the files they
review, the files they read for context, and the shards whose findings
they see first.
-}
data Shard = Shard
    { id :: ShardId
    , title :: NonBlank
    , why :: NonBlank
    , assigned :: NonEmpty Path
    , context :: [Path]
    , ports :: [Path]
    -- ^ The files or directories whose code the shard's moves or rewrites: the bug lanes check it keeps their inputs.
    , after :: [ShardId]
    , scope :: ShardScope
    }
    deriving stock (Eq, Show)

{- | What of a shard's code its reviewers judge: all of it, or only its
tests, which the single lanes skip ("State.Run.Work.Reviewer.plants"), as
tests hold none of their bugs. The lead judges a shard tests-only: one
holding goldens, schemas, fixtures that encode behaviour, seed data or
credential-like files is not, as the blockers lane's sweep would skip them.
-}
data ShardScope = Whole | TestsOnly
    deriving stock (Eq, Show, Enum, Bounded)

-- | Gathered by this run, or inherited from its parent engineer run.
data SourceOrigin = Gathered | Inherited
    deriving stock (Eq, Show, Enum, Bounded)

{- | Where the review's code context came from: 'Inherited' only under an
engineer run, whose gather writes it ("State.Run.Fold.gatherWrite"). A
review that gathered none yet has research of its own to come.
-}
researchOrigin :: ReviewLog -> SourceOrigin
researchOrigin log' = case Map.lookup (BodyOf CodeContext) log'.sources of
    Just (origin, _) -> origin
    Nothing -> Gathered

sourceOriginText :: SourceOrigin -> Text
sourceOriginText = \case
    Gathered -> "gathered"
    Inherited -> "inherited"

-- | What the reviewers read besides the code: the diff's index, or a text of one kind.
data Source = DiffIndex Diff | Body BodyKind Text
    deriving stock (Eq, Show)

{- | The diff under review as gather read it: the ref it was read from,
the commit it ends at, the latest round that posted on its PR, and its
files.
-}
data Diff = Diff
    { base :: Maybe Branch
    -- ^ As @ctx diff@ took it. None in a log an older kernel wrote, which did not log it.
    , headSha :: Maybe Sha
    -- ^ None in a log an older kernel wrote, which did not log it.
    , lastPosted :: Maybe Round
    -- ^ None before any round posted, and on a diff with no PR.
    , files :: [DiffFile]
    , lines :: Maybe Lines
    {- ^ From the base to the head, as @git diff --numstat@ counts them. None
    when git could not count them, and in a log an older kernel wrote.
    -}
    }
    deriving stock (Eq, Show)

-- | A 'Source''s kind alone, without its files or text.
data SourceKind = DiffIndexKind | BodyOf BodyKind
    deriving stock (Eq, Ord, Show)

{- | 'DiffIndexKind', then each 'BodyKind' in order, so 'parseByName' reads
every kind. The same order as 'Ord''s.
-}
instance Bounded SourceKind where
    minBound = DiffIndexKind
    maxBound = BodyOf maxBound

instance Enum SourceKind where
    fromEnum = \case
        DiffIndexKind -> 0
        BodyOf kind -> 1 + fromEnum kind
    toEnum = \case
        0 -> DiffIndexKind
        n -> BodyOf (toEnum (n - 1))

    -- The default runs past 'maxBound': it counts up 'Int's.
    enumFrom from = enumFromTo from maxBound

sourceKind :: Source -> SourceKind
sourceKind = \case
    DiffIndex _ -> DiffIndexKind
    Body kind _ -> BodyOf kind

-- | As the log's @source@ key spells it.
sourceKindText :: SourceKind -> Text
sourceKindText = \case
    DiffIndexKind -> "diff_index"
    BodyOf kind -> bodyKindText kind

{- | A file of the diff: how it changed, the filter that marked it, if one
did, and its hunks.
-}
data DiffFile = DiffFile
    {path :: Path, change :: Change, filtered :: Maybe Filter, hunks :: [Hunk]}
    deriving stock (Eq, Show)

-- | A file's change as @git diff --name-status@ tells it: a rename or copy from its source path.
data Change = Added | Modified | Deleted | Renamed Path | Copied Path | TypeChanged
    deriving stock (Eq, Show)

-- | A 'Change''s case alone, without its source path.
data ChangeCase
    = AddedCase
    | ModifiedCase
    | DeletedCase
    | RenamedCase
    | CopiedCase
    | TypeChangedCase
    deriving stock (Eq, Show, Enum, Bounded)

changeCase :: Change -> ChangeCase
changeCase = \case
    Added -> AddedCase
    Modified -> ModifiedCase
    Deleted -> DeletedCase
    Renamed _ -> RenamedCase
    Copied _ -> CopiedCase
    TypeChanged -> TypeChangedCase

-- | As the log's @status@ key spells it.
changeCaseText :: ChangeCase -> Text
changeCaseText = \case
    AddedCase -> "added"
    ModifiedCase -> "modified"
    DeletedCase -> "deleted"
    RenamedCase -> "renamed"
    CopiedCase -> "copied"
    TypeChangedCase -> "type_changed"
