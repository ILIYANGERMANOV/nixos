{- | A review's gather as @state next@ reads it at @gather@, on the world's
doubles: every source a read gives, or an outage and no source.
-}
module State.Cli.Shell.GatherSpec (spec) where

import Data.Aeson (Value, object, (.=))
import Data.Bifunctor (first)
import Data.Either (isLeft)
import Data.IORef (modifyIORef')
import Data.List.NonEmpty (NonEmpty (..))
import Data.Map.Strict qualified as Map
import Data.Maybe (fromMaybe)
import Data.Text (Text)
import Data.Text qualified as Text
import Effects.Ctx (CtxDiff (..))
import State.Category.Graph (Node (At), OpenGraph (..), graph)
import State.Cli.Shell qualified as Shell
import State.Cli.Shell.World (World (..), headOf, inWorld, newWorld)
import State.Flow.Block qualified as Block
import State.Review.Finding (Finding (..), findingIdText)
import State.Review.Gather (DiffFolder (..), gatherQuery, similarPrsQuery)
import State.Review.Log qualified as Log
import State.Run.Event (
    Branch (..),
    Event (..),
    RunFlow (..),
    Sha (..),
    Start (..),
    Url (..),
 )
import State.Run.EventGen (logOf, start, started)
import State.Run.Fold (RunState (..), replay)
import State.Step.Artifact (PrAddress (..), ReviewTarget (..), parseRepo)
import Test.Hspec (Spec, describe, it, shouldBe, shouldSatisfy)

spec :: Spec
spec = describe "State.Cli.Shell gather" $ do
    it "logs every mechanical source of a PR, its body from GitHub" $ do
        world <- newWorld
        modifyIORef' world onGitHub
        gathered <- inWorld world (Shell.gatherSources (atGather (ReviewsPr pr)))
        fmap sourcesOf gathered
            `shouldBe` Right
                [ ("diff_index", "")
                , ("repo_rules", "CLAUDE.md\n")
                , ("similar_prs", "")
                , ("pr_body", "Fixes the parser.")
                , ("linked_issue", "")
                , ("earlier_threads", "")
                ]
    it "logs each similar commit's PR with what was said on it" $ do
        world <- newWorld
        modifyIORef' world (withSimilar . onGitHub)
        gathered <- inWorld world (Shell.gatherSources (atGather (ReviewsPr pr)))
        fmap (lookup "similar_prs" . sourcesOf) gathered
            `shouldSatisfy` \case
                Right (Just body) ->
                    all
                        (`Text.isInfixOf` body)
                        [ "## #12 Add a limiter (MERGED)"
                        , "Counts in memory."
                        , "**@alice** (2026-01-02T03:04:05Z, comment): Ship it."
                        ]
                _ -> False
    it "logs a diff with no PR's three PR sources empty, and asks GitHub nothing" $ do
        world <- newWorld
        modifyIORef' world (\w -> w {ctxDiffs = [((Branch "main", headOf 0), diff)]})
        gathered <-
            inWorld world (Shell.gatherSources (atGather (ReviewsFrom (Branch "main"))))
        fmap sourcesOf gathered
            `shouldBe` Right
                [ ("diff_index", "")
                , ("repo_rules", "CLAUDE.md\n")
                , ("similar_prs", "")
                , ("pr_body", "")
                , ("linked_issue", "")
                , ("earlier_threads", "")
                ]
    it "fails, logging nothing, when GitHub fails" $
        gatherWith (\w -> w {graphql = []}) >>= (`shouldSatisfy` isLeft)
    it "fails, logging nothing, when a git fetch fails" $
        gatherWith (\w -> w {originShas = []}) >>= (`shouldSatisfy` isLeft)
    it "fails, logging nothing, when ctx fails" $
        gatherWith (\w -> w {ctxDiffs = []}) >>= (`shouldSatisfy` isLeft)
    -- The gather block is in no flow yet, so no run reaches it through `state next`: its write replays on the block alone.
    it
        "takes a run past gather in one write, with every source it reads and our earlier finding"
        $ do
            world <- newWorld
            modifyIORef' world (withEarlier . onGitHub)
            written <- inWorld world (Shell.gatherSources (atGather (ReviewsPr pr)))
            let after =
                    either
                        (Left . show)
                        (first show . replay gatherGraph . logOf . (started :|))
                        written
            fmap
                ( \state ->
                    ( state.at == At gatherGraph.inPort
                    , Map.size state.review.sources
                    , map (findingIdText . (.finding.id)) (Map.elems state.review.found)
                    )
                )
                after
                `shouldBe` Right (False, 6, ["1.tests.1"])
    it "reads at a review run's gather only, and not once past it" $ do
        world <- newWorld
        modifyIORef' world onGitHub
        written <- inWorld world (Shell.gatherSources (atGather (ReviewsPr pr)))
        let targetAfter first' events =
                fmap (.target) . Shell.gatherAt
                    <$> replay gatherGraph (logOf (first' :| events))
            review = Started start {flow = Reviews (ReviewsPr pr)}
        fmap
            ( \events -> (targetAfter review [], targetAfter started [], targetAfter review events)
            )
            written
            `shouldBe` Right (Right (Just (ReviewsPr pr)), Right Nothing, Right Nothing)
  where
    gatherWith broken = do
        world <- newWorld
        modifyIORef' world (broken . onGitHub)
        inWorld world (Shell.gatherSources (atGather (ReviewsPr pr)))

-- | The gather block alone: no flow holds it yet.
gatherGraph :: OpenGraph
gatherGraph = either (error . show) id (graph Block.reviewGather)

-- | A review run at its gather, the step in no scope.
atGather :: ReviewTarget -> Shell.AtGather
atGather target = Shell.AtGather target mempty

-- | GitHub's reply holding our round 1 summary, its one bullet a finding.
withEarlier :: World -> World
withEarlier w = w {graphql = [(query, replyWith [summary]) | (query, _) <- w.graphql]}
  where
    summary =
        object
            [ "viewerDidAuthor" .= True
            , "author" .= object ["login" .= ("github-actions" :: Text)]
            , "createdAt" .= ("2026-01-02T03:04:05Z" :: Text)
            , "body"
                .= ( "## Changes needed\n\n- **Minor** - No test covers the 429 reply. `src/api.test.ts`\n  <!-- review:F1.tests.1 round:1 -->\n" ::
                        Text
                   )
            ]

pr :: Url
pr = Url "https://github.com/o/r/pull/1"

hexBase, hexHead :: Text
hexBase = Text.replicate 40 "a"
hexHead = Text.replicate 40 "b"

base, head' :: Sha
base = Sha hexBase
head' = Sha hexHead

-- | GitHub holding the PR, origin both its commits, and ctx their diff.
onGitHub :: World -> World
onGitHub w =
    w
        { graphql = [(gatherQuery (PrAddress repo 1), reply)]
        , origin = Just "https://github.com/o/r"
        , originShas = [base]
        , originPulls = [(1, head')]
        , ctxDiffs = [((Branch hexBase, head'), diff)]
        }
  where
    repo = fromMaybe (error "a repo") (parseRepo "o/r")

-- | ctx naming one earlier commit, which GitHub links to merged PR #12.
withSimilar :: World -> World
withSimilar w =
    w
        { ctxDiffs =
            [((Branch hexBase, head'), diff {similar = hexEarlier <> " Add a limiter\n"})]
        , graphql =
            w.graphql
                <> [(similarPrsQuery repo (Sha hexEarlier :| []), similarReply)]
        }
  where
    repo = fromMaybe (error "a repo") (parseRepo "o/r")
    hexEarlier = Text.replicate 40 "c"
    similarReply =
        object
            [ "data"
                .= object
                    [ "repository"
                        .= object
                            [ "c0"
                                .= object
                                    [ "associatedPullRequests"
                                        .= object
                                            [ "nodes"
                                                .= [ object
                                                        [ "number" .= (12 :: Int)
                                                        , "title" .= ("Add a limiter" :: Text)
                                                        , "url" .= ("https://github.com/o/r/pull/12" :: Text)
                                                        , "state" .= ("MERGED" :: Text)
                                                        , "body" .= ("Counts in memory." :: Text)
                                                        , "comments"
                                                            .= page
                                                                [ object
                                                                    [ "viewerDidAuthor" .= False
                                                                    , "author" .= object ["login" .= ("alice" :: Text)]
                                                                    , "createdAt" .= ("2026-01-02T03:04:05Z" :: Text)
                                                                    , "body" .= ("Ship it." :: Text)
                                                                    ]
                                                                ]
                                                        , "reviewThreads" .= page []
                                                        ]
                                                   ]
                                            ]
                                    ]
                            ]
                    ]
            ]
    page :: [Value] -> Value
    page nodes = object ["totalCount" .= length nodes, "nodes" .= nodes]

-- | ctx's folder for a diff of no file, under one rule file, with no earlier commit.
diff :: CtxDiff
diff = CtxDiff (DiffFolder "" "" "" "") "CLAUDE.md\n" ""

-- | GitHub's Gather reply: the PR's body and refs, no issue, review or thread.
reply :: Value
reply = replyWith []

-- | 'reply', with these reviews.
replyWith :: [Value] -> Value
replyWith reviews =
    object
        [ "data"
            .= object
                [ "repository"
                    .= object
                        [ "pullRequest"
                            .= object
                                [ "body" .= ("Fixes the parser." :: Text)
                                , "baseRefOid" .= hexBase
                                , "headRefOid" .= hexHead
                                , "comments" .= none
                                , "closingIssuesReferences" .= none
                                , "reviews" .= object ["totalCount" .= length reviews, "nodes" .= reviews]
                                , "reviewThreads" .= none
                                ]
                        ]
                ]
        ]
  where
    none = object ["totalCount" .= (0 :: Int), "nodes" .= ([] :: [Value])]

-- | Each gathered source's kind and text, in order: a diff index shows none.
sourcesOf :: [Event] -> [(Text, Text)]
sourcesOf events =
    [ (Log.sourceKindText (Log.sourceKind source), textOf source)
    | ReviewGathered Log.Gathered source <- events
    ]
  where
    textOf = \case
        Log.DiffIndex _ -> ""
        Log.Body _ text -> text
