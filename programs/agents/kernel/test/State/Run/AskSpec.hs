module State.Run.AskSpec (spec) where

import Data.Maybe (isJust)
import Data.Text qualified as Text
import Hedgehog (Gen, PropertyT, assert, cover, forAll, tripping, (===))
import Hedgehog.Gen qualified as Gen
import Hedgehog.Range qualified as Range
import State.Role (Rung (..))
import State.Run.Ask
import State.Run.Event (PlanCall (..), Shape (..))
import State.Run.EventGen (
    genOneLine,
    genProposal,
    genQId,
    genQuestion,
    genReading,
    oneLine,
    runId,
 )
import State.Run.Id (TaskId (..), breaksLine)
import Test.Hspec (Spec, describe, it, shouldBe)
import Test.Hspec.Hedgehog (hedgehog)

spec :: Spec
spec = describe "State.Run.Ask" $ do
    it "authority_table_is_total" $
        [ (kind, map (`authority` kind) [minBound .. maxBound])
        | kind <- [minBound .. maxBound]
        ]
            `shouldBe` table

    -- P17: a review, headless or not, never asks the user. Its lead keeps
    -- every question, however read, and forwards none of them.
    it "review_lead_answers_every_kind_itself" . hedgehog $ do
        (stage, above) <- forAll ((,) <$> Gen.enumBounded <*> genAbove)
        reading <- forAll Gen.enumBounded
        question <- forAll genQuestion
        ask (sendUp stage above) ReviewLead question.kind === AnswerSelf
        passOn ReviewLead reading question
            === Left
                (MustAnswer question.qid ReviewLead (raise question.kind reading))

    it "forward_all_handler_changes_nothing" . hedgehog $ do
        handler <- forAll genRung
        question <- forAll genQuestion
        (forwardAll `andThen` rung handler) question === rung handler question
        (rung handler `andThen` forwardAll) question === rung handler question

    -- #360's law Chain: the parent judges what the child forwards, as raised.
    -- Stated on the child's reading, not on its verdict: a child that rules or
    -- refuses decides alone; one that passes on, and may, hands the parent the
    -- question raised to its reading.
    it "handlers_compose" . hedgehog $ do
        (child@(_, _, _, reading), parent) <- forAll ((,) <$> genRung <*> genRung)
        question <- forAll genQuestion
        let raised = Question question.qid (raise question.kind reading.kind) question.text
            expected = case (reading.choice, rung child question) of
                (RuleOn _, alone) -> alone
                (PassOn, Left refusal) -> Left refusal
                (PassOn, Right _) -> rung parent raised
        cover
            2
            "the child raises what it forwards"
            (raisedBy (rung child question) question)
        (rung child `andThen` rung parent) question === expected

    it "andThen_is_associative" . hedgehog $ do
        (first, next, last') <- forAll ((,,) <$> genRung <*> genRung <*> genRung)
        question <- forAll genQuestion
        ((rung first `andThen` rung next) `andThen` rung last') question
            === (rung first `andThen` (rung next `andThen` rung last')) question

    it "no_event_retags_security" . hedgehog $ do
        rungs <- forAll (Gen.list (Range.linear 1 4) genRung)
        question <- forAll genSecurity
        case chain rungs question of
            Left _ -> pure ()
            Right (Ruled ruling) -> ruling.kind === Security
            Right (Forward forwarded) -> forwarded.kind === Security

    it "security_ruling_needs_basis" . hedgehog $ do
        handler <- forAll genRung
        question <- forAll genSecurity
        let verdict = rung handler question
        cover 5 "ruled" (isRuled verdict)
        holdsBasis verdict

    describe "triage" $ do
        it "refuses a ruling where the row forwards" $
            beforeConfirm Lead (Reading Design (RuleOn proposal)) (asking Design)
                `shouldBe` Left (MayNotRule qid Lead Design)

        it "refuses a Security ruling with no basis" $
            beforeConfirm
                Orchestrator
                (Reading Security (RuleOn proposal))
                (asking Security)
                `shouldBe` Left (NoBasis qid)

        it "accepts a Security ruling that names its basis" $
            fmap
                ruledBasis
                (beforeConfirm Orchestrator (Reading Security (RuleOn based)) (asking Security))
                `shouldBe` Right (Just (Obvious (oneLine "the user named the key")))

        it "never re-tags away from Security" $
            beforeConfirm Orchestrator (Reading Pick PassOn) (asking Security)
                `shouldBe` Right (Forward (asking Security))

        it "raises a question to Security, so the raised row decides" $
            beforeConfirm Lead (Reading Security PassOn) (asking Design)
                `shouldBe` Right (Forward (asking Security))

        it "refuses a forward of a Fact at the 10x, so no Fact reaches the user" $
            beforeConfirm Orchestrator (Reading Fact PassOn) (asking Fact)
                `shouldBe` Left (MustAnswer qid Orchestrator Fact)

        it
            "lets the engineer and the 10x forward a Pick, so the user's may cell is reachable"
            $ map
                (\role -> beforeConfirm role (Reading Pick PassOn) (asking Pick))
                [Lead, Orchestrator]
                `shouldBe` [Right (Forward (asking Pick)), Right (Forward (asking Pick))]

        it "refuses a forward at the user, the top of the chain" $
            beforeConfirm User (Reading Pick PassOn) (asking Pick)
                `shouldBe` Left (MustAnswer qid User Pick)

        it "refuses any choice on a kind the row never sees" $
            beforeConfirm User (Reading Fact (RuleOn proposal)) (asking Fact)
                `shouldBe` Left (NeverAskedOf User Fact)

        it "lets the LLM rule or forward where the row answers under a condition" $
            map
                ( \choice -> isRuled (beforeConfirm Orchestrator (Reading Design choice) (asking Design))
                )
                [RuleOn proposal, PassOn]
                `shouldBe` [True, False]

    describe "andThen" $ do
        it "lets the parent rule on what the child forwards" $
            fmap
                ruledQid
                ( ( beforeConfirm Lead (Reading Design PassOn)
                        `andThen` beforeConfirm Orchestrator (Reading Design (RuleOn proposal))
                  )
                    (asking Design)
                )
                `shouldBe` Right (Just qid)

        it "stops at the first ruling, so the parent never sees it" $
            fmap
                ruledQid
                ( ( beforeConfirm Lead (Reading Fact (RuleOn proposal))
                        `andThen` beforeConfirm User (Reading Fact PassOn)
                  )
                    (asking Fact)
                )
                `shouldBe` Right (Just qid)

    describe "ask" $ do
        it
            "sends a role's own question its row forwards to the user who started the run"
            $ ask (upFrom Planning (ByUser OwnPr)) Lead Design `shouldBe` Up TheUser

        it "hands a forwarded question back to the parent run" $
            ask
                ( upFrom
                    Planning
                    (ByRole (Parent (runId "p1") (InFan (Tasked (TaskId "t1")))) OwnPr ChildConfirms)
                )
                Lead
                Design
                `shouldBe` Up (ParentRun (runId "p1"))

        it "leaves a question the role's row may answer to the role" $
            ask (upFrom Planning (ByUser OwnPr)) Lead Fact `shouldBe` AnswerSelf

        it "forwards the engineer's Confirm at every Fuel: its row never answers it" $
            ask (upFrom Planning (ByUser OwnPr)) Lead Confirm `shouldBe` Up TheUser

        it
            "forwards the 10x's own Confirm: no confirmed breakdown exists yet for it to fit"
            $ ask (upFrom Planning (ByUser OwnPr)) Orchestrator Confirm `shouldBe` Up TheUser

        it "keeps a question bound for the user with the run once its plan is confirmed" $
            map
                (ask (upFrom Confirmed (ByUser OwnPr)) Lead)
                [Design, Scope, Confirm, Security, Stuck]
                `shouldBe` replicate 5 AnswerSelf

        it "still hands a confirmed run's question to the parent run or the caller" $
            map
                (\principal -> ask (upFrom Confirmed principal) Lead Design)
                [ ByRole (Parent (runId "p1") Direct) OwnPr ChildConfirms
                , ByCaller OwnPr
                ]
                `shouldBe` [Up (ParentRun (runId "p1")), Up TheCaller]

        it
            "never sends a confirmed run's question to the user, and changes nothing else"
            . hedgehog
            $ do
                principal <- forAll genPrincipal
                role <- forAll Gen.enumBounded
                kind <- forAll Gen.enumBounded
                let planning = ask (upFrom Planning principal) role kind
                cover 5 "bound for the user while planning" (planning == Up TheUser)
                ask (upFrom Confirmed principal) role kind === case planning of
                    Up TheUser -> AnswerSelf
                    other -> other

    describe "route" $ do
        it "keeps a question put to the user with the run once its plan is confirmed" $
            route ToUser (upFrom Confirmed (ByUser OwnPr)) Lead (asking Pick)
                `shouldBe` Right AnswerSelf

        it "still refuses a Fact put to the user, which the row answers" $
            route ToUser (upFrom Confirmed (ByUser OwnPr)) Lead (asking Fact)
                `shouldBe` Left (MustAnswer qid Lead Fact)

    describe "once the run's plan is confirmed under the user" $ do
        it "accepts a ruling the row forwards" $
            fmap
                ruledQid
                ( triage
                    (sendUp Confirmed TheUser)
                    Lead
                    (Reading Design (RuleOn proposal))
                    (asking Design)
                )
                `shouldBe` Right (Just qid)

        it "still refuses a Security ruling with no basis" $
            triage
                (sendUp Confirmed TheUser)
                Lead
                (Reading Security (RuleOn proposal))
                (asking Security)
                `shouldBe` Left (NoBasis qid)

        it "refuses a forward to the user" $
            triage (sendUp Confirmed TheUser) Lead (Reading Design PassOn) (asking Design)
                `shouldBe` Left (ConfirmedRules qid Design)

        it "still forwards to a parent run, which is not the user" $
            triage
                (sendUp Confirmed (ParentRun (runId "p1")))
                Lead
                (Reading Design PassOn)
                (asking Design)
                `shouldBe` Right (Forward (asking Design))

        it "still refuses a ruling the row forwards to a parent run" $
            triage
                (sendUp Confirmed (ParentRun (runId "p1")))
                Lead
                (Reading Design (RuleOn proposal))
                (asking Design)
                `shouldBe` Left (MayNotRule qid Lead Design)

    it "spells a question on one line as #360's wire format" $
        questionLine (Question qid Design (oneLine "change the data model?"))
            `shouldBe` "Design r7f2:3: change the data model?"

    it "writes a hand-back's first line, its run, then a line per ruling" $
        fmap
            (\ruling -> handback "READY https://example.test/pr/1" (runId "r7f2") [] [ruling])
            (rule (Up TheUser) Orchestrator Security (asking Security) based)
            `shouldBe` Right
                "READY https://example.test/pr/1\nRun: r7f2\nRuling r7f2:3 Security: yes - reversible - an hour - basis: obvious: the user named the key\n"

    it
        "lists a hand-back's IMPORTANT rulings first, marked, each weight in its order"
        $ fmap
            (handback "READY ref" (runId "r7f2") [])
            ( traverse
                (\(n, weight) -> rule (Up TheUser) Orchestrator Pick (pick n) proposal {weight})
                [(1, Routine), (2, Important), (3, Routine), (4, Important)]
            )
            `shouldBe` Right
                ( Text.unlines
                    [ "READY ref"
                    , "Run: r7f2"
                    , "Ruling IMPORTANT r7f2:2 Pick: yes - reversible - an hour"
                    , "Ruling IMPORTANT r7f2:4 Pick: yes - reversible - an hour"
                    , "Ruling r7f2:1 Pick: yes - reversible - an hour"
                    , "Ruling r7f2:3 Pick: yes - reversible - an hour"
                    ]
                )

    it "orders rulings by weight, Important first, each weight's order kept"
        . hedgehog
        $ do
            rulings <-
                forAll
                    ( Gen.list
                        (Range.linear 0 6)
                        ( Gen.mapMaybe
                            (either (const Nothing) Just)
                            (rule (Up TheUser) Orchestrator Pick <$> genQuestion <*> genProposal)
                        )
                    )
            let weighing weight = filter ((== weight) . (.proposal.weight))
                weights = map (.proposal.weight) (byWeight rulings)
            cover
                10
                "both weights"
                (all (\w -> not (null (weighing w rulings))) [Routine, Important])
            map (`weighing` byWeight rulings) [Important, Routine]
                === map (`weighing` rulings) [Important, Routine]
            assert (and (zipWith (>=) weights (drop 1 weights)))

    it "keeps every hand-back line one line" . hedgehog $ do
        question <- forAll genQuestion
        ruling <-
            forAll
                ( Gen.mapMaybe
                    (either (const Nothing) Just)
                    (rule (Up TheUser) Orchestrator Pick <$> genQuestion <*> genProposal)
                )
        assert (not (Text.any breaksLine (questionLine question)))
        let handbackLines = Text.lines (handback "READY ref" (runId "r7f2") [] [ruling])
        length handbackLines === 3
        filter (Text.any breaksLine) handbackLines === []

    it "refuses a line break in a line of text" $
        map
            (parseOneLine . ("a" <>) . Text.singleton)
            ['\n', '\v', '\f', '\r', '\x85', '\x2028', '\x2029']
            `shouldBe` replicate 7 Nothing

    it "parses a line back" . hedgehog $ do
        text <- forAll genOneLine
        tripping text oneLineText parseOneLine

    it "parses a question id back" . hedgehog $ do
        questionId <- forAll genQId
        tripping questionId qidText parseQId

    it "refuses a question id with no number, a bad number or a bad run" $
        map parseQId ["r7f2", "r7f2:", "r7f2:3x", "h:3", ":3"]
            `shouldBe` replicate 5 Nothing

    it "parses a kind's wire name back" . hedgehog $ do
        kind <- forAll Gen.enumBounded
        tripping kind kindName parseKind
  where
    qid = QId (runId "r7f2") 3
    asking kind = Question qid kind (oneLine "a question")
    pick n = Question (QId (runId "r7f2") n) Pick (oneLine "a question")
    beforeConfirm = triage (sendUp Planning TheUser)
    upFrom stage principal = sendUp stage (deliver principal)
    proposal =
        Proposal
            (oneLine "yes")
            (oneLine "reversible")
            (oneLine "an hour")
            Nothing
            Routine
    based = proposal {basis = Just (Obvious (oneLine "the user named the key"))}

{- | #360's table, a row per kind, a column per rung: Worker, Lead, ReviewLead,
Orchestrator, User. The review-lead's column is P17's.
-}
table :: [(Kind, [Rule])]
table =
    [ (Fact, [Forwards, Answers, Answers, Answers, NeverAsked])
    , (Pick, [Forwards, Answers, Answers, Answers, Answers])
    , (Design, [Forwards, Forwards, Answers, AnswersIf RuleTest, Answers])
    , (Scope, [Forwards, Forwards, Answers, AnswersIf RuleTest, Answers])
    ,
        ( Confirm
        , [Forwards, Forwards, Answers, AnswersIf FitsBreakdown, Answers]
        )
    ,
        ( Security
        , [Forwards, Forwards, Answers, AnswersIf ObviousOrAnswered, Answers]
        )
    , (Stuck, [Forwards, Forwards, Answers, AnswersIf OneRetry, Answers])
    ]

genSecurity :: Gen Question
genSecurity = (\q -> Question q.qid Security q.text) <$> genQuestion

-- | A role at its run's stage, under whoever is above it, and how it reads every question it gets: a handler, shown.
genRung :: Gen (PlanStage, Above, Rung, Reading)
genRung = (,,,) <$> Gen.enumBounded <*> genAbove <*> Gen.enumBounded <*> genReading

genAbove :: Gen Above
genAbove = Gen.element [TheUser, ParentRun (runId "p1"), TheCaller]

genPrincipal :: Gen Principal
genPrincipal =
    Gen.element
        [ ByUser OwnPr
        , ByRole (Parent (runId "p1") Direct) OwnPr ChildConfirms
        , ByCaller OwnPr
        ]

rung :: (PlanStage, Above, Rung, Reading) -> Handler
rung (stage, above, role, reading) = triage (sendUp stage above) role reading

-- | A question climbing these rungs, the asker's own first.
chain :: [(PlanStage, Above, Rung, Reading)] -> Handler
chain = foldr (andThen . rung) forwardAll

holdsBasis :: Either Refusal Verdict -> PropertyT IO ()
holdsBasis = \case
    Right (Ruled ruling) -> assert (isJust ruling.proposal.basis)
    Right (Forward _) -> pure ()
    Left _ -> pure ()

raisedBy :: Either Refusal Verdict -> Question -> Bool
raisedBy verdict question = case verdict of
    Right (Forward forwarded) -> forwarded /= question
    Right (Ruled _) -> False
    Left _ -> False

isRuled :: Either Refusal Verdict -> Bool
isRuled = \case
    Right (Ruled _) -> True
    Right (Forward _) -> False
    Left _ -> False

ruledBasis :: Verdict -> Maybe Basis
ruledBasis = \case
    Ruled ruling -> ruling.proposal.basis
    Forward _ -> Nothing

ruledQid :: Verdict -> Maybe QId
ruledQid = \case
    Ruled ruling -> Just ruling.qid
    Forward _ -> Nothing
