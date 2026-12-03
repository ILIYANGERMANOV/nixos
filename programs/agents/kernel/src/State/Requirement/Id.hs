{- | A requirement's id and its text's version: what a verdict is keyed by.
Apart from "State.Requirement", which builds on "State.Step.Artifact", so
the picks there can name them.
-}
module State.Requirement.Id (
    RequirementId,
    firstId,
    nextAfter,
    requirementIdText,
    parseRequirementId,
    Version (..),
    atVersionText,
) where

import Data.Text (Text)
import Data.Text qualified as Text
import Data.Text.Read (decimal)
import Numeric.Natural (Natural)
import State.Show (tshow)

-- | @R<n>@, n from 1: built by 'parseRequirementId', 'firstId' and 'nextAfter' alone.
newtype RequirementId = RequirementId Natural
    deriving stock (Eq, Ord, Show)

firstId :: RequirementId
firstId = RequirementId 1

nextAfter :: RequirementId -> RequirementId
nextAfter (RequirementId n) = RequirementId (n + 1)

requirementIdText :: RequirementId -> Text
requirementIdText (RequirementId n) = "R" <> tshow n

-- | @R@ and a number from 1, with no leading zero: one id has one spelling.
parseRequirementId :: Text -> Maybe RequirementId
parseRequirementId raw = case decimal <$> Text.stripPrefix "R" raw of
    Just (Right (n, ""))
        | n > 0
        , requirementIdText (RequirementId n) == raw ->
            Just (RequirementId n)
    _ -> Nothing

-- | A requirement's text's version: 1 when added, one more on each change.
newtype Version = Version Natural
    deriving stock (Eq, Ord, Show)

-- | The id at a version, as a requirement's line and a verdict's problem name it: @R1 (v2)@.
atVersionText :: RequirementId -> Version -> Text
atVersionText rid (Version n) = requirementIdText rid <> " (v" <> tshow n <> ")"
