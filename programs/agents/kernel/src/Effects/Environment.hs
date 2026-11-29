-- | The process environment: the variables the installed wrapper and the session set, and the programs on @PATH@.
module Effects.Environment (
    Environment (..),
    lookupEnv,
    findExecutable,
    runEnvironmentIO,
) where

import Effectful (
    Dispatch (Dynamic),
    DispatchOf,
    Eff,
    Effect,
    IOE,
    liftIO,
    (:>),
 )
import Effectful.Dispatch.Dynamic (interpret, send)
import System.Directory qualified as Directory
import System.Environment qualified as Environment

data Environment :: Effect where
    LookupEnv :: String -> Environment m (Maybe String)
    -- | The program of this name @PATH@ finds first, if any.
    FindExecutable :: String -> Environment m (Maybe FilePath)

type instance DispatchOf Environment = Dynamic

lookupEnv :: (Environment :> es) => String -> Eff es (Maybe String)
lookupEnv = send . LookupEnv

findExecutable :: (Environment :> es) => String -> Eff es (Maybe FilePath)
findExecutable = send . FindExecutable

runEnvironmentIO :: (IOE :> es) => Eff (Environment : es) a -> Eff es a
runEnvironmentIO = interpret $ \_ -> \case
    LookupEnv name -> liftIO (Environment.lookupEnv name)
    FindExecutable name -> liftIO (Directory.findExecutable name)
