{- | What the shell reads of the worktree from git, and the worktrees it
adds and removes for child runs, and the commits it fetches for a review:
the git on PATH, run in the current directory. A failed git command is the first line of why.
-}
module Effects.Git (
    Git (..),
    toplevel,
    headSha,
    headBranch,
    numstat,
    originUrl,
    worktreeAdd,
    worktreeRemove,
    worktreePrune,
    Fetch (..),
    fetchCommit,
    fetchRef,
    runGitIO,
) where

import Data.Either (isRight)
import Data.Field qualified as Field
import Data.Functor (void)
import Data.Text (Text)
import Data.Text qualified as Text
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
import Numeric.Natural (Natural)
import State.Run.Event (Branch (..), Sha (..))
import State.Show (firstLine, tshow)
import State.Step.Artifact (shaText)
import System.Exit (ExitCode (..))
import System.Process (readProcessWithExitCode)

data Git :: Effect where
    Toplevel :: Git m (Either Text FilePath)
    HeadSha :: Git m (Maybe Sha)
    HeadBranch :: Git m (Maybe Branch)
    Numstat :: Branch -> Git m (Either Text Text)
    OriginUrl :: Git m (Either Text Text)
    WorktreeAdd :: FilePath -> Sha -> Git m (Either Text ())
    WorktreeRemove :: FilePath -> Git m (Either Text ())
    WorktreePrune :: Git m (Either Text ())
    FetchCommit :: Sha -> Fetch -> Git m (Either Text ())

type instance DispatchOf Git = Dynamic

-- | What to fetch from origin to get a commit.
data Fetch
    = -- | The commit by its sha, as GitHub serves any commit a ref reaches.
      ShaOnOrigin
    | -- | GitHub's ref @pull/<n>/head@, which reaches a PR's head: from a fork too.
      PullHead Natural
    deriving stock (Eq, Show)

-- | The worktree's absolute top directory, or why git found none.
toplevel :: (Git :> es) => Eff es (Either Text FilePath)
toplevel = send Toplevel

-- | HEAD, or 'Nothing' before the first commit.
headSha :: (Git :> es) => Eff es (Maybe Sha)
headSha = send HeadSha

-- | The branch HEAD is on, or 'Nothing' when it is detached.
headBranch :: (Git :> es) => Eff es (Maybe Branch)
headBranch = send HeadBranch

-- | @git diff --numstat@ of HEAD against its merge base with the base on origin, or why it failed.
numstat :: (Git :> es) => Branch -> Eff es (Either Text Text)
numstat = send . Numstat

{- | The URL of the remote @origin@, as git expands it (@insteadOf@ applied),
or why git has none.
-}
originUrl :: (Git :> es) => Eff es (Either Text Text)
originUrl = send OriginUrl

{- | A new worktree of this repo at the path, its HEAD detached at the
commit, the path's missing parents made; or why git refused, as for a path
that holds a worktree or other files.
-}
worktreeAdd :: (Git :> es) => FilePath -> Sha -> Eff es (Either Text ())
worktreeAdd path = send . WorktreeAdd path

{- | The worktree at the path removed, its changes with it (@--force@), even
from inside it; or why git refused, as for a path that is no worktree.
-}
worktreeRemove :: (Git :> es) => FilePath -> Eff es (Either Text ())
worktreeRemove = send . WorktreeRemove

-- | The repo's record of each worktree whose directory is gone, dropped.
worktreePrune :: (Git :> es) => Eff es (Either Text ())
worktreePrune = send WorktreePrune

{- | The commit in this repo: already here, or fetched from origin. Or why
not, as for a ref origin lacks or one that no longer reaches the commit.
-}
fetchCommit :: (Git :> es) => Sha -> Fetch -> Eff es (Either Text ())
fetchCommit sha = send . FetchCommit sha

runGitIO :: (IOE :> es) => Eff (Git : es) a -> Eff es a
runGitIO = interpret $ \_ -> \case
    Toplevel -> fmap (Text.unpack . Text.strip) <$> git ["rev-parse", "--show-toplevel"]
    HeadSha ->
        either (const Nothing) (Field.decode Field.sha . Text.strip)
            <$> git ["rev-parse", "--verify", "--quiet", "HEAD"]
    HeadBranch ->
        either (const Nothing) (Just . Branch . Text.strip)
            <$> git ["symbolic-ref", "--short", "--quiet", "HEAD"]
    Numstat (Branch base) -> git ["diff", "--numstat", "origin/" <> base <> "...HEAD"]
    OriginUrl -> fmap Text.strip <$> git ["remote", "get-url", "origin"]
    WorktreeAdd path (Sha sha) ->
        void <$> git ["worktree", "add", "--detach", Text.pack path, sha]
    WorktreeRemove path -> void <$> git ["worktree", "remove", "--force", Text.pack path]
    WorktreePrune -> void <$> git ["worktree", "prune"]
    FetchCommit sha from ->
        hasCommit sha >>= \case
            True -> pure (Right ())
            False ->
                git ["fetch", "--quiet", "origin", ref] >>= \case
                    Left why -> pure (Left why)
                    Right _ ->
                        hasCommit sha >>= \case
                            True -> pure (Right ())
                            False -> pure (Left (shaText sha <> " is not on origin's " <> ref))
      where
        ref = fetchRef sha from

-- | The ref @git fetch origin@ asks for to get the commit.
fetchRef :: Sha -> Fetch -> Text
fetchRef sha = \case
    ShaOnOrigin -> shaText sha
    PullHead n -> "pull/" <> tshow n <> "/head"

hasCommit :: (IOE :> es) => Sha -> Eff es Bool
hasCommit sha = isRight <$> git ["cat-file", "-e", shaText sha <> "^{commit}"]

-- | Stdout, or the first line of why git failed.
git :: (IOE :> es) => [Text] -> Eff es (Either Text Text)
git args =
    liftIO (readProcessWithExitCode "git" (map Text.unpack args) "") >>= \case
        (ExitSuccess, out, _) -> pure (Right (Text.pack out))
        (ExitFailure code, _, err) ->
            pure (Left ("git " <> Text.unwords args <> ": " <> orExit code (firstLine err)))
  where
    orExit code line = if Text.null line then "exit " <> Text.pack (show code) else line
