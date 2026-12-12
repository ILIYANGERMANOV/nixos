{- | The causes a review's skeptics found that hold, each a line of its
hand-back that starts with @C<n>.@, as the skeptic's Output asks: @C1. <cause>
- verified, path:line@. The kernel reads them per hand-back and numbers
them across every skeptic, so two skeptics' @C1@ never clash.
-}
module State.Review.Cause (
    CauseId,
    causeIdText,
    parseCauseId,
    Cause (..),
    Listing (..),
    noListing,
    listing,
    causes,
    causeTitles,
    Owner (..),
    LaneSlot (..),
    laneSlot,
    laneSlotOf,
    Unowned (..),
    unownedCauses,
    ownedBy,
) where

import Data.List (genericLength)
import Data.Map.Strict (Map)
import Data.Map.Strict qualified as Map
import Data.Maybe (mapMaybe)
import Data.Set (Set)
import Data.Set qualified as Set
import Data.Text (Text)
import Data.Text qualified as Text
import Numeric.Natural (Natural)
import State.Review.Handback (numberedHeader)
import State.Review.Reviewer (Lane, ReviewerId (..))
import State.Review.Slot (ShardRef, Slot (..))
import State.Show (parsePositive, tshow)
import State.Step.Artifact (NonBlank, parseNonBlank)

{- | @C<n>@, n from 1: a listing's ids are C1..Cm in order ('causes'); one
parsed from a command may name none of them.
-}
newtype CauseId = CauseId Natural
    deriving stock (Eq, Ord, Show)

causeIdText :: CauseId -> Text
causeIdText (CauseId n) = "C" <> tshow n

-- | One spelling per id: 'causeIdText''s.
parseCauseId :: Text -> Maybe CauseId
parseCauseId raw = CauseId <$> (Text.stripPrefix "C" raw >>= parsePositive)

-- | One cause a skeptic found that holds: its id in the review and its line as written.
data Cause = Cause {id :: CauseId, title :: NonBlank}
    deriving stock (Eq, Show)

{- | What the skeptics' hand-backs listed, in the order they handed back:
each cause's title, and how many hand-backs listed none, as a skeptic that
skips the @C<n>@ format writes.
-}
data Listing = Listing {titles :: [NonBlank], silent :: Natural}
    deriving stock (Eq, Show)

-- | The listing of a review whose skeptics never handed back, or of a log older than causes.
noListing :: Listing
noListing = Listing {titles = [], silent = 0}

-- | The listing of these skeptic hand-backs.
listing :: [Text] -> Listing
listing handbacks =
    Listing
        { titles = concat perHandback
        , silent = genericLength (filter null perHandback)
        }
  where
    perHandback = map causeTitles handbacks

-- | The causes of a listing, numbered from C1.
causes :: Listing -> [Cause]
causes listed = zipWith (Cause . CauseId) [1 ..] listed.titles

{- | The title of each cause line of one hand-back: a line @C<n>@ starts,
bold, bulleted or closed with @.@ or @:@ alike ('numberedHeader'),
less that id. A cause line with a blank title lists nothing.
-}
causeTitles :: Text -> [NonBlank]
causeTitles = mapMaybe causeTitle . Text.lines

causeTitle :: Text -> Maybe NonBlank
causeTitle line = do
    header <- numberedHeader 'C' (Text.replace "**" "" line)
    parseNonBlank (Text.strip (Text.dropWhile (`elem` separators) (afterId header)))
  where
    afterId = Text.stripStart . snd . Text.breakOn " "
    separators = ['-', ':'] :: [Char]

{- | Who answers for a cause: a lane's reviewer on a shard, which files the
cause as a finding when it holds or says in its coverage why not; or no
reviewer, settled for this reason, as for a cause no lane fits.
-}
data Owner = OwnedBy LaneSlot | Settled NonBlank
    deriving stock (Eq, Show)

{- | A lane's reviewer on a shard: the only slot that owns a cause, as a
group's reviewer is dropped at each regroup.
-}
data LaneSlot = LaneSlot {lane :: Lane, shard :: ShardRef}
    deriving stock (Eq, Show)

-- | The lane's slot this slot is, or none for a group's.
laneSlot :: Slot -> Maybe LaneSlot
laneSlot slot = case slot.reviewer of
    LaneId lane -> Just (LaneSlot lane slot.shard)
    GroupId _ -> Nothing

laneSlotOf :: LaneSlot -> Slot
laneSlotOf owner = Slot (LaneId owner.lane) owner.shard

-- | A cause the plan leaves with no reviewer to answer for it.
data Unowned
    = -- | No owner and not settled.
      NoOwner CauseId
    | -- | Owned by a lane's slot no plant made.
      NotPlanted CauseId LaneSlot
    deriving stock (Eq, Show)

{- | Each of these causes left with no reviewer by these owners, the latest
per cause, over these planted slots: every slot planted so far and the
plan's own plants, so a re-plan keeps the owners of slots it keeps.
-}
unownedCauses :: [Cause] -> Map CauseId Owner -> Set Slot -> [Unowned]
unownedCauses listed owners planted = mapMaybe unowned listed
  where
    unowned cause = case Map.lookup cause.id owners of
        Nothing -> Just (NoOwner cause.id)
        Just (Settled _) -> Nothing
        Just (OwnedBy owner)
            | Set.member (laneSlotOf owner) planted -> Nothing
            | otherwise -> Just (NotPlanted cause.id owner)

-- | The causes of a listing this slot owns, in their order: none for a group's.
ownedBy :: Slot -> Map CauseId Owner -> [Cause] -> [Cause]
ownedBy slot owners = case laneSlot slot of
    Just owner -> filter ((== Just (OwnedBy owner)) . (`Map.lookup` owners) . (.id))
    Nothing -> const []
