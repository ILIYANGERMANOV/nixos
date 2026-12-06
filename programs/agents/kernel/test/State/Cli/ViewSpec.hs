module State.Cli.ViewSpec (spec) where

import Data.Bifunctor (bimap)
import Data.Either (fromRight)
import Data.Foldable (for_, toList)
import Data.List.NonEmpty (NonEmpty (..))
import Data.Text qualified as Text
import State.Artifact (absPathText)
import State.Category.Flow (Runner (..))
import State.Category.Fuel (Fuel (Balanced))
import State.Cli.Render qualified as Render
import State.Cli.View (beginText, brief, briefOf, briefSection, showRun)
import State.FlowName (FlowName (ReviewFlow))
import State.Protocol.Handback (tokenWords)
import State.Protocol.Hook (Begin (..), LeadSkill (..))
import State.Run.Event (
    AgentId (..),
    AgentRole (..),
    Event (Gapped, Noted, Observed),
    Start (..),
    StateName (..),
    runIdText,
 )
import State.Run.EventGen (bareGap, fuelSet, logOf, runLabels, started)
import State.Run.Fold (RunState (..), replay)
import State.Run.Id (Key (..))
import State.Run.Observation (
    ErrorKind (..),
    Observation (..),
    SessionEndReason (..),
 )
import State.Run.RunGen (forkGraph, g, happyPath, loadSteps, runAt)
import State.Table (agentRoles)
import Test.Hspec (
    Spec,
    describe,
    expectationFailure,
    it,
    runIO,
    shouldBe,
    shouldNotBe,
    shouldSatisfy,
 )

spec :: Spec
spec = describe "the texts that need no run" $ do
    steps <- runIO loadSteps

    describe "a role's brief" $ do
        it
            "is what state brief gives at a step the role does not run, for every step runner"
            $ for_ (agentRoles steps)
            $ \role ->
                briefAt steps g (runAt []) role Nothing `shouldBe` Right (briefOf steps role)

        it "names every hand-back token for line 1, for every step runner" $
            for_ (agentRoles steps) $ \role ->
                briefOf steps role `shouldSatisfy` \text -> all (\word -> ("`" <> word) `Text.isInfixOf` text) tokenWords

        it "names every hand-back token for line 1 at a step the role runs" $ do
            let atImplement = runAt (fuelSet Balanced : take 15 happyPath)
            briefAt steps g atImplement (AgentRole "implementer") Nothing `shouldSatisfy` \case
                Right text ->
                    take 1 (Text.lines text) == ["## implement_slice"]
                        && all (\word -> ("`" <> word) `Text.isInfixOf` text) tokenWords
                Left _ -> False

        it "gives an implementer its step's task, then the stop rule" $ do
            let text = briefOf steps (AgentRole "implementer")
            take 1 (Text.lines text) `shouldBe` ["## implement_slice"]
            text `shouldSatisfy` (Render.stopRule `Text.isSuffixOf`)

        it "gives a fixer the stop rule, then the Touches line its hand-back takes" $
            briefOf steps (AgentRole "fixer")
                `shouldSatisfy` ((Render.stopRule <> Render.touchesRule) `Text.isSuffixOf`)

        it "gives a review-lead the plan-wrong line" $
            briefOf steps (AgentRole "review-lead")
                `shouldSatisfy` (Render.planWrong `Text.isSuffixOf`)

        it "is nothing for a role that runs no step" $
            briefOf steps (AgentRole "Explore") `shouldBe` ""

    describe "one section of a role's brief" $ do
        let researcher = AgentRole "researcher"
            headings = filter ("## " `Text.isPrefixOf`) . Text.lines

        it "holds only the step named, then the hand-back rule" $
            case briefSection steps researcher (StateName "research") of
                Right text ->
                    (headings text, Render.handbackRule `Text.isInfixOf` text)
                        `shouldBe` (["## research"], True)
                Left _ -> expectationFailure "no research section"

        it "is the role's sections, for every section, in order" $
            mapM
                (briefSection steps researcher)
                [StateName "research", StateName "simplify_plan", StateName "standards_plan"]
                `shouldSatisfy` either
                    (const False)
                    (\texts -> concatMap headings texts == headings (briefOf steps researcher))

        it "names the role's sections when it runs no such step" $
            briefSection steps researcher (StateName "implement")
                `shouldBe` Left
                    [StateName "research", StateName "simplify_plan", StateName "standards_plan"]

    describe "state show" $ do
        it
            "lists which hook records the spawn and the hand-back of each step a subagent runs"
            $ showRun steps g (runAt []) [] `shouldSatisfy` \text ->
                all
                    (`Text.isInfixOf` text)
                    [ "hooks:\n"
                    , "  gather/research.spawned: the spawn hook, as the lead spawns a researcher\n"
                    , "  gather/research.handed_back: the handback hook, at its hand-back\n"
                    , "  best effort: after a spawn, if state next or state show does not count that worker as running, run state record <step>.spawned once; a child run's init records its own spawn; after a worker's hand-back arrives, pipe it into state handback <role> if you recorded its spawn by hand, or if state next or state show still counts that worker as running (a SPAWN still advised, or an await still waiting on it); otherwise never\n"
                    ]

        it "lists the run's gaps, oldest first, each after its seq" $
            showRun steps g (runAt [Gapped (bareGap "one"), Gapped (bareGap "two")]) []
                `shouldSatisfy` Text.isInfixOf
                    "gaps:\n  1 other slowdown \"one\" (area plan, by engineer): open\n  2 other slowdown \"two\" (area plan, by engineer): open\n"

        it "lists the lines each label is on, oldest first, by label" $ do
            let events =
                    [ fuelSet Balanced
                    , Noted "traps" "cold cache" (runLabels ["design"])
                    , Noted "live" "on main" mempty
                    , Noted "traps" "warm cache" (runLabels ["code", "design"])
                    ]
            showRun steps g (runAt events) (toList (logOf (started :| events)))
                `shouldSatisfy` Text.isInfixOf "labels:\n  code: r7f2:4\n  design: r7f2:2, r7f2:4\n"

        it "lists what the harness was observed doing, each after its seq" $ do
            let events =
                    [ fuelSet Balanced
                    , Observed
                        (AgentErrored (AgentKey (AgentId "a1b2")) RateLimited "You've hit\nyour limit")
                    , Observed (SessionEnded EndedByExit Nothing)
                    ]
            showRun steps g (runAt events) (toList (logOf (started :| events)))
                `shouldSatisfy` Text.isInfixOf
                    "observed:\n  2 agent error rate_limited (subagent a1b2): You've hit your limit\n  3 session ended: exited\n"

        it "lists no labels when no line carries one" $
            showRun steps g (runAt [fuelSet Balanced, Noted "traps" "cold cache" mempty]) []
                `shouldSatisfy` (not . Text.isInfixOf "labels:")

    describe "how work begins" $ do
        it "gives a spawned step runner its brief" $
            beginText steps Nothing (SpawnedWorker (AgentRole "fixer"))
                `shouldBe` briefOf steps (AgentRole "fixer")

        it "gives a reviewer spawned at align_plan that step's brief" $
            beginText steps (Just (g, atAlignPlan)) (SpawnedWorker (AgentRole "reviewer"))
                `shouldBe` fromRight "" (briefAt steps g atAlignPlan (AgentRole "reviewer") Nothing)

        it
            "gives a reviewer spawned beside the advice, at a step it does not run, no brief"
            $ beginText steps (Just (g, atReview)) (SpawnedWorker (AgentRole "reviewer"))
                `shouldBe` ""

        it
            "tells a spawned engineer its run starts at the init line of its prompt, then state next"
            $ beginText steps Nothing SpawnedLead `shouldSatisfy` \text -> all (`Text.isInfixOf` text) ["`state init` line", "`state next`"]

        it
            "tells a worker at a fork of child runs of the flow its role leads its run starts as a lead's"
            $ beginText
                steps
                (atKids (ChildRuns ReviewFlow))
                (SpawnedWorker (AgentRole "review-lead"))
                `shouldBe` beginText steps Nothing SpawnedLead

        it
            "tells a worker at a fork of agents of its role, a role that leads a flow, its run starts as a lead's"
            $ beginText
                steps
                (atKids (Agents (AgentRole "review-lead")))
                (SpawnedWorker (AgentRole "review-lead"))
                `shouldBe` beginText steps Nothing SpawnedLead

        it
            "gives a review-lead at a fork of agents of its role the line that starts its review run under this run"
            $ do
                let (kids, run) = forkedAt (Agents (AgentRole "review-lead"))
                (Text.lines <$> briefAt steps kids run (AgentRole "review-lead") Nothing)
                    `shouldSatisfy` either
                        (const False)
                        ( elem
                            ( "cd "
                                <> Text.pack (absPathText run.start.worktree)
                                <> " && state init --notes <dir> --flow review --parent "
                                <> runIdText run.run
                                <> " --base <branch>"
                            )
                        )

        it
            "tells a review-lead to record its Fuel line only after the line that starts its run"
            $ do
                let (kids, run) = forkedAt (Agents (AgentRole "review-lead"))
                    split =
                        break ("state init" `Text.isInfixOf`)
                            . Text.lines
                            <$> briefAt steps kids run (AgentRole "review-lead") Nothing
                    fuelSetBefore = any ("fuel.set" `Text.isInfixOf`)
                (bimap fuelSetBefore (drop 1) <$> split)
                    `shouldBe` Right
                        ( False
                        ,
                            [ "Once init succeeds, record the Fuel line in a new call: state record fuel.set <level>."
                            ]
                        )

        it
            "tells a worker at a fork of agents of a role that leads no flow no lead's start"
            $ beginText
                steps
                (atKids (Agents (AgentRole "researcher")))
                (SpawnedWorker (AgentRole "researcher"))
                `shouldNotBe` beginText steps Nothing SpawnedLead

        it
            "tells a lead skill it begins with state init, then state next, typed or called alike"
            $ do
                beginText steps Nothing (TypedSkill EngineerSkill Nothing)
                    `shouldBe` beginText steps Nothing (CalledSkill TenXSkill)
                beginText steps Nothing (TypedSkill EngineerSkill Nothing) `shouldSatisfy` \text -> all (`Text.isInfixOf` text) ["`state init ...`", "`state next`"]
  where
    -- The brief of a run that works where it started.
    briefAt steps graph run = brief steps graph run run.start.worktree
    -- The plan done and refined to align_plan; the run past refactor, at review.
    atAlignPlan = runAt (fuelSet Balanced : take 9 happyPath)
    atReview = runAt (fuelSet Balanced : take 20 happyPath)
    atKids = Just . forkedAt
    -- The run just started, at the @kids@ fork of 'forkGraph'.
    forkedAt runner =
        ( forkGraph runner
        , either (error . show) id (replay (forkGraph runner) (logOf (started :| [])))
        )
