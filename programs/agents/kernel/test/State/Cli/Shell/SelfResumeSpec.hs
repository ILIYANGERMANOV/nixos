{- | A lead's self-resume over the test doubles (#649): its context crossing
the limits @AGENT_CONTEXT_LIMITS@ names, handover mode's spawns, and the
relay a launcher asks before it starts a successor. The test stands in for
the launcher: it runs @state relay@ and starts the successor's session.
-}
module State.Cli.Shell.SelfResumeSpec (spec) where

import Control.Monad ((<=<))
import Data.Aeson (Value (..), object, (.=))
import Data.ByteString.Lazy qualified as LBS
import Data.IORef (IORef)
import Data.Maybe (isJust, listToMaybe)
import Data.Text (Text)
import Data.Text qualified as Text
import Data.Text.Encoding (encodeUtf8)
import Numeric.Natural (Natural)
import State.Cli.Shell.World
import State.Run.RunGen (breakdownArgs, plainTask, resumeTail)
import Test.Hspec (Spec, before, describe, it, shouldBe, shouldSatisfy)

spec :: Spec
spec = describe "self-resume over the doubles" $ before newWorld $ do
    it
        "starts the drain at the warn limit, then warns at the hard stop, each once as the context crosses it"
        $ \world -> do
            _ <- drive world atResearch
            limited world

            warned <- hook world "context" (contextAt 90 150)
            between <- hook world "context" (contextAt 150 180)
            final <- hook world "context" (contextAt 180 250)
            past <- hook world "context" (contextAt 250 300)

            events <- loggedEvents world
            (map (.code) [warned, between, final, past], filter selfResume events)
                `shouldBe` ([0, 0, 0, 0], ["drain_started", "hard_stop_crossed"])
            (contextOf between, contextOf past) `shouldBe` (Nothing, Nothing)
            contextOf warned
                `shouldSatisfy` maybe False ("handover mode" `Text.isInfixOf`)
            contextOf final
                `shouldSatisfy` maybe
                    False
                    (\said -> all (`Text.isInfixOf` said) ["never stop dead", "`state next` names"])

    it
        "logs a crossing the hook missed at the next call past the limit, as a stale or failed call skips one"
        $ \world -> do
            _ <- drive world atResearch
            limited world

            below <- hook world "context" (contextAt 80 90)
            warned <- hook world "context" (contextAt 110 120)
            stopped <- hook world "context" (contextAt 210 230)

            events <- loggedEvents world
            (contextOf below, filter selfResume events)
                `shouldBe` (Nothing, ["drain_started", "hard_stop_crossed"])
            map (fmap ("handover mode" `Text.isInfixOf`) . contextOf) [warned, stopped]
                `shouldBe` [Just True, Just False]

    it "logs a successor session's own crossing past the limit" $ \world -> do
        run <- boundLead world
        drained world
        resumed <- succeeded =<< state world ["init", "--resume", run]
        _ <-
            succeeded
                =<< hook world "bind" (asSession "s2" (leadInitRan (Text.unlines resumed)))

        predecessor <- hook world "context" (contextAt 150 160)
        successor <- hook world "context" (asSession "s2" (contextAt 150 160))

        events <- loggedEvents world
        (contextOf predecessor, filter selfResume events)
            `shouldBe` (Nothing, ["drain_started", "drain_started"])
        contextOf successor
            `shouldSatisfy` maybe False ("handover mode" `Text.isInfixOf`)

    it "records nothing when AGENT_CONTEXT_LIMITS names no file" $ \world -> do
        _ <- drive world atResearch

        said <- hook world "context" (contextAt 0 1000000)

        events <- loggedEvents world
        (said.code, filter selfResume events) `shouldBe` (0, [])

    it "shows a lead its context under a state call, and nothing under another call" $ \world -> do
        _ <- drive world atResearch
        limitedAt world 100000 200000

        underState <-
            hook world "context" (stateCalledAt "cd /work && state next" 1000 50000)
        underRead <- hook world "context" (contextAt 1000 50000)

        (contextOf underState, contextOf underRead)
            `shouldBe` (Just "context 50k · handover 100k · room 50k\n", Nothing)

    it "shows a lead no context under a shell call that runs no state" $ \world -> do
        _ <- drive world atResearch
        limitedAt world 100000 200000

        underLs <- hook world "context" (stateCalledAt "ls" 1000 50000)

        contextOf underLs `shouldBe` Nothing

    it
        "shows a lead its context before the notice of a limit it crossed, and under a state call past it"
        $ \world -> do
            _ <- drive world atResearch
            limitedAt world 100000 200000

            crossed <- hook world "context" (contextAt 90000 150000)
            past <- hook world "context" (stateCalledAt "state next" 150000 160000)

            fmap firstLine (contextOf crossed)
                `shouldSatisfy` maybe
                    False
                    ( \(line, rest) ->
                        line == "context 150k · draining · hard stop 200k"
                            && "state: context past its handover limit" `Text.isInfixOf` rest
                    )
            contextOf past `shouldBe` Just "context 160k · draining · hard stop 200k\n"

    it
        "shows a lead the drain and its hard stop, no room, from the handover limit on"
        $ \world -> do
            _ <- drive world atResearch
            limitedAt world 100000 200000

            atHandover <- hook world "context" (contextAt 90000 100000)

            fmap firstLine (contextOf atHandover)
                `shouldSatisfy` maybe
                    False
                    ( \(line, rest) ->
                        line == "context 100k · draining · hard stop 200k"
                            && "state: context past its handover limit" `Text.isInfixOf` rest
                    )

    it "shows a lead its context before the refusal to log a limit it crossed" $ \world -> do
        _ <- drive world atResearch
        limitedAt world 100000 200000
        editLog world appendUnread

        refused <- hook world "context" (contextAt 90000 150000)

        fmap firstLine (contextOf refused)
            `shouldSatisfy` maybe
                False
                ( \(line, rest) ->
                    line == "context 150k · draining · hard stop 200k"
                        && "cannot read" `Text.isInfixOf` rest
                )

    it
        "shows no context under a state call with no size, no limits, or by a flow's worker"
        $ \world -> do
            _ <- drive world atResearch
            unlimited <- hook world "context" (stateCalledAt "state next" 1000 50000)
            limitedAt world 100000 200000

            sizeless <-
                hook world "context" $
                    hookEvent
                        Null
                        [ "event" .= String "afterTool"
                        , "tool" .= String "shell"
                        , "call" .= Null
                        , "input" .= object ["command" .= String "state next"]
                        , "output" .= object []
                        , "context" .= Null
                        ]
            worker <-
                hook world "context" $
                    calledAt
                        (object ["id" .= String "a1", "role" .= String "implementer"])
                        "shell"
                        (object ["command" .= String "state next"])
                        1000
                        50000

            map (\said -> (said.code, contextOf said)) [unlimited, sizeless, worker]
                `shouldBe` replicate 3 (0, Nothing)

    it "allows a researcher and refuses new work in handover mode" $ \world -> do
        _ <- boundLead world
        drained world

        researcher <- hook world "route" (spawned "researcher")
        refused <- traverse (hook world "route" . spawned) bigWork

        (denialOf researcher, map (isJust . denialOf) refused)
            `shouldBe` (Nothing, map (const True) bigWork)

    it
        "lets a drain spawn the engineer a task recorded spawning before it waits on, once"
        $ \world -> do
            _ <- boundTenX world
            _ <- succeeded =<< state world ["record", "spawning", "t1"]
            drained world

            -- Both hooks fire on one spawn call, the spawn hook's span logged first.
            spanned <- hook world "spawn" (spawned "engineer")
            routed <- hook world "route" (spawned "engineer")
            again <- hook world "route" (spawnedAs "engineer" "a2")

            events <- loggedEvents world
            (spanned.code, denialOf routed, isJust (denialOf again))
                `shouldBe` (0, Nothing, True)
            filter (== "spawn_refused") events `shouldBe` []

    it
        "advises the spawn a drain owes for a task recorded spawning before it, then awaits the task"
        $ \world -> do
            _ <- boundTenX world
            _ <- succeeded =<< state world ["record", "spawning", "t1"]
            drained world

            owed <- succeeded =<< state world ["next"]
            _ <- succeeded =<< hook world "spawn" (spawned "engineer")
            paid <- succeeded =<< state world ["next"]

            (take 1 owed, take 1 paid)
                `shouldBe` ( ["SPAWN engineer --task t1 background: yes"]
                           , ["AWAIT children: tasks t1 - end your turn; each hand-back wakes you"]
                           )

    it
        "tells a drain that owes a spawn to make it, in its advice and its handover refusal, forbidding it nowhere"
        $ \world -> do
            _ <- boundTenX world
            _ <- succeeded =<< state world ["record", "spawning", "t1"]
            limited world
            warned <- hook world "context" (contextAt 90 150)

            owed <- succeeded =<< state world ["next"]
            _ <- succeeded =<< state world goal
            refused <- state world handover

            let said = maybe [] Text.lines (contextOf warned) <> owed <> refused.err
            filter (owedSpawn `Text.isInfixOf`) said `shouldSatisfy` ((== 3) . length)
            filter ("no new work" `Text.isInfixOf`) said `shouldBe` []

    it
        "refuses to record a task spawning once the drain started, naming the handover"
        $ \world -> do
            _ <- boundTenX world
            drained world

            refused <- state world ["record", "spawning", "t1"]

            events <- loggedEvents world
            (refused.code, filter (== "spawning") events) `shouldBe` (2, [])
            Text.unlines refused.err
                `shouldSatisfy` \said -> all (`Text.isInfixOf` said) ["state handover", "`state next`"]

    it
        "keeps the predecessor in handover mode after its handover, and lets its successor spawn"
        $ \world -> do
            run <- boundLead world
            drained world
            _ <- succeeded =<< state world goal
            _ <- succeeded =<< state world handover
            _ <- succeeded =<< state world relaySuccessor
            resumed <- succeeded =<< state world ["init", "--resume", run]
            _ <-
                succeeded
                    =<< hook world "bind" (asSession "s2" (leadInitRan (Text.unlines resumed)))

            predecessor <- hook world "route" (spawned "implementer")
            successor <- hook world "route" (asSession "s2" (spawned "implementer"))

            (isJust (denialOf predecessor), denialOf successor) `shouldBe` (True, Nothing)

    it
        "tells a predecessor denied a spawn while it drains to record its handover"
        $ \world -> do
            _ <- boundLead world
            drained world

            denied <- hook world "route" (spawned "implementer")

            denialOf denied
                `shouldSatisfy` maybe
                    False
                    ( \said ->
                        all
                            (`Text.isInfixOf` said)
                            [owedSpawn, "unless it is recorded", "what `state next` prints"]
                    )

    it
        "names the launch line state next prints to a predecessor denied a spawn after its handover"
        $ \world -> do
            _ <- boundLead world
            drained world
            _ <- succeeded =<< state world goal
            _ <- succeeded =<< state world handover
            exported world "STATE_SESSION" "s1"
            exported world "AGENT_RELAY" "fake-relay"
            advised <- succeeded =<< state world ["next"]
            launch <-
                maybe
                    (fail "state next printed no RUN line")
                    pure
                    (Text.stripPrefix "RUN " =<< listToMaybe advised)

            denied <- hook world "route" (spawned "implementer")

            denialOf denied
                `shouldSatisfy` maybe False (("`" <> launch <> "`") `Text.isInfixOf`)

    it "lets a session resumed by hand after a drain with no handover spawn" $ \world -> do
        run <- boundLead world
        drained world
        resumed <- succeeded =<< state world ["init", "--resume", run]
        _ <-
            succeeded
                =<< hook world "bind" (asSession "s2" (leadInitRan (Text.unlines resumed)))

        predecessor <- hook world "route" (spawned "implementer")
        resumedByHand <- hook world "route" (asSession "s2" (spawned "implementer"))

        (isJust (denialOf predecessor), denialOf resumedByHand)
            `shouldBe` (True, Nothing)

    it
        "names the launcher AGENT_RELAY names once handed over, else the session's end"
        $ \world -> do
            run <- boundLead world
            drained world
            _ <- succeeded =<< state world goal
            _ <- succeeded =<< state world handover
            -- The lead's shell names its session, as the SessionStart hook exports it.
            exported world "STATE_SESSION" "s1"

            byHand <- succeeded =<< state world ["next"]
            exported world "AGENT_RELAY" "fake-relay"
            launched <- succeeded =<< state world ["next"]

            (take 1 byHand, take 1 launched)
                `shouldBe` ( ["RUN state show"]
                           , ["RUN fake-relay " <> run <> " 1 '/engineer resume " <> run <> "'"]
                           )

    it "prints the launch line state next prints as a context handover's last line" $ \world -> do
        run <- boundLead world
        drained world
        _ <- succeeded =<< state world goal
        exported world "STATE_SESSION" "s1"
        exported world "AGENT_RELAY" "fake-relay"

        handedOver <- succeeded =<< state world handover
        advised <- succeeded =<< state world ["next"]

        (take 1 (reverse handedOver), take 1 advised)
            `shouldBe` ( ["RUN fake-relay " <> run <> " 1 '/engineer resume " <> run <> "'"]
                       , ["RUN fake-relay " <> run <> " 1 '/engineer resume " <> run <> "'"]
                       )

    it "names the user's resume line once a root run handed over with no launcher" $ \world -> do
        run <- boundLead world
        drained world
        _ <- succeeded =<< state world goal
        _ <- succeeded =<< state world handover
        exported world "STATE_SESSION" "s1"

        byHand <- succeeded =<< state world ["next"]

        byHand
            `shouldSatisfy` any (("`/engineer resume " <> run <> "`") `Text.isInfixOf`)

    it
        "refuses state next and state record from a session that has not taken a handed-over run over, naming its take-over"
        $ \world -> do
            run <- boundLead world
            drained world
            _ <- succeeded =<< state world goal
            _ <- succeeded =<< state world handover
            handedOver <- loggedEvents world
            exported world "STATE_SESSION" "s2"

            advanced <- state world ["next"]
            record <- state world goal

            after <- loggedEvents world
            (map (.code) [advanced, record], after == handedOver)
                `shouldBe` ([2, 2], True)
            map (.err) [advanced, record]
                `shouldSatisfy` all
                    (any (("fix: state init --resume " <> run) `Text.isPrefixOf`))

    it "lets a session that has not taken a handed-over run over read it" $ \world -> do
        _ <- boundLead world
        drained world
        _ <- succeeded =<< state world goal
        _ <- succeeded =<< state world handover
        exported world "STATE_SESSION" "s2"

        shown <- state world ["show"]

        shown.code `shouldBe` 0

    it "lets a caller of no known session drive a handed-over run" $ \world -> do
        _ <- boundLead world
        drained world
        _ <- succeeded =<< state world goal
        _ <- succeeded =<< state world handover

        advanced <- state world ["next"]

        advanced.code `shouldBe` 0

    it "lets the session that took a handed-over run over drive it" $ \world -> do
        run <- boundLead world
        drained world
        _ <- succeeded =<< state world goal
        _ <- succeeded =<< state world handover
        exported world "STATE_SESSION" "s2"
        resumed <- succeeded =<< state world ["init", "--resume", run]
        _ <-
            succeeded
                =<< hook world "bind" (asSession "s2" (leadInitRan (Text.unlines resumed)))

        advanced <- state world ["next"]

        advanced.code `shouldBe` 0

    it "names no resume line once a child run handed over with no launcher" $ \world -> do
        parent <- tenXAtFanOut world
        atWorktree world childWorktree
        started <-
            state world ["init", "--notes", "/child", "--parent", parent, "--task", "t1"]
        _ <- succeeded =<< hook world "bind" (leadInitRan (Text.unlines started.out))
        drained world
        _ <- succeeded =<< state world goal
        _ <- succeeded =<< state world handover
        exported world "STATE_SESSION" "s1"

        byHand <- succeeded =<< state world ["next"]

        (take 1 byHand, any ("resume" `Text.isInfixOf`) byHand)
            `shouldBe` (["RUN state show"], False)

    it "names the launcher once handed over at a fork of child runs" $ \world -> do
        run <- boundLead world
        drained world
        _ <- succeeded =<< state world goal
        _ <- succeeded =<< state world spawnReview
        _ <- succeeded =<< state world handover
        exported world "STATE_SESSION" "s1"
        exported world "AGENT_RELAY" "fake-relay"

        launched <- succeeded =<< state world ["next"]

        take 1 launched
            `shouldBe` ["RUN fake-relay " <> run <> " 1 '/engineer resume " <> run <> "'"]

    it "hands over rather than brief a child run while it drains" $ \world -> do
        _ <- boundLead world
        drained world
        _ <- succeeded =<< state world goal
        _ <- succeeded =<< state world spawnReview

        advised <- succeeded =<< state world ["next"]

        take 1 advised `shouldBe` ["RUN " <> handoverLine]

    it "hands over before the new work it keeps while no agent is at work" $ \world -> do
        _ <- drive world (Record ["fuel.set", "balanced"] : toSliceStep)
        leading <- succeeded =<< state world ["next"]
        drained world

        advised <- succeeded =<< state world ["next"]

        take 1 advised `shouldBe` ["RUN " <> handoverLine]
        filter ("state slice add" `Text.isInfixOf`) advised `shouldSatisfy` (not . null)
        take 1 leading `shouldSatisfy` all ("RUN state slice add" `Text.isPrefixOf`)

    it "hands over before a recorded hand-back's triage while no agent is at work" $ \world -> do
        _ <- drive world (Record ["fuel.set", "balanced"] : atImplement)
        _ <-
            succeeded
                =<< stateIn world "BLOCKED no access\n" ["handback", "implementer", "--slice", "s1"]
        leading <- succeeded =<< state world ["next"]
        drained world

        advised <- succeeded =<< state world ["next"]

        take 1 advised `shouldBe` ["RUN " <> handoverLine]
        filter ("triage: BLOCKED no access" `Text.isInfixOf`) advised
            `shouldSatisfy` (not . null)
        take 1 leading
            `shouldSatisfy` all ("triage: BLOCKED no access" `Text.isInfixOf`)

    it
        "drains past a child lead whose agent ended without a hand-back once the lead records it gone, spending no try"
        $ \world -> do
            parent <- tenXAtFanOut world
            _ <- succeeded =<< state world ["record", "spawning", "t1"]
            child <- childRun world parent "/child" "t1"
            atWorktree world "/work"
            drained world
            _ <- succeeded =<< state world goal

            blocked <- state world handover
            _ <-
                succeeded =<< state world ["record", "gone", child, "its", "session", "closed"]
            shown <- succeeded =<< state world ["show"]
            passed <- state world handover

            (blocked.code, passed.code) `shouldBe` (2, 0)
            blocked.err `shouldSatisfy` any ("agents are at work" `Text.isInfixOf`)
            shown
                `shouldSatisfy` any
                    ( ("task t1: child " <> child <> " released: its session closed, tries 1")
                        `Text.isInfixOf`
                    )

    it
        "resumes a tasked child that handed its run over as a fresh agent, and drains past it, spending no try"
        $ \world -> do
            parent <- tenXAtFanOut world
            _ <- succeeded =<< state world ["record", "spawning", "t1"]
            child <- childRun world parent "/child" "t1"
            _ <- succeeded =<< state world userHandover
            atWorktree world "/work"

            advised <- succeeded =<< state world ["next"]
            shown <- succeeded =<< state world ["show"]
            drained world
            _ <- succeeded =<< state world goal
            passed <- state world handover

            take 1 advised
                `shouldBe` [ "RESUME "
                                <> child
                                <> " handed over (user): a fresh engineer with its spawn prompt"
                                <> resumeTail child
                           ]
            shown
                `shouldSatisfy` any
                    (("task t1: child " <> child <> " handed over (user), tries 1") `Text.isInfixOf`)
            passed.code `shouldBe` 0

    it
        "prints a tasked child's hand-back after its handover, which its parent takes as held, still resuming it"
        $ \world -> do
            parent <- tenXAtFanOut world
            _ <- succeeded =<< state world ["record", "spawning", "t1"]
            child <- childRun world parent "/child" "t1"
            said <- succeeded =<< state world userHandover
            atWorktree world "/work"
            let handback =
                    take 2 (drop 1 (dropWhile (not . Text.isPrefixOf "hand back these lines") said))

            piped <-
                stateIn world (encodeUtf8 (Text.unlines handback)) ["handback", "engineer"]
            advised <- succeeded =<< state world ["next"]

            handback `shouldBe` ["AWAIT handover user", "Run: " <> child]
            piped.code `shouldBe` 0
            take 1 advised
                `shouldBe` [ "RESUME "
                                <> child
                                <> " handed over (user): a fresh engineer with its spawn prompt"
                                <> resumeTail child
                           ]

    it
        "records a child's repeated handover in its parent as its latest, resuming it once"
        $ \world -> do
            parent <- tenXAtFanOut world
            _ <- succeeded =<< state world ["record", "spawning", "t1"]
            child <- childRun world parent "/child" "t1"
            _ <- succeeded =<< state world userHandover
            _ <- succeeded =<< state world (Text.replace "user" "crash" <$> userHandover)
            atWorktree world "/work"

            advised <- succeeded =<< state world ["next"]
            shown <- succeeded =<< state world ["show"]

            filter (Text.isPrefixOf "RESUME ") advised
                `shouldBe` [ "RESUME "
                                <> child
                                <> " handed over (crash): a fresh engineer with its spawn prompt"
                                <> resumeTail child
                           ]
            shown
                `shouldSatisfy` any
                    (("task t1: child " <> child <> " handed over (crash), tries 1") `Text.isInfixOf`)

    it "hands a child over whose parent refuses it, printing its lead's release" $ \world -> do
        parent <- tenXAtFanOut world
        _ <- succeeded =<< state world ["record", "spawning", "t1"]
        child <- childRun world parent "/child" "t1"
        atWorktree world "/work"
        _ <- succeeded =<< state world ["stop", "failed", "the", "plan", "is", "wrong"]
        atWorktree world childWorktree

        said <- succeeded =<< state world userHandover

        said
            `shouldSatisfy` any
                ( ( "fix: hand back the lines above, with this line for your lead to run: state record gone "
                        <> child
                  )
                    `Text.isPrefixOf`
                )

    it "refuses the relay while a worker runs, and relays once it handed back" $ \world -> do
        _ <- drive world atResearch
        _ <- succeeded =<< hook world "spawn" (spawned "researcher")
        _ <- hook world "bind" (spawnResult "researcher")
        drained world
        _ <- succeeded =<< state world goal

        refusedHandover <- state world handover
        _ <- succeeded =<< state world userHandover
        busy <- state world relaySuccessor
        _ <- succeeded =<< hook world "handback" (handedBack "researcher")
        relayed <- state world relaySuccessor
        again <- state world relaySuccessor

        events <- loggedEvents world
        (refusedHandover.code, busy.code, relayed.code, again.code)
            `shouldBe` (2, 2, 0, 2)
        busy.err `shouldSatisfy` any ("agents are at work" `Text.isInfixOf`)
        relayed.out `shouldSatisfy` any ("relay: restart 1 of run " `Text.isPrefixOf`)
        -- No drain_finished: the user's handover came while the researcher worked.
        filter (`elem` ["drain_finished", "relay_refused", "successor_launched"]) events
            `shouldBe` ["relay_refused", "successor_launched"]

    it "refuses the relay of a stopped run, telling how the user reopens it" $ \world -> do
        run <- startedRun world
        drained world
        _ <- succeeded =<< state world goal
        _ <- succeeded =<< state world userHandover
        _ <- succeeded =<< state world ["stop", "blocked", "no", "access"]

        refused <- state world relaySuccessor

        (refused.code, refused.err)
            `shouldBe` ( 2
                       ,
                           [ "state relay: no successor for run "
                                <> run
                                <> " - the run is stopped (state stop)"
                           , "fix: the user resumes it by hand, if at all: state init --resume "
                                <> run
                                <> " --reopen \"<why>\""
                           ]
                       )

    it "logs each step of a self-resume, which state show lists" $ \world -> do
        _ <- drive world atResearch
        _ <- succeeded =<< hook world "spawn" (spawned "researcher")
        _ <- hook world "bind" (spawnResult "researcher")
        limited world
        _ <- hook world "context" (contextAt 90 150)
        _ <- hook world "route" (spawned "implementer")
        _ <- hook world "spawn" (spawned "implementer")
        _ <- succeeded =<< state world goal
        _ <- succeeded =<< hook world "handback" (handedBack "researcher")
        _ <- succeeded =<< state world handover
        _ <- hook world "context" (contextAt 150 250)
        _ <- succeeded =<< state world relaySuccessor
        _ <- hook world "resume" (asSession "s2" sessionStart)
        _ <- succeeded =<< state world ["relay", "ended"]

        events <- loggedEvents world
        shown <- succeeded =<< state world ["show"]
        filter selfResume events
            `shouldBe` [ "drain_started"
                       , "spawn_refused"
                       , "drain_finished"
                       , "hard_stop_crossed"
                       , "successor_launched"
                       , "predecessor_ended"
                       ]
        shown `shouldSatisfy` elem "self-resume:"
  where
    selfResume = (`elem` selfResumeTypes)
    selfResumeTypes =
        [ "hard_stop_crossed"
        , "drain_started"
        , "spawn_refused"
        , "drain_finished"
        , "successor_launched"
        , "relay_refused"
        , "predecessor_ended"
        ]

-- | What every drain text says of a spawn recorded before the drain (#669): make it.
owedSpawn :: Text
owedSpawn = "spawn what is already recorded as owed"

-- | The roles that do new work: handover mode refuses each.
bigWork :: [Text]
bigWork =
    [ "engineer"
    , "implementer"
    , "fixer"
    , "reviewer"
    , "review-lead"
    , "refactorer"
    , "checker"
    , "qa-runner"
    ]

-- | The lead's session bound to a Balanced run at the gather's research state, as its @state init@'s hook binds it; the run's id.
boundLead :: IORef World -> IO Text
boundLead world = do
    started <- state world ["init", "--notes", "/notes"]
    _ <- succeeded =<< hook world "bind" (leadInitRan (Text.unlines started.out))
    _ <- driveOn world atResearch
    runOf world

-- | The lead's session bound to a 10x run at its fan-out of two free tasks, t1 and t2; the run's id.
boundTenX :: IORef World -> IO Text
boundTenX world = do
    started <- state world ["init", "--notes", "/notes", "--flow", "10x"]
    _ <- succeeded =<< hook world "bind" (leadInitRan (Text.unlines started.out))
    mapM_
        (succeeded <=< state world)
        (breakdownArgs [plainTask "t1" [], plainTask "t2" []])
    runOf world

-- | A hook's output split at its first line's end, the newline dropped.
firstLine :: Text -> (Text, Text)
firstLine = fmap (Text.drop 1) . Text.breakOn "\n"

-- | The lead's shell call of this command done, its context grown from these tokens to these.
stateCalledAt :: Text -> Natural -> Natural -> LBS.ByteString
stateCalledAt command = calledAt Null "shell" (object ["command" .= command])

goal :: [Text]
goal = ["record", "instructed", "goal", "build it"]

handover :: [Text]
handover = reviewedHandover "s"

-- | The run moved to the engineer's fork of its child review run.
spawnReview :: [Text]
spawnReview = ["override", "spawn_review", "the", "test", "starts", "here"]

-- | The handover the advice names while no agent is at work, its placeholders unfilled.
handoverLine :: Text
handoverLine =
    "state handover --reason context --summary \"<where the work stands>\" --next \"<the next step>\""

userHandover :: [Text]
userHandover = ["handover", "--reason", "user", "--summary", "s", "--next", "go on"]

relaySuccessor :: [Text]
relaySuccessor =
    [ "relay"
    , "successor"
    , "--session-name"
    , "engineer 1"
    , "--tmux-session"
    , "run-1"
    , "--platform"
    , "linux"
    ]
