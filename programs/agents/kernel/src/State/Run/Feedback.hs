-- | The user's feedback on a run (@state feedback@): logged only, the run never reads it.
module State.Run.Feedback (
    Sentiment (..),
    sentimentText,
) where

import Data.Text (Text)

-- | How the user feels about the work the feedback is on.
data Sentiment = Negative | Neutral | Positive
    deriving stock (Eq, Show, Enum, Bounded)

-- | As @--sentiment@ and the log spell it.
sentimentText :: Sentiment -> Text
sentimentText = \case
    Negative -> "negative"
    Neutral -> "neutral"
    Positive -> "positive"
