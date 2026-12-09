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
    currentRound,
    Triage (..),
    Refusal (..),
    gathered,
    gatherComplete,
    planned,
    reviewed,
    raised,
    triaged,
    Settled,
    decided,
    settled,
    reviewView,
    diffOf,
    hunks,
    ShardRef (..),
    shardRefText,
    Shard (..),
    SourceOrigin (..),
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
import Data.List.NonEmpty (NonEmpty (..), nonEmpty)
import Data.Map.Strict (Map)
import Data.Map.Strict qualified as Map
import Data.Set (Set)
import Data.Set qualified as Set
import Data.Text (Text)
import State.Category.Fuel (Fuel)
import State.Requirement.Id (RequirementId)
import State.Review.BodyKind (BodyKind (..), bodyKindText)
import State.Review.Finding (
    Decision (..),
    Finding (..),
    FindingId (..),
    Path,
    Round,
    firstRound,
    newDecision,
    nextRound,
    parseNewDecision,
 )
import State.Review.Render (Hunk, Hunks, ReviewView (..))
import State.Review.Reviewer (ReviewerId)
import State.Run.Id (ShardId, shardIdText)
import State.Step.Artifact (Judgement, NonBlank, Sha)

-- | A review run's log of its review: empty before its first review event.
data ReviewLog = ReviewLog
    { sources :: Map SourceKind (SourceOrigin, Source)
    -- ^ Each kind gathered once a round: only 'gathered' writes it, so a key matches its source's kind.
    , plan :: Map ShardId Shard
    -- ^ The shards the lead split the diff into: none when it reviews the diff whole.
    , coverage :: Map (ReviewerId, ShardRef) (Set Path)
    -- ^ The files each reviewer read in each shard it reviewed.
    , found :: Map FindingId Logged
    }
    deriving stock (Eq, Show)

empty :: ReviewLog
empty =
    ReviewLog
        { sources = Map.empty
        , plan = Map.empty
        , coverage = Map.empty
        , found = Map.empty
        }

-- | A finding as raised, where it was raised, and the lead's call on it.
data Logged = Logged {finding :: Finding FindingId, raisedIn :: RaisedIn, triage :: Triage}
    deriving stock (Eq, Show)

{- | Where a finding was raised: in a shard this round, or by an earlier
round, the latest that posted it, as gather reads it back from the PR.
-}
data RaisedIn = ThisRound ShardRef | PostedIn Round
    deriving stock (Eq, Show)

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
    | -- | A file read or a finding raised in a shard the lead never planned.
      UnknownShard ShardId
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
    | -- | A triage or hand-back while these findings have no decision: the review decides each.
      Unsettled (NonEmpty FindingId)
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

{- | A shard joins the plan, unless a file was read or a finding raised in
the whole diff. The same shard again is a no-op.
-}
planned :: Shard -> ReviewLog -> Either Refusal ReviewLog
planned shard log'
    | readWhole = Left MixedShards
    | otherwise =
        (\plan -> log' {plan})
            <$> loggedOnce (ShardTaken shard.id) id shard.id shard log'.plan
  where
    readWhole =
        any ((== WholeDiff) . snd) (Map.keys log'.coverage)
            || any ((== ThisRound WholeDiff) . (.raisedIn)) log'.found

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
            ( [posted | Logged {raisedIn = PostedIn posted} <- Map.elems log'.found]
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
            Map.insertWith Set.union (reviewer, shard) (Set.singleton path) log'.coverage
        }
        <$ inPlan shard log'.plan

{- | The finding joins the log untriaged: raised by a reviewer in a shard
this round, the whole diff while none is planned or a planned one, or
posted by an earlier round, which no shard of this one holds. The same
finding again, as a retried write logs it, is a no-op: it keeps its
decision.
-}
raised :: RaisedIn -> Finding FindingId -> ReviewLog -> Either Refusal ReviewLog
raised raisedIn finding log' =
    inThisRound
        *> ( (\found -> log' {found})
                <$> loggedOnce
                    (FindingTaken finding.id)
                    (\logged -> (logged.finding, logged.raisedIn))
                    finding.id
                    (Logged finding raisedIn Untriaged)
                    log'.found
           )
  where
    inThisRound = case raisedIn of
        ThisRound shard
            | finding.id.round /= currentRound log' -> Left (NotThisRound finding.id)
            | otherwise -> inPlan shard log'.plan
        PostedIn _ -> Right ()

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
            <$> case logged.raisedIn of
                ThisRound _ -> maybe (Left (NotNew fid)) (Right . newDecision) (parseNewDecision decision)
                PostedIn _ -> Right decision

{- | A review with a decision on every finding: built by 'settled' alone,
so the findings it holds are each decided.
-}
newtype Settled = Settled [(Finding FindingId, Decision)]
    deriving stock (Eq, Show)

-- | Each finding with the lead's decision on it, by id.
decided :: Settled -> [(Finding FindingId, Decision)]
decided (Settled findings) = findings

-- | Refused, naming them, while any finding has no decision: a review decides each.
settled :: ReviewLog -> Either Refusal Settled
settled log' =
    case partitionEithers (map decision (Map.elems log'.found)) of
        ([], findings) -> Right (Settled findings)
        (first : rest, _) -> Left (Unsettled (first :| rest))
  where
    decision logged = case logged.triage of
        Untriaged -> Left logged.finding.id
        Triaged call -> Right (logged.finding, call)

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

{- | The view the posted review shows: the fuel, run, the lead's
assessment, the requirements' verdicts and the reviewers' reasons for them,
given, and the rest, the round too, from the log. A verdict with no reason
shows alone. The shards and reviewers counted are those that read a file.
Refused, as 'settled' is, while any finding is untriaged: the review shows
a decision on each.
-}
reviewView ::
    Fuel ->
    Text ->
    Maybe NonBlank ->
    Map RequirementId Judgement ->
    Map RequirementId NonBlank ->
    ReviewLog ->
    Either Refusal ReviewView
reviewView fuel run assessment verdicts reasons log' =
    ( \review ->
        ReviewView
            { round = currentRound log'
            , fuel
            , run
            , shards = count (Set.map snd (Map.keysSet log'.coverage))
            , reviewers = count (Map.keysSet log'.coverage)
            , assessment
            , findings = decided review
            , requirements = Map.mapWithKey (\rid j -> (j, Map.lookup rid reasons)) verdicts
            , checked
            , skipped =
                [ file.path
                | file <- diffFiles log'
                , file.generated
                , not (any (Set.member file.path) checked)
                ]
            }
    )
        <$> settled log'
  where
    count = fromIntegral . Set.size
    checked = Map.mapKeysWith Set.union fst log'.coverage

-- | Each file's hunks in the diff the round gathered: none before it has.
hunks :: ReviewLog -> Hunks
hunks log' = Map.fromList [(file.path, file.hunks) | file <- diffFiles log']

diffFiles :: ReviewLog -> [DiffFile]
diffFiles = maybe [] (.files) . diffOf

{- | The shard a file is read or a finding raised in: the whole diff, when
the lead plans no shards, or one it planned. A review never holds both.
-}
data ShardRef = WholeDiff | Planned ShardId
    deriving stock (Eq, Ord, Show)

{- | As the store's NOT NULL @shard@ column spells it. 'WholeDiff' has a
space, which no shard id holds, so it never reads as a planned one.
-}
shardRefText :: ShardRef -> Text
shardRefText = \case
    WholeDiff -> "whole diff"
    Planned shard -> shardIdText shard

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
    , after :: [ShardId]
    }
    deriving stock (Eq, Show)

-- | Read by this run, or inherited from an earlier round's run.
data SourceOrigin = Gathered | Inherited
    deriving stock (Eq, Show, Enum, Bounded)

sourceOriginText :: SourceOrigin -> Text
sourceOriginText = \case
    Gathered -> "gathered"
    Inherited -> "inherited"

-- | What the reviewers read besides the code: the diff's index, or a text of one kind.
data Source = DiffIndex Diff | Body BodyKind Text
    deriving stock (Eq, Show)

{- | The diff under review as gather read it: the commit it ends at, the
latest round that posted on its PR, and its files.
-}
data Diff = Diff
    { headSha :: Maybe Sha
    -- ^ None in a log an older kernel wrote, which did not log it.
    , lastPosted :: Maybe Round
    -- ^ None before any round posted, and on a diff with no PR.
    , files :: [DiffFile]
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

-- | A file of the diff: how it changed, whether a tool generated it, and its hunks.
data DiffFile = DiffFile {path :: Path, change :: Change, generated :: Bool, hunks :: [Hunk]}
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
