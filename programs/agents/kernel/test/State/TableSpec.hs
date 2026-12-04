module State.TableSpec (spec) where

import Data.Aeson (Value (..), decode, encode)
import Data.Aeson.Key qualified as Key
import Data.Aeson.KeyMap qualified as KeyMap
import Data.ByteString.Lazy qualified as LBS
import Data.Either (fromLeft)
import Data.Map.Strict qualified as Map
import Data.Maybe (fromMaybe)
import Data.Set qualified as Set
import Data.Text qualified as Text
import State.Category.Flow (Runner (..))
import State.Category.Graph (
    GroupAt (..),
    GroupOf (..),
    Metered (..),
    OpenGraph (..),
 )
import State.Category.Step (
    EventName (..),
    OutcomeName (..),
    SomeStep (..),
    StateName (..),
 )
import State.Role (FlowName)
import State.Run.RunGen (flowGraph, loadSteps)
import State.Step.Catalog (AnyStep (..), stepNamed)
import State.Table (Row (..), Runner (..), namingProblems, parseSteps, row)
import System.Environment (getEnv)
import Test.Hspec (Spec, describe, it, runIO, shouldBe)

spec :: Spec
spec = describe "State.Table" $ do
    -- The build exports the flows' table as STATE_STEPS (kernel/default.nix).
    table <- runIO (LBS.readFile =<< getEnv "STATE_STEPS")
    let rows =
            fromMaybe (error "STATE_STEPS is not a JSON object") (decode table >>= asObject)
        reparse = problems . encode . Object
        rowNamed key = fromMaybe (error "no such row") (KeyMap.lookup key rows)

    it "steps_match" $
        problems table `shouldBe` []

    -- A group names its runner in the term ('State.Category.Flow.Group'), so the fold needs no table: it must be the table's.
    it "runs each forked step's group by the table's runner of that step" $ do
        steps <- loadSteps
        [ (metered.step, group.runner)
          | flow <- [minBound .. maxBound :: FlowName]
          , let g = flowGraph flow
          , (metered, _) <- Map.toList g.caps
          , Just (Forking group) <- [Map.lookup metered.place g.groupStates]
          , Just (AnyStep _ (SomeStep s)) <- [stepNamed metered.step]
          , Agent runner _ <- [(row steps s).runner]
          , Agents runner /= group.runner
          ]
            `shouldBe` []

    -- The kernel alone picks the spawn mode ('State.Protocol.Advice.inBackground'):
    -- a subagent's run spawns in the foreground, so prose that names the
    -- background must defer to the option line.
    it "names the background only where it defers to the option" $
        [ Key.toText key
        | (key, Object fields) <- KeyMap.toList rows
        , field <- ["lead", "task"]
        , Just (String text) <- [KeyMap.lookup field fields]
        , "in the background" `Text.isInfixOf` Text.replace deferral "" text
        ]
            `shouldBe` []

    it "refuses a table missing a step's row" $
        reparse (KeyMap.delete "fix" rows) `shouldBe` ["fix: no row"]

    it "refuses an inline row with a lead" $
        reparse
            (KeyMap.insert "plan" (setField "lead" "Spawn one." (rowNamed "plan")) rows)
            `shouldBe` ["plan: an inline step has no lead"]

    it "refuses a role's row without a lead" $
        reparse (KeyMap.insert "fix" (dropField "lead" (rowNamed "fix")) rows)
            `shouldBe` ["fix: a step run by fixer needs a lead"]

    it "refuses a row in no flow" $
        reparse
            ( KeyMap.insert
                "fix"
                (setValue "flows" (Array (pure (String "qa"))) (rowNamed "fix"))
                rows
            )
            `shouldBe` ["fix: flows names qa, which is no flow"]

    it "refuses a row run by a role that leads a flow" $
        reparse (KeyMap.insert "fix" (setField "runner" "10x" (rowNamed "fix")) rows)
            `shouldBe` ["fix: 10x leads a flow, so it runs no step as a subagent"]

    it "refuses a row for no step" $
        reparse (KeyMap.insert "deploy" (rowNamed "fix") rows)
            `shouldBe` ["deploy: no such step"]

    describe "namingProblems" $ do
        let review = StateName "review"
            clean = EventName review (OutcomeName "clean")
            withRows = EventName review (OutcomeName "rows")
        it "refuses two steps of one name" $
            namingProblems [review, StateName "fix", review] [] Set.empty
                `shouldBe` ["review: two steps have this name"]

        it "refuses two readers of one event" $
            namingProblems [review] [clean, clean] (Set.singleton clean)
                `shouldBe` ["review.clean: two readers read this event"]

        it "refuses a reader of an event no step declares" $
            namingProblems [review] [clean, withRows] (Set.singleton clean)
                `shouldBe` ["review.rows: no step has this outcome"]

        it "refuses a declared event no reader reads" $
            namingProblems [review] [clean] (Set.fromList [clean, withRows])
                `shouldBe` ["review.rows: no layer reads this outcome"]
  where
    -- 'Steps' has no Eq: what is checked is the list of problems.
    problems = fromLeft [] . parseSteps
    deferral = "in the background or not as its SPAWN line says"
    asObject = \case
        Object obj -> Just obj
        _ -> Nothing
    setField key = setValue key . String
    setValue key value = \case
        Object obj -> Object (KeyMap.insert key value obj)
        other -> other
    dropField key = \case
        Object obj -> Object (KeyMap.delete key obj)
        other -> other
