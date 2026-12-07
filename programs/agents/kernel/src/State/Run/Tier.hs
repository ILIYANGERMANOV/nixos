{- | How much a note or artifact matters to a fresh agent resuming the run
(#651): the agent that writes one names its tier, the kernel names the tier
of what it writes itself, and a @retiered@ event moves it later. An item
logged before tiers existed reads as 'Useful'.
-}
module State.Run.Tier (
    Tier (..),
    tierText,
    tierMeaning,
    tierChoice,
) where

import Data.Text (Text)
import State.Category.Fuel (choices)

-- | Most important first.
data Tier = Core | Useful | Archive
    deriving stock (Eq, Ord, Show, Enum, Bounded)

-- | A tier as the log and the CLI spell it.
tierText :: Tier -> Text
tierText = \case
    Core -> "core"
    Useful -> "useful"
    Archive -> "archive"

{- | The @--tier@ option as a text telling an agent to run a command names
it, its choice spelled out: no @<tier>@ slot, which is the review's tier.
-}
tierChoice :: Text
tierChoice = "--tier " <> choices tierText

-- | What a tier tells the agent choosing one: the comment on each of its fixes.
tierMeaning :: Tier -> Text
tierMeaning = \case
    Core -> "a fresh agent must read it"
    Useful -> "a fresh agent reads it when it helps"
    Archive -> "kept for the record only"
