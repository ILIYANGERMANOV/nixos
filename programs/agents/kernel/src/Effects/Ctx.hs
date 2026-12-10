{- | A branch's diff as the @ctx@ on PATH writes it, run in the current
directory: the merge base of two commits to the second, read back from the
folder @ctx diff@ prints. A @ctx@ that fails, as on a commit the repo lacks,
throws 'CtxFailed': a review never reads a diff it could not get.
-}
module Effects.Ctx (
    Ctx (..),
    CtxDiff (..),
    CtxFailed (..),
    branchDiff,
    runCtxIO,
) where

import Control.Exception (Exception)
import Data.ByteString qualified as ByteString
import Data.Map.Strict qualified as Map
import Data.Text (Text)
import Data.Text qualified as Text
import Data.Text.Encoding (decodeUtf8Lenient)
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
import Effectful.Exception (throwIO)
import State.Review.Gather (DiffFolder (..))
import State.Review.Skip (filterName)
import State.Run.Event (Branch (..))
import State.Step.Artifact (Sha, shaText)
import System.Directory (doesFileExist)
import System.Exit (ExitCode (..))
import System.FilePath ((</>))
import System.Process (readProcessWithExitCode)

data Ctx :: Effect where
    BranchDiff :: Branch -> Sha -> Ctx m CtxDiff

type instance DispatchOf Ctx = Dynamic

-- | The files of a @ctx diff@ folder a review gathers.
data CtxDiff = CtxDiff
    { folder :: DiffFolder
    , rules :: Text
    -- ^ The repo's rule files for the changed paths, one per line.
    , similar :: Text
    -- ^ Earlier commits on the changed paths, @<sha> <subject>@ per line.
    }
    deriving stock (Eq, Show)

-- | What @ctx@ printed on stderr when it failed: its message and fix line.
newtype CtxFailed = CtxFailed Text
    deriving stock (Show)

instance Exception CtxFailed

{- | @ctx diff <base> <head>@: merge-base(base, head) .. head, committed
files only. The base is any ref git reads: a branch or a sha.
-}
branchDiff :: (Ctx :> es) => Branch -> Sha -> Eff es CtxDiff
branchDiff base = send . BranchDiff base

runCtxIO :: (IOE :> es) => Eff (Ctx : es) a -> Eff es a
runCtxIO = interpret $ \_ -> \case
    BranchDiff (Branch base) head' ->
        liftIO
            ( readProcessWithExitCode
                "ctx"
                ["diff", Text.unpack base, Text.unpack (shaText head')]
                ""
            )
            >>= \case
                (ExitSuccess, out, _) -> liftIO (readFolder (takeWhile (/= '\n') out))
                (ExitFailure _, _, err) -> throwIO (CtxFailed (Text.pack err))

{- | Bytes decoded leniently: a diff holds whatever encoding its files use,
and a byte that is not UTF-8 reads as U+FFFD.
-}
readFolder :: FilePath -> IO CtxDiff
readFolder dir =
    CtxDiff
        <$> ( DiffFolder
                <$> file "index"
                <*> file "status"
                <*> file "diff"
                <*> (Map.fromList <$> traverse filtered [minBound .. maxBound])
            )
        <*> file "rules"
        <*> file "similar"
  where
    file name = decodeUtf8Lenient <$> ByteString.readFile (dir </> name)
    -- An older ctx on PATH writes no file of a newer filter: none marked.
    filtered kind = do
        let name = Text.unpack (filterName kind)
        exists <- doesFileExist (dir </> name)
        (,) kind <$> if exists then file name else pure ""
