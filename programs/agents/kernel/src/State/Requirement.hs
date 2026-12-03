{- | The run's requirements as data (ISO/IEC/IEEE 29148:2018 s5.2.8): each
under an id the kernel allocates, @R1@ on, unique and never used again; its
text versioned, a change of it its next version. A dropped requirement is a
tombstone, so its id stays taken.

@state requirement add|change|drop@ edit them, and @state requirements@
prints the live ones as the file pragmatic-review reads ('markdown').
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
    markdown,
    statusLine,
) where

import Data.Functor ((<&>))
import Data.Map.Strict (Map)
import Data.Map.Strict qualified as Map
import Data.Text (Text)
import Data.Text qualified as Text
import Data.Text.Read (decimal)
import Numeric.Natural (Natural)
import State.Show (tshow)
import State.Step.Artifact (NonBlank, nonBlankText)

-- | @R<n>@, n from 1: built by 'parseRequirementId' and 'nextId' alone.
newtype RequirementId = RequirementId Natural
    deriving stock (Eq, Ord, Show)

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

versionText :: Version -> Text
versionText (Version n) = "v" <> tshow n

-- | Where a requirement comes from: the plan's acceptance criteria, a decision, a security topic, or feedback.
data Source = Plan | Decision | Security | Feedback
    deriving stock (Eq, Show, Enum, Bounded)

-- | As @--source@ and the log spell it.
sourceText :: Source -> Text
sourceText = \case
    Plan -> "plan"
    Decision -> "decision"
    Security -> "security"
    Feedback -> "feedback"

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
    Just (RequirementId n, _) -> RequirementId (n + 1)
    Nothing -> RequirementId 1

-- | The live requirements, by id.
live :: Requirements -> [(RequirementId, Versioned)]
live (Requirements entries) = [(rid, versioned) | (rid, Live versioned) <- Map.toAscList entries]

-- | Why a requirement's event is refused.
data Refusal
    = -- | No requirement has the id.
      Unknown RequirementId
    | -- | The id's requirement was dropped: it changes no more.
      Dropped RequirementId
    | -- | A change to the text it has already: no new version.
      Unchanged RequirementId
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

-- | A live requirement's text from here on, at its next version.
changed ::
    RequirementId -> NonBlank -> Requirements -> Either Refusal Requirements
changed rid text requirements@(Requirements entries) =
    liveAt rid requirements >>= \(Versioned (Version n) requirement) ->
        if requirement.text == text
            then Left (Unchanged rid)
            else
                Right
                    ( Requirements
                        ( Map.insert
                            rid
                            (Live (Versioned (Version (n + 1)) requirement {text}))
                            entries
                        )
                    )

-- | A live requirement leaves: its tombstone keeps the id.
dropped :: RequirementId -> Requirements -> Either Refusal Requirements
dropped rid requirements@(Requirements entries) =
    Requirements (Map.insert rid Tombstone entries) <$ liveAt rid requirements

liveAt :: RequirementId -> Requirements -> Either Refusal Versioned
liveAt rid (Requirements entries) = case Map.lookup rid entries of
    Just (Live versioned) -> Right versioned
    Just Tombstone -> Left (Dropped rid)
    Nothing -> Left (Unknown rid)

{- | The file pragmatic-review reads: a line per live requirement, @- R1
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
    requirementIdText rid
        <> " ("
        <> versionText versioned.version
        <> "): "
        <> nonBlankText versioned.requirement.text
