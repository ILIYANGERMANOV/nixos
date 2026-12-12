module State.Cli.ViewSpec (spec) where

import Data.Bifunctor (bimap)
import Data.ByteString qualified as BS
import Data.Either (fromLeft, fromRight)
import Data.Foldable (for_, toList)
import Data.List.NonEmpty (NonEmpty (..))
import Data.Maybe (isNothing)
import Data.Set qualified as Set
import Data.Text qualified as Text
import Data.Text.Encoding (encodeUtf16LE)
import Hedgehog (assert, forAll)
import Hedgehog.Gen qualified as Gen
import Hedgehog.Range qualified as Range
import State.Artifact (AbsPath, absPathText)
import State.Category.Flow (Runner (..))
import State.Category.Fuel (Fuel (Balanced))
import State.Category.Graph (OpenGraph)
import State.Cli.Render qualified as Render
import State.Cli.View (
    BriefRefusal (..),
    Holding (..),
    WorkerBegin (..),
    beginText,
    brief,
    briefPart,
    briefSection,
    showRun,
    workerBegin,
 )
import State.FlowName (FlowName (ReviewFlow))
import State.Protocol.Handback (tokenWords)
import State.Protocol.Hook (Begin (..), LeadSkill (..))
import State.Role (leads)
import State.Run.Event (
    AgentId (..),
    AgentRole (..),
    Checkout (..),
    Event (Gapped, Noted, Observed, SliceAdded, SpanStarted, Took),
    Harness (..),
    Slice (..),
    SliceJob (..),
    SpanStart (..),
    Start (..),
    StateName (..),
    runIdText,
 )
import State.Run.EventGen (
    bareGap,
    fuelSet,
    logOf,
    runLabels,
    sliceId,
    started,
    titled,
 )
import State.Run.Fold (RunState (..), Worker (..), replay)
import State.Run.Id (Key (..), SpanId (..))
import State.Run.Job (BriefPart (..), Job (..))
import State.Run.Observation (
    ErrorKind (..),
    Observation (..),
    SessionEndReason (..),
 )
import State.Run.RunGen (forkGraph, g, happyPath, loadSteps, runAt, toSlice)
import State.Run.SelfResume (Tokens (..))
import State.Run.Tier (Tier (..))
import State.Step.Build (Outcome (SliceDone))
import State.Step.Catalog (outcome)
import State.Table (Steps, agentRoles)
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
import Test.Hspec.Hedgehog (hedgehog)

spec :: Spec
spec = describe "the texts that need no run" $ do
    steps <- runIO loadSteps
    -- The steps a role runs, as a section it does not run names them.
    let stepsOf role = fromLeft [] (briefSection steps role (StateName "no such step"))

    describe "a role's brief" $ do
        it
            "is refused at a step the role does not run, naming each step it runs, for every step runner"
            $ for_ (filter (isNothing . leads) (agentRoles steps))
            $ \role ->
                briefAt steps g (runAt []) role Nothing
                    `shouldBe` Left (NoStepHere (stepsOf role))

        it
            "names every hand-back token for line 1 in each section, for every step runner"
            $ for_ (agentRoles steps)
            $ \role ->
                for_ (stepsOf role) $ \name ->
                    briefSection steps role name `shouldSatisfy` \case
                        Right text -> all (\word -> ("`" <> word) `Text.isInfixOf` text) tokenWords
                        Left _ -> False

        it "names every hand-back token for line 1 at a step the role runs" $ do
            let atImplement = runAt (fuelSet Balanced : take 18 happyPath)
            briefAt steps g atImplement (AgentRole "implementer") Nothing `shouldSatisfy` \case
                Right text ->
                    take 1 (Text.lines text) == ["## implement_slice"]
                        && all (\word -> ("`" <> word) `Text.isInfixOf` text) tokenWords
                Left _ -> False

        it "gives an implementer its step's task, then the stop rule" $
            briefSection steps (AgentRole "implementer") (StateName "implement_slice")
                `shouldSatisfy` \case
                    Right text ->
                        take 1 (Text.lines text) == ["## implement_slice"]
                            && Render.stopRule `Text.isSuffixOf` text
                    Left _ -> False

        it "gives a fixer the stop rule, then the Touches line its hand-back takes" $
            for_ (stepsOf (AgentRole "fixer")) $ \name ->
                briefSection steps (AgentRole "fixer") name
                    `shouldSatisfy` either (const False) ((Render.stopRule <> Render.touchesRule) `Text.isSuffixOf`)

        it "gives a review-lead the plan-wrong line" $
            for_ (stepsOf (AgentRole "review-lead")) $ \name ->
                briefSection steps (AgentRole "review-lead") name
                    `shouldSatisfy` either (const False) (Render.planWrong `Text.isSuffixOf`)

        it "is refused for a role that runs no step, naming no step" $
            briefAt steps g (runAt []) (AgentRole "Explore") Nothing
                `shouldBe` Left (NoStepHere [])

    describe "one section of a role's brief" $ do
        let researcher = AgentRole "researcher"
            reviewer = AgentRole "reviewer"
            headings = filter ("## " `Text.isPrefixOf`) . Text.lines

        it "holds only the step named, then the hand-back rule" $
            case briefSection steps researcher (StateName "research") of
                Right text ->
                    (headings text, Render.handbackRule `Text.isInfixOf` text)
                        `shouldBe` (["## research"], True)
                Left _ -> expectationFailure "no research section"

        it "is the role's sections, for every section, in order" $
            mapM
                (briefSection steps (AgentRole "review-lead"))
                [StateName "review_code", StateName "re_review"]
                `shouldSatisfy` either
                    (const False)
                    ( \texts ->
                        concatMap headings texts
                            == ["## review_code", "## re_review"]
                    )

        it "gives a review lane role only the review_group section" $
            briefSection steps (AgentRole "blockers-reviewer") (StateName "align_plan")
                `shouldBe` Left [StateName "review_group"]

        it "names the role's sections when it runs no such step" $
            briefSection steps reviewer (StateName "implement")
                `shouldBe` Left [StateName "review_group"]

    describe "state show" $ do
        it
            "lists which hook records the spawn and the hand-back of each step a subagent runs"
            $ showRun steps g (runAt []) [] `shouldSatisfy` \text ->
                all
                    (`Text.isInfixOf` text)
                    [ "hooks:\n"
                    , "  gather/research.spawned: the spawn hook, as the lead spawns a researcher\n"
                    , "  gather/research.handed_back: the handback hook, at its hand-back\n"
                    , "  if a hook missed: after the spawn, if state next does not count it running, run state record <step>.spawned once; at its hand-back, if you recorded its spawn by hand or state next still counts it running, pipe it into state handback <role>, or echo FAILED \"<why>\" | state handback <role> if it died with none; a child run's init records its own spawn, and a child run whose agent died with none takes state record gone <child run> \"<why>\", never FAILED\n"
                    ]

        it "lists the run's gaps, oldest first, each after its seq" $
            showRun steps g (runAt [Gapped (bareGap "one"), Gapped (bareGap "two")]) []
                `shouldSatisfy` Text.isInfixOf
                    "gaps:\n  1 harness other slowdown \"one\" (area plan, by engineer): open\n  2 harness other slowdown \"two\" (area plan, by engineer): open\n"

        it "lists the lines each label is on, oldest first, by label" $ do
            let events =
                    [ fuelSet Balanced
                    , Noted "traps" "cold cache" (runLabels ["design"]) Useful
                    , Noted "live" "on main" mempty Core
                    , Noted "traps" "warm cache" (runLabels ["code", "design"]) Archive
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

        it "lists the context sizes and the loaded items it observed" $ do
            let events =
                    [ fuelSet Balanced
                    , Observed (HandoverContext (Tokens 312480))
                    , Observed (ResumeContext (Tokens 41210))
                    , Observed (ItemLoaded 2 (Tokens 2304))
                    ]
            showRun steps g (runAt events) (toList (logOf (started :| events)))
                `shouldSatisfy` Text.isInfixOf
                    "observed:\n  2 context at handover: 312480 tokens\n  3 context at resume: 41210 tokens\n  4 loaded the item at seq 2, ~2304 tokens\n"

        it "lists no labels when no line carries one" $
            showRun
                steps
                g
                (runAt [fuelSet Balanced, Noted "traps" "cold cache" mempty Useful])
                []
                `shouldSatisfy` (not . Text.isInfixOf "labels:")

    describe "how work begins" $ do
        let reviewer = AgentRole "reviewer"
            alignPlan = AgentRole "align-plan"
            implementer = AgentRole "implementer"
            selfLine = Text.isInfixOf "`state brief --self`"

        it
            "gives a step runner with no run in its worktree nothing, for every step runner"
            $ for_ (filter (isNothing . leads) (agentRoles steps))
            $ \role ->
                beginText steps Nothing (SpawnedWorker role) `shouldBe` ""

        it "gives an align-plan spawned alone at align_plan that step's brief" $ do
            let state = spawned atAlignPlanEvents [(alignPlan, "Check the plan.")]
            beginText
                steps
                (begun steps state alignPlan (Unlinked mempty))
                (SpawnedWorker alignPlan)
                `shouldBe` fromRight "" (briefSection steps alignPlan (StateName "align_plan"))

        it
            "gives a reviewer spawned beside the advice, at a step it does not run, no brief"
            $ beginText
                steps
                ( begun
                    steps
                    (spawned atReviewEvents [(reviewer, "Look.")])
                    reviewer
                    (Unlinked mempty)
                )
                (SpawnedWorker reviewer)
                `shouldBe` ""

        it
            "gives a worker with no open span of its role the line naming state brief --self"
            $ beginText
                steps
                (begun steps (runAt atAlignPlanEvents) alignPlan (Unlinked mempty))
                (SpawnedWorker alignPlan)
                `shouldSatisfy` selfLine

        it
            "gives one of two implementers both unheld the line naming state brief --self"
            $ beginText
                steps
                (begun steps twoSlices implementer (Unlinked mempty))
                (SpawnedWorker implementer)
                `shouldSatisfy` selfLine

        it "gives an implementer the slice whose span no other agent holds" $
            beginText
                steps
                (begun steps twoSlices implementer (Unlinked (Set.singleton firstSpan)))
                (SpawnedWorker implementer)
                `shouldBe` fromRight
                    ""
                    ( briefPart
                        steps
                        g
                        twoSlices
                        twoSlices.start.worktree
                        implementer
                        (OfSlice (sliceId "s2"))
                    )

        it
            "keeps a linked implementer's own slice while another span of its role is open"
            $ do
                workerBegin steps g twoSlices implementer (Linked firstSpan)
                    `shouldSatisfy` \case
                        Keeps job -> job.part == Just (OfSlice (sliceId "s1"))
                        _ -> False
                beginText
                    steps
                    (begun steps twoSlices implementer (Linked firstSpan))
                    (SpawnedWorker implementer)
                    `shouldSatisfy` Text.isPrefixOf "Slice: s1\n"

        it "tells an agent linked to a span that ended nothing" $
            beginText
                steps
                (begun steps twoSlices implementer (Linked (SpanId 999)))
                (SpawnedWorker implementer)
                `shouldBe` ""

        it
            "gives the line naming state brief --self for a brief past 10,000 UTF-16 units"
            $ do
                let state =
                        sliced (Text.replicate 5000 "\x1F600") [(implementer, "Slice: s1\nBrief: v1")]
                beginText
                    steps
                    (begun steps state implementer (Unlinked mempty))
                    (SpawnedWorker implementer)
                    `shouldSatisfy` selfLine

        it
            "holds at most one step's section and at most 10,000 UTF-16 units, for any spans and holding"
            . hedgehog
            $ do
                events <-
                    forAll (Gen.element [atAlignPlanEvents, atReviewEvents, slicedEvents "build"])
                opened <-
                    forAll
                        ( Gen.list
                            (Range.linear 0 4)
                            ((,) <$> Gen.element (agentRoles steps) <*> Gen.element briefs)
                        )
                role <- forAll (Gen.element (agentRoles steps))
                let state = spawned events opened
                    -- Each open span, and one that ended.
                    spans = SpanId 999 : [SpanId worker.spawnedAt | worker <- state.workers]
                holding <-
                    forAll
                        ( Gen.choice
                            [ Linked <$> Gen.element spans
                            , Unlinked . Set.fromList <$> Gen.subsequence spans
                            ]
                        )
                let told = beginText steps (begun steps state role holding) (SpawnedWorker role)
                assert (length (filter ("## " `Text.isPrefixOf`) (Text.lines told)) <= 1)
                assert (BS.length (encodeUtf16LE told) `div` 2 <= 10000)

        it
            "tells a spawned engineer its run starts at the init line of its prompt, then state next"
            $ beginText steps Nothing SpawnedLead `shouldSatisfy` \text -> all (`Text.isInfixOf` text) ["`state init` line", "`state next`"]

        it
            "tells a worker at a fork of child runs of the flow its role leads its run starts as a lead's"
            $ beginText
                steps
                (atKids steps (ChildRuns ReviewFlow) (AgentRole "review-lead"))
                (SpawnedWorker (AgentRole "review-lead"))
                `shouldBe` beginText steps Nothing SpawnedLead

        it
            "tells a worker at a fork of agents of its role, a role that leads a flow, its run starts as a lead's"
            $ beginText
                steps
                (atKids steps (Agents (AgentRole "review-lead")) (AgentRole "review-lead"))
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
                (atKids steps (Agents (AgentRole "researcher")) (AgentRole "researcher"))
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
    atAlignPlanEvents = fuelSet Balanced : take 12 happyPath
    atReviewEvents = fuelSet Balanced : take 23 happyPath
    -- Two slices drawn, s1 and s2, their implementers spawned in that order.
    twoSlices =
        sliced
            "build"
            [ (AgentRole "implementer", "Slice: s1\nBrief: v1")
            , (AgentRole "implementer", "Slice: s2\nBrief: v1")
            ]
    firstSpan = case twoSlices.workers of
        first : _ -> SpanId first.spawnedAt
        [] -> error "two slices open no span"
    -- The run at the slices' await, s1 and s2 drawn with this brief.
    slicedEvents drawn =
        fuelSet Balanced
            : toSlice
                <> [ SliceAdded (Slice (sliceId "s1") [] (titled drawn) Builds)
                   , SliceAdded (Slice (sliceId "s2") [] (titled drawn) Builds)
                   , Took mempty (outcome SliceDone)
                   ]
    sliced drawn = spawned (slicedEvents drawn)
    -- The run after these events, then a span opened per role and brief, in order.
    spawned events opened =
        runAt
            ( events
                <> [ SpanStarted
                        (SpanStart role role (Harness "claude-code") text Nothing Nothing Nothing NoRepo)
                   | (role, text) <- opened
                   ]
            )
    begun ::
        Steps ->
        RunState ->
        AgentRole ->
        Holding ->
        Maybe (OpenGraph, RunState, AbsPath, WorkerBegin)
    begun steps state role holding =
        Just (g, state, state.start.worktree, workerBegin steps g state role holding)
    briefs = ["Slice: s1\nBrief: v1", "Slice: s2", "Reviewer: blockers", "Look.", ""]
    atKids steps runner role =
        let (kids, state) = forkedAt runner
         in Just
                ( kids
                , state
                , state.start.worktree
                , workerBegin steps kids state role (Unlinked mempty)
                )
    -- The run just started, at the @kids@ fork of 'forkGraph'.
    forkedAt runner =
        ( forkGraph runner
        , either (error . show) id (replay (forkGraph runner) (logOf (started :| [])))
        )
