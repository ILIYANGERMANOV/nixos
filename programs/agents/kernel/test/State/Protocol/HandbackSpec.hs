module State.Protocol.HandbackSpec (spec) where

import Data.Foldable (for_)
import Data.List.NonEmpty (NonEmpty (..))
import Data.Map.Strict qualified as Map
import Data.Set qualified as Set
import Data.Text (Text)
import Data.Text qualified as Text
import Hedgehog (Gen, forAll, tripping)
import Hedgehog.Gen qualified as Gen
import Hedgehog.Range qualified as Range
import State.Category.Flow (scopePath)
import State.Category.Fuel (Area (..), Fuel (Balanced))
import State.Protocol.Handback
import State.Run.Ask (Kind (..), QId (..), Question (..), Weight (..))
import State.Run.Event (
    AgentId (..),
    AgentRole (..),
    Asker (..),
    Asking (..),
    Commit (..),
    Event (
        Asked,
        Gapped,
        HandedBack,
        SliceAdded,
        SliceChanged,
        SliceMoved,
        Spawned,
        TaskMoved,
        Took
    ),
    Picks (..),
    Said (..),
    Sha (..),
    Slice (..),
    SliceEnding (..),
    SliceMove (..),
    StateName (..),
    TaskState (..),
    Url (..),
    stepTook,
    tookIn,
 )
import State.Run.Event qualified as Event
import State.Run.EventGen (
    fuelSet,
    gapText,
    genGapLine,
    genOneLine,
    genQuestion,
    genRunId,
    oneLine,
    run,
    runId,
    sliceId,
    sliceOf,
    titled,
 )
import State.Run.Gap (
    Gap (..),
    GapArea (..),
    GapKind (Process, Tool),
    GapLine (..),
    GapSource (Code),
    Severity (Blocker, Papercut),
 )
import State.Run.Gap qualified as Gap
import State.Run.RunGen (
    childOf,
    g,
    happyPath,
    loadSteps,
    loadStepsWith,
    plainTask,
    refTo,
    runAt,
    sha,
    tenXAt,
 )
import State.Step.Artifact (Label (..), nonNone)
import State.Step.Build (Outcome (..))
import State.Step.Catalog (outcome)
import State.Step.Gather (Outcome (..))
import State.Step.Plan (Outcome (..))
import State.Step.Review (Outcome (..))
import Test.Hspec (
    Spec,
    describe,
    it,
    runIO,
    shouldBe,
    shouldSatisfy,
 )
import Test.Hspec.Hedgehog (hedgehog)

spec :: Spec
spec = describe "State.Protocol.Handback" $ do
    it "handback_round_trips" . hedgehog $ do
        handback <- forAll genHandback
        tripping handback renderHandback parseHandback

    it "reads each token from line 1" $
        for_ tokens $ \(first, token) ->
            (.token) <$> parseHandback first `shouldBe` Right token

    it
        "refuses an AWAIT on anything but CI or a merge, naming the run its Run: line names"
        $ map
            (fmap (.token) . parseHandback)
            ["AWAIT deploy prod", "AWAIT handover context full\nRun: c1"]
            `shouldBe` [ Left (NotAwaitable "deploy" Nothing)
                       , Left (NotAwaitable "handover" (Just (runId "c1")))
                       ]

    it "says what an AWAIT may await" $
        refusalText (NotAwaitable "deploy" Nothing)
            `shouldBe` "AWAIT deploy: only ci or merge is awaited"

    it "reads line 1 pasted with the HANDBACK delivery prefix as the bare token" $
        for_ tokens $ \(first, token) ->
            (.token) <$> parseHandback ("HANDBACK " <> first) `shouldBe` Right token

    it "reads the last of a repeated trailer, and the areas touched" $
        parseHandback
            "READY\n\nReviewed head: 1111111\nReviewed head: 9f8e7d6\nTouches: auth, data-model"
            `shouldBe` Right
                (blank (Just (Ready (oneLine ""))))
                    { reviewedHead = Just (Sha "9f8e7d6")
                    , touches = Just (Set.fromList [Auth, DataModel])
                    }

    it "reads every Gap: line below line 1, list items and indented ones too" $
        (.gaps)
            <$> parseHandback
                "READY done\nGap: code tool papercut slow grep\n- Gap: process blocker no runner\n  * Gap: odd words\n"
            `shouldBe` Right
                [ WellFormed Code Tool Papercut (gapText "slow grep")
                , WellFormed Gap.Harness Process Blocker (gapText "no runner")
                , Malformed (gapText "odd words")
                ]

    it
        "hands a re-plan stop up as a plan found wrong, not as a question asked (law Re-plan)"
        $ stopLine (Event.Stop Event.Replan "no such table")
            `shouldBe` "NEEDS_DECISION plan wrong: no such table"

    it "reads the Brief: line's version, and refuses one that is no v<n>" $
        map
            (fmap (.brief) . parseHandback . ("READY done\nBrief: " <>))
            ["v2", "2", "v0"]
            `shouldBe` [ Right (Just 2)
                       , Left (Why "Brief: 2 is no brief version: v<n>, as its brief names it")
                       , Left (Why "Brief: v0 is no brief version: v<n>, as its brief names it")
                       ]

    it "reads a Touches line that says none as no area" $
        (.touches) <$> parseHandback "READY\nTouches: None."
            `shouldBe` Right (Just Set.empty)

    it "refuses a Touches line naming no area" $
        parseHandback "READY\nTouches: auth, the parser"
            `shouldBe` Left (NoArea "the parser")

    typing

typing :: Spec
typing = describe "typeHandback" $ do
    steps <- runIO loadSteps
    -- The id of the line the hand-back's first event takes.
    let next = QId run 7
        typedOn slice at role message =
            typeHandback
                steps
                g
                at
                (Just sha)
                next
                (AgentRole role)
                Nothing
                slice
                message
                (parsed message)
        typed = typedOn (Just s1)

    it
        "types an implementer's READY as its slice's version done, not implement.done"
        $ typed atImplement "implementer" "READY built\nBrief: v1"
            `shouldBe` Right (Typed [slicesEnd 1 BriefDone] Nothing)

    it
        "reads a hand-back with no Brief: line as for the version its worker was briefed at"
        $ typed atImplementV2 "implementer" "READY built"
            `shouldBe` Right (Typed [slicesEnd 1 BriefDone] Nothing)

    it
        "reads a hand-back for an older version as that version's, not the live one's"
        $ typed atImplementV2 "implementer" "READY built\nBrief: v1"
            `shouldBe` Right (Typed [slicesEnd 1 BriefDone] Nothing)

    it
        "reads a Remaining: line, or a question, as handed over unfinished, whatever line 1 says"
        $ map
            (fmap (.events) . typed atImplement "implementer")
            ["READY half of it\nRemaining: the parser", "AWAIT ci https://pr/1"]
            `shouldBe` replicate 2 (Right [slicesEnd 1 BriefHandedOver])

    it "reads a READY whose Remaining: line says none as the version done" $
        map
            (fmap (.events) . typed atImplement "implementer")
            ["READY done\nRemaining: none.", "READY done\nRemaining: Nothing; all built"]
            `shouldBe` replicate 2 (Right [slicesEnd 1 BriefDone])

    it "reads an empty Remaining: line with a list below as handed over unfinished" $
        (.events)
            <$> typed
                atImplement
                "implementer"
                "READY half\nRemaining:\n- the parser\n- its test"
            `shouldBe` Right [slicesEnd 1 BriefHandedOver]

    it "reads FAILED as the version failed" $
        (.events) <$> typed atImplement "implementer" "FAILED tests red"
            `shouldBe` Right
                [ Event.WorkerHandedBack (AgentRole "implementer") (oneLine "FAILED tests red")
                , slicesEnd 1 BriefFailed
                ]

    it "ends its slice on a READY by a role in the implementer's family" $ do
        builders <- loadStepsWith (Map.singleton "builder" "implementer")
        typeHandback
            builders
            g
            atImplement
            (Just sha)
            next
            (AgentRole "builder")
            Nothing
            (Just s1)
            "READY built\nBrief: v1"
            (parsed "READY built\nBrief: v1")
            `shouldBe` Right (Typed [slicesEnd 1 BriefDone] Nothing)

    it "refuses an implementer's hand-back that names no slice" $
        typeHandback
            steps
            g
            atImplement
            (Just sha)
            next
            (AgentRole "implementer")
            Nothing
            Nothing
            "READY built"
            (parsed "READY built")
            `shouldSatisfy` isLeft

    it
        "records no implement.done on an implementer's READY while another's slice is still at work (gap 194)"
        $ (\result -> implementDone `elem` result.events)
            <$> typed twoImplementing "implementer" "READY built\nBrief: v1"
            `shouldBe` Right False

    it
        "takes a fixer's hand-back that names no slice at the fixers' await, ending none"
        $ typedOn Nothing atFixSliced "fixer" "READY fixed"
            `shouldBe` Right (Typed [] Nothing)

    it "refuses a fixer's hand-back at the fix, a join the lead records" $
        typedOn Nothing atFix "fixer" "READY fixed"
            `shouldBe` Left (Why "fix runs inline, not by fixer")

    it
        "ends a fix slice's worker on its fixer's hand-back, keeping its Touches line"
        $ map
            (fmap (.events) . typedOn (Just s2) atFixSliced "fixer")
            ["READY fixed\nTouches: auth", "READY fixed"]
            `shouldBe` [ Right [SliceMoved s2 (WorkerEnded 1 BriefDone (Set.singleton Auth))]
                       , Right [SliceMoved s2 (WorkerEnded 1 BriefDone Set.empty)]
                       ]

    it "refuses a slice's hand-back by a role its job does not take" $
        ( typed atFixSliced "fixer" "READY fixed"
        , typedOn (Just s1) atImplementFix "implementer" "READY built"
        )
            `shouldBe` ( Left
                            ( Why
                                "slice s1 is worked by its implementer: state handback implementer --slice s1"
                            )
                       , Left (Why "slice s1 is worked by its fixer: state handback fixer --slice s1")
                       )

    it
        "ends no span for a hand-back by a known agent, whose span ends through its link"
        $ (\result -> [ended | ended@Event.SpanEnded {} <- result.events])
            <$> typeHandback
                steps
                g
                fixing
                (Just sha)
                next
                (AgentRole "fixer")
                (Just (AgentId "a1"))
                Nothing
                "READY fixed"
                (parsed "READY fixed")
            `shouldBe` Right []

    it
        "ends the oldest open span of the role by the hand-back's token, with the hand-back in full"
        $ do
            let ending message =
                    (\result -> [end | Event.SpanEnded _ end _ _ <- result.events])
                        <$> typeHandback
                            steps
                            g
                            fixing
                            (Just sha)
                            next
                            (AgentRole "fixer")
                            Nothing
                            Nothing
                            message
                            (parsed message)
            map ending ["READY fixed", "BLOCKED no access\nmore"]
                `shouldBe` [ Right [Event.WithHandback (Event.Told Event.ReadyWord) "READY fixed"]
                           , Right
                                [Event.WithHandback (Event.Told Event.BlockedWord) "BLOCKED no access\nmore"]
                           ]

    it "ends a span by a tokenless report, a review-lead's table, as ready" $
        handbackEnding Nothing "| # | Severity |"
            `shouldBe` Event.WithHandback (Event.Told Event.ReadyWord) "| # | Severity |"

    it "refuses a READY from a role that does not run the step" $
        typed atImplement "fixer" "READY fixed" `shouldSatisfy` isLeft

    it "types a review-lead's report as re_review.rows at its reviewed head" $
        typed
            atReReview
            "review-lead"
            "| # | Severity | What |\n\nReviewed head: 9f8e7d6"
            `shouldBe` Right (Typed [stepTook (ReReviewRows (Sha "9f8e7d6"))] Nothing)

    it "refuses a review-lead's report with no reviewed head" $
        typed atReReview "review-lead" "| # | Severity | What |" `shouldSatisfy` isLeft

    it "refuses a line 1 with no token from any other role" $
        typed atImplement "implementer" "built it" `shouldBe` Left NoToken

    it
        "closes a researcher's child at the gather on its report, which opens with no token"
        $ typed atGather "researcher" "The Index, ranked\n1. src/State.hs:12"
            `shouldBe` Right (Typed [tookIn (scopePath "gather") ResearchHandedBack] Nothing)

    it
        "records each refine pass done on its runner's findings, which open with no token"
        $ [ typed (runAt (fuelSet Balanced : take n happyPath)) role findings
          | (n, role) <-
                [ (9, "simplify-plan")
                , (10, "generalizer")
                , (11, "standards-plan")
                , (12, "align-plan")
                ]
          ]
            `shouldBe` [ Right (Typed [stepTook SimplifyPlanDone] Nothing)
                       , Right (Typed [stepTook GeneralizePlanDone] Nothing)
                       , Right (Typed [stepTook StandardsPlanDone] Nothing)
                       , Right (Typed [stepTook AlignPlanDone] Nothing)
                       ]

    it "records a refine pass done on a NEEDS_DECISION, then triages its decision" $
        typed
            (runAt (fuelSet Balanced : take 11 happyPath))
            "standards-plan"
            "NEEDS_DECISION keep both?"
            `shouldBe` Right
                ( Typed
                    [ stepTook StandardsPlanDone
                    , Event.WorkerHandedBack
                        (AgentRole "standards-plan")
                        (oneLine "NEEDS_DECISION keep both?")
                    ]
                    (Just (oneLine "NEEDS_DECISION keep both?"))
                )

    it "leaves a review-lead's NEEDS_DECISION with no reviewed head to triage alone" $
        typed atReReview "review-lead" "NEEDS_DECISION which rows?"
            `shouldBe` Right
                ( Typed
                    [ Event.WorkerHandedBack
                        (AgentRole "review-lead")
                        (oneLine "NEEDS_DECISION which rows?")
                    ]
                    (Just (oneLine "NEEDS_DECISION which rows?"))
                )

    it "leaves a refine pass's BLOCKED to triage alone" $
        typed
            (runAt (fuelSet Balanced : take 11 happyPath))
            "standards-plan"
            "BLOCKED no access"
            `shouldBe` Right
                ( Typed
                    [ Event.WorkerHandedBack
                        (AgentRole "standards-plan")
                        (oneLine "BLOCKED no access")
                    ]
                    (Just (oneLine "BLOCKED no access"))
                )

    it "refuses a refine pass's findings from a role that does not run it" $
        typed (runAt (fuelSet Balanced : take 12 happyPath)) "researcher" findings
            `shouldSatisfy` isLeft

    it "asks a stuck question under the id of the line that asks it" $
        typed atImplement "implementer" "NEEDS_DECISION stuck: the same test fails"
            `shouldBe` Right
                ( Typed
                    [ Asked
                        ( Asking
                            (Question (QId run 7) Stuck (oneLine "the same test fails"))
                            slicesAwait
                            (Subagent (AgentRole "implementer"))
                        )
                        mempty
                    , slicesEnd 1 BriefHandedOver
                    ]
                    Nothing
                )

    it
        "asks a forked worker's stuck question under its line's id, after the line closing its child"
        $ fmap
            (\typed' -> [asking.question.qid | Asked asking _ <- typed'.events])
            (typed atGather "researcher" "NEEDS_DECISION stuck: two sources disagree")
            `shouldBe` Right [QId run 8]

    it "asks a typed question as the child run that sent it" $
        typed atImplement "engineer" "NEEDS_DECISION Design c1:2: which store?\nRun: c1"
            `shouldBe` Right
                ( Typed
                    [ Asked
                        ( Asking
                            (Question (QId (runId "c1") 2) Design (oneLine "which store?"))
                            slicesAwait
                            (ChildRun (runId "c1"))
                        )
                        mempty
                    ]
                    Nothing
                )

    it "leaves BLOCKED to the run to triage, recording it as the worker's" $
        typed atImplement "implementer" "BLOCKED no access"
            `shouldBe` Right
                ( Typed
                    [ Event.WorkerHandedBack (AgentRole "implementer") (oneLine "BLOCKED no access")
                    , slicesEnd 1 BriefFailed
                    ]
                    (Just (oneLine "BLOCKED no access"))
                )

    it "records a stuck question as asked by the worker, where it is" $
        typed atImplement "implementer" "NEEDS_DECISION stuck: two stores"
            `shouldBe` Right
                ( Typed
                    [ Asked
                        ( Asking
                            (Question (QId run 7) Stuck (oneLine "two stores"))
                            slicesAwait
                            (Subagent (AgentRole "implementer"))
                        )
                        mempty
                    , slicesEnd 1 BriefHandedOver
                    ]
                    Nothing
                )

    it
        "keeps a question's qid when its hand-back names gaps, each met at the step it closes"
        $ fmap
            ( \typed' ->
                ( [asking.question.qid | Asked asking _ <- typed'.events]
                , [gap.area | Gapped gap <- typed'.events]
                )
            )
            ( typed
                atImplement
                "implementer"
                "NEEDS_DECISION stuck: two stores\nGap: tool papercut slow grep\nGap: odd words"
            )
            `shouldBe` Right ([QId run 7], replicate 2 (GapArea (oneLine "implement_slice")))

    describe "a child's hand-back at the fan-out" $ do
        let fromChild = typed atFanOut "engineer"
            c1 = runId "c1"
        it "refuses one that does not name its run" $
            fromChild "READY https://pr/1"
                `shouldSatisfy` either
                    (Text.isInfixOf "add Run: <run id> as line 2" . refusalText)
                    (const False)
        it "records READY as the child finished, the PR it names in review" $
            fromChild "READY https://pr/1\nRun: c1"
                `shouldBe` Right
                    ( Typed
                        [ HandedBack c1 (Just (refTo "t1")) (Finished (oneLine "https://pr/1") Routine)
                        , TaskMoved (refTo "t1") (InReview (Url "https://pr/1"))
                        ]
                        Nothing
                    )
        it "records only the finish of a READY that names no PR" $
            fromChild "READY done\nRun: c1"
                `shouldBe` Right
                    ( Typed
                        [HandedBack c1 (Just (refTo "t1")) (Finished (oneLine "done") Routine)]
                        Nothing
                    )
        it "records a READY carrying an IMPORTANT ruling line as finished, important" $
            fromChild
                "READY done\nRun: c1\nRuling c1:1 Pick: zod - used - none\nRuling IMPORTANT c1:2 Design: sqlite - one file - a migration"
                `shouldBe` Right
                    ( Typed
                        [HandedBack c1 (Just (refTo "t1")) (Finished (oneLine "done") Important)]
                        Nothing
                    )
        it "records a question as asked up by the child, which joins this run's pending" $
            fromChild "NEEDS_DECISION Design c1:2: which store?\nRun: c1"
                `shouldBe` Right
                    ( Typed
                        [ HandedBack c1 (Just (refTo "t1")) (AsksUp (QId c1 2))
                        , Asked
                            ( Asking
                                (Question (QId c1 2) Design (oneLine "which store?"))
                                engineers
                                (ChildRun c1)
                            )
                            mempty
                        ]
                        Nothing
                    )
        it "records AWAIT ci or merge as the child awaiting it" $
            map
                fromChild
                [ "AWAIT ci https://pr/1\nRun: c1"
                , "AWAIT merge https://pr/1 https://pr/2\nRun: c1"
                ]
                `shouldBe` [ Right
                                ( Typed
                                    [HandedBack c1 (Just (refTo "t1")) (Awaits Ci (oneLine "https://pr/1"))]
                                    Nothing
                                )
                           , Right
                                ( Typed
                                    [ HandedBack
                                        c1
                                        (Just (refTo "t1"))
                                        (Awaits Merge (oneLine "https://pr/1 https://pr/2"))
                                    ]
                                    Nothing
                                )
                           ]
        it "records a stop as the child ended, for this run to triage" $
            map
                fromChild
                [ "BLOCKED no access\nRun: c1"
                , "NEEDS_DECISION plan wrong: no such table\nRun: c1"
                ]
                `shouldBe` [ Right
                                ( Typed
                                    [ HandedBack c1 (Just (refTo "t1")) (Ended (Event.Stop Event.Blocked "no access"))
                                    ]
                                    (Just (oneLine "BLOCKED no access"))
                                )
                           , Right
                                ( Typed
                                    [ HandedBack
                                        c1
                                        (Just (refTo "t1"))
                                        (Ended (Event.Stop Event.Replan "no such table"))
                                    ]
                                    (Just (oneLine "NEEDS_DECISION plan wrong: no such table"))
                                )
                           ]
        it "reads a child's rounds stop as the log spells it" $
            fromChild "BLOCKED out of rounds: three rounds\nRun: c1"
                `shouldBe` Right
                    ( Typed
                        [ HandedBack
                            c1
                            (Just (refTo "t1"))
                            (Ended (Event.Stop Event.OutOfRounds "three rounds"))
                        ]
                        (Just (oneLine "BLOCKED out of rounds: three rounds"))
                    )
        it "refuses a question the child did not ask in its own run" $
            fromChild "NEEDS_DECISION stuck: same rows\nRun: c1" `shouldSatisfy` isLeft
  where
    atGather = runAt (fuelSet Balanced : take 2 happyPath)
    findings = "| Concern | Finding | Change | Source | Confidence |"
    -- At the slices' await, slice s1's implementer at work.
    atImplement = runAt (fuelSet Balanced : take 19 happyPath)
    -- At the slices' await, s1's brief changed while its implementer works on version 1.
    atImplementV2 =
        runAt
            ( fuelSet Balanced
                : take 19 happyPath
                    <> [SliceChanged (Slice s1 [] (titled "a new brief") Event.Builds)]
            )
    -- At the slices' await, two implementers at work, one per slice of the plan.
    twoImplementing =
        runAt
            ( fuelSet Balanced
                : take 16 happyPath
                    <> [ SliceAdded (sliceOf "s1" [])
                       , SliceAdded (sliceOf "s2" [])
                       , stepTook SliceDone
                       , SliceMoved s1 (WorkerSent 1)
                       , SliceMoved (sliceId "s2") (WorkerSent 1)
                       ]
            )
    -- At the slices' await, slice s1 a fix slice with its worker sent.
    atImplementFix =
        runAt
            ( fuelSet Balanced
                : take 16 happyPath
                    <> [SliceAdded (fixSlice s1), stepTook SliceDone, SliceMoved s1 (WorkerSent 1)]
            )
    -- At the fixers' await: the pick drew fix slice s2, its worker sent.
    atFixSliced = runAt fixSliced
    fixSliced = picked [SliceAdded (fixSlice s2)] <> [SliceMoved s2 (WorkerSent 1)]
    fixSlice slice = Slice slice [] (titled "fix A") (Event.Fixes (Event.Row (Label "A") :| []))
    s1 = sliceId "s1"
    s2 = sliceId "s2"
    slicesEnd version ending = SliceMoved s1 (WorkerEnded version ending Set.empty)
    implementDone =
        stepTook (ImplementDone (Commit sha (Set.fromList [minBound .. maxBound])))
    atReReview = runAt (fixEvents <> [stepTook (FixDone (Commit sha Set.empty))])
    -- At the fix: a pick that drew no fix slice passes the fixers' await at once.
    atFix = runAt fixEvents
    -- At the fixers' await, a fixer at work: its span open.
    fixing =
        runAt
            ( fixSliced
                <> [ Event.SpanStarted
                        ( Event.SpanStart
                            (AgentRole "fixer")
                            (AgentRole "fixer")
                            (Event.Harness "claude-code")
                            "fix_slice"
                            Nothing
                            Nothing
                            Nothing
                            Event.NoRepo
                        )
                   ]
            )
    fixEvents = picked []
    -- A review with rows, the fix slices the pick draws, then the pick.
    picked drawn =
        fuelSet Balanced
            : take 23 happyPath
                <> [Took mempty (outcome (ReviewRows sha))]
                <> drawn
                <> [Took mempty (outcome (PickLoop (Picks Set.empty Map.empty)))]
    atFanOut = tenXAt (plainTask "t1" [] :| []) [Spawned (childOf "c1" "t1")]
    slicesAwait = StateName "implementers"
    engineers = StateName "engineers"
    isLeft = either (const True) (const False)

tokens :: [(Text, Maybe Token)]
tokens =
    [ ("READY done in abc", Just (Ready (oneLine "done in abc")))
    , ("READY: done", Just (Ready (oneLine "done")))
    ,
        ( "NEEDS_DECISION Design r7f2:3: which store?"
        , Just
            (NeedsDecision (Asks (Question (QId run 3) Design (oneLine "which store?"))))
        )
    ,
        ( "NEEDS_DECISION stuck: same rows twice"
        , Just (NeedsDecision (StuckOn (oneLine "same rows twice")))
        )
    ,
        ( "NEEDS_DECISION plan wrong: no such table"
        , Just (NeedsDecision (PlanWrong (oneLine "no such table")))
        )
    ,
        ( "NEEDS_DECISION should I?"
        , Just (NeedsDecision (Untyped (oneLine "should I?")))
        )
    , ("AWAIT ci https://pr/1", Just (Await Ci (oneLine "https://pr/1")))
    ,
        ( "AWAIT merge https://pr/1 https://pr/2"
        , Just (Await Merge (oneLine "https://pr/1 https://pr/2"))
        )
    , ("AWAIT handover crash", Just (AwaitHandover Event.Crash))
    , ("BLOCKED no access", Just (Blocked (oneLine "no access")))
    , ("FAILED tests red", Just (Failed (oneLine "tests red")))
    , ("| # | Severity | What |", Nothing)
    ]

parsed :: Text -> Handback
parsed = either (error . Text.unpack . refusalText) id . parseHandback

blank :: Maybe Token -> Handback
blank token = Handback token Nothing Nothing Nothing Nothing Nothing Nothing [] []

genHandback :: Gen Handback
genHandback =
    Handback
        <$> Gen.maybe genToken
        <*> Gen.maybe genRunId
        <*> Gen.maybe genSha
        <*> Gen.maybe genSha
        <*> Gen.maybe (Set.fromList <$> Gen.subsequence [minBound .. maxBound])
        <*> Gen.maybe (Gen.integral (Range.linear 1 9))
        -- A Remaining: line that says none parses as no line.
        <*> Gen.maybe
            ( Gen.mapMaybe nonNone $
                Text.unwords
                    <$> Gen.list (Range.linear 1 4) (Gen.text (Range.linear 1 8) Gen.alphaNum)
            )
        <*> Gen.list (Range.linear 0 3) genGapLine
        <*> Gen.list
            (Range.linear 0 2)
            ( Text.unwords
                <$> Gen.list (Range.linear 1 4) (Gen.text (Range.linear 1 8) Gen.alphaNum)
            )

genToken :: Gen Token
genToken =
    Gen.choice
        [ Ready <$> genOneLine
        , NeedsDecision <$> genNeed
        , Await <$> Gen.enumBounded <*> genOneLine
        , AwaitHandover <$> Gen.enumBounded
        , Blocked <$> genOneLine
        , Failed <$> genOneLine
        ]

genNeed :: Gen Need
genNeed =
    Gen.choice
        [ Asks <$> genQuestion
        , StuckOn <$> genOneLine
        , PlanWrong <$> genOneLine
        , -- Words no kind and no label start, as a reader's free question reads.
          Untyped . oneLine . ("which " <>) <$> Gen.text (Range.linear 0 20) Gen.alphaNum
        ]

genSha :: Gen Sha
genSha = Sha <$> Gen.text (Range.linear 7 40) Gen.hexit
