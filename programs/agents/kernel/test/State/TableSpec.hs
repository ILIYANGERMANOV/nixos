module State.TableSpec (spec) where

import Data.Aeson (Value (..), decode, eitherDecode, encode)
import Data.Aeson.Key qualified as Key
import Data.Aeson.KeyMap qualified as KeyMap
import Data.ByteString.Lazy qualified as LBS
import Data.Either (fromLeft)
import Data.Foldable (for_)
import Data.Map.Strict qualified as Map
import Data.Maybe (fromMaybe)
import Data.Set qualified as Set
import Data.Text (Text)
import Data.Text qualified as Text
import State.Category.Flow (AgentRole (..), Runner (..))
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
import State.Review.Reviewer (groupRole, laneRole, spawnable)
import State.Role (FlowName)
import State.Run.RunGen (flowGraph, loadSteps, loadStepsWith)
import State.Step.Catalog (AnyStep (..), stepNamed)
import State.Step.Fan qualified as Fan
import State.Table (
    Row (..),
    Runner (..),
    families,
    familyOf,
    heads,
    namingProblems,
    parseRoles,
    parseSteps,
    row,
 )
import System.Environment (getEnv)
import Test.Hspec (Spec, describe, it, runIO, shouldBe)

spec :: Spec
spec = describe "State.Table" $ do
    -- The build exports the flows' table as STATE_STEPS, the roles' families as STATE_ROLES (kernel/default.nix).
    table <- runIO (LBS.readFile =<< getEnv "STATE_STEPS")
    rolesJson <- runIO (LBS.readFile =<< getEnv "STATE_ROLES")
    let rows =
            fromMaybe (error "STATE_STEPS is not a JSON object") (decode table >>= asObject)
        listed = either error id (eitherDecode rolesJson) :: Map.Map Text Text
        roles = either (error . show) id (parseRoles rolesJson)
        problems = fromLeft [] . parseSteps roles
        reparse = problems . encode . Object
        rowNamed key = fromMaybe (error "no such row") (KeyMap.lookup key rows)
        -- 'Steps' and 'Roles' have no Eq: what is checked is the list of problems.
        roleProblems = fromLeft [] . parseRoles . encode
        withRoles members = Map.union (Map.fromList members) listed

    it "steps_match" $
        problems table `shouldBe` []

    describe "the roles' families" $ do
        it "reads the roles the build lists, each in a family whose head is its own" $ do
            steps <- loadSteps
            for_ (families steps) $ \(_, family) -> familyOf steps family `shouldBe` family

        it "lists every family the kernel names, each its own" $ do
            steps <- loadSteps
            for_ heads $ \head' -> lookup head' (families steps) `shouldBe` Just head'

        it "lists each spawnable lane's role in the reviewer family" $ do
            steps <- loadSteps
            for_ (filter spawnable [minBound .. maxBound]) $ \lane ->
                (laneRole lane, lookup (laneRole lane) (families steps))
                    `shouldBe` (laneRole lane, Just Fan.reviewer)

        it "lists the requirement group's role in the reviewer family" $ do
            steps <- loadSteps
            lookup groupRole (families steps) `shouldBe` Just Fan.reviewer

        it "puts a role the list lacks, a harness's own agent, in its own family" $ do
            steps <- loadSteps
            familyOf steps (AgentRole "Explore") `shouldBe` AgentRole "Explore"

        it "puts a member in its head's family, under its own name" $ do
            steps <- loadStepsWith (Map.singleton "spike" "researcher")
            familyOf steps (AgentRole "spike") `shouldBe` AgentRole "researcher"

        it "refuses a family that names no role" $
            roleProblems (withRoles [("spike", "scout")])
                `shouldBe` ["spike: its family scout is no role that is its own family"]

        it "refuses a family two levels deep" $
            roleProblems (withRoles [("spike", "researcher"), ("probe", "spike")])
                `shouldBe` ["probe: its family spike is no role that is its own family"]

        it "refuses a list that misses a family the kernel names" $
            roleProblems (Map.delete "checker" listed)
                `shouldBe` [ "checker: the kernel names this family, which the list misses or puts in another"
                           ]

        it "refuses a list that puts a family the kernel names in another" $
            roleProblems (Map.insert "fixer" "implementer" listed)
                `shouldBe` [ "fixer: the kernel names this family, which the list misses or puts in another"
                           ]

        it "refuses a row run by a family's member, as its head runs the family's steps" $
            fromLeft
                []
                ( parseRoles (encode (withRoles [("spike", "researcher")]))
                    >>= ( `parseSteps`
                            encode
                                ( Object
                                    (KeyMap.insert "research" (setField "runner" "spike" (rowNamed "research")) rows)
                                )
                        )
                )
                `shouldBe` ["research: spike is in researcher's family, so researcher runs the step"]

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
        reparse
            (KeyMap.insert "fix_slice" (dropField "lead" (rowNamed "fix_slice")) rows)
            `shouldBe` ["fix_slice: a step run by fixer needs a lead"]

    it "refuses a row in no flow" $
        reparse
            ( KeyMap.insert
                "fix"
                (setValue "flows" (Array (pure (String "qa"))) (rowNamed "fix"))
                rows
            )
            `shouldBe` ["fix: flows names qa, which is no flow"]

    it "refuses a row run by a role that leads a flow" $
        reparse
            (KeyMap.insert "fix_slice" (setField "runner" "10x" (rowNamed "fix_slice")) rows)
            `shouldBe` ["fix_slice: 10x leads a flow, so it runs no step as a subagent"]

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
