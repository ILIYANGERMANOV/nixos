{- | Why a file of the diff is left out of a review's plan: a filter marked
it, or the lead deferred it.
-}
module State.Review.Skip (
    Filter (..),
    filterName,
    Skip (..),
) where

import Data.Text (Text)
import State.Step.Artifact (NonBlank)

{- | The kind of file no reviewer reads, as @ctx diff@ marks it from the base
tree's attributes. A file of two kinds is of the first, in this order.
-}
data Filter
    = -- | A tool wrote it: a lockfile, a source map (@linguist-generated@).
      Generated
    | -- | Code from elsewhere: @vendor/@, a minified file (@linguist-vendored@).
      Vendored
    | -- | A path the repo names as noise to its reviews (@review-noise@).
      Noise
    deriving stock (Eq, Ord, Show, Enum, Bounded)

-- | As @ctx diff@ names its path file, and the log and the packet spell it.
filterName :: Filter -> Text
filterName = \case
    Generated -> "generated"
    Vendored -> "vendored"
    Noise -> "noise"

-- | Why a file is out of the plan: a filter marked it, or the lead deferred it for a reason.
data Skip = Filtered Filter | Deferred NonBlank
    deriving stock (Eq, Show)
