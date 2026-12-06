{- | The worktrees a child run gets, on a real repo, and the double the shell
specs run on answering as git does.
-}
module Effects.GitSpec (spec) where

import Data.Map.Strict qualified as Map
import Data.Set qualified as Set
import Data.Text qualified as Text
import Doubles.FileSystem (Disk (..), runFileSystemInMemory)
import Doubles.Git (OtherTops (..), Worktree (..), runGitScripted)
import Effectful (Eff, IOE, runEff, runPureEff, (:>))
import Effectful.State.Static.Local (State, evalState)
import Effects.FileSystem (
    RoFileSystem,
    WrFileSystem,
    inDirectory,
    runFileSystemIO,
 )
import Effects.Git (
    Git,
    headBranch,
    headSha,
    runGitIO,
    toplevel,
    worktreeAdd,
    worktreePrune,
    worktreeRemove,
 )
import State.Run.Event (Branch (..), Sha (..))
import System.Directory (
    canonicalizePath,
    doesDirectoryExist,
    removeDirectoryRecursive,
 )
import System.FilePath ((</>))
import System.IO.Temp (withSystemTempDirectory)
import System.Process qualified as Process
import Test.Hspec (Spec, around, describe, it, shouldBe, shouldReturn)

spec :: Spec
spec = describe "Effects.Git" $ around withRepo $ do
    it
        "adds a worktree detached at the commit, its missing parents made, git's top inside it"
        $ \repo -> do
            let child = repo.home </> "worktrees" </> "r1"

            (added, top, branch) <-
                inRepo repo $
                    (,,)
                        <$> worktreeAdd child repo.head
                        <*> inDirectory child toplevel
                        <*> inDirectory child headBranch

            (added, top, branch) `shouldBe` (Right (), Right child, Nothing)
            inRepo repo (inDirectory child headSha) `shouldReturn` Just repo.head

    it
        "answers as git does: adds, refuses a taken path, removes from inside, refuses a gone one"
        $ \repo -> do
            real <- inRepo repo (lifecycle (repo.home </> "worktrees" </> "r1") repo.head)

            real `shouldBe` inDouble (lifecycle "/state/worktrees/r1" repo.head)

    it "adds a worktree again where one was deleted by hand, once pruned" $ \repo -> do
        let child = repo.home </> "worktrees" </> "r1"
        _ <- inRepo repo (worktreeAdd child repo.head)
        removeDirectoryRecursive child

        again <- inRepo repo (worktreeAdd child repo.head)
        pruned <- inRepo repo (worktreePrune >> worktreeAdd child repo.head)

        (either (const "refused") (const "added") again, pruned)
            `shouldBe` ("refused" :: String, Right ())
        doesDirectoryExist child `shouldReturn` True

{- | What a child's worktree goes through: added, added again, its top
there, removed from inside it, removed again, and whether its directory
stays. A refusal is kept as refused alone: git's wording is its own.
-}
lifecycle ::
    (Git :> es, RoFileSystem :> es) => FilePath -> Sha -> Eff es Lifecycle
lifecycle child sha = do
    added <- worktreeAdd child sha
    again <- worktreeAdd child sha
    top <- inDirectory child toplevel
    removed <- inDirectory child (worktreeRemove child)
    gone <- worktreeRemove child
    pure
        Lifecycle
            { added = outcome added
            , addedAgain = outcome again
            , topIsChild = top == Right child
            , removed = outcome removed
            , removedAgain = outcome gone
            }
  where
    outcome = either (const Refused) (const Done)

data Lifecycle = Lifecycle
    { added :: Outcome
    , addedAgain :: Outcome
    , topIsChild :: Bool
    , removed :: Outcome
    , removedAgain :: Outcome
    }
    deriving stock (Eq, Show)

data Outcome = Done | Refused
    deriving stock (Eq, Show)

-- | A repo with one commit, and a state home beside it that does not exist yet.
data Repo = Repo {work :: FilePath, home :: FilePath, head :: Sha}

-- | The temp dir resolved, as git names its worktrees by resolved paths.
withRepo :: (Repo -> IO ()) -> IO ()
withRepo test = withSystemTempDirectory "state-git" $ \raw -> do
    root <- canonicalizePath raw
    let work = root </> "work"
    _ <- gitIn root ["init", "--quiet", work]
    _ <-
        gitIn work (identity <> ["commit", "--quiet", "--allow-empty", "-m", "first"])
    sha <- gitIn work ["rev-parse", "HEAD"]
    test
        Repo {work, home = root </> "state", head = Sha (Text.strip (Text.pack sha))}
  where
    identity =
        [ "-c"
        , "user.name=t"
        , "-c"
        , "user.email=t@example.com"
        , "-c"
        , "commit.gpgsign=false"
        ]
    gitIn dir args =
        Process.readCreateProcess (Process.proc "git" args) {Process.cwd = Just dir} ""

-- | The program on the real git, run in the repo's main worktree.
inRepo :: Repo -> Eff '[Git, WrFileSystem, RoFileSystem, IOE] a -> IO a
inRepo repo = runEff . runFileSystemIO . runGitIO . inDirectory repo.work

-- | The program on the double, run in its main worktree @/work@.
inDouble ::
    Eff '[Git, WrFileSystem, RoFileSystem, State OtherTops, State Disk] a -> a
inDouble =
    runPureEff
        . evalState
            Disk
                { files = Map.empty
                , dirs = Set.fromList ["/", "/work", "/work/.git"]
                , cwd = "/work"
                }
        . evalState (OtherTops [])
        . runFileSystemInMemory
        . runGitScripted
            Worktree
                { gitDir = Right "/work/.git"
                , head = Nothing
                , branch = Just (Branch "main")
                , numstats = []
                , origin = Nothing
                }
