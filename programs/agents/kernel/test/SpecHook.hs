-- | Wraps every spec item of the suite: hspec-discover applies 'hook' to all.
module SpecHook (hook) where

import Control.Monad ((>=>))
import System.Timeout (timeout)
import Test.Hspec (Spec, around_, expectationFailure)

{- | No item may run past 'limitSeconds': a fold or property that never leaves
a loop fails here instead of hanging the suite. An e2e item's time scales with
the CPU share it gets: the 10x round item spawns hundreds of processes and
takes ~14s on an idle machine. A loaded CI runner pushed two items past a
60s limit (#787), so the limit is far above any item, and still catches a hang.
-}
hook :: Spec -> Spec
hook =
    around_
        ( timeout (limitSeconds * 1000000)
            >=> maybe
                ( expectationFailure
                    ( "timed out after "
                        <> show limitSeconds
                        <> "s: a fold or property never ends"
                    )
                )
                pure
        )

limitSeconds :: Int
limitSeconds = 300
