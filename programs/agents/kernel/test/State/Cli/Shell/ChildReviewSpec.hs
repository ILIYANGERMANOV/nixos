{- | A review run started under an engineer run, over the test doubles and
with no hook: it reviews the parent's requirements, read from the parent's
log, and keeps none of its own; the parent reads the child's judgement
from the store. The engineer's review forks one, and its hand-back, by the
child or by the parent's fallback, settles the await on to pick.
-}
module State.Cli.Shell.ChildReviewSpec (spec) where

import Data.IORef (IORef)
import Data.Map.Strict qualified as Map
import Data.Set qualified as Set
import Data.Text (Text)
import Data.Text qualified as Text
import State.Cli.Shell qualified as Shell
import State.Cli.Shell.World
import State.Requirement (Version (..))
import State.Run.Event (
    Envelope (..),
    Event,
    Judgement (..),
    Label (..),
    Picks (..),
    RunId,
    VerdictKey (Keyed),
    parseRunId,
    runIdText,
    stepTook,
 )
import State.Run.EventGen (requirementId)
import State.Step.Review (Outcome (PickFinal, PickLoop))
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
spec = describe "a review run under an engineer run" $ before newWorld $ do
    it "lists the parent's requirements and groups against them" $ \world -> do
        engineer <- engineerWithRequirements world
        reviewUnder world engineer "balanced" ["code"]
        listed <- succeeded =<< state world ["requirements"]
        partial <- state world ["record", "group.done", "R1"]
        _ <- succeeded =<< state world ["record", "group.done", "R1,R2"]

        listed `shouldBe` ["- R1 (v1): One", "- R2 (v1): Two"]
        (partial.code, take 1 partial.err)
            `shouldBe` ( 2
                       ,
                           [ "state record: the requirement groups - R2 sit in no group: each live requirement sits in one"
                           ]
                       )

    it "refuses a judgement lacking a verdict on a parent's requirement" $ \world -> do
        engineer <- engineerWithRequirements world
        sweptAlone world engineer
        partial <- state world ["record", "judge.done", "--verdict", "R1=met"]
        (partial.code, any ("R2" `Text.isInfixOf`) partial.err) `shouldBe` (2, True)

    it "keeps no requirements of its own: an edit is refused" $ \world -> do
        engineer <- engineerWithRequirements world
        reviewUnder world engineer "balanced" ["code"]
        added <- state world ["requirement", "add", "--source", "plan", "Three"]
        changed <- state world ["requirement", "change", "R1", "Uno"]
        map (.code) [added, changed] `shouldBe` [2, 2]
        take 1 added.err
            `shouldBe` [ "state requirement: a requirement's edit - a review run under a parent run reviews the parent's requirements: it keeps none of its own"
                       ]

    describe "the parent reads the child's judgement" $ do
        it "as the child recorded it at judge" $ \world -> do
            engineer <- engineerWithRequirements world
            sweptAlone world engineer
            _ <-
                succeeded
                    =<< state
                        world
                        [ "record"
                        , "judge.done"
                        , "--row"
                        , "B1"
                        , "--verdict"
                        , "R1=met"
                        , "--verdict"
                        , "R2=not-met"
                        ]
            judged <- inWorld world (Shell.childJudgement engineer)
            judged
                `shouldBe` Right
                    ( Just
                        ( Picks
                            (Set.singleton (Label "B1"))
                            ( Map.fromList
                                [ (Keyed (requirementId 1) (Version 1), Met)
                                , (Keyed (requirementId 2) (Version 1), NotMet)
                                ]
                            )
                        )
                    )

        it "as none before the child judged" $ \world -> do
            engineer <- engineerWithRequirements world
            sweptAlone world engineer
            judged <- inWorld world (Shell.childJudgement engineer)
            judged `shouldBe` Right Nothing

    describe "the engineer's review, with no hook" $ do
        it
            "spawns a child review whose hand-back moves the engineer to pick, and on to describe"
            $ \world -> do
                engineer <- engineerAtReview world
                advised <- succeeded =<< state world ["next"]
                _ <-
                    childReview
                        world
                        engineer
                        ["R1,R2"]
                        ["--verdict", "R1=met", "--verdict", "R2=met"]
                events <- loggedEvents world
                shown <- succeeded =<< state world ["show"]
                picked <- succeeded =<< state world ["record", "pick.final"]
                described <- succeeded =<< state world ["next"]

                take 1 advised `shouldBe` ["RUN state brief review-lead"]
                drop (length events - 2) events `shouldBe` ["spawned", "handed_back"]
                shown `shouldContain` ["step: pick"]
                recorded picked `shouldBe` ["pick.final -> describe"]
                lastEvent world
                    `shouldReturn` stepTook (PickFinal (Picks Set.empty (verdicts Met Met)))
                take 1 described `shouldBe` ["SPAWN fixer background: yes"]

        it "takes the child's rows and verdicts into a pick that types none" $ \world -> do
            engineer <- engineerAtReview world
            _ <-
                childReview
                    world
                    engineer
                    ["R1,R2"]
                    ["--row", "B1", "--verdict", "R1=met", "--verdict", "R2=not-met"]
            picked <- succeeded =<< state world ["record", "pick.loop"]

            recorded picked `shouldBe` ["pick.loop -> fix"]
            lastEvent world
                `shouldReturn` stepTook
                    (PickLoop (Picks (Set.singleton (Label "B1")) (verdicts Met NotMet)))

        it "refuses a pick from a child's judgement lacking a requirement's verdict" $ \world -> do
            engineer <- engineerAtReview world
            _ <-
                childReview
                    world
                    engineer
                    ["R1,R2"]
                    ["--verdict", "R1=met", "--verdict", "R2=met"]
            _ <-
                succeeded =<< state world ["requirement", "add", "--source", "plan", "Three"]
            refused <- state world ["record", "pick.final"]

            (refused.code, take 1 refused.err)
                `shouldBe` ( 2
                           , ["state record: the child review's judgement - it has no verdict on R3"]
                           )

        it "settles the await by the parent's hand-back of a child whose own never came" $ \world -> do
            engineer <- engineerAtReview world
            child <-
                childJudged
                    world
                    engineer
                    ["R1,R2"]
                    ["--verdict", "R1=met", "--verdict", "R2=met"]
            atWorktree world "/work"
            settled <-
                succeeded
                    =<< stateIn world "READY\nReviewed.\n" ["handback", "review-lead", "--child", child]
            shown <- succeeded =<< state world ["show"]
            picked <- succeeded =<< state world ["record", "pick.final"]

            recorded settled `shouldBe` ["handed_back -> pick"]
            shown `shouldContain` ["step: pick"]
            recorded picked `shouldBe` ["pick.final -> describe"]
            lastEvent world
                `shouldReturn` stepTook (PickFinal (Picks Set.empty (verdicts Met Met)))

    it "a standalone review run still lists its own requirements" $ \world -> do
        _ <- startedIn world ["--flow", "review", "--pr", prUrl]
        _ <- succeeded =<< state world ["requirement", "add", "--source", "plan", "Own"]
        listed <- succeeded =<< state world ["requirements"]
        listed `shouldBe` ["- R1 (v1): Own"]

-- | The event the run here logged last.
lastEvent :: IORef World -> IO Event
lastEvent world =
    logged world >>= \envelopes -> case reverse envelopes of
        [] -> fail "no event logged"
        latest : _ -> pure latest.event

-- | Verdicts on R1 and R2, each at version 1.
verdicts :: Judgement -> Judgement -> Map.Map VerdictKey Judgement
verdicts r1 r2 =
    Map.fromList
        [ (Keyed (requirementId 1) (Version 1), r1)
        , (Keyed (requirementId 2) (Version 1), r2)
        ]

-- | A Balanced engineer run at its review's fork, holding requirements R1 and R2; its id.
engineerAtReview :: IORef World -> IO Text
engineerAtReview world = do
    _ <- drive world (Record ["fuel.set", "balanced"] : toImplement)
    mapM_
        ( \text -> succeeded =<< state world ["requirement", "add", "--source", "plan", text]
        )
        ["One", "Two"]
    runOf world

-- | An engineer run at @/work@ holding requirements R1 and R2; its id.
engineerWithRequirements :: IORef World -> IO RunId
engineerWithRequirements world = do
    engineer <- startedRun world
    _ <- succeeded =<< state world ["requirement", "add", "--source", "plan", "One"]
    _ <- succeeded =<< state world ["requirement", "add", "--source", "plan", "Two"]
    maybe (fail ("no run id: " <> show engineer)) pure (parseRunId engineer)

{- | A review run of the PR started under this run, in 'childWorktree',
where later calls run, past its Fuel and tier.
-}
reviewUnder :: IORef World -> RunId -> Text -> [Text] -> IO ()
reviewUnder world parent fuel tier = do
    atWorktree world childWorktree
    _ <-
        startedIn
            world
            [ "--notes"
            , "/review"
            , "--parent"
            , runIdText parent
            , "--flow"
            , "review"
            , "--pr"
            , prUrl
            ]
    _ <- succeeded =<< state world ["record", "fuel.set", fuel]
    _ <- succeeded =<< state world (["record", "tier.done"] <> tier)
    pure ()

-- | A review run under this run at its judge: a trivial diff at Low is swept alone, so no reviewer is planted.
sweptAlone :: IORef World -> RunId -> IO ()
sweptAlone world parent = do
    reviewUnder world parent "low" ["code", "--trivial"]
    _ <- succeeded =<< state world ["record", "group.done"]
    pure ()
