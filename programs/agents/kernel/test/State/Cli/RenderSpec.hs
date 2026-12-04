module State.Cli.RenderSpec (spec) where

import Data.Set qualified as Set
import Data.Text qualified as Text
import State.Category.FlowGen (threeWayGraph)
import State.Category.Graph (places)
import State.Cli.Render
import State.Flow.Role.Engineer (engineer)
import State.Run.RunGen (g, loadSteps)
import State.Step.Catalog (termSkips)
import Test.Hspec (Spec, describe, it, runIO, shouldBe, shouldContain)

spec :: Spec
spec = describe "State.Cli.Render" $ do
    steps <- runIO loadSteps
    let rows = drop 2 (Text.lines (states g steps))

    describe "states" $ do
        it "has a row per state, in the flow's order" $
            (length rows, take 1 rows, take 1 (reverse rows))
                `shouldBe` ( Set.size (places g)
                           , ["| fuel | you | set: gather |"]
                           , ["| ready | you | done: end; skipped: end |"]
                           )

        it "names who runs each state and where each outcome goes" $
            rows
                `shouldContain` [ "| confirm | you | adjusted: adjust; confirmed: draft; questions: present |"
                                , "| adjust | you | done: gather |"
                                , "| draft | you | done: slice |"
                                , "| slice | you | done: implement_slice |"
                                , "| implement_slice | implementer | each_done: implementers; spawned: implement_slice |"
                                , "| implementers | await | done: implement; handed_back: implementers |"
                                , "| implement | join | done: skip_refactor |"
                                ]

        it "names a route's hub as the lead's own, each pick going into its branch" $
            take 1 (drop 2 (Text.lines (states threeWayGraph steps)))
                `shouldBe` ["| route | you | big: big/refactor; other: other/describe; small: describe |"]

    it
        "renders the Fuel rows from the Fuel table: the meters by state, a choice's in the order it declares them, the work graph's caps that vary, then Low's skips in the flow's order"
        $ fuel (termSkips engineer) g
            `shouldBe` Text.unlines
                [ "| Researchers | 1 for all, 8 calls, notes past the hand-back limit | up to 10, 15 calls, notes | one per group, 30 calls, notes, top 5 facts re-checked |"
                , "| Interview questions | up to 15 | up to 60 | up to 200 |"
                , "| Questions | up to 10 | up to 20 | up to 50 |"
                , "| Plan rounds | up to 5 | up to 10 | up to 30 |"
                , "| Re-reviews | up to 1, blockers and Not met fixed only | up to 6 | up to 8 |"
                , "| Slices per plan | up to 8 | up to 20 | up to 100 |"
                , "| Retries per slice | up to 1 | up to 2 | up to 5 |"
                , "| Successors per slice | up to 3 | up to 6 | up to 20 |"
                , "| Reviewers per plan | up to 5 | up to 8 | up to 100 |"
                , "| Retries per reviewer | up to 1 | up to 1 | up to 2 |"
                , "| Successors per reviewer | up to 1 | up to 2 | up to 3 |"
                , "| Requirement groups | up to 1 | up to 4 | all |"
                , "| Skippable when trivial | `refine`, `refactor` | none | none |"
                , "| Refactor | unless trivial, quick: items 1-3, no `tests.md` | above about 100 changed lines | always |"
                , "| Full review of a fix to | data model, auth | data model, auth | interface, data model, auth |"
                ]

    it "renders who answers each kind" $
        kinds
            `shouldBe` Text.unlines
                [ "| Kind | worker | engineer | 10x | user |"
                , "|---|---|---|---|---|"
                , "| Fact | forwards | answers | answers | never asked |"
                , "| Pick | forwards | answers | answers | answers |"
                , "| Design | forwards | forwards | answers if it passes the rule test | answers |"
                , "| Scope | forwards | forwards | answers if it passes the rule test | answers |"
                , "| Confirm | forwards | forwards | answers if the task plan fits the confirmed breakdown | answers |"
                , "| Security | forwards | forwards | answers if the user already answered it, or it is obvious | answers |"
                , "| Stuck | forwards | forwards | answers if no retry was spent on it yet | answers |"
                ]

    it "renders the Gap: line's words, then when each severity fits" $
        gaps
            `shouldBe` Text.unlines
                [ "`Gap: <kind> <severity> <text>, kind kernel|prose|tool|permission|ci|process|other, severity blocker|slowdown|papercut`"
                , ""
                , "- `blocker`: the run could not go on."
                , "- `slowdown`: it cost time or tokens."
                , "- `papercut`: an annoyance."
                ]
