{- | What the steps' outcomes report - a commit, a PR, the picks, the tasks -
and how the log spells each. The layers of "State.Step" share them; the
run's other events name some too ("State.Run.Event").
-}
module State.Step.Artifact (
    DraftPr (..),
    Commit (..),
    Picks (..),
    VerdictKey (..),
    verdictKeyText,
    Judgement (..),
    Sha (..),
    lowerHex,
    parseSha,
    shaRule,
    Url (..),
    Branch (..),
    Label (..),
    Check (..),
    TaskId (..),
    parseTaskId,
    newTaskId,
    parseNamesOrNone,
    nonNone,
    Task (..),
    Base (..),
    builtOn,
    baseText,
    parseBase,
    baseForms,
    baseTextForms,
    EpicName,
    parseEpicName,
    epicNameText,
    NonBlank,
    parseNonBlank,
    knownNonBlank,
    nonBlankText,
    breaksLine,
    Shape (..),
    ReviewTarget (..),
    RunFlow (..),
    runFlowName,
    PlanCall (..),
    Repo (..),
    parseRepo,
    parsePrUrl,
    PrAddress (..),
    prAddress,
    prUrlRule,
    ShellPath,
    Topic (..),
    Tasks,
    BreakdownTasks (..),
    BreakdownError (..),
    breakdown,
    taskList,
    tasksInOrder,
    shaText,
    urlText,
    branchText,
    repoText,
    shellPath,
    shellPathText,
    shellPathRule,
    slugChar,
    shellWord,
    taskIdText,
    topicText,
    judgementText,
    judgementName,
    judgementLabel,
    areaText,
    areaName,
    planName,
    headData,
    urlData,
    draftData,
    commitData,
    picksData,
    verdictsData,
    verdictKeyData,
    requirementGroupData,
    tasksData,
    breakdownTasksData,
    taskEncoding,
    baseData,
    shapeData,
    planData,
    headOf,
    urlOf,
    draftOf,
    commitOf,
    picksOf,
    verdictsOf,
    verdictKeyOf,
    requirementGroupOf,
    breakdownOf,
    breakdownTasksOf,
    taskOf,
    baseOf,
    shapeOf,
    planOf,
    distinct,
    keyed,
    named,
    unknownCase,
    tag,
    tagged,
) where

import Control.Monad (foldM)
import Data.Aeson (
    Object,
    Value (Object, String),
    parseJSON,
    withObject,
    (.:),
    (.:?),
    (.=),
 )
import Data.Aeson.Encoding (
    Encoding,
    encodingToLazyByteString,
    list,
    pair,
    pairs,
 )
import Data.Aeson.Types (Parser, Series)
import Data.Char (isAsciiLower, isAsciiUpper, isDigit, isSpace)
import Data.Foldable (toList)
import Data.List.NonEmpty (NonEmpty)
import Data.List.NonEmpty qualified as NonEmpty
import Data.Map.Strict (Map)
import Data.Map.Strict qualified as Map
import Data.Maybe (fromMaybe)
import Data.Set (Set)
import Data.Set qualified as Set
import Data.Text (Text)
import Data.Text qualified as Text
import Data.Text.Lazy qualified as Lazy
import Data.Text.Lazy.Encoding qualified as Lazy
import Numeric.Natural (Natural)
import State.Category.Fuel (Area (..), Fuel, fuelName, parseByName, parseFuel)
import State.FlowName (
    FlowName (ReviewFlow),
    LedFlow,
    defaultFlow,
    flowText,
    ledFlow,
    namedFlowText,
 )
import State.Requirement.Id (
    RequirementId,
    Version (..),
    atVersionText,
    parseRequirementId,
    requirementIdText,
 )
import State.Show (parsePositive)
import System.FilePath (isAbsolute)

-- | The draft PR, synced from GitHub.
data DraftPr = DraftPr {url :: Url, base :: Branch, branch :: Branch}
    deriving stock (Eq, Show)

-- | A commit and the areas it touches, which decide a fix's full review.
data Commit = Commit {head :: Sha, touches :: Set Area}
    deriving stock (Eq, Show)

{- | The rows to fix, labelled so one finding keeps its label across rounds,
and the verdict on each requirement.
-}
data Picks = Picks {rows :: Set Label, verdicts :: Map VerdictKey Judgement}
    deriving stock (Eq, Show)

{- | What a verdict judges: a requirement at the version it was judged at,
or, in a log from before requirements had ids, its text, which no
requirement of the run's can match.
-}
data VerdictKey = Keyed RequirementId Version | Legacy Text
    deriving stock (Eq, Ord, Show)

-- | As a problem names it: @R1 (v2)@, or the legacy text.
verdictKeyText :: VerdictKey -> Text
verdictKeyText = \case
    Keyed rid version -> atVersionText rid version
    Legacy text -> text

data Judgement = Met | NotMet | Unverified
    deriving stock (Eq, Ord, Show, Enum, Bounded)

newtype Sha = Sha Text
    deriving stock (Eq, Show)

-- | The text, when it is lowercase hex of one of these lengths: how the log spells a digest.
lowerHex :: [Int] -> Text -> Maybe Text
lowerHex lengths raw
    | Text.length raw `elem` lengths
        && Text.all (`elem` ("0123456789abcdef" :: String)) raw =
        Just raw
    | otherwise = Nothing

{- | A full git object name: 40 (SHA-1) or 64 (SHA-256) lowercase hex, as
git's hash-function transition names them. A short one is refused: it may
name another object once the repo grows.
-}
parseSha :: Text -> Maybe Sha
parseSha = fmap Sha . lowerHex [40, 64]

-- | What 'parseSha' accepts, as a refusal names it.
shaRule :: Text
shaRule = "a full commit sha, 40 or 64 lowercase hex characters"

newtype Url = Url Text
    deriving stock (Eq, Show)

newtype Branch = Branch Text
    deriving stock (Eq, Show)

newtype Label = Label Text
    deriving stock (Eq, Ord, Show)

-- | A CI check, by name.
newtype Check = Check Text
    deriving stock (Eq, Ord, Show)

-- | A task of the 10x's breakdown, by the id the breakdown gives it.
newtype TaskId = TaskId Text
    deriving stock (Eq, Ord, Show)

-- | What the engineer run for a task is briefed with.
data Task = Task
    { id :: TaskId
    , title :: NonBlank
    , deps :: [TaskId]
    {- ^ Tasks whose work this one builds on: earlier ones in a breakdown's
    file, any after a base change, never in a cycle.
    -}
    , base :: Base
    , branch :: Branch
    , fuel :: Fuel
    , qa :: Bool
    , heavy :: Bool
    -- ^ Advisory: the kernel caps nothing on it; it stays on the wire for old breakdowns.
    , security :: Set Topic
    , shape :: Shape
    , plan :: PlanCall
    , repo :: Maybe Repo
    -- ^ The repo the task's work lands in, when the breakdown names it: its brief's notes dir.
    , worktree :: Maybe ShellPath
    -- ^ When the breakdown names it: its brief's init line runs there.
    , flow :: FlowName
    -- ^ The flow its child run follows: an engineer's unless the breakdown names another.
    }
    deriving stock (Eq, Show)

{- | What a task's branch starts from: the repo's default branch, an epic's
branch, or the branch of another task of its breakdown: an earlier one in
the breakdown's file, any after a base change, never in a cycle.
-}
data Base = OnDefault | OnEpic EpicName | OnTask TaskId
    deriving stock (Eq, Show)

-- | The task the base names, if it names one.
builtOn :: Base -> Maybe TaskId
builtOn = \case
    OnDefault -> Nothing
    OnEpic _ -> Nothing
    OnTask task -> Just task

{- | As the CLI and a brief spell it: the payload's @kind@ word, then the
epic or task it names after a @:@, which no git branch name holds.
-}
baseText :: Base -> Text
baseText = \case
    OnDefault -> "on_default"
    OnEpic epic -> "on_epic:" <> epicNameText epic
    OnTask task -> "on_task:" <> taskIdText task

-- | 'baseText' read back, split at the first @:@.
parseBase :: Text -> Maybe Base
parseBase raw = case Text.breakOn ":" raw of
    ("on_default", "") -> Just OnDefault
    ("on_epic", name) -> OnEpic <$> (parseEpicName =<< Text.stripPrefix ":" name)
    ("on_task", task) -> OnTask . TaskId <$> (nonEmpty =<< Text.stripPrefix ":" task)
    _ -> Nothing
  where
    nonEmpty text = if Text.null text then Nothing else Just text

-- | The three bases a refusal names, as 'baseText' spells them: a base change may name any task.
baseTextForms :: Text
baseTextForms = baseFormsBy "<task id>" baseText

-- | The three bases a refusal names, as a task file spells them.
baseForms :: Text
baseForms =
    baseFormsBy
        "<earlier task id>"
        (Lazy.toStrict . Lazy.decodeUtf8 . encodingToLazyByteString . baseEncoding)

{- | The three bases, each spelt by the given function: placeholders stand in
for the epic and the task, the given one, so the epic name skips 'parseEpicName'.
-}
baseFormsBy :: Text -> (Base -> Text) -> Text
baseFormsBy task spell =
    spell OnDefault
        <> ", "
        <> spell (OnEpic (EpicName "<name>"))
        <> " or "
        <> spell (OnTask (TaskId task))

{- | An epic of the run, by the name its branch @epic/<name>@ takes: of
'slugChar's, so a shell line prints it unquoted. Built by 'parseEpicName' alone.
-}
newtype EpicName = EpicName Text
    deriving stock (Eq, Ord, Show)

parseEpicName :: Text -> Maybe EpicName
parseEpicName raw
    | not (Text.null raw), Text.all slugChar raw = Just (EpicName raw)
    | otherwise = Nothing

epicNameText :: EpicName -> Text
epicNameText (EpicName name) = name

-- | A task id as a flag names one: any text that is not blank.
parseTaskId :: Text -> Maybe TaskId
parseTaskId raw
    | Text.all isSpace raw = Nothing
    | otherwise = Just (TaskId raw)

{- | The id of a task @state task add@ adds, or why it is none: not blank,
no comma or space, as @--after@ lists ids comma-separated, and neither
@head@ (@state record task head@ takes its place) nor one that reads as none
('nonNone', as @--after none@ does).
The log reads any id but @head@ ('taskOf'), so every id this gives reads back.
-}
newTaskId :: Text -> Either Text TaskId
newTaskId raw
    | Text.null raw || Text.any (\c -> isSpace c || c == ',') raw =
        Left "a task id is one word with no comma"
    | raw == "head" = reserved
    | Nothing <- nonNone raw = reserved
    | otherwise = Right (TaskId raw)
  where
    reserved =
        Left
            ( "the word "
                <> raw
                <> " stands for no task id in a command: name the task otherwise"
            )

{- | A list a flag or a trailer gives: names comma-separated, as POSIX
guideline 8 has it, or none ('nonNone') for no name. Each name is stripped,
then parsed; a repeat counts once. So a name @none@ is never alone in a list.
-}
parseNamesOrNone :: (Ord a) => (Text -> Either e a) -> Text -> Either e (Set a)
parseNamesOrNone parse raw = case nonNone (Text.strip raw) of
    Nothing -> Right Set.empty
    Just names -> Set.fromList <$> traverse (parse . Text.strip) (Text.splitOn "," names)

{- | One line's value, or 'Nothing' when it says there is none: its first
sentence, the text before the first @.@ or @;@, stripped and in any case, is
exactly @none@ or @nothing@. So @None.@ and @nothing; all done@ read as none,
while @none, interface@ and @None of the tests run@ do not.

A house rule, no standard: git trailers, whose syntax @Remaining:@ and
@Touches:@ follow, have no convention for none.
-}
nonNone :: Text -> Maybe Text
nonNone raw = case Text.toLower (Text.strip (Text.takeWhile (`notElem` (".;" :: String)) raw)) of
    "none" -> Nothing
    "nothing" -> Nothing
    _ -> Just raw

{- | Text a person writes and reads as one line, such as a task's title: a
character at least that is no space, and no line break. Built by
'parseNonBlank' alone.
-}
newtype NonBlank = NonBlank Text
    deriving stock (Eq, Ord, Show)

parseNonBlank :: Text -> Maybe NonBlank
parseNonBlank raw
    | Text.all isSpace raw || Text.any breaksLine raw = Nothing
    | otherwise = Just (NonBlank raw)

{- | Text the caller built so it is one non-blank line, such as a sentence the
kernel writes. A blank or broken line is a bug in that caller, so it throws.
-}
knownNonBlank :: Text -> NonBlank
knownNonBlank raw =
    fromMaybe
        (error ("not one non-blank line: " <> show raw))
        (parseNonBlank raw)

nonBlankText :: NonBlank -> Text
nonBlankText (NonBlank text) = text

-- | Unicode's mandatory line breaks (UAX #14 classes BK, CR, LF and NL).
breaksLine :: Char -> Bool
breaksLine = (`elem` ['\n', '\v', '\f', '\r', '\x85', '\x2028', '\x2029'])

-- | A GitHub repository as @gh@ names it, @OWNER/REPO@.
data Repo = Repo {owner :: Text, name :: Text}
    deriving stock (Eq, Show)

{- | @OWNER/REPO@: one slash, each side non-empty and of 'slugChar's, as
GitHub allows, so a brief prints it in a shell line unquoted.
-}
parseRepo :: Text -> Maybe Repo
parseRepo raw = case Text.splitOn "/" raw of
    [owner, name] | all part [owner, name] -> Just (Repo owner name)
    _ -> Nothing
  where
    part text = not (Text.null text) && Text.all slugChar text

repoText :: Repo -> Text
repoText repo = repo.owner <> "/" <> repo.name

{- | A pull request's URL as GitHub prints it,
@https://github.com/OWNER/REPO/pull/N@: a 'parseRepo' repo and a number
from 1, with no leading zero, so one PR has one spelling.
-}
parsePrUrl :: Text -> Maybe Url
parsePrUrl raw = Url raw <$ parsePrAddress raw

-- | A pull request as GitHub's API addresses it: its repository and number.
data PrAddress = PrAddress {repo :: Repo, number :: Natural}
    deriving stock (Eq, Show)

{- | The address a 'parsePrUrl' URL names. Nothing for any other URL: 'Url'
holds every URL a step reports, not PR URLs alone.
-}
prAddress :: Url -> Maybe PrAddress
prAddress (Url raw) = parsePrAddress raw

parsePrAddress :: Text -> Maybe PrAddress
parsePrAddress raw = case Text.splitOn "/" <$> Text.stripPrefix "https://github.com/" raw of
    Just [owner, name, "pull", number] ->
        PrAddress <$> parseRepo (owner <> "/" <> name) <*> parsePositive number
    _ -> Nothing

-- | What 'parsePrUrl' accepts, as a refusal names it.
prUrlRule :: Text
prUrlRule = "a GitHub PR URL, https://github.com/<owner>/<repo>/pull/<n>"

{- | A path a shell line prints unquoted, so it runs from any directory:
absolute, of 'slugChar's, @/@, @\@@ and @+@ only - none a shell reads as
syntax. Built by 'shellPath' alone.
-}
newtype ShellPath = ShellPath FilePath
    deriving stock (Eq, Show)

shellPath :: FilePath -> Maybe ShellPath
shellPath path
    | isAbsolute path, all pathChar path = Just (ShellPath path)
    | otherwise = Nothing
  where
    pathChar c = slugChar c || c `elem` ("/@+" :: String)

shellPathText :: ShellPath -> FilePath
shellPathText (ShellPath path) = path

-- | What 'shellPath' accepts, as a refusal names it.
shellPathRule :: String
shellPathRule = "an absolute path of ASCII letters, digits and ._/@+-"

-- | A character a shell word holds unquoted, with no meaning to the shell: ASCII letters, digits, @.@, @_@ and @-@.
slugChar :: Char -> Bool
slugChar c = isAsciiLower c || isAsciiUpper c || isDigit c || c `elem` ("._-" :: String)

{- | Text as one shell word: as it is when all 'slugChar's, else single-quoted
with each @'@ written @'\\''@ (POSIX XCU 2.2.2), so a printed line runs as it
reads. A word with a line break is @$'...'@ (XCU 2.2.4, bash), its break
written @\\n@, so the line it is printed on stays one line.
-}
shellWord :: Text -> Text
shellWord text
    | not (Text.null text), Text.all slugChar text = text
    | Text.elem '\n' text = "$'" <> Text.concatMap escaped text <> "'"
    | otherwise = "'" <> Text.replace "'" "'\\''" text <> "'"
  where
    escaped = \case
        '\\' -> "\\\\"
        '\'' -> "\\'"
        '\n' -> "\\n"
        c -> Text.singleton c

{- | What the task's engineer does to its PR. A round on a PR that already
exists leaves it open: its run skips @ready@, and the task settles kept.
-}
data Shape = OwnPr | RoundOn Url
    deriving stock (Eq, Show)

{- | What a review run reviews: a PR, or the worktree's diff from a base
ref, a branch or a sha.
-}
data ReviewTarget = ReviewsPr Url | ReviewsFrom Branch
    deriving stock (Eq, Show)

{- | The flow a run follows: one its role leads, or the review flow with what
it reviews, so a review run always has a target and no other run has one.
-}
data RunFlow = Leads LedFlow | Reviews ReviewTarget
    deriving stock (Eq, Show)

runFlowName :: RunFlow -> FlowName
runFlowName = \case
    Leads led -> ledFlow led
    Reviews _ -> ReviewFlow

{- | Who settles the task's plan: its child confirms it with its parent, or
the parent decided it already, so the child refines it but neither presents
nor confirms it.
-}
data PlanCall = ChildConfirms | ParentDecided
    deriving stock (Eq, Show, Enum, Bounded)

-- | The security-sensitive work a task's brief flags.
data Topic = CiTopic | AuthTopic | DatabaseTopic | SecretsTopic
    deriving stock (Eq, Ord, Show, Enum, Bounded)

{- | The tasks in order, ids unique, each depending on and based on earlier
tasks only, so the dependencies are acyclic by construction. Built by
'breakdown' alone.
-}
newtype Tasks = Tasks (NonEmpty Task)
    deriving stock (Eq, Show)

{- | What a @breakdown.done@ closes the plan over: the tasks @state task add@
recorded at the breakdown step, or, in a log from before that command, the
tasks the event lists itself, which fold as those tasks added in order.
-}
data BreakdownTasks = TasksAdded | TasksListed Tasks
    deriving stock (Eq, Show)

data BreakdownError
    = TaskTwice TaskId
    | -- | The task names a dependency that is not an earlier task.
      DependsLater TaskId TaskId
    | -- | The task's base names a task that is not an earlier one.
      BaseLater TaskId TaskId
    deriving stock (Eq, Show)

breakdown :: NonEmpty Task -> Either BreakdownError Tasks
breakdown tasks = Tasks tasks <$ foldM check [] tasks
  where
    check seen task =
        case ( task.id `elem` seen
             , filter (`notElem` seen) task.deps
             , filter (`notElem` seen) (toList (builtOn task.base))
             ) of
            (True, _, _) -> Left (TaskTwice task.id)
            (False, later : _, _) -> Left (DependsLater task.id later)
            (False, [], later : _) -> Left (BaseLater task.id later)
            (False, [], []) -> Right (task.id : seen)

taskList :: Tasks -> [Task]
taskList = toList . tasksInOrder

tasksInOrder :: Tasks -> NonEmpty Task
tasksInOrder (Tasks tasks) = tasks

shaText :: Sha -> Text
shaText (Sha sha) = sha

urlText :: Url -> Text
urlText (Url url) = url

branchText :: Branch -> Text
branchText (Branch branch) = branch

taskIdText :: TaskId -> Text
taskIdText (TaskId task) = task

topicText :: Topic -> Text
topicText = \case
    CiTopic -> "ci"
    AuthTopic -> "auth"
    DatabaseTopic -> "database"
    SecretsTopic -> "secrets"

-- | As a review's verdict table spells them.
judgementText :: Judgement -> Text
judgementText = \case
    Met -> "met"
    NotMet -> "not-met"
    Unverified -> "unverified"

-- | As the log spells it, lowercase snake_case; the CLI's is 'judgementText'.
judgementName :: Judgement -> Text
judgementName = \case
    Met -> "met"
    NotMet -> "not_met"
    Unverified -> "unverified"

-- | As a reviewer's hand-back and the posted review spell it, for people.
judgementLabel :: Judgement -> Text
judgementLabel = \case
    Met -> "Met"
    NotMet -> "Not met"
    Unverified -> "Unverified"

-- | As the CLI and a hand-back spell it.
areaText :: Area -> Text
areaText = \case
    Interface -> "interface"
    DataModel -> "data-model"
    Auth -> "auth"

-- | As the log spells it, lowercase snake_case; the CLI's is 'areaText'.
areaName :: Area -> Text
areaName = \case
    Interface -> "interface"
    DataModel -> "data_model"
    Auth -> "auth"

-- | As the log spells it.
planName :: PlanCall -> Text
planName = \case
    ChildConfirms -> "child_confirms"
    ParentDecided -> "parent_decided"

headData :: Sha -> Series
headData sha = "head_sha" .= shaText sha

urlData :: Url -> Series
urlData url = "url" .= urlText url

draftData :: DraftPr -> Series
draftData draft =
    urlData draft.url
        <> "base" .= branchText draft.base
        <> "branch" .= branchText draft.branch

commitData :: Commit -> Series
commitData commit = headData commit.head <> "touches" .= map areaName (Set.toList commit.touches)

picksData :: Picks -> Series
picksData picks =
    "rows" .= map (\(Label label) -> label) (Set.toList picks.rows)
        <> verdictsData picks.verdicts

-- | The verdicts under @verdicts@, each keyed by its requirement's version or its legacy text.
verdictsData :: Map VerdictKey Judgement -> Series
verdictsData verdicts = pair "verdicts" (list verdictEncoding (Map.toList verdicts))
  where
    verdictEncoding (key, judgement) =
        pairs (verdictKeyData key <> "outcome" .= judgementName judgement)

-- | A verdict key, flat: tagged @keyed@ with its requirement and version, or @legacy@ with its text.
verdictKeyData :: VerdictKey -> Series
verdictKeyData = \case
    Keyed rid (Version version) ->
        tag "keyed"
            <> "requirement" .= requirementIdText rid
            <> "version" .= version
    Legacy text -> tag "legacy" <> "text" .= text

tasksData :: Tasks -> Series
tasksData tasks = pair "tasks" (list taskEncoding (taskList tasks))

-- | No key for the tasks added, the legacy @tasks@ list for the tasks listed.
breakdownTasksData :: BreakdownTasks -> Series
breakdownTasksData = \case
    TasksAdded -> mempty
    TasksListed tasks -> tasksData tasks

taskEncoding :: Task -> Encoding
taskEncoding task =
    pairs $
        "id" .= taskIdText task.id
            <> "title" .= nonBlankText task.title
            <> "deps" .= map taskIdText task.deps
            <> baseData task.base
            <> "branch" .= branchText task.branch
            <> "fuel" .= fuelName task.fuel
            <> "qa" .= task.qa
            <> "heavy" .= task.heavy
            <> "security" .= map topicText (Set.toList task.security)
            <> shapeData task.shape
            <> planData task.plan
            <> maybe mempty (("repo" .=) . repoText) task.repo
            <> maybe mempty (("worktree" .=) . shellPathText) task.worktree
            <> flowData task.flow

-- | The default flow is omitted: @flow@ is an optional key.
flowData :: FlowName -> Series
flowData = maybe mempty ("flow" .=) . namedFlowText

planData :: PlanCall -> Series
planData plan = "plan" .= planName plan

-- | A union under @base@: @{kind: on_default}@, @{kind: on_epic, epic}@ or @{kind: on_task, task}@.
baseData :: Base -> Series
baseData = pair "base" . baseEncoding

baseEncoding :: Base -> Encoding
baseEncoding base = pairs $ case base of
    OnDefault -> tag "on_default"
    OnEpic epic -> tag "on_epic" <> "epic" .= epicNameText epic
    OnTask task -> tag "on_task" <> "task" .= taskIdText task

-- | A union under @shape@: @{kind: own_pr}@ or @{kind: round_on, pr_url}@.
shapeData :: Shape -> Series
shapeData shape = pair "shape" . pairs $ case shape of
    OwnPr -> tag "own_pr"
    RoundOn url -> tag "round_on" <> "pr_url" .= urlText url

headOf :: Object -> Parser Sha
headOf obj = Sha <$> obj .: "head_sha"

urlOf :: Object -> Parser Url
urlOf obj = Url <$> obj .: "url"

draftOf :: Object -> Parser DraftPr
draftOf obj =
    DraftPr
        <$> urlOf obj
        <*> (Branch <$> obj .: "base")
        <*> (Branch <$> obj .: "branch")

commitOf :: Object -> Parser Commit
commitOf obj =
    Commit
        <$> headOf obj
        <*> ( Set.fromList
                <$> (obj .: "touches" >>= traverse (named "area" (parseByName areaName)))
            )

picksOf :: Object -> Parser Picks
picksOf obj =
    Picks
        <$> (obj .: "rows" >>= distinct "row" . map Label)
        <*> verdictsOf obj

-- | The verdicts 'verdictsData' writes: one per key.
verdictsOf :: Object -> Parser (Map VerdictKey Judgement)
verdictsOf obj =
    obj .: "verdicts"
        >>= traverse (withObject "verdict" verdictOf)
        >>= keyed "requirement"
  where
    verdictOf verdict =
        (,)
            <$> verdictKeyOf verdict
            <*> (verdict .: "outcome" >>= named "outcome" (parseByName judgementName))

-- | The verdict key 'verdictKeyData' writes.
verdictKeyOf :: Object -> Parser VerdictKey
verdictKeyOf obj =
    obj .: "kind" >>= \case
        "keyed" ->
            Keyed
                <$> (obj .: "requirement" >>= named "requirement id" parseRequirementId)
                <*> (Version <$> obj .: "version")
        "legacy" -> Legacy <$> obj .: "text"
        other -> unknownCase "verdict key" other

-- | A requirement group as the log lists it: its ids.
requirementGroupData :: NonEmpty RequirementId -> [Text]
requirementGroupData = map requirementIdText . toList

-- | A requirement group the log lists: one id at least.
requirementGroupOf :: [Text] -> Parser (NonEmpty RequirementId)
requirementGroupOf raw =
    traverse (named "requirement id" parseRequirementId) raw
        >>= maybe (fail "a requirement group is empty") pure . NonEmpty.nonEmpty

-- | A breakdown as a legacy @breakdown.done@ lists it.
breakdownOf :: Value -> Parser Tasks
breakdownOf value = do
    tasks <- parseJSON value >>= traverse taskOf
    case NonEmpty.nonEmpty tasks of
        Nothing -> fail "a breakdown has a task at least"
        Just some -> either (fail . Text.unpack . breakdownErrorText) pure (breakdown some)
  where
    breakdownErrorText = \case
        TaskTwice (TaskId task) -> "task " <> task <> " is named twice"
        DependsLater (TaskId task) (TaskId dep) ->
            "unknown_task - task "
                <> task
                <> " depends on "
                <> dep
                <> ", which is not an earlier task"
        BaseLater (TaskId task) (TaskId base) ->
            "unknown_task - task "
                <> task
                <> " has base "
                <> base
                <> ", which is not an earlier task"

{- | A breakdown's tasks: none listed for the tasks added, else the legacy
list ('BreakdownTasks').
-}
breakdownTasksOf :: Object -> Parser BreakdownTasks
breakdownTasksOf obj = maybe TasksAdded TasksListed <$> (obj .:? "tasks" >>= traverse breakdownOf)

-- | A task as the log holds it.
taskOf :: Value -> Parser Task
taskOf = withObject "task" taskFieldsOf

{- | By name, as a field a later breakdown adds is one more line; an optional
one is omitted when absent. The id @head@ is refused: @state record task
head@ takes that word's place.
-}
taskFieldsOf :: Object -> Parser Task
taskFieldsOf obj = do
    taskId <- obj .: "id" >>= taskIdOf
    title <- obj .: "title" >>= titleOf
    deps <- map TaskId <$> obj .: "deps"
    base <- obj .: "base" >>= baseOf
    branch <- Branch <$> obj .: "branch"
    fuel <- obj .: "fuel" >>= named "fuel" parseFuel
    qa <- obj .: "qa"
    heavy <- obj .: "heavy"
    security <-
        obj .: "security"
            >>= traverse (named "topic" (parseByName topicText))
            >>= distinct "topic"
    shape <- shapeOf obj
    plan <- planOf obj
    repo <- obj .:? "repo" >>= traverse (named "repo" parseRepo)
    worktree <- obj .:? "worktree" >>= traverse worktreeOf
    flow <-
        fromMaybe defaultFlow
            <$> (obj .:? "flow" >>= traverse (named "flow" (parseByName flowText)))
    pure
        Task
            { id = taskId
            , title
            , deps
            , base
            , branch
            , fuel
            , qa
            , heavy
            , security
            , shape
            , plan
            , repo
            , worktree
            , flow
            }
  where
    taskIdOf raw
        | raw == "head" =
            fail
                ( "task id "
                    <> show raw
                    <> " is taken by state record task "
                    <> Text.unpack raw
                    <> ": name the task otherwise"
                )
        | otherwise = pure (TaskId raw)
    titleOf raw =
        maybe
            (fail ("a title is one line, not blank, not " <> show raw))
            pure
            (parseNonBlank raw)
    worktreeOf path =
        maybe
            (fail ("a worktree is " <> shellPathRule <> ", not " <> show path))
            pure
            (shellPath path)

{- | A task's base, the union by @kind@. A bare branch name, as a base once
was, is refused with the three forms: a base names no branch itself.
-}
baseOf :: Value -> Parser Base
baseOf = \case
    value@(Object _) -> tagged "base" caseOf value
    String raw -> fail ("a base is " <> forms <> ", not the bare name " <> show raw)
    _ -> fail ("a base is " <> forms)
  where
    forms = Text.unpack baseForms
    caseOf obj = \case
        "on_default" -> pure OnDefault
        "on_epic" -> obj .: "epic" >>= fmap OnEpic . named "epic name" parseEpicName
        "on_task" -> OnTask . TaskId <$> obj .: "task"
        other -> unknownCase "base" other

shapeOf :: Object -> Parser Shape
shapeOf obj =
    obj .: "shape" >>= tagged "shape" caseOf
  where
    caseOf shape = \case
        "own_pr" -> pure OwnPr
        "round_on" -> RoundOn . Url <$> shape .: "pr_url"
        other -> unknownCase "shape" other

planOf :: Object -> Parser PlanCall
planOf obj = obj .: "plan" >>= named "plan" (parseByName planName)

{- | A list read as a set, refusing a repeat: a set would keep one copy
silently, and a log naming one twice is a bug in its writer.
-}
distinct :: (Ord a) => String -> [a] -> Parser (Set a)
distinct what = fmap Map.keysSet . keyed what . map (,())

-- | Pairs read as a map, refusing a repeated key, where a map would keep the last.
keyed :: (Ord k) => String -> [(k, v)] -> Parser (Map k v)
keyed what entries
    | Map.size byKey == length entries = pure byKey
    | otherwise = fail ("repeated " <> what)
  where
    byKey = Map.fromList entries

named :: String -> (Text -> Maybe a) -> Text -> Parser a
named what parse raw = maybe (unknownCase what raw) pure (parse raw)

-- | The refusal of a word, or a union's @kind@, that names no case.
unknownCase :: String -> Text -> Parser a
unknownCase what raw = fail ("unknown " <> what <> " " <> show raw)

-- | A union's tag, RFC 8927's discriminator: the one key named @kind@.
tag :: Text -> Series
tag = ("kind" .=)

-- | The case of a union by its @kind@: each case reads the object's other keys.
tagged :: String -> (Object -> Text -> Parser a) -> Value -> Parser a
tagged what caseOf = withObject what (\obj -> obj .: "kind" >>= caseOf obj)
