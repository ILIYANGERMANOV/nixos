module State.Run.FoldSpec (spec) where

import Control.Monad (foldM, void)
import Data.Either (isLeft, isRight)
import Data.Foldable (for_, toList)
import Data.List (find, genericLength, inits, intercalate)
import Data.List.NonEmpty (NonEmpty (..), nonEmpty)
import Data.List.NonEmpty qualified as NonEmpty
import Data.Map.Strict qualified as Map
import Data.Maybe (fromMaybe, isJust, isNothing)
import Data.Set (Set)
import Data.Set qualified as Set
import Data.Text (Text)
import Data.Text qualified as Text
import Effects.Store.Fixtures qualified as Fixtures
import Hedgehog (
    Gen,
    PropertyT,
    annotate,
    annotateShow,
    assert,
    cover,
    discard,
    evalEither,
    evalMaybe,
    failure,
    forAll,
    success,
    (/==),
    (===),
 )
import Hedgehog.Gen qualified as Gen
import Hedgehog.Range qualified as Range
import Numeric.Natural (Natural)
import State.Artifact qualified as Registry
import State.Category.Flow (
    Flow (..),
    Group (..),
    Name (..),
    Runner (..),
    scopePath,
    unqualify,
 )
import State.Category.FlowGen (
    AnyFlow (..),
    builds,
    composes,
    genFlow,
    genWalk,
    threeWay,
    threeWayGraph,
    threeWayPick,
 )
import State.Category.Fuel (Area, Fuel (..), everyArea)
import State.Category.Graph (
    Arrow (..),
    Cap (..),
    Edge (..),
    Node (..),
    OpenGraph (..),
    Place (..),
    graph,
    placeName,
    places,
 )
import State.Category.Graph qualified as Graph
import State.Category.Meter (someMeterName)
import State.Category.Path (ty, unrecorded)
import State.Category.Step (
    EventName (..),
    OutcomeName (..),
    StepSet (stepName),
    spawnedOutcome,
    stateNameText,
 )
import State.Flow.Block qualified as Block
import State.Flow.Collect (Sing (Collect))
import State.Flow.Combinator qualified as Combinator
import State.Flow.Role.Engineer (engineer)
import State.Protocol.Advice (due, nothingRead)
import State.Review.Cause qualified as Cause
import State.Review.Finding qualified as Review
import State.Review.FindingGen (
    genDecision,
    genFinding,
    genFindingId,
    genLocation,
 )
import State.Review.Fixtures qualified as Review
import State.Review.Log qualified as Log
import State.Review.Reviewer (Reviewer (Grouped), ReviewerId (GroupId))
import State.Review.Slot (ShardRef (WholeDiff), Slot (..), wholeDiff)
import State.Role (drawnOutcomes, fuelTakes)
import State.Role qualified as Role
import State.Run.Ask (
    Above (..),
    Basis (..),
    Decision (..),
    Kind (Design, Fact, Pick, Security),
    Proposal (..),
    QId (..),
    Question (..),
    Reading (..),
    Refusal (ConfirmedRules, MayNotRule, MustAnswer, NoBasis),
    Weight (..),
    deliver,
    handback,
    oneLineText,
    qidText,
 )
import State.Run.Ask qualified as Ask
import State.Run.Event hiding (Merge)
import State.Run.EventGen (
    absolutePath,
    bareGap,
    corrected,
    fuelSet,
    genEnvelope,
    genEvent,
    genInstruction,
    genNonBlank,
    genObservation,
    genOneLine,
    genProposal,
    genQuestion,
    genReading,
    genReply,
    genSaid,
    genSource,
    genSourceOf,
    genSpanEnding,
    genStop,
    genTaskState,
    genText,
    genTold,
    genVerdicts,
    hookLine,
    line,
    lineOf,
    listedOf,
    logOf,
    oneLine,
    outcomeNames,
    requirementId,
    run,
    runId,
    shardId,
    sliceId,
    sliceOf,
    started,
    titled,
    unlabelled,
    untiered,
    uri,
    verbatim,
 )
import State.Run.Fold hiding (Answer (..))
import State.Run.Fold qualified as Fold
import State.Run.Gap (Tracked (..))
import State.Run.Gap qualified as Gap
import State.Run.RunGen (
    architectGraph,
    childOf,
    childSpawned,
    commit,
    enoughIn,
    finalized,
    forkGraph,
    g,
    genAccepted,
    genAcceptedOn,
    givenPrompt,
    happyPath,
    mergeSha,
    outcomeOf,
    pickOf,
    plainTask,
    refTo,
    refined,
    researchedIn,
    reviewGraph,
    roundTask,
    runOf,
    securityGraph,
    securityScope,
    sha,
    skipOf,
    spawnPrompt,
    spawnedIn,
    tenXAt,
    tenXGraph,
    ticketUrl,
    ticketWritten,
    toPlan,
    toSlice,
 )
import State.Run.Tier (Tier (..))
import State.Run.Trigger (Trigger (ByInit))
import State.Run.Work qualified as Work
import State.Run.Work.Task (TaskWork)
import State.Run.Work.Task qualified as Task
import State.Step.Artifact (nonBlankText)
import State.Step.Build (
    Outcome (ImplementDone, SliceDone),
    Sing (Refactor),
 )
import State.Step.Catalog (
    AnyOutcome (..),
    Layer (PickLayer),
    flowOutcomes,
    outcome,
    outcomeEvent,
    termSteps,
    unrecordedEvents,
 )
import State.Step.Fan (
    Outcome (..),
    Sing (Breakdown, Merge),
    engineers,
    implementers,
    reviewAgents,
    skeptic,
 )
import State.Step.Fuel (Outcome (LevelSet), Sing (Fuel))
import State.Step.Gather (Outcome (..))
import State.Step.Plan (Outcome (..), Sing (PlanS))
import State.Step.Review (Outcome (..))
import State.Step.ReviewRun (
    Outcome (HandBackDone),
    Sing (HandBack),
 )
import State.Step.Ship (Outcome (..), Sing (SimplifyPR))
import State.Step.Ticket (Outcome (..))
import Test.Hspec (Spec, describe, it, shouldBe, shouldSatisfy)
import Test.Hspec.Hedgehog (hedgehog)

spec :: Spec
spec = describe "State.Run.Fold" $ do
    describe "touchedSince, the union of a fix round's Touches" $ do
        it "law: the union is the same in any order of the fixers' hand-backs"
            . hedgehog
            $ do
                logged <- forAll (Gen.list (Range.linear 0 8) (genLineAt (Range.linear 0 20)))
                shuffled <- forAll (Gen.shuffle logged)
                touchedSince 10 shuffled === touchedSince 10 logged

        it "law: a fixer's hand-back naming no Touches adds nothing" . hedgehog $ do
            logged <- forAll (Gen.list (Range.linear 0 8) (genLineAt (Range.linear 0 20)))
            at <- forAll (Gen.integral (Range.linear 10 20))
            touchedSince 10 (logged <> [handbackAt at Set.empty]) === touchedSince 10 logged

        it "law: an earlier round's hand-backs never change this round's union"
            . hedgehog
            $ do
                earlier <- forAll (Gen.list (Range.linear 0 8) (genLineAt (Range.linear 0 9)))
                logged <- forAll (Gen.list (Range.linear 0 8) (genLineAt (Range.linear 10 20)))
                touchedSince 10 (earlier <> logged) === touchedSince 10 logged

        it "holds every area a fixer of this round named" . hedgehog $ do
            logged <- forAll (Gen.list (Range.linear 0 8) (genLineAt (Range.linear 0 20)))
            areas <- forAll genAreas
            at <- forAll (Gen.integral (Range.linear 10 20))
            assert
                (areas `Set.isSubsetOf` touchedSince 10 (logged <> [handbackAt at areas]))

    it
        "names every edge of the engineer, 10x, architect and review flows by exactly one kind of outcome"
        $
        -- A fan-out's stays are its children's events, as is a fork of child runs' spawn: the
        -- child's init. A scope's are named bare. An await and a pure join go on by no event, a
        -- researcher or review-lead hands back by no edge, wherever the run is, and an
        -- implementer's done is its slice's, a reviewer's its reviewer's.
        foldr
            Set.delete
            outcomeNames
            ( map
                outcomeEvent
                -- The engineer's own first review is historical: no flow draws it.
                [ outcome ResearchHandedBack
                , outcome DeriskResearchHandedBack
                , outcome ReviewCodeHandedBack
                , outcome (ReviewClean sha)
                , outcome (ReviewRows sha)
                ]
                <> unrecordedEvents
            )
            `shouldBe` Set.fromList
                [ event
                | flow <- [g, tenXGraph, architectGraph, reviewGraph]
                , ((place, name), edge) <- Map.toList flow.edges
                , edge.arrow /= Stay
                , isNothing (unrecorded flow place)
                , isNothing (childFork flow place)
                , let event =
                        EventName (StateName (snd (unqualify (stateNameText name.step)))) name.outcome
                , -- The review's gather.done is an edge the shell records, never the lead.
                event `notElem` unrecordedEvents
                ]

    describe "a review's log" $ do
        let reviewed events = (.review) <$> replay g (logOf (started :| events))
            fid = Review.findingId "1.blockers.1"
            raisedAt location =
                FindingRaised
                    (Log.At (Log.ThisRound Log.WholeDiff Nothing))
                    (Review.findingAt "1.blockers.1" location Review.Major)
            raised = raisedAt (Review.InFile (Review.path "src/Main.hs"))
        it "refuses a decision on a finding the review never raised" $
            reviewed [FindingTriaged fid (Review.Kept Review.Minor Review.Other)]
                `shouldBe` Left (ReviewRefused (Log.UnknownFinding fid))
        it "refuses another finding under a raised finding's id" $
            reviewed
                [raised, raisedAt (Review.atLine (Review.path "src/Main.hs") (Review.line 3))]
                `shouldBe` Left (ReviewRefused (Log.FindingTaken fid))
        it "takes the same finding raised again as a no-op that keeps its decision" $
            reviewed
                [raised, FindingTriaged fid (Review.Kept Review.Minor Review.Other), raised]
                `shouldBe` reviewed [raised, FindingTriaged fid (Review.Kept Review.Minor Review.Other)]
        let api = shardId "api"
            plannedFor file =
                ShardPlanned
                    ( Log.Shard
                        api
                        (titled "the API")
                        (titled "its handlers change together")
                        (Review.path file :| [])
                        []
                        []
                        []
                        Log.Whole
                    )
        it "refuses another shard under a planned shard's id" $
            reviewed [plannedFor "src/Api.hs", plannedFor "src/Ui.hs"]
                `shouldBe` Left (ReviewRefused (Log.ShardTaken api))
        it "takes the same shard planned again as a no-op" $
            reviewed [plannedFor "src/Api.hs", plannedFor "src/Api.hs"]
                `shouldBe` reviewed [plannedFor "src/Api.hs"]
        let readIn shard = FileReviewed (GroupId 1) shard (Review.path "src/Api.hs")
            raisedIn shard =
                FindingRaised
                    (Log.At (Log.ThisRound shard Nothing))
                    ( Review.findingAt
                        "1.blockers.1"
                        (Review.InFile (Review.path "src/Api.hs"))
                        Review.Major
                    )
        it "refuses a file read in a shard the lead never planned" $
            reviewed [readIn (Log.Planned api)]
                `shouldBe` Left (ReviewRefused (Log.UnknownShard api))
        it "refuses a finding raised in a shard the lead never planned" $
            reviewed [raisedIn (Log.Planned api)]
                `shouldBe` Left (ReviewRefused (Log.UnknownShard api))
        it "takes a file read and a finding raised in a planned shard" $
            Map.keys . (.found)
                <$> reviewed
                    [plannedFor "src/Api.hs", readIn (Log.Planned api), raisedIn (Log.Planned api)]
                `shouldBe` Right [fid]
        it "refuses a file read in the whole diff once a shard is planned" $
            reviewed [plannedFor "src/Api.hs", readIn Log.WholeDiff]
                `shouldBe` Left (ReviewRefused Log.MixedShards)
        it "refuses a finding raised in the whole diff once a shard is planned" $
            reviewed [plannedFor "src/Api.hs", raisedIn Log.WholeDiff]
                `shouldBe` Left (ReviewRefused Log.MixedShards)
        it "refuses a shard planned after a file read in the whole diff" $
            reviewed [readIn Log.WholeDiff, plannedFor "src/Api.hs"]
                `shouldBe` Left (ReviewRefused Log.MixedShards)
        it "refuses a shard planned after a finding raised in the whole diff" $
            reviewed [raisedIn Log.WholeDiff, plannedFor "src/Api.hs"]
                `shouldBe` Left (ReviewRefused Log.MixedShards)
        it "takes an earlier round's finding beside planned shards, in either order" $ do
            let
                -- Raised in the round past the earlier one's.
                raisedIn' shard =
                    FindingRaised
                        (Log.At (Log.ThisRound shard Nothing))
                        ( Review.findingAt
                            "2.blockers.1"
                            (Review.InFile (Review.path "src/Api.hs"))
                            Review.Major
                        )
                earlier =
                    FindingRaised
                        (Log.At (Log.PostedIn (Review.round' 1)))
                        ( Review.findingAt
                            "1.tests.1"
                            (Review.InFile (Review.path "src/Api.hs"))
                            Review.Minor
                        )
            Map.keys . (.found)
                <$> reviewed [earlier, plannedFor "src/Api.hs", raisedIn' (Log.Planned api)]
                `shouldBe` Right [Review.findingId "1.tests.1", Review.findingId "2.blockers.1"]
            Map.keys . (.found) <$> reviewed [plannedFor "src/Api.hs", earlier]
                `shouldBe` Right [Review.findingId "1.tests.1"]
        it "gather_is_total" . hedgehog $ do
            let every = [minBound .. maxBound]
            kinds <- forAll (Gen.choice [pure every, Gen.subsequence every])
            gathered <-
                forAll
                    ( Gen.shuffle
                        =<< traverse (\kind -> (,) <$> Gen.enumBounded <*> genSourceOf kind) kinds
                    )
            let missing = filter (`notElem` kinds) [minBound .. maxBound]
            cover 5 "every kind" (null missing)
            log' <- evalEither (reviewed (map (uncurry ReviewGathered) gathered))
            Log.gatherComplete log'
                === maybe (Right ()) (Left . Log.GatherIncomplete) (nonEmpty missing)
        it "a_round_gathering_the_same_source_again_logs_it_once" . hedgehog $ do
            origin <- forAll Gen.enumBounded
            source <- forAll genSource
            let once = [ReviewGathered origin source]
            reviewed (once <> once) === reviewed once
        it "a_round_never_gathers_a_kind_twice" . hedgehog $ do
            kind <- forAll Gen.enumBounded
            let ofKind = (,) <$> Gen.enumBounded <*> genSourceOf kind
            earlier <- forAll ofKind
            later <- forAll (Gen.filter (/= earlier) ofKind)
            reviewed (map (uncurry ReviewGathered) [earlier, later])
                === Left (ReviewRefused (Log.GatheredTwice kind))

    describe "a triage's judgement (picksFrom)" $ do
        -- Each finding raised once, under its own id, in an earlier round: any decision takes.
        let genFindings =
                Map.elems . Map.fromList . map (\f -> (f.id, f))
                    <$> Gen.list (Range.linear 0 5) (genFinding genFindingId genLocation)
            settledBy findings decisions =
                either (error . show) id $
                    foldM
                        (flip (Log.raised (Log.PostedIn (Review.round' 1))))
                        Log.empty
                        findings
                        >>= \log' ->
                            foldM (\l (fid, d) -> Log.triaged fid d l) log' decisions
                                >>= Log.settled
            decideEach = traverse (\f -> (f.id,) <$> genDecision)
        it "a_later_triage_wins_on_each_finding_it_decides_and_keeps_the_rest"
            . hedgehog
            $ do
                findings <- forAll genFindings
                first' <- forAll (decideEach findings)
                later <- forAll (decideEach =<< Gen.subsequence findings)
                verdicts <- forAll genVerdicts
                cover 10 "a later decision" (not (null later))
                picksFrom verdicts (settledBy findings (first' <> later))
                    === picksFrom
                        verdicts
                        ( settledBy
                            findings
                            (Map.toList (Map.union (Map.fromList later) (Map.fromList first')))
                        )
        it "a_triage_of_no_finding_has_no_row_and_its_verdicts" . hedgehog $ do
            verdicts <- forAll genVerdicts
            picksFrom verdicts (settledBy [] []) === Picks Set.empty verdicts
        it "rows_each_kept_finding_by_its_id_and_keeps_the_verdicts"
            . hedgehog
            $ do
                findings <- forAll genFindings
                decisions <- forAll (decideEach findings)
                verdicts <- forAll genVerdicts
                let picks = picksFrom verdicts (settledBy findings decisions)
                    kept = [Label (Review.findingIdText fid) | (fid, Review.Kept _ _) <- decisions]
                cover 10 "a kept finding" (not (null kept))
                (picks.rows, picks.verdicts) === (Set.fromList kept, verdicts)

    describe "a review's gather" $ do
        let gatherGraph = either (error . show) id (graph Block.reviewRun)
            -- Each event as its write logs it: the risk loop's notes after the risk its hand-backs make.
            written =
                foldl
                    ( \logged event ->
                        let soFar = logOf (started :| logged)
                         in logged
                                <> Fold.gatheredBy
                                    (either (error . show) (.review.sources) (replay gatherGraph soFar))
                                    (toList soFar)
                                    (genericLength logged + 1)
                                    event
                                <> [event]
                    )
                    [fuelSet Balanced]
            replayed events = replay gatherGraph (logOf (started :| written events))
            gathered events = (.review.sources) <$> replayed events
            -- The sources a review's shell reads itself.
            mechanical =
                ReviewGathered
                    Log.Gathered
                    ( Log.DiffIndex
                        Log.Diff
                            { base = Nothing
                            , headSha = Nothing
                            , lastPosted = Nothing
                            , files = []
                            , lines = Nothing
                            }
                    )
                    : [ ReviewGathered Log.Gathered (Log.Body kind "")
                      | kind <-
                            [Log.PrBody, Log.LinkedIssue, Log.RepoRules, Log.SimilarPrs, Log.EarlierThreads]
                      ]
            -- The gather's write of a review with no parent.
            ownWrite = Fold.gatherWrite mempty [] mechanical
            researcher = AgentRole "researcher"
            -- The spawn and its span, logged together, then its hand-back: the span is seq n.
            handedBackBy = handedBackAs (Told ReadyWord)
            handedBackAs told spawn role n text =
                [ spawn
                , SpanStarted
                    ( SpanStart
                        role
                        role
                        (Harness "claude-code")
                        "Read it."
                        Nothing
                        Nothing
                        Nothing
                        NoRepo
                    )
                , SpanEnded (SpanId n) (WithHandback told text) unreported Nothing
                ]
            -- A parent's log, its start seq 0: each loop's researcher spawned, then handed back.
            parentOf flow events = toList (logOf (Started (startOf flow (ByUser OwnPr)) :| events))
            inGather = handedBackBy (tookIn (scopePath Block.gatherName) ResearchSpawned) researcher
            inDerisk = handedBackBy (tookIn (scopePath Block.deriskName) DeriskResearchSpawned)
            inDeriskAs told = handedBackAs told (tookIn (scopePath Block.deriskName) DeriskResearchSpawned)
            -- An engineer parent's derisk researchers, each handing back as told, spans at seq 2, 5, 8 ...
            derisked handbacks =
                parentOf
                    Engineer
                    ( concat
                        [ inDeriskAs told researcher n text
                        | ((told, text), n) <- zip handbacks [2, 5 ..]
                        ]
                    )
            -- Each source a review under this parent inherits, by kind.
            inheritedFrom parent =
                [ (kind, text)
                | ReviewGathered Log.Inherited (Log.Body kind text) <-
                    Fold.gatherWrite mempty parent []
                ]
            -- The risk an engineer child inherits, none read as empty.
            inheritedRisk parent = Text.concat [text | (Log.Risk, text) <- inheritedFrom parent]
            -- A hand-back whose token carries research: facts, a decision or a blocker.
            research told = toldWord told `elem` [ReadyWord, NeedsDecisionWord, BlockedWord]
            -- The risk loop's picks: no flow but the review draws them.
            pick way =
                fromMaybe
                    (error ("no pick risk." <> way))
                    ( find
                        ((== EventName (StateName "risk") (OutcomeName (Text.pack way))) . outcomeEvent)
                        (concatMap flowOutcomes (termSteps Block.reviewRun))
                    )
            enough = [Took mempty (pick "enough"), tookIn (scopePath "risk") NotesDone]
            -- The risk loop's researcher, its span at seq n, then the loop's end.
            riskResearched n = riskBy researcher n "READY a risk"
            riskBy role n text =
                Took mempty (pick "research")
                    : handedBackBy (tookIn (scopePath "risk") DeriskResearchSpawned) role n text
                        <> enough
            -- The causes a replay lists, by id and title, and the skeptics that listed none.
            listedBy events =
                ( \state ->
                    ( [ (Cause.causeIdText cause.id, nonBlankText cause.title)
                      | cause <- Cause.causes state.review.causes
                      ]
                    , state.review.causes.silent
                    )
                )
                    <$> replayed events
        it
            "logs the risk loop's hand-backs as its risk at its notes, and ends with every kind"
            $ fmap
                (Map.lookup (Log.BodyOf Log.Risk))
                (gathered (ownWrite <> riskResearched 12))
                `shouldBe` Right (Just (Log.Gathered, Log.Body Log.Risk "## researcher\n\nREADY a risk"))
        it "refuses the gather's end while any kind of source is missing" $
            gathered (Fold.gatherWrite mempty [] (drop 1 mechanical) <> enough)
                `shouldBe` Left (ReviewRefused (Log.GatherIncomplete (Log.DiffIndexKind :| [])))
        it "logs an empty code context for a review with no engineer parent" $
            fmap
                (Map.lookup (Log.BodyOf Log.CodeContext))
                (gathered ownWrite)
                `shouldBe` Right (Just (Log.Gathered, Log.Body Log.CodeContext ""))
        it "leaves a review with no engineer parent at its risk loop's pick" $
            atName <$> replayed ownWrite `shouldBe` Right (Just (StateName "risk"))
        it "takes an engineer child's risk loop to its end in the gather's write" $
            atName
                <$> replayed (Fold.gatherWrite mempty (parentOf Engineer []) mechanical)
                `shouldBe` Right (Just (StateName "review_plan"))
        it
            "inherits an engineer's gather hand-backs as code context and its derisk ones as risk"
            $ inheritedFrom
                ( parentOf
                    Engineer
                    ( inGather 2 "READY callers of parse"
                        <> inDerisk (AgentRole "skeptic") 5 "READY it breaks on empty input"
                        <> inDerisk researcher 8 "READY empty input is rejected upstream"
                    )
                )
                `shouldBe` [ (Log.CodeContext, "## researcher\n\nREADY callers of parse")
                           ,
                               ( Log.Risk
                               , "## skeptic\n\nREADY it breaks on empty input\n\n## researcher\n\nREADY empty input is rejected upstream"
                               )
                           ]
        it "inherits an engineer's loop with no hand-back as an empty source" $
            inheritedFrom
                ( parentOf
                    Engineer
                    ( take 2 (inGather 2 "READY never handed back")
                        <> inDerisk researcher 4 "READY a risk"
                    )
                )
                `shouldBe` [(Log.CodeContext, ""), (Log.Risk, "## researcher\n\nREADY a risk")]
        it "inherits no FAILED hand-back as a source" $
            inheritedRisk
                ( derisked
                    [(Told FailedWord, "FAILED no access"), (Told ReadyWord, "READY a risk")]
                )
                `shouldBe` "## researcher\n\nREADY a risk"
        it "inherits no blank hand-back as a source" $
            inheritedRisk
                (derisked [(Told ReadyWord, " \n"), (Told ReadyWord, "READY a risk")])
                `shouldBe` "## researcher\n\nREADY a risk"
        it
            "lists an engineer's skeptics' causes, numbered across them, and no researcher's"
            $ listedBy
                ( Fold.gatherWrite
                    mempty
                    ( parentOf
                        Engineer
                        ( inDerisk skeptic 2 "READY 1 cause\nC1. empty input crashes - verified"
                            <> inDerisk researcher 5 "READY\nC1. a researcher's line"
                            <> inDerisk skeptic 8 "READY\n- **C1.** the cache is stale - unchecked"
                        )
                    )
                    mechanical
                )
                `shouldBe` Right
                    (
                        [ ("C1", "empty input crashes - verified")
                        , ("C2", "the cache is stale - unchecked")
                        ]
                    , 0
                    )
        it "lists the causes its own risk loop's skeptic handed back" $
            listedBy (ownWrite <> riskBy skeptic 12 "READY\nC1. a lock is taken twice")
                `shouldBe` Right ([("C1", "a lock is taken twice")], 0)
        it "counts a skeptic that listed no cause line" $
            listedBy (ownWrite <> riskBy skeptic 12 "READY 1. **a lock is taken twice**")
                `shouldBe` Right ([], 1)
        it "logs no causes for a risk no skeptic handed back" $
            [ listed
            | CausesListed listed <-
                written (ownWrite <> riskBy researcher 12 "READY\nC1. a fact")
            ]
                <> [ listed
                   | CausesListed listed <-
                        Fold.gatherWrite mempty (derisked [(Told ReadyWord, "C1. a fact")]) mechanical
                   ]
                `shouldBe` []
        it "replays a log older than causes, its skeptic's lines listing none" $
            listedBy
                ( filter
                    (\case CausesListed _ -> False; _ -> True)
                    ( Fold.gatherWrite
                        mempty
                        (parentOf Engineer (inDerisk skeptic 2 "READY\nC1. empty input crashes"))
                        mechanical
                    )
                )
                `shouldBe` Right ([], 0)
        it "an_inherited_source_holds_each_research_hand-back_with_text_and_no_other"
            . hedgehog
            $ do
                handbacks <- forAll (Gen.list (Range.linear 0 8) ((,) <$> genTold <*> Gen.bool))
                let marker i = "<fact " <> Text.pack (show i) <> ">"
                    risk =
                        inheritedRisk
                            ( derisked
                                [ (told, if blank then " \n" else marker i)
                                | (i, (told, blank)) <- zip [0 :: Int ..] handbacks
                                ]
                            )
                cover
                    10
                    "a research hand-back with text"
                    (any (\(told, blank) -> research told && not blank) handbacks)
                cover 10 "a FAILED or AWAIT hand-back" (not (all (research . fst) handbacks))
                for_ (zip [0 :: Int ..] handbacks) $ \(i, (told, blank)) ->
                    (marker i `Text.isInfixOf` risk) === (research told && not blank)
        it "an_inherited_source_of_hand-backs_in_turn_joins_each_part's" . hedgehog $ do
            let handbacks =
                    Gen.list
                        (Range.linear 0 4)
                        ((,) <$> genTold <*> Gen.choice [genText, Gen.element ["", " \n"]])
            earlier <- forAll handbacks
            later <- forAll handbacks
            inheritedRisk (derisked (earlier <> later))
                === Text.intercalate
                    "\n\n"
                    ( filter
                        (not . Text.null)
                        [inheritedRisk (derisked earlier), inheritedRisk (derisked later)]
                    )
        it "a_FAILED_or_AWAIT_hand-back_never_qualifies,_whatever_its_text" . hedgehog $ do
            told <- forAll (Gen.filter (not . research) genTold)
            withFacts <- forAll Gen.bool
            line1 <- forAll genText
            let text = if withFacts then Text.takeWhile (/= '\n') line1 <> "\nThe facts." else line1
            cover 30 "facts after line 1" withFacts
            assert (not (qualifies (WithHandback told text)))
        it "qualifies a NEEDS_DECISION or BLOCKED hand-back with facts after its line 1" $
            map
                qualifies
                [ WithHandback (Told NeedsDecisionWord) "NEEDS_DECISION\nWhich store?\n"
                , WithHandback (Told BlockedWord) "BLOCKED\nNo shell.\n"
                ]
                `shouldBe` [True, True]
        it "inherits_only_from_an_engineer_parent" . hedgehog $ do
            flow <- forAll Gen.enumBounded
            cover 10 "an engineer" (flow == Engineer)
            let inherited =
                    inheritedFrom
                        ( parentOf
                            flow
                            (inGather 2 "READY callers" <> inDerisk researcher 5 "READY a risk")
                        )
            case flow of
                Engineer -> length inherited === 2
                TenX -> inherited === []
                Architect -> inherited === []
        it "a_loop's_notes_never_replace_a_kind_already_gathered" . hedgehog $ do
            origin <- forAll Gen.enumBounded
            text <- forAll genText
            let earlier = ReviewGathered origin (Log.Body Log.Risk text)
            fmap
                (Map.lookup (Log.BodyOf Log.Risk))
                (gathered (earlier : ownWrite <> riskResearched 13))
                === Right (Just (origin, Log.Body Log.Risk text))

    describe "the 10x's fan-out" $ do
        let tenXLog events = logOf (Started (startOf TenX (ByUser OwnPr)) :| events)
            tenXRun = replay tenXGraph . tenXLog
            toEngineers =
                [ Overridden (StateName "breakdown") "the plan is agreed"
                , stepTook (BreakdownDone engineers (listedOf (plainTask "t1" [] :| [])))
                ]
            child = childOf "c1" "t1"
            rePlan =
                [ Overridden (StateName "breakdown") "re-plan"
                , stepTook (BreakdownDone engineers (listedOf (plainTask "t2" [] :| [])))
                ]
        it "refuses a child's spawn off the fan-out's await, at its merge" $
            tenXRun
                (toEngineers <> [Overridden (StateName "merge") "to the merge", Spawned child])
                `shouldSatisfy` \case
                    Left (NoEdge _ _) -> True
                    _ -> False
        it "logs a child's spawn and hand-back at the fan-out, staying there" $
            atName
                <$> tenXRun
                    ( toEngineers
                        <> [Spawned child, HandedBack (runId "c1") Nothing (AsksUp (QId (runId "c1") 1))]
                    )
                `shouldBe` Right (Just (StateName "engineers"))
        it "waits at the engineers' await while a task is unsettled" $
            atName <$> tenXRun (toEngineers <> [Spawned child])
                `shouldBe` Right (Just (StateName "engineers"))
        it "waits at the engineers' await while a task's PR is in CI" $
            atName
                <$> tenXRun
                    ( toEngineers
                        <> [ Spawned child
                           , TaskMoved (refTo "t1") (InCi (Url "pr"))
                           , HandedBack (runId "c1") Nothing (Finished (oneLine "PR #1") Routine)
                           ]
                    )
                `shouldBe` Right (Just (StateName "engineers"))
        it "goes on to the merge by itself once every task is settled" $
            atName
                <$> tenXRun
                    ( toEngineers
                        <> [ Spawned child
                           , HandedBack (runId "c1") Nothing (Finished (oneLine "PR #1") Routine)
                           ]
                    )
                `shouldBe` Right (Just (StateName "merge"))
        it "refuses a task the breakdown lacks" $
            tenXRun (toEngineers <> [Held (refTo "t9") (Url "u")])
                `shouldBe` Left
                    (FanRefused (Task.WorkRefused (Work.ChildGraph (Work.Unknown (TaskId "t9")))))
        it "takes a stop at the merge once every task is parked" $ do
            let allParked = Stop Blocked "all tasks parked"
            (.stopped)
                <$> tenXRun
                    ( toEngineers
                        <> [TaskMoved (refTo "t1") (Parked "out of scope" Nothing), Stopped allParked]
                    )
                `shouldBe` Right (Just allParked)
        it "refuses a new breakdown while a child is at work" $
            tenXRun (toEngineers <> [Spawned child] <> rePlan)
                `shouldBe` Left (FanRefused (Task.WorkRefused (Work.Busy (TaskId "t1" :| []))))
        it "starts a fresh fan-out at a new breakdown once every child handed back" $
            fmap (.id) . Work.nodesOf Task.kind . currentFan
                <$> tenXRun
                    ( toEngineers
                        <> [ Spawned child
                           , HandedBack (runId "c1") Nothing (Finished (oneLine "PR #1") Routine)
                           ]
                        <> rePlan
                    )
                `shouldBe` Right [TaskId "t2"]
        it "adds a task mid-run, one the merge then awaits" $ do
            let fix = plainTask "fix" []
                withFix = toEngineers <> [TaskAdded 1 fix]
            fmap (.id) . Work.nodesOf Task.kind . currentFan <$> tenXRun withFix
                `shouldBe` Right [TaskId "t1", TaskId "fix"]
            tenXRun
                ( withFix
                    <> [ TaskMoved (refTo "t1") (Merged (Url "pr"))
                       , TaskMoved (refTo "fix") (InReview (Url "fix-pr"))
                       , stepTook (MergeDone engineers (Url "pr"))
                       ]
                )
                `shouldBe` Left (FanRefused (Task.Unmerged (TaskId "fix" :| [])))
        it "refuses an added task under an id the fan-out has" $
            tenXRun (toEngineers <> [TaskAdded 1 (plainTask "t1" [])])
                `shouldBe` Left (FanRefused (Task.Taken (TaskId "t1") 2))
        it "frees every agent at a restart, so its child waits on the run" $
            fmap (.child.run) . Work.waiting Task.kind . currentFan
                <$> tenXRun (toEngineers <> [Spawned child, Restarted])
                `shouldBe` Right [runId "c1"]
        it
            "takes a child's hand-back, a merge, a held wake, a spawn and an added task while the run re-plans"
            $ do
                let fix = plainTask "fix" []
                    t1 = TaskId "t1"
                (\state -> (atName state, map facts (Map.elems state.fans)))
                    <$> tenXRun
                        ( toEngineers
                            <> [ Spawned child
                               , Overridden (StateName "plan") "re-plan"
                               , HandedBack (runId "c1") Nothing (Finished (oneLine "PR #1") Routine)
                               , TaskMoved (refTo "t1") (Merged (Url "pr"))
                               , Held (refTo "t1") (Url "pull/2")
                               , TaskAdded 1 fix
                               , Spawning (refTo "fix")
                               , Spawned (childOf "c2" "fix")
                               ]
                        )
                    `shouldBe` Right
                        ( Just (StateName "plan")
                        ,
                            [
                                ( [t1, TaskId "fix"]
                                , Map.fromList [(t1, Merged (Url "pr"))]
                                , [(t1, Url "pull/2")]
                                , [runId "c1", runId "c2"]
                                )
                            ]
                        )
        it "keeps_every_merge_head_try_and_held_wake_through_any_re_plan" . hedgehog $ do
            events <- concat <$> forAll (Gen.list (Range.linear 1 30) genReplanning)
            start <- evalEither (tenXRun toEngineers)
            let taken now (n, event) = case append tenXGraph now (line n event) of
                    Right (Appended next) -> next
                    Right AlreadyLogged -> now
                    Left _ -> now
                -- The log so far: started, then the breakdown's two lines.
                states = scanl taken start (zip [3 ..] events)
                off state = nameAt state `notElem` map Just ["breakdown", "engineers", "merge"]
            cover
                10
                "a breakdown replaced"
                (not (all (all (null . (.replaced)) . (.fans)) states))
            cover 10 "a step off every fan-out's state" (any off states)
            for_ (zip states (drop 1 states)) $ \(before, after) -> do
                let (merged, heads, tries, held) = everKept before
                    (merged', heads', tries', held') = everKept after
                annotateShow (after.at, after.fans)
                assert
                    ( all (`elem` merged') merged
                        && all (`elem` heads') heads
                        && Map.isSubmapOfBy (<=) tries tries'
                        && all (`elem` held') held
                    )
        it
            "refuses a child's hand-back at its fan-out's breakdown: only the await takes it"
            $ tenXRun
                ( toEngineers
                    <> [ Spawned child
                       , Overridden (StateName "breakdown") "re-plan"
                       , HandedBack (runId "c1") Nothing (Finished (oneLine "PR #1") Routine)
                       ]
                )
                `shouldSatisfy` \case
                    Left (NoEdge _ _) -> True
                    _ -> False
        it
            "reopens the fan-out at its merge for a parked task's child resumed or sent an agent, unparked"
            $ map
                (fmap (\state -> (atName state, Work.statuses (currentFan state))) . tenXRun)
                [ toEngineers
                    <> [ Spawned child
                       , HandedBack (runId "c1") Nothing (Awaits Ci (oneLine "PR #1"))
                       , TaskMoved (refTo "t1") (Parked "later" Nothing)
                       , Resumed (runId "c1") (Just (refTo "t1"))
                       ]
                , toEngineers
                    <> [ TaskMoved (refTo "t1") (Parked "later" Nothing)
                       , Spawning (refTo "t1")
                       ]
                ]
                `shouldBe` replicate 2 (Right (Just (StateName "engineers"), Map.empty))
        it
            "refuses a ruling on a Stuck question once its task spent its one retry, but forwards it"
            $ do
                let stopped c = HandedBack (runId c) Nothing (Ended (Stop Blocked "no access"))
                    stuckOn n = Question (QId (runId "r") n) Ask.Stuck (oneLine "retry?")
                    askedBy c question = Asked (Asking question (StateName "engineers") (ChildRun (runId c))) mempty
                    retry =
                        Proposal
                            (oneLine "retry")
                            (oneLine "a hint")
                            (oneLine "a child")
                            Nothing
                            Routine
                    spent =
                        toEngineers
                            <> [ Spawned child
                               , stopped "c1"
                               , askedBy "c1" (stuckOn 1)
                               , RuledOn (QId (runId "r") 1) retry
                               , Spawned (childOf "c2" "t1")
                               , stopped "c2"
                               , askedBy "c2" (stuckOn 2)
                               ]
                map
                    (void . tenXRun . (spent <>) . pure)
                    [RuledOn (QId (runId "r") 2) retry, Forwarded (QId (runId "r") 2) TheUser]
                    `shouldBe` [ Left (NotAllowed (MayNotRule (QId (runId "r") 2) Role.Orchestrator Ask.Stuck))
                               , Right ()
                               ]
        it
            "reopens the fan-out at its merge for a parked task sent an agent, so its child's init joins"
            $ atName
                <$> tenXRun
                    ( toEngineers
                        <> [ TaskMoved (refTo "t1") (Parked "later" Nothing)
                           , Spawning (refTo "t1")
                           , Spawned child
                           ]
                    )
                `shouldBe` Right (Just (StateName "engineers"))
        it
            "keeps the old breakdown's tasks as finished history at a new breakdown, spawning none of them"
            $ ( \state ->
                    ( map (facts . Work.asWork) (foldMap (.replaced) (Map.elems state.fans))
                    , map (.id) (Work.ready Task.kind [] (currentFan state))
                    )
              )
                <$> tenXRun
                    ( toEngineers
                        <> [ Spawned child
                           , HandedBack (runId "c1") Nothing (Finished (oneLine "PR #1") Routine)
                           , TaskMoved (refTo "t1") (Merged (Url "pr"))
                           , Held (refTo "t1") (Url "pull/2")
                           ]
                        <> rePlan
                    )
                `shouldBe` Right
                    (
                        [
                            ( [TaskId "t1"]
                            , Map.fromList [(TaskId "t1", Merged (Url "pr"))]
                            , [(TaskId "t1", Url "pull/2")]
                            , [runId "c1"]
                            )
                        ]
                    , [TaskId "t2"]
                    )

    describe "the slices' await" $ do
        -- Drafted, two slices drawn, each implementer sent and handed back done.
        let toImplement =
                fuelSet Balanced
                    : take 16 happyPath
                        <> [ SliceAdded (sliceOf "s1" [])
                           , SliceAdded (sliceOf "s2" [])
                           , stepTook SliceDone
                           ]
                        <> concatMap handedBack [s1, s2]
            handedBack slice =
                [ SliceMoved slice (WorkerSent 1)
                , SliceMoved slice (WorkerEnded 1 BriefDone Set.empty)
                ]
            merged slice = SliceMoved slice (SliceMerged mergeSha Nothing)
            implementDone = stepTook (ImplementDone (Commit sha everyArea))
            at events = atName <$> replay g (logOf (started :| events))
            s1 = sliceId "s1"
            s2 = sliceId "s2"
        it "leaves the await and joins at the merge that settles the last live slice" $
            at (toImplement <> [merged s1, merged s2])
                `shouldBe` Right (Just (StateName "skip_refactor"))
        it "leaves the await at the drop that settles the last live slice" $
            at (toImplement <> [merged s1, SliceDropped s2])
                `shouldBe` Right (Just (StateName "skip_refactor"))
        it
            "goes from the slices' join to the refactor's choice at every Fuel"
            $ [ atName <$> replay g (logOf (started :| fuelSet level : take 21 happyPath))
              | level <- [minBound .. maxBound]
              ]
                `shouldBe` replicate 3 (Right (Just (StateName "skip_refactor")))
        it "stays at the await while another live slice is unmerged" $
            at (toImplement <> [merged s1])
                `shouldBe` Right (Just (StateName "implementers"))
        it "stays at slice for a merge before the slices are drawn" $
            at (take 18 toImplement <> handedBack s1 <> [merged s1])
                `shouldBe` Right (Just (StateName "slice"))
        it "replays an old log's implement.done after the last merge as a no-op" $
            unseen
                <$> replay
                    g
                    (logOf (started :| toImplement <> [merged s1, merged s2, implementDone]))
                `shouldBe` unseen <$> replay g (logOf (started :| toImplement <> [merged s1, merged s2]))
        it
            "takes an old log's implement.done at the await as a no-op: the run still awaits"
            $ at (toImplement <> [merged s1, implementDone])
                `shouldBe` Right (Just (StateName "implementers"))

    describe "an await over span work" $ do
        -- A fork of span workers straight from the start, joined at collect.
        let awaiting = awaitingBy implementer
            awaitingBy role name =
                either
                    (error . show)
                    id
                    ( graph
                        ( Combinator.parallel (Group name (Agents role)) Id
                            :> Do Collect
                            :> Do Refactor
                        )
                    )
            implementer = AgentRole "implementer"
            after name events = atName <$> replay (awaiting name) (logOf (started :| events))
            s1 = sliceId "s1"
            s2 = sliceId "s2"
            g1 = Slot (GroupId 1) WholeDiff
            g2 = Slot (GroupId 2) WholeDiff
            sliced = [SliceAdded (sliceOf "s1" []), SliceAdded (sliceOf "s2" [])]
            planted =
                [ ReviewerPlanted (wholeDiff (Grouped 1 (requirementId 1 :| [])))
                , ReviewerPlanted (wholeDiff (Grouped 2 (requirementId 2 :| [])))
                ]
            reviewed reviewer =
                [ ReviewerMoved reviewer ReviewerSent
                , ReviewerMoved reviewer (ReviewerHandedBack (Told ReadyWord) Nothing)
                ]
        it "stays at the implementers' await while a slice is unsettled" $
            after implementers (sliced <> [SliceMoved s1 (SliceMerged mergeSha Nothing)])
                `shouldBe` Right (Just (StateName "implementers"))
        it "leaves the implementers' await once every slice settles" $
            after
                implementers
                (sliced <> [SliceMoved s1 (SliceMerged mergeSha Nothing), SliceDropped s2])
                `shouldBe` Right (Just (StateName "refactor"))
        it "stays at the review agents' await while a reviewer is unsettled" $
            after reviewAgents (planted <> reviewed g1)
                `shouldBe` Right (Just (StateName "review_agents"))
        it "leaves the review agents' await once every reviewer settles" $
            after reviewAgents (planted <> reviewed g1 <> reviewed g2)
                `shouldBe` Right (Just (StateName "refactor"))
        it
            "leaves the review agents' await once a reviewer took its 4 workers, settled as dropped"
            $ let rejected times =
                    concat
                        ( replicate
                            times
                            [ ReviewerMoved g2 ReviewerSent
                            , ReviewerMoved
                                g2
                                (ReviewerHandedBack (Rejected (titled "no ## Coverage")) Nothing)
                            ]
                        )
               in map (after reviewAgents . ((planted <> reviewed g1) <>) . rejected) [3, 4]
                    `shouldBe` [Right (Just (StateName "review_agents")), Right (Just (StateName "refactor"))]
        it
            "refuses a lead's 5th worker on a slot as it records it, though a replay of an old log takes it"
            $ let failed =
                    concat
                        ( replicate
                            4
                            [ ReviewerMoved g2 ReviewerSent
                            , ReviewerMoved g2 (ReviewerHandedBack (Told FailedWord) Nothing)
                            ]
                        )
                  fifth = ReviewerMoved g2 ReviewerSent
                  replayed events = replay (awaiting reviewAgents) (logOf (started :| planted <> events))
               in ( isLeft . (`reviewerRefused` fifth) <$> replayed failed
                  , atName <$> replayed (failed <> [fifth])
                  )
                    `shouldBe` (Right True, Right (Just (StateName "review_agents")))
        it
            "leaves the review agents' await at a real hand-back that replaces an end with none"
            $ let reviewer = AgentRole "reviewer"
                  briefed =
                    SpanStarted
                        ( SpanStart
                            reviewer
                            reviewer
                            (Harness "claude-code")
                            "Review it.\nReviewer: G2\n"
                            Nothing
                            Nothing
                            Nothing
                            NoRepo
                        )
                  closed message =
                    planted
                        <> reviewed g1
                        <> [briefed, SpanEnded (SpanId 5) (NoHandback message) unreported Nothing]
                  reviewing events =
                    atName <$> replay (awaitingBy reviewer reviewAgents) (logOf (started :| events))
               in [ ( reviewing (closed message)
                    , reviewing
                        ( closed message
                            <> [ SpanEnded
                                    (SpanId 5)
                                    (WithHandback (Told ReadyWord) "READY reviewed")
                                    unreported
                                    Nothing
                               ]
                        )
                    )
                  | message <- [Nothing, Just "Looks fine."]
                  ]
                    `shouldBe` replicate
                        2
                        (Right (Just (StateName "review_agents")), Right (Just (StateName "refactor")))
        it "leaves an agents' await at a reopen when its spans all ended while stopped" $
            let briefed =
                    SpanStarted
                        ( SpanStart
                            implementer
                            implementer
                            (Harness "claude-code")
                            "fix it"
                            Nothing
                            Nothing
                            Nothing
                            NoRepo
                        )
                endedStopped =
                    [ briefed
                    , Stopped (Stop Blocked "why")
                    , SpanEnded
                        (SpanId 1)
                        (WithHandback (Told ReadyWord) "READY fixed")
                        unreported
                        Nothing
                    ]
             in ( after "others" endedStopped
                , after "others" (endedStopped <> [Reopened "fixed"])
                )
                    `shouldBe` (Right (Just (StateName "others")), Right (Just (StateName "refactor")))
        it "leaves another group's await whatever slices and reviewers are open" $
            after "others" (sliced <> planted)
                `shouldBe` Right (Just (StateName "refactor"))
        it "counts a slice its open worker is at work on once" $
            ( \state ->
                [ awaitedOpen (awaiting implementers) state place
                | place <- Set.toList (places (awaiting implementers))
                , place.name == StateName "implementers"
                ]
            )
                <$> replay
                    (awaiting implementers)
                    ( logOf
                        ( started
                            :| sliced
                            <> [ SliceMoved s1 (WorkerSent 1)
                               , SpanStarted
                                    ( SpanStart
                                        implementer
                                        implementer
                                        (Harness "claude-code")
                                        "Slice: s1\nBrief: v1\n"
                                        Nothing
                                        Nothing
                                        Nothing
                                        NoRepo
                                    )
                               ]
                        )
                    )
                `shouldBe` Right [2]

    describe "a lead's spans" $ do
        let fixer = AgentRole "fixer"
            explorer = AgentRole "Explore"
            started' role =
                SpanStarted
                    ( SpanStart
                        role
                        role
                        (Harness "claude-code")
                        "fix it"
                        Nothing
                        Nothing
                        Nothing
                        NoRepo
                    )
            ended n =
                SpanEnded
                    (SpanId n)
                    (WithHandback (Told ReadyWord) "READY fixed")
                    unreported
                    Nothing
            closed n =
                SpanEnded (SpanId n) (NoHandback (Just "Done, all green.")) unreported Nothing
            bare n = SpanEnded (SpanId n) (NoHandback Nothing) unreported Nothing
            afterLog events = replay g (logOf (Started (startOf Engineer (ByUser OwnPr)) :| events))
            open events =
                map (\worker -> (worker.role, worker.spawnedAt)) . (.workers)
                    <$> afterLog events
        it "opens a span of every role at its start, by the seq of its span_started" $
            open [started' fixer, started' explorer]
                `shouldBe` Right [(fixer, 1), (explorer, 2)]
        it "closes the span its end names, and no other" $
            open [started' fixer, started' fixer, ended 2] `shouldBe` Right [(fixer, 1)]
        it "refuses the end of a span ended already" $
            open [started' fixer, ended 1, ended 1] `shouldBe` Left (SpanNotOpen (SpanId 1))
        it "refuses the end of a line that starts no span" $
            open [fuelSet Balanced, ended 1] `shouldBe` Left (SpanNotOpen (SpanId 1))
        it "forgets every span at a restart, so its end is refused" $
            open [started' fixer, Restarted, ended 1]
                `shouldBe` Left (SpanNotOpen (SpanId 1))
        it "forgets a span whose start is voided, so its lead may hand back" $
            open [started' fixer, started' fixer, Voided 1 "lost at a crash"]
                `shouldBe` Right [(fixer, 2)]
        it "ends by role the oldest span open since the restart, never one before it" $
            (\state -> returnOf state fixer Nothing Nothing (NoHandback Nothing))
                <$> afterLog [started' fixer, Restarted, started' fixer]
                `shouldBe` Right (Just (SpanEnded (SpanId 3) (NoHandback Nothing) unreported Nothing))
        it "ends no span by role for a hand-back naming its agent" $
            ( \state -> returnOf state fixer (Just (AgentId "a1")) Nothing (NoHandback Nothing)
            )
                <$> afterLog [started' fixer]
                `shouldBe` Right Nothing
        it "ends the span of the slice a hand-back by hand names, not an older one's" $
            let implementer = AgentRole "implementer"
                briefed slice =
                    SpanStarted
                        ( SpanStart
                            implementer
                            implementer
                            (Harness "claude-code")
                            ("Slice: " <> slice <> "\nBrief: v1\n")
                            Nothing
                            Nothing
                            Nothing
                            NoRepo
                        )
             in ( \state ->
                    returnOf state implementer Nothing (Just (sliceId "s2")) (NoHandback Nothing)
                )
                    <$> afterLog [briefed "s1", briefed "s2"]
                    `shouldBe` Right (Just (SpanEnded (SpanId 2) (NoHandback Nothing) unreported Nothing))
        it "ends no span for a role not at work" $
            (\state -> returnOf state explorer Nothing Nothing (NoHandback Nothing))
                <$> afterLog [started' fixer]
                `shouldBe` Right Nothing
        it "ends an open span when asked, and none it does not hold" $
            ( \state ->
                ( endSpan state (SpanId 1) (NoHandback Nothing) unreported Nothing
                , endSpan state (SpanId 2) (NoHandback Nothing) unreported Nothing
                )
            )
                <$> afterLog [started' fixer, started' fixer, ended 2]
                `shouldBe` Right
                    (Just (SpanEnded (SpanId 1) (NoHandback Nothing) unreported Nothing), Nothing)
        it "a_span_is_running_or_ended_never_ended_twice" . hedgehog $ do
            starts <- forAll (Gen.int (Range.linear 1 5))
            ends <-
                forAll
                    ( Gen.list
                        (Range.linear 0 8)
                        (Gen.integral (Range.linear 1 (fromIntegral starts)))
                    )
            let result = open (replicate starts (started' fixer) <> map ended ends)
                twice = [n | (i, n) <- zip [0 :: Int ..] ends, n `elem` take i ends]
            cover 20 "a span ended twice" (not (null twice))
            cover 20 "every span ended once at most" (null twice)
            case twice of
                n : _ -> result === Left (SpanNotOpen (SpanId n))
                [] ->
                    result
                        === Right [(fixer, n) | n <- [1 .. fromIntegral starts], n `notElem` ends]
        it "ends a span on its agent's closing message, which a real hand-back replaces" $
            open [started' fixer, closed 1, ended 1] `shouldBe` Right []
        it
            "ends a span with no hand-back and no message, which a real hand-back replaces"
            $ open [started' fixer, bare 1, ended 1] `shouldBe` Right []
        it "refuses any end after a real hand-back replaced the closing message" $
            open [started' fixer, closed 1, ended 1, ended 1]
                `shouldBe` Left (SpanNotOpen (SpanId 1))
        it "forgets a closing message at a restart, so no hand-back replaces it" $
            open [started' fixer, closed 1, Restarted, ended 1]
                `shouldBe` Left (SpanNotOpen (SpanId 1))
        it
            "ends a span with no hand-back again for a real hand-back alone, never for no hand-back"
            $ map
                ( fmap
                    ( \state ->
                        ( endSpan
                            state
                            (SpanId 1)
                            (WithHandback (Told ReadyWord) "READY fixed")
                            unreported
                            Nothing
                        , endSpan state (SpanId 1) (NoHandback Nothing) unreported Nothing
                        , endSpan state (SpanId 1) (NoHandback (Just "again")) unreported Nothing
                        )
                    )
                    . afterLog
                )
                [[started' fixer, closed 1], [started' fixer, bare 1]]
                `shouldBe` replicate 2 (Right (Just (ended 1), Nothing, Nothing))
        it "a_span_ends_once_but_an_end_with_no_handback_once_more_by_a_real_hand_back"
            . hedgehog
            $ do
                endings <- forAll (Gen.list (Range.linear 1 3) genSpanEnding)
                let result =
                        open
                            ( started' fixer
                                : [SpanEnded (SpanId 1) ending unreported Nothing | ending <- endings]
                            )
                    taken = case endings of
                        [_] -> True
                        [NoHandback _, WithHandback _ _] -> True
                        _ -> False
                cover 5 "an end with no hand-back replaced" (taken && length endings == 2)
                cover 20 "an end refused" (not taken)
                result === if taken then Right [] else Left (SpanNotOpen (SpanId 1))
        it
            "a_late_handback_lands_as_if_the_span_had_no_end_before_it_and_ends_it_for_good"
            . hedgehog
            $ do
                message <- forAll (Gen.choice [pure Nothing, Just <$> genText])
                text <- forAll genText
                let briefed =
                        SpanStarted
                            ( SpanStart
                                (AgentRole "implementer")
                                (AgentRole "implementer")
                                (Harness "claude-code")
                                "Slice: s1\nBrief: v1\n"
                                Nothing
                                Nothing
                                Nothing
                                NoRepo
                            )
                    handedBack = SpanEnded (SpanId 1) (WithHandback (Told ReadyWord) text) unreported Nothing
                    after events =
                        ( \state ->
                            ( state.workers
                            , state.endedNoHandback
                            , state.endedUnreported
                            , [ endSpan state (SpanId 1) ending unreported Nothing
                              | ending <- [NoHandback message, WithHandback (Told ReadyWord) text]
                              ]
                            )
                        )
                            <$> afterLog events
                cover 20 "with a closing message" (isJust message)
                cover 20 "with none" (isNothing message)
                after
                    [ briefed
                    , SpanEnded (SpanId 1) (NoHandback message) unreported Nothing
                    , handedBack
                    ]
                    === after [briefed, handedBack]
        it "holds a slice's worker's closing message until a real hand-back replaces it" $
            let briefed =
                    SpanStarted
                        ( SpanStart
                            (AgentRole "implementer")
                            (AgentRole "implementer")
                            (Harness "claude-code")
                            "Slice: s1\nBrief: v1\n"
                            Nothing
                            Nothing
                            Nothing
                            NoRepo
                        )
                unreportedAfter events = (.endedUnreported) <$> afterLog events
             in map
                    unreportedAfter
                    [ [briefed, SpanEnded (SpanId 1) (NoHandback Nothing) unreported Nothing]
                    , [briefed, closed 1]
                    , [briefed, closed 1, ended 1]
                    , [briefed, bare 1, ended 1]
                    ]
                    `shouldBe` [ Right (Map.singleton (sliceId "s1") Nothing)
                               , Right (Map.singleton (sliceId "s1") (Just "Done, all green."))
                               , Right Map.empty
                               , Right Map.empty
                               ]

    describe "a child run's agent" $ do
        let endedAfter events =
                (.agentEnded)
                    <$> replay g (logOf (Started (startOf Engineer (ByUser OwnPr)) :| events))
        it "holds the agent that ended with no hand-back" $
            endedAfter [fuelSet Balanced, AgentEnded (AgentId "e1")]
                `shouldBe` Right (Just (AgentId "e1"))
        it "forgets it once a step moves the run again, as a fresh agent resumed it" $
            endedAfter [AgentEnded (AgentId "e1"), fuelSet Balanced]
                `shouldBe` Right Nothing
        it
            "holds none on a log that never ended an agent, as one written before agents ended"
            $ endedAfter [fuelSet Balanced]
                `shouldBe` Right Nothing

    describe "a fork's children" $ do
        let joinedAt runner =
                [ (.fan) . snd <$> childFork (forkGraph runner) place
                | (place, Graph.Forking _) <- Map.toList (forkGraph runner).groupStates
                ]
        it "joins a child run of a flow to its group's await" $
            joinedAt (ChildRuns ReviewFlow) `shouldBe` [Just "kids"]
        it "takes no child run at a fork of agents" $
            joinedAt (Agents (AgentRole "review-lead")) `shouldBe` [Nothing]

    describe "two fan-outs in one flow" $ do
        let twoFansRun events = replay twoFans (logOf (Started (startOf TenX (ByUser OwnPr)) :| events))
            t1 = TaskId "t1"
            firstDone =
                [ stepTook (BreakdownDone engineers (listedOf (plainTask "t1" [] :| [])))
                , Spawned (childOf "c1" "t1")
                , HandedBack (runId "c1") Nothing (Finished (oneLine "PR #1") Routine)
                ]
            bothDone = firstDone
        it "passes the second, empty fan-out by itself" $
            atName <$> twoFansRun bothDone `shouldBe` Right (Just (StateName "merge"))
        it "refuses the first fan-out's merge while its task is unmerged" $
            twoFansRun (bothDone <> [stepTook (MergeDone engineers (Url "pr"))])
                `shouldBe` Left (FanRefused (Task.Unmerged (t1 :| [])))
        it "credits a task's move at a merge to that merge's fan-out" $
            (.at)
                <$> twoFansRun
                    ( bothDone
                        <> [ TaskMoved (refTo "t1") (Merged (Url "pr"))
                           , stepTook (MergeDone engineers (Url "pr"))
                           ]
                    )
                `shouldBe` Right Graph.Exit
        it
            "takes a task's held wake off every fan-out's state, in the fan-out holding the task"
            $ fmap (.notes.held) . Map.elems . (.fans)
                <$> twoFansRun
                    (bothDone <> [Held (refTo "t1") (Url "pr2")])
                `shouldBe` Right [[(t1, Url "pr2")]]

    describe "a flow with a scoped copy" $ do
        let securityRun events = replay securityGraph (logOf (started :| events))
            picked = Picks Set.empty Map.empty
            -- An old log's own reviews: each lands at its block's pick.
            toSecurity =
                [ stepTook (ReviewRows sha)
                , stepTook (PickFinal picked)
                , tookIn securityScope (ReviewRows sha)
                ]
        it "takes the copy's outcome in its scope, to the copy's next state" $
            atName <$> securityRun toSecurity
                `shouldBe` Right (Just (StateName "security/pick"))
        it
            "records the copy's outcome named bare in the copy's scope, where only the copy takes it"
            $ (\state -> inScope securityGraph state (stepTook (PickFinal picked)))
                <$> securityRun toSecurity
                `shouldBe` Right (tookIn securityScope (PickFinal picked))
        it "records an outcome named bare as named where an edge takes it so" $
            (\state -> inScope securityGraph state (stepTook (PickFinal picked)))
                <$> securityRun [stepTook (ReviewRows sha)]
                `shouldBe` Right (stepTook (PickFinal picked))
        it "refuses the copy's outcome named bare: it is the other review's" $
            securityRun (toSecurity <> [stepTook (PickFinal picked)]) `shouldSatisfy` \case
                Left (NoEdge _ _) -> True
                _ -> False

    describe "a review's hand-back" $ do
        let handBackGraph = either (error . show) id (graph (Do HandBack))
            handedBack assessment =
                (.assessment)
                    <$> replay handBackGraph (logOf (started :| [stepTook (HandBackDone assessment)]))
        it "keeps the assessment it gives, for the report" $
            handedBack (Just (Review.text "the limiter is sound"))
                `shouldBe` Right (Just (Review.text "the limiter is sound"))
        it "keeps none when it gives none" $
            handedBack Nothing `shouldBe` Right Nothing

    describe "a choice's pick" $ do
        let routeRun flowGraph events = replay flowGraph (logOf (started :| events))
            scopedRoute = either (error . show) id (graph (Scope "x" threeWay))
            x = scopePath "x"
            picked scope = Took scope . threeWayPick . OutcomeName
        it "moves into the branch the pick names" $
            atName <$> routeRun threeWayGraph [picked mempty "big"]
                `shouldBe` Right (Just (StateName "big/refactor"))
        it "refuses a pick of a label the choice lacks" $
            routeRun threeWayGraph [Took mempty (pickOf "architect" "explain")] `shouldSatisfy` \case
                Left (NoEdge _ _) -> True
                _ -> False
        it "runs a scoped choice from its scoped pick to the end" $
            (.at) <$> routeRun scopedRoute [picked x "small", tookIn x (DescribeDone sha)]
                `shouldBe` Right Out

    it "runs a scoped choice's actions, then leaves it by its scoped enough" $ do
        let scopedGather = either (error . show) id (graph (Scope "x" Block.gather))
            x = scopePath "x"
            inGather = scopePath "x/gather"
        (.at)
            <$> replay
                scopedGather
                ( logOf
                    ( started
                        :| [ Took x (pickOf "gather" "research")
                           , tookIn inGather ResearchSpawned
                           , tookIn inGather ResearchHandedBack
                           , Took x (pickOf "gather" "enough")
                           , tookIn inGather NotesDone
                           ]
                    )
                )
            `shouldBe` Right Out

    describe "two scoped copies of one fan-out" $ do
        let copiesRun events =
                replay scopedFans (logOf (Started (startOf TenX (ByUser OwnPr)) :| events))
            inA = tookIn (scopePath "a")
            settled =
                [ inA (BreakdownDone engineers (listedOf (plainTask "t1" [] :| [])))
                , Spawned (childOf "c1" "t1")
                , HandedBack (runId "c1") Nothing (Finished (oneLine "PR #1") Routine)
                , TaskMoved (refTo "t1") (Merged (Url "pr"))
                , inA (MergeNextRound engineers)
                , stepTook (PlanDone "plan.md")
                ]
        it "starts the second copy with none of the first's tasks" $
            (\state -> (atName state, map (.id) (Work.nodesOf Task.kind (currentFan state))))
                <$> copiesRun settled
                `shouldBe` Right (Just (StateName "b/breakdown"), [])

    it "runs the engineer flow's happy path to its end" $
        (.at) <$> replay g (logOf (started :| fuelSet Balanced : happyPath))
            `shouldBe` Right Out

    it "every_accepted_log_is_a_path" . hedgehog $ do
        events <- forAll genCandidate
        case replay g (logOf (started :| events)) of
            Left _ -> cover 10 "refused" True
            Right state -> do
                cover 20 "accepted" True
                cover 5 "reached the end" (state.at == Out)
                path <- evalMaybe (ty g (concatMap pathOf events))
                assert (composes path)

    it "records_every_event_as_named_outside_any_scope" . hedgehog $ do
        flow <- forAll (Gen.element [g, tenXGraph])
        events <- forAll (genAcceptedOn [] flow)
        state <- evalEither (replay flow (logOf (started :| events)))
        event <- forAll (Gen.element (events <> happyPath))
        inScope flow state event === event

    it "a_log_that_traces_traces_the_same_leniently" . hedgehog $ do
        flow <- forAll (Gen.element [g, tenXGraph])
        events <- forAll (genAcceptedOn [] flow)
        let logged = logOf (started :| events)
        traced <- evalEither (trace flow logged)
        traceLenient flow logged === Right traced

    -- A step from anywhere in a walk: where it has no edge, the lenient trace drops it.
    it "a_lenient_trace_never_refuses_for_want_of_an_edge" . hedgehog $ do
        events <- forAll genCandidate
        cover 10 "refused" (isLeft (trace g (logOf (started :| events))))
        case traceLenient g (logOf (started :| events)) of
            Left (NoEdge at name) -> annotateShow (at, name) >> failure
            _ -> success

    it "every_accepted_log_of_a_scoped_flow_is_a_path" . hedgehog $ do
        AnyFlow f <- forAll (Gen.filter builds genFlow)
        flow <- evalEither (graph f)
        events <- forAll (genAcceptedOn (concatMap flowOutcomes (termSteps f)) flow)
        cover
            10
            "a step's outcome inside a scope"
            (or [scope /= mempty | Took scope _ <- events])
        path <-
            evalMaybe
                (ty flow [tookEvent scope took | Took scope took <- events, not (handsBack took)])
        assert (composes path)

    it "never_spends_past_a_cap" . hedgehog $ do
        events <- forAll genAccepted
        states <-
            traverse
                (evalEither . replay g . logOf)
                (NonEmpty.toList (NonEmpty.inits1 (started :| events)))
        let held = [budget | state <- states, budget <- Map.elems (budgets g state)]
        cover 1 "a used-up budget" (any usedUp held)
        for_ held $ \budget -> assert (all (budget.spent <=) budget.allows)

    {- Feedback and an observation are logged only: at any reachable state,
    a refused or stopped run's included, each leaves the run as it was, its
    line's id seen.
    -}
    it "a_logged_only_event_leaves_the_run_state_unchanged" . hedgehog $ do
        flow <- forAll (Gen.element [g, tenXGraph])
        events <- forAll (genAcceptedOn [] flow)
        -- A generated run is over only after its last event: a stop lands while it is live.
        cut <- forAll (Gen.int (Range.linear 0 (max 0 (length events - 1))))
        settled <-
            forAll
                ( Gen.element
                    [ []
                    , [Refused (Note (RefusalCode "no_edge") "no edge" "state next")]
                    , [Stopped (Stop Blocked "why")]
                    ]
                )
        let walked = take cut events <> settled
        state <- evalEither (replay flow (logOf (started :| walked)))
        loggedOnly <-
            forAll
                ( Gen.choice
                    [ FedBack <$> Gen.enumBounded <*> genNonBlank
                    , Observed <$> genObservation
                    ]
                )
        case append flow state (line (fromIntegral (length walked) + 1) loggedOnly) of
            Right (Appended after) -> after {seen = state.seen} === state
            other -> annotateShow other >> failure

    -- At the pick, before the fixer runs, so the run can still take the loop's exit.
    it "refuses a re-review past Low's one at the loop pick" $
        replay g (logOf (started :| fuelSet Low : toReview <> reviewRounds [[], []]))
            `shouldSatisfy` outOf "Re-reviews" 1

    it "takes the loop's exit at Low's used-up pick" $
        atName
            <$> replay
                g
                ( logOf
                    ( started :| fuelSet Low
                        : toReview
                            <> reviewRounds [[]]
                            <> [ stepTook (FixDone commit)
                               , stepTook (ReReviewRows sha)
                               , stepTook (PickFinal (Picks Set.empty Map.empty))
                               ]
                    )
                )
            `shouldBe` Right (Just (StateName "describe"))

    -- An Unverified requirement is a verdict, never a row (#440).
    it "takes a final pick with no row and an Unverified verdict to describe" $
        atName
            <$> replay
                g
                ( logOf
                    ( started :| fuelSet Balanced
                        : toReview
                            <> [ stepTook (ReviewRows sha)
                               , stepTook
                                    (PickFinal (Picks Set.empty (Map.singleton (Legacy "R1") Unverified)))
                               ]
                    )
                )
            `shouldBe` Right (Just (StateName "describe"))

    describe "a stuck review loop" $ do
        let stuckAtFix = toReview <> reviewRounds [["A"], ["A"]]
            askStuck =
                Asked
                    ( Asking
                        (Question (QId run 1) Ask.Stuck (oneLine "the fix loop repeats A"))
                        (StateName "fix")
                        Itself
                    )
                    mempty
            final = stepTook (PickFinal (Picks (Set.singleton (Label "A")) Map.empty))
        it "exits by pick.final at fix once Stuck was asked there" $
            atName
                <$> replay g (logOf (started :| fuelSet Balanced : stuckAtFix <> [askStuck, final]))
                `shouldBe` Right (Just (StateName "describe"))

        it "refuses pick.final at fix before Stuck was asked" $
            replay g (logOf (started :| fuelSet Balanced : stuckAtFix <> [final])) `shouldSatisfy` \case
                Left (NoEdge _ _) -> True
                _ -> False

        it "exits by pick.final at re_review once Stuck was asked at fix in this round" $
            atName
                <$> replay
                    g
                    ( logOf
                        ( started :| fuelSet Balanced
                            : stuckAtFix <> [askStuck, stepTook (FixDone commit), final]
                        )
                    )
                `shouldBe` Right (Just (StateName "describe"))

        it "refuses pick.final once the next round started after the Stuck ask" $
            replay
                g
                ( logOf
                    ( started :| fuelSet Balanced
                        : stuckAtFix
                            <> [ askStuck
                               , stepTook (FixDone commit)
                               , stepTook (ReReviewRows sha)
                               , stepTook (PickLoop (Picks Set.empty Map.empty))
                               , final
                               ]
                    )
                )
                `shouldSatisfy` \case
                    Left (NoEdge _ _) -> True
                    _ -> False

        -- A Stuck ask at the fixers' await of a round counts at its fix too, once its slice is dropped.
        let fixA = sliceId "f1"
            stuckAtFixers =
                toReview
                    <> reviewRounds [["A"]]
                    <> [ stepTook (FixDone commit)
                       , stepTook (ReReviewRows sha)
                       , SliceAdded (Slice fixA [] (titled "fix A") (Fixes (Row (Label "A") :| [])))
                       , stepTook (PickLoop (Picks (Set.singleton (Label "A")) Map.empty))
                       , askStuck
                       , SliceDropped fixA
                       ]
        it
            "exits by pick.final at fix once Stuck was asked at the fixers' await in this round"
            $ atName
                <$> replay g (logOf (started :| fuelSet Balanced : stuckAtFixers <> [final]))
                `shouldBe` Right (Just (StateName "describe"))

        it
            "refuses pick.final once the next round started after a Stuck ask at the fixers' await"
            $ replay
                g
                ( logOf
                    ( started :| fuelSet Balanced
                        : stuckAtFixers
                            <> [ stepTook (FixDone commit)
                               , stepTook (ReReviewRows sha)
                               , stepTook (PickLoop (Picks Set.empty Map.empty))
                               , final
                               ]
                    )
                )
                `shouldSatisfy` \case
                    Left (NoEdge _ _) -> True
                    _ -> False

    it "stuck_after_two_same_rounds" . hedgehog $ do
        -- Up to 5 re-reviews, under Max's cap of 8, each a pick of the loop.
        rows <- forAll (Gen.list (Range.linear 1 5) (Gen.subsequence ["A", "B", "C"]))
        state <-
            evalEither
                (replay g (logOf (started :| fuelSet Max : toReview <> reviewRounds rows)))
        let expected = case reverse rows of
                current : previous : _ ->
                    Set.map
                        (Row . Label)
                        (Set.fromList current `Set.intersection` Set.fromList previous)
                _ -> Set.empty
        cover 10 "stuck" (not (Set.null expected))
        stuck state === [Stuck "fix" expected | not (Set.null expected)]

    it "is not stuck on rows alternating A, B, A, B: only rounds in a row count" $
        stuck
            <$> replay
                g
                ( logOf
                    (started :| fuelSet Max : toReview <> reviewRounds [["A"], ["B"], ["A"], ["B"]])
                )
            `shouldBe` Right []

    it "is stuck on one failing check in two CI rounds in a row" $ do
        let red = stepTook (AwaitCiRed sha (Check "lint" :| []))
        stuck
            <$> replay
                g
                ( logOf
                    (started :| fuelSet Balanced : toCi <> [red, stepTook (FixPrDone sha), red])
                )
            `shouldBe` Right [Stuck "ci" (Set.singleton (Failing (Check "lint")))]

    -- Green is CI's own outcome: a stuck CI loop never claims it without CI.
    it "refuses await_ci.green at fix_pr once Stuck was asked there" $ do
        let red = stepTook (AwaitCiRed sha (Check "lint" :| []))
            askStuck =
                Asked
                    ( Asking
                        (Question (QId run 1) Ask.Stuck (oneLine "the ci loop repeats lint"))
                        (StateName "fix_pr")
                        Itself
                    )
                    mempty
        replay
            g
            ( logOf
                ( started :| fuelSet Balanced
                    : toCi
                        <> [red, stepTook (FixPrDone sha), red, askStuck, stepTook (AwaitCiGreen sha)]
                )
            )
            `shouldSatisfy` \case
                Left (NoEdge _ _) -> True
                _ -> False

    it "forgets a loop's rounds once the run leaves it" $
        stuck
            <$> replay
                g
                ( logOf
                    ( started :| fuelSet Max
                        : toReview
                            <> reviewRounds [["A"], ["A"]]
                            <> [stepTook (FixDone commit), stepTook (ReReviewClean sha)]
                    )
                )
            `shouldBe` Right []

    it
        "restarts gathering in each round of the plan loop: entered afresh, then back at its pick once"
        $ do
            let gather = spawnedIn "gather" <> [stepTook ResearchHandedBack]
                gathered =
                    concat (replicate 4 gather)
                        <> toPlan
                        <> map
                            (Took mempty)
                            ( [outcome (PlanDone "p")]
                                <> refined
                                <> [outcome ConfirmAdjusted, outcome (AdjustDone (corrected "fewer files"))]
                            )
                        <> gather
            Map.map length . (.rounds)
                <$> replay g (logOf (started :| fuelSet Balanced : gathered))
                `shouldBe` Right (Map.fromList [("gather", 2), ("plan", 2)])

    gatherBudgets
    proposeWalk
    tenXRounds
    architectRun
    taskIds

    it "append_is_idempotent_by_id" . hedgehog $ do
        events <- forAll genAccepted
        let logged = logOf (started :| events)
        state <- evalEither (replay g logged)
        again <- forAll (Gen.element (NonEmpty.toList logged))
        append g state again === Right AlreadyLogged

    it
        "labels_move_no_run: a log replays to the run it replays to with its labels dropped"
        . hedgehog
        $ do
            logged <- forAll (genAccepted >>= Fixtures.asking)
            cover 20 "a label" (not (all (Set.null . labelsOf . (.event)) logged))
            replay g (fmap (\e -> e {event = unlabelled e.event}) logged)
                === replay g logged

    it "logs a hook record fired twice once" $ do
        let atFork =
                [line 1 (fuelSet Balanced), line 2 (Took mempty (pickOf "gather" "research"))]
            hook n = hookLine "ab12" n (tookIn (scopePath "gather") ResearchSpawned)
            spawned hooks =
                (\state -> (state.at, state.meters))
                    <$> replay g (line 0 started :| atFork <> hooks)
        spawned [hook 3, hook 4] `shouldSatisfy` isRight
        spawned [hook 3, hook 4] `shouldBe` spawned [hook 3]

    {- One pure handler per effect serves a live run and its replay: live
    makes the event and appends it to the log so far, as the shell's commit
    does ('appendTo'), and a replay folds the same events. The log written
    live holds voids and hooks fired again, where 'appendTo' is no 'append'.
    -}
    describe "effects, live and replayed" $ do
        it "live_appends_reach_the_run_the_log_replays" . hedgehog $ do
            (flow, written, live) <- forAll genShellLog
            let events = map (.event) (NonEmpty.toList written)
            cover 30 "a pick" (or [isPick took | Took _ took <- events])
            cover 10 "a question" (or [True | Asked _ _ <- events])
            cover 20 "a void" (or [True | Voided _ _ <- events])
            replay flow written === Right live

        it "replaying_a_prefix_then_appending_the_rest_is_replaying_the_whole"
            . hedgehog
            $ do
                (flow, written, _) <- forAll genShellLog
                k <- forAll (Gen.int (Range.linear 1 (length written)))
                let (before, rest) = NonEmpty.splitAt k written
                prefix <- evalMaybe (NonEmpty.nonEmpty before)
                (replay flow prefix >>= \state -> appendAll flow prefix state rest)
                    === replay flow written

        it "a_pick_replayed_off_its_choice_is_refused" . hedgehog $ do
            flow <- forAll (Gen.element roleGraphs)
            events <- forAll (genAcceptedOn [] flow)
            let picks =
                    [ (take k events, scope, took, drop (k + 1) events)
                    | (k, Took scope took) <- zip [0 :: Int ..] events
                    , isPick took
                    ]
            (before, scope, took, after) <-
                if null picks then discard else forAll (Gen.element picks)
            other <-
                forAll
                    ( Gen.element
                        [ o
                        | o <- drawnOutcomes
                        , isPick o
                        , (outcomeEvent o).step /= (outcomeEvent took).step
                        ]
                    )
            case replay flow (logOf (started :| before <> [Took scope other] <> after)) of
                Left (NoEdge _ _) -> success
                refused -> annotateShow refused >> failure

        it "the_answer_that_came_down_is_the_answer_the_run_holds" . hedgehog $ do
            (state, logged) <- forAll genAskLog
            let answers = [(qid, reply) | Answered qid reply _ <- NonEmpty.toList logged]
            cover 5 "an answer" (not (null answers))
            map (heldAnswer state . fst) answers === map (Just . snd) answers

        it
            "a_park_keeps_its_forwarded_question_open_and_an_answer_then_closes_it_touching_no_other"
            . hedgehog
            $ do
                (state, logged) <- forAll genAskLog
                let forwarded =
                        [p | p <- state.pending, p.waits /= ForTriage, isNothing state.stopped]
                open <- if null forwarded then discard else forAll (Gen.element forwarded)
                why <- forAll genOneLine
                reply <- forAll genReply
                let qid = open.asking.question.qid
                    others = filter ((/= qid) . (.asking.question.qid))
                    parkedLog = logged <> pure (QuestionParked qid why)
                cover 10 "a forwarded question parked" (open.waits == ForAnswer)
                parkedState <- evalEither (replay g (logOf parkedLog))
                [p.waits | p <- parkedState.pending, p.asking.question.qid == qid]
                    === [ForLater why]
                others parkedState.pending === others state.pending
                answeredState <-
                    evalEither
                        ( replay
                            g
                            (logOf (parkedLog <> pure (Answered qid reply (deliver state.start.principal))))
                        )
                ( [p | p <- answeredState.pending, p.asking.question.qid == qid]
                    , heldAnswer answeredState qid
                    )
                    === ([], Just reply)
                others answeredState.pending === others state.pending

        it "a_question_in_triage_is_refused_a_park_as_it_is_an_answer" . hedgehog $ do
            (state, logged) <- forAll genAskLog
            let inTriage =
                    [ p.asking.question.qid
                    | p <- state.pending
                    , p.waits == ForTriage
                    , isNothing state.stopped
                    ]
            qid <- if null inTriage then discard else forAll (Gen.element inTriage)
            why <- forAll genOneLine
            case replay g (logOf (logged <> pure (QuestionParked qid why))) of
                Left (NotForwarded refused) -> refused === qid
                parkedInTriage -> annotateShow parkedInTriage >> failure

        it "an_answer_to_a_question_never_asked_is_refused" . hedgehog $ do
            (state, logged) <- forAll genAskLog
            let unasked = QId run 1000
            case replay g (logOf (logged <> pure (Answered unasked (Chose "yes") TheUser))) of
                Left (NotPending qid) -> qid === unasked
                Left (Barred _ (AfterStop _)) -> state.stopped /== Nothing
                refused -> annotateShow refused >> failure

    describe "a void" $ do
        it "a_void_replays_as_the_line_never_logged" . hedgehog $ do
            events <- forAll (genAccepted >>= retiering)
            let logged = logOf (started :| events)
                lastSeq = fromIntegral (length events)
                retiered = [item | Retiered item _ <- events]
            -- The last line, logged in error just now, is the void a run makes most.
            target <-
                forAll
                    ( Gen.frequency
                        ( [(1, pure lastSeq), (4, Gen.integral (Range.linear 0 lastSeq))]
                            <> [(2, Gen.element items) | Just items <- [nonEmpty retiered]]
                        )
                    )
            state <- evalEither (replay g logged)
            let kept = NonEmpty.filter ((/= target) . (.seq)) logged
                -- The line that breaks is the last of the shortest prefix that does not replay.
                brokenAt =
                    [ BreaksAt (NonEmpty.last prefix).seq refusal
                    | Just prefix <- map NonEmpty.nonEmpty (inits kept)
                    , Left refusal <- [replay g prefix]
                    ]
            without <- case NonEmpty.nonEmpty kept of
                Just whole | target /= 0 -> case (replay g whole, brokenAt) of
                    (Right after, _) -> pure (Right after)
                    (Left _, broke : _) -> pure (Left broke)
                    (Left refusal, []) -> annotateShow refusal >> failure
                _ -> pure (Left StartGone)
            let voided =
                    appendTo g state logged (line (lastSeq + 1) (Voided target "logged in error"))
            cover 5 "the log without it replays" (isRight without)
            cover 5 "the log without it does not" (not (isRight without))
            cover 5 "it voids a retiered item" (target `elem` retiered)
            (unseenIn <$> voided)
                === either (Left . VoidBreaks target) (Right . Appended . unseen) without
        it "refuses a seq no line the run replays has: none, a voided one, a void" $ do
            let logged = line 0 started :| [line 1 (fuelSet Max), line 2 (Voided 1 "set by mistake")]
            state <- either (fail . show) pure (replay g logged)
            [appendTo g state logged (line 3 (Voided n "why")) | n <- [9, 1, 2]]
                `shouldBe` map (Left . NotVoidable) [9, 1, 2]
        it "keeps a voided hook line's id, so the hook fired again logs nothing" $ do
            let hooked = hookLine "ab12" 1 (stepTook ResearchSpawned)
                logged = line 0 started :| [hooked, line 2 (Voided 1 "fired at the wrong run")]
            state <- either (fail . show) pure (replay g logged)
            (Right state.at, append g state hooked {seq = 3})
                `shouldBe` ((.at) <$> replay g (line 0 started :| []), Right AlreadyLogged)

    {- A stop then a reopen at any point a generated run is live: the
    run is frozen as it stood (law Freeze), and goes on as if never stopped. -}
    it "a_stop_then_reopen_leaves_the_run_as_it_was" . hedgehog $ do
        (before, rest) <- liveCut
        stopping <- forAll genStop
        live <- evalEither (replay g (logOf (started :| before)))
        frozen <-
            evalEither (replay g (logOf (started :| before <> [Stopped stopping])))
        reopened <-
            evalEither
                (replay g (logOf (started :| before <> [Stopped stopping, Reopened "fixed"])))
        (unseen frozen) {stopped = Nothing} === unseen live
        unseen reopened === unseen live
        -- The spliced lines shift every later seq, which rounds record: compare where it ends.
        fmap (.at) (replay g (logOf (spliced before stopping rest)))
            === fmap (.at) (replay g (logOf (started :| before <> rest)))

    it "a_log_with_a_stop_and_reopen_is_a_fold" . hedgehog $ do
        (before, rest) <- liveCut
        stopping <- forAll genStop
        let whole = logOf (spliced before stopping rest)
        split <- forAll (Gen.int (Range.linear 1 (length whole)))
        let (start, after) = NonEmpty.splitAt split whole
        firstPart <- evalMaybe (NonEmpty.nonEmpty start)
        (replay g firstPart >>= \state -> fold g state after) === replay g whole

    it "while_stopped_no_event_the_run_takes_moves_it" . hedgehog $ do
        (before, _) <- liveCut
        let walked = before <> [Stopped (Stop Blocked "why")]
        state <- evalEither (replay g (logOf (started :| walked)))
        event <- forAll genEvent
        case append g state (line (fromIntegral (length walked) + 1) event) of
            Right (Appended after) -> after.at === state.at
            Right AlreadyLogged -> success
            Left _ -> success

    it "state_is_a_fold" . hedgehog $ do
        events <- forAll genAccepted
        split <- forAll (Gen.int (Range.linear 1 (length events + 1)))
        let (before, after) = NonEmpty.splitAt split (logOf (started :| events))
        firstPart <- evalMaybe (NonEmpty.nonEmpty before)
        (replay g firstPart >>= \state -> fold g state after)
            === replay g (logOf (started :| events))

    it "refuses a log whose first line is not started" $
        replay g (logOf (stepTook ResearchSpawned :| [])) `shouldBe` Left NotStarted

    it "refuses an event with no edge where the run is" $
        replay g (logOf (started :| fuelSet Balanced : [stepTook (ReviewClean sha)]))
            `shouldBe` Left (NoEdge (At gatherPlace) (outcomeEvent (outcome (ReviewClean sha))))

    it "sets the run's Fuel at its root's Fuel step, then gathers" $
        (\state -> (fuelOf state, state.at))
            <$> replay g (logOf (started :| [fuelSet Low]))
            `shouldBe` Right (Low, At gatherPlace)

    it "refuses a Fuel anywhere but a Fuel step, as any event with no edge there" $
        [ replay
            flow
            ( logOf
                (started :| [fuelSet Max, Overridden (placeName place) "moved", fuelSet Low])
            )
        | flow <- [g, tenXGraph]
        , place <- Set.toList (places flow)
        , placeName place /= stepName Fuel
        ]
            `shouldSatisfy` all
                ( either
                    ( \case
                        NoEdge _ event -> event == outcomeEvent (outcome (LevelSet Low))
                        _ -> False
                    )
                    (const False)
                )

    it "takes no event after a stop" $
        replay
            g
            (logOf (started :| fuelSet Balanced : [Stopped stop, stepTook ResearchSpawned]))
            `shouldBe` Left (Barred run (AfterStop stop))

    it "logs a refusal after a stop" $
        (.refused)
            <$> replay g (logOf (started :| fuelSet Balanced : [Stopped stop, Refused note]))
            `shouldBe` Right (Just note)

    it "goes on where it stopped after a reopen" $
        (.at)
            <$> replay
                g
                ( logOf
                    ( started :| fuelSet Balanced
                        : [Stopped stop, Reopened "fixed", stepTook ResearchSpawned]
                    )
                )
            `shouldBe` (.at)
                <$> replay g (logOf (started :| [fuelSet Balanced, stepTook ResearchSpawned]))

    it "refuses a reopen of a run that did not stop" $
        replay g (logOf (started :| [fuelSet Balanced, Reopened "why"]))
            `shouldBe` Left (Barred run NotStopped)

    it "refuses a second stop, naming the first" $
        replay
            g
            ( logOf
                (started :| fuelSet Balanced : [Stopped stop, Stopped (Stop Failed "again")])
            )
            `shouldBe` Left (Barred run (AfterStop stop))

    it "takes an answer coming down after a stop, the run still stopped" $
        (\state -> (state.pending, state.stopped))
            <$> replay
                g
                ( logOf
                    ( started :| fuelSet Balanced
                        : [ Asked
                                ( Asking
                                    (Question asked Design (oneLine "a question"))
                                    (StateName "implement")
                                    Itself
                                )
                                mempty
                          , Forwarded asked TheUser
                          , Stopped stop
                          , Answered asked (Chose "yes") TheUser
                          ]
                    )
                )
            `shouldBe` Right ([], Just stop)

    it "takes no stop, override or reopen after the run finished" $
        map
            afterFinish
            [Stopped stop, Overridden (StateName "gather") "back", Reopened "why"]
            `shouldBe` replicate 3 (Left (Barred run AfterFinish))

    it "logs a note after the run finished, still at out" $
        (.at) <$> afterFinish (Noted "outcome" "shipped" mempty Useful)
            `shouldBe` Right Out

    it "logs a session's start and its restart after the run finished, still at out" $
        map
            (fmap (.at) . afterFinish)
            [ SessionStarted (Session (Harness "claude-code") Nothing Nothing ByInit Nothing)
            , Restarted
            ]
            `shouldBe` replicate 2 (Right Out)

    it "keeps a span's end after the run finished, closing the span" $
        (\state -> (state.at, state.workers))
            <$> replay
                g
                ( logOf
                    ( started :| fuelSet Balanced
                        : spanOf "review-lead"
                        : happyPath
                            <> [SpanEnded (SpanId 2) (NoHandback Nothing) unreported Nothing]
                    )
                )
            `shouldBe` Right (Out, [])

    it "keeps a span's start and end after a stop, the run still stopped" $
        (\state -> (state.stopped, state.workers))
            <$> replay
                g
                ( logOf
                    ( started :| fuelSet Balanced
                        : [ Stopped stop
                          , spanOf "fixer"
                          , SpanEnded (SpanId 3) (NoHandback Nothing) unreported Nothing
                          ]
                    )
                )
            `shouldBe` Right (Just stop, [])

    it "warns of a refusal until the next event" $
        (.refused)
            <$> replay
                g
                ( logOf
                    ( started :| fuelSet Balanced
                        : [Refused note, Took mempty (pickOf "gather" "research")]
                    )
                )
            `shouldBe` Right Nothing

    it "refuses a line of another run" $
        replay
            g
            (line 0 started :| [ofRun (runId "other") (line 1 (stepTook ResearchSpawned))])
            `shouldBe` Left (OtherRun (runId "other"))

    it "overrides to a named state" $
        atName
            <$> replay
                g
                (logOf (started :| fuelSet Balanced : [Overridden (StateName "fix") "why"]))
            `shouldBe` Right (Just (StateName "fix"))

    it "refuses an override to a state the flow does not have" $
        replay
            g
            (logOf (started :| fuelSet Balanced : [Overridden (StateName "nowhere") "why"]))
            `shouldBe` Left (NoSingleState (StateName "nowhere"))

    questions
    userFacts
  where
    note = Note (RefusalCode "no_edge") "no edge" "state next"
    stop = Stop Blocked "why"
    asked = QId run 1
    {- A generated run cut where it is still live, the events before and
    after: it is over only after its last event, so the cut stops short of it. -}
    liveCut :: PropertyT IO ([Event], [Event])
    liveCut = do
        events <- forAll genAccepted
        cut <- forAll (Gen.int (Range.linear 0 (max 0 (length events - 1))))
        pure (splitAt cut events)
    spliced before stopping rest =
        started :| before <> [Stopped stopping, Reopened "fixed"] <> rest
    {- A note or an artifact and its retier, spliced into a generated run at
    any two points in order: 'genAccepted' holds no seq reference, so every
    other line replays unchanged. A log with none stays possible. -}
    retiering :: [Event] -> Gen [Event]
    retiering events = Gen.frequency [(1, pure events), (3, retierSpliced events)]
    retierSpliced events = do
        i <- Gen.int (Range.linear 0 (length events))
        j <- Gen.int (Range.linear i (length events))
        item <-
            Gen.element
                [ Noted "traps" "cold cache" mempty Core
                , ArtifactLogged
                    (Registry.Url Registry.Doc (uri "https://example.com/d"))
                    Nothing
                    Nothing
                    mempty
                    Useful
                ]
        tier <- Gen.enumBounded
        let (before, rest) = splitAt i events
            (between, after) = splitAt (j - i) rest
        -- The first line, @started@, is seq 0: the item lands at seq i + 1.
        pure
            ( before
                <> [item]
                <> between
                <> [Retiered (fromIntegral i + 1) tier]
                <> after
            )
    -- The event, logged once the run walked its happy path to out.
    afterFinish event =
        replay g (logOf ((started :| fuelSet Balanced : happyPath) <> pure event))
    spanOf role =
        SpanStarted
            ( SpanStart
                (AgentRole role)
                (AgentRole role)
                (Harness "claude-code")
                "do it"
                Nothing
                Nothing
                Nothing
                NoRepo
            )

-- | The engineer's gather, past its Fuel step.
gatherPlace :: Place
gatherPlace = Set.findMin (Set.filter ((== StateName "gather") . placeName) (places g))

ofRun :: RunId -> Envelope -> Envelope
ofRun other (Envelope source n ts _ sha' session event) = Envelope source n ts other sha' session event

-- | From the start to the first review.
toReview :: [Event]
toReview = take 23 happyPath

-- | From the start to the first CI result.
toCi :: [Event]
toCi =
    take 23 happyPath
        <> map
            (Took mempty)
            [ outcome (ReviewClean sha)
            , outcome (DescribeDone sha)
            , outcome (VisualDone sha)
            , outcome (SimplifyPrDone sha)
            ]

-- | Fix rounds that pick these rows, as 'pickRounds'.
reviewRounds :: [[Text]] -> [Event]
reviewRounds = pickRounds . map (\rows -> Picks (Set.fromList (map Label rows)) Map.empty)

-- | A review with rows, then a round per pick, fixed and re-reviewed before the next; the last ends at its pick.
pickRounds :: [Picks] -> [Event]
pickRounds = \case
    [] -> []
    picks ->
        stepTook (ReviewRows sha)
            : intercalate
                [stepTook (FixDone commit), stepTook (ReReviewRows sha)]
                [[stepTook (PickLoop p)] | p <- picks]

-- | The state the run is at, by its name.
nameAt :: RunState -> Maybe Text
nameAt state = case state.at of
    At place -> Just (stateNameText (placeName place))
    Out -> Nothing
    Graph.Exit -> Nothing

-- | Refused as a spend past the named meter's cap, which allows this many at the run's Fuel.
outOf :: Text -> Natural -> Either Fold.Refusal a -> Bool
outOf meter most = \case
    Left (OutOfBudget cap n) -> someMeterName cap.meter == meter && n == most
    _ -> False

{- | Any Fuel, then a walk to the end, sometimes with an event from anywhere
in the flow. The walk takes no skip its Fuel never makes, which the fold
refuses: a walk's shortest way on is a skip, so most walks would be refused.
The level is set first, in place of the walk's own Fuel step; an await's
edges take no event, and each researcher hands back at once.
-}
genCandidate :: Gen [Event]
genCandidate = do
    fuel <- Gen.enumBounded
    walk <-
        filter (`Set.notMember` unwalked)
            <$> genWalk
                g
                    { edges =
                        Map.filterWithKey (\(from, event) _ -> fuelTakes fuel from.name event) g.edges
                    }
    noise <- Gen.element (Set.toList outcomeNames)
    at <- Gen.int (Range.linear 0 (length walk))
    names <- Gen.element [walk, take at walk <> [noise] <> drop at walk]
    events <- concat <$> traverse took names
    pure (fuelSet fuel : concatMap handedBackAtOnce events)
  where
    -- Every level's Fuel step takes one edge name: the level is the outcome's data.
    unwalked = Set.insert (outcomeEvent (outcome (LevelSet Balanced))) awaitNames
    -- A child review run's spawn is its init, which hands back at once.
    took name
        | Set.member name childSpawns =
            pure
                [ Spawned reviewChild
                , HandedBack reviewChild.run Nothing (Finished (oneLine "READY") Routine)
                ]
        | otherwise =
            let (scope, bare) = unqualify (stateNameText name.step)
             in pure . Took scope <$> outcomeOf (EventName (StateName bare) name.outcome)
    reviewChild = Child (runId "c1") Untasked "c1"
    awaitNames =
        Set.fromList
            [name | ((from, name), _) <- Map.toList g.edges, isJust (unrecorded g from)]
    handedBackAtOnce event = case event of
        Took _ spawned
            | outcomeEvent spawned == outcomeEvent (outcome ResearchSpawned) ->
                [event, stepTook ResearchHandedBack]
        _ -> [event]

{- | The events a path walks: each outcome but a researcher's hand-back,
and a child run's init as its fork's spawn.
-}
pathOf :: Event -> [EventName]
pathOf = \case
    Took scope took | not (handsBack took) -> [tookEvent scope took]
    Spawned _ -> Set.toList childSpawns
    _ -> []

-- | The engineer's forks of child runs, by their spawn: its review's.
childSpawns :: Set EventName
childSpawns =
    Set.fromList
        [ name
        | ((from, name), _) <- Map.toList g.edges
        , isJust (childFork g from)
        , name.outcome == spawnedOutcome
        ]

-- | A researcher's hand-back: it closes its fork wherever the run is, by no edge, so a path leaves it out.
handsBack :: AnyOutcome -> Bool
handsBack took = outcomeEvent took == outcomeEvent (outcome ResearchHandedBack)

{- | The gather's choice: researchers spawned in the background and
questions asked, as the agent picks; neither budget spends the other,
@extend@ grants both again, each entry into the choice starts both afresh,
and @enough@ waits at the researchers' await for every one to hand back,
then merges their notes.
-}
gatherBudgets :: Spec
gatherBudgets = describe "the gather's choice" $ do
    it "asks 20 questions at Balanced, spending no researcher" $
        replay g (logged Balanced (spawns 5 <> asks 1 20))
            `shouldSatisfy` isRight

    it "refuses the question past Balanced's 60" $
        replay g (logged Balanced (asks 1 61))
            `shouldSatisfy` outOf "Interview questions" 60

    it "takes a Stuck question past the questions, as asking whether to go on" $
        replay
            g
            ( logged
                Balanced
                (interviewed ([askAt i Fact | i <- [1 .. 60]] <> [askAt 61 Ask.Stuck]))
            )
            `shouldSatisfy` isRight

    it
        "refuses the interview's pick once its questions are used up, as the advice offers it no more"
        $ replay g (logged Balanced (asks 1 60 <> interviewed []))
            `shouldSatisfy` outOf "Interview questions" 60

    it "counts no question asked off the gather" $
        replay
            g
            ( logged
                Balanced
                (toPlan <> [askAt i Fact | i <- [1 .. 61]])
            )
            `shouldSatisfy` isRight

    for_ [(Low, 1), (Balanced, 10)] $ \(fuel, allowed) ->
        it
            ( "spawns "
                <> show allowed
                <> " researchers at "
                <> show fuel
                <> " and refuses the next"
            )
            $ do
                replay g (logged fuel (spawns allowed))
                    `shouldSatisfy` isRight
                replay g (logged fuel (spawns (allowed + 1)))
                    `shouldSatisfy` outOf "Researchers" (fromIntegral allowed)

    it
        "spawns a researcher per group of the plan at Max, as many as the agent counts"
        $ replay g (logged Max (spawns 12)) `shouldSatisfy` isRight

    it "takes hand-backs in any order between questions, then leaves by enough" $
        atName
            <$> replay
                g
                ( logged
                    Balanced
                    ( spawns 2
                        <> asks 1 2
                        <> [handedBack]
                        <> spawns 1
                        <> asks 3 1
                        <> [handedBack, handedBack]
                        <> toPlan
                    )
                )
            `shouldBe` Right (Just (StateName "plan"))

    it
        "takes a researcher's hand-back while the interview asks, as the researcher runs in the background"
        $ atName
            <$> replay
                g
                ( logged
                    Balanced
                    (spawns 1 <> [pickInterview, askAt 1 Fact, handedBack, askAt 2 Fact])
                )
            `shouldBe` Right (Just (StateName "interview"))

    it
        "waits at the researchers' await after enough while one is open, then merges the notes once it hands back"
        $ do
            let waiting = spawns 2 <> [handedBack, pickEnough]
            map
                (fmap atName . replay g . logged Balanced)
                [waiting, waiting <> [handedBack], waiting <> [handedBack, notesDone]]
                `shouldBe` map (Right . Just . StateName) ["gather/researchers", "gather/notes", "derisk"]

    it "refuses the notes while a researcher is open" $
        replay
            g
            (logged Balanced (spawns 2 <> [handedBack, pickEnough, notesDone]))
            `shouldSatisfy` \case
                Left _ -> True
                Right _ -> False

    it
        "reaches the same await, rounds and ledgers in whatever order the researchers hand back"
        . hedgehog
        $ do
            n <- forAll (Gen.int (Range.linear 1 5))
            early <- forAll (Gen.int (Range.linear 0 n))
            interleaved <- forAll (genHandBacks n early 0)
            let gathered events =
                    (\state -> (state.at, problems state, state.meters))
                        <$> replay g (logged Balanced events)
            annotate (show interleaved)
            gathered (interleaved <> [pickEnough] <> replicate (n - early) handedBack)
                === gathered (spawns n <> [pickEnough] <> replicate n handedBack)

    it
        "takes a researcher's hand-back before its span starts, which closes nothing: its span's end does"
        $ do
            let early = spawnedIn "gather" <> [stepTook ResearchHandedBack, bind, pickEnough]
            map
                (fmap atName . replay g . logged Balanced)
                [early, early <> [handedBack]]
                `shouldBe` map (Right . Just . StateName) ["gather/researchers", "gather/notes"]

    it
        "completes the researchers' await iff every researcher it waits on returned, whatever the order of other roles' events"
        . hedgehog
        $ do
            n <- forAll (Gen.int (Range.linear 1 4))
            others <-
                forAll
                    ( Gen.list
                        (Range.linear 0 4)
                        (Gen.element [AgentRole "implementer", AgentRole "fixer", AgentRole "refactorer"])
                    )
            let opened = spawns n <> map spanStart others
                -- Each span by the seq of its start: 0 is the run's start, 1 its Fuel.
                spans = [(at, start.role) | (at, SpanStarted start) <- zip [2 ..] opened]
            after <-
                forAll
                    ( merged
                        ( [ [SpanEnded (SpanId at) (NoHandback Nothing) unreported Nothing]
                          | (at, _) <- spans
                          ]
                            <> [[stepTook ResearchHandedBack] | _ <- [1 .. n]]
                        )
                    )
            for_ (inits after) $ \prefix -> do
                state <-
                    evalEither
                        ( replay
                            g
                            ( logged
                                Balanced
                                (opened <> [pickEnough] <> prefix)
                            )
                        )
                let open =
                        n
                            - length
                                [ ()
                                | SpanEnded ended _ _ _ <- prefix
                                , (at, role) <- spans
                                , SpanId at == ended
                                , role == researcher
                                ]
                atName state
                    === Just (StateName (if open > 0 then "gather/researchers" else "gather/notes"))

    it "takes a researcher's hand-back anywhere, closing nothing" $
        atName
            <$> replay
                g
                ( logged
                    Balanced
                    ( spawns 1
                        <> [stepTook ResearchHandedBack, stepTook ResearchHandedBack, pickEnough]
                    )
                )
            `shouldBe` Right (Just (StateName "gather/researchers"))

    it
        "grants another 10 researchers and 60 questions after extend, keeping the open ones"
        $ do
            let extended = spent <> [Extended "the user goes on"] <> asks 61 60 <> spawns 10
            replay
                g
                (logged Balanced (extended <> interviewed [askAt 121 Fact]))
                `shouldSatisfy` outOf "Interview questions" 60
            replay g (logged Balanced (extended <> spawns 1))
                `shouldSatisfy` outOf "Researchers" 10
            atName
                <$> replay
                    g
                    (logged Balanced (extended <> replicate 19 handedBack <> [pickEnough]))
                `shouldBe` Right (Just (StateName "gather/researchers"))
            atName
                <$> replay
                    g
                    ( logged
                        Balanced
                        (extended <> replicate 20 handedBack <> toPlan)
                    )
                `shouldBe` Right (Just (StateName "plan"))

    describe "at derisk, after the gather spent all of Balanced's" $ do
        let derisked events =
                logged
                    Balanced
                    (spent <> replicate 10 handedBack <> enoughIn "gather" <> events)
            deriskSpawns n =
                concat
                    ( replicate
                        n
                        [ Took mempty (pickOf "derisk" "research")
                        , tookIn (scopePath "derisk") DeriskResearchSpawned
                        , bind
                        ]
                    )
            deriskAsks n =
                Took mempty (pickOf "derisk" "interview")
                    : [ Asked
                            ( Asking
                                (Question (QId run i) Fact (oneLine "a question"))
                                (StateName "derisk_interview")
                                Itself
                            )
                            mempty
                      | i <- [61 .. 60 + n]
                      ]
        it
            "spawns half the gather's 10 researchers and asks half the plan's 20 questions, counted from zero"
            $ replay g (derisked (deriskSpawns 5 <> deriskAsks 10)) `shouldSatisfy` isRight
        it "refuses the 6th researcher" $
            replay g (derisked (deriskSpawns 6))
                `shouldSatisfy` outOf "Derisk researchers" 5
        it "refuses the 11th question" $
            replay g (derisked (deriskAsks 11)) `shouldSatisfy` outOf "Derisk questions" 10

    it
        "starts both budgets afresh when the run gathers again after an adjusted plan"
        $ do
            let adjusted =
                    spent
                        <> replicate 10 handedBack
                        <> toPlan
                        <> [stepTook (PlanDone "p")]
                        <> map (Took mempty) refined
                        <> [stepTook ConfirmAdjusted, stepTook (AdjustDone (corrected "fewer files"))]
            replay
                g
                (logged Balanced (adjusted <> asks 61 60 <> spawns 10))
                `shouldSatisfy` isRight

    it
        "keeps each gap recorded with its line's seq, oldest first, and stays where it is"
        $ do
            let at = fuelSet Balanced : take 9 happyPath
            fmap
                (\state -> (state.at, state.gaps))
                ( replay
                    g
                    (logOf (started :| at <> [Gapped (bareGap "one"), Gapped (bareGap "two")]))
                )
                `shouldBe` fmap
                    ( \state ->
                        ( state.at
                        , [(11, Tracked (bareGap "one") Gap.Open), (12, Tracked (bareGap "two") Gap.Open)]
                        )
                    )
                    (replay g (logOf (started :| at)))

    it "refuses extend outside the gather" $
        replay
            g
            (logged Balanced (take 16 happyPath <> [Extended "why"]))
            `shouldBe` Left NothingToExtend
  where
    -- Each spawn starts its span next, as the spawn hook logs it: its entry in the ledger.
    spawns n = concat (replicate n (spawnedIn "gather" <> [bind]))
    bind = spanStart researcher
    spanStart role =
        SpanStarted
            ( SpanStart
                role
                role
                (Harness "claude-code")
                "research"
                Nothing
                Nothing
                Nothing
                NoRepo
            )
    {- A researcher's return ends its span: the oldest of its role, as a
    hand-back by hand names no agent id ('returnOf'). Its span is known only
    once the lines are numbered, so it names seq 0, the run's start, which
    no span has, and 'logged' names the span.
    -}
    handedBack = SpanEnded (SpanId 0) (NoHandback Nothing) unreported Nothing
    -- The run's lines after its Fuel, each return ending the oldest researcher span open.
    logged fuel events = logOf (started :| fuelSet fuel : returned [] 2 events)
    returned :: [Natural] -> Natural -> [Event] -> [Event]
    returned open n = \case
        [] -> []
        event : rest -> case event of
            SpanStarted start
                | start.role == researcher -> event : returned (open <> [n]) (n + 1) rest
            SpanEnded (SpanId 0) ending usage head'
                | oldest : others <- open ->
                    SpanEnded (SpanId oldest) ending usage head' : returned others (n + 1) rest
            SpanEnded (SpanId ended) _ _ _ -> event : returned (filter (/= ended) open) (n + 1) rest
            _ -> event : returned open (n + 1) rest
    researcher = AgentRole "researcher"
    pickInterview = Took mempty (pickOf "gather" "interview")
    pickEnough = Took mempty (pickOf "gather" "enough")
    notesDone = tookIn (scopePath "gather") NotesDone
    -- Balanced's researchers and questions, all used.
    spent = spawns 10 <> asks 1 60
    asks from n = interviewed [askAt i Fact | i <- [from .. from + n - 1]]
    askAt n kind =
        Asked
            ( Asking
                (Question (QId run n) kind (oneLine "a question"))
                (StateName "interview")
                Itself
            )
            mempty
    -- The lanes' events merged in any order, each lane's in its own.
    merged :: [[Event]] -> Gen [Event]
    merged lanes = case filter (not . null) lanes of
        [] -> pure []
        open -> do
            i <- Gen.int (Range.constant 0 (length open - 1))
            case splitAt i open of
                (before, (next : rest) : after) -> (next :) <$> merged (before <> (rest : after))
                _ -> pure []
    -- These spawns and hand-backs in any order a run may record them: a hand-back only while one is open.
    genHandBacks :: Int -> Int -> Int -> Gen [Event]
    genHandBacks toSpawn toHandBack open = case (toSpawn > 0, toHandBack > 0 && open > 0) of
        (False, False) -> pure []
        (True, False) -> spawned
        (False, True) -> handed
        (True, True) -> Gen.choice [spawned, handed]
      where
        spawned =
            ((spawnedIn "gather" <> [bind]) <>)
                <$> genHandBacks (toSpawn - 1) toHandBack (open + 1)
        handed = (handedBack :) <$> genHandBacks toSpawn (toHandBack - 1) (open - 1)

-- | The interview picked at the gather, these questions asked at it, then back at the pick.
interviewed :: [Event] -> [Event]
interviewed asked =
    Took mempty (pickOf "gather" "interview") : asked <> [stepTook InterviewAsked]

{- | The architect's run: one discussion, the agent's pick each round, a
design finalized and delivered at any point, any number of times; @enough@
ends it, with or without a ticket.
-}
architectRun :: Spec
architectRun = describe "the architect's run" $ do
    it
        "finalizes and writes the ticket before any research or question, and ends on enough with its url"
        $ (\state -> (state.at, state.ticket))
            <$> architect (ticketWritten <> enoughIn "architect")
            `shouldBe` Right (Out, Just ticketUrl)

    it "edits the ticket at a later finalize, keeping the url recorded last" $ do
        let edited = Url "https://github.com/o/r/issues/2"
            discussed = [Took mempty (pickOf "architect" "discuss"), stepTook DiscussAsked]
        (\state -> (nameAt state, state.ticket))
            <$> architect
                ( ticketWritten
                    <> researchedIn "architect"
                    <> discussed
                    <> finalized "design-b.md"
                    <> [Took mempty (pickOf "deliver" "issue"), stepTook (TicketWritten edited)]
                )
            `shouldBe` Right (Just "architect", Just edited)

    it
        "walks finalize through derisk, plan, refine, present and confirm to adopt, then deliver"
        $ map nameAt
            <$> traverse
                architect
                [ [Took mempty (pickOf "architect" "finalize")]
                , take 3 (finalized "design.md")
                , take 10 (finalized "design.md")
                , init (finalized "design.md")
                , finalized "design.md"
                , finalized "design.md" <> [Took mempty (pickOf "deliver" "notes")]
                ]
            `shouldBe` Right
                [ Just "derisk"
                , Just "plan"
                , Just "confirm"
                , Just "adopt"
                , Just "deliver"
                , Just "architect"
                ]

    it
        "meets its own Design question confirmed from confirm to adopt, then asks the user again"
        $ do
            let ownAsks at =
                    Asked
                        (Asking (Question qid Design (oneLine "which store?")) (StateName at) Itself)
                        mempty
                qid = QId run 9
            [ architect (init (finalized "design.md") <> [ownAsks "adopt"])
                    >>= (`forwardRefused` qid)
                , architect (finalized "design.md" <> [ownAsks "deliver"])
                    >>= (`forwardRefused` qid)
                ]
                `shouldBe` [Left (NotAllowed (ConfirmedRules qid Design)), Right ()]

    it
        "ends any number of finalizes as one: its own Design question goes to the user, a forked child's it rules"
        $ hedgehog
        $ do
            rounds <- forAll (Gen.int (Range.linear 1 4))
            let finalizes :: Int -> [Event]
                finalizes n =
                    concat
                        [ finalized ("design-" <> show i <> ".md")
                            <> [Took mempty (pickOf "deliver" "notes")]
                        | i <- [1 .. n]
                        ]
                asks =
                    [ Asked
                        ( Asking
                            (Question (QId run 900) Design (oneLine "own?"))
                            (StateName "architect")
                            Itself
                        )
                        mempty
                    , Asked
                        ( Asking
                            (Question (QId run 901) Design (oneLine "child's?"))
                            (StateName "architect")
                            (ChildRun (runId "c1"))
                        )
                        mempty
                    ]
                forwards n =
                    (\state -> map (forwardRefused state) [QId run 900, QId run 901])
                        <$> architect (spawnedChild <> finalizes n <> asks)
            forwards rounds === forwards 1
            forwards 1
                === Right [Right (), Left (NotAllowed (ConfirmedRules (QId run 901) Design))]

    it "ends on enough with no ticket" $
        (\state -> (state.at, state.ticket))
            <$> architect (researchedIn "architect" <> enoughIn "architect")
            `shouldBe` Right (Out, Nothing)

    it
        "rules on its child's Design question once its prompt is written, and refuses its forward to the user"
        $ do
            let qid = QId run 9
                childAsks =
                    Asked
                        ( Asking
                            (Question qid Design (oneLine "which store?"))
                            (StateName "architect")
                            (ChildRun (runId "c1"))
                        )
                        mempty
                briefed = spawnedChild <> [childAsks]
                ruling =
                    Proposal
                        (oneLine "sqlite")
                        (oneLine "one file")
                        (oneLine "none")
                        Nothing
                        Routine
            let ruled = void (architect (briefed <> [RuledOn qid ruling]))
                forward = architect briefed >>= (`forwardRefused` qid)
            [ruled, forward]
                `shouldBe` [Right (), Left (NotAllowed (ConfirmedRules qid Design))]

    it "gives any number of engineer prompts in one run with no extend" . hedgehog $ do
        n <- forAll (Gen.int (Range.linear 2 5))
        evalEither (architect (spawnedChild <> concat (replicate n givenPrompt)))
            *> success

    it "refuses a second spawned engineer until the user extends" $ do
        ( outOf "Spawned engineers" 1 (architect (spawnedChild <> spawnPrompt))
            , void (architect (spawnedChild <> [Extended "the user goes on"] <> spawnPrompt))
            )
            `shouldBe` (True, Right ())
  where
    spawnedChild = spawnPrompt <> [childSpawned]
    architect events =
        replay
            architectGraph
            ( logOf
                (Started (startOf Architect (ByUser OwnPr)) :| fuelSet Balanced : events)
            )

{- | #527: a task id is used once per run. Breakdowns follow one another
by re-plans, each adding its tasks at the breakdown step.
-}
taskIds :: Spec
taskIds = describe "a run's task ids" $ do
    it "never_refuses_adds_under_ids_no_breakdown_named" . hedgehog $ do
        plans <- forAll genPlans
        evalEither
            ( replay
                tenXGraph
                (logOf (tenXStart :| fuelSet Balanced : foldMap snd (planned plans)))
            )
            *> success

    it "refuses_an_add_under_an_id_an_earlier_breakdown_names" . hedgehog $ do
        plans <- forAll genPlans
        let breakdowns = planned plans
        (held, again) <-
            forAll
                (Gen.element [(n, task) | (n, events) <- breakdowns, TaskAdded _ task <- events])
        replay
            tenXGraph
            ( logOf
                ( tenXStart
                    :| fuelSet Balanced
                    : foldMap snd breakdowns
                        <> [Overridden (StateName "breakdown") "re-plan", TaskAdded 0 again]
                )
            )
            === Left (FanRefused (Task.Taken again.id held))
  where
    tenXStart = Started (startOf TenX (ByUser OwnPr))
    -- One to four breakdowns of one to four tasks each, every id fresh.
    genPlans :: Gen [Int]
    genPlans = Gen.list (Range.linear 1 4) (Gen.int (Range.linear 1 4))
    {- Each breakdown's events beside its seq, that of its first add: the
    start is seq 0 and the Fuel seq 1, then per breakdown its override, its
    adds and its close. -}
    planned :: [Int] -> [(Natural, [Event])]
    planned sizes =
        [ ( fromIntegral (2 + sum (map (+ 2) (take k sizes)) + 1)
          , Overridden (StateName "breakdown") "re-plan"
                : [ TaskAdded 0 (plainTask ("b" <> Text.show k <> "t" <> Text.show i) [])
                  | i <- [1 .. size]
                  ]
                    <> [stepTook (BreakdownDone engineers TasksAdded)]
          )
        | (k, size) <- zip [0 :: Int ..] sizes
        ]

{- | A written plan's way to confirm: its refine passes in order, which Low
alone may skip, on a plan settled without the user too, then its
presentation. An old settled plan's stored skip still folds.
-}
proposeWalk :: Spec
proposeWalk = describe "the propose block" $ do
    for_ [minBound .. maxBound] $ \fuel ->
        it ("walks the refine passes, then present, to confirm at " <> show fuel) $
            atName <$> planned (ByUser OwnPr) fuel refined
                `shouldBe` Right (Just (StateName "confirm"))

    it "takes an adjusted plan to adjust, whose correction gathers again" $
        map
            (fmap atName . replay g . logOf . (started :|) . (fuelSet Balanced :))
            [ toConfirm <> [stepTook ConfirmAdjusted]
            , toConfirm <> adjustedOnce
            ]
            `shouldBe` [Right (Just (StateName "adjust")), Right (Just (StateName "gather"))]

    it "takes questions back to present, then confirm again" $
        map
            (fmap atName . replay g . logOf . (started :|) . (fuelSet Balanced :))
            [ toConfirm <> [stepTook ConfirmQuestions]
            , toConfirm <> [stepTook ConfirmQuestions, stepTook PresentDone]
            ]
            `shouldBe` [Right (Just (StateName "present")), Right (Just (StateName "confirm"))]

    it
        "refuses an 11th adjusted plan's correction at Balanced: ten plan rounds, then a stop"
        $ ( atName <$> afterTenAdjusts []
          , outOf "Plan rounds" 10 (afterTenAdjusts adjustedOnce)
          )
            `shouldBe` (Right (Just (StateName "confirm")), True)

    it
        "refuses a 21st question at Balanced until extended, which leaves Plan rounds alone"
        $ do
            let questioned n = concat (replicate n [stepTook ConfirmQuestions, stepTook PresentDone])
                extended = questioned 20 <> [Extended "the user goes on"] <> questioned 20
            ( outOf "Questions" 20 (afterTenAdjusts (questioned 21))
                , atName <$> afterTenAdjusts extended
                , outOf "Plan rounds" 10 (afterTenAdjusts (extended <> adjustedOnce))
                )
                `shouldBe` (True, Right (Just (StateName "confirm")), True)

    it "skips the refine block, straight to present, at Low only" $
        [ atName <$> planned (ByUser OwnPr) fuel [skipOf "refine"]
        | fuel <- [minBound .. maxBound]
        ]
            `shouldBe` [ Right (Just (StateName "present"))
                       , Left (NotSkippable "refine")
                       , Left (NotSkippable "refine")
                       ]

    for_ [minBound .. maxBound] $ \fuel ->
        it
            ( "still folds an old settled plan's stored refine skip, straight to present, at "
                <> show fuel
            )
            $ atName <$> planned settled fuel [skipOf "refine"]
                `shouldBe` Right (Just (StateName "present"))

    it
        "runs a settled plan's refine passes at Balanced, for an architect's and a 10x's child"
        $ [ ( due nothingRead <$> planned principal Balanced []
            , atName <$> planned principal Balanced [runOf "refine"]
            )
          | principal <- [forked, settled]
          ]
            `shouldBe` replicate
                2
                ( Right (Just (Took mempty (runOf "refine")))
                , Right (Just (StateName "simplify_plan"))
                )

    it "refuses a new refine skip of a settled plan above Low, and takes it at Low" $
        [ planned settled fuel [] >>= \state -> skipRefused state 9 (Took mempty (skipOf "refine"))
        | fuel <- [minBound .. maxBound]
        ]
            `shouldBe` [Right (), Left (NotSkippable "refine"), Left (NotSkippable "refine")]
  where
    toConfirm = take 14 happyPath
    -- The engineer's run at its 11th confirm, ten plans adjusted, then these events.
    afterTenAdjusts events =
        replay
            g
            ( logOf
                ( started
                    :| fuelSet Balanced
                    : concat (replicate 10 (toConfirm <> adjustedOnce)) <> toConfirm <> events
                )
            )
    adjustedOnce = [stepTook ConfirmAdjusted, stepTook (AdjustDone (corrected "fewer files"))]
    settled =
        ByRole (Parent (runId "p1") (InFan (Tasked (TaskId "t1")))) OwnPr ParentDecided
    -- An architect's forked engineer: untasked, its plan always decided by its parent.
    forked = ByRole (Parent (runId "p1") (InFan Untasked)) OwnPr ParentDecided
    -- The engineer's run past its plan's done, then these outcomes.
    planned principal fuel outcomes =
        replay
            g
            ( logOf
                ( Started (startOf Engineer principal) :| fuelSet fuel
                    : take 8 happyPath <> map (Took mempty) outcomes
                )
            )

{- | The 10x's rounds: a round task keeps its PR open, the merge ends the run
or loops back to gather for the next round, with fresh budgets.
-}
tenXRounds :: Spec
tenXRounds = describe "the 10x's rounds" $ do
    it
        "keeps an engineer's child run in the ledger while it runs or asks up, until it hands back its end"
        $ do
            let asking = HandedBack (runId "c1") Nothing (AsksUp (QId run 1))
                ledgerAfter events =
                    ledger
                        tenXGraph
                        (tenXAt (plainTask "t1" [] :| []) (Spawned (childOf "c1" "t1") : events))
            map
                ledgerAfter
                [ []
                , [asking]
                , [HandedBack (runId "c1") Nothing (Finished (oneLine "READY") Routine)]
                ]
                `shouldBe` [ [Open (RunChild (runId "c1")) (AgentRole "engineer")]
                           , [Open (RunChild (runId "c1")) (AgentRole "engineer")]
                           , []
                           ]

    for_ [minBound .. maxBound] $ \fuel ->
        it ("lets a round on an existing PR skip ready at " <> show fuel) $
            (.at) <$> engineerRun (ByRole parent (RoundOn pr) ChildConfirms) fuel
                `shouldBe` Right Out

    for_ [Balanced, Max] $ \fuel ->
        it ("refuses an ordinary task's skip of ready at " <> show fuel) $
            engineerRun (ByRole parent OwnPr ChildConfirms) fuel
                `shouldBe` Left (NotSkippable "ready")

    it "triages the run's gaps once its tasks merged by merge done" $
        atName
            <$> tenXRun
                (settled (plainTask "t1" []) (Merged pr) <> [stepTook (MergeDone engineers pr)])
            `shouldBe` Right (Just (StateName "gaps"))

    it "ends a run whose tasks merged by merge done, then gaps done" $
        (.at)
            <$> tenXRun
                ( settled (plainTask "t1" []) (Merged pr)
                    <> [stepTook (MergeDone engineers pr), stepTook GapsDone]
                )
            `shouldBe` Right Out

    it "ends a run whose tasks are only kept by merge done, then gaps done" $
        (.at)
            <$> tenXRun
                (settled onPr (Kept pr) <> [stepTook (MergeDone engineers pr), stepTook GapsDone])
            `shouldBe` Right Out

    it "goes back to gather at a fresh round by next_round" $
        fmap (\state -> (atName state, Map.map length state.rounds)) (tenXRun round1)
            `shouldBe` Right
                ( Just (StateName "gather")
                , Map.fromList [("gather", 1), ("plan", 1), ("round", 2)]
                )

    it "confirms a round's plan, and plans anew at the next round" $
        map (fmap (.agreed) . tenXRun) [toRound1Engineers, round1]
            `shouldBe` [Right PlanAgreed, Right NothingAgreed]

    it
        "rules on a child's Stuck question once the round's plan is confirmed, its retry spent, and refuses its forward to the user"
        $ do
            let stopped c = HandedBack (runId c) Nothing (Ended (Stop Blocked "no access"))
                -- Past the interview's questions 1 to 60.
                stuckOn n = Question (QId run n) Ask.Stuck (oneLine "retry?")
                askedBy c question = Asked (Asking question (StateName "engineers") (ChildRun (runId c))) mempty
                retry =
                    Proposal
                        (oneLine "retry")
                        (oneLine "a hint")
                        (oneLine "a child")
                        Nothing
                        Routine
                spentRetry =
                    toRound1Engineers
                        <> [ Spawned (childOf "c1" "t1")
                           , stopped "c1"
                           , askedBy "c1" (stuckOn 101)
                           , RuledOn (QId run 101) retry
                           , Spawned (childOf "c2" "t1")
                           , stopped "c2"
                           , askedBy "c2" (stuckOn 102)
                           ]
            let ruled = void (tenXRun (spentRetry <> [RuledOn (QId run 102) retry]))
                forward = tenXRun spentRetry >>= (`forwardRefused` QId run 102)
            [ruled, forward]
                `shouldBe` [Right (), Left (NotAllowed (ConfirmedRules (QId run 102) Ask.Stuck))]

    it "starts both gather budgets afresh in the next round" $ do
        let spentAgain = round1 <> spent 61
        tenXRun spentAgain `shouldSatisfy` isRight
        tenXRun (spentAgain <> interviewed [askAt 121])
            `shouldSatisfy` outOf "Interview questions" 60

    it "spawns the next round's task, added under a fresh id" $
        atName
            <$> tenXRun (round1 <> agreedOn "t1r2" <> [Spawned (childOf "c2" "t1r2")])
            `shouldBe` Right (Just (StateName "engineers"))

    it "refuses the next round's task under the id of the round before's" $
        tenXRun (round1 <> agreedOn "t1")
            `shouldBe` Left (FanRefused (Task.Taken t1 106))

    it "refuses to keep an ordinary task's PR" $
        tenXRun (toEngineers (plainTask "t1" []) <> [TaskMoved (refTo "t1") (Kept pr)])
            `shouldBe` Left (FanRefused (Task.NotARound t1))

    it "refuses to keep a PR other than the round's own" $
        tenXRun
            (toEngineers onPr <> [TaskMoved (refTo "t1") (Kept (Url "https://pr/2"))])
            `shouldBe` Left (FanRefused (Task.NotItsRound t1 pr))

    it "goes back to the fan-out for a task added at the merge, and spawns it" $ do
        let added = settled (plainTask "t1" []) (Merged pr) <> [TaskAdded 1 (plainTask "fix" [])]
        atName <$> tenXRun added `shouldBe` Right (Just (StateName "engineers"))
        atName <$> tenXRun (added <> [Spawned (childOf "c2" "fix")])
            `shouldBe` Right (Just (StateName "engineers"))

    it "refuses a park of a merged task" $
        tenXRun
            ( toEngineers (plainTask "t1" [])
                <> [ Spawned (childOf "c1" "t1")
                   , TaskMoved (refTo "t1") (Merged pr)
                   , TaskMoved (refTo "t1") (Parked "out of scope" Nothing)
                   ]
            )
            `shouldBe` Left (FanRefused (Task.TaskMerged t1 pr))
  where
    pr = Url "https://pr/1"
    t1 = TaskId "t1"
    parent = Parent (runId "p1") (InFan (Tasked t1))
    engineerRun principal fuel =
        replay
            g
            ( logOf
                ( Started (startOf Engineer principal) :| fuelSet fuel
                    : take (length happyPath - 2) happyPath
                        <> [stepTook (ReadySkipped pr), stepTook GapsDone]
                )
            )
    tenXRun events =
        replay
            tenXGraph
            (logOf (Started (startOf TenX (ByUser OwnPr)) :| fuelSet Balanced : events))
    -- A next round agreed on this task, added at its breakdown.
    agreedOn task =
        spawnedIn "gather"
            <> [stepTook ResearchHandedBack]
            <> confirmed
            <> [ TaskAdded 0 (roundTask task "https://pr/1")
               , stepTook (BreakdownDone engineers TasksAdded)
               ]
    planned = confirmed <> [stepTook (BreakdownDone engineers (listedOf (onPr :| [])))]
    confirmed =
        toPlan
            <> [stepTook (PlanDone "p")]
            <> map (Took mempty) refined
            <> [stepTook ConfirmConfirmed]
    onPr = roundTask "t1" "https://pr/1"
    toEngineers task =
        [ Overridden (StateName "breakdown") "the plan is agreed"
        , stepTook (BreakdownDone engineers (listedOf (task :| [])))
        ]
    settled task moved =
        toEngineers task
            <> [ Spawned (childOf "c1" "t1")
               , HandedBack (runId "c1") Nothing (Finished (oneLine "READY") Routine)
               , TaskMoved (refTo "t1") moved
               ]
    -- The first round spends Balanced's 10 researchers and 60 questions, then loops.
    round1 =
        toRound1Engineers
            <> [ Spawned (childOf "c1" "t1")
               , HandedBack (runId "c1") Nothing (Finished (oneLine "READY") Routine)
               , TaskMoved (refTo "t1") (Kept pr)
               , stepTook (MergeNextRound engineers)
               ]
    toRound1Engineers = spent 1 <> [stepTook ResearchHandedBack] <> planned
    -- Balanced's 10 researchers, all but one handed back before the round ends, and 60 questions.
    spent from =
        concat (replicate 10 (spawnedIn "gather"))
            <> replicate 9 (stepTook ResearchHandedBack)
            <> interviewed (map askAt [from .. from + 59])
    askAt n =
        Asked
            ( Asking
                (Question (QId run n) Fact (oneLine "a question"))
                (StateName "interview")
                Itself
            )
            mempty

-- | The ask events, on the engineer flow's graph: they never move the run.
questions :: Spec
questions = describe "questions" $ do
    it
        "keeps a question pending, oldest first, until it is ruled on or its answer comes down"
        $ map (\pending -> (pending.asking.question.qid, pending.waits)) . (.pending)
            <$> replay
                g
                ( logOf
                    ( started :| fuelSet Balanced
                        : [ ask 3 Design
                          , ask 1 Design
                          , ask 2 Pick
                          , ask 4 Design
                          , RuledOn (q 2) proposal
                          , Forwarded (q 1) TheUser
                          , Forwarded (q 4) TheUser
                          , Answered (q 4) yes TheUser
                          ]
                    )
                )
            `shouldBe` Right [(q 3, ForTriage), (q 1, ForAnswer)]

    it "keeps a parked question open, parked and why, until an answer closes it" $ do
        let parkedQ =
                [ ask 1 Design
                , Forwarded (q 1) TheUser
                , QuestionParked (q 1) (oneLine "after the release")
                ]
        map (\pending -> (pending.asking.question.qid, pending.waits)) . (.pending)
            <$> replay g (logOf (started :| fuelSet Balanced : parkedQ))
            `shouldBe` Right [(q 1, ForLater (oneLine "after the release"))]
        (.pending)
            <$> replay
                g
                (logOf (started :| fuelSet Balanced : parkedQ <> [Answered (q 1) yes TheUser]))
            `shouldBe` Right []

    it "refuses a ruling or a forward of a parked question: only its answer is left" $
        map
            ( \closing ->
                replay
                    g
                    ( logOf
                        ( started :| fuelSet Balanced
                            : [ ask 1 Design
                              , Forwarded (q 1) TheUser
                              , QuestionParked (q 1) (oneLine "later")
                              , closing
                              ]
                        )
                    )
            )
            [RuledOn (q 1) proposal, Forwarded (q 1) TheUser]
            `shouldBe` replicate 2 (Left (IsParked (q 1)))

    it "keeps an Other reply apart from a chosen one" $
        map
            ( \reply ->
                fmap (.given) . (.answers)
                    <$> replay
                        g
                        ( logOf
                            ( started :| fuelSet Balanced
                                : [ask 1 Design, Forwarded (q 1) TheUser, Answered (q 1) reply TheUser]
                            )
                        )
            )
            [yes, Other "a new request"]
            `shouldBe` [Right [yes], Right [Other "a new request"]]

    it
        "keeps the run at its step while a question waits, the step named in the log (law Resume)"
        $ ( (.at)
                <$> replay
                    g
                    (logOf (started :| fuelSet Balanced : [ask 1 Design, Forwarded (q 1) TheUser]))
          , map (.asking.step) . (.pending)
                <$> replay g (logOf (started :| fuelSet Balanced : [ask 1 Design]))
          )
            `shouldBe` ( (.at) <$> replay g (logOf (started :| [fuelSet Balanced]))
                       , Right [StateName "implement"]
                       )

    it "keeps every pending question, forwarded or not, at a stop" $
        map (\p -> (p.asking.question.qid, p.waits)) . (.pending)
            <$> replay
                g
                ( logOf
                    ( started :| fuelSet Balanced
                        : [ask 1 Design, Forwarded (q 1) TheUser, ask 2 Pick, Stopped halt]
                    )
                )
            `shouldBe` Right [(q 1, ForAnswer), (q 2, ForTriage)]

    it "refuses a ruling where the run's row forwards" $
        replay
            g
            (logOf (started :| fuelSet Balanced : [ask 1 Design, RuledOn (q 1) proposal]))
            `shouldBe` Left (NotAllowed (MayNotRule (q 1) Role.Lead Design))

    it
        "rules on a question its row forwards once the plan is confirmed, and refuses its forward to the user"
        $ [ void (confirmedAsk [RuledOn (q 1) proposal])
          , confirmedAsk [] >>= (`forwardRefused` q 1)
          ]
            `shouldBe` [Right (), Left (NotAllowed (ConfirmedRules (q 1) Design))]

    it "replays an old log's forward to the user after the plan was confirmed" $
        map (.waits) . (.pending) <$> confirmedAsk [Forwarded (q 1) TheUser]
            `shouldBe` Right [ForAnswer]

    it "still forwards a confirmed child run's question to its parent" $
        map
            (.waits)
            . (.pending)
            <$> replay
                g
                ( logOf
                    ( Started
                        (startOf Engineer (ByRole (Parent (runId "p1") Direct) OwnPr ChildConfirms))
                        :| fuelSet Balanced
                        : toSlice <> [ask 1 Design, Forwarded (q 1) parent]
                    )
                )
            `shouldBe` Right [ForAnswer]

    it
        "refuses a forward of a question the run's row must answer, so no Fact climbs"
        $ replay
            g
            (logOf (started :| fuelSet Balanced : [ask 1 Fact, Forwarded (q 1) TheUser]))
            `shouldBe` Left (NotAllowed (MustAnswer (q 1) Role.Lead Fact))

    it "refuses a ruling on a question retagged Security that names no basis" $
        replay
            g
            ( logOf
                ( Started (startOf TenX (ByUser OwnPr))
                    :| [ask 1 Design, RetaggedSecurity (q 1), RuledOn (q 1) proposal]
                )
            )
            `shouldBe` Left (NotAllowed (NoBasis (q 1)))

    it
        "refuses a ruling whose basis names no line this run logged, and takes another run's line"
        $ map
            ( \basis ->
                void
                    ( replay
                        g
                        ( NonEmpty.appendList
                            asked
                            [line 3 (RuledOn (q 1) (proposal {basis = Just (AnsweredBy basis)}))]
                        )
                    )
            )
            [ Numbered run 1
            , Hashed (Digest "d1")
            , Numbered (runId "p1") 9
            , Numbered run 9
            , Hashed (Digest "00000000deadbeef")
            ]
            `shouldBe` [ Right ()
                       , Right ()
                       , Right ()
                       , Left (UnknownBasis (q 1) (Numbered run 9))
                       , Left (UnknownBasis (q 1) (Hashed (Digest "00000000deadbeef")))
                       ]

    it "refuses a forward to another than whoever started the run" $
        replay
            g
            (logOf (started :| fuelSet Balanced : [ask 1 Design, Forwarded (q 1) parent]))
            `shouldBe` Left (NotAbove (q 1) parent)

    it "refuses an answer to a question the run never forwarded" $
        replay
            g
            (logOf (started :| fuelSet Balanced : [ask 1 Design, Answered (q 1) yes TheUser]))
            `shouldBe` Left (NotForwarded (q 1))

    it "refuses a retag once the question is forwarded" $
        replay
            g
            ( logOf
                ( started :| fuelSet Balanced
                    : [ask 1 Design, Forwarded (q 1) TheUser, RetaggedSecurity (q 1)]
                )
            )
            `shouldBe` Left (AlreadyForwarded (q 1))

    it "refuses an event on a question not pending" $
        replay
            g
            ( logOf
                ( started :| fuelSet Balanced
                    : [ask 1 Pick, RuledOn (q 1) proposal, RuledOn (q 1) proposal]
                )
            )
            `shouldBe` Left (NotPending (q 1))

    it "refuses asking a pending question again" $
        replay g (logOf (started :| fuelSet Balanced : [ask 1 Pick, ask 1 Pick]))
            `shouldBe` Left (AskedTwice (q 1))

    it "refuses asking a ruled question again, so a retried relay is ruled once" $
        replay
            g
            ( logOf
                (started :| fuelSet Balanced : [ask 1 Pick, RuledOn (q 1) proposal, ask 1 Pick])
            )
            `shouldBe` Left (AskedTwice (q 1))

    it "takes an answer it holds again as no news, and refuses another" $ do
        let answered = [ask 1 Design, Forwarded (q 1) TheUser, Answered (q 1) yes TheUser]
        map
            ( \more ->
                (.answers) <$> replay g (logOf (started :| fuelSet Balanced : answered <> more))
            )
            [[], [Answered (q 1) yes TheUser]]
            `shouldBe` replicate
                2
                ( Right
                    [ Fold.Answer
                        (Question (q 1) Design (oneLine "a question"))
                        yes
                        (StateName "implement")
                    ]
                )
        replay
            g
            ( logOf
                (started :| fuelSet Balanced : answered <> [Answered (q 1) (Chose "no") TheUser])
            )
            `shouldBe` Left (AnsweredOtherwise (q 1) yes)

    it "refuses asking an answered question again" $
        replay
            g
            ( logOf
                ( started :| fuelSet Balanced
                    : [ ask 1 Design
                      , Forwarded (q 1) TheUser
                      , Answered (q 1) yes TheUser
                      , ask 1 Design
                      ]
                )
            )
            `shouldBe` Left (AskedTwice (q 1))

    it "every_ruling_is_in_show_and_in_the_handback" . hedgehog $ do
        (state, logged) <- forAll genAskLog
        let events = NonEmpty.toList logged
        let ruled = [(qid, ruling) | RuledOn qid ruling <- events]
            sent = Text.lines (handback "READY ref" state.run [] state.rulings)
        -- About 37% of runs: a 100-test run misses 15% on about 1 seed in 3 million.
        cover 15 "a ruling" (not (null ruled))
        map (\ruling -> (ruling.qid, ruling.proposal)) state.rulings === ruled
        for_ ruled $ \(qid, ruling) ->
            assert
                ( any
                    ( \sentLine ->
                        all
                            (`Text.isInfixOf` sentLine)
                            (qidText qid <> " " : map oneLineText [ruling.answer, ruling.why, ruling.cost])
                    )
                    sent
                )

    it "no_event_retags_security" . hedgehog $ do
        (state, logged) <- forAll genAskLog
        let events = NonEmpty.toList logged
        let security =
                Set.fromList
                    ( [ asking.question.qid | Asked asking _ <- events, asking.question.kind == Security
                      ]
                        <> [qid | RetaggedSecurity qid <- events]
                    )
            kinds =
                [ pending.asking.question.kind
                | pending <- state.pending
                , Set.member pending.asking.question.qid security
                ]
                    <> [ruling.kind | ruling <- state.rulings, Set.member ruling.qid security]
        -- About 10% of runs: a 100-test run misses 1% on about 1 seed in 40,000.
        cover
            1
            "a Security question ruled"
            (any (\ruling -> Set.member ruling.qid security) state.rulings)
        kinds === map (const Security) kinds

    it "every_ask_ends_answered_or_frozen_by_a_stop" . hedgehog $ do
        (asker, rungs) <- forAll genChain
        question <- forAll genQuestion
        rung0 <- evalMaybe (NonEmpty.nonEmpty rungs)
        let first = QId (NonEmpty.head rung0).run 1
        (logs, end) <- climb asker (Question first question.kind question.text) rungs
        -- About 13% of runs: a 100-test run misses 1% on about 1 seed in a million.
        cover 1 "stopped" (end == Halt)
        cover 10 "reached the user" (any (elem TheUser . forwardedTo) logs)
        cover
            10
            "ruled below the user"
            (any (\events -> not (null [qid | RuledOn qid _ <- events])) logs)
        for_ (zip rungs logs) $ \(rung, events) -> do
            state <- evalEither (replay g (runLog rung events))
            -- A stop freezes the question where it stood, for a reopen.
            map (.asking.question.qid) state.pending === case end of
                Answer _ -> []
                Halt -> [first]
            -- An answer that came down, given again, is no news; another is refused.
            for_ [(qid, answer, by) | Answered qid answer by <- events] $ \(qid, answer, by) -> do
                again <-
                    evalEither (replay g (runLog rung (events <> [Answered qid answer by])))
                (again.answers, again.pending) === (state.answers, state.pending)
                replay g (runLog rung (events <> [Answered qid (orNot answer) by]))
                    === Left (AnsweredOtherwise qid answer)
  where
    q = QId run
    yes = Chose "yes"
    orNot = \case
        Chose answer -> Chose (answer <> " or not")
        Other answer -> Other (answer <> " or not")
    ask n kind =
        Asked
            ( Asking
                (Question (q n) kind (oneLine "a question"))
                (StateName "implement")
                Itself
            )
            mempty
    proposal =
        Proposal
            (oneLine "yes")
            (oneLine "reversible")
            (oneLine "an hour")
            Nothing
            Routine
    -- A question asked on a hook's line, after the run's own lines 0 and 1.
    asked =
        line 0 started
            :| [line 1 (fuelSet Balanced), (line 2 (ask 1 Pick)) {source = Hook (Digest "d1")}]
    parent = ParentRun (runId "p1")
    forwardedTo events = [to | Forwarded _ to <- events]
    -- The engineer's own Design question once its plan is confirmed, then these lines.
    confirmedAsk closing =
        replay
            g
            (logOf (started :| fuelSet Balanced : toSlice <> [ask 1 Design] <> closing))

halt :: Stop
halt = Stop Blocked "no way on"

-- | The user's instructions in force and the needs owed to the user.
userFacts :: Spec
userFacts = describe "the user's instructions and needs" $ do
    it "keeps every instruction in force, by its seq" . hedgehog $ do
        told <- forAll (Gen.list (Range.linear 0 6) genInstruction)
        fmap (.instructions) (replayed [Instructed i Nothing | i <- told])
            === Right (Map.fromList (zip [1 ..] told))

    it "retires the replaced instruction, keeping the others" . hedgehog $ do
        told <- forAll (Gen.list (Range.linear 1 6) genInstruction)
        old <- forAll (Gen.integral (Range.linear 1 (fromIntegral (length told))))
        newer <- forAll genInstruction
        before <-
            evalEither ((.instructions) <$> replayed [Instructed i Nothing | i <- told])
        after <-
            evalEither
                ( (.instructions)
                    <$> replayed ([Instructed i Nothing | i <- told] <> [Instructed newer (Just old)])
                )
        let n = fromIntegral (length told) + 1
        Map.lookup old after === Nothing
        Map.lookup n after === Just newer
        Map.delete n after === Map.delete old before

    it "refuses a replace of an instruction not in force no_active_instruction" $
        map
            replayed
            [ [Instructed goal (Just 1)]
            , [Instructed goal Nothing, Instructed rule (Just 1), Instructed goal (Just 1)]
            , [Noted "topic" "text" mempty Useful, Instructed goal (Just 1)]
            ]
            `shouldBe` [ Left (NoActiveInstruction 1 GoalInstruction [])
                       , Left (NoActiveInstruction 1 GoalInstruction [2])
                       , Left (NoActiveInstruction 1 GoalInstruction [])
                       ]

    it "keeps a need open until its done, which closes it" $
        map
            (fmap (Map.keys . (.needs)) . replayed)
            [ [UserNeeded need]
            , [UserNeeded need, UserNeeded need, UserNeededDone 1 Nothing]
            ]
            `shouldBe` [Right [1], Right [2]]

    it "refuses a done of a need not open no_open_need" $
        map
            replayed
            [ [UserNeededDone 1 Nothing]
            , [UserNeeded need, UserNeededDone 1 Nothing, UserNeededDone 1 Nothing]
            , [Noted "topic" "text" mempty Useful, UserNeededDone 1 Nothing]
            ]
            `shouldBe` [Left (NoOpenNeed 1 []), Left (NoOpenNeed 1 []), Left (NoOpenNeed 1 [])]

    it "takes a need's done after the run stopped" $
        (.needs) <$> replayed [UserNeeded need, Stopped halt, UserNeededDone 1 Nothing]
            `shouldBe` Right Map.empty

    it
        "keeps each note's and artifact's tier, the latest retier winning, after a stop too"
        $ (.tiers)
            <$> replayed
                [ Noted "traps" "cold cache" mempty Core
                , ArtifactLogged doc Nothing Nothing mempty Archive
                , Retiered 1 Archive
                , Stopped halt
                , Retiered 1 Useful
                , Retiered 2 Archive
                ]
            `shouldBe` Right (Map.fromList [(1, Useful), (2, Archive)])

    it "refuses a retier of a seq that logged no live note or artifact unknown_item" $
        map
            ( either (\case UnknownItem _ n -> Just n; _ -> Nothing) (const Nothing)
                . replayed
            )
            [ [Retiered 1 Core]
            , [UserNeeded need, Retiered 1 Core]
            , [Noted "traps" "cold cache" mempty Core, Voided 1 "wrong run", Retiered 1 Core]
            ]
            `shouldBe` [Just 1, Just 1, Just 1]

    it
        "retier_moves_only_its_item: the latest retier of a live item wins, and nothing else changes"
        . hedgehog
        $ do
            logged <- forAll (genAccepted >>= Fixtures.asking)
            cover
                5
                "a retier logged"
                (any (\e -> case e.event of Retiered {} -> True; _ -> False) logged)
            state <- evalEither (replay g logged)
            cover 20 "an item to retier" (not (Map.null state.tiers))
            for_ (nonEmpty (Map.keys state.tiers)) $ \items -> do
                n <- forAll (Gen.element items)
                tiers <- forAll (Gen.nonEmpty (Range.linear 1 3) Gen.enumBounded)
                let retier before (seq', tier) =
                        case append g before (line seq' (Retiered n tier)) of
                            Right (Appended after) -> Right after
                            other -> Left other
                after <-
                    evalEither
                        (foldM retier state (zip [(NonEmpty.last logged).seq + 1 ..] (toList tiers)))
                after.tiers === Map.insert n (NonEmpty.last tiers) state.tiers
                after {tiers = state.tiers, seen = state.seen, refused = state.refused}
                    === state

    it
        "retier_of_no_item_is_refused: a seq no live note or artifact has is refused unknown_item"
        . hedgehog
        $ do
            logged <- forAll (genAccepted >>= Fixtures.asking)
            state <- evalEither (replay g logged)
            n <-
                forAll
                    (Gen.filter (`Map.notMember` state.tiers) (Gen.integral (Range.linear 0 200)))
            tier <- forAll Gen.enumBounded
            append g state (line ((NonEmpty.last logged).seq + 1) (Retiered n tier))
                === Left (UnknownItem state.run n)

    it
        "reads_untiered_items_as_useful: a log written before tiers folds each item it never retiered to useful"
        . hedgehog
        $ do
            logged <- forAll (genAccepted >>= Fixtures.asking)
            let retiered = Set.fromList [n | Retiered n _ <- map (.event) (toList logged)]
            cover
                5
                "an item"
                ( any
                    (\e -> case e.event of Noted {} -> True; ArtifactLogged {} -> True; _ -> False)
                    logged
                )
            tiered <- evalEither ((.tiers) <$> replay g logged)
            untiered' <-
                evalEither
                    ((.tiers) <$> replay g (fmap (\e -> e {event = untiered e.event}) logged))
            Map.keysSet untiered' === Map.keysSet tiered
            Map.withoutKeys untiered' retiered
                === (Useful <$ Map.withoutKeys tiered retiered)
  where
    -- A run of these events after its start, at seq 0.
    replayed events = replay g (logOf (started :| events))
    goal = Instruction GoalInstruction (verbatim "ship it")
    rule = Instruction RuleInstruction (verbatim "no new verb")
    need = Need (titled "add the deploy key") Set.empty Nothing
    doc = Registry.Url Registry.Doc (uri "https://example.com/d")

{- | One fan-out twice, inside scopes @a@ and @b@: each copy is its own
fan-out, with its own tasks and children.
-}
scopedFans :: OpenGraph
scopedFans =
    either
        (error . show)
        id
        (graph (Scope "a" fanned :> Do PlanS :> Scope "b" fanned))
  where
    fanned =
        Do (Breakdown engineers)
            :> Combinator.parallel (Group engineers (ChildRuns EngineerFlow)) engineer
            :> Do (Merge engineers)

{- | A flow with two fan-outs, the second a scoped copy that runs on the
first's PRs. No step goes from a PR back to a plan, so the second has no
breakdown of its own.
-}
twoFans :: OpenGraph
twoFans =
    either
        (error . show)
        id
        ( graph
            ( Do (Breakdown engineers)
                :> Combinator.parallel (Group engineers (ChildRuns EngineerFlow)) engineer
                :> Scope
                    "second"
                    (Combinator.parallel (Group engineers (ChildRuns EngineerFlow)) (Do SimplifyPR))
                :> Do (Merge engineers)
            )
        )

{- | Events of a 10x re-planning with its children at work: theirs, the
tasks', a task added, a step moved by hand, a new breakdown once every child
handed back, a restart.
-}
genReplanning :: Gen [Event]
genReplanning =
    Gen.frequency
        [ (2, pure . Spawning . refTo <$> task)
        , (2, (\c t -> [Spawned (childOf c t)]) <$> child <*> task)
        , (2, (\c said -> [HandedBack (runId c) Nothing said]) <$> child <*> genSaid)
        , (2, (\t moved -> [TaskMoved (refTo t) moved]) <$> task <*> genTaskState)
        , (1, (\t -> [Held (refTo t) (Url "pull/9")]) <$> task)
        , (1, (\t -> [TaskHead (refTo t) sha]) <$> task)
        , (1, (\t -> [TaskAdded 1 (plainTask t [])]) <$> Gen.element ["t3", "t4"])
        ,
            ( 3
            , (\to -> [Overridden (StateName to) "re-plan"])
                <$> Gen.element ["plan", "breakdown", "engineers", "merge"]
            )
        ,
            ( 2
            , pure
                ( [HandedBack (runId c) Nothing (Finished (oneLine "PR") Routine) | c <- children]
                    <> [ Overridden (StateName "breakdown") "re-plan"
                       , stepTook
                            (BreakdownDone engineers (listedOf (plainTask "t1" [] :| [plainTask "t2" []])))
                       ]
                )
            )
        , (1, pure [Restarted])
        ]
  where
    task = Gen.element ["t1", "t2", "t3", "t4"]
    child = Gen.element children
    children = ["c1", "c2", "c3", "c4", "c5"]

{- | Every merge, head, try and held wake of each of the run's breakdowns,
current or replaced, by the breakdown's seq: a merge and a held wake by
their URL, a head by its task, a try counted.
-}
everKept ::
    RunState ->
    ( [(Natural, TaskId, Url)]
    , [(Natural, TaskId)]
    , Map.Map (Natural, TaskId) Int
    , [(Natural, TaskId, Url)]
    )
everKept state =
    ( [ (listed.seq, task, url)
      | (listed, fan) <- each
      , (task, Merged url) <- Map.toList (Work.statuses fan)
      ]
    , [(listed.seq, task) | (listed, fan) <- each, task <- Map.keys fan.notes.heads]
    , Map.fromList
        [ ((listed.seq, task.id), Work.tries Task.kind fan task.id)
        | (listed, fan) <- each
        , task <- Work.nodesOf Task.kind fan
        ]
    , [(listed.seq, task, url) | (listed, fan) <- each, (task, url) <- fan.notes.held]
    )
  where
    each =
        [ (listed, fan)
        | current <- Map.elems state.fans
        , fan <- map Work.asWork current.replaced <> [current]
        , Just listed <- [fan.breakdown]
        ]

-- | A fan-out's tasks, their moves, its held wakes and its children, as a caller sees them.
facts ::
    TaskWork -> ([TaskId], Map.Map TaskId TaskState, [(TaskId, Url)], [RunId])
facts fan =
    ( map (.id) (Work.nodesOf Task.kind fan)
    , Work.statuses fan
    , fan.notes.held
    , map (.child.run) fan.children
    )

-- | The state a run is at, if it is at one.
atName :: RunState -> Maybe StateName
atName state = case state.at of
    At place -> Just (placeName place)
    Out -> Nothing
    Graph.Exit -> Nothing

{- | Each loop's rounds by their problems: two logs that reach the same
rounds open them at lines of their own seqs.
-}
problems :: RunState -> Map.Map Name (NonEmpty (Set Problem))
problems s = Map.map (fmap (.found)) s.rounds

-- | A run of this flow under this principal, with no ops.
startOf :: LedFlow -> Principal -> Start
startOf flow principal =
    Start
        (Leads flow)
        "notes"
        principal
        Set.empty
        (absolutePath "/work")
        Nothing
        Nothing

{- | Up to 60 tries at an ask event on a run of the engineer or the 10x flow,
one per rung that rules, under the user or a parent, keeping those the fold
accepts: the run state and its log, @started@ first.
-}
genAskLog :: Gen (RunState, NonEmpty Event)
genAskLog = do
    flow <- Gen.element [Engineer, TenX]
    principal <-
        Gen.element
            [ ByUser OwnPr
            , ByRole (Parent (runId "p1") (InFan (Tasked (TaskId "t1")))) OwnPr ChildConfirms
            ]
    let begun = Started (startOf flow principal)
    first <- either (fail . show) pure (replay g (logOf (begun :| [])))
    tries <- Gen.int (Range.linear 0 60)
    fmap (begun :|) <$> go tries first 1 0
  where
    go :: Int -> RunState -> Natural -> Natural -> Gen (RunState, [Event])
    go 0 state _ _ = pure (state, [])
    go k state n fresh = do
        {- Each ask takes a fresh id; the rest mostly name an open question,
        so forwards and answers land, else any id so far, or the next.
        -}
        let open = [p.asking.question.qid | p <- state.pending]
            known =
                Gen.frequency
                    ( (1, QId run <$> Gen.integral (Range.constant 0 fresh))
                        : [(4, Gen.element open) | not (null open)]
                    )
            -- Whoever started the run: another's forward or answer is refused, which 'NotAbove''s test pins.
            above = pure (deliver state.start.principal)
            same = fmap (,fresh)
        (event, next) <-
            Gen.frequency
                [
                    ( 30
                    , ( \kind text ->
                            ( Asked
                                (Asking (Question (QId run fresh) kind text) (StateName "implement") Itself)
                                mempty
                            , fresh + 1
                            )
                      )
                        <$> Gen.enumBounded
                        <*> genOneLine
                    )
                , (10, same (RetaggedSecurity <$> known))
                , (40, same (RuledOn <$> known <*> genProposal))
                , (30, same (Forwarded <$> known <*> above))
                , (20, same (Answered <$> known <*> genReply <*> above))
                , (10, same (QuestionParked <$> known <*> genOneLine))
                , (1, same (pure (Stopped halt)))
                ]
        case append g state (line n event) of
            Right (Appended later) -> fmap (event :) <$> go (k - 1) later (n + 1) next
            Right AlreadyLogged -> go (k - 1) state n fresh
            Left _ -> go (k - 1) state n fresh

-- | A run on the chain a question climbs: its id and how it started.
data Rung = Rung {run :: RunId, start :: Start}
    deriving stock (Show)

-- | How a climb ended for the runs it passed.
data End = Answer Reply | Halt
    deriving stock (Eq, Show)

data Try = Rule Proposal | Pass

{- | Who asks, then the runs above it, bottom first: an engineer, a 10x, or an
engineer under a 10x. The user is above the top run.
-}
genChain :: Gen (Asker, [Rung])
genChain =
    (,)
        <$> Gen.element [Itself, Subagent (AgentRole "implementer")]
        <*> Gen.element
            [ [rung "e1" Engineer (ByUser OwnPr)]
            , [rung "x1" TenX (ByUser OwnPr)]
            ,
                [ rung
                    "e1"
                    Engineer
                    (ByRole (Parent (runId "x1") (InFan (Tasked (TaskId "t1")))) OwnPr ChildConfirms)
                , rung "x1" TenX (ByUser OwnPr)
                ]
            ]
  where
    rung name flow principal = Rung (runId name) (startOf flow principal)

{- | A question climbing the chain, each run reading it as an LLM might and
taking the other choice where the fold refuses its first, or stopping; the
answer comes down to every run below. Each run's log, bottom first.
-}
climb :: Asker -> Question -> [Rung] -> PropertyT IO ([[Event]], End)
climb from question = \case
    [] -> do
        annotate "the user is never asked a Fact"
        question.kind /== Fact
        pure ([], Answer (Chose "the user's answer"))
    rung : above -> do
        reading <- forAll genReading
        stops <- forAll (Gen.frequency [(9, pure False), (1, pure True)])
        fallback <- forAll genProposal
        let asked = [Asked (Asking question (StateName "implement") from) mempty]
            retag =
                [ RetaggedSecurity question.qid
                | reading.kind == Security
                , question.kind /= Security
                ]
            raised =
                Question
                    question.qid
                    (if null retag then question.kind else Security)
                    question.text
            up = deliver rung.start.principal
            event = \case
                Rule ruling -> RuledOn question.qid ruling
                Pass -> Forwarded question.qid up
            tries = case reading.choice of
                RuleOn ruling -> [Rule ruling, Pass]
                PassOn -> [Pass, Rule fallback {basis = Just (Obvious (oneLine "the user said so"))}]
            taken = asked <> retag
        case ( stops
             , filter
                (\choice -> isRight (replay g (runLog rung (taken <> [event choice]))))
                tries
             ) of
            (True, _) -> pure ([asked <> [Stopped halt]], Halt)
            (False, []) -> do
                annotate "the run may neither rule nor forward"
                failure
            (False, Rule ruling : _) ->
                pure
                    ([taken <> [event (Rule ruling)]], Answer (Chose (oneLineText ruling.answer)))
            (False, Pass : _) -> do
                (logs, end) <- climb (ChildRun rung.run) raised above
                let closing = case end of
                        Answer answer -> Answered question.qid answer up
                        Halt -> Stopped halt
                pure ((taken <> [event Pass, closing]) : logs, end)

runLog :: Rung -> [Event] -> NonEmpty Envelope
runLog rung events =
    NonEmpty.zipWith (lineOf rung.run) (0 :| [1 ..]) (Started rung.start :| events)

-- | The state less the ids it has seen, which a void keeps.
unseen :: RunState -> RunState
unseen state = state {seen = Set.empty}

unseenIn :: Append -> Append
unseenIn = \case
    Appended state -> Appended (unseen state)
    AlreadyLogged -> AlreadyLogged

-- | The graphs of the engineer, 10x and architect flows.
roleGraphs :: [OpenGraph]
roleGraphs = [g, tenXGraph, architectGraph]

{- | An accepted log with the graph it replays on: a role's steps and
picks, or the engineer's questions. Picks come from the first only, so it
is drawn twice as often: a pick in about 60% of logs, far over the 30% its
cover needs on any seed.
-}
genEffectLog :: Gen (OpenGraph, NonEmpty Event)
genEffectLog =
    Gen.frequency
        [
            ( 2
            , Gen.element roleGraphs >>= \flow -> (flow,) . (started :|) <$> genAcceptedOn [] flow
            )
        , (1, (g,) . snd <$> genAskLog)
        ]

-- | Whether the outcome is a choice's pick.
isPick :: AnyOutcome -> Bool
isPick = \case
    AnyOutcome PickLayer _ -> True
    AnyOutcome _ _ -> False

{- | A line the shell is sent: a new event, a void of the line logged @k@
lines back, or the hook of the line logged @k@ lines back fired again.
-}
data Sent = Fresh Event | VoidBack Int | Refire Int
    deriving stock (Show)

{- | A run's flow, the log the shell writes for it and the run the shell
holds. Between a run's events the shell also meets: a line voided just
after it is logged, its hook fired again and the event logged anew; a hook
fired twice; a void of an older line, which the run may refuse.
-}
genShellLog :: Gen (OpenGraph, NonEmpty Envelope, RunState)
genShellLog = do
    (flow, begun :| events) <- genEffectLog
    sends <- concat <$> traverse withExtras events
    (written, live) <- either (fail . show) pure (shellLog flow begun sends)
    pure (flow, written, live)
  where
    withExtras event =
        (Fresh event :)
            <$> Gen.frequency
                [ (6, pure [])
                , (1, pure [VoidBack 0, Refire 1, Fresh event])
                , (1, pure . Refire <$> Gen.int (Range.linear 0 5))
                , (1, pure . VoidBack <$> Gen.int (Range.linear 0 10))
                ]

{- | Each sent line numbered and appended to the log so far ('appendTo'), as
the shell's commit appends it ('State.Cli.Shell' exports none): a line
refused or logged already is not written. Each new line is a hook's, so a
hook fired again is the same line.
-}
shellLog ::
    OpenGraph ->
    Event ->
    [Sent] ->
    Either Fold.Refusal (NonEmpty Envelope, RunState)
shellLog flow begun sends = do
    let first = line 0 begun
    state <- replay flow (first :| [])
    Right (foldl' send (first :| [], state) sends)
  where
    send (logged, state) sent = case appendTo flow state logged envelope of
        Right (Appended later) -> (logged <> pure envelope, later)
        Right AlreadyLogged -> (logged, state)
        Left _ -> (logged, state)
      where
        next = fromIntegral (length logged)
        back k = NonEmpty.reverse logged NonEmpty.!! min k (length logged - 1)
        envelope = case sent of
            Fresh event -> hookLine (Text.pack ("d" <> show next)) next event
            VoidBack k -> line next (Voided (back k).seq "logged in error")
            Refire k -> (back k) {seq = next}

-- | The lines appended one by one to the log so far, as the shell appends them.
appendAll ::
    OpenGraph ->
    NonEmpty Envelope ->
    RunState ->
    [Envelope] ->
    Either Fold.Refusal RunState
appendAll flow logged state = \case
    [] -> Right state
    envelope : rest ->
        appendTo flow state logged envelope >>= \case
            Appended later -> appendAll flow (logged <> pure envelope) later rest
            AlreadyLogged -> appendAll flow logged state rest

{- | A line logged at a seq in the range: any event, or a fixer's slice
hand-back naming some areas.
-}
genLineAt :: Range.Range Natural -> Gen Envelope
genLineAt seqs = do
    at <- Gen.integral seqs
    Gen.choice
        [ (\envelope -> envelope {seq = at}) <$> genEnvelope
        , handbackAt at <$> genAreas
        ]

-- | A fixer's slice hand-back at this seq, its @Touches:@ these areas.
handbackAt :: Natural -> Set Area -> Envelope
handbackAt at areas = line at (SliceMoved (sliceId "s1") (WorkerEnded 1 BriefDone areas))

genAreas :: Gen (Set Area)
genAreas = Set.fromList <$> Gen.subsequence [minBound .. maxBound]
