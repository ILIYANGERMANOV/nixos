{- | How much a run spends: the user's one knob, Fuel, the tokens and time a
task may take. A flow's term carries what each level allows as 'PerFuel'
values, each monotone ('monotone'); 'fullReview' sets the rest. A brief spells it
@Fuel: <level>@.
-}
module State.Category.Fuel (
    Fuel (..),
    unrecorded,
    fuelName,
    fuelLabel,
    parseFuel,
    parseByName,
    choices,
    PerFuel (..),
    atFuel,
    byLevel,
    always,
    monotone,
    SkipWhen (..),
    skipsAtMost,
    Area (..),
    everyArea,
    fullReview,
    largeFixWidens,
) where

import Data.Set (Set)
import Data.Set qualified as Set
import Data.Text (Text)
import Data.Text qualified as Text
import Numeric.Natural (Natural)

-- | Ordered by spend: every 'PerFuel' a flow carries is 'monotone' in this order.
data Fuel = Low | Balanced | Max
    deriving stock (Eq, Ord, Show, Enum, Bounded)

-- | A run's Fuel until it records one, as a brief with no @Fuel@ line reads.
unrecorded :: Fuel
unrecorded = Max

-- | The wire name, as @state record fuel@ and a task's JSON spell it.
fuelName :: Fuel -> Text
fuelName = \case
    Low -> "low"
    Balanced -> "balanced"
    Max -> "max"

-- | The name a brief's @Fuel:@ line and a role's Fuel rows spell.
fuelLabel :: Fuel -> Text
fuelLabel = Text.toTitle . fuelName

-- | Any case, as a brief writes @Fuel: Balanced@, but a misspelled level is not silently a default.
parseFuel :: Text -> Maybe Fuel
parseFuel = parseByName fuelName . Text.toLower

{- | The value whose wire name is exactly the given text, for any enum named by
a total function, so a name and its parser cannot drift.
-}
parseByName :: (Bounded a, Enum a) => (a -> Text) -> Text -> Maybe a
parseByName name raw = lookup raw [(name value, value) | value <- [minBound .. maxBound]]

-- | Every wire name 'parseByName' reads, as a usage line offers them: @a|b|c@.
choices :: (Bounded a, Enum a) => (a -> Text) -> Text
choices name = Text.intercalate "|" (map name [minBound .. maxBound])

{- | One value per level: a budget the term carries where it is spent, so
the term, not a table keyed by a global id, says what each level allows.
-}
data PerFuel a = PerFuel {low :: a, balanced :: a, max :: a}
    deriving stock (Eq, Show, Functor, Foldable, Traversable)

atFuel :: Fuel -> PerFuel a -> a
atFuel fuel values = case fuel of
    Low -> values.low
    Balanced -> values.balanced
    Max -> values.max

-- | Each level's value, from what it is at a level: the inverse of 'atFuel'.
byLevel :: (Fuel -> a) -> PerFuel a
byLevel at = PerFuel (at Low) (at Balanced) (at Max)

-- | The same at every level.
always :: a -> PerFuel a
always value = PerFuel value value value

{- | Each level allows at least what the one below does, by this order: more
Fuel never buys less work.
-}
monotone :: (a -> a -> Bool) -> PerFuel a -> Bool
monotone atMost values = atMost values.low values.balanced && atMost values.balanced values.max

{- | When a level lets an 'State.Flow.Combinator.skippable' block be skipped. 'AtOrBelow'
counts the branch's changed lines, and the kernel records that skip itself.
'Skippable' is the agent's call: it records the skip when the task is
trivial, and runs the step otherwise.
-}
data SkipWhen = Never | AtOrBelow Natural | Skippable
    deriving stock (Eq, Show)

-- | @skipsAtMost a b@: @a@ skips in no case where @b@ runs. A 'PerFuel' 'SkipWhen' is monotone by its flip.
skipsAtMost :: SkipWhen -> SkipWhen -> Bool
skipsAtMost a b = case (a, b) of
    (Never, _) -> True
    (AtOrBelow _, Never) -> False
    (AtOrBelow n, AtOrBelow n') -> n <= n'
    (AtOrBelow _, Skippable) -> True
    (Skippable, Never) -> False
    (Skippable, AtOrBelow _) -> False
    (Skippable, Skippable) -> True

-- | The areas whose fix gets a full review rather than a quick one.
data Area = Interface | DataModel | Auth
    deriving stock (Eq, Ord, Show, Enum, Bounded)

-- | What a commit touches when no one says: any area.
everyArea :: Set Area
everyArea = Set.fromList [minBound .. maxBound]

{- | The areas whose fix gets a full review at this level: #351 decided
interface fixes get one at the top level only. Monotone by 'Set.isSubsetOf'.
-}
fullReview :: Fuel -> Set Area
fullReview = \case
    Low -> Set.fromList [DataModel, Auth]
    Balanced -> Set.fromList [DataModel, Auth]
    Max -> Set.fromList [Interface, DataModel, Auth]

{- | What makes a re-review of large fixes widen to the whole branch at this
level, as pragmatic-review's fixes reference reads it: rewritten history
always, the size and file count only at the top level, like 'fullReview'.
-}
largeFixWidens :: PerFuel Text
largeFixWidens =
    PerFuel "rewritten history" "rewritten history" "history, size, file count"
