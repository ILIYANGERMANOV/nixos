{- | What the shell reads of the worktree from git, and the worktrees it
adds and removes for child runs, and the commits it fetches for a review:
the git on PATH, run in the current directory. A failed git command is the first line of why.
-}
module Effects.Git (
    Git (..),
    toplevel,
    headSha,
    headBranch,
    Since (..),
    numstatRange,
    diffCounts,
    originUrl,
    worktreeAdd,
    worktreeRemove,
    worktreePrune,
    Fetch (..),
    fetchCommit,
    fetchRef,
    fileAt,
    lineCount,
    runGitIO,
) where

import Control.Exception (throwIO)
import Data.ByteString (ByteString)
import Data.ByteString qualified as ByteString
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
import State.LineCounts (LineCounts, lineCountsOf)
import State.Review.Finding (FileAt (..), LineCount (..), Path, pathText)
import State.Run.Event (Branch (..), Sha (..))
import State.Show (firstLine, tshow)
import State.Step.Artifact (shaText)
import System.Exit (ExitCode (..))
import System.IO (hSetBinaryMode)
import System.Process (
    CreateProcess (std_out),
    StdStream (CreatePipe),
    proc,
    readProcessWithExitCode,
    waitForProcess,
    withCreateProcess,
 )

data Git :: Effect where
    Toplevel :: Git m (Either Text FilePath)
    HeadSha :: Git m (Maybe Sha)
    HeadBranch :: Git m (Maybe Branch)
    Numstat :: Since -> Sha -> Git m (Either Text Text)
    OriginUrl :: Git m (Either Text Text)
    WorktreeAdd :: FilePath -> Sha -> Git m (Either Text ())
    WorktreeRemove :: FilePath -> Git m (Either Text ())
    WorktreePrune :: Git m (Either Text ())
    FetchCommit :: Sha -> Fetch -> Git m (Either Text ())
    FileAtCommit :: Sha -> Path -> Git m FileAt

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

{- | What a diff runs from: a branch on origin, a commit, or a ref as named,
which git reads as a local branch or a sha.
-}
data Since = OriginBranch Branch | BaseCommit Sha | NamedRef Branch
    deriving stock (Eq, Show)

-- | The revision git reads for a 'Since'.
sinceRevision :: Since -> Text
sinceRevision = \case
    OriginBranch (Branch base) -> "origin/" <> base
    BaseCommit sha -> shaText sha
    NamedRef (Branch ref) -> ref

{- | The files and lines the commit changes against its merge base with
what the diff runs from, as GitHub's three-dot PR diff counts, or why git
failed.
-}
diffCounts :: (Git :> es) => Since -> Sha -> Eff es (Either Text LineCounts)
diffCounts since = fmap (fmap lineCountsOf) . send . Numstat since

-- | The range @git diff --numstat@ reads.
numstatRange :: Since -> Sha -> Text
numstatRange since head' = sinceRevision since <> "..." <> shaText head'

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

{- | The path at the commit, from the repo's top: a file and its lines, or
'Absent' where no file is, a directory included. A commit the repo lacks,
or any other failure of git, throws.
-}
fileAt :: (Git :> es) => Sha -> Path -> Eff es FileAt
fileAt sha = send . FileAtCommit sha

{- | The lines of a file's bytes, as an editor numbers them: a last line with
no newline counts.
-}
lineCount :: ByteString -> LineCount
lineCount bytes =
    LineCount
        ( fromIntegral (ByteString.count newline bytes)
            + if ByteString.null bytes || ByteString.last bytes == newline then 0 else 1
        )
  where
    newline = 10

runGitIO :: (IOE :> es) => Eff (Git : es) a -> Eff es a
runGitIO = interpret $ \_ -> \case
    Toplevel -> fmap (Text.unpack . Text.strip) <$> git ["rev-parse", "--show-toplevel"]
    HeadSha ->
        either (const Nothing) (Field.decode Field.sha . Text.strip)
            <$> git ["rev-parse", "--verify", "--quiet", "HEAD"]
    HeadBranch ->
        either (const Nothing) (Just . Branch . Text.strip)
            <$> git ["symbolic-ref", "--short", "--quiet", "HEAD"]
    -- @-M@ pins rename detection, which @diff.renames@ may turn off: a rename counts as one file on every machine.
    Numstat since head' -> git ["diff", "--numstat", "-M", numstatRange since head']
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
    -- The entry named exactly so: a pathspec with a trailing slash lists a directory's entries instead.
    FileAtCommit sha path ->
        git listing >>= \case
            Left why -> liftIO (throwIO (userError (Text.unpack why)))
            Right out -> case Text.splitOn "\t" (Text.dropWhileEnd (== '\NUL') out) of
                [entry, name]
                    | name == pathText path
                    , [_, "blob", object] <- Text.words entry ->
                        Present . lineCount <$> liftIO (blob (BlobId object))
                _ -> pure Absent
      where
        listing =
            [ "--literal-pathspecs"
            , "ls-tree"
            , "-z"
            , "--full-tree"
            , shaText sha
            , "--"
            , pathText path
            ]

-- | A blob's object name, as @git ls-tree@ prints it.
newtype BlobId = BlobId Text

-- | A blob's bytes, as they are: git's own output is text, a file's need not be.
blob :: BlobId -> IO ByteString
blob (BlobId object) =
    withCreateProcess
        (proc "git" ["cat-file", "blob", Text.unpack object]) {std_out = CreatePipe}
        $ \_ out _ process -> case out of
            Nothing -> throwIO (userError "git cat-file blob: no stdout")
            Just handle -> do
                hSetBinaryMode handle True
                bytes <- ByteString.hGetContents handle
                waitForProcess process >>= \case
                    ExitSuccess -> pure bytes
                    ExitFailure code ->
                        throwIO
                            (userError ("git cat-file blob " <> Text.unpack object <> ": exit " <> show code))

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
