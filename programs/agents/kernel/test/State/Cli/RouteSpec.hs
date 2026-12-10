module State.Cli.RouteSpec (spec) where

import Data.Maybe (isJust, isNothing)
import Data.Text (Text)
import Data.Text qualified as Text
import Hedgehog (Gen, assert, forAll, (===))
import Hedgehog.Gen qualified as Gen
import Hedgehog.Range qualified as Range
import State.Cli.Route
import State.FlowName (FlowName (..))
import State.Protocol.Hook (Agent (..), Caller (..), Gate (..), LeadSkill (..))
import State.Run.Event (AgentRole (..))
import State.Run.EventGen (genRunId, runId)
import State.Run.RunGen (loadSteps)
import State.Step.Artifact (shellWord)
import Test.Hspec (Spec, describe, it, runIO, shouldBe, shouldSatisfy)
import Test.Hspec.Hedgehog (hedgehog)

spec :: Spec
spec = describe "routing a shell command's state calls" $ do
    steps <- runIO loadSteps
    let calls = stateCalls steps "/work"
        at = StateCall

    describe "the state calls of a command" $ do
        it "finds a call in the hook's directory" $
            calls "state next" `shouldBe` [at "/work" "next" "state next"]

        it "moves the calls after a cd, absolute or relative to the directory before" $
            [calls "cd /wt && state next", calls "cd wt && state pending; state next"]
                `shouldBe` [ [at "/wt" "next" "state next"]
                           , [at "/work/wt" "pending" "state pending", at "/work/wt" "next" "state next"]
                           ]

        it "splits at every list and pipe operator" $
            map
                (map (.sub) . calls)
                [ "state next || state pending"
                , "state next | tail -5"
                , "state next & state pending"
                , "state next\nstate pending"
                ]
                `shouldBe` [["next", "pending"], ["next"], ["next", "pending"], ["next", "pending"]]

        it "reads quotes, so an operator in an argument splits nothing" $
            calls "state ask --kind Design 'a && b; c' \"d | e\""
                `shouldBe` [at "/work" "ask" "state ask --kind Design 'a && b; c' \"d | e\""]

        it "reads a line continuation as nothing" $
            calls "cd /wt \\\n  && state next" `shouldBe` [at "/wt" "next" "state next"]

        it
            "reads a here-document's body as no command, its delimiter kept in the call's text"
            $ calls "state next <<'EOF'\nstate pending\nEOF\nstate next"
                `shouldBe` [at "/work" "next" "state next <<'EOF'", at "/work" "next" "state next"]

        it "drops a redirection from the call's argv but keeps it in its text" $
            calls "state next 2>&1 | tail -3"
                `shouldBe` [at "/work" "next" "state next 2>&1"]

        it "reads a quoted redirection target as one word, spaces and all" $
            calls "state next < \"/notes/plan one.md\" && state pending"
                `shouldBe` [ at "/work" "next" "state next < \"/notes/plan one.md\""
                           , at "/work" "pending" "state pending"
                           ]

        it
            "routes no call that reads no run: init, help, render, or argv state refuses (#468)"
            $ map
                calls
                [ "state init --notes /n"
                , "state help"
                , "state next --help"
                , "state render stop-rule"
                , "state nope"
                ]
                `shouldBe` replicate 5 []

        it
            "routes no show, which names its run, but routes next, pending and a write (#468)"
            $ map
                (map (.sub) . calls)
                ["state show", "state next", "state pending", "state void 3 --why typo"]
                `shouldBe` [[], ["next"], ["pending"], ["void"]]

        it "routes no need's close, which names its run, but routes a need's record" $
            map
                (map (.sub) . calls)
                [ "state record user_needed 0a1b2c3d:5 --done"
                , "state record user_needed 'log in to the console'"
                ]
                `shouldBe` [[], ["record"]]

        it
            "routes nothing it cannot read: a subshell, a substitution, a heredoc, an open quote"
            $ map
                calls
                [ "(cd /wt && state next)"
                , "state record x --note \"$(date)\""
                , "state ask <<EOF\nhi\nEOF"
                , "state next 'open"
                ]
                `shouldBe` replicate 4 []

        it "routes no call after a cd to a directory it cannot name" $
            map
                calls
                [ "cd $WT && state next"
                , "cd ~/wt && state next"
                , "cd - && state next"
                , "cd && state next"
                ]
                `shouldBe` replicate 4 []

        it "ignores a comment and a command that is not state" $
            calls "git status # state next" `shouldBe` []

        it "a_call_after_cd_runs_in_that_directory" . hedgehog $ do
            dir <- forAll genDir
            sub <- forAll (Gen.element ["next", "pending"])
            stateCalls steps "/work" ("cd " <> Text.pack dir <> " && state " <> sub)
                === [at dir sub ("state " <> sub)]

        it "a_single_quoted_directory_reads_back_whole" . hedgehog $ do
            dir <-
                forAll (Gen.string (Range.linear 1 20) (Gen.filter (/= '\'') Gen.unicode))
            map
                (.dir)
                (stateCalls steps "/" ("cd '/" <> Text.pack dir <> "' && state next"))
                === ["/" <> dir]

        it "a_shell_word_reads_back_whole_line_breaks_and_quotes_included" . hedgehog $ do
            word <-
                forAll
                    ( Text.pack
                        <$> Gen.string
                            (Range.linear 0 20)
                            (Gen.frequency [(3, Gen.element ("\n'\"\\$ " :: String)), (7, Gen.unicode)])
                    )
            fmap (map (.tokens)) (segments ("state " <> shellWord word))
                === Just [["state", word]]

    describe "whether a command calls state"
        $ it
            "finds a state call in any simple command, never as another command's argument"
        $ map
            callsState
            ["state next", "cd /x && state next", "state nonsense", "ls", "echo state"]
            `shouldBe` [True, True, True, False, False]

    describe "the verdict" $ do
        let bound = runId "0a1b2c3d"
            routed = route bound "/repo/.claude/worktrees/child"
            next = at "/repo" "next" "state next"
            own = Just (Target "/repo/.claude/worktrees/child" Nothing)
            other = Just (Target "/repo" Nothing)
            childOf parent = Just (Target "/repo/.claude/worktrees/grandchild" (Just (runId parent)))
            inChild = at "/repo/.claude/worktrees/grandchild"
            green = inChild "record" "state record await_ci.green"
            answer = inChild "answer" "state answer 0e0e0e0e:1 postgres"
            nextInChild = inChild "next" "state next"
        it "allows a call in the bound worktree" $
            routed [(next, own)] `shouldBe` Nothing

        it
            "allows a record and an answer in the worktree of the bound run's child (#489)"
            $ routed [(green, childOf "0a1b2c3d"), (answer, childOf "0a1b2c3d")]
                `shouldBe` Nothing

        it "allows a stop in the worktree of the bound run's child (#588)" $
            routed [(inChild "stop" "state stop failed died", childOf "0a1b2c3d")]
                `shouldBe` Nothing

        it
            "allows a next in the worktree of the bound run's child, as a review-lead drives its review run (#660)"
            $ routed [(nextInChild, childOf "0a1b2c3d")] `shouldBe` Nothing

        it "denies a record in the worktree of another run's child, naming the fix" $
            routed [(green, childOf "0f0f0f0f")]
                `shouldBe` Just
                    ( "state record: the run at /repo/.claude/worktrees/grandchild is not this agent's - this agent is bound to run 0a1b2c3d at /repo/.claude/worktrees/child\n"
                        <> "fix: cd /repo/.claude/worktrees/child && state record await_ci.green\n"
                    )

        it
            "denies a next in the worktree of another run's child, as of a grandchild or a sibling's child"
            $ routed [(nextInChild, childOf "0f0f0f0f")]
                `shouldSatisfy` maybe
                    False
                    ("fix: cd /repo/.claude/worktrees/child && state next\n" `Text.isSuffixOf`)

        it "denies a record in a worktree whose run is no child" $
            routed
                [(green, Just (Target "/repo/.claude/worktrees/grandchild" Nothing))]
                `shouldSatisfy` maybe False ("state record:" `Text.isPrefixOf`)

        it "denies a child's call in its parent's worktree" $
            route
                (runId "0e0e0e0e")
                "/repo/.claude/worktrees/grandchild"
                [(next, Just (Target "/repo/.claude/worktrees/child" Nothing))]
                `shouldSatisfy` maybe
                    False
                    ( "state next: the run at /repo/.claude/worktrees/child is not this agent's"
                        `Text.isPrefixOf`
                    )

        it
            "denies a call in another worktree, even the one the bound worktree sits in, naming the fix (#411)"
            $ routed [(next, other)]
                `shouldBe` Just
                    ( "state next: the run at /repo is not this agent's - this agent is bound to run 0a1b2c3d at /repo/.claude/worktrees/child\n"
                        <> "fix: cd /repo/.claude/worktrees/child && state next\n"
                    )

        it
            "compares a call to the worktree the run store places the bound run at (#608)"
            $ map
                ( \target ->
                    route bound "/state/worktrees/0a1b2c3d" [(next, Just (Target target Nothing))]
                )
                ["/state/worktrees/0a1b2c3d", "/repo/.claude/worktrees/child"]
                `shouldBe` [ Nothing
                           , Just
                                ( "state next: the run at /repo/.claude/worktrees/child is not this agent's - this agent is bound to run 0a1b2c3d at /state/worktrees/0a1b2c3d\n"
                                    <> "fix: cd /state/worktrees/0a1b2c3d && state next\n"
                                )
                           ]

        it "denies a call in no worktree" $
            routed [(at "/tmp" "pending" "state pending", Nothing)]
                `shouldSatisfy` maybe False ("state pending: /tmp is in no git worktree" `Text.isPrefixOf`)

        it "denies by the first call at another run" $
            routed [(next, own), (at "/repo" "pending" "state pending", other)]
                `shouldSatisfy` maybe False ("state pending:" `Text.isPrefixOf`)

        it "quotes a bound worktree a shell would split" $
            route (runId "0a1b2c3d") "/home/me/my repo" [(next, other)]
                `shouldSatisfy` maybe False ("fix: cd '/home/me/my repo' && state next\n" `Text.isSuffixOf`)

        it "a_call_in_the_bound_or_a_direct_child_worktree_goes_on" . hedgehog $ do
            run <- forAll genRunId
            target <-
                forAll
                    ( Gen.element
                        [ Target "/bound" Nothing
                        , Target "/bound" (Just run)
                        , Target "/child" (Just run)
                        ]
                    )
            call <- forAll genRoutedCall
            route run "/bound" [(call, Just target)] === Nothing

        it "a_call_in_any_other_worktree_is_denied" . hedgehog $ do
            run <- forAll genRunId
            parent <- forAll (Gen.maybe (Gen.filter (/= run) genRunId))
            call <- forAll genRoutedCall
            assert (isJust (route run "/bound" [(call, Just (Target "/other" parent))]))

    initSpec

    gateSpec

initSpec :: Spec
initSpec = describe "a state init with a command after it" $ do
    it "denies the review-lead's chained init, naming the fix" $
        initNotLast
            "cd /p && state init --flow review --parent 0a1b2c3d --pr https://github.com/o/r/pull/7 && state record fuel.set max && state next"
            `shouldBe` Just
                ( "state init: state init --flow review --parent 0a1b2c3d --pr https://github.com/o/r/pull/7 is followed by another command - a later command can fail the call or cut the run line init prints\n"
                    <> "fix: cd /p && state init --flow review --parent 0a1b2c3d --pr https://github.com/o/r/pull/7  # run state init alone: it binds you only when its call succeeds; then follow the lines it prints\n"
                )

    it "denies a piped init, a listed one and a chained resume" $
        map
            initNotLast
            [ "state init --notes /n | tail -3"
            , "state init --notes /n; state next"
            , "state init --resume 0a1b2c3d && state next"
            ]
            `shouldSatisfy` all isJust

    it "allows an init alone, after a cd, or with its output redirected" $
        map
            initNotLast
            [ "state init --notes /n"
            , "cd /wt && state init --notes /n"
            , "state init --resume 0a1b2c3d 2>&1"
            ]
            `shouldBe` replicate 3 Nothing

    it "an_init_followed_by_any_command_is_denied" . hedgehog $ do
        initLine <- forAll genInit
        operator <- forAll (Gen.element ["&&", "||", ";", "&", "|", "\n"])
        later <-
            forAll
                (Gen.element ["state next", "state record fuel.set max", "tail -5", "echo done"])
        assert (isJust (initNotLast (initLine <> " " <> operator <> " " <> later)))

    it "an_init_last_is_never_denied" . hedgehog $ do
        before <-
            forAll (Gen.element ["", "cd /wt && ", "git status; ", "state pending || "])
        initLine <- forAll genInit
        assert (isNothing (initNotLast (before <> initLine)))

gateSpec :: Spec
gateSpec = describe "the gate of an agent bound to no run" $ do
    let denied lead = map (gate lead Nothing)
        writes =
            [Edits (Just "/w/a.hs"), Writes (Just "/w/b.md"), Spawns Nothing Nothing]
                <> map RunsShell recordedCommands
        initFix = "fix: state init --notes \"/tmp/engineer-<owner>-<repo>-<slug>/\"\n"
    it "denies a typed /engineer's edit, naming the init that starts its run" $
        gate engineer Nothing (Edits (Just "/w/a.hs"))
            `shouldBe` Just
                ( "state init: this lead has no run, so its edit waits - a lead's writes go in its run's record, which `state init` starts\n"
                    <> initFix
                )

    it "names the init that takes the worktree's live run over, then a new run's" $
        gate engineer (Just (runId "0a1b2c3d")) (Edits (Just "/w/a.hs"))
            `shouldSatisfy` maybe
                False
                ( "fix: state init --resume 0a1b2c3d  # takes run 0a1b2c3d over and binds this session; run state init alone: it binds you only when its call succeeds, and a piped or filtered init binds none\nfix: state init --notes \"/tmp/engineer-<owner>-<repo>-<slug>/\"  # a new run\n"
                    `Text.isSuffixOf`
                )

    it "points a spawned lead at its prompt's init even where a run lives" $
        gate RoleLead (Just (runId "0a1b2c3d")) (Spawns Nothing Nothing)
            `shouldSatisfy` maybe
                False
                ("fix: run the `state init` line in your prompt, as written\n" `Text.isSuffixOf`)

    it
        "denies a skill lead's every write, spawn, commit, push and PR opened or merged"
        $ denied engineer writes
            `shouldSatisfy` all (maybe False (initFix `Text.isSuffixOf`))

    it "points a typed /10x-engineer at the init its run directory takes" $
        denied (SkillLead TenXSkill) writes
            `shouldSatisfy` all
                ( maybe
                    False
                    ( "fix: state init --notes \"$PWD\" --flow 10x  # in the run directory Intake or Resume names\n"
                        `Text.isSuffixOf`
                    )
                )

    it "points a typed /architect at the architect's init" $
        denied (SkillLead ArchitectSkill) writes
            `shouldSatisfy` all
                ( maybe
                    False
                    ( "fix: state init --notes \"/tmp/architect-<owner>-<repo>-<slug>/\" --flow architect\n"
                        `Text.isSuffixOf`
                    )
                )

    it "points a spawned lead at the init line in its prompt" $
        denied RoleLead writes
            `shouldSatisfy` all
                ( maybe
                    False
                    ("fix: run the `state init` line in your prompt, as written\n" `Text.isSuffixOf`)
                )

    it "points a root session started as review-lead at the review flow's init" $
        denied (RootLead ReviewFlow) writes
            `shouldSatisfy` all
                ( maybe
                    False
                    ( "fix: state init --notes \"/tmp/review-<owner>-<repo>-<slug>/\" --flow review --pr \"<pr-url>\"\n"
                        `Text.isSuffixOf`
                    )
                )

    it "names the command it denies, found among a compound's simple commands" $
        gate engineer Nothing (RunsShell "git add . && git commit -m x")
            `shouldSatisfy` maybe
                False
                ("state init: this lead has no run, so `git commit -m x` waits" `Text.isPrefixOf`)

    it "lets a lead read, research and run state" $
        denied engineer (map RunsShell readCommands)
            `shouldBe` map (const Nothing) readCommands

    it "lets a command it cannot read go on" $
        denied
            RoleLead
            ( map
                RunsShell
                ["(git commit -m x)", "echo \"$(git push)\"", "git commit -m 'open"]
            )
            `shouldBe` replicate 3 Nothing

    it "never_gates_an_agent_that_leads_nothing" . hedgehog $ do
        call <- forAll (Gen.element (writes <> map RunsShell readCommands))
        gate NotLead Nothing call === Nothing

    it "leads by a role that leads a flow, else by a lead skill begun" $
        [ leadOf (spawned "engineer") (Just TenXSkill)
        , leadOf (spawned "10x") Nothing
        , leadOf (spawned "implementer") Nothing
        , leadOf (Root Nothing) Nothing
        , leadOf (Root Nothing) (Just TenXSkill)
        ]
            `shouldBe` [RoleLead, RoleLead, NotLead, NotLead, SkillLead TenXSkill]

    it "leads a root session by the flow its role leads, a review-lead's too" $
        [ leadOf (root "review-lead") Nothing
        , leadOf (root "engineer") (Just TenXSkill)
        , leadOf (root "build") Nothing
        , leadOf (root "build") (Just ArchitectSkill)
        , leadOf (spawned "review-lead") Nothing
        ]
            `shouldBe` [ RootLead ReviewFlow
                       , RootLead EngineerFlow
                       , NotLead
                       , SkillLead ArchitectSkill
                       , NotLead
                       ]
  where
    engineer = SkillLead EngineerSkill
    spawned role = SpawnedAgent (Agent Nothing (Just (AgentRole role)))
    root = Root . Just . AgentRole
    recordedCommands =
        [ "git commit -m x"
        , "git push"
        , "git -C /wt push -u origin HEAD"
        , "gh pr create --draft"
        , "gh pr merge 7 --squash"
        , "git add . && git commit -m x"
        ]
    readCommands =
        [ "git status"
        , "git log --oneline -3"
        , "gh pr view 7"
        , "state next"
        , "state init --notes /tmp/n --task t"
        , "echo git commit"
        ]

-- | A new or resumed init line.
genInit :: Gen Text
genInit =
    Gen.element
        [ "state init --notes /n"
        , "state init --flow review --parent 0a1b2c3d --pr https://github.com/o/r/pull/7"
        , "state init --resume 0a1b2c3d"
        ]

-- | A routed call, some reaching a child run before #660 and some not.
genRoutedCall :: Gen StateCall
genRoutedCall =
    Gen.element
        [ StateCall "/d" "next" "state next"
        , StateCall "/d" "record" "state record await_ci.green"
        , StateCall "/d" "stop" "state stop failed why"
        , StateCall "/d" "pending" "state pending"
        ]

-- | An absolute directory of plain path words, which a shell reads as written.
genDir :: Gen FilePath
genDir =
    concatMap ('/' :)
        <$> Gen.list
            (Range.linear 1 4)
            ( Gen.string
                (Range.linear 1 8)
                (Gen.element (['a' .. 'z'] <> ['0' .. '9'] <> "._-"))
            )
