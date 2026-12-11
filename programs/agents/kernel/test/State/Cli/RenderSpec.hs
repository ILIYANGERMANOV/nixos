module State.Cli.RenderSpec (spec) where

import Data.Map.Strict qualified as Map
import Data.Set qualified as Set
import Data.Text (Text)
import Data.Text qualified as Text
import Hedgehog (forAll, (===))
import Hedgehog.Gen qualified as Gen
import Hedgehog.Range qualified as Range
import State.Category.FlowGen (threeWayGraph)
import State.Category.Fuel (Fuel (..), atFuel)
import State.Category.Graph (Cap (..), OpenGraph (..), places)
import State.Category.Meter (someMeterName)
import State.Cli.Render
import State.Role (FlowName (..), graphOf)
import State.Run.RunGen (g, loadSteps)
import State.Run.Work qualified as Work
import Test.Hspec (Spec, describe, it, runIO, shouldBe, shouldContain)
import Test.Hspec.Hedgehog (hedgehog)

spec :: Spec
spec = describe "State.Cli.Render" $ do
    steps <- runIO loadSteps
    let rows = drop 2 (Text.lines (states g steps))

    describe "states" $ do
        it "has a row per state, in the flow's order" $
            (length rows, take 1 rows, take 1 (reverse rows))
                `shouldBe` ( Set.size (places g)
                           , ["| fuel | you | set: gather |"]
                           , ["| gaps | you | done: end |"]
                           )

        it "names who runs each state and where each outcome goes" $
            rows
                `shouldContain` [ "| confirm | you | adjusted: adjust; confirmed: draft; questions: present |"
                                , "| adjust | you | done: gather |"
                                , "| draft | you | done: slice |"
                                , "| slice | you | done: implement_slice |"
                                , "| implement_slice | implementer | each_done: implementers; spawned: implement_slice |"
                                , "| implementers | await | done: implement; handed_back: implementers |"
                                , "| implement | join | done: cleanup |"
                                , "| cleanup | cleaner | done: skip_refactor |"
                                ]

        it "names a route's hub as the lead's own, each pick going into its branch" $
            take 1 (drop 2 (Text.lines (states threeWayGraph steps)))
                `shouldBe` ["| route | you | big: big/refactor; other: other/describe; small: describe |"]

    describe "fuel" $ do
        it
            "gives each role only its own rows: a lead its flow's meters, skips and spawned work, a worker its depth"
            $ [(fuelRoleName r, map (.name) (fuelRows r)) | r <- fuelRoles]
                `shouldBe` [
                               ( "engineer"
                               ,
                                   [ "Researchers"
                                   , "Interview questions"
                                   , "Derisk researchers"
                                   , "Derisk questions"
                                   , "Questions"
                                   , "Plan rounds"
                                   , "Re-reviews"
                                   , "Skippable when trivial"
                                   , "Refactor"
                                   , "Skill dry run"
                                   , "Slices per plan"
                                   , "Retries per slice"
                                   , "Successors per slice"
                                   , "Full review of a fix to"
                                   ]
                               )
                           ,
                               ( "10x"
                               ,
                                   [ "Researchers"
                                   , "Interview questions"
                                   , "Derisk researchers"
                                   , "Derisk questions"
                                   , "Questions"
                                   , "Plan rounds"
                                   , "Rounds"
                                   , "Skippable when trivial"
                                   ]
                               )
                           ,
                               ( "architect"
                               ,
                                   [ "Researchers"
                                   , "Discussion questions"
                                   , "Reviewers"
                                   , "Derisk researchers"
                                   , "Derisk questions"
                                   , "Questions"
                                   , "Plan rounds"
                                   , "Skippable when trivial"
                                   ]
                               )
                           ,
                               ( "review-lead"
                               ,
                                   [ "Researchers"
                                   , "Derisk researchers"
                                   , "Regroups"
                                   , "Reviewers per plan"
                                   , "Attempts per reviewer"
                                   , "Reviewers in flight"
                                   , "Files per shard"
                                   , "Requirement groups"
                                   , "Review agents"
                                   , "Full review of a fix to"
                                   , "Large fix widens on"
                                   ]
                               )
                           , ("researcher", ["Research depth"])
                           , ("refactorer", ["Refactor depth"])
                           ]

        it
            "renders a lead's rows under the header, how many and whether, with no worker's depth"
            $ fuel (Lead EngineerFlow)
                `shouldBe` Text.unlines
                    [ "| Step | Low | Balanced | Max |"
                    , "|---|---|---|---|"
                    , "| Researchers | 1 for all | up to 10 | one per group |"
                    , "| Interview questions | up to 15 | up to 60 | up to 200 |"
                    , "| Derisk researchers | the skeptic alone | up to 5 | half the open groups |"
                    , "| Derisk questions | up to 5 | up to 10 | up to 25 |"
                    , "| Questions | up to 10 | up to 20 | up to 50 |"
                    , "| Plan rounds | up to 5 | up to 10 | up to 30 |"
                    , "| Re-reviews | up to 1, blockers and Not met fixed only | up to 6 | up to 8 |"
                    , "| Skippable when trivial | `refine`, `refactor` | none | none |"
                    , "| Refactor | unless trivial | above about 100 changed lines | always |"
                    , "| Skill dry run | new or rewritten skill | new or rewritten skill | any skill change |"
                    , "| Slices per plan | up to 36 | up to 48 | up to 150 |"
                    , "| Retries per slice | up to 1 | up to 2 | up to 5 |"
                    , "| Successors per slice | up to 3 | up to 6 | up to 20 |"
                    , "| Full review of a fix to | data model, auth | data model, auth | interface, data model, auth |"
                    ]

        it "renders a worker's depth as its own row" $
            map (drop 2 . Text.lines . fuel) [Researcher, Refactorer]
                `shouldBe` [
                               [ "| Research depth | 8 calls, notes past the hand-back limit | 15 calls, notes | 30 calls, notes, top 5 facts re-checked |"
                               ]
                           , ["| Refactor depth | quick: items 1-3, no `tests.md` | full | full |"]
                           ]

        it
            "gives every cap a level sets differently, of every flow's meters and the work graph, to some role's rows"
            $ let shown = Set.fromList [r.name | fuelRole <- fuelRoles, r <- fuelRows fuelRole]
                  varying limit = atFuel Low limit /= atFuel Max limit
                  enforced =
                    [ someMeterName cap.meter
                    | flow <- [minBound .. maxBound]
                    , cap <- Map.elems (graphOf flow).caps
                    , varying cap.limit
                    ]
                        <> [cap.name | cap <- workCaps, varying cap.limit]
               in filter (`Set.notMember` shown) enforced `shouldBe` []

    describe "table" $ do
        it "escapes a cell's pipe, so it cannot split the cell" $
            table ["a"] [["x|y"]] `shouldBe` "| a |\n|---|\n| x\\|y |\n"

        it "holds as many cells per line as it was given, whatever pipes they hold"
            . hedgehog
            $ do
                cells <-
                    forAll
                        ( Gen.list
                            (Range.linear 1 5)
                            (Gen.text (Range.linear 0 6) (Gen.element ['a', ' ', '|', '\\']))
                        )
                map unescapedPipes (Text.lines (table cells [cells]))
                    === [length cells + 1, length cells + 1, length cells + 1]

    it "renders who answers each kind" $
        kinds
            `shouldBe` Text.unlines
                [ "| Kind | worker | engineer | review-lead | 10x | user |"
                , "|---|---|---|---|---|---|"
                , "| Fact | forwards | answers | answers | answers | never asked |"
                , "| Pick | forwards | answers | answers | answers | answers |"
                , "| Design | forwards | forwards | answers | answers if it passes the rule test | answers |"
                , "| Scope | forwards | forwards | answers | answers if it passes the rule test | answers |"
                , "| Confirm | forwards | forwards | answers | answers if the task plan fits the confirmed breakdown | answers |"
                , "| Security | forwards | forwards | answers | answers if the user already answered it, or it is obvious | answers |"
                , "| Stuck | forwards | forwards | answers | answers if no retry was spent on it yet | answers |"
                ]

    it
        "renders the Gap: line's words, then whose fix each source names, then when each severity fits"
        $ gaps
            `shouldBe` Text.unlines
                [ "`Gap: <source> <kind> <severity> <text>, source harness|code|setup, kind kernel|prose|tool|permission|ci|process|other, severity blocker|slowdown|papercut`"
                , ""
                , "- `harness`: the agent harness: its flow, prose, tools and hooks."
                , "- `code`: the project's own code."
                , "- `setup`: the project's tooling, CI and environment."
                , ""
                , "- `blocker`: the run could not go on."
                , "- `slowdown`: it cost time or tokens."
                , "- `papercut`: an annoyance."
                ]

-- | The pipes that bound a line's cells: each but one a backslash escapes.
unescapedPipes :: Text -> Int
unescapedPipes line =
    length [() | (before, '|') <- Text.zip (" " <> line) line, before /= '\\']
