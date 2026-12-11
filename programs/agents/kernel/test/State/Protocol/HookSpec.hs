module State.Protocol.HookSpec (spec) where

import Data.Aeson (
    Object,
    Value (..),
    eitherDecode,
    eitherDecodeFileStrict,
    encode,
    object,
    toJSON,
    (.=),
 )
import Data.Aeson.Key qualified as Key
import Data.Aeson.KeyMap qualified as KeyMap
import Data.ByteString.Lazy qualified as LBS
import Data.Char (isSpace)
import Data.Either (isLeft)
import Data.Foldable (for_)
import Data.List (nub)
import Data.List.NonEmpty (NonEmpty (..))
import Data.Map.Strict (Map)
import Data.Map.Strict qualified as Map
import Data.Set qualified as Set
import Data.Text (Text)
import Data.Text qualified as Text
import Data.Time (DiffTime, UTCTime (..), fromGregorian)
import Hedgehog (evalIO, forAll, (===))
import Hedgehog.Gen qualified as Gen
import Hedgehog.Range qualified as Range
import State.Artifact (absPath)
import State.Category.Fuel (Fuel (Balanced))
import State.Category.Graph (Node (..), OpenGraph (..), Place (..))
import State.Category.Step (StateName (..), stepName)
import State.Protocol.Advice (Readiness (..))
import State.Protocol.Binding (
    AgentId (..),
    Key (..),
    SpanLink (..),
    slotOf,
 )
import State.Protocol.Hook
import State.Run.Event (
    AgentRole (..),
    Branch (..),
    Checkout (..),
    DraftPr (..),
    Envelope (..),
    Event (Restarted, SpanEnded, SpanStarted, Spawned, Stopped, Took, Voided),
    Harness (..),
    Model (..),
    ModelId (..),
    Provider (..),
    Response (..),
    Session (..),
    SessionId (..),
    SpanEnding (..),
    SpanStart (..),
    Stop (..),
    StopReason (..),
    Url (..),
    Usage (..),
    parseVerbatim,
    stepTook,
    unreported,
    verbatimText,
 )
import State.Run.EventGen (aWait, fuelSet, line, logOf, run, runId, started)
import State.Run.Fold (RunState (..))
import State.Run.Id (SpanId (..))
import State.Run.Observation (
    ErrorKind (..),
    SessionEndReason (..),
    WatchdogWait,
 )
import State.Run.RunGen (
    architectGraph,
    childOf,
    commit,
    g,
    loadSteps,
    loadStepsWith,
    pickOf,
    plainTask,
    reviewGraph,
    runAt,
    spawnedIn,
    tenXAt,
 )
import State.Run.Trigger (Trigger (..))
import State.Step.Build (Outcome (..), Sing (Cleanup, Refactor))
import State.Step.Review (Outcome (..))
import State.Table (Steps, agentRoles)
import System.Environment (getEnv)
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
spec = describe "the hooks" $ do
    steps <- runIO loadSteps
    vocabulary <-
        runIO
            ( either fail pure
                =<< eitherDecodeFileStrict @Vocabulary
                =<< getEnv "HOOK_VOCABULARY"
            )

    describe "reading an event" $ do
        it "reads a subagent's hand-back, its agent and its input" $
            parseHookEvent
                (beforeTool "handback" fixer (object ["message" .= ("READY" :: Text)]))
                `shouldBe` Right
                    ( BeforeTool
                        (called (Just (Agent (Just (AgentId "a1")) (Just (AgentRole "fixer")))))
                        HandbackTool
                        Nothing
                        (message "READY")
                        Nothing
                        unreported
                        ByAgentCall
                    )

        it "reads a spawn's model, its input.model with the provider of it" $
            parseHookEvent
                ( withField "provider_name" "deepseek" $
                    beforeTool
                        "delegate"
                        Null
                        (Object (KeyMap.insert "model" "deepseek-v4" spawnInput))
                )
                `shouldBe` Right
                    ( BeforeTool
                        (called Nothing)
                        Delegate
                        Nothing
                        (KeyMap.insert "model" "deepseek-v4" spawnInput)
                        (Just (Model "deepseek-v4" (Just (Provider "deepseek"))))
                        unreported
                        ByAgentCall
                    )

        it "reads a beforeTool's provider left out or null as none" $
            map
                (fmap providerOf . parseHookEvent)
                [ without "provider_name" (beforeTool "delegate" Null (Object spawnInput))
                , withNull "provider_name" (beforeTool "delegate" Null (Object spawnInput))
                ]
                `shouldBe` replicate 2 (Right Nothing)

        it "refuses a beforeTool's provider that names no input.model" $
            parseHookEvent
                ( withField
                    "provider_name"
                    "deepseek"
                    (beforeTool "delegate" Null (Object spawnInput))
                )
                `shouldSatisfy` isLeft

        it "reads who made a call: the spawner by the wire's origin, else the agent" $
            map
                (fmap originOf . parseHookEvent)
                [ withField "origin" "spawner" (beforeTool "delegate" Null (Object spawnInput))
                , withField "origin" "agent" (beforeTool "delegate" Null (Object spawnInput))
                , without "origin" (beforeTool "delegate" Null (Object spawnInput))
                , withNull "origin" (beforeTool "delegate" Null (Object spawnInput))
                ]
                `shouldBe` map (Right . Just) [BySpawnerTool, ByAgentCall, ByAgentCall, ByAgentCall]

        it "never reads the spawner's origin off the call's own input" $
            originOf
                <$> parseHookEvent
                    ( without
                        "origin"
                        ( beforeTool
                            "delegate"
                            Null
                            (Object (KeyMap.insert "origin" "spawner" spawnInput))
                        )
                    )
                `shouldBe` Right (Just ByAgentCall)

        it "refuses an origin it does not know" $
            parseHookEvent
                (withField "origin" "plugin" (beforeTool "delegate" Null (Object spawnInput)))
                `shouldSatisfy` isLeft

        it "reads the lead, whose agent is null" $
            parseHookEvent (sessionStart "startup")
                `shouldBe` Right
                    (SessionStart (called Nothing) (claudeOpened Startup))

        it "reads the role the lead was started as, its lead_role" $
            (.caller) . callOf
                <$> parseHookEvent (withField "lead_role" "review-lead" (sessionStart "startup"))
                `shouldBe` Right (Root (Just (AgentRole "review-lead")))

        it
            "refuses a subagent's event naming a lead_role, and one with no lead_role key"
            $ map
                parseHookEvent
                [ withField "lead_role" "review-lead" (beforeTool "handback" fixer (object []))
                , without "lead_role" (sessionStart "startup")
                ]
                `shouldSatisfy` all isLeft

        it "reads an empty session as none" $
            parseHookEvent (withField "session" "" (sessionStart "startup"))
                `shouldBe` Right
                    ( SessionStart
                        ( Call
                            Nothing
                            "/w"
                            (Root Nothing)
                            (Harness "claude-code")
                            (absPath transcriptFile)
                            (absPath "/w")
                        )
                        (claudeOpened Startup)
                    )

        it "reads a session start that names no transcript, launch dir or model" $
            parseHookEvent
                ( withNull "request_model"
                    . withNull "provider_name"
                    . withNull "transcript_path"
                    . withNull "launch_dir"
                    . withField "harness" "opencode"
                    $ sessionStart "resume"
                )
                `shouldBe` Right
                    ( SessionStart
                        ( Call
                            (Just (SessionId "s"))
                            "/w"
                            (Root Nothing)
                            (Harness "opencode")
                            Nothing
                            Nothing
                        )
                        (Opened Resumed Nothing)
                    )

        it "reads a session start's provider left out as none" $
            parseHookEvent (without "provider_name" (sessionStart "startup"))
                `shouldBe` Right
                    ( SessionStart
                        (called Nothing)
                        (Opened Startup (Just (Model "claude-opus-5-5" Nothing)))
                    )

        it "refuses a session start's provider that names no model" $
            parseHookEvent (withNull "request_model" (sessionStart "startup"))
                `shouldSatisfy` isLeft

        it "refuses a session start that leaves its model key out" $
            parseHookEvent (without "request_model" (sessionStart "startup"))
                `shouldSatisfy` isLeft

        it "refuses a session start whose transcript path is not absolute" $
            parseHookEvent
                (withField "transcript_path" "p/s.jsonl" (sessionStart "startup"))
                `shouldSatisfy` isLeft

        it "reads the directory the session was launched in, not the caller's" $
            ( (.launchDir) . callOf
                <$> parseHookEvent (withField "cwd" "/w/sub" (sessionStart "startup"))
            )
                `shouldBe` Right (absPath "/w")

        it "refuses a session start whose launch dir is not absolute" $
            parseHookEvent (withField "launch_dir" "w" (sessionStart "startup"))
                `shouldSatisfy` isLeft

        it "refuses a session start that names no launch dir key" $
            parseHookEvent (without "launch_dir" (sessionStart "startup"))
                `shouldSatisfy` isLeft

        it "refuses a session start that names no harness" $
            parseHookEvent (without "harness" (sessionStart "startup"))
                `shouldSatisfy` isLeft

        it "refuses a session start whose harness is empty" $
            parseHookEvent (withField "harness" "" (sessionStart "startup"))
                `shouldSatisfy` isLeft

        it "keeps the session as its run logs it, its source by the hook's own word" $
            sessionOf (called Nothing) (claudeOpened Resumed)
                `shouldBe` Session
                    { harness = Harness "claude-code"
                    , transcript = absPath transcriptFile
                    , launchDir = absPath "/w"
                    , trigger = ByHarness Resumed
                    , model = Just claudeModel
                    }

        it "reads a subagent's start, by its agent" $
            parseHookEvent (agentStart "engineer")
                `shouldBe` Right
                    ( AgentStart
                        (called (Just (Agent (Just (AgentId "a1")) (Just (AgentRole "engineer")))))
                    )

        it
            "reads a typed prompt's expansion, by the skill it names, with the words typed after it"
            $ map
                parseHookEvent
                [ promptExpansion "10x-engineer" (String "fix  the build\nnow")
                , promptExpansion "engineer" Null
                ]
                `shouldBe` [ Right
                                (PromptExpansion (called Nothing) "10x-engineer" (Just "fix  the build\nnow"))
                           , Right (PromptExpansion (called Nothing) "engineer" Nothing)
                           ]

        it "reads an agent's stop, with the agents still running" $
            map parseHookEvent [agentStop fixer ["a1", "b2"], agentStop Null []]
                `shouldBe` [ Right
                                ( AgentStop
                                    (called (Just (Agent (Just (AgentId "a1")) (Just (AgentRole "fixer")))))
                                    [AgentId "a1", AgentId "b2"]
                                    unreported
                                    Nothing
                                    []
                                )
                           , Right (AgentStop (called Nothing) [] unreported Nothing [])
                           ]

        it "reads an agent's stop with the closing message it left" $
            parseHookEvent (agentStopSaying fixer "Done: the build passes")
                `shouldBe` Right
                    ( AgentStop
                        (called (Just (Agent (Just (AgentId "a1")) (Just (AgentRole "fixer")))))
                        []
                        unreported
                        (Just "Done: the build passes")
                        []
                    )

        it
            "reads the model that answered an agent's stop or hand-back, none when left out or null, an empty one refused"
            $ map
                (either (const Nothing) answeredBy . parseHookEvent)
                [ withModel (String "claude-opus-4-5") (agentStop Null [])
                , withModel (String "claude-opus-4-5") (beforeTool "handback" Null (object []))
                , agentStop Null []
                , withModel Null (agentStop Null [])
                , withModel (String "") (agentStop Null [])
                ]
                `shouldBe` [ Just (Just (ModelId "claude-opus-4-5"))
                           , Just (Just (ModelId "claude-opus-4-5"))
                           , Just Nothing
                           , Just Nothing
                           , Nothing
                           ]

        it "refuses an agent's stop that names no final message, not even null" $
            parseHookEvent (without "final_message" (agentStop Null []))
                `shouldSatisfy` isLeft

        it
            "reads an agent's stop with the watchdog's waits in its last turn, oldest first"
            $ parseHookEvent
                (agentStopWaiting [Object rateLimitedWire, Object overloadedWire])
                `shouldBe` Right
                    (AgentStop (called Nothing) [] unreported Nothing [rateLimited, overloaded])

        it
            "refuses an agent's stop with no waits, or a wait no attempt made or ending before it starts"
            $ map
                parseHookEvent
                [ without "waits" (agentStop Null [])
                , agentStopWaiting [Object (KeyMap.insert "attempts" (Number 0) rateLimitedWire)]
                , agentStopWaiting
                    [Object (KeyMap.insert "end_time" "2026-12-04T00:18:11.716Z" rateLimitedWire)]
                , agentStopWaiting
                    [Object (KeyMap.insert "start_time" "2026-12-04T00:18:11Z" rateLimitedWire)]
                ]
                `shouldSatisfy` all isLeft

        it "reads an agent's failed request, of its kind, with the harness's text" $
            map
                parseHookEvent
                [ agentError fixer "invalid_request" "no such model"
                , agentError Null "rate_limited" ""
                ]
                `shouldBe` [ Right
                                ( AgentError
                                    (called (Just (Agent (Just (AgentId "a1")) (Just (AgentRole "fixer")))))
                                    InvalidRequest
                                    "no such model"
                                )
                           , Right (AgentError (called Nothing) RateLimited "")
                           ]

        it "refuses an agent error of a kind the vocabulary has not, or with no detail" $
            map
                parseHookEvent
                [ agentError fixer "rate_limit" ""
                , withNull "detail" (agentError fixer "unknown" "")
                ]
                `shouldSatisfy` all isLeft

        it "reads a session's end and why" $
            parseHookEvent (sessionEnded "cleared")
                `shouldBe` Right (SessionEnded (called Nothing) EndedByClear Nothing)

        it "reads a session's end with its main agent's context peak" $
            parseHookEvent
                ( edited
                    (KeyMap.insert "context_peak_tokens" (Number 180000))
                    (sessionEnded "exited")
                )
                `shouldBe` Right (SessionEnded (called Nothing) EndedByExit (Just 180000))

        it "refuses a session end that leaves its context peak out" $
            parseHookEvent (without "context_peak_tokens" (sessionEnded "exited"))
                `shouldSatisfy` isLeft

        it "refuses a session end of a reason the vocabulary has not" $
            parseHookEvent (sessionEnded "logout") `shouldSatisfy` isLeft

        it "refuses an agent's stop that lists no agents running" $
            parseHookEvent
                (encodeObject (common Null <> KeyMap.fromList [("event", "agentStop")]))
                `shouldSatisfy` isLeft

        it "refuses a prompt expansion that names no skill" $
            parseHookEvent
                (encodeObject (common Null <> KeyMap.fromList [("event", "promptExpansion")]))
                `shouldSatisfy` isLeft

        it "refuses an unknown event, tool or source" $
            map
                parseHookEvent
                [ withField "event" "teardown" (sessionStart "startup")
                , beforeTool "teleport" Null (object [])
                , sessionStart "reboot"
                ]
                `shouldSatisfy` all isLeft

        it "reads an afterTool's input and output" $
            parseHookEvent (encodeObject (afterToolFields "delegate"))
                `shouldBe` Right
                    ( AfterTool
                        (called (Just reviewLead))
                        Delegate
                        Nothing
                        KeyMap.empty
                        (String "ok")
                        Nothing
                    )

        it "refuses an afterTool with no output, as the contract requires one" $
            parseHookEvent (encodeObject (KeyMap.delete "output" (afterToolFields "shell")))
                `shouldSatisfy` isLeft

        it "names the events, tools and sources of vocabulary.json, in its order" $ do
            map
                (\name -> eventOf <$> parseHookEvent (event name))
                (vocabulary Map.! "events")
                `shouldBe` map
                    Right
                    [ "sessionStart"
                    , "beforeTool"
                    , "afterTool"
                    , "agentStart"
                    , "promptExpansion"
                    , "agentStop"
                    , "agentError"
                    , "sessionEnded"
                    ]
            map
                (\name -> toolOf <$> parseHookEvent (beforeTool name Null (object [])))
                (vocabulary Map.! "tools")
                `shouldBe` map (Right . Just) [minBound .. maxBound]
            map
                (\name -> sourceOf <$> parseHookEvent (sessionStart name))
                (vocabulary Map.! "sources")
                `shouldBe` map (Right . Just) [minBound .. maxBound]
            map
                (\name -> errorOf <$> parseHookEvent (agentError fixer name ""))
                (vocabulary Map.! "errors")
                `shouldBe` map (Right . Just) [minBound .. maxBound]
            map
                (\name -> reasonOf <$> parseHookEvent (sessionEnded name))
                (vocabulary Map.! "endReasons")
                `shouldBe` map (Right . Just) [minBound .. maxBound]

    describe "what a hook asks of the run" $ do
        it "resumes for the lead, and for an agent no flow knows" $
            map
                ( \agent ->
                    wants
                        steps
                        ResumeHook
                        (SessionStart (called agent) (claudeOpened Startup))
                )
                [Nothing, Just (Agent Nothing (Just (AgentRole "engineer")))]
                `shouldBe` [ Right (Just (Asks (ResumeRun (claudeOpened Startup))))
                           , Right (Just (Asks (ResumeRun (claudeOpened Startup))))
                           ]

        it
            "starts a subagent's spawn's span, and nothing at one its call does not name in full"
            $ [ wants
                    steps
                    SpawnHook
                    ( BeforeTool
                        (called (Just reviewLead))
                        Delegate
                        toolCall
                        input
                        Nothing
                        unreported
                        ByAgentCall
                    )
              | (toolCall, input) <-
                    [ (Just spawnCall, spawnInput)
                    , (Nothing, spawnInput)
                    , (Just spawnCall, KeyMap.delete "prompt" spawnInput)
                    ]
              ]
                `shouldBe` [ Right (Just (Asks (StartsSpan explored)))
                           , Right Nothing
                           , Right Nothing
                           ]

        it "reads the role the lead spawns, and the span its call starts" $
            [ wants
                steps
                SpawnHook
                (BeforeTool (called Nothing) Delegate toolCall input model unreported ByAgentCall)
            | (toolCall, input, model) <-
                [ (Nothing, KeyMap.fromList [("subagent_type", String "implementer")], Nothing)
                ,
                    ( Just spawnCall
                    , KeyMap.insert "model" "opus" spawnInput
                    , Just (Model "opus" (Just (Provider "anthropic")))
                    )
                ]
            ]
                `shouldBe` [ Right
                                (Just (Asks (SpawnRole (Just (AgentRole "implementer")) Nothing ByAgentCall)))
                           , Right
                                ( Just
                                    ( Asks
                                        ( SpawnRole
                                            (Just (AgentRole "Explore"))
                                            ( Just
                                                ( Spawn
                                                    spawnCall
                                                    (AgentRole "Explore")
                                                    "find the hooks"
                                                    (Just (Model "opus" (Just (Provider "anthropic"))))
                                                )
                                            )
                                            ByAgentCall
                                        )
                                    )
                                )
                           ]

        it "tells the run who made the lead's spawn call" $
            wants
                steps
                SpawnHook
                ( BeforeTool
                    (called Nothing)
                    Delegate
                    Nothing
                    (KeyMap.fromList [("subagent_type", String "implementer")])
                    Nothing
                    unreported
                    BySpawnerTool
                )
                `shouldBe` Right
                    (Just (Asks (SpawnRole (Just (AgentRole "implementer")) Nothing BySpawnerTool)))

        it "records a step runner's hand-back in its run, any other's in its span alone" $
            [ wants
                steps
                HandbackHook
                ( BeforeTool
                    (called (Just agent))
                    HandbackTool
                    Nothing
                    (message "READY")
                    Nothing
                    tokens
                    ByAgentCall
                )
            | agent <-
                [ reviewLead
                , Agent (Just (AgentId "a2")) (Just (AgentRole "checker"))
                , Agent (Just (AgentId "a3")) (Just (AgentRole "engineer"))
                ]
            ]
                `shouldBe` [ Right
                                (Just (Asks (HandedBack "READY" reviewLead (AgentRole "review-lead") tokens)))
                           , Right (Just (Asks (SpanHandback "READY" tokens)))
                           , Right (Just (Asks (SpanHandback "READY" tokens)))
                           ]

        it
            "ends the stopping agent with the agents still running, the lead by its own key"
            $ [ wants
                    steps
                    StopHook
                    (AgentStop (called (Just reviewLead)) [AgentId "a2"] tokens (Just "done") [])
              , wants
                    steps
                    StopHook
                    (AgentStop (called Nothing) [] unreported Nothing [rateLimited])
              ]
                `shouldBe` [ Right
                                ( Just
                                    (Ends (Stops (AgentKey (AgentId "a2")) [AgentId "a2"] tokens (Just "done") []))
                                )
                           , Right (Just (Ends (Stops Main [] unreported Nothing [rateLimited])))
                           ]

        it "ends the agent a stop call names, and nothing at another tool" $
            [ wants
                steps
                StopHook
                ( AfterTool
                    (called Nothing)
                    tool
                    Nothing
                    (KeyMap.fromList [("task_id", String "c1")])
                    (object [])
                    Nothing
                )
            | tool <- [StopAgent, Shell]
            ]
                `shouldBe` [Right (Just (Ends (StopsAgent (AgentId "c1")))), Right Nothing]

        it "ends a failed agent by its key, the lead by its own, with its error" $
            [ wants
                steps
                StopHook
                (AgentError (called (Just reviewLead)) ServerError "overloaded")
            , wants steps StopHook (AgentError (called Nothing) AuthFailed "")
            ]
                `shouldBe` [ Right (Just (Ends (Fails (AgentKey (AgentId "a2")) ServerError "overloaded")))
                           , Right (Just (Ends (Fails Main AuthFailed "")))
                           ]

        it "ends the session, and runs no other hook at an error or a session's end" $
            ( wants steps StopHook (SessionEnded (called Nothing) EndedByExit (Just 7))
            , wants steps ResumeHook (SessionEnded (called Nothing) EndedByExit Nothing)
            , wants steps BindHook (AgentError (called Nothing) UnknownError "")
            )
                `shouldBe` ( Right (Just (Ends (EndsSession EndedByExit (Just 7))))
                           , Left "state-hook resume does not run at sessionEnded"
                           , Left "state-hook bind does not run at agentError"
                           )

        it "refuses a hook at an event it is not declared on" $
            wants
                steps
                SpawnHook
                (SessionStart (called Nothing) (claudeOpened Startup))
                `shouldBe` Left "state-hook spawn does not run at sessionStart"

    describe "what a call routes" $ do
        let shell agent tool command =
                wants
                    steps
                    RouteHook
                    ( BeforeTool
                        (called agent)
                        tool
                        Nothing
                        (KeyMap.fromList [("command", String command)])
                        Nothing
                        unreported
                        ByAgentCall
                    )
        it "routes any agent's shell command" $
            map (\agent -> shell agent Shell "state next") [Nothing, Just reviewLead]
                `shouldBe` replicate 2 (Right (Just (Routes (RunsShell "state next"))))

        it "routes an edit, a write and a spawn, for the gate to weigh" $
            map (\tool -> shell Nothing tool "") [Edit, Write, Delegate]
                `shouldBe` map
                    (Right . Just . Routes)
                    [Edits Nothing, Writes Nothing, Spawns Nothing Nothing]

        it
            "routes an edit or write with its file, joined to the caller's directory when relative"
            $ [ wants
                    steps
                    RouteHook
                    ( BeforeTool
                        (called Nothing)
                        tool
                        Nothing
                        (KeyMap.fromList [("file_path", String file)])
                        Nothing
                        unreported
                        ByAgentCall
                    )
              | (tool, file) <- [(Edit, "a/notes.md"), (Write, "/n/notes.md")]
              ]
                `shouldBe` map
                    (Right . Just . Routes)
                    [Edits (Just "/w/a/notes.md"), Writes (Just "/n/notes.md")]

        it "routes no read, research or other call" $
            map (\tool -> shell Nothing tool "state next") [Read, Web, Skill, Other]
                `shouldBe` replicate 4 (Right Nothing)

    describe "how work begins" $ do
        let startOf role =
                wants
                    steps
                    BeginHook
                    (AgentStart (called (Just (Agent (Just (AgentId "a1")) (AgentRole <$> role)))))
            skillCall tool skill =
                wants
                    steps
                    BeginHook
                    ( BeforeTool
                        (called Nothing)
                        tool
                        Nothing
                        (KeyMap.fromList [("skill", String skill)])
                        Nothing
                        unreported
                        ByAgentCall
                    )
        it "begins a spawned lead's run, and a step runner's brief" $
            map (startOf . Just) ["engineer", "10x", "implementer", "review-lead"]
                `shouldBe` map
                    (Right . Just . Begins)
                    [ SpawnedLead
                    , SpawnedLead
                    , SpawnedWorker (AgentRole "implementer")
                    , SpawnedWorker (AgentRole "review-lead")
                    ]

        it "says nothing to an agent the flows do not spawn, or one with no role" $
            map startOf [Just "checker", Just "Explore", Nothing]
                `shouldBe` replicate 3 (Right Nothing)

        it "begins the engineer's and the 10x's skills, typed or called" $
            [ wants
                steps
                BeginHook
                (PromptExpansion (called Nothing) "engineer" Nothing)
            , skillCall Skill "10x-engineer"
            ]
                `shouldBe` [ Right (Just (Begins (TypedSkill EngineerSkill Nothing)))
                           , Right (Just (Begins (CalledSkill TenXSkill)))
                           ]

        it
            "begins a typed skill with what its words ask: a goal, a take-over, or nothing"
            $ map
                (wants steps BeginHook . PromptExpansion (called Nothing) "engineer")
                [Just "fix the build", Just "resume 0a1b2c3d", Just "  ", Nothing]
                `shouldBe` map
                    (Right . Just . Begins . TypedSkill EngineerSkill)
                    [ Goal <$> parseVerbatim "fix the build"
                    , Just Resume
                    , Nothing
                    , Nothing
                    ]

        it "says nothing at another skill, or another tool naming a lead skill" $
            [ wants
                steps
                BeginHook
                (PromptExpansion (called Nothing) "qa" (Just "check the page"))
            , skillCall Skill "refactor"
            , skillCall Shell "engineer"
            ]
                `shouldBe` replicate 3 (Right Nothing)

    describe "the words typed after a lead skill" $ do
        it
            "ask to take a run over at any leading resume, with a run id or not, never a goal"
            $ map
                typedOf
                [ "resume 0a1b2c3d"
                , "  resume   0a1b2c3d\n"
                , "resume"
                , " resume\n"
                , "resume the old work"
                , "resume 0a1b2c3d now"
                ]
                `shouldBe` replicate 6 (Just Resume)

        it "are a goal when resume does not lead them" $
            map typedOf ["fix the resume page", "resumed work"]
                `shouldBe` map (fmap Goal . parseVerbatim) ["fix the resume page", "resumed work"]

        it "are a goal word for word, a take-over, or nothing when blank" $
            hedgehog $ do
                typed <-
                    forAll
                        ( Gen.choice
                            [ Gen.text (Range.linear 0 40) Gen.unicode
                            , Gen.element ["", " \n\t", "resume 0a1b2c3d", "resume", "fix  it\nnow "]
                            ]
                        )
                case typedOf typed of
                    Just (Goal goal) -> verbatimText goal === typed
                    Just Resume -> take 1 (Text.words typed) === ["resume"]
                    Nothing -> Text.all isSpace typed === True

    describe "what a tool's result binds" $ do
        let ran command stdout =
                wants
                    steps
                    BindHook
                    ( AfterTool
                        (called Nothing)
                        Shell
                        Nothing
                        (KeyMap.fromList [("command", String command)])
                        (object ["stdout" .= (stdout :: Text), "stderr" .= ("" :: Text)])
                        Nothing
                    )
            spawnedOf role =
                wants
                    steps
                    BindHook
                    ( AfterTool
                        (called Nothing)
                        Delegate
                        (Just spawnCall)
                        (KeyMap.fromList [("subagent_type", String role)])
                        (object ["status" .= ("completed" :: Text), "agentId" .= ("c1" :: Text)])
                        Nothing
                    )
        it "binds the caller to the run its state init printed" $
            ran "cd /wt && state init --notes /n" "started 0a1b2c3d\nrun 0a1b2c3d\n"
                `shouldBe` Right (Just (Binds (BindSelf (runId "0a1b2c3d"))))

        it
            "binds nothing off a command that ran no init, or an init that printed no run"
            $ [ran "cat log" "run 0a1b2c3d\n", ran "state init --notes /n" ""]
                `shouldBe` [Right Nothing, Right Nothing]

        it "links every subagent spawned, binding only a flow's worker" $
            map spawnedOf ["implementer", "engineer", "Explore"]
                `shouldBe` [ Right
                                ( Just
                                    ( Binds
                                        (BindSpawned (AgentId "c1") (Just spawnCall) (Just (AgentRole "implementer")))
                                    )
                                )
                           , Right (Just (Binds (BindSpawned (AgentId "c1") (Just spawnCall) Nothing)))
                           , Right (Just (Binds (BindSpawned (AgentId "c1") (Just spawnCall) Nothing)))
                           ]

    describe "where a want goes" $ do
        let worker = AgentKey (AgentId "a2")
            slot = slotOf "/bindings" (SessionId "s") worker
            binding = runId "0a1b2c3d"
            handedBack = HandedBack "READY" reviewLead (AgentRole "review-lead") unreported
            spanHandback = SpanHandback "READY" unreported
            link = SpanLink (runId "0a1b2c3d") (SpanId 3)
        it "stashes an unbound worker's hand-back in its slot" $
            case slot of
                Just at -> delivery handedBack worker slot Nothing Nothing `shouldBe` Stash at
                Nothing -> expectationFailure "no slot for the worker"

        it "sends a bound worker's hand-back, and the session's own agent's, to the run" $
            [ delivery handedBack worker slot (Just binding) Nothing
            , delivery handedBack Main slot Nothing Nothing
            ]
                `shouldBe` [ToRun, ToRun]

        it
            "stashes another subagent's hand-back until its span is linked, not its binding"
            $ case slot of
                Just at ->
                    [ delivery spanHandback worker slot (Just binding) Nothing
                    , delivery spanHandback worker slot Nothing (Just link)
                    ]
                        `shouldBe` [Stash at, ToRun]
                Nothing -> expectationFailure "no slot for the worker"

        it
            "sends an unbound worker's hand-back with no store to the run, which has none for it"
            $ delivery handedBack worker Nothing Nothing Nothing `shouldBe` ToRun

        it "never stashes a want that is no hand-back" $
            [ delivery want worker slot Nothing Nothing
            | want <-
                [ ResumeRun (claudeOpened Startup)
                , SpawnRole Nothing Nothing ByAgentCall
                , StartsSpan explored
                ]
            ]
                `shouldBe` [ToRun, ToRun, ToRun]

    describe "silence" $ do
        let drafted =
                stepTook
                    ( DraftDone
                        (DraftPr (Url "https://github.com/o/r/pull/1") (Branch "main") (Branch "feat"))
                    )
        it "speaks on a run at a step" $
            silent (Just (Branch "feat")) Nothing (logOf (started :| [])) (runAt [])
                `shouldBe` False

        it "is silent on a stopped run" $
            let stop = Stopped (Stop Blocked "no access")
             in silent (Just (Branch "feat")) Nothing (logOf (started :| [stop])) (runAt [stop])
                    `shouldBe` True

        it "is silent when HEAD is off the branch the draft PR bound the run to" $
            [ silent branch Nothing (logOf (started :| [drafted])) (runAt [])
            | branch <- [Just (Branch "feat"), Just (Branch "other"), Nothing]
            ]
                `shouldBe` [False, True, True]

        it "speaks off the branch of a voided draft PR" $
            silent
                (Just (Branch "other"))
                Nothing
                (logOf (started :| [drafted, Voided 1 "wrong branch"]))
                (runAt [])
                `shouldBe` False

        it "is silent once GitHub reports the drafted PR merged or closed" $
            [ silent
                (Just (Branch "feat"))
                (Just readiness)
                (logOf (started :| [drafted]))
                (runAt [])
            | readiness <- [IsDraft, IsReady, IsMerged, IsClosed]
            ]
                `shouldBe` [False, False, True, True]

        it "speaks before the run drafts, whatever an old PR on the branch says" $
            [ silent
                (Just (Branch "feat"))
                (Just readiness)
                (logOf (started :| []))
                (runAt [])
            | readiness <- [IsMerged, IsClosed]
            ]
                `shouldBe` [False, False]

    describe "a spawn off the advice" $ do
        let refactor = At (Place [] mempty (stepName Refactor))
            role = AgentRole
        it "warns on a flow role that is not the one advised" $
            offAdvice steps refactor (role "refactorer") (role "fixer")
                `shouldBe` Just "state: the advice is SPAWN refactorer, not fixer"

        it
            "takes the advised role, one spawned beside it, a later implementer slice and a role outside the flows"
            $ map
                (offAdvice steps refactor (role "refactorer") . role)
                ["refactorer", "reviewer", "checker", "implementer", "Explore"]
                `shouldBe` replicate 5 Nothing

        it "takes a later implementer slice at the cleanup, and warns on a fixer there" $
            map
                ( offAdvice steps (At (Place [] mempty (stepName Cleanup))) (role "cleaner")
                    . role
                )
                ["implementer", "fixer"]
                `shouldBe` [Nothing, Just "state: the advice is SPAWN cleaner, not fixer"]

        it
            "takes a lane's reviewer role for the lane advised, and warns on another family"
            $ map
                (offAdvice steps refactor (role "tests-reviewer") . role)
                ["tests-reviewer", "blockers-reviewer", "fixer"]
                `shouldBe` [Nothing, Nothing, Just "state: the advice is SPAWN tests-reviewer, not fixer"]

        it "takes a member of the advised role's family, its head included" $ do
            members <- loadStepsWith (Map.singleton "quick-fixer" "fixer")
            map
                (offAdvice members refactor (role "quick-fixer") . role)
                ["fixer", "quick-fixer", "refactorer"]
                `shouldBe` [ Nothing
                           , Nothing
                           , Just "state: the advice is SPAWN quick-fixer, not refactorer"
                           ]

    describe "a family's member" $ do
        it
            "opens, follows, warns on and closes its family's fan, and begins as a step runner, as its head does, for any member listed"
            . hedgehog
            $ do
                members <-
                    forAll
                        ( Map.fromList
                            <$> Gen.list
                                (Range.linear 1 4)
                                ( (,) . ("m-" <>)
                                    <$> Gen.text (Range.linear 1 6) Gen.lower
                                    <*> Gen.element ["researcher", "reviewer"]
                                )
                        )
                steps' <- evalIO (loadStepsWith members)
                for_ (Map.toList members) $ \(name, family) -> do
                    fanOf steps' (AgentRole name) === fanOf steps' (AgentRole family)
                    trackedRole steps' (agentOf name)
                        === (AgentRole name <$ trackedRole steps' (agentOf family))
                    wants steps' BeginHook (AgentStart (called (Just (agentOf name))))
                        === Right (Just (Begins (SpawnedWorker (AgentRole name))))

    describe "hook record ids" $ do
        let ids =
                take 2
                    . hookSources
                        run
                        (Agent (Just (AgentId "a1")) (Just (AgentRole "fixer")))
                        (AgentRole "fixer")
        it "differ between hand-backs" $
            ids "READY" `shouldNotBe` ids "READY abc"

        it "differ between one call's records" $
            nub (ids "READY") `shouldBe` ids "READY"

    describe "a hand-back logged already" $ do
        let sources =
                hookSources
                    run
                    (Agent (Just (AgentId "a1")) (Just (AgentRole "fixer")))
                    (AgentRole "fixer")
                    "READY"
            -- The fixer's done, as the hook records it under its record's id.
            hooked n = case line 1 (stepTook (FixDone commit)) of
                Envelope _ seq' ts ofRun at session done -> Envelope (sources !! n) seq' ts ofRun at session done
            logWith = loggedAlready . (line 0 started :|)
        it "is the one whose first record the log holds" $
            logWith [hooked 0] sources `shouldBe` True

        it "is not one whose records the log lacks, or holds only past the first" $
            map (`logWith` sources) [[], [hooked 1]] `shouldBe` [False, False]

    describe "a session start" $ do
        let childAtWork = tenXAt (plainTask "t1" [] :| []) [Spawned (childOf "c1" "t1")]
        it "records a restart when a fresh or resumed session lost an agent at work" $
            map (\source -> restartOf steps source childAtWork) [Startup, Resumed]
                `shouldBe` [Just Restarted, Just Restarted]

        it "records nothing after a compaction or a clear, which keep the agents" $
            map (\source -> restartOf steps source childAtWork) [Compact, Clear]
                `shouldBe` [Nothing, Nothing]

        it
            "records a restart when the lead lost a span of a step runner, and none for another role's"
            $ map
                ( \role ->
                    restartOf
                        steps
                        Startup
                        ( runAt
                            [ SpanStarted
                                ( SpanStart
                                    (AgentRole role)
                                    (AgentRole role)
                                    (Harness "claude-code")
                                    "b"
                                    Nothing
                                    Nothing
                                    Nothing
                                    NoRepo
                                )
                            ]
                        )
                )
                ["fixer", "Explore"]
                `shouldBe` [Just Restarted, Nothing]

        it "records nothing on a run with no agent at work" $
            map (\source -> restartOf steps source (runAt [])) [Startup, Resumed]
                `shouldBe` [Nothing, Nothing]

    describe "the reply" $ do
        it "names the run a hook's text is about, and says nothing for nothing" $
            map
                (aboutRun (runId "0a1b2c3d"))
                ["state: recorded 9 implement.done -> refactor\n", ""]
                `shouldBe` ["run 0a1b2c3d: state: recorded 9 implement.done -> refactor\n", ""]

        it "names a run when one is known, and none before" $
            [ aboutKnown run' "state hook resume: gone\n"
            | run' <- [Just (runId "0a1b2c3d"), Nothing]
            ]
                `shouldBe` ["run 0a1b2c3d: state hook resume: gone\n", "state hook resume: gone\n"]

        it "prints nothing with nothing to say" $
            encodeReply (replyOf (Asks (ResumeRun (claudeOpened Startup))) "")
                `shouldBe` Nothing

        it "tells what a hand-back recorded as context, never rewriting the call" $
            decoded
                ( replyOf
                    (Asks (HandedBack "READY" reviewLead (AgentRole "review-lead") unreported))
                    "state: recorded 9 review.rows -> pick\n"
                )
                `shouldBe` Right
                    ( object
                        [ "decision" .= ("allow" :: Text)
                        , "context" .= ("state: recorded 9 review.rows -> pick\n" :: Text)
                        ]
                    )

        it "never denies: a spawn's error is context" $
            decoded
                ( toldOf
                    (Asks (SpawnRole Nothing Nothing ByAgentCall))
                    "state hook spawn: disk full"
                )
                `shouldBe` Right
                    ( object
                        [ "decision" .= ("allow" :: Text)
                        , "context" .= ("state hook spawn: disk full" :: Text)
                        ]
                    )

        it "denies a routed call, with why" $
            decoded (Deny "state next: the run at /a is not this agent's")
                `shouldBe` Right
                    ( object
                        [ "decision" .= ("deny" :: Text)
                        , "reason" .= ("state next: the run at /a is not this agent's" :: Text)
                        ]
                    )

        it
            "gives a spawned agent's and a typed skill's begin context alone, a called skill's beside the call"
            $ map
                (\begin -> decoded (replyOf (Begins begin) "state: begins"))
                [SpawnedLead, TypedSkill EngineerSkill Nothing, CalledSkill EngineerSkill]
                `shouldBe` [ Right (object ["context" .= ("state: begins" :: Text)])
                           , Right (object ["context" .= ("state: begins" :: Text)])
                           , Right
                                (object ["decision" .= ("allow" :: Text), "context" .= ("state: begins" :: Text)])
                           ]

        it "gives sessionStart and afterTool context alone" $
            map
                (\job -> decoded (replyOf job "state: noted"))
                [ Asks (ResumeRun (claudeOpened Startup))
                , Binds (BindSpawned (AgentId "a1") Nothing (Just (AgentRole "researcher")))
                ]
                `shouldBe` replicate 2 (Right (object ["context" .= ("state: noted" :: Text)]))
  where
    decoded reply =
        maybe (Left "nothing printed") eitherDecode (encodeReply reply) ::
            Either String Value

fixer, reviewLeadJson :: Value
fixer = object ["id" .= ("a1" :: Text), "role" .= ("fixer" :: Text)]
reviewLeadJson = object ["id" .= ("a2" :: Text), "role" .= ("review-lead" :: Text)]

reviewLead :: Agent
reviewLead = Agent (Just (AgentId "a2")) (Just (AgentRole "review-lead"))

-- | A subagent of this role.
agentOf :: Text -> Agent
agentOf name = Agent (Just (AgentId "a3")) (Just (AgentRole name))

{- | How a fan takes a role: what its spawn records at each place of the
flows that fork it, the warning off each advice, whether the run follows its
hand-back and reads it, and where a research loop stands once its span
opened at the gather and once it ended.
-}
fanOf :: Steps -> AgentRole -> ([[Event]], [Maybe Text], [Bool], Bool, [Node])
fanOf steps role =
    ( [ spawnedAt steps graph' (At place) role
      | graph' <- graphs
      , place <- placesOf graph'
      ]
    , [ offAdvice steps (At place) advised role
      | advised <- agentRoles steps
      , place <- placesOf g
      ]
    , [followedAt steps g state role | state <- [opened, closed]]
    , tracked steps role
    , map (.at) [opened, closed]
    )
  where
    graphs = [g, reviewGraph, architectGraph]
    placesOf graph' =
        Set.toList
            (Set.fromList (map fst (Map.keys graph'.edges)) <> Map.keysSet graph'.groupStates)
    -- Seq 0 starts the run, 1 sets its Fuel, 2 and 3 pick research and spawn: 4 starts the span.
    spawn =
        spanStartOf
            steps
            (Harness "claude-code")
            Nothing
            (StateName "gather")
            NoRepo
            (Spawn spawnCall role "research" Nothing)
    openedAt =
        [fuelSet Balanced]
            <> spawnedIn "gather"
            <> [SpanStarted spawn, Took mempty (pickOf "gather" "enough")]
    opened = runAt openedAt
    closed =
        runAt
            (openedAt <> [SpanEnded (SpanId 4) (NoHandback Nothing) unreported Nothing])

-- | A call of session @s@ at @/w@ by this agent, the lead (started as no role) none, in Claude Code.
called :: Maybe Agent -> Call
called agent =
    Call
        { session = Just (SessionId "s")
        , cwd = "/w"
        , caller = maybe (Root Nothing) SpawnedAgent agent
        , harness = Harness "claude-code"
        , transcript = absPath transcriptFile
        , launchDir = absPath "/w"
        }

spawnCall :: ToolCallId
spawnCall = ToolCallId "toolu_1"

-- | A spawn's input naming its role and brief.
spawnInput :: Object
spawnInput = KeyMap.fromList [("subagent_type", "Explore"), ("prompt", "find the hooks")]

-- | The span 'spawnInput' starts by 'spawnCall'.
explored :: Spawn
explored = Spawn spawnCall (AgentRole "Explore") "find the hooks" Nothing

-- | What an agent's requests got back: tokens, the cache writes not, and the model.
tokens :: Response
tokens =
    Response
        (Usage (Just 1200) (Just 300) (Just 1000) Nothing (Just 700))
        (Just (ModelId "claude-opus-4-5"))

message :: Text -> Object
message text = KeyMap.fromList [("message", String text)]

-- | The lead's Claude Code session starting for this reason.
sessionStart :: Text -> LBS.ByteString
sessionStart source =
    encodeObject
        ( common Null
            <> KeyMap.fromList
                [ ("event", "sessionStart")
                , ("source", String source)
                , ("request_model", "claude-opus-5-5")
                , ("provider_name", "anthropic")
                ]
        )

-- | What 'sessionStart' tells, for this reason.
claudeOpened :: StartSource -> Opened
claudeOpened source = Opened source (Just claudeModel)

claudeModel :: Model
claudeModel = Model "claude-opus-5-5" (Just (Provider "anthropic"))

transcriptFile :: FilePath
transcriptFile = "/home/u/.claude/projects/p/s.jsonl"

beforeTool :: Text -> Value -> Value -> LBS.ByteString
beforeTool tool agent input =
    encodeObject
        ( common agent
            <> KeyMap.fromList
                [ ("event", "beforeTool")
                , ("tool", String tool)
                , ("call", Null)
                , ("input", input)
                , ("history", Array mempty)
                , ("usage", Null)
                ]
        )

afterToolFields :: Text -> Object
afterToolFields tool =
    common reviewLeadJson
        <> KeyMap.fromList
            [ ("event", "afterTool")
            , ("tool", String tool)
            , ("call", Null)
            , ("input", object [])
            , ("output", String "ok")
            , ("context", Null)
            ]

-- | A whole event of this name, as a backend sends it.
event :: Text -> LBS.ByteString
event = \case
    "sessionStart" -> sessionStart "startup"
    "beforeTool" -> beforeTool "shell" Null (object [])
    "agentStart" -> agentStart "implementer"
    "promptExpansion" -> promptExpansion "engineer" Null
    "agentStop" -> agentStop fixer ["a1"]
    "agentError" -> agentError fixer "unknown" ""
    "sessionEnded" -> sessionEnded "other"
    _ -> encodeObject (afterToolFields "shell")

-- | This agent's request failing for good, of this kind, with this text.
agentError :: Value -> Text -> Text -> LBS.ByteString
agentError agent kind detail =
    encodeObject
        ( common agent
            <> KeyMap.fromList
                [ ("event", "agentError")
                , ("error_type", String kind)
                , ("detail", String detail)
                ]
        )

-- | The session ending for this reason.
sessionEnded :: Text -> LBS.ByteString
sessionEnded reason =
    encodeObject
        ( common Null
            <> KeyMap.fromList
                [ ("event", "sessionEnded")
                , ("reason", String reason)
                , ("context_peak_tokens", Null)
                ]
        )

-- | This agent stopping, these agents running.
agentStop :: Value -> [Text] -> LBS.ByteString
agentStop agent running = agentStopWith agent running Null

-- | An agent's stop, none running, with the closing message it left.
agentStopSaying :: Value -> Text -> LBS.ByteString
agentStopSaying agent said = agentStopWith agent [] (String said)

agentStopWith :: Value -> [Text] -> Value -> LBS.ByteString
agentStopWith agent running said =
    encodeObject
        ( common agent
            <> KeyMap.fromList
                [ ("event", "agentStop")
                , ("running", toJSON running)
                , ("usage", Null)
                , ("final_message", said)
                , ("waits", toJSON ([] :: [Value]))
                ]
        )

-- | The lead's stop, none running, after these watchdog waits.
agentStopWaiting :: [Value] -> LBS.ByteString
agentStopWaiting waits = edited (KeyMap.insert "waits" (toJSON waits)) (agentStop Null [])

{- | A wait as @agent_hook.py@ sends it, and as it reads: 425 attempts
rate-limited, the last answered 429, over 3.5 hours.
-}
rateLimitedWire :: Object
rateLimitedWire =
    KeyMap.fromList
        [ ("start_time", "2026-12-04T00:18:11.717Z")
        , ("end_time", "2026-12-04T03:50:04.135Z")
        , ("attempts", Number 425)
        , ("http_response_status_code", Number 429)
        ]

rateLimited :: WatchdogWait
rateLimited = aWait (on 1091.717) (on 13804.135) 425 429

-- | Two attempts overloaded, a 529, the turn ending in the wait.
overloadedWire :: Object
overloadedWire =
    KeyMap.fromList
        [ ("start_time", "2026-12-04T03:52:00.000Z")
        , ("end_time", "2026-12-04T03:52:30.500Z")
        , ("attempts", Number 2)
        , ("http_response_status_code", Number 529)
        ]

overloaded :: WatchdogWait
overloaded = aWait (on 13920) (on 13950.5) 2 529

-- | A time on 2026-12-04, by its seconds since midnight UTC.
on :: DiffTime -> UTCTime
on = UTCTime (fromGregorian 2026 12 4)

-- | A subagent of this role starting.
agentStart :: Text -> LBS.ByteString
agentStart role =
    encodeObject
        ( common (object ["id" .= ("a1" :: Text), "role" .= role])
            <> KeyMap.fromList [("event", "agentStart")]
        )

-- | The lead's typed @/<skill>@ expanding, with these words typed after it.
promptExpansion :: Text -> Value -> LBS.ByteString
promptExpansion skill args =
    encodeObject
        ( common Null
            <> KeyMap.fromList
                [("event", "promptExpansion"), ("skill", String skill), ("args", args)]
        )

common :: Value -> Object
common agent =
    KeyMap.fromList
        [ ("session", "s")
        , ("cwd", "/w")
        , ("agent", agent)
        , ("lead_role", Null)
        , ("harness", "claude-code")
        , ("transcript_path", String (Text.pack transcriptFile))
        , ("launch_dir", "/w")
        ]

withField :: Text -> Text -> LBS.ByteString -> LBS.ByteString
withField key value = edited (KeyMap.insert (Key.fromText key) (String value))

-- | The event naming this model as the one that answered.
withModel :: Value -> LBS.ByteString -> LBS.ByteString
withModel model = edited (KeyMap.insert "response_model" model)

-- | The model a hand-back or stop names as the one that answered; none for any other event.
answeredBy :: HookEvent -> Maybe (Maybe ModelId)
answeredBy = \case
    BeforeTool _ _ _ _ _ response _ -> Just response.responseModel
    AgentStop _ _ response _ _ -> Just response.responseModel
    SessionStart {} -> Nothing
    AfterTool {} -> Nothing
    AgentStart {} -> Nothing
    PromptExpansion {} -> Nothing
    AgentError {} -> Nothing
    SessionEnded {} -> Nothing

withNull :: Text -> LBS.ByteString -> LBS.ByteString
withNull key = edited (KeyMap.insert (Key.fromText key) Null)

without :: Text -> LBS.ByteString -> LBS.ByteString
without key = edited (KeyMap.delete (Key.fromText key))

edited :: (Object -> Object) -> LBS.ByteString -> LBS.ByteString
edited change raw = case eitherDecode raw of
    Right (Object o) -> encodeObject (change o)
    _ -> raw

encodeObject :: Object -> LBS.ByteString
encodeObject = encode . Object

eventOf :: HookEvent -> Text
eventOf = \case
    SessionStart _ _ -> "sessionStart"
    BeforeTool {} -> "beforeTool"
    AfterTool {} -> "afterTool"
    AgentStart _ -> "agentStart"
    PromptExpansion {} -> "promptExpansion"
    AgentStop {} -> "agentStop"
    AgentError {} -> "agentError"
    SessionEnded {} -> "sessionEnded"

providerOf :: HookEvent -> Maybe Provider
providerOf = \case
    BeforeTool _ _ _ _ model _ _ -> (.provider) =<< model
    SessionStart _ _ -> Nothing
    AfterTool {} -> Nothing
    AgentStart _ -> Nothing
    PromptExpansion {} -> Nothing
    AgentStop {} -> Nothing
    AgentError {} -> Nothing
    SessionEnded {} -> Nothing

originOf :: HookEvent -> Maybe Origin
originOf = \case
    BeforeTool _ _ _ _ _ _ origin -> Just origin
    SessionStart _ _ -> Nothing
    AfterTool {} -> Nothing
    AgentStart _ -> Nothing
    PromptExpansion {} -> Nothing
    AgentStop {} -> Nothing
    AgentError {} -> Nothing
    SessionEnded {} -> Nothing

toolOf :: HookEvent -> Maybe Tool
toolOf = \case
    BeforeTool _ tool _ _ _ _ _ -> Just tool
    AfterTool _ tool _ _ _ _ -> Just tool
    SessionStart _ _ -> Nothing
    AgentStart _ -> Nothing
    PromptExpansion {} -> Nothing
    AgentStop {} -> Nothing
    AgentError {} -> Nothing
    SessionEnded {} -> Nothing

sourceOf :: HookEvent -> Maybe StartSource
sourceOf = \case
    SessionStart _ opened -> Just opened.source
    BeforeTool {} -> Nothing
    AfterTool {} -> Nothing
    AgentStart _ -> Nothing
    PromptExpansion {} -> Nothing
    AgentStop {} -> Nothing
    AgentError {} -> Nothing
    SessionEnded {} -> Nothing

errorOf :: HookEvent -> Maybe ErrorKind
errorOf = \case
    AgentError _ kind _ -> Just kind
    SessionStart _ _ -> Nothing
    BeforeTool {} -> Nothing
    AfterTool {} -> Nothing
    AgentStart _ -> Nothing
    PromptExpansion {} -> Nothing
    AgentStop {} -> Nothing
    SessionEnded {} -> Nothing

reasonOf :: HookEvent -> Maybe SessionEndReason
reasonOf = \case
    SessionEnded _ reason _ -> Just reason
    SessionStart _ _ -> Nothing
    BeforeTool {} -> Nothing
    AfterTool {} -> Nothing
    AgentStart _ -> Nothing
    PromptExpansion {} -> Nothing
    AgentStop {} -> Nothing
    AgentError {} -> Nothing

-- | @vocabulary.json@: each list of names.
type Vocabulary = Map Text [Text]
