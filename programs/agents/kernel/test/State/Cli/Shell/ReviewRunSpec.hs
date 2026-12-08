{- | A standalone review run over the test doubles: @state init --flow
review@ takes its target, and @state next@ walks the review-lead from the
tier to the locked reviewers it seeds.
-}
module State.Cli.Shell.ReviewRunSpec (spec) where

import Data.Aeson qualified as Aeson
import Data.Aeson.KeyMap qualified as KeyMap
import Data.ByteString (ByteString)
import Data.Entity.Event (EventRow (..))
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
    shouldSatisfy,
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
            `shouldBe` [ "  locked reviewers the kernel seeds, never dropped: blockers, house-rules, data-model, scream"
                       ]
        advice `shouldContain` ["  with no requirement group, also regressions"]

    it "refuses a review run with no target, logging no run" $ \world -> do
        refused <- state world ["init", "--notes", "/notes", "--flow", "review"]
        (refused.code, refused.out, refused.err)
            `shouldBe` ( 2
                       , []
                       ,
                           [ "state init: --flow review - a review run reviews a PR or a diff: "
                                <> "name --pr <url> or --base <ref>"
                           , "fix: state init --notes \"/tmp/review-<owner>-<repo>-<slug>/\" "
                                <> "--flow review --pr \"<pr-url>\""
                           ]
                       )
        loggedEvents world `shouldReturn` []

    describe "the walk from group to the hand-back" $ do
        it
            "plants the locked set and a reviewer per group, spawns, passes the await by itself, judges, hands back"
            $ \world -> do
                atGroup world
                _ <- succeeded =<< state world ["record", "group.done", "R1,R2"]
                planted <- loggedEvents world
                advised <- succeeded =<< state world ["next"]
                locked <- state world ["reviewer", "drop", "blockers"]
                listed <- reviewerLines world
                spawnReviewer world "a1" "blockers"
                spawnReviewer world "a2" "G1"
                running <- reviewerLines world
                busy <- succeeded =<< state world ["next"]
                _ <-
                    succeeded
                        =<< hook
                            world
                            "handback"
                            (handedBackBy "blockers-reviewer" "a1" "READY\nNo blockers.\n")
                _ <-
                    succeeded
                        =<< hook world "handback" (handedBackBy "reviewer" "a2" "READY\nR2 unmet.\n")
                done <- reviewerLines world
                awaited <- succeeded =<< state world ["next"]
                partial <- state world ["record", "judge.done", "--verdict", "R1=met"]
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
                _ <- succeeded =<< state world ["record", "handback.done"]
                ended <- succeeded =<< state world ["next"]

                drop (length planted - 3) planted
                    `shouldBe` ["reviewer_planted", "reviewer_planted", "group.done"]
                take 1 busy `shouldBe` ["RUN wait for each reviewer"]
                filter ("SPAWN " `Text.isPrefixOf`) advised
                    `shouldBe` [ "SPAWN blockers-reviewer --reviewer blockers background: no"
                               , "SPAWN requirement-reviewer --reviewer G1 background: no"
                               ]
                (locked.code, take 1 locked.err)
                    `shouldBe` ( 2
                               ,
                                   [ "state reviewer: reviewer blockers - locked reviewers cannot be dropped: the kernel's rule seeded it"
                                   ]
                               )
                listed
                    `shouldBe` [ "reviewer blockers (locked, standard): planned"
                               , "reviewer G1 (group of R1 R2): planned"
                               ]
                running
                    `shouldBe` [ "reviewer blockers (locked, standard): running"
                               , "reviewer G1 (group of R1 R2): running"
                               ]
                done
                    `shouldBe` [ "reviewer blockers (locked, standard): done"
                               , "reviewer G1 (group of R1 R2): done"
                               ]
                take 1 awaited
                    `shouldBe` [ "RUN state record judge.done [--row <label>]... [--verdict R<number>=<met|not-met|unverified>]..."
                               ]
                (partial.code, any ("R2" `Text.isInfixOf`) partial.err) `shouldBe` (2, True)
                take 1 ended `shouldBe` ["DONE R1=met R2=not-met findings: B1"]

        it "with no requirement group, plants the regressions reviewer too" $ \world -> do
            _ <- atTier world ["--pr", prUrl]
            _ <- succeeded =<< state world ["record", "tier.done", "code"]
            _ <- succeeded =<< state world ["record", "group.done"]
            listed <- reviewerLines world
            listed
                `shouldBe` [ "reviewer blockers (locked, standard): planned"
                           , "reviewer regressions (locked): planned"
                           ]

        it "refuses groups that leave a live requirement out, or overlap" $ \world -> do
            atGroup world
            refused <-
                traverse
                    (state world)
                    [ ["record", "group.done", "R1"]
                    , ["record", "group.done", "R1,R2", "R2"]
                    , ["record", "group.done", "R1,R2,R3"]
                    ]
            map (.code) refused `shouldBe` [2, 2, 2]
            map (filter ("fix: " `Text.isPrefixOf`) . (.err)) refused
                `shouldBe` replicate
                    3
                    ["fix: state record group.done R1,R2  # one group of every live requirement"]

        it "refuses more groups than the Fuel's cap" $ \world -> do
            _ <- startedIn world ["--flow", "review", "--pr", prUrl]
            _ <- succeeded =<< state world ["record", "fuel.set", "low"]
            _ <- succeeded =<< state world ["record", "tier.done", "code"]
            addRequirements world
            refused <- state world ["record", "group.done", "R1", "R2"]
            (refused.code, take 1 refused.err)
                `shouldBe` ( 2
                           ,
                               [ "state record: the requirement groups - 2 groups, past the cap of 1 at the run's Fuel"
                               ]
                           )

        it
            "at Low on a trivial diff, refuses any group, plants no reviewer and still judges every requirement"
            $ \world -> do
                _ <- startedIn world ["--flow", "review", "--pr", prUrl]
                _ <- succeeded =<< state world ["record", "fuel.set", "low"]
                _ <- succeeded =<< state world ["record", "tier.done", "code", "--trivial"]
                addRequirements world
                advice <- succeeded =<< state world ["next"]
                grouping <- state world ["record", "group.done", "R1,R2"]
                _ <- succeeded =<< state world ["record", "group.done"]
                listed <- reviewerLines world
                partial <- state world ["record", "judge.done", "--verdict", "R1=met"]

                (grouping.code, take 1 grouping.err)
                    `shouldBe` ( 2
                               ,
                                   [ "state record: the requirement groups - a trivial diff at Low is swept alone: no group, no reviewer, you judge every requirement"
                                   ]
                               )
                any ("record group.done with no group" `Text.isInfixOf`) advice `shouldBe` True
                listed `shouldBe` []
                (partial.code, any ("R2" `Text.isInfixOf`) partial.err) `shouldBe` (2, True)

        it
            "stays at review_agents while a reviewer is not done, then moves on to judge by itself"
            $ \world -> do
                grouped world
                spawnReviewer world "a1" "blockers"
                _ <-
                    succeeded
                        =<< hook world "handback" (handedBackBy "blockers-reviewer" "a1" "READY\nOk.\n")
                spawnReviewer world "a2" "G1"
                waiting <- succeeded =<< state world ["next"]
                _ <-
                    succeeded
                        =<< hook world "handback" (handedBackBy "reviewer" "a2" "READY\nOk.\n")
                judging <- succeeded =<< state world ["next"]

                take 3 waiting
                    `shouldBe` [ "RUN wait for each reviewer"
                               , "  at review_agents: 1 of 2 reviewers done"
                               , "  next: the await ends by itself once every reviewer is done"
                               ]
                take 1 judging
                    `shouldBe` [ "RUN state record judge.done [--row <label>]... [--verdict R<number>=<met|not-met|unverified>]..."
                               ]

        it
            "moves each reviewer by a reviewer family member's spawn and hand-back, then moves on to judge by itself"
            $ \world -> do
                joinFamily world "security-reviewer" "reviewer"
                grouped world
                spawnReviewerAs world "security-reviewer" "a1" "blockers"
                _ <-
                    succeeded
                        =<< hook world "handback" (handedBackBy "security-reviewer" "a1" "READY\nOk.\n")
                spawnReviewerAs world "security-reviewer" "a2" "G1"
                waiting <- succeeded =<< state world ["next"]
                _ <-
                    succeeded
                        =<< hook world "handback" (handedBackBy "security-reviewer" "a2" "READY\nOk.\n")
                judging <- succeeded =<< state world ["next"]

                (take 2 waiting, take 1 judging)
                    `shouldBe` ( ["RUN wait for each reviewer", "  at review_agents: 1 of 2 reviewers done"]
                               ,
                                   [ "RUN state record judge.done [--row <label>]... [--verdict R<number>=<met|not-met|unverified>]..."
                                   ]
                               )

        it "takes a lane role's hand-back by hand, naming its lane" $ \world -> do
            grouped world
            spawnReviewer world "a1" "blockers"
            handed <-
                stateIn
                    world
                    "READY\nOk.\n"
                    ["handback", "blockers-reviewer", "--reviewer", "blockers"]

            handed.code `shouldBe` 0

        it "refuses a hand-back by hand naming another lane than its role's" $ \world -> do
            grouped world
            spawnReviewer world "a1" "blockers"
            refused <-
                stateIn
                    world
                    "READY\nOk.\n"
                    ["handback", "tests-reviewer", "--reviewer", "blockers"]

            (refused.code, take 1 refused.err)
                `shouldBe` ( 2
                           ,
                               [ "state handback: --reviewer blockers - only the role a reviewer runs as ends it: state handback blockers-reviewer --reviewer blockers"
                               ]
                           )

        it "refuses the judgement once a requirement added since sits in no group" $ \world -> do
            atGroup world
            _ <- succeeded =<< state world ["record", "group.done", "R1,R2"]
            spawnReviewer world "a1" "blockers"
            spawnReviewer world "a2" "G1"
            _ <-
                succeeded
                    =<< hook world "handback" (handedBackBy "blockers-reviewer" "a1" "READY\nOk.\n")
            _ <-
                succeeded
                    =<< hook world "handback" (handedBackBy "reviewer" "a2" "READY\nOk.\n")
            _ <-
                succeeded =<< state world ["requirement", "add", "--source", "plan", "Three"]
            refused <-
                state
                    world
                    [ "record"
                    , "judge.done"
                    , "--verdict"
                    , "R1=met"
                    , "--verdict"
                    , "R2=met"
                    , "--verdict"
                    , "R3=met"
                    ]
            (refused.code, take 1 refused.err)
                `shouldBe` ( 2
                           ,
                               [ "state record: the requirement groups - R3 sit in no group: each live requirement sits in one"
                               ]
                           )

    describe "each reviewer's brief" $ do
        let spawn world agent reviewer =
                hook
                    world
                    "spawn"
                    (spawnedWith "reviewer" agent ("Reviewer: " <> reviewer <> "\nReview it.\n"))
            started world agent = contextOf <$> hook world "begin" (agentStartedAs "reviewer" agent)
            briefOf world reviewer =
                Text.unlines
                    <$> (succeeded =<< state world ["brief", "reviewer", "--reviewer", reviewer])

        it "prints a reviewer's id line, what it reviews, then review_group's task" $ \world -> do
            grouped world

            brief <- succeeded =<< state world ["brief", "reviewer", "--reviewer", "G1"]

            (take 3 brief, filter ("## " `Text.isPrefixOf`) brief)
                `shouldBe` (["Reviewer: G1", "Reviews: group of R1 R2", ""], ["## review_group"])

        it "refuses a reviewer the plan lacks" $ \world -> do
            grouped world

            refused <- state world ["brief", "reviewer", "--reviewer", "G9"]

            refused.code `shouldBe` 2

        it "gives each of two reviewers spawned one at a time its own reviewer's brief" $ \world -> do
            grouped world
            _ <- spawn world "r1" "blockers"
            first <- started world "r1"
            _ <- spawn world "r2" "G1"
            second <- started world "r2"

            briefs <- traverse (briefOf world) ["blockers", "G1"]
            [first, second] `shouldBe` map Just briefs

        it
            "gives a reviewer started while two reviewers' spans are open the line naming state brief --self"
            $ \world -> do
                grouped world
                _ <- spawn world "r1" "blockers"
                _ <- spawn world "r2" "G1"

                said <- started world "r1"
                self <- state world ["brief", "--self"]

                said `shouldSatisfy` maybe False ("`state brief --self`" `Text.isInfixOf`)
                filter ("fix: " `Text.isPrefixOf`) self.err
                    `shouldBe` [ "fix: state brief reviewer --reviewer blockers"
                               , "fix: state brief reviewer --reviewer G1"
                               ]

    describe "the lead's records when a hook misses" $ do
        it "names state reviewer spawned at review_agents" $ \world -> do
            grouped world
            advice <- succeeded =<< state world ["next"]
            advice
                `shouldContain` [ "  if a hook missed: after the spawn, if state next does not count it running, run state reviewer spawned <id> once; at its hand-back, if you recorded its spawn by hand or state next still counts it running, pipe it into state handback <role> --reviewer <id>, or echo FAILED \"<why>\" | state handback <role> --reviewer <id> if it died with none"
                                ]

        it
            "walks from the spawns to the hand-back with no hook firing, by state reviewer spawned and state handback reviewer"
            $ \world -> do
                grouped world
                spawns <-
                    traverse
                        (\reviewer -> state world ["reviewer", "spawned", reviewer])
                        ["blockers", "G1"]
                running <- reviewerLines world
                _ <- leadHandsBack world "blockers" "READY\nNo blockers.\n"
                -- A reviewer's findings table, with no token, reads as READY.
                _ <- leadHandsBack world "G1" "| # | Finding |\n|---|---|\n| B1 | R2 unmet |\n"
                done <- reviewerLines world
                awaited <- succeeded =<< state world ["next"]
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
                _ <- succeeded =<< state world ["record", "handback.done"]
                ended <- succeeded =<< state world ["next"]
                events <- loggedEvents world

                map (.code) spawns `shouldBe` [0, 0]
                running
                    `shouldBe` [ "reviewer blockers (locked, standard): running"
                               , "reviewer G1 (group of R1 R2): running"
                               ]
                done
                    `shouldBe` [ "reviewer blockers (locked, standard): done"
                               , "reviewer G1 (group of R1 R2): done"
                               ]
                take 1 awaited
                    `shouldBe` [ "RUN state record judge.done [--row <label>]... [--verdict R<number>=<met|not-met|unverified>]..."
                               ]
                filter (`elem` ["reviewer_spawned", "reviewer_handed_back"]) events
                    `shouldBe` [ "reviewer_spawned"
                               , "reviewer_spawned"
                               , "reviewer_handed_back"
                               , "reviewer_handed_back"
                               ]
                take 1 ended `shouldBe` ["DONE R1=met R2=not-met findings: B1"]

        it
            "keeps the text piped into state handback reviewer on the reviewer_handed_back event"
            $ \world -> do
                grouped world
                _ <- succeeded =<< state world ["reviewer", "spawned", "blockers"]
                _ <- leadHandsBack world "blockers" "READY\nNo blockers.\n"
                rows <- logRows world

                map handbackOf (filter ((== "reviewer_handed_back") . (.eventType)) rows)
                    `shouldBe` [Just (Aeson.String "READY\nNo blockers.\n")]

        it "log a spawn once, the hook's first" $ \world -> do
            grouped world
            spawnReviewer world "a1" "blockers"
            again <- succeeded =<< state world ["reviewer", "spawned", "blockers"]

            again
                `shouldBe` ["reviewer blockers spawned already: nothing written", "next: state next"]
            count "reviewer_spawned" world `shouldReturn` 0

        it "log a spawn once, the lead's first: one hand-back each ends the await" $ \world -> do
            grouped world
            _ <- succeeded =<< state world ["reviewer", "spawned", "blockers"]
            _ <- succeeded =<< state world ["reviewer", "spawned", "G1"]
            spawnReviewer world "a1" "blockers"
            spawnReviewer world "a2" "G1"
            _ <-
                succeeded
                    =<< hook world "handback" (handedBackBy "blockers-reviewer" "a1" "READY\nOk.\n")
            _ <-
                succeeded
                    =<< hook world "handback" (handedBackBy "reviewer" "a2" "READY\nOk.\n")
            awaited <- succeeded =<< state world ["next"]

            take 1 awaited
                `shouldBe` [ "RUN state record judge.done [--row <label>]... [--verdict R<number>=<met|not-met|unverified>]..."
                           ]

        it "log a hand-back once, the hook's first" $ \world -> do
            grouped world
            spawnReviewer world "a1" "blockers"
            _ <-
                succeeded
                    =<< hook world "handback" (handedBackBy "blockers-reviewer" "a1" "READY\nOk.\n")
            again <- leadHandsBack world "blockers" "READY\nOk.\n"

            again
                `shouldBe` [ "reviewer blockers handed back ready already: nothing written"
                           , "next: state next"
                           ]
            count "reviewer_handed_back" world `shouldReturn` 0

        it "log a hand-back once, the lead's first: the hook's end of its span is taken" $ \world -> do
            grouped world
            spawnReviewer world "a1" "blockers"
            _ <- leadHandsBack world "blockers" "READY\nOk.\n"
            late <-
                hook world "handback" (handedBackBy "blockers-reviewer" "a1" "FAILED\nlate.\n")
            listed <- reviewerLines world

            (late.code, late.out, late.err) `shouldBe` (0, [], [])
            take 1 listed `shouldBe` ["reviewer blockers (locked, standard): done"]
            count "reviewer_handed_back" world `shouldReturn` 1

        it "refuses a hand-back of a reviewer never sent, naming state reviewer spawned" $ \world -> do
            grouped world
            refused <-
                stateIn
                    world
                    "READY\nOk.\n"
                    ["handback", "requirement-reviewer", "--reviewer", "G1"]

            (refused.code, filter ("fix: " `Text.isPrefixOf`) refused.err)
                `shouldBe` (2, ["fix: state reviewer spawned G1  # if its spawn went unrecorded"])

        it "refuses --reviewer on another role's hand-back" $ \world -> do
            grouped world
            refused <-
                stateIn world "READY\nOk.\n" ["handback", "implementer", "--reviewer", "G1"]

            (refused.code, take 1 refused.err)
                `shouldBe` ( 2
                           ,
                               [ "state handback: --reviewer G1 - only the role a reviewer runs as ends it: state handback requirement-reviewer --reviewer G1"
                               ]
                           )

-- | A Balanced review of a PR at @group@, its code tier seeding blockers, with requirements R1 and R2.
atGroup :: IORef World -> IO ()
atGroup world = do
    _ <- atTier world ["--pr", prUrl]
    _ <- succeeded =<< state world ["record", "tier.done", "code"]
    addRequirements world

-- | At @review_agents@: blockers and G1, of R1 and R2, planted, no worker sent.
grouped :: IORef World -> IO ()
grouped world = do
    atGroup world
    _ <- succeeded =<< state world ["record", "group.done", "R1,R2"]
    pure ()

-- | The lead pipes a reviewer's hand-back in, as the hook would have recorded it.
leadHandsBack :: IORef World -> Text -> ByteString -> IO [Text]
leadHandsBack world reviewer report =
    succeeded
        =<< stateIn world report ["handback", reviewerRole reviewer, "--reviewer", reviewer]

-- | The @handback@ key of a row's payload, if it has one.
handbackOf :: EventRow -> Maybe Aeson.Value
handbackOf row = Aeson.decodeStrictText @Aeson.Object row.payload >>= KeyMap.lookup "handback"

-- | How many lines of this event type the run's log holds.
count :: Text -> IORef World -> IO Int
count kind world = length . filter (== kind) <$> loggedEvents world

-- | The lead spawns reviewer @agent@ on this reviewer, its spawner's hook binding it.
spawnReviewer :: IORef World -> Text -> Text -> IO ()
spawnReviewer world agent reviewer = spawnReviewerAs world (reviewerRole reviewer) agent reviewer

-- | 'spawnReviewer' of an agent of this role.
spawnReviewerAs :: IORef World -> Text -> Text -> Text -> IO ()
spawnReviewerAs world role agent reviewer = do
    _ <-
        succeeded
            =<< hook
                world
                "spawn"
                (spawnedWith role agent ("Reviewer: " <> reviewer <> "\nReview it.\n"))
    _ <- succeeded =<< hook world "bind" (spawnResultOf role agent)
    pure ()

reviewerLines :: IORef World -> IO [Text]
reviewerLines world =
    filter ("reviewer " `Text.isPrefixOf`) <$> (succeeded =<< state world ["tasks"])

-- | A review run of this target past its Fuel, at Balanced; @state next@'s advice at tier.
atTier :: IORef World -> [Text] -> IO [Text]
atTier world target = do
    _ <- startedIn world (["--flow", "review"] <> target)
    _ <- succeeded =<< state world ["record", "fuel.set", "balanced"]
    succeeded =<< state world ["next"]
