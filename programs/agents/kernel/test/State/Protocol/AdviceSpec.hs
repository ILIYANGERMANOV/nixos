module State.Protocol.AdviceSpec (spec) where

import Data.Foldable (toList)
import Data.List.NonEmpty (NonEmpty (..))
import Data.List.NonEmpty qualified as NonEmpty
import Data.Map.Strict qualified as Map
import Data.Set qualified as Set
import Data.Text (Text)
import Data.Text qualified as Text
import Doubles.Gh (printedPr)
import Hedgehog (Gen, assert, cover, evalEither, forAll, (===))
import Hedgehog.Gen qualified as Gen
import Hedgehog.Range qualified as Range
import State.Category.Flow (scopePath)
import State.Category.Fuel (Fuel (..))
import State.Protocol.Advice
import State.Protocol.Handback (tokenWordText)
import State.Protocol.Record (Option (..), commandOption, spawnChildOption)
import State.Role (Rung (Lead))
import State.Run.Ask (
    Above (..),
    Kind (..),
    OneLine,
    Proposal (..),
    QId (..),
    Question (..),
    Refusal (MustAnswer),
    Route (..),
    Weight (..),
 )
import State.Run.Ask qualified as Ask (deliver)
import State.Run.Event hiding (Stopped)
import State.Run.Event qualified as Event (Start (..))
import State.Run.EventGen (
    corrected,
    fuelSet,
    genAction,
    genAgentGone,
    genRunFlow,
    genSaid,
    genSha,
    genShape,
    genStart,
    genStopgapEvent,
    genTaskState,
    genText,
    logOf,
    oneLine,
    run,
    runId,
    start,
    started,
 )
import State.Run.Fold (
    RunState (..),
    Triaging (..),
    Worker (..),
    WorkerNode (..),
    replay,
 )
import State.Run.RunGen (
    architectGraph,
    childOf,
    childSpawned,
    commit,
    enoughIn,
    finalized,
    flowGraph,
    g,
    genAccepted,
    givenPrompt,
    happyPath,
    loadSteps,
    pickOf,
    plainTask,
    refTo,
    resumeTail,
    runAt,
    runOf,
    runUnder,
    securityGraph,
    securityScope,
    sha,
    skipOf,
    spawnPrompt,
    spawnedIn,
    tenXAt,
    tenXGraph,
    tenXReplay,
    ticketUrl,
    ticketWritten,
 )
import State.Run.Work qualified as Work
import State.Run.Work.Task qualified as Task
import State.Step.Build (Outcome (..))
import State.Step.Gather (Outcome (..))
import State.Step.Plan (Outcome (..))
import State.Step.Review (Outcome (..))
import State.Step.Ship (Outcome (..))
import State.Step.Ticket (Outcome (..))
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
spec = describe "State.Protocol.Advice" $ do
    steps <- runIO loadSteps
    let next facts state =
            commandsOnly
                (advise steps (flowGraph (runFlowName state.start.flow)) facts state).action
        explainedAt state =
            explained
                Nothing
                state.start
                (advise steps (flowGraph (runFlowName state.start.flow)) noFacts state)

    it "advice_is_equal_under_any_principal_of_one_task_shape_up_to_delivery"
        . hedgehog
        $ do
            events <- forAll genAccepted
            facts <- forAll genFacts
            one <- forAll genStart
            other <- forAll genStart
            -- One task shape for both: a round on an existing PR skips ready by its shape, not by who asks.
            let under from =
                    runUnder
                        start
                            { principal = confirming (shapedAs one.principal from.principal)
                            , interface = from.interface
                            }
                        events
                decided state = (due facts state, advise steps g facts state)
            decided (under one) === decided (under other)

    it "advice_is_equal_with_or_without_stopgaps" . hedgehog $ do
        events <- forAll genAccepted
        facts <- forAll genFacts
        stopgaps <-
            forAll
                ( Gen.list
                    (Range.linear 1 10)
                    ((,) <$> Gen.int (Range.linear 0 (length events)) <*> genStopgapEvent)
                )
        -- Each stopgap event goes in at its drawn place among the run's events.
        let withStopgaps =
                foldr (\(i, stopgap) es -> take i es <> [stopgap] <> drop i es) events stopgaps
            decided state = (due facts state, advise steps g facts state)
        decided (runUnder start withStopgaps) === decided (runUnder start events)

    describe "pullRequestOf" $ do
        it "reads back the PR gh prints" . hedgehog $ do
            pr <- forAll genPullRequest
            pullRequestOf (printedPr pr) === Right (Just pr)

        it "reads gh's no-PR failure as no PR" $
            pullRequestOf (PrViewFailed "no pull requests found for branch \"b\"\n")
                `shouldBe` Right Nothing

        it "says why GitHub was not read" $
            map
                pullRequestOf
                [ PrViewTimedOut 10
                , PrViewFailed
                    "error connecting to api.github.com\ncheck your internet connection\n"
                , PrViewPrinted
                    "{\"url\":\"u\",\"baseRefName\":\"main\",\"baseRefOid\":\"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa\",\"headRefName\":\"b\",\"isDraft\":false,\"state\":\"LOCKED\"}"
                ]
                `shouldBe` [ Left "gh pr view timed out after 10s"
                           , Left "gh pr view: error connecting to api.github.com"
                           , Left "gh pr view printed no PR: Error in $: unknown PR state LOCKED"
                           ]

    describe "prRef" $ do
        it "reads the PR a review reviews by its URL, whatever its shape" . hedgehog $ do
            shape <- forAll genShape
            url <- forAll (Url <$> genText)
            cover 10 "a round" (shape /= OwnPr)
            cover 10 "its own PR" (shape == OwnPr)
            prRef (Reviews (ReviewsPr url)) shape === PrAt url

        it "reads the branch's PR for any other run of its own PR" . hedgehog $ do
            flow <- forAll genFlowNamingNoPr
            prRef flow OwnPr === BranchPr

        it "reads a round's PR by its URL for any other run" . hedgehog $ do
            flow <- forAll genFlowNamingNoPr
            url <- forAll (Url <$> genText)
            prRef flow (RoundOn url) === PrAt url

    describe "fuel" $ do
        it "advises a root's Fuel step first, the user asked only when no Fuel is given" $
            (\advice -> (commandsOnly advice.action, last (Text.lines advice.prompt)))
                (advise steps g noFacts (runAt []))
                `shouldBe` ( offering ["state record fuel.set <fuel>"]
                           , "No Fuel given yet: take your brief's or the request's Fuel line; with none, ask the user once: low, balanced, max."
                           )

    describe "gather" $ do
        it
            "offers each action and enough at the gather's pick, each by its pick and where it leads"
            $ explainedAt (runAt (knobs Balanced)) `shouldBe` gatherPick

        it
            "says the research pick spawns a researcher in the background where the interface can"
            $ last
                ( explained
                    Nothing
                    start {interface = Set.insert Background start.interface}
                    (advise steps g noFacts (runAt (knobs Balanced)))
                )
                `shouldBe` "  state record gather.research - on to gather/research, which spawns a researcher in the background"

        it
            "says the research pick spawns a researcher by the spawner tool in a run whose spawner spawns"
            $ last
                ( explained
                    (Just (SpawnerTool "spawn_agents"))
                    start
                        { flow = Reviews (ReviewsFrom (Branch "main"))
                        , principal = ByUser OwnPr
                        , interface = Set.fromList [Background, Spawner]
                        }
                    (advise steps g noFacts (runAt (knobs Balanced)))
                )
                `shouldBe` "  state record gather.research - on to gather/research, which spawns a researcher by spawn_agents"

        it
            "advises a researcher's spawn at the research state, the hook recording it, as its SPAWN says"
            $ do
                explained
                    Nothing
                    child
                    (advise steps g noFacts (runAt (knobs Balanced <> [pickResearch])))
                    `shouldBe` [ "at gather/research: a step a researcher subagent runs"
                               , "next: spawn it with the task below, then state next"
                               , "if a hook missed: after the spawn, if state next does not count it running, run state record gather/research.spawned once; at its hand-back, if you recorded its spawn by hand or state next still counts it running, pipe it into state handback researcher, or echo FAILED \"<why>\" | state handback researcher if it died with none"
                               , "outcomes:"
                               , "  spawned - back to gather, the gather loop's next round"
                               ]
                deliver Nothing child (Spawn (AgentRole "researcher") Nothing)
                    `shouldBe` "SPAWN researcher background: no"

        it
            "prints each action's task on its own line, so the researcher's reads apart from the interview's"
            $ length (Text.lines (advise steps g noFacts (runAt (knobs Balanced))).prompt)
                `shouldBe` 2

        it "advises the 10x's gather as the engineer's, with no Fuel ask" $
            next noFacts tenXStarted `shouldBe` choosing

        it "waits at the researchers' await after enough while a researcher is open" $
            next
                noFacts
                (runAt (knobs Balanced <> researched <> [Took mempty (pickOf "gather" "enough")]))
                `shouldBe` offering ["end your turn"]

        it "offers enough again once every researcher handed back" $
            explainedAt
                ( runAt
                    ( knobs Balanced
                        <> researched
                        <> [ stepTook ResearchHandedBack
                           , SpanEnded
                                (SpanId (fromIntegral (length (knobs Balanced <> researched))))
                                (NoHandback Nothing)
                                unreported
                                Nothing
                           ]
                    )
                )
                `shouldBe` explainedAt (runAt (knobs Balanced))

        it "asks the user whether to go on once the questions are used up" $
            next noFacts (runAt (knobs Balanced <> questions 60))
                `shouldBe` Ask Stuck "Interview questions: 60 of 60 used, none left: go on?"

        it
            "asks the user whether to go on at the questions' end, after a Stuck question before it"
            $ do
                let stuckFirst =
                        [ Asked (Asking goOn gathering Itself) mempty
                        , Forwarded goOn.qid TheUser
                        , Answered goOn.qid (Chose "yes") TheUser
                        ]
                next noFacts (runAt (knobs Balanced <> stuckFirst <> questions 60))
                    `shouldBe` Ask Stuck "Interview questions: 60 of 60 used, none left: go on?"

        it "asks the user whether to go on once the researchers are used up" $
            next noFacts (runAt (knobs Low <> researched))
                `shouldBe` Ask Stuck "Researchers: 1 of 1 used, none left: go on?"

        it "extends on the user's yes, or ends the gather" $ do
            let onStuck =
                    knobs Balanced
                        <> questions 60
                        <> [ Asked (Asking goOn gathering Itself) mempty
                           , Forwarded goOn.qid TheUser
                           , Answered goOn.qid (Chose "yes") TheUser
                           ]
            next noFacts (runAt onStuck)
                `shouldBe` offering
                    [ "state record gather.enough"
                    , "state record gather.research"
                    , "state record extend <why>"
                    ]
            next noFacts (runAt (onStuck <> [Extended "the user goes on"]))
                `shouldBe` choosing

    it "names where a spawned step's outcomes lead, for the hook records them" $
        explainedAt
            ( runAt
                ( knobs Balanced
                    <> take 24 happyPath
                    <> [ stepTook (ReviewRows sha)
                       , stepTook (PickLoop (Picks Set.empty Map.empty))
                       , stepTook (FixDone commit)
                       ]
                )
            )
            `shouldBe` [ "at re_review: a step a review-lead subagent runs"
                       , "next: spawn it with the task below, then state next"
                       , "if a hook missed: at its hand-back, if you recorded its spawn by hand or state next still counts it running, pipe it into state handback review-lead, or echo FAILED \"<why>\" | state handback review-lead if it died with none"
                       , "outcomes:"
                       , "  clean - on to describe"
                       , "  rows - back to pick, the fix loop's next round"
                       ]

    it
        "advises spawning the child review run at the review fork, its init moving the run on"
        $ next noFacts (runAt (knobs Balanced <> take 24 happyPath))
            `shouldSatisfy` offers (== ["state brief review-lead"])

    it
        "says the review fork's child spawns in the foreground where the interface has no background"
        $ explainedAt (runAt (knobs Balanced <> take 24 happyPath))
            `shouldSatisfy` any
                ( \line ->
                    "  state brief review-lead - " `Text.isPrefixOf` line
                        && " a review-lead with it in the foreground" `Text.isSuffixOf` line
                )

    describe "pick" $ do
        it "offers pick.loop while a re-review is left" $
            next noFacts (atPick Balanced [])
                `shouldSatisfy` offers (any ("state record pick.loop" `Text.isPrefixOf`))

        it "offers only pick.final once no re-review is left" $
            next noFacts (atPick Low looped)
                `shouldSatisfy` offers (all ("state record pick.final" `Text.isPrefixOf`))

        it "offers pick.final beside the fixer at a stuck fix once Stuck was asked" $ do
            let stuckAt asked =
                    atPick
                        Balanced
                        ( looped
                            <> [stepTook (PickLoop (Picks (Set.singleton (Label "A")) Map.empty))]
                            <> asked
                        )
                finalLeads = filter ("pick.final" `Text.isInfixOf`) . explainedAt . stuckAt
            map
                finalLeads
                [ []
                , ruledStuck "stop"
                ]
                `shouldBe` [ []
                           ,
                               [ "  state record pick.final [--row <label>]... [--verdict R<number>=<met|not-met|unverified>]... - on to describe"
                               ]
                           ]

        it
            "offers pick.final beside the re-review once Stuck was answered at fix in this round"
            $ filter
                ("pick.final" `Text.isInfixOf`)
                ( explainedAt
                    ( atPick
                        Balanced
                        (stuckRounds ["A"] ["A"] <> ruledStuck "go on" <> [fixDone])
                    )
                )
                `shouldBe` [ "  state record pick.final [--row <label>]... [--verdict R<number>=<met|not-met|unverified>]... - on to describe"
                           ]

        it "stuck_is_asked_once_a_round" . hedgehog $ do
            same <- forAll (Gen.element ["A", "B", "C"])
            first <- forAll (Gen.subsequence ["A", "B", "C"])
            second <- forAll (Gen.subsequence ["A", "B", "C"])
            third <- forAll (Gen.subsequence ["A", "B", "C"])
            answer <- forAll (Gen.element ["go on", "stop", "change course"])
            let answered = stuckRounds (same : first) (same : second) <> ruledStuck answer
                isStuck = \case
                    Ask Stuck _ -> True
                    _ -> False
            -- The round goes on from fix to re-review: its Stuck question stays answered.
            isStuck (next noFacts (atPick Max (answered <> [fixDone]))) === False
            -- The re-review's rows start the next round: still stuck, it is asked again.
            isStuck
                (next noFacts (atPick Max (answered <> fixed <> [picked (same : third)])))
                === True

    describe "confirm" $ do
        it "asks Confirm at confirm" $
            next noFacts atConfirm `shouldSatisfy` \case
                Ask Confirm _ -> True
                _ -> False

        it "asks Confirm once, then advises its outcome" $ do
            let (question, asked, _) = byRow atConfirm Confirm (oneLine "the plan holds?")
                answered =
                    runAt
                        ( knobs Balanced
                            <> take 14 happyPath
                            <> asked
                            <> [Answered question.qid (Chose "confirmed") TheUser]
                        )
            next noFacts answered
                `shouldBe` offering
                    [ "state record confirm.confirmed"
                    , "state record confirm.adjusted"
                    , "state record confirm.questions"
                    ]

        it "asks Confirm again once questions take the plan back through present" $ do
            let (question, asked, _) = byRow atConfirm Confirm (oneLine "the plan holds?")
                again =
                    runAt
                        ( knobs Balanced
                            <> take 14 happyPath
                            <> asked
                            <> [ Answered question.qid (Chose "questions") TheUser
                               , stepTook ConfirmQuestions
                               , stepTook PresentDone
                               ]
                        )
            next noFacts again `shouldSatisfy` \case
                Ask Confirm _ -> True
                _ -> False

        it "still asks Confirm past the 20th question, and extend grants 20 more" $ do
            let atQuestion n = runAt (knobs Balanced <> take 14 happyPath <> questioned n)
                extended = questioned 20 <> [Extended "the user goes on"]
            ( next noFacts (atQuestion 19)
                , next noFacts (atQuestion 20)
                , concatMap
                    (spentOf "Questions")
                    [atQuestion 20, runAt (knobs Balanced <> take 14 happyPath <> extended)]
                )
                `shouldBe` ( Ask Confirm "the presented plan: confirmed, or adjusted, or questions?"
                           , Ask Confirm "the presented plan: confirmed, or adjusted, or questions?"
                           , ["Questions: 20 of 20 used, none left", "Questions: 0 of 20 used, 20 left"]
                           )

        it
            "offers extend before the exits once Confirm is answered at the questions' cap"
            $ do
                let atCap = runAt (knobs Balanced <> take 14 happyPath <> questioned 20)
                    (question, asked, _) = byRow atCap Confirm (oneLine "the plan holds?")
                    answered =
                        runAt
                            ( knobs Balanced
                                <> take 14 happyPath
                                <> questioned 20
                                <> asked
                                <> [Answered question.qid (Chose "questions") TheUser]
                            )
                commandsOnly (next noFacts answered)
                    `shouldBe` offering
                        [ "state record extend <why>"
                        , "state record confirm.adjusted"
                        , "state record confirm.confirmed"
                        ]

        it
            "asks Confirm no second time once extend follows its answer at the questions' cap"
            $ do
                let atCap = runAt (knobs Balanced <> take 14 happyPath <> questioned 20)
                    (question, asked, _) = byRow atCap Confirm (oneLine "the plan holds?")
                    extended =
                        runAt
                            ( knobs Balanced
                                <> take 14 happyPath
                                <> questioned 20
                                <> asked
                                <> [ Answered question.qid (Chose "questions") TheUser
                                   , Extended "the user asks questions first"
                                   ]
                            )
                commandsOnly (next noFacts extended)
                    `shouldBe` offering
                        [ "state record confirm.confirmed"
                        , "state record confirm.adjusted"
                        , "state record confirm.questions"
                        ]

        it
            "shows the correction at gather and plan, and no more once the plan is written"
            $ do
                let adjusted =
                        knobs Balanced
                            <> take 14 happyPath
                            <> [stepTook ConfirmAdjusted, stepTook (AdjustDone fewer)]
                map
                    (replanned . runAt)
                    [adjusted, adjusted <> take 7 happyPath, adjusted <> take 8 happyPath]
                    `shouldBe` [[shownFewer], [shownFewer], []]

    describe "the architect" $ do
        let architectRun = architectOf . (knobs Balanced <>)
        it "asks the architect's Fuel first, as the engineer's" $
            next noFacts (architectOf []) `shouldBe` next noFacts (runAt [])

        it
            "offers each talk action and enough at its one pick"
            $ next noFacts (architectRun [])
                `shouldBe` offering
                    [ "state record architect.discuss"
                    , "state record architect.enough"
                    , "state record architect.explain"
                    , "state record architect.finalize"
                    , "state record architect.prompt"
                    , "state record architect.research"
                    , "state record architect.review"
                    ]

        it "runs an explain inline, back to the pick" $
            next noFacts (architectRun [Took mempty (pickOf "architect" "explain")])
                `shouldBe` offering ["state record explain.done"]

        it "spawns a review-lead at review" $
            next noFacts (architectRun [Took mempty (pickOf "architect" "review")])
                `shouldBe` Spawn (AgentRole "review-lead") Nothing

        it "opens finalize at derisk's pick, as the engineer's derisk" $
            next noFacts (architectRun [Took mempty (pickOf "architect" "finalize")])
                `shouldBe` offering
                    [ "state record derisk.enough"
                    , "state record derisk.interview"
                    , "state record derisk.research"
                    ]

        it "adopts a confirmed design by itself, then offers its delivery" $
            let confirmed = architectRun (init (finalized "design.md"))
             in (due noFacts confirmed, next noFacts (architectRun (finalized "design.md")))
                    `shouldBe` ( Just (stepTook AdoptDone)
                               , offering
                                    [ "state record deliver.doc"
                                    , "state record deliver.issue"
                                    , "state record deliver.notes"
                                    ]
                               )

        {- Every entry point (state next, state ask, resume, the spawn hook)
        commits what 'due' names until it names nothing ("State.Cli.Shell"'s
        settledRun), with GitHub's facts or none: so each entry here is one
        such settle, under its own facts.
        -}
        it "appends_adopt_done_once_however_many_entry_points_settle_a_confirmed_design"
            . hedgehog
            $ do
                talk <-
                    concat
                        <$> forAll
                            ( Gen.list
                                (Range.linear 0 3)
                                ( Gen.element
                                    [ [Took mempty (pickOf "architect" "explain"), stepTook ExplainDone]
                                    , ticketWritten
                                    ]
                                )
                            )
                entries <-
                    forAll (Gen.list (Range.linear 1 4) (Gen.choice [pure nothingRead, genFacts]))
                let confirmed = knobs Balanced <> talk <> init (finalized "design.md")
                    adopts = length . filter (== stepTook AdoptDone)
                    -- Bounded, so a 'due' that never settles fails rather than hangs.
                    settle facts = go (10 :: Int)
                      where
                        go 0 events = events
                        go n events = case due facts (architectOf events) of
                            Nothing -> events
                            Just event -> go (n - 1) (events <> [event])
                    settled = foldl (flip settle) confirmed entries
                adopts settled - adopts confirmed === 1
                settle nothingRead settled === settled

        it "writes the issue at the ticket step, its url recorded" $
            next
                noFacts
                (architectRun (finalized "design.md" <> [Took mempty (pickOf "deliver" "issue")]))
                `shouldBe` offering ["state record ticket.written <url>"]

        it "writes a doc, its path recorded" $
            next
                noFacts
                (architectRun (finalized "design.md" <> [Took mempty (pickOf "deliver" "doc")]))
                `shouldBe` offering ["state record doc.written <path>"]

        it "asks which prompt to write: an engineer's or a 10x's" $
            next noFacts (architectRun [Took mempty (pickOf "architect" "prompt")])
                `shouldBe` offering
                    [ "state record prompt_kind.10x"
                    , "state record prompt_kind.engineer"
                    ]

        it
            "asks whether to give an engineer's prompt or spawn on it, then has it written"
            $ let engineerPrompt =
                    [ Took mempty (pickOf "architect" "prompt")
                    , Took mempty (pickOf "prompt_kind" "engineer")
                    ]
                  how way = engineerPrompt <> [Took mempty (pickOf "prompt_how" way)]
               in ( next noFacts (architectRun engineerPrompt)
                  , next noFacts (architectRun (how "give"))
                  , next noFacts (architectRun (how "spawn"))
                  )
                    `shouldBe` ( offering
                                    [ "state record prompt_how.give"
                                    , "state record prompt_how.spawn"
                                    ]
                               , offering ["state record brief.written <path>"]
                               , offering ["state record spawn/brief.written <path>"]
                               )

        it "briefs a child engineer on its prompt, with no confirm" $
            next noFacts (architectRun spawnPrompt)
                `shouldBe` offering ["state brief engineer"]

        it "gives a second engineer's prompt after a spawn with no extend" $
            next
                noFacts
                ( architectRun
                    (spawnPrompt <> [childSpawned] <> givenPrompt <> take 3 givenPrompt)
                )
                `shouldBe` offering ["state record brief.written <path>"]

        it "gives a 10x's prompt only, back at the talk once written" $
            let tenX =
                    [ Took mempty (pickOf "architect" "prompt")
                    , Took mempty (pickOf "prompt_kind" "10x")
                    ]
             in ( next noFacts (architectRun tenX)
                , next
                    noFacts
                    (architectRun (tenX <> [tookIn (scopePath "10x") (BriefWritten "/n/p.md")]))
                )
                    `shouldBe` ( offering ["state record 10x/brief.written <path>"]
                               , next noFacts (architectRun [])
                               )

        it "ends with no ticket on enough, naming its notes file" $
            next noFacts (architectRun (enoughIn "architect"))
                `shouldBe` Done (ArchitectEnd architectNotes Nothing [])

        it "ends naming its notes file and the ticket's url it wrote" $
            next noFacts (architectRun (ticketWritten <> enoughIn "architect"))
                `shouldBe` Done (ArchitectEnd architectNotes (Just ticketUrl) [])

        it
            "tells the discussion to send its Explain message before each question, in the same turn"
            $ ( advise
                    steps
                    architectGraph
                    noFacts
                    (architectRun [Took mempty (pickOf "architect" "discuss")])
              ).prompt
                `shouldSatisfy` any
                    ( \line ->
                        "Discuss:" `Text.isPrefixOf` line
                            && "First send the Explain message" `Text.isInfixOf` line
                            && "then the question as text" `Text.isInfixOf` line
                            && "in the same turn" `Text.isInfixOf` line
                    )
                    . Text.lines

    it "names a subagent's role with its article" $
        map
            (Text.isPrefixOf "at refactor: a step a refactorer subagent runs")
            (take 1 (explainedAt (runAt (knobs Balanced <> take 23 happyPath))))
            `shouldBe` [True]

    it "advises a scoped step's outcomes under their qualified names" $ do
        let atSecurityPick =
                either (error . show) id . replay securityGraph . logOf $
                    started
                        :| [ stepTook (ReviewRows sha)
                           , stepTook (PickFinal (Picks Set.empty Map.empty))
                           , tookIn securityScope (ReviewRows sha)
                           ]
        commandsOnly (advise steps securityGraph noFacts atSecurityPick).action
            `shouldBe` offering
                [ "state record security/pick.final [--row <label>]... [--verdict R<number>=<met|not-met|unverified>]..."
                , "state record security/pick.loop [--row <label>]... [--verdict R<number>=<met|not-met|unverified>]..."
                ]

    describe "due" $ do
        it "records nothing at the gather's choice" $
            due noFacts (runAt (knobs Low)) `shouldBe` Nothing

        it "skips the refactor at or below its changed lines" $
            due noFacts {changedLines = Just 100} atRefactor
                `shouldBe` Just (Took mempty (skipOf "refactor"))

        it
            "runs the refactor above its changed lines, and leaves it to the agent when they are unknown"
            $ map
                (\changed -> due noFacts {changedLines = changed} atRefactor)
                [Just 101, Nothing]
                `shouldBe` [Just (Took mempty (runOf "refactor")), Nothing]

        it "says what decides the refactor when its changed lines are unknown" $
            skippable atRefactor
                `shouldBe` ["Balanced: skip it at or below 100 changed lines, else run it"]

        it "records the draft PR GitHub already has" $
            due
                withPr {pr = Just (prOf IsDraft)}
                (runAt (knobs Balanced <> take 15 happyPath))
                `shouldBe` Just (stepTook (DraftDone draftPr))

        it "takes a merged or closed PR on the branch for an old one, not the draft" $
            [ due
                withPr {pr = Just (prOf over)}
                (runAt (knobs Balanced <> take 15 happyPath))
            | over <- [IsMerged, IsClosed]
            ]
                `shouldBe` [Nothing, Nothing]

        it "waits on CI on the engineer's own PR, by its url" $
            next withPr (runAt (knobs Balanced <> take 28 happyPath))
                `shouldBe` AwaitOn (CiOn (PrsKnown (prUrl :| [])))

        it "records ready once GitHub says the PR is ready" $
            due withPr {pr = Just (prOf IsReady)} atReady
                `shouldBe` Just (stepTook (ReadyDone prUrl))

        it "asks the user to confirm a user's round's plan, as before targets" $ do
            let roundAtConfirm = runUnder userRound (knobs Balanced <> take 14 happyPath)
            (due withPr roundAtConfirm, next withPr roundAtConfirm)
                `shouldSatisfy` \case
                    (Nothing, Ask Confirm _) -> True
                    _ -> False

        it
            "records a user's round's PR in review as its draft, and skips ready though GitHub says it is ready"
            $ [ due
                    withPr {pr = Just (prOf IsReady)}
                    (runUnder userRound (knobs Balanced <> take n happyPath))
              | n <- [15, 29]
              ]
                `shouldBe` [Just (stepTook (DraftDone draftPr)), Just (stepTook (ReadySkipped prUrl))]

    describe "the 10x's fan-out" $ do
        let t1 = plainTask "t1" []
            t2 = plainTask "t2" []
            heavy name = (plainTask name []) {heavy = True}
            asks = Question (QId (runId "c1") 1) Design (oneLine "which store?")
            fromChild =
                [ Spawned (childOf "c1" "t1")
                , HandedBack (runId "c1") Nothing (AsksUp asks.qid)
                , Asked (Asking asks (StateName "engineers") (ChildRun (runId "c1"))) mempty
                ]
        it "spawns the next free task" $
            next noFacts (tenXAt (t1 :| [t2]) [Spawned (childOf "c1" "t1")])
                `shouldBe` Spawn (AgentRole "engineer") (Just (ForTask (TaskId "t2")))
        it "offers a 10x child at its fork, where the architect's offers none" $
            map
                ( \lead ->
                    "state brief 10x" `Text.isInfixOf` (spawnChildOption lead EngineerFlow).means
                )
                [TenXFlow, ArchitectFlow]
                `shouldBe` [True, False]
        it
            "has a child that ended unrecorded handed back first, one it holds finished never"
            $ [ next
                    noFacts {ended = [runId "c1"]}
                    (tenXAt (t1 :| [t2]) (Spawned (childOf "c1" "t1") : said))
              | said <-
                    [[], [HandedBack (runId "c1") Nothing (Finished (oneLine "done") Routine)]]
              ]
                `shouldBe` [ offering ["state handback engineer"]
                           , offering ["state record task t1 review <url>"]
                           ]
        it "spawns a second heavy task while one runs" $
            next noFacts (tenXAt (heavy "t1" :| [heavy "t2"]) [Spawned (childOf "c1" "t1")])
                `shouldBe` Spawn (AgentRole "engineer") (Just (ForTask (TaskId "t2")))
        it "awaits a dependency's merge, not a park of its dependent" $ do
            let reviewed =
                    [ Spawned (childOf "c1" "t1")
                    , HandedBack (runId "c1") Nothing (Finished (oneLine "PR #1") Routine)
                    , TaskMoved (refTo "t1") (InReview prUrl)
                    ]
            map
                (next noFacts . tenXAt (t1 :| [plainTask "t2" ["t1"]]))
                [reviewed, reviewed <> [TaskMoved (refTo "t1") (Merged prUrl)]]
                `shouldBe` [ AwaitMerge ((TaskId "t1", Just prUrl) :| [])
                           , Spawn (AgentRole "engineer") (Just (ForTask (TaskId "t2")))
                           ]
        it "stops the run at merge once every task is parked" $
            next
                noFacts
                ( tenXAt
                    (t1 :| [t2])
                    [ TaskMoved (refTo "t1") (Parked "out of scope" Nothing)
                    , TaskMoved (refTo "t2") (Parked "not needed" Nothing)
                    ]
                )
                `shouldBe` offering ["state stop blocked \"all tasks parked\""]
        it "waits on the children while a task's dependencies run" $
            next
                noFacts
                (tenXAt (t1 :| [plainTask "t2" ["t1"]]) [Spawned (childOf "c1" "t1")])
                `shouldBe` AwaitChildren (TaskId "t1" :| [])
        it "spawns the next task once a spawn is recorded, never the same task twice" $
            map
                (next noFacts . tenXAt (t1 :| [t2]))
                [ [Spawning (refTo "t1")]
                , [Spawning (refTo "t1"), Spawning (refTo "t2")]
                ]
                `shouldBe` [ Spawn (AgentRole "engineer") (Just (ForTask (TaskId "t2")))
                           , AwaitChildren (TaskId "t1" :| [TaskId "t2"])
                           ]
        it
            "resumes the next child once a resume is recorded, never the same child twice"
            $ do
                let asks2 = Question (QId (runId "c2") 1) Design (oneLine "which queue?")
                    both =
                        fromChild
                            <> [ RuledOn asks.qid ruling
                               , Spawned (childOf "c2" "t2")
                               , HandedBack (runId "c2") Nothing (AsksUp asks2.qid)
                               , Asked (Asking asks2 (StateName "engineers") (ChildRun (runId "c2"))) mempty
                               , RuledOn asks2.qid ruling
                               ]
                map
                    (next noFacts . tenXAt (t1 :| [t2]))
                    [ both <> [Resumed (runId "c1") Nothing]
                    , both
                        <> [Resumed (runId "c1") Nothing, Resumed (runId "c2") Nothing]
                    ]
                    `shouldBe` [ Resume (runId "c2") "with the answer to c2:1: confirmed"
                               , AwaitChildren (TaskId "t1" :| [TaskId "t2"])
                               ]
        it "sends a child lost at a restart again, and waits on it once resumed" $ do
            let lost = [Spawned (childOf "c1" "t1"), Restarted]
            map
                (next noFacts . tenXAt (t1 :| []))
                [lost, lost <> [Resumed (runId "c1") Nothing]]
                `shouldBe` [ Resume (runId "c1") "lost at a restart: a fresh engineer with its spawn prompt"
                           , AwaitChildren (TaskId "t1" :| [])
                           ]
        it
            "sends a child whose agent is gone a fresh agent, saying why, and waits on it once resumed"
            $ do
                let spawned = [Spawned (childOf "c1" "t1")]
                map
                    (next noFacts . tenXAt (t1 :| []))
                    [ spawned <> [Gone (runId "c1") (HandoverBy User)]
                    , spawned <> [Gone (runId "c1") (Released (oneLine "its session closed"))]
                    , spawned <> [Gone (runId "c1") (HandoverBy User), Resumed (runId "c1") Nothing]
                    ]
                    `shouldBe` [ Resume (runId "c1") "handed over (user): a fresh engineer with its spawn prompt"
                               , Resume
                                    (runId "c1")
                                    "released: its session closed: a fresh engineer with its spawn prompt"
                               , AwaitChildren (TaskId "t1" :| [])
                               ]
        it "spawns a task added mid-run" $
            next
                noFacts
                ( tenXAt
                    (t1 :| [])
                    [Spawned (childOf "c1" "t1"), TaskAdded 1 (plainTask "fix" [])]
                )
                `shouldBe` Spawn (AgentRole "engineer") (Just (ForTask (TaskId "fix")))
        it "waits on CI no more once the child is resumed" $
            next
                noFacts
                ( tenXAt
                    (t1 :| [])
                    [ Spawned (childOf "c1" "t1")
                    , HandedBack (runId "c1") Nothing (Awaits Ci (oneLine "https://pr/1"))
                    , Resumed (runId "c1") Nothing
                    ]
                )
                `shouldBe` AwaitChildren (TaskId "t1" :| [])
        it "triages a child's stop before a retry, and retries once it is asked" $ do
            let stop = Stop Blocked "no access"
                stopped = [Spawned (childOf "c1" "t1"), HandedBack (runId "c1") Nothing (Ended stop)]
                triaged = Question (QId (runId "r7f2") 1) Stuck (oneLine "retry?")
            map
                (next noFacts . tenXAt (t1 :| []))
                [ stopped
                , stopped
                    <> [ Asked (Asking triaged (StateName "engineers") (ChildRun (runId "c1"))) mempty
                       , RuledOn triaged.qid ruling
                       ]
                ]
                `shouldBe` [ TriageStop (runId "c1") (Just (TaskId "t1")) stop
                           , Spawn (AgentRole "engineer") (Just (ForTask (TaskId "t1")))
                           ]
        it "offers no retry of a task once its second child stops" $ do
            let stop = Stop Blocked "no access"
                triaged = Question (QId (runId "r7f2") 1) Stuck (oneLine "retry?")
                twice =
                    [ Spawned (childOf "c1" "t1")
                    , HandedBack (runId "c1") Nothing (Ended stop)
                    , Asked (Asking triaged (StateName "engineers") (ChildRun (runId "c1"))) mempty
                    , RuledOn triaged.qid ruling
                    , Spawned (childOf "c2" "t1")
                    , HandedBack (runId "c2") Nothing (Ended stop)
                    ]
            next noFacts (tenXAt (t1 :| []) twice)
                `shouldBe` TriageStop (runId "c2") Nothing stop
            let again = Question (QId (runId "r7f2") 2) Stuck (oneLine "retry again?")
            next
                noFacts
                ( tenXAt
                    (t1 :| [])
                    ( twice
                        <> [Asked (Asking again (StateName "engineers") (ChildRun (runId "c2"))) mempty]
                    )
                )
                `shouldBe` Triage again ForwardsOnly
        it "waits on the user's answer to a stopped child's question before a retry" $ do
            let stuckOn = Question (QId (runId "r7f2") 1) Stuck (oneLine "retry?")
                forwarded =
                    [ Spawned (childOf "c1" "t1")
                    , HandedBack (runId "c1") Nothing (Ended (Stop Blocked "no access"))
                    , Asked (Asking stuckOn (StateName "engineers") (ChildRun (runId "c1"))) mempty
                    , Forwarded stuckOn.qid TheUser
                    ]
            map
                (next noFacts . tenXAt (t1 :| []))
                [forwarded, forwarded <> [Answered stuckOn.qid (Chose "retry") TheUser]]
                `shouldBe` [ AwaitAnswer stuckOn
                           , Spawn (AgentRole "engineer") (Just (ForTask (TaskId "t1")))
                           ]
        it
            "waits on the merge loop at merge, and ends only once every task is merged or parked"
            $ do
                let inReview =
                        [ Spawned (childOf "c1" "t1")
                        , HandedBack (runId "c1") Nothing (Finished (oneLine "PR #1") Routine)
                        , TaskMoved (refTo "t1") (InReview prUrl)
                        ]
                map
                    (next noFacts . tenXAt (t1 :| []))
                    [inReview, inReview <> [TaskMoved (refTo "t1") (Merged prUrl)]]
                    `shouldBe` [ AwaitMerge ((TaskId "t1", Just prUrl) :| [])
                               , offering ["state record merge.done <pr-url>", "state record merge.next_round"]
                               ]
        it
            "records and awaits the merge of a task ruled IMPORTANT, by its child or the run, like any other"
            $ do
                let byChild =
                        [ Spawned (childOf "c1" "t1")
                        , HandedBack (runId "c1") Nothing (Finished (oneLine "PR #1") Important)
                        ]
                    byRun =
                        fromChild
                            <> [ RuledOn asks.qid ruling {weight = Important}
                               , HandedBack (runId "c1") Nothing (Finished (oneLine "PR #1") Routine)
                               ]
                map
                    (next noFacts . tenXAt (t1 :| []))
                    [byChild, byRun, byChild <> [TaskMoved (refTo "t1") (InReview prUrl)]]
                    `shouldBe` [ offering ["state record task t1 review <url>"]
                               , offering ["state record task t1 review <url>"]
                               , AwaitMerge ((TaskId "t1", Just prUrl) :| [])
                               ]
        {- parallel's identity law as a run sees it: @parallel g f@ is @traverse f@,
        so its results come back in the items' order, whatever order the
        children hand back in.
        -}
        it
            "parallel_identity_gives_the_merge_the_prs_in_fork_order_whatever_order_the_engineers_hand_back_in"
            . hedgehog
            $ do
                n <- forAll (Gen.int (Range.linear 1 4))
                let indices = map (Text.pack . show) [1 .. n]
                    task i = "t" <> i
                    back i =
                        [ HandedBack (runId ("c" <> i)) Nothing (Finished (oneLine "PR") Routine)
                        , TaskMoved (refTo (task i)) (InReview (Url ("pr" <> i)))
                        ]
                handBacks <- forAll (Gen.shuffle indices)
                next
                    noFacts
                    ( tenXAt
                        (NonEmpty.fromList [plainTask (task i) [] | i <- indices])
                        ( [Spawned (childOf ("c" <> i) (task i)) | i <- indices]
                            <> concatMap back handBacks
                        )
                    )
                    === AwaitMerge
                        (NonEmpty.fromList [(TaskId (task i), Just (Url ("pr" <> i))) | i <- indices])
        it "spawns a task added at the merge" $ do
            let merged =
                    [ Spawned (childOf "c1" "t1")
                    , HandedBack (runId "c1") Nothing (Finished (oneLine "PR #1") Routine)
                    , TaskMoved (refTo "t1") (Merged prUrl)
                    ]
            next noFacts (tenXAt (t1 :| []) (merged <> [TaskAdded 1 (plainTask "fix" [])]))
                `shouldBe` Spawn (AgentRole "engineer") (Just (ForTask (TaskId "fix")))
        it "resumes a ruled child while the user holds another child's question" $ do
            let asks2 = Question (QId (runId "c2") 1) Security (oneLine "token in env?")
                forwarded =
                    fromChild
                        <> [ RuledOn asks.qid ruling
                           , Spawned (childOf "c2" "t2")
                           , HandedBack (runId "c2") Nothing (AsksUp asks2.qid)
                           , Asked (Asking asks2 (StateName "engineers") (ChildRun (runId "c2"))) mempty
                           , Forwarded asks2.qid TheUser
                           ]
            map
                (next noFacts . tenXAt (t1 :| [t2]))
                [forwarded, forwarded <> [Resumed (runId "c1") Nothing]]
                `shouldBe` [Resume (runId "c1") "with the answer to c1:1: confirmed", AwaitAnswer asks2]
        it "records a finished task's PR when the child's READY named none" $
            map
                ( next noFacts
                    . tenXAt (t1 :| [t2])
                    . ( [ Spawned (childOf "c1" "t1")
                        , HandedBack (runId "c1") Nothing (Finished (oneLine "done") Routine)
                        ]
                            <>
                      )
                )
                [[], [TaskMoved (refTo "t1") (InReview prUrl)]]
                `shouldBe` [ offering ["state record task t1 review <url>"]
                           , Spawn (AgentRole "engineer") (Just (ForTask (TaskId "t2")))
                           ]
        it "states a child's question no more once it is answered" $
            filter
                ("task " `Text.isPrefixOf`)
                ( factLines
                    tenXGraph
                    noFacts
                    (tenXAt (t1 :| []) (fromChild <> [RuledOn asks.qid ruling]))
                )
                `shouldBe` ["task t1: child c1 waits to resume, tries 1"]
        it "triages a child's question before anything else" $
            next noFacts (tenXAt (t1 :| [t2]) fromChild)
                `shouldBe` Triage asks RulesOrForwards
        it "resumes a child with the ruling on its question" $
            next noFacts (tenXAt (t1 :| []) (fromChild <> [RuledOn asks.qid ruling]))
                `shouldBe` Resume (runId "c1") "with the answer to c1:1: confirmed"
        it
            "resumes a child whose agent a restart lost as a fresh agent, with the answer"
            $ map
                (next noFacts . tenXAt (t1 :| []))
                [ fromChild <> [Restarted, RuledOn asks.qid ruling]
                , fromChild <> [RuledOn asks.qid ruling, Restarted]
                ]
                `shouldBe` replicate
                    2
                    ( Resume
                        (runId "c1")
                        "lost at a restart: a fresh engineer with its spawn prompt and the answer to c1:1: confirmed"
                    )
        it
            "resumes a child that asked, was resumed, then handed over as a fresh agent, with the answer"
            $ next
                noFacts
                ( tenXAt
                    (t1 :| [])
                    ( fromChild
                        <> [ RuledOn asks.qid ruling
                           , Resumed (runId "c1") Nothing
                           , Gone (runId "c1") (HandoverBy Context)
                           ]
                    )
                )
                `shouldBe` Resume
                    (runId "c1")
                    "handed over (context): a fresh engineer with its spawn prompt and the answer to c1:1: confirmed"
        it "resumes by message a child that asked again after its fresh agent started" $ do
            let asks2 = Question (QId (runId "c1") 2) Design (oneLine "which queue?")
            next
                noFacts
                ( tenXAt
                    (t1 :| [])
                    ( fromChild
                        <> [ Restarted
                           , RuledOn asks.qid ruling
                           , Resumed (runId "c1") Nothing
                           , HandedBack (runId "c1") Nothing (AsksUp asks2.qid)
                           , Asked (Asking asks2 (StateName "engineers") (ChildRun (runId "c1"))) mempty
                           , RuledOn asks2.qid ruling
                           ]
                    )
                )
                `shouldBe` Resume (runId "c1") "with the answer to c1:2: confirmed"
        it "resumes a child with the answer that came down for its question" $
            next
                noFacts
                ( tenXAt
                    (t1 :| [])
                    ( fromChild
                        <> [Forwarded asks.qid TheUser, Answered asks.qid (Chose "postgres") TheUser]
                    )
                )
                `shouldBe` Resume (runId "c1") "with the answer to c1:1: postgres"
        it "waits on the CI or merge a child handed back" $
            [ next
                noFacts
                ( tenXAt
                    (t1 :| [])
                    [ Spawned (childOf "c1" "t1")
                    , HandedBack (runId "c1") Nothing (Awaits on (oneLine "https://pr/1"))
                    ]
                )
            | on <- [Ci, Merge]
            ]
                `shouldBe` [AwaitOn (CiOn (PrsKnown (prUrl :| []))), AwaitOn (MergeOf "https://pr/1")]
        it "waits on CI with no PR known when the child handed up none" $
            next
                noFacts
                ( tenXAt
                    (t1 :| [])
                    [ Spawned (childOf "c1" "t1")
                    , HandedBack (runId "c1") Nothing (Awaits Ci (oneLine "the PR"))
                    ]
                )
                `shouldBe` AwaitOn (CiOn PrUnknown)
        it "waits on a finished task's CI, recording nothing" $ do
            let inCi =
                    [ Spawned (childOf "c1" "t1")
                    , TaskMoved (refTo "t1") (InCi prUrl)
                    , HandedBack (runId "c1") Nothing (Finished (oneLine "PR #1") Routine)
                    ]
            (next noFacts (tenXAt (t1 :| []) inCi), due noFacts (tenXAt (t1 :| []) inCi))
                `shouldBe` (AwaitOn (CiOn (PrsKnown (prUrl :| []))), Nothing)
        it "waits on the CI of every finished task's PR at once" $
            next
                noFacts
                ( tenXAt
                    (t1 :| [t2])
                    [ Spawned (childOf "c1" "t1")
                    , Spawned (childOf "c2" "t2")
                    , TaskMoved (refTo "t1") (InCi prUrl)
                    , TaskMoved (refTo "t2") (InCi (Url "https://pr/2"))
                    , HandedBack (runId "c1") Nothing (Finished (oneLine "PR #1") Routine)
                    , HandedBack (runId "c2") Nothing (Finished (oneLine "PR #2") Routine)
                    ]
                )
                `shouldBe` AwaitOn (CiOn (PrsKnown (prUrl :| [Url "https://pr/2"])))
        it "advises each other task's own action beside the most urgent, one per task" $ do
            let ruled = fromChild <> [RuledOn asks.qid ruling]
                advice = advise steps tenXGraph noFacts (tenXAt (t1 :| [t2, plainTask "t3" []]) ruled)
            (advice.action, advice.more)
                `shouldBe` ( Resume (runId "c1") "with the answer to c1:1: confirmed"
                           ,
                               [ Spawn (AgentRole "engineer") (Just (ForTask (TaskId "t2")))
                               , Spawn (AgentRole "engineer") (Just (ForTask (TaskId "t3")))
                               ]
                           )
        it "advises nothing beside a task's action when no other task has one" $
            (advise steps tenXGraph noFacts (tenXAt (t1 :| [plainTask "t2" ["t1"]]) [])).more
                `shouldBe` []
        it "states each task's child, PR and tries" $
            filter
                ("task " `Text.isPrefixOf`)
                ( factLines
                    tenXGraph
                    noFacts
                    (tenXAt (t1 :| [t2]) (fromChild <> [TaskMoved (refTo "t1") (InCi prUrl)]))
                )
                `shouldBe` [ "task t1: child c1 asks c1:1, PR ci https://pr/1, tries 1"
                           , "task t2: not started, tries 0"
                           ]
        it "states a task's agent at work and its held wakes" $
            filter
                ("task " `Text.isPrefixOf`)
                ( factLines
                    tenXGraph
                    noFacts
                    ( tenXAt
                        (t1 :| [])
                        ( fromChild
                            <> [ RuledOn asks.qid ruling
                               , Resumed (runId "c1") Nothing
                               , Held (refTo "t1") (Url "https://pr/1#c")
                               ]
                        )
                    )
                )
                `shouldBe` ["task t1: child c1 running, agent at work, tries 1, held https://pr/1#c"]
        it "states a child lost at a restart" $
            filter
                ("task " `Text.isPrefixOf`)
                ( factLines
                    tenXGraph
                    noFacts
                    (tenXAt (t1 :| []) [Spawned (childOf "c1" "t1"), Restarted])
                )
                `shouldBe` ["task t1: child c1 lost at a restart, tries 1"]
        it "show_says_a_child_lost_at_a_restart_exactly_where_next_resumes_it"
            . hedgehog
            $ do
                let tasks = t1 :| [t2]
                events <- forAll (genFanOutEvents tasks)
                let state = tenXAt tasks events
                    advice = advise steps tenXGraph noFacts state
                    shown =
                        [ runId lost
                        | "task" : _ : "child" : lost : rest <-
                            map Text.words (factLines tenXGraph noFacts state)
                        , "lost at a restart" `Text.isPrefixOf` Text.unwords rest
                        ]
                    resumed =
                        [ resumedChild
                        | Resume resumedChild why <- advice.action : advice.more
                        , "lost at a restart" `Text.isPrefixOf` why
                        ]
                cover 10 "a child lost at a restart" (not (null shown))
                Set.fromList shown === Set.fromList resumed
        it
            "gone_keeps_tries_frees_its_task_and_resumes_a_fresh_agent_until_resumed"
            . hedgehog
            $ do
                -- The generator never names t3 nor c5: c5 is a live child that never
                -- handed back, at an unsettled task, whatever ran before it.
                let tasks = t1 :| [t2, plainTask "t3" []]
                    gone = runId "c5"
                    triesOf state =
                        [ Work.tries Task.kind fan task
                        | fan <- Map.elems state.fans
                        , task <- map (.id) (toList tasks)
                        ]
                    freshFor run' state =
                        [ why
                        | Resume resumed why <-
                            let advice = advise steps tenXGraph noFacts state in advice.action : advice.more
                        , resumed == run'
                        , "a fresh engineer" `Text.isInfixOf` why
                        ]
                events <- (<> [Spawned (childOf "c5" "t3")]) <$> forAll (genFanOutEvents tasks)
                cause <- forAll genAgentGone
                before <- evalEither (tenXReplay tasks events)
                after <- evalEither (tenXReplay tasks (events <> [Gone gone cause]))
                let standings =
                        [ (Set.member ref.task fan.atWork, Work.standing Task.kind fan c)
                        | fan <- Map.elems after.fans
                        , Just c <- [Work.lookupChild fan gone]
                        , Tasked ref <- [c.child.task]
                        ]
                triesOf after === triesOf before
                standings === [(False, Work.Orphaned)]
                assert (not (null (freshFor gone after)))
                resumed <-
                    evalEither
                        (tenXReplay tasks (events <> [Gone gone cause, Resumed gone Nothing]))
                freshFor gone resumed === []

    describe "expected" $ do
        it "never has a lead under a parent run or a caller ask the user" . hedgehog $ do
            from <- forAll (Gen.filter ((/= TheUser) . Ask.deliver . (.principal)) genStart)
            action <- forAll genAction
            filter (== AsksUser) (toList (expected steps from action)) === []

        it "hands back exactly where deliver hands back, and then expects nothing else"
            . hedgehog
            $ do
                from <- forAll genStart
                action <- forAll genAction
                let calls = expected steps from action
                cover 10 "hands back" (handsBack (deliver Nothing from action))
                (all handingBack calls, any handingBack calls)
                    === ( handsBack (deliver Nothing from action)
                        , handsBack (deliver Nothing from action)
                        )

        it "expects only calls of the kind deliver's line 1 names" . hedgehog $ do
            from <- forAll genStart
            action <- forAll genAction
            let line = Text.words (deliver Nothing from action)
            cover 5 "a spawn" (take 1 line == ["SPAWN"])
            cover 5 "a run" (take 1 line == ["RUN"])
            cover 5 "an ask" (take 1 line == ["ASK"])
            cover 5 "an await" (take 1 line == ["AWAIT"])
            filter (not . fits line) (toList (expected steps from action)) === []

    describe "deliver" $ do
        it "spawns in the background only where the interface can" $
            map
                ( \ops ->
                    deliver
                        Nothing
                        start {interface = Set.fromList ops}
                        (Spawn (AgentRole "implementer") Nothing)
                )
                [[], [Background]]
                `shouldBe` ["SPAWN implementer background: no", "SPAWN implementer background: yes"]

        it
            "names the spawner tool the harness names in a strict run that has one, and only there"
            $ let review principal ops =
                    start
                        { flow = Reviews (ReviewsFrom (Branch "main"))
                        , principal
                        , interface = Set.fromList ops
                        }
               in [ deliver tool (review principal ops) (Spawn (AgentRole "researcher") Nothing)
                  | (tool, principal, ops) <-
                        [ (Just (SpawnerTool "spawn_agents"), ByUser OwnPr, [Background, Spawner])
                        , (Nothing, ByUser OwnPr, [Spawner])
                        , (Just (SpawnerTool "spawn_agents"), ByUser OwnPr, [Background])
                        , (Just (SpawnerTool "spawn_agents"), ByCaller OwnPr, [Background, Spawner])
                        ]
                  ]
                    `shouldBe` [ "SPAWN researcher by spawn_agents"
                               , "SPAWN researcher by your spawner tool"
                               , "SPAWN researcher background: yes"
                               , "SPAWN researcher background: yes"
                               ]

        it "names a basis in the triage line of a Security question only" $
            map
                ( \kind ->
                    deliver
                        Nothing
                        start
                        (Triage (Question which.qid kind which.text) RulesOrForwards)
                )
                [Design, Security]
                `shouldBe` [ "RUN state rule r7f2:1 --answer <answer> --why <why> --cost <cost> | state forward r7f2:1 - Design r7f2:1: which store?"
                           , "RUN state rule r7f2:1 --answer <answer> --why <why> --cost <cost> --basis <event-id>|obvious:<why> | state forward r7f2:1 - Security r7f2:1: which store?"
                           ]

        it "asks the user a forwarded question, or hands it back to a parent run" $
            [deliver Nothing from (AwaitAnswer which) | from <- [start, child]]
                `shouldBe` [ "ASK Design r7f2:1: which store? - " <> asText
                           , "HANDBACK NEEDS_DECISION Design r7f2:1: which store?"
                           ]

        it "names the task an engineer is spawned for" $
            deliver
                Nothing
                start {interface = Set.fromList [Background]}
                (Spawn (AgentRole "engineer") (Just (ForTask (TaskId "t1"))))
                `shouldBe` "SPAWN engineer --task t1 background: yes"

        it "resumes a child, or waits on the children" $
            map
                (deliver Nothing start {interface = Set.singleton Await})
                [ Resume (runId "c1") "with the answer to c1:1: postgres"
                , AwaitChildren (TaskId "t1" :| [TaskId "t2"])
                , AwaitMerge ((TaskId "t1", Just prUrl) :| [])
                ]
                `shouldBe` [ "RESUME c1 with the answer to c1:1: postgres" <> resumeTail "c1"
                           , "AWAIT children: tasks t1 t2 - end your turn; each hand-back wakes you"
                           , "AWAIT merge tasks t1 - run your skill's merge loop"
                           ]

        it
            "hands the merges it awaits up by their PRs where the interface cannot wait, a task with none by its id"
            $ deliver
                Nothing
                child
                (AwaitMerge ((TaskId "t1", Just prUrl) :| [(TaskId "t2", Nothing)]))
                `shouldBe` "HANDBACK AWAIT merge https://pr/1 t2"

        it
            "puts a child's stop to triage as a retry of its task while one is left, else as a question from the child"
            $ [ deliver Nothing start (TriageStop (runId "c1") task (Stop Blocked "no access"))
              | task <- [Just (TaskId "t1"), Nothing]
              ]
                `shouldBe` [ "RUN state retry t1 --why <why> | state retry t1 --reopen --why <why> | state ask --kind <kind> --from c1 <question> - triage: BLOCKED no access"
                           , "RUN state ask --kind <kind> --from c1 <question> - triage: BLOCKED no access"
                           ]

        it "waits on CI or a merge itself only where the interface can" $
            [ deliver Nothing from (AwaitOn awaited)
            | awaited <- [CiOn (PrsKnown (prUrl :| [])), MergeOf "u"]
            , from <- [start {interface = Set.singleton Await}, start]
            ]
                `shouldBe` [ "AWAIT ci https://pr/1 - run `pr-ci-wait https://pr/1` as a background shell task; its last line names the outcome"
                           , "HANDBACK AWAIT ci https://pr/1"
                           , "AWAIT merge u - run your skill's merge loop"
                           , "HANDBACK AWAIT merge u"
                           ]

        it "names one CI wait per PR it waits on" $
            deliver
                Nothing
                start {interface = Set.singleton Await}
                (AwaitOn (CiOn (PrsKnown (prUrl :| [Url "https://pr/2"]))))
                `shouldBe` "AWAIT ci https://pr/1 https://pr/2 - run `pr-ci-wait https://pr/1`, `pr-ci-wait https://pr/2` as background shell tasks, one each; each last line names its PR's outcome"

        it "names no CI wait command while the PR is unknown" $
            [ deliver Nothing from (AwaitOn (CiOn PrUnknown))
            | from <- [start {interface = Set.singleton Await}, start]
            ]
                `shouldBe` [ "AWAIT ci the PR - wait for CI as your instructions say, then record its result"
                           , "HANDBACK AWAIT ci the PR"
                           ]

        it "expects a lead to start the CI wait, and a child to hand it up" $
            [ expected steps from (AwaitOn (CiOn (PrsKnown (prUrl :| []))))
            | from <- [start {interface = Set.singleton Await}, start]
            ]
                `shouldBe` [RunsShell "pr-ci-wait" :| [], HandsBack AwaitWord :| []]

        it "delivers the other tasks' actions under the first, never under a hand-back" $ do
            let beside first =
                    Advice
                        first
                        [Spawn (AgentRole "engineer") (Just (ForTask (TaskId "t2")))]
                        ("" :| [])
                        Nothing
                        []
                        []
                        ""
                        False
                        []
            [ deliverMore Nothing from (beside first)
              | (from, first) <-
                    [ (start, AwaitAnswer which)
                    , (child, AwaitAnswer which)
                    , (child, Resume (runId "c1") "go")
                    ]
              ]
                `shouldBe` [ ["SPAWN engineer --task t2 background: no"]
                           , []
                           , ["SPAWN engineer --task t2 background: no"]
                           ]

        it
            "notifies at ready only where the interface can, so a child run leaves it to its parent"
            $ do
                let ready = advise steps g noFacts atReady
                map (`deliverPrompt` ready) [start {interface = Set.singleton Notify}, child]
                    `shouldBe` [ready.prompt <> " Then notify.", ready.prompt]
        it "ends as DONE for the user, READY for a parent run" $
            [ deliver Nothing from (Done (OutputEnd (Just (Url "https://pr/1"))))
            | from <- [start, child]
            ]
                `shouldBe` ["DONE https://pr/1", "HANDBACK READY https://pr/1"]

        it "stops for the user, or hands the stop back to a parent run" $
            [ deliver Nothing from (Stopped (Stop OutOfRounds "review"))
            | from <- [start, child]
            ]
                `shouldBe` [ "STOP rounds review - the run is over: say why in one line"
                           , "HANDBACK BLOCKED out of rounds: review"
                           ]

    describe "heldBy" $ do
        let fixer = [Worker (AgentRole "fixer") (AgentRole "fixer") 7 OnNoNode]
            finished =
                Advice
                    (Done (OutputEnd (Just (Url "https://pr/1"))))
                    []
                    ("at the end: the flow is done" :| [])
                    Nothing
                    [commandOption "state record x" ""]
                    ["fuel: balanced"]
                    ""
                    False
                    []
        it
            "holds a hand-back to a parent while a worker is at work, naming it in house format"
            $ heldBy child fixer finished
                `shouldBe` finished
                    { action = AwaitWorker (Worker (AgentRole "fixer") (AgentRole "fixer") 7 OnNoNode)
                    , leads = []
                    , facts =
                        [ "state handback: fixer (spawned at event 7) is still at work - its hand-back is not recorded"
                        , "fix: wait for it, or state handback fixer for its report, or state void 7 \"<why>\" for a lost one"
                        , "fuel: balanced"
                        ]
                    }
        it
            "lets the hand-back go with no worker at work, and holds a line that hands nothing back"
            $ [ heldBy child [] finished
              , heldBy start fixer finished
              , heldBy child fixer finished {action = Spawn (AgentRole "fixer") Nothing}
              ]
                `shouldBe` [finished, finished, finished {action = Spawn (AgentRole "fixer") Nothing}]
        it "awaits the worker by its role and the event that spawned it" $
            deliver
                Nothing
                child
                (AwaitWorker (Worker (AgentRole "fixer") (AgentRole "fixer") 7 OnNoNode))
                `shouldBe` "AWAIT worker fixer (spawned at event 7) - end your turn; its hand-back wakes you"

    it
        "tells the lead at the slices' await to spawn every ready slice in as few messages as the harness allows"
        $ explainedAt atImplement
            `shouldSatisfy` any
                ( "spawn every slice SPAWN names, as many per message as the harness allows"
                    `Text.isPrefixOf`
                )

    describe "ownAsk" $ do
        it "forwards a Design question to the user before the plan is confirmed" $
            byRow atConfirm Design (oneLine "which store?")
                `shouldBe` askedUp confirmStep askUser TheUser

        it
            "leaves a Design question bound for the user to the run once its plan is confirmed"
            $ byRow atImplement Design (oneLine "which store?")
                `shouldBe` ( which
                           , [Asked (Asking which slicesAwait Itself) mempty]
                           , "ANSWER yourself"
                           )

        it "hands a Design question back to a parent run" $
            byRow
                (runUnder child (knobs Balanced <> take 18 happyPath))
                Design
                (oneLine "which store?")
                `shouldBe` askedUp
                    slicesAwait
                    "HANDBACK NEEDS_DECISION Design r7f2:1: which store?"
                    (ParentRun parent)

        it "forwards the Confirm to whoever started the run, at every Fuel" $
            [ line
            | fuel <- [minBound .. maxBound]
            , from <- [start, child]
            , let (_, _, line) =
                    byRow
                        (runUnder from (knobs fuel <> take 14 happyPath))
                        Confirm
                        (oneLine "the plan holds?")
            ]
                `shouldBe` concat
                    (replicate 3 [askUser, "HANDBACK NEEDS_DECISION Confirm r7f2:1: the plan holds?"])

        it "leaves a Pick question to the run itself" $
            byRow atImplement Pick (oneLine "which rows?")
                `shouldBe` ( Question (QId run 1) Pick (oneLine "which rows?")
                           ,
                               [ Asked
                                    (Asking (Question (QId run 1) Pick (oneLine "which rows?")) slicesAwait Itself)
                                    mempty
                               ]
                           , "ANSWER yourself"
                           )

        it
            "sends a question its row answers to the user at once, asked and forwarded: up to a parent from a child"
            $ [ ownAsk state (QId state.run 1) ToUser Pick (oneLine "which rows?") mempty
              | state <- [atConfirm, runUnder child (knobs Balanced <> take 18 happyPath)]
              ]
                `shouldBe` [ Right (askedPick confirmStep askUser TheUser)
                           , Right
                                ( askedPick
                                    slicesAwait
                                    "HANDBACK NEEDS_DECISION Pick r7f2:1: which rows?"
                                    (ParentRun parent)
                                )
                           ]

        it "leaves a question put to the user to the run once its plan is confirmed" $
            fmap
                (\(_, events, line) -> (events, line))
                (ownAsk atImplement (QId run 1) ToUser Pick (oneLine "which rows?") mempty)
                `shouldBe` Right
                    (
                        [ Asked
                            (Asking (Question (QId run 1) Pick (oneLine "which rows?")) slicesAwait Itself)
                            mempty
                        ]
                    , "ANSWER yourself"
                    )

        it "refuses to send the user a question the run's row must answer itself" $
            ownAsk atImplement (QId run 1) ToUser Fact (oneLine "which file?") mempty
                `shouldBe` Left (MustAnswer (QId run 1) Lead Fact)
  where
    -- The user reads the question as the turn's last text, so no tool call may follow it;
    -- the line names how to record the answer, under the question's id.
    asText =
        "notify the user, then write the question as your final text, with no tool call after it; then state answer r7f2:1 <answer>"
    askUser = "ASK user: " <> asText
    noFacts = nothingRead
    withPr = noFacts {pr = Just (prOf IsDraft)}
    prOf = PullRequest draftPr (Sha (Text.replicate 40 "a"))
    prUrl = Url "https://pr/1"
    draftPr = DraftPr prUrl (Branch "main") (Branch "b")
    userRound = start {principal = ByUser (RoundOn prUrl)}
    parent = runId "p1"
    child =
        start
            { principal =
                ByRole (Parent parent (InFan (Tasked (TaskId "t1")))) OwnPr ChildConfirms
            , interface = Set.empty
            }
    which = Question (QId run 1) Design (oneLine "which store?")
    ruling =
        Proposal
            (oneLine "confirmed")
            (oneLine "the plan holds")
            (oneLine "none")
            Nothing
            Routine
    slicesAwait = StateName "implementers"
    confirmStep = StateName "confirm"
    atImplement = runAt (knobs Balanced <> take 18 happyPath)
    atConfirm = runAt (knobs Balanced <> take 14 happyPath)
    fewer = corrected "fewer files, one module"
    shownFewer = "Re-plan for: fewer files, one module"
    replanned = replanned' g
    replanned' graph = filter ("Re-plan for: " `Text.isPrefixOf`) . factLines graph noFacts
    spentOf meter state =
        [ line | line <- factLines g noFacts state, (meter <> ": ") `Text.isPrefixOf` line
        ]
    atRefactor = runAt (knobs Balanced <> take 22 happyPath)
    -- This many question rounds on the presented plan, each back through present.
    questioned n = concat (replicate n [stepTook ConfirmQuestions, stepTook PresentDone])
    tenXRun events =
        either
            (error . show)
            id
            (replay tenXGraph (logOf (Started start {Event.flow = Leads TenX} :| events)))
    -- As init starts a 10x: at Max, given.
    tenXStarted = tenXRun [fuelSet Max]
    gathering = StateName "gather"
    -- A researcher spawned, its span started: open in the ledger until it ends.
    researched =
        spawnedIn "gather"
            <> [ SpanStarted
                    ( SpanStart
                        (AgentRole "researcher")
                        (AgentRole "researcher")
                        (Harness "claude-code")
                        "research"
                        Nothing
                        Nothing
                        Nothing
                        NoRepo
                    )
               ]
    pickResearch = Took mempty (pickOf "gather" "research")
    -- Each put to the user at the interview and answered, then back at the gather's pick.
    questions n =
        Took mempty (pickOf "gather" "interview")
            : concat
                [ [ Asked
                        ( Asking
                            (Question (QId run i) Design (oneLine "a question"))
                            (StateName "interview")
                            Itself
                        )
                        mempty
                  , Forwarded (QId run i) TheUser
                  , Answered (QId run i) (Chose "yes") TheUser
                  ]
                | i <- [1 .. n]
                ]
                <> [stepTook InterviewAsked]
    goOn = Question (QId run 100) Stuck (oneLine "go on?")
    -- What @state next@ explains at the gather's pick.
    gatherPick =
        [ "at gather: a branch you pick"
        , "next: take one option below, then state next"
        , "options:"
        , "  state record gather.enough - on to gather/researchers"
        , "  state record gather.interview - on to interview"
        , "  state record gather.research - on to gather/research, which spawns a researcher in the foreground"
        ]
    choosing =
        offering
            [ "state record gather.enough"
            , "state record gather.interview"
            , "state record gather.research"
            ]
    atReady = runAt (knobs Balanced <> take 29 happyPath)
    -- One review round with a row, fixed, and the next round's rows.
    looped =
        [ stepTook (PickLoop (Picks (Set.singleton (Label "A")) Map.empty))
        , stepTook (FixDone commit)
        , stepTook (ReReviewRows sha)
        ]
    atPick fuel rest =
        runAt (knobs fuel <> take 24 happyPath <> [stepTook (ReviewRows sha)] <> rest)
    picked rows = stepTook (PickLoop (Picks (Set.fromList (map Label rows)) Map.empty))
    fixDone = stepTook (FixDone commit)
    fixed = [fixDone, stepTook (ReReviewRows sha)]
    -- Two review rounds picking these rows, at fix in the second.
    stuckRounds one two = [picked one] <> fixed <> [picked two]
    -- Past its plan's confirm, the run rules on its own Stuck question.
    ruledStuck answer =
        [ Asked (Asking goOn (StateName "fix") Itself) mempty
        , RuledOn
            goOn.qid
            (Proposal (oneLine answer) (oneLine "why") (oneLine "cost") Nothing Routine)
        ]
    -- A Design question the run's own row forwards: asked, then forwarded at once.
    askedUp step line above =
        ( which
        , [Asked (Asking which step Itself) mempty, Forwarded which.qid above]
        , line
        )
    -- A Pick question the run's own row answers, sent to the user at once.
    askedPick step line above =
        let rows = Question (QId run 1) Pick (oneLine "which rows?")
         in ( rows
            , [Asked (Asking rows step Itself) mempty, Forwarded rows.qid above]
            , line
            )

-- | The run's own question as its row sends it, which no row refuses.
byRow :: RunState -> Kind -> OneLine -> (Question, [Event], Text)
byRow state kind text =
    either (error . show) id (ownAsk state (QId state.run 1) ByRow kind text mempty)

knobs :: Fuel -> [Event]
knobs fuel = [fuelSet fuel]

-- | An architect run of these events.
architectOf :: [Event] -> RunState
architectOf events =
    either
        (error . show)
        id
        ( replay
            architectGraph
            (logOf (Started start {Event.flow = Leads Architect} :| events))
        )

-- | The notes file an architect run of 'start' names at its end.
architectNotes :: FilePath
architectNotes = "notes/notes.md"

-- | Whether the commands a 'Run' offers hold.
offers :: ([Text] -> Bool) -> Action -> Bool
offers holds = \case
    Run options -> holds (map (.command) (toList options))
    _ -> False

-- | A 'Run' of these commands, each meaning left to the specs that pin it.
offering :: [Text] -> Action
offering = Run . fmap (`commandOption` "") . NonEmpty.fromList

-- | The action with each option's meaning and spawn dropped: most specs pin only the commands.
commandsOnly :: Action -> Action
commandsOnly = \case
    Run options -> Run (fmap (\option -> commandOption option.command "") options)
    other -> other

genFacts :: Gen Facts
genFacts =
    Facts
        <$> Gen.maybe (Gen.integral (Range.linear 0 300))
        <*> Gen.maybe genPullRequest
        <*> pure []
        <*> pure []
        <*> pure Nothing

{- | A fan-out's run over these tasks: children spawned, restarts, resumes,
hand-backs and task moves on few ids, keeping those the fold accepts.
-}
genFanOutEvents :: NonEmpty Task -> Gen [Event]
genFanOutEvents tasks = do
    drawn <- Gen.list (Range.linear 0 30) event
    pure (foldl accepted [] drawn)
  where
    child = Gen.element ["c1", "c2", "c3", "c4"]
    task = Gen.element ["t1", "t2"]
    event =
        Gen.choice
            [ Spawned <$> (childOf <$> child <*> task)
            , pure Restarted
            , Resumed . runId <$> child <*> pure Nothing
            , HandedBack . runId <$> child <*> pure Nothing <*> genSaid
            , TaskMoved . refTo <$> task <*> genTaskState
            ]
    accepted kept e = either (const kept) (const (kept <> [e])) (tenXReplay tasks (kept <> [e]))

genPullRequest :: Gen PullRequest
genPullRequest =
    PullRequest
        <$> (DraftPr . Url <$> genText <*> pure (Branch "main") <*> pure (Branch "b"))
        <*> genSha
        <*> Gen.element [IsDraft, IsReady, IsMerged, IsClosed]

{- | The principal with the plan left to its run: a plan its parent decided is advice of its own.
| The second principal with the first's task shape.
-}
shapedAs :: Principal -> Principal -> Principal
shapedAs like = \case
    ByRole parent _ plan -> ByRole parent shape plan
    ByUser _ -> ByUser shape
    ByCaller _ -> ByCaller shape
  where
    shape = case like of
        ByRole _ s _ -> s
        ByUser s -> s
        ByCaller s -> s

confirming :: Principal -> Principal
confirming = \case
    ByRole parent shape _ -> ByRole parent shape ChildConfirms
    ByUser shape -> ByUser shape
    ByCaller shape -> ByCaller shape

handingBack :: Expected -> Bool
handingBack = \case
    HandsBack _ -> True
    Spawns _ -> False
    RunsState _ -> False
    RunsShell _ -> False
    EndsTurn -> False
    AsksUser -> False
    Resumes _ -> False

{- | Whether a call is of the kind a delivered line's words name by their
token: a hand-back and a resume by their second word too.
-}
fits :: [Text] -> Expected -> Bool
fits line = \case
    Spawns _ -> token == ["SPAWN"]
    RunsState sub -> token == ["RUN"] || (token == ["ASK"] && sub == "ask")
    RunsShell _ -> token `elem` [["RUN"], ["AWAIT"]]
    EndsTurn -> token `elem` map pure ["RUN", "PARKED", "AWAIT", "STOP", "DONE"]
    AsksUser -> token == ["ASK"]
    HandsBack word -> take 2 line == ["HANDBACK", tokenWordText word]
    Resumes child -> take 2 line == ["RESUME", runIdText child]
  where
    token = take 1 line

-- | A run's flow that names no PR: a lead, or a review of a base branch.
genFlowNamingNoPr :: Gen RunFlow
genFlowNamingNoPr = Gen.filter namesNoPr genRunFlow
  where
    namesNoPr = \case
        Leads _ -> True
        Reviews (ReviewsPr _) -> False
        Reviews (ReviewsFrom _) -> True
