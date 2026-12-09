{- | A review's slot: one reviewer on one shard of the diff, the key of its
work graph's node and of the files it read. A review that plans no shards
reviews the whole diff, so its slots are its reviewers.
-}
module State.Review.Slot (
    ShardRef (..),
    shardRefText,
    Slot (..),
    slotText,
    parseSlot,
    Placed (..),
    placedSlot,
    wholeDiff,
) where

import Data.Text (Text)
import Data.Text qualified as Text
import State.Review.Reviewer (
    Reviewer,
    ReviewerId,
    parseReviewerId,
    reviewerId,
    reviewerIdText,
 )
import State.Run.Id (ShardId, newShardId, shardIdText)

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

-- | A reviewer on a shard.
data Slot = Slot {reviewer :: ReviewerId, shard :: ShardRef}
    deriving stock (Eq, Ord, Show)

{- | As a brief, a command and @state show@ spell it: @blockers@ on the
whole diff, @blockers\@api@ on shard @api@. A reviewer's id holds no @\@@,
so the first one splits it from any shard id, one holding @\@@ too.
-}
slotText :: Slot -> Text
slotText slot =
    reviewerIdText slot.reviewer <> case slot.shard of
        WholeDiff -> ""
        Planned shard -> separator <> shardIdText shard

-- | One spelling per slot: 'slotText''s.
parseSlot :: Text -> Maybe Slot
parseSlot raw =
    Slot <$> parseReviewerId reviewer <*> shardOf (Text.stripPrefix separator rest)
  where
    (reviewer, rest) = Text.breakOn separator raw
    shardOf = \case
        Nothing -> Just WholeDiff
        Just shard -> either (const Nothing) (Just . Planned) (newShardId shard)

separator :: Text
separator = "@"

{- | A slot as its reviewer is planted: the reviewer, its shard, and the
slots it waits on, those of its shard's @after@ shards.
-}
data Placed = Placed {reviewer :: Reviewer, shard :: ShardRef, after :: [Slot]}
    deriving stock (Eq, Show)

placedSlot :: Placed -> Slot
placedSlot placed = Slot (reviewerId placed.reviewer) placed.shard

-- | The reviewer planted on the whole diff, as a review that plans no shards plants it.
wholeDiff :: Reviewer -> Placed
wholeDiff reviewer = Placed reviewer WholeDiff []
