{- | The run's requirements as data (ISO/IEC/IEEE 29148:2018 s5.2.8): each
under an id the kernel allocates, @R1@ on, unique and never used again; its
text versioned, a change of it its next version. A dropped requirement is a
tombstone, so its id stays taken.

@state requirement add|change|drop@ edit them, and @state requirements@
prints the live ones as the file the review-lead reads ('markdown').
-}
module State.Requirement (
    RequirementId,
    requirementIdText,
    parseRequirementId,
    Version (..),
    Source (..),
    sourceText,
    Requirement (..),
    Versioned (..),
    Requirements,
    empty,
    nextId,
    live,
    Refusal (..),
    added,
    changed,
    dropped,
    verdictKey,
    totality,
    Judged (..),
    judgedAgainst,
    requirementGroups,
    groupSize,
    balancedCeiling,
    lowCeiling,
    GroupingRefusal (..),
    partition,
    cappedPartition,
    markdown,
    statusLine,
) where

import Data.Foldable (toList)
import Data.Functor ((<&>))
import Data.List (genericLength)
import Data.List.NonEmpty (NonEmpty)
import Data.List.NonEmpty qualified as NonEmpty
import Data.Map.Strict (Map)
import Data.Map.Strict qualified as Map
import Data.Set (Set)
import Data.Set qualified as Set
import Data.Text (Text)
import Numeric.Natural (Natural)
import State.Category.Fuel (PerFuel (..))
import State.Requirement.Id (
    RequirementId,
    Version (..),
    atVersionText,
    firstId,
    nextAfter,
    parseRequirementId,
    requirementIdText,
 )
import State.Review.BodyKind (bodyKindText)
import State.Review.BodyKind qualified as BodyKind
import State.Step.Artifact (
    Judgement,
    Label,
    NonBlank,
    Picks (..),
    VerdictKey (Keyed),
    nonBlankText,
 )

{- | Where a requirement comes from: the plan's acceptance criteria, a
decision, a security topic, or the PR under review's body or linked issue.
-}
data Source = Plan | Decision | Security | PrBody | LinkedIssue
    deriving stock (Eq, Show, Enum, Bounded)

-- | As @--source@ and the log spell it: the PR's two as their gathered sources do.
sourceText :: Source -> Text
sourceText = \case
    Plan -> "plan"
    Decision -> "decision"
    Security -> "security"
    PrBody -> bodyKindText BodyKind.PrBody
    LinkedIssue -> bodyKindText BodyKind.LinkedIssue

-- | What must hold, one line, and where it comes from: a change keeps the source.
data Requirement = Requirement {source :: Source, text :: NonBlank}
    deriving stock (Eq, Show)

-- | A live requirement at its version.
data Versioned = Versioned {version :: Version, requirement :: Requirement}
    deriving stock (Eq, Show)

-- | An id's requirement, live or dropped: a dropped one only keeps its id taken.
data Entry = Live Versioned | Tombstone
    deriving stock (Eq, Show)

-- | The run's requirements by id, the dropped ones' tombstones among them.
newtype Requirements = Requirements (Map RequirementId Entry)
    deriving stock (Eq, Show)

empty :: Requirements
empty = Requirements Map.empty

{- | The id the next add takes: one past the highest ever taken, so no id
comes back, a dropped one's included.
-}
nextId :: Requirements -> RequirementId
nextId (Requirements entries) = case Map.lookupMax entries of
    Just (rid, _) -> nextAfter rid
    Nothing -> firstId

-- | The live requirements, by id.
live :: Requirements -> [(RequirementId, Versioned)]
live (Requirements entries) = [(rid, versioned) | (rid, Live versioned) <- Map.toAscList entries]

-- | Why a requirement's event is refused.
data Refusal
    = -- | No requirement has the id.
      Unknown RequirementId
    | -- | The id's requirement was dropped: it changes no more.
      Dropped RequirementId
    | {- | An add under an id taken already: the kernel allocates 'nextId', so
      only a log written by hand meets it.
      -}
      Taken RequirementId
    deriving stock (Eq, Show)

-- | A requirement joins at its first version, under an id none had.
added ::
    RequirementId -> Requirement -> Requirements -> Either Refusal Requirements
added rid requirement (Requirements entries)
    | Map.member rid entries = Left (Taken rid)
    | otherwise =
        Right
            (Requirements (Map.insert rid (Live (Versioned (Version 1) requirement)) entries))

{- | A live requirement's text from here on, at its next version. The text
it has already holds as it is: the requirements come back the same.
-}
changed ::
    RequirementId -> NonBlank -> Requirements -> Either Refusal Requirements
changed rid text requirements@(Requirements entries) =
    liveAt rid requirements >>= \(Versioned (Version n) requirement) ->
        if requirement.text == text
            then Right requirements
            else
                Right
                    ( Requirements
                        ( Map.insert
                            rid
                            (Live (Versioned (Version (n + 1)) requirement {text}))
                            entries
                        )
                    )

{- | A live requirement leaves: its tombstone keeps the id. One dropped
already stays so: the requirements come back the same.
-}
dropped :: RequirementId -> Requirements -> Either Refusal Requirements
dropped rid requirements@(Requirements entries) = case Map.lookup rid entries of
    Just (Live _) -> Right (Requirements (Map.insert rid Tombstone entries))
    Just Tombstone -> Right requirements
    Nothing -> Left (Unknown rid)

-- | What a verdict on the id judges: its live requirement at its version now.
verdictKey :: RequirementId -> Requirements -> Either Refusal VerdictKey
verdictKey rid requirements = Keyed rid . (.version) <$> liveAt rid requirements

{- | The live requirements, by id, that no verdict judges at their version
now: a pick is total when there is none. A verdict at an older version, or
a legacy one by text, judges none.
-}
totality :: Requirements -> Set VerdictKey -> [RequirementId]
totality requirements judged =
    [ rid
    | (rid, versioned) <- live requirements
    , Set.notMember (Keyed rid versioned.version) judged
    ]

{- | A review's judgement read against the requirements it reviewed: the
findings it keeps, as rows, and its verdict on each live requirement.
-}
data Judged = Judged {rows :: Set Label, verdicts :: Map RequirementId Judgement}
    deriving stock (Eq, Show)

{- | The judgement, when its verdicts judge every live requirement at its
version now; else the live ones they do not ('totality'). A verdict on a
dropped requirement, at an older version or by legacy text judges none.
-}
judgedAgainst :: Requirements -> Picks -> Either (NonEmpty RequirementId) Judged
judgedAgainst requirements picks =
    case NonEmpty.nonEmpty (totality requirements (Map.keysSet picks.verdicts)) of
        Just unjudged -> Left unjudged
        Nothing ->
            Right
                ( Judged
                    picks.rows
                    ( Map.fromList
                        [ (rid, judgement)
                        | (rid, versioned) <- live requirements
                        , Just judgement <- [Map.lookup (Keyed rid versioned.version) picks.verdicts]
                        ]
                    )
                )

{- | How many requirement groups a review of @n@ live requirements draws at
most, by Fuel: one group per 'groupSize' requirements, rounded up, at Max;
no more than 'balancedCeiling' at Balanced; 'lowCeiling' at Low. Never
below one, so every level allows a group for any @n@ and each level allows
at least the one below.
-}
requirementGroups :: Natural -> PerFuel Natural
requirementGroups n =
    PerFuel
        { low = lowCeiling
        , balanced = min balancedCeiling perSize
        , max = perSize
        }
  where
    perSize = max 1 ((n + groupSize - 1) `div` groupSize)

-- | The live requirements one group holds at Max, before rounding up.
groupSize :: Natural
groupSize = 5

-- | The most requirement groups Balanced draws, whatever the count.
balancedCeiling :: Natural
balancedCeiling = 4

-- | The most requirement groups Low draws, whatever the count.
lowCeiling :: Natural
lowCeiling = 1

-- | Why requirement groups are refused.
data GroupingRefusal
    = -- | Ids no live requirement has: unknown or dropped.
      NotLive (NonEmpty RequirementId)
    | -- | Ids in more than one group, or twice in one.
      Overlapping (NonEmpty RequirementId)
    | -- | Live requirements in no group.
      Ungrouped (NonEmpty RequirementId)
    | -- | More groups than the cap: the count, then the cap.
      TooManyGroups Natural Natural
    deriving stock (Eq, Show)

-- | The groups 'partition' the live requirements, and number no more than the cap.
cappedPartition ::
    Natural -> Requirements -> [NonEmpty RequirementId] -> Either GroupingRefusal ()
cappedPartition cap requirements groups = do
    partition requirements groups
    case compare count cap of
        GT -> Left (TooManyGroups count cap)
        EQ -> Right ()
        LT -> Right ()
  where
    count = genericLength groups

{- | The groups partition the live requirements: each live requirement in
exactly one group, every id in a group live. No live requirement and no
group is a partition.
-}
partition ::
    Requirements -> [NonEmpty RequirementId] -> Either GroupingRefusal ()
partition requirements groups =
    case ( NonEmpty.nonEmpty
            [rid | rid <- Set.toAscList (Set.fromList grouped), Set.notMember rid alive]
         , NonEmpty.nonEmpty
            ( Map.keys
                (Map.filter (> (1 :: Int)) (Map.fromListWith (+) [(rid, 1) | rid <- grouped]))
            )
         , NonEmpty.nonEmpty (Set.toAscList (Set.difference alive (Set.fromList grouped)))
         ) of
        (Just unknown, _, _) -> Left (NotLive unknown)
        (Nothing, Just twice, _) -> Left (Overlapping twice)
        (Nothing, Nothing, Just left) -> Left (Ungrouped left)
        (Nothing, Nothing, Nothing) -> Right ()
  where
    grouped = concatMap toList groups
    alive = Set.fromList (map fst (live requirements))

liveAt :: RequirementId -> Requirements -> Either Refusal Versioned
liveAt rid (Requirements entries) = case Map.lookup rid entries of
    Just (Live versioned) -> Right versioned
    Just Tombstone -> Left (Dropped rid)
    Nothing -> Left (Unknown rid)

{- | The file the review-lead reads: a line per live requirement, @- R1
(v2): <text>@; with none, @no requirements@, which it reads as none.
-}
markdown :: Requirements -> Text
markdown requirements = case live requirements of
    [] -> "no requirements\n"
    rows -> foldMap (\(rid, versioned) -> "- " <> row rid versioned <> "\n") rows

{- | Where the id's requirement stands, one line: @R1 (v2): <text>@, or
@R1 dropped@; none for an id never taken.
-}
statusLine :: Requirements -> RequirementId -> Maybe Text
statusLine (Requirements entries) rid =
    Map.lookup rid entries <&> \case
        Live versioned -> row rid versioned
        Tombstone -> requirementIdText rid <> " dropped"

row :: RequirementId -> Versioned -> Text
row rid versioned =
    atVersionText rid versioned.version
        <> ": "
        <> nonBlankText versioned.requirement.text
