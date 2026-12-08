-- | Git on a temp repo, for the specs that run the real git or ctx on one.
module Effects.TempRepo (gitIn, commitIn, headIn) where

import Data.Foldable (for_)
import Data.Text qualified as Text
import State.Run.Event (Sha (..))
import System.Directory (createDirectoryIfMissing)
import System.FilePath (takeDirectory, (</>))
import System.Process qualified as Process

-- | Git's stdout, run in the directory; a failure throws.
gitIn :: FilePath -> [String] -> IO String
gitIn dir args =
    Process.readCreateProcess (Process.proc "git" args) {Process.cwd = Just dir} ""

-- | A commit of these files, by path and content, on the repo's HEAD: its sha.
commitIn :: FilePath -> [(FilePath, String)] -> String -> IO Sha
commitIn dir files message = do
    for_ files $ \(path, text) -> do
        createDirectoryIfMissing True (takeDirectory (dir </> path))
        writeFile (dir </> path) text
    _ <- gitIn dir ["add", "--all"]
    _ <-
        gitIn
            dir
            [ "-c"
            , "user.name=t"
            , "-c"
            , "user.email=t@example.com"
            , "-c"
            , "commit.gpgsign=false"
            , "commit"
            , "--quiet"
            , "--allow-empty"
            , "-m"
            , message
            ]
    headIn dir

headIn :: FilePath -> IO Sha
headIn dir = Sha . Text.strip . Text.pack <$> gitIn dir ["rev-parse", "HEAD"]
