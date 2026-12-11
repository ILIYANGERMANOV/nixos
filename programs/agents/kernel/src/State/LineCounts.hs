{- | What a diff changes, counted from @git diff --numstat@: its files and
its lines added and removed apart. Generated lockfiles and binary files
change no line, as the Quality table counts them, but each is a file.
-}
module State.LineCounts (
    Lines (..),
    LineCounts (..),
    lineCountsOf,
    changed,
) where

import Data.Text (Text)
import Data.Text qualified as Text
import Data.Text.Read (decimal)
import Numeric.Natural (Natural)

-- | Lines added and removed, a monoid by field sum.
data Lines = Lines {added :: Natural, removed :: Natural}
    deriving stock (Eq, Show)

instance Semigroup Lines where
    Lines a r <> Lines a' r' = Lines (a + a') (r + r')

instance Monoid Lines where
    mempty = Lines 0 0

-- | A diff's files and the lines they change, a monoid by field sum.
data LineCounts = LineCounts {files :: Natural, lines :: Lines}
    deriving stock (Eq, Show)

instance Semigroup LineCounts where
    LineCounts f l <> LineCounts f' l' = LineCounts (f + f') (l <> l')

instance Monoid LineCounts where
    mempty = LineCounts 0 mempty

-- | Every changed line, added or removed.
changed :: Lines -> Natural
changed counted = counted.added + counted.removed

{- | The counts of @git diff --numstat@'s text, one row per file: @added@,
@removed@ and the path, tab-separated. A row of any other shape counts nothing.
-}
lineCountsOf :: Text -> LineCounts
lineCountsOf = foldMap row . Text.lines
  where
    row line = case Text.splitOn "\t" line of
        [added, removed, path]
            | lockfile path -> LineCounts 1 mempty
            | otherwise -> LineCounts 1 (Lines (number added) (number removed))
        _ -> mempty
    number raw = case decimal raw of
        Right (n, "") -> n
        -- A binary file's row reads @-@.
        _ -> 0
    lockfile path = case reverse (Text.splitOn "/" path) of
        name : _ ->
            name `elem` ["flake.lock", "package-lock.json", "pnpm-lock.yaml"]
                || ".lock" `Text.isSuffixOf` name
        [] -> False
