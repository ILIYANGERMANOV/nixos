{- | Why a session started on a run: the harness started it, or the
session's own @state init@ bound it to the run, taking the run over. A
session start stores it under its payload's @source@.
-}
module State.Run.Trigger (
    Trigger (..),
    triggerText,
    parseTrigger,
    StartSource (..),
    startSourceName,
) where

import Data.Text (Text)

data Trigger = ByHarness StartSource | ByInit
    deriving stock (Eq, Show)

-- | Why the harness started a session: @vocabulary.json@'s sources, in its order.
data StartSource = Startup | Resumed | Compact | Clear
    deriving stock (Eq, Show, Enum, Bounded)

-- | A trigger as stored: the hook's own word, and @init@ for a bind.
triggerText :: Trigger -> Text
triggerText = \case
    ByHarness source -> startSourceName source
    ByInit -> "init"

parseTrigger :: Text -> Maybe Trigger
parseTrigger raw =
    lookup
        raw
        [ (triggerText trigger, trigger)
        | trigger <- ByInit : map ByHarness [minBound .. maxBound]
        ]

startSourceName :: StartSource -> Text
startSourceName = \case
    Startup -> "startup"
    Resumed -> "resume"
    Compact -> "compact"
    Clear -> "clear"
