{- | The blocks the skills paste rather than restate (#360, "Rendered and
checked in"): each is whole lines ending in a newline, so a test can hold a
file region equal to it. Each reads the knowledge it shows from the one place
that owns it - the graph, the step table, 'fullReview', 'authority' - so the skill
text cannot drift from what the kernel does.
-}
module State.Cli.Render (
    states,
    FuelRole (..),
    fuelRoles,
    fuelRoleName,
    FuelRow (..),
    fuel,
    fuelRows,
    workCaps,
    table,
    kinds,
    stopRule,
    touchesRule,
    planWrong,
    hooksRule,
    handbackRule,
    gaps,
) where

import Data.Char (toUpper)
import Data.Foldable (toList)
import Data.List (nub, sortOn)
import Data.Map.Strict qualified as Map
import Data.Set qualified as Set
import Data.Text (Text)
import Data.Text qualified as Text
import Numeric.Natural (Natural)
import State.Category.Flow (Name, namedState)
import State.Category.Fuel (
    Fuel (..),
    PerFuel (..),
    SkipWhen (..),
    atFuel,
    byLevel,
    fuelLabel,
    fullReview,
    largeFixWidens,
 )
import State.Category.Graph (
    Cap (..),
    Edge (..),
    GroupAt (..),
    Node (..),
    OpenGraph (..),
    Place (..),
    eventLabel,
    placeName,
    places,
    shownOrder,
 )
import State.Category.Meter (Limit (..), SomeMeter (..), someMeterName)
import State.Category.Step (
    SomeStep (..),
    StateName,
    StepSet (stepName),
    stateNameText,
 )
import State.Protocol.Advice (missedStepHook)
import State.Protocol.Handback (
    TokenWord (NeedsDecisionWord),
    areaNames,
    tokenWordText,
    tokenWords,
 )
import State.Requirement qualified as Requirement
import State.Review.Log qualified as ReviewLog
import State.Review.Seed (reviewAgents)
import State.Role (
    FlowName (..),
    RoleDef (..),
    Rung (Orchestrator, ReviewLead, User, Worker),
    SomeFlow (..),
    graphOf,
    role,
    roleText,
 )
import State.Role qualified as Role
import State.Run.Ask (Cond (..), Kind, Rule (..), authority, kindName)
import State.Run.Codec (areaText)
import State.Run.Gap (
    GapSource,
    Severity,
    gapLineRule,
    gapSourceMeaning,
    gapSourceText,
    severityMeaning,
    severityText,
 )
import State.Run.Work qualified as Work
import State.Run.Work.Reviewer qualified as Reviewer
import State.Run.Work.Slice qualified as Slice
import State.Run.Work.Task qualified as Task
import State.Show (tshow)
import State.Step.Build (Sing (Refactor))
import State.Step.Catalog (AnyStep (..), shownEdges, stepNamed, termSkips)
import State.Step.Gather (Sing (DeriskResearch, Research))
import State.Step.Review (Sing (PickRows), skillDryRun)
import State.Table (Row (runner), Runner (..), Steps, row)

{- | The flow's states in the term's order: who runs each, and where each of
its outcomes goes. An optional block's skip is a state of its own, the
lead's: the lead's 'fuel' rows say when a level takes its @skip@.
-}
states :: OpenGraph -> Steps -> Text
states g steps =
    table
        ["State", "Run by", "Arrows out"]
        [ [stateNameText (placeName place), runBy place, arrowsOut place]
        | place <- Set.toList (places g)
        ]
  where
    {- A group's fork fans out and its await waits for the children; a pure
    join passes at once; any other unnamed state, a pick or a skip, is the lead's own.
    -}
    runBy place = case (stepNamed place.name, Map.lookup place g.groupStates) of
        _ | Map.member place g.joins -> "join"
        (Just (AnyStep _ (SomeStep s)), _) -> case (row steps s).runner of
            Agent agent _ -> roleText agent
            Inline -> "you"
        (Nothing, Just (Forking _)) -> "fan-out"
        (Nothing, Just (Awaiting _)) -> "await"
        (Nothing, Nothing) -> "you"
    arrowsOut place =
        Text.intercalate
            "; "
            [ eventLabel place event <> ": " <> target edge.to
            | (event, edge) <- shownEdges g place
            ]
    target = \case
        At place -> stateNameText (placeName place)
        Out -> "end"
        Exit -> "exit"

{- | Whose Fuel rows a block holds: a lead's, by the flow it leads, or a
worker's that reads how deep it goes. A lead's rows say how many and
whether; a worker's say how deep, so each fact shows once. A reviewer
reads none.
-}
data FuelRole = Lead FlowName | Researcher | Refactorer
    deriving stock (Eq, Show)

-- | Every role that reads Fuel rows, in the order @--role@ offers them.
fuelRoles :: [FuelRole]
fuelRoles = map Lead [minBound .. maxBound] <> [Researcher, Refactorer]

-- | As @--role@ takes it: a lead by its role's name, so no name is spelled twice.
fuelRoleName :: FuelRole -> Text
fuelRoleName = \case
    Lead flow -> roleText (role flow).name
    Researcher -> "researcher"
    Refactorer -> "refactorer"

-- | A row of a role's Fuel table: its name, then what each level allows.
data FuelRow = FuelRow {name :: Text, cells :: PerFuel Text}
    deriving stock (Eq, Show)

-- | The role's Fuel rows under the table's header, as its skill pastes them.
fuel :: FuelRole -> Text
fuel fuelRole =
    table
        ("Step" : map fuelLabel [minBound .. maxBound])
        [r.name : toList r.cells | r <- fuelRows fuelRole]

{- | The rows a role reads, each from the one place that owns it. A lead
reads its flow's meters, its skips, then the caps of the work it spawns.
-}
fuelRows :: FuelRole -> [FuelRow]
fuelRows = \case
    Lead flow -> meterRows (graphOf flow) <> skipRows (flowSkips flow) <> spawnRows flow
    Researcher -> [FuelRow "Research depth" (byLevel researchDepth)]
    Refactorer -> [FuelRow "Refactor depth" (byLevel refactorDepth)]

{- | The meters a level caps differently, read off the flow's graph, which
carries its term's budgets: a meter is a row by its name, in the flow's
order, a choice's actions in the order the term declares them. One capped
alike at every level is no row.
-}
meterRows :: OpenGraph -> [FuelRow]
meterRows g =
    [ FuelRow
        (someMeterName cap.meter)
        (byLevel (\level -> meterCell cap.meter level (atFuel level cap.limit)))
    | (_, cap) <- sortOn (uncurry shownOrder) (Map.toList g.caps)
    , varies cap.limit
    ]

{- | The steps a level lets the lead skip, by its block's name: a step the
flow draws as optional ('State.Flow.Combinator.skippable'). A flow with no
optional step has no row, and only a flow with a refactor says when it runs.
-}
skipRows :: [(Name, PerFuel SkipWhen)] -> [FuelRow]
skipRows skips = case optSteps of
    [] -> []
    _ ->
        FuelRow "Skippable when trivial" (byLevel skippable)
            : [ FuelRow "Refactor" (fmap refactor when)
              | Just when <- [lookup (stepName Refactor) optSteps]
              ]
  where
    optSteps :: [(StateName, PerFuel SkipWhen)]
    optSteps = nub [(namedState name, when) | (name, when) <- skips]
    skippable level = case [ "`" <> stateNameText name <> "`"
                           | (name, when) <- optSteps
                           , atFuel level when == Skippable
                           ] of
        [] -> "none"
        names -> Text.intercalate ", " names
    refactor = \case
        Never -> "always"
        AtOrBelow most -> "above about " <> tshow most <> " changed lines"
        Skippable -> "unless trivial"

-- | The rows of the work a lead spawns and reviews itself, past its flow's meters.
spawnRows :: FlowName -> [FuelRow]
spawnRows = \case
    EngineerFlow ->
        [FuelRow "Skill dry run" skillDryRun]
            <> capRows (Work.spanCaps Slice.kind)
            <> [fullReviewRow]
    TenXFlow -> []
    ArchitectFlow -> []
    ReviewFlow ->
        capRows (Work.spanCaps Reviewer.kind)
            <> [ FuelRow
                    "Files per shard"
                    (byLevel (const ("up to " <> tshow ReviewLog.maxShardFiles)))
               , FuelRow "Requirement groups" groupsCells
               , FuelRow "Review agents" reviewAgents
               , fullReviewRow
               , FuelRow "Large fix widens on" largeFixWidens
               ]
  where
    fullReviewRow = FuelRow "Full review of a fix to" (byLevel (areasText . fullReview))
    areasText areas =
        Text.intercalate
            ", "
            [ Text.replace "-" " " (areaText area)
            | area <- [minBound .. maxBound]
            , Set.member area areas
            ]

-- | A work kind's caps, each a row: one alike at every level too, such as its nodes in flight.
capRows :: [Work.Cap] -> [FuelRow]
capRows caps = [FuelRow cap.name (fmap (capCell cap.bounds) cap.limit) | cap <- caps]

-- | A cap's cell: @up to 3@, or a node's workers in all, @4 attempts (1 + 3 respawns)@.
capCell :: Work.Bounds -> Natural -> Text
capCell bounds limit = case bounds of
    Work.UpTo -> "up to " <> tshow limit
    Work.Attempts ->
        tshow limit <> " attempts (1 + " <> tshow (toInteger limit - 1) <> " respawns)"

-- | The optional blocks of the flow, with the levels that skip each.
flowSkips :: FlowName -> [(Name, PerFuel SkipWhen)]
flowSkips flowName = case (role flowName).flow of
    SomeFlow flow -> termSkips flow

-- | Whether a level differs from another: a value alike at every level is no Fuel step.
varies :: (Eq a) => PerFuel a -> Bool
varies values = length (nub (toList values)) > 1

{- | Every work kind's caps per Fuel, each named as its row: the engineer's
slices, a review's reviewers, then the 10x's tasks.
-}
workCaps :: [Work.Cap]
workCaps =
    Work.spanCaps Slice.kind <> Work.spanCaps Reviewer.kind <> Work.caps Task.kind

{- | How many requirement groups a review draws at each level, in words for
any count: 'Requirement.requirementGroups' is the rule.
-}
groupsCells :: PerFuel Text
groupsCells =
    PerFuel
        { low = "up to " <> tshow Requirement.lowCeiling
        , balanced = perSize <> ", at most " <> tshow Requirement.balancedCeiling
        , max = perSize
        }
  where
    perSize = "1 per " <> tshow Requirement.groupSize <> " requirements"

{- | A meter's cell: what the level allows, and for re-reviews what each
fixes. How deep a researcher goes is the researcher's own row.
-}
meterCell :: SomeMeter -> Fuel -> Limit -> Text
meterCell meter level limit
    | meter == SomeMeter Research = researchers limit
    | meter == SomeMeter DeriskResearch = deriskResearchers limit
    | meter == SomeMeter PickRows = upTo limit <> reReviewDepth level
    | otherwise = upTo limit
  where
    researchers = \case
        UpTo 1 -> "1 for all"
        other -> upTo other
    -- Derisk spawns its skeptic first; its per-group cap is half the
    -- gathering's ('State.Flow.Block.derisk'), which the kernel cannot count.
    deriskResearchers = \case
        UpTo 1 -> "the skeptic alone"
        PerGroup -> "half the open groups"
        other -> upTo other
    upTo = \case
        UpTo most -> "up to " <> tshow most
        PerGroup -> "one per group"

-- | How far each researcher goes, in every flow; how many run is its lead's Researchers row.
researchDepth :: Fuel -> Text
researchDepth = \case
    Low -> "8 calls, notes past the hand-back limit"
    Balanced -> "15 calls, notes"
    Max -> "30 calls, notes, top 5 facts re-checked"

-- | How deep a refactor goes; whether it runs is its lead's Refactor row.
refactorDepth :: Fuel -> Text
refactorDepth = \case
    Low -> "quick: items 1-3, no `tests.md`"
    Balanced -> "full"
    Max -> "full"

-- | What a re-review fixes, beyond how many run.
reReviewDepth :: Fuel -> Text
reReviewDepth = \case
    Low -> ", blockers and Not met fixed only"
    Balanced -> ""
    Max -> ""

-- | Who answers each kind of question: 'authority', row for row.
kinds :: Text
kinds =
    table
        ("Kind" : map rungText rungs)
        [ kindName kind : map (ruleText . (`authority` kind)) rungs
        | kind <- [minBound .. maxBound :: Kind]
        ]
  where
    rungs = [minBound .. maxBound]
    ruleText = \case
        Answers -> "answers"
        AnswersIf cond -> "answers if " <> condText cond
        Forwards -> "forwards"
        NeverAsked -> "never asked"
    -- A lead's, the review-lead's and the orchestrator's column is headed by the role on that rung.
    rungText = \case
        Worker -> "worker"
        Role.Lead -> roleText (role EngineerFlow).name
        ReviewLead -> roleText (role ReviewFlow).name
        Orchestrator -> roleText (role TenXFlow).name
        User -> "user"
    condText = \case
        RuleTest -> "it passes the rule test"
        FitsBreakdown -> "the task plan fits the confirmed breakdown"
        ObviousOrAnswered -> "the user already answered it, or it is obvious"
        OneRetry -> "no retry was spent on it yet"

-- | The paragraph every implementer, refactorer and fixer brief carries.
stopRule :: Text
stopRule =
    Text.unlines
        [ "> A question that blocks your work and that the repo, this brief and the plan"
        , "> do not settle, or choosing differently from a decision the plan states:"
        , "> stop at once. Commit and push the work you have, if any, as a"
        , "> normal commit with no WIP marker and `Remaining: <what is left>` in its"
        , "> body and as a line of your hand-back, plus `(does not build yet)` when"
        , "> it does not build."
        , "> Start your hand-back with `"
            <> needsDecision
            <> " <question>`, then that commit, what"
        , "> you tried and the evidence paths. Spawn no researcher."
        ]

needsDecision :: Text
needsDecision = tokenWordText NeedsDecisionWord

-- | The line a fixer brief carries after 'stopRule': the hand-back refuses any other @Touches:@ name.
touchesRule :: Text
touchesRule =
    Text.unlines
        [ "> End your hand-back with a `Touches:` line, what your fix changed, bare"
        , "> names only, comma-separated: " <> areaNames <> "."
        ]

-- | The line a review-lead brief carries instead of 'stopRule'.
planWrong :: Text
planWrong =
    Text.unlines
        [ "> The plan is wrong when a finding shows a wrong approach, a requirement that"
        , "> cannot be met, scope the plan does not hold, or a data-model or auth"
        , "> redesign. Do not stop early: finish the review, then make"
        , "> `"
            <> needsDecision
            <> " plan wrong: <finding>` the first line of your return, before"
        , "> the usual report. Every other finding, security included, goes in the table"
        , "> as usual."
        ]

{- | The paragraph each lead skill carries on what the hooks may miss: its
spawn and hand-back rules are the advice's own ('missedStepHook'), wrapped
as Markdown.
-}
hooksRule :: Text
hooksRule =
    Text.unlines . wrap 76 . Text.words $
        "**Hooks are best effort.** A worker's hand-back line lands in its own transcript, so the hooks may miss it. "
            <> capitalised (missedStepHook code)
            <> "."
  where
    code command = "`" <> command <> "`"
    capitalised text = case Text.uncons text of
        Just (first, rest) -> Text.cons (toUpper first) rest
        Nothing -> text

{- | The @Gap:@ line every agent hands back, as a malformed one is told
('gapLineRule'), then whose fix each source names and when each severity fits.
-}
gaps :: Text
gaps =
    Text.unlines $
        ["`" <> gapLineRule <> "`", ""]
            <> [ "- `" <> gapSourceText s <> "`: " <> gapSourceMeaning s <> "."
               | s <- [minBound .. maxBound :: GapSource]
               ]
            <> [""]
            <> [ "- `" <> severityText s <> "`: " <> severityMeaning s <> "."
               | s <- [minBound .. maxBound :: Severity]
               ]

-- | Words into lines of at most this many characters, greedily; a longer word stands alone.
wrap :: Int -> [Text] -> [Text]
wrap width = go
  where
    go = \case
        [] -> []
        word : rest -> fill word rest
    fill current = \case
        word : rest
            | Text.length current + 1 + Text.length word <= width ->
                fill (current <> " " <> word) rest
        rest -> current : go rest

{- | The line every step runner's brief carries: a hand-back whose line 1
opens with no token goes unrecorded where the run needs one (#439).
-}
handbackRule :: Text
handbackRule =
    Text.unlines
        [ "> Line 1 of your hand-back opens with one token, its payload on the same line,"
        , "> one of: "
            <> Text.intercalate ", " ["`" <> word <> "`" | word <- tokenWords]
            <> "."
        ]

-- | A Markdown table: the header, its rule, then a line per row.
table :: [Text] -> [[Text]] -> Text
table header body =
    Text.unlines
        [line header, "|" <> Text.intercalate "|" (map (const "---") header) <> "|"]
        <> rows body

rows :: [[Text]] -> Text
rows = Text.unlines . map line

-- | A row: a cell's own pipe is escaped, so it cannot split the cell (GFM).
line :: [Text] -> Text
line cells = "| " <> Text.intercalate " | " (map (Text.replace "|" "\\|") cells) <> " |"
