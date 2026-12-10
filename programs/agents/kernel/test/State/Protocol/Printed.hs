-- | The advice as a golden pins it: what @state next@ prints for a run.
module State.Protocol.Printed (printed) where

import Data.Text (Text)
import Data.Text qualified as Text
import State.Protocol.Advice (
    Advice (action, facts, gathered, prompt),
    deliver,
    deliverMore,
    deliverPrompt,
    explained,
    skippable,
 )
import State.Run.Fold (RunState (..))

{- | The advice as @state next@ prints it, less what only a live run adds: the
events it records, its refusals and its unsynced PR notes.
-}
printed :: RunState -> Advice -> Text
printed run advice =
    Text.unlines
        ( deliver Nothing run.start advice.action
            : deliverMore Nothing run.start advice
                <> [ "  " <> line
                   | line <- explained Nothing run.start advice <> advice.facts <> skippable run
                   ]
                <> [deliverPrompt run.start advice | not (Text.null advice.prompt)]
                <> concat [[""] <> advice.gathered | not (null advice.gathered)]
        )
