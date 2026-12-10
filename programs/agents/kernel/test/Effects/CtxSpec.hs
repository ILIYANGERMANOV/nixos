{- | A branch's diff from the real @ctx@ on a temp repo, and the double the
shell specs run on failing as ctx does.
-}
module Effects.CtxSpec (spec) where

import Data.Map.Strict qualified as Map
import Data.Text (Text)
import Data.Text qualified as Text
import Doubles.Ctx (runCtxScripted)
import Effectful (Eff, IOE, runEff, runPureEff, (:>))
import Effectful.Exception (try)
import Effects.Ctx (Ctx, CtxDiff (..), CtxFailed, branchDiff, runCtxIO)
import Effects.FileSystem (
    RoFileSystem,
    WrFileSystem,
    inDirectory,
    runFileSystemIO,
 )
import Effects.TempRepo (commitIn, gitIn)
import State.Review.Gather (
    DiffFolder (..),
    SimilarCommit (..),
    parseSimilarCommits,
 )
import State.Review.Skip (Filter (..))
import State.Run.Event (Sha (..))
import State.Run.Event qualified as Event
import System.FilePath ((</>))
import System.IO.Temp (withSystemTempDirectory)
import Test.Hspec (Spec, around, describe, it, shouldBe)

spec :: Spec
spec = describe "Effects.Ctx" $ around withBranch $ do
    it
        "reads the folder ctx writes: each change, its rule files, earlier commits on its paths"
        $ \branch -> do
            diff <- inRepo branch (branchDiff (baseRef branch) branch.head)

            ( diff.folder.status
                , diff.rules
                , map (.subject) <$> parseSimilarCommits diff.similar
                )
                `shouldBe` ("M\ta.txt\nA\tb.txt\n", "CLAUDE.md\n", Right ["base" :: Text])

    it "reads each filter's paths, as the base tree's attributes mark them" $ \branch -> do
        diff <- inRepo branch (branchDiff (baseRef branch) branch.head)

        diff.folder.filtered
            `shouldBe` Map.fromList [(Generated, ""), (Vendored, "b.txt\n"), (Noise, "")]

    it
        "answers as ctx does: a diff of two commits, a failure for a head the repo lacks"
        $ \branch -> do
            let missing = Sha (Text.replicate 40 "f")
                program :: (Ctx :> es) => Eff es [Outcome]
                program =
                    traverse
                        (fmap outcome . try @CtxFailed . uncurry branchDiff)
                        [(baseRef branch, branch.head), (baseRef branch, missing)]
            diff <- inRepo branch (branchDiff (baseRef branch) branch.head)

            real <- inRepo branch program

            real `shouldBe` [Done, Failed]
            real
                `shouldBe` runPureEff (runCtxScripted [((baseRef branch, branch.head), diff)] program)

-- | The base as a ref: ctx takes its sha as git does any ref.
baseRef :: Branch -> Event.Branch
baseRef branch = let Sha sha = branch.base in Event.Branch sha

data Outcome = Done | Failed
    deriving stock (Eq, Show)

outcome :: Either CtxFailed CtxDiff -> Outcome
outcome = either (const Failed) (const Done)

{- | A repo whose branch edits @a.txt@ and adds @b.txt@ on @base@, which has
a rule file and marks @b.txt@ vendored.
-}
data Branch = Branch {work :: FilePath, base :: Sha, head :: Sha}

withBranch :: (Branch -> IO ()) -> IO ()
withBranch test = withSystemTempDirectory "state-ctx" $ \root -> do
    let work = root </> "work"
    _ <- gitIn root ["init", "--quiet", work]
    base <-
        commitIn
            work
            [ ("a.txt", "one\n")
            , ("CLAUDE.md", "rules\n")
            , (".gitattributes", "b.txt linguist-vendored\n")
            ]
            "base"
    head' <- commitIn work [("a.txt", "two\n"), ("b.txt", "new\n")] "branch"
    test Branch {work, base, head = head'}

inRepo :: Branch -> Eff '[Ctx, WrFileSystem, RoFileSystem, IOE] a -> IO a
inRepo branch = runEff . runFileSystemIO . runCtxIO . inDirectory branch.work
