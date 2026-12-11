-- | A task, and a legacy breakdown's tasks, read as the log spells them.
module State.Run.CodecSpec (spec) where

import Data.Aeson (Value, eitherDecodeStrictText)
import Data.Aeson.Types (Parser, parseEither)
import Data.Bifunctor (first)
import Data.Char (toLower, toUpper)
import Data.Foldable (fold, for_)
import Data.Set qualified as Set
import Data.Text (Text)
import Data.Text qualified as Text
import Hedgehog (Gen, forAll, (===))
import Hedgehog.Gen qualified as Gen
import Hedgehog.Range qualified as Range
import State.Run.Codec (
    prStates,
    taskStateArgs,
    taskStateName,
 )
import State.Run.Event (
    Base (..),
    FlowName (..),
    PlanCall (..),
    Repo (..),
    Task (..),
    TaskId (..),
    TaskState (..),
    Tasks,
    Url (..),
    taskList,
 )
import State.Run.EventGen (epicNamed, genTaskState, replacing, titled)
import State.Run.Id (newSliceId, sliceIdText)
import State.Run.RunGen (breakdownJson, plainTask, roundTask, taskJson)
import State.Step.Artifact (
    breakdownOf,
    newTaskId,
    nonNone,
    parseNamesOrNone,
    shellPath,
    taskIdText,
    taskOf,
 )
import State.Step.Artifact qualified as Artifact (Task (..))
import Test.Hspec (Spec, describe, it, shouldBe)
import Test.Hspec.Hedgehog (hedgehog)

spec :: Spec
spec = describe "State.Run.Codec" $ do
    {- @state record task <id> <state> <pr>@ reads its word off 'prStates';
    the advice writes it with 'taskStateName': the two lists name the same states. -}
    it "reads_back_every_state_naming_its_pr_as_the_cli_writes_it" . hedgehog $ do
        moved <- forAll genTaskState
        let (name, pr) = Text.breakOn " " (taskStateArgs moved)
        case lookup name prStates of
            Just state -> state (Url (Text.drop 1 pr)) === moved
            Nothing -> taskStateName moved === "parked"

    it "names delivered as the CLI writes it" $
        taskStateArgs (Delivered (Url "https://github.com/o/r/pull/7"))
            `shouldBe` "delivered https://github.com/o/r/pull/7"

    it "reads a breakdown's tasks in order" $
        map (.id) . taskList
            <$> decodeBreakdown (breakdownJson [plainTask "t1" [], plainTask "t2" ["t1"]])
            `shouldBe` Right [TaskId "t1", TaskId "t2"]

    it
        "refuses a breakdown that is empty, names a task twice or depends on a later task"
        $ map
            (either Left (const (Right ())) . decodeBreakdown . breakdownJson)
            [ []
            , [plainTask "t1" [], plainTask "t1" []]
            , [plainTask "t1" ["t2"], plainTask "t2" []]
            ]
            `shouldBe` [ Left "Error in $: a breakdown has a task at least"
                       , Left "Error in $: task t1 is named twice"
                       , Left
                            "Error in $: unknown_task - task t1 depends on t2, which is not an earlier task"
                       ]

    it "reads a task file as a breakdown spells each task" $
        decodeTask (taskJson (plainTask "fix" ["t1"]))
            `shouldBe` Right (plainTask "fix" ["t1"])

    it "reads a task's shape and plan as the log tags them" $
        map
            (\task -> decodeTask (taskJson task) == Right task)
            [roundTask "t1" "https://pr/1", (plainTask "t1" []) {plan = ParentDecided}]
            `shouldBe` [True, True]

    it "reads a task's repo and worktree, each without the other" $
        map
            (\task -> decodeTask (taskJson task) == Right task)
            [placed, placed {worktree = Nothing}, placed {repo = Nothing}]
            `shouldBe` [True, True, True]

    it
        "reads a task's flow, an engineer's where the task names none, as a breakdown older than flows"
        $ map (fmap (.flow) . decodeTask . taskJson) [ledBy10x, plainTask "t1" []]
            `shouldBe` [Right TenXFlow, Right EngineerFlow]

    it "refuses a task's flow no role leads" $
        decodeTask (taskJson ledBy10x `replacing` ("\"10x\"", "\"qa\""))
            `shouldBe` Left "Error in $: unknown flow \"qa\""

    it "refuses a repo not OWNER/REPO of shell-inert characters" $
        [ decodeTask (taskJson placed `replacing` ("\"o/r\"", hostile))
        | hostile <-
            [ "\"o/r/x\""
            , "\"/r\""
            , "\"o /r\""
            , "\"o;x/r\""
            , "\"o/$(x)\""
            , "\"o/r|x\""
            , "\"o/\\u00e9\""
            ]
        ]
            `shouldBe` map
                (\raw -> Left ("Error in $: unknown repo " <> raw))
                [ "\"o/r/x\""
                , "\"/r\""
                , "\"o /r\""
                , "\"o;x/r\""
                , "\"o/$(x)\""
                , "\"o/r|x\""
                , "\"o/\\233\""
                ]

    it "refuses a worktree not absolute or of characters a shell reads" $ do
        let hostile = ["\"wt\"", "\"/w t\"", "\"/w;x\"", "\"/w$(x)\"", "\"/w`x`\"", "\"/w|x\""]
        map
            (\raw -> decodeTask (taskJson placed `replacing` ("\"/wt\"", raw)))
            hostile
            `shouldBe` map
                ( \raw ->
                    Left
                        ( "Error in $: a worktree is an absolute path of ASCII letters, digits and ._/@+-, not "
                            <> raw
                        )
                )
                hostile

    it "refuses a malformed task file as the breakdown's decoder does" $
        map
            decodeTask
            [ "[]"
            , taskJson (plainTask "fix" [])
                `replacing` ("\"fuel\":\"balanced\"", "\"fuel\":\"huge\"")
            ]
            `shouldBe` [ Left "Error in $: parsing task failed, expected Object, but encountered Array"
                       , Left "Error in $: unknown fuel \"huge\""
                       ]

    describe "a comma list or none, as --after, --blocks and Touches: give it" $ do
        let names = parseNamesOrNone (\name -> if name == "bad" then Left name else Right name)
        it "reads_back_each_name_once_however_spaced" . hedgehog $ do
            listed <- forAll (Gen.list (Range.linear 1 6) (Gen.element ["t1", "t2", "t3"]))
            spacing <- forAll (Gen.element ["", " "])
            names (Text.intercalate ("," <> spacing) listed) === Right (Set.fromList listed)
        it "reads none as no name, and refuses by the first name its parse refuses" $
            map names [" none ", "t1,bad", "t1,,t2"]
                `shouldBe` [Right Set.empty, Left "bad", Right (Set.fromList ["", "t1", "t2"])]
        it
            "reads any value that says none as no name, as --after nothing and Touches: None."
            $ map names ["nothing", "None."]
                `shouldBe` [Right Set.empty, Right Set.empty]
        it "accepts_no_task_or_slice_id_that_reads_as_none" . hedgehog $ do
            raw <- forAll (Gen.choice [saysNone, genWord])
            let accepted =
                    [taskIdText task | Right task <- [newTaskId raw]]
                        <> [sliceIdText slice | Right slice <- [newSliceId raw]]
            for_ accepted $ \name -> names name === Right (Set.singleton name)

    describe "nonNone, a line that says none" $ do
        it "reads_none_or_nothing_in_any_case_and_trailing_prose_as_none" . hedgehog $ do
            raw <- forAll saysNone
            nonNone raw === Nothing
        it "keeps_a_value_whose_first_sentence_has_another_word" . hedgehog $ do
            first' <-
                forAll
                    ( Gen.choice
                        [ genWord
                        , (<>)
                            <$> Gen.element ["none", "None", "nothing"]
                            <*> Gen.element [" of the tests", ", interface", "x"]
                        ]
                    )
            rest <- forAll (Gen.maybe ((<>) <$> Gen.element [".", ";"] <*> genProse))
            let raw = first' <> fold rest
            nonNone raw === Just raw

    describe "a task's title and base" $ do
        it "reads the title and each base form" $ do
            let tasks =
                    [ (plainTask "t2" []) {base = OnDefault}
                    , (plainTask "t2" []) {base = OnEpic (epicNamed "payments")}
                    , (plainTask "t2" []) {base = OnTask (TaskId "t1")}
                    , (plainTask "t2" []) {title = titled "Pay by card"}
                    ]
            map (decodeTask . taskJson) tasks `shouldBe` map Right tasks

        it "refuses a title that is blank or more than one line" $
            map
                ( \raw ->
                    decodeTask (taskJson (plainTask "t1" []) `replacing` ("\"Task t1\"", raw))
                )
                ["\"\"", "\" \"", "\"a\\nb\""]
                `shouldBe` map
                    (\raw -> Left ("Error in $: a title is one line, not blank, not " <> raw))
                    ["\"\"", "\" \"", "\"a\\nb\""]

        it "refuses a bare branch name as a base, naming the three forms" $
            decodeTask
                ( taskJson (plainTask "t1" [])
                    `replacing` ("{\"kind\":\"on_default\"}", "\"main\"")
                )
                `shouldBe` Left
                    ( "Error in $: a base is "
                        <> "{\"kind\":\"on_default\"}, {\"kind\":\"on_epic\",\"epic\":\"<name>\"} "
                        <> "or {\"kind\":\"on_task\",\"task\":\"<earlier task id>\"}, not the bare name \"main\""
                    )

        it "refuses a base of no kind it knows, and an epic name that is no slug" $
            map
                ( \raw ->
                    decodeTask
                        (taskJson (plainTask "t1" []) `replacing` ("{\"kind\":\"on_default\"}", raw))
                )
                ["{\"kind\":\"on_branch\"}", "{\"kind\":\"on_epic\",\"epic\":\"a b\"}"]
                `shouldBe` [ Left "Error in $: unknown base \"on_branch\""
                           , Left "Error in $: unknown epic name \"a b\""
                           ]

        it "refuses the id head, which state record task takes as a word" $
            decodeTask (taskJson (plainTask "head" []))
                `shouldBe` Left
                    "Error in $: task id \"head\" is taken by state record task head: name the task otherwise"

        it "refuses a breakdown whose task is based on a later task, or on itself" $
            map
                (either Left (const (Right ())) . decodeBreakdown . breakdownJson)
                [ [(plainTask "t1" []) {base = OnTask (TaskId "t2")}, plainTask "t2" []]
                , [(plainTask "t1" []) {base = OnTask (TaskId "t1")}]
                ]
                `shouldBe` [ Left
                                "Error in $: unknown_task - task t1 has base t2, which is not an earlier task"
                           , Left
                                "Error in $: unknown_task - task t1 has base t1, which is not an earlier task"
                           ]

-- | A task whose child runs the 10x flow.
ledBy10x :: Task
ledBy10x = (plainTask "t1" []) {Artifact.flow = TenXFlow}

-- | A task whose breakdown names its repo and worktree.
placed :: Task
placed = (plainTask "t1" []) {repo = Just (Repo "o" "r"), worktree = shellPath "/wt"}

-- | A legacy breakdown's JSON array of tasks, decoded as the log decodes it.
decodeBreakdown :: Text -> Either Text Tasks
decodeBreakdown = decodedBy breakdownOf

-- | One task's JSON, decoded as the log decodes it.
decodeTask :: Text -> Either Text Task
decodeTask = decodedBy taskOf

decodedBy :: (Value -> Parser a) -> Text -> Either Text a
decodedBy parser raw = first Text.pack (eitherDecodeStrictText raw >>= parseEither parser)

-- | A line that says none: @none@ or @nothing@ in any case, maybe spaced, maybe a sentence on.
saysNone :: Gen Text
saysNone = do
    word' <- Gen.element ["none", "nothing"] >>= traverse' anyCase
    spaced <- (\l r -> l <> word' <> r) <$> spaces <*> spaces
    rest <- Gen.maybe ((<>) <$> Gen.element [".", ";"] <*> genProse)
    pure (spaced <> fold rest)
  where
    spaces = Gen.element ["", " ", "  "]
    traverse' f = fmap Text.pack . traverse f . Text.unpack
    anyCase c = Gen.element [toLower c, toUpper c]

-- | One word that is neither none nor nothing, in any case.
genWord :: Gen Text
genWord =
    Gen.filter
        ((`notElem` ["none", "nothing"]) . Text.toLower)
        (Gen.text (Range.linear 1 8) Gen.alphaNum)

-- | Any prose after a first sentence, stops and commas included.
genProse :: Gen Text
genProse = Gen.text (Range.linear 0 20) (Gen.element ("ab N.;, " :: String))
