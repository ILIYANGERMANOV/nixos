{- | The causes a review's skeptics found that hold, each a line of its
hand-back that starts with @C<n>.@, as the skeptic's Output asks: @C1. <cause>
- verified, path:line@. The kernel reads them per hand-back and numbers
them across every skeptic, so two skeptics' @C1@ never clash.
-}
module State.Review.Cause (
    CauseId,
    causeIdText,
    Cause (..),
    Listing (..),
    noListing,
    listing,
    causes,
    causeTitles,
) where

import Data.List (genericLength)
import Data.Maybe (mapMaybe)
import Data.Text (Text)
import Data.Text qualified as Text
import Numeric.Natural (Natural)
import State.Review.Handback (numberedHeader)
import State.Show (tshow)
import State.Step.Artifact (NonBlank, parseNonBlank)

-- | @C<n>@, n from 1: built by 'causes' alone, so a listing's ids are C1..Cm in order.
newtype CauseId = CauseId Natural
    deriving stock (Eq, Ord, Show)

causeIdText :: CauseId -> Text
causeIdText (CauseId n) = "C" <> tshow n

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
bold, bulleted or closed with @.@, @:@ or @)@ alike ('numberedHeader'),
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
    separators = ['-', '–', ':'] :: [Char]
