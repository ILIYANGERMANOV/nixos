-- | A process environment of the given variables only, and the given executables.
module Doubles.Environment (runEnvironmentGiven) where

import Data.List (find)
import Data.Map.Strict (Map)
import Data.Map.Strict qualified as Map
import Data.Set (Set)
import Data.Set qualified as Set
import Effectful (Eff)
import Effectful.Dispatch.Dynamic (interpret)
import Effects.Environment (Environment (..))
import System.FilePath (splitSearchPath, (</>))

{- | The variables, and the executable files: a program is found as the real
lookup finds it, in the first directory of @PATH@ holding it.
-}
runEnvironmentGiven ::
    Map String String -> Set FilePath -> Eff (Environment : es) a -> Eff es a
runEnvironmentGiven vars executables = interpret $ \_ -> \case
    LookupEnv name -> pure (Map.lookup name vars)
    FindExecutable name ->
        pure
            ( find
                (`Set.member` executables)
                [dir </> name | dir <- foldMap splitSearchPath (Map.lookup "PATH" vars)]
            )
