{- | A worktree as git reports it: its git dir, HEAD, branch, the
@--numstat@ of each commit against each base the repo has, the commits it
has and origin can send, and the files at its commits. Or no git on the
@PATH@ at all. A directory in one of the other worktrees ('OtherTops') is
in that one; a worktree added or removed joins or leaves them, its
directories on the disk with it. Every worktree shares HEAD and branch.
-}
module Doubles.Git (
    Worktree (..),
    OtherTops (..),
    runGitScripted,
    runGitMissing,
) where

import Data.List (isPrefixOf)
import Data.Map.Strict qualified as Map
import Data.Set qualified as Set
import Data.Text (Text)
import Data.Text qualified as Text
import Data.Text.Encoding (encodeUtf8)
import Doubles.FileSystem (Disk (..), absolute, ancestors)
import Effectful (Eff, (:>))
import Effectful.Dispatch.Dynamic (interpret)
import Effectful.Exception (throwIO)
import Effectful.State.Static.Local (State, get, gets, modify)
import Effects.Git (
    Fetch (..),
    Git (..),
    Since,
    fetchRef,
    lineCount,
    numstatRange,
 )
import Numeric.Natural (Natural)
import State.Review.Finding (FileAt (..), pathText)
import State.Run.Event (Branch (..), Sha (..))
import System.FilePath (splitDirectories, takeDirectory, (</>))
import System.IO.Error (doesNotExistErrorType, mkIOError)

data Worktree = Worktree
    { gitDir :: Either Text FilePath
    -- ^ Or why git found no work tree.
    , head :: Maybe Sha
    , branch :: Maybe Branch
    , numstats :: [((Since, Sha), Text)]
    -- ^ By what the diff runs from and to; a range the repo lacks fails as git does.
    , origin :: Maybe Text
    -- ^ The URL of the remote @origin@ every worktree shares, if there is one.
    , history :: [Sha]
    -- ^ The repo's commits besides HEAD.
    , onOrigin :: [Sha]
    -- ^ The commits origin serves by sha.
    , pullHeads :: [(Natural, Sha)]
    -- ^ Origin's @pull/<n>/head@ refs, each at its PR's head.
    , committed :: [((Sha, Text), Text)]
    -- ^ Each file's text at a commit, by its path from the top: the repo has each such commit.
    }

-- | The other worktrees' tops, each with its git dir at its top's @.git@.
newtype OtherTops = OtherTops [FilePath]

runGitScripted ::
    (State Disk :> es, State OtherTops :> es) =>
    Worktree ->
    Eff (Git : es) a ->
    Eff es a
runGitScripted worktree = interpret $ \_ -> \case
    -- A main worktree's git dir is its top's @.git@.
    Toplevel -> fmap takeDirectory <$> gitDirHere worktree
    HeadSha -> pure worktree.head
    HeadBranch -> pure worktree.branch
    Numstat since head' -> pure $ case lookup (since, head') worktree.numstats of
        Just out -> Right out
        Nothing ->
            Left
                ( "git diff --numstat -M "
                    <> range
                    <> ": fatal: ambiguous argument '"
                    <> range
                    <> "': unknown revision or path not in the working tree."
                )
      where
        range = numstatRange since head'
    OriginUrl ->
        pure
            ( maybe
                (Left "git remote get-url origin: error: No such remote 'origin'")
                Right
                worktree.origin
            )
    WorktreeAdd path (Sha sha) -> do
        top <- absolute path
        -- git takes an empty directory, never a file, one with entries or
        -- a worktree it still records, its directory gone or not.
        OtherTops tops <- get
        onDisk <-
            gets @Disk
                ( \d ->
                    Map.member top d.files
                        || any
                            (\entry -> entry /= top && under top entry)
                            (Set.toList d.dirs <> Map.keys d.files)
                )
        here <- gitDirHere worktree
        case (here, onDisk || top `elem` tops) of
            (Left why, _) -> pure (Left why)
            (Right _, True) ->
                pure
                    ( Left
                        ( "git worktree add --detach "
                            <> Text.pack path
                            <> " "
                            <> sha
                            <> ": fatal: '"
                            <> Text.pack path
                            <> "' already exists"
                        )
                    )
            (Right _, False) -> do
                modify (\(OtherTops known) -> OtherTops (top : known))
                modify @Disk
                    (\d -> d {dirs = d.dirs <> Set.fromList ((top </> ".git") : ancestors top)})
                pure (Right ())
    WorktreeRemove path -> do
        top <- absolute path
        gets (\(OtherTops tops) -> top `elem` tops) >>= \case
            False ->
                pure
                    ( Left
                        ( "git worktree remove --force "
                            <> Text.pack path
                            <> ": fatal: '"
                            <> Text.pack path
                            <> "' is not a working tree"
                        )
                    )
            True -> do
                modify (\(OtherTops tops) -> OtherTops (filter (/= top) tops))
                modify @Disk
                    ( \d ->
                        d
                            { dirs = Set.filter (not . under top) d.dirs
                            , files = Map.filterWithKey (\file _ -> not (under top file)) d.files
                            }
                    )
                pure (Right ())
    WorktreePrune -> do
        dirs <- gets @Disk (.dirs)
        Right ()
            <$ modify (\(OtherTops tops) -> OtherTops (filter (`Set.member` dirs) tops))
    -- A fetched commit is not kept: a second fetch of it fetches again, to the same end.
    FetchCommit sha@(Sha text) from
        | hasCommit worktree sha -> pure (Right ())
        | otherwise -> pure $ case (worktree.origin, from) of
            (Nothing, _) ->
                Left
                    ( "git fetch --quiet origin "
                        <> ref
                        <> ": fatal: 'origin' does not appear to be a git repository"
                    )
            (Just _, ShaOnOrigin)
                | sha `elem` worktree.onOrigin -> Right ()
                | otherwise ->
                    Left
                        ( "git fetch --quiet origin "
                            <> ref
                            <> ": fatal: remote error: upload-pack: not our ref "
                            <> text
                        )
            (Just _, PullHead n) -> case lookup n worktree.pullHeads of
                Just tip | tip == sha -> Right ()
                Just _ -> Left (text <> " is not on origin's " <> ref)
                Nothing ->
                    Left
                        ( "git fetch --quiet origin "
                            <> ref
                            <> ": fatal: couldn't find remote ref "
                            <> ref
                        )
      where
        ref = fetchRef sha from
    FileAtCommit sha@(Sha text) path
        | hasCommit worktree sha ->
            pure
                ( maybe
                    Absent
                    (Present . lineCount . encodeUtf8)
                    (lookup (sha, pathText path) worktree.committed)
                )
        | otherwise ->
            throwIO
                (userError ("git ls-tree: fatal: not a tree object " <> Text.unpack text))

-- | Whether the repo holds the commit: its HEAD, one in its history, or one a file was committed at.
hasCommit :: Worktree -> Sha -> Bool
hasCommit worktree sha =
    Just sha == worktree.head
        || sha `elem` worktree.history
        || any ((== sha) . fst . fst) worktree.committed

-- | The git dir of the worktree the current directory is in.
gitDirHere ::
    (State Disk :> es, State OtherTops :> es) =>
    Worktree -> Eff es (Either Text FilePath)
gitDirHere worktree = do
    cwd <- gets @Disk (.cwd)
    OtherTops tops <- get
    pure $ case [top | top <- tops, under top cwd] of
        top : _ -> Right (top </> ".git")
        [] -> worktree.gitDir

-- | Whether the path is the top or in it.
under :: FilePath -> FilePath -> Bool
under top path = splitDirectories top `isPrefixOf` splitDirectories path

-- | No git to start: every call throws as the real spawn does, does-not-exist.
runGitMissing :: Eff (Git : es) a -> Eff es a
runGitMissing = interpret $ \_ _ ->
    throwIO
        ( mkIOError
            doesNotExistErrorType
            "readCreateProcessWithExitCode: posix_spawnp"
            Nothing
            (Just "git")
        )
