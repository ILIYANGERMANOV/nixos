{- | The step table, @programs/agents/flows/steps.nix@ written as JSON: who
runs each step and the task text @state next@ prints for it. A step's types
and outcomes are the layers' ("State.Step.Catalog") alone: the table holds
only what they lack. Beside it, each role's family
(@programs/agents/roles@): a role runs the steps its family runs.
-}
module State.Table (
    Steps,
    Roles,
    Row (..),
    Runner (..),
    parseRoles,
    parseSteps,
    namingProblems,
    stepEvents,
    row,
    agentRoles,
    stepsRunBy,
    familyOf,
    families,
    heads,
    fixer,
    cleaner,
    refactorer,
    checker,
    prDescriber,
    prVisualizer,
    prSimplifier,
    ciFixer,
) where

import Data.Aeson (FromJSON (..), eitherDecode, withObject, (.:), (.:?))
import Data.ByteString.Lazy (ByteString)
import Data.Either (lefts, rights)
import Data.List (nub)
import Data.Map.Strict (Map)
import Data.Map.Strict qualified as Map
import Data.Maybe (fromMaybe)
import Data.Set (Set)
import Data.Set qualified as Set
import Data.Text (Text)
import Data.Text qualified as Text
import State.Category.Step (
    EventName (..),
    Sing,
    SomeStep (..),
    StateName (..),
    StepSet,
    eventText,
    outcomeNames,
    outcomes,
    stateNameText,
    stepName,
 )
import State.Role (
    AgentRole (..),
    drawnDecoders,
    drawnSteps,
    flowText,
    leads,
 )
import State.Step.Catalog (
    AnyStep (..),
    allSteps,
    historicalSteps,
    outcomeDecoders,
 )
import State.Step.Fan qualified as Fan

{- | A row for every step of the layers and no other, and the roles'
families. Only 'parseSteps' builds one.
-}
data Steps = Steps (Map StateName Row) Roles

{- | Each listed role's family: the role whose fan it joins, which is its
own family. A role not listed, a harness's own agent type, is its own
family. Only 'parseRoles' builds one.
-}
newtype Roles = Roles (Map AgentRole AgentRole)

{- | The families the kernel names: its fans' runners, the roles spawned
beside the advice and those whose hand-back has its own rule. Constants,
as they are the kernel's fan semantics; 'parseRoles' refuses a list that
misses one, so a rename fails as the list loads.
-}
heads :: [AgentRole]
heads =
    [ Fan.implementer
    , Fan.reviewer
    , Fan.researcher
    , fixer
    , cleaner
    , refactorer
    , Fan.reviewLead
    , checker
    , prDescriber
    , prVisualizer
    , prSimplifier
    , ciFixer
    ]

-- | The role that fixes what a review found: its hand-back names what it touched.
fixer :: AgentRole
fixer = AgentRole "fixer"

-- | The role that cuts a branch's diff to its plan: its hand-back follows the stop rule.
cleaner :: AgentRole
cleaner = AgentRole "cleaner"

-- | The role that refactors a branch: its hand-back follows the stop rule.
refactorer :: AgentRole
refactorer = AgentRole "refactorer"

-- | The roles that write a PR's body, add its visuals and simplify it.
prDescriber, prVisualizer, prSimplifier :: AgentRole
prDescriber = AgentRole "pr-describer"
prVisualizer = AgentRole "pr-visualizer"
prSimplifier = AgentRole "pr-simplifier"

-- | The role that fixes a PR's failing checks or rebases its branch.
ciFixer :: AgentRole
ciFixer = AgentRole "ci-fixer"

-- | The role that runs a long check, spawned beside the advice.
checker :: AgentRole
checker = AgentRole "checker"

{- | The roles' families, @{ "<role>": "<family>" }@, or every way the list
breaks them: a family that is not its own, or a head of 'heads' missing or
in another's family.
-}
parseRoles :: ByteString -> Either [Text] Roles
parseRoles raw = do
    written <- either (\why -> Left [Text.pack why]) Right (eitherDecode raw)
    let listed =
            Map.fromList
                [ (AgentRole name, AgentRole family)
                | (name, family) <- Map.toList (written :: Map Text Text)
                ]
        ownFamily name = Map.lookup name listed == Just name
        problems =
            [ name <> ": its family " <> family <> " is no role that is its own family"
            | (AgentRole name, AgentRole family) <- Map.toList listed
            , not (ownFamily (AgentRole family))
            ]
                <> [ name
                        <> ": the kernel names this family, which the list misses or puts in another"
                   | head'@(AgentRole name) <- heads
                   , not (ownFamily head')
                   ]
    case problems of
        [] -> Right (Roles listed)
        _ -> Left problems

{- | What the kernel reads of a row. The task is what the runner executes:
@state next@ prints an agent step's lead part and then the task, @state
brief@ the task alone, so a worker's brief holds none of the lead's commands.
-}
data Row = Row {runner :: Runner, task :: Text, notifies :: Bool}
    deriving stock (Eq, Show)

{- | Who runs a step: the lead itself, or a subagent of this role, with the
lead's part, how it spawns and records that subagent.
-}
data Runner = Inline | Agent AgentRole Text
    deriving stock (Eq, Show)

-- | A row as written, before it is checked against its step.
data Written = Written
    { runner :: Text
    , lead :: Maybe Text
    , task :: Text
    , flows :: [Text]
    , ops :: [Text]
    }

instance FromJSON Written where
    parseJSON = withObject "step" $ \obj ->
        Written
            <$> obj .: "runner"
            <*> obj .:? "lead"
            <*> obj .: "task"
            <*> obj .: "flows"
            <*> (fromMaybe [] <$> obj .:? "ops")

{- | The table, or every way it differs from the layers' steps. The layers
are checked too, as the table is read: step and outcome wire names are each
unique, and each step reads exactly its own outcomes, so no layer can leave
one out or name another's.
-}
parseSteps :: Roles -> ByteString -> Either [Text] Steps
parseSteps roles raw = do
    written <- either (\why -> Left [Text.pack why]) Right (eitherDecode raw)
    let rows = Map.mapKeys StateName (written :: Map Text Written)
        known = Set.fromList stepNames
        unknown =
            [ name <> ": no such step"
            | StateName name <- Map.keys rows
            , not (Set.member (StateName name) known)
            ]
        checked = map (check roles rows) allSteps
    case catalogProblems <> unknown <> concat (lefts checked) of
        [] -> Right (Steps (Map.fromList (rights checked)) roles)
        problems -> Left problems

stepNames :: [StateName]
stepNames = [stepName s | AnyStep _ (SomeStep s) <- allSteps]

-- | Every way the layers' own names clash or miss an outcome.
catalogProblems :: [Text]
catalogProblems = namingProblems stepNames readers declared
  where
    readers = map fst (outcomeDecoders <> drawnDecoders)
    declared =
        Set.fromList
            ( concat
                [ stepEvents s
                | AnyStep _ (SomeStep s) <- allSteps <> drawnSteps <> historicalSteps
                ]
            )

{- | Every way these names clash or miss an outcome: the steps' names, the
event each outcome reader reads, and the events the steps declare.
-}
namingProblems :: [StateName] -> [EventName] -> Set EventName -> [Text]
namingProblems steps readers declared =
    [stateNameText name <> ": two steps have this name" | name <- twice steps]
        <> [eventText event <> ": two readers read this event" | event <- twice readers]
        <> [ eventText event <> ": no step has this outcome"
           | event <- readers
           , not (Set.member event declared)
           ]
        <> [ eventText event <> ": no layer reads this outcome"
           | event <- Set.toList declared
           , event `notElem` readers
           ]
  where
    twice :: (Ord a) => [a] -> [a]
    twice names =
        Map.keys
            (Map.filter (> (1 :: Int)) (Map.fromListWith (+) [(name, 1) | name <- names]))

-- | A step's events: its exit and continuing ones, or one per branch.
stepEvents :: (StepSet k) => Sing (s :: k) -> [EventName]
stepEvents s = map (EventName (stepName s)) (outcomeNames (outcomes s))

check ::
    Roles -> Map StateName Written -> AnyStep -> Either [Text] (StateName, Row)
check roles rows (AnyStep _ (SomeStep s)) = case Map.lookup name rows of
    Nothing -> Left [label <> ": no row"]
    Just written -> case (runnerOf written.runner written.lead, roleProblems roles written) of
        (Right runner, []) -> Right (name, Row runner written.task ("notify" `elem` written.ops))
        (runner, found) -> Left (map ((label <> ": ") <>) (lefts [runner] <> found))
  where
    name@(StateName label) = stepName s

{- | Every way a row's roles miss the registry ("State.Role") and the
families: each flow it names is a flow, its runner is spawned leading no
flow, since a lead runs its own flow's steps inline, and heads its family,
since a role runs its family's steps.
-}
roleProblems :: Roles -> Written -> [Text]
roleProblems roles written =
    [ "flows names " <> flow <> ", which is no flow"
    | flow <- written.flows
    , flow `notElem` map flowText [minBound .. maxBound]
    ]
        <> [ written.runner <> " leads a flow, so it runs no step as a subagent"
           | Just _ <- [leads (AgentRole written.runner)]
           ]
        <> [ written.runner
                <> " is in "
                <> family
                <> "'s family, so "
                <> family
                <> " runs the step"
           | written.runner /= "inline"
           , AgentRole family <- [familyIn roles (AgentRole written.runner)]
           , family /= written.runner
           ]

-- | The runner sum: an inline step has no lead, a role's step has one.
runnerOf :: Text -> Maybe Text -> Either Text Runner
runnerOf runner lead = case (runner, lead) of
    ("inline", Nothing) -> Right Inline
    ("inline", Just _) -> Left "an inline step has no lead"
    (role, Just part) -> Right (Agent (AgentRole role) part)
    (role, Nothing) -> Left ("a step run by " <> role <> " needs a lead")

{- | The step's row. Total: 'parseSteps' built the map with a row for every
step of the layers, so the lookup cannot miss.
-}
row :: (StepSet k) => Steps -> Sing (s :: k) -> Row
row (Steps rows _) s =
    fromMaybe
        (error "parseSteps keeps a row for every step")
        (Map.lookup (stepName s) rows)

-- | The roles a subagent runs a step as, each once, in the order of the steps.
agentRoles :: Steps -> [AgentRole]
agentRoles steps =
    nub
        [ role
        | AnyStep _ (SomeStep s) <- allSteps
        , Agent role _ <- [(row steps s).runner]
        ]

-- | The steps this role runs, its family's, in the catalog's order.
stepsRunBy :: Steps -> AgentRole -> [AnyStep]
stepsRunBy steps agent =
    [ step
    | step@(AnyStep _ (SomeStep s)) <- allSteps
    , Agent runner _ <- [(row steps s).runner]
    , runner == familyOf steps agent
    ]

-- | The role whose fan this role joins: its own, unless the list puts it in another's.
familyOf :: Steps -> AgentRole -> AgentRole
familyOf (Steps _ roles) = familyIn roles

familyIn :: Roles -> AgentRole -> AgentRole
familyIn (Roles listed) agent = Map.findWithDefault agent agent listed

-- | Each listed role and its family, by role.
families :: Steps -> [(AgentRole, AgentRole)]
families (Steps _ (Roles listed)) = Map.toList listed
