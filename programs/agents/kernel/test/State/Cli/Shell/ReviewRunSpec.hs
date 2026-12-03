{- | A standalone review run over the test doubles: @state init --flow
review@ takes its target, and @state next@ walks the review-lead from the
tier to the locked reviewers it seeds.
-}
module State.Cli.Shell.ReviewRunSpec (spec) where

import Data.IORef (IORef)
import Data.Text (Text)
import Data.Text qualified as Text
import State.Cli.Shell.World
import Test.Hspec (
    Spec,
    before,
    describe,
    it,
    shouldBe,
    shouldContain,
    shouldReturn,
 )

spec :: Spec
spec = describe "a review run over the doubles" $ before newWorld $ do
    it "state next at tier advises tier.done and names the PR it reviews" $ \world -> do
        advice <- atTier world ["--pr", prUrl]
        take 1 advice
            `shouldBe` [ "RUN state record tier.done <docs-only|code|sensitive> "
                            <> "[--changes-model] [--changes-tests] [--sweep-hit] [--trivial]"
                       ]
        advice `shouldContain` ["  it reviews the PR " <> prUrl]

    it "state next at tier names the base a review of a diff runs from" $ \world -> do
        advice <- atTier world ["--base", "main"]
        advice `shouldContain` ["  it reviews the diff from main to HEAD"]

    it "state next at group names the locked reviewers the tier seeds" $ \world -> do
        _ <- atTier world ["--pr", prUrl]
        _ <-
            succeeded =<< state world ["record", "tier.done", "code", "--changes-model"]
        advice <- succeeded =<< state world ["next"]
        filter ("  locked reviewers" `Text.isPrefixOf`) advice
            `shouldBe` ["  locked reviewers the kernel seeds, never dropped: blockers, house-rules"]
        advice `shouldContain` ["  with no requirement group, also regressions"]

    it "refuses a review run with no target, logging no run" $ \world -> do
        refused <- state world ["init", "--notes", "/notes", "--flow", "review"]
        (refused.code, refused.out, refused.err)
            `shouldBe` ( 2
                       , []
                       ,
                           [ "state init: --flow review - a review run reviews a PR or a diff: "
                                <> "name --pr <url> or --base <ref>"
                           , "fix: state init --notes /tmp/review-<owner>-<repo>-<slug>/ "
                                <> "--flow review --pr <url>"
                           ]
                       )
        loggedEvents world `shouldReturn` []

-- | A review run of this target past its Fuel, at Balanced; @state next@'s advice at tier.
atTier :: IORef World -> [Text] -> IO [Text]
atTier world target = do
    _ <- startedIn world (["--flow", "review"] <> target)
    _ <- succeeded =<< state world ["record", "fuel.set", "balanced"]
    succeeded =<< state world ["next"]
