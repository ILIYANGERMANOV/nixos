{- | The blocks the skills paste rather than restate (#360, "Rendered and
checked in"): each is whole lines ending in a newline, so a test can hold a
file region equal to it. Each reads the knowledge it shows from the one place
that owns it - the graph, the step table, 'fullReview', 'authority' - so the skill
text cannot drift from what the kernel does.
-}
module State.Cli.Render (
    states,
    fuel,
    workCaps,
    kinds,
    stopRule,
    touchesRule,
    planWrong,
    hooksRule,
    handbackRule,
    gaps,
) where

import Data.Char (toUpper)
import Data.List (nub, sortOn)
import Data.Map.Strict qualified as Map
import Data.Set qualified as Set
import Data.Text (Text)
import Data.Text qualified as Text
import Numeric.Natural (Natural)
import State.Category.Flow (Name, namedState)
import State.Category.Fuel (
    Fuel (..),
    PerFuel,
    SkipWhen (..),
    atFuel,
    fullReview,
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
import State.Protocol.Advice (missedHandback, missedStepSpawn)
import State.Protocol.Handback (
    TokenWord (NeedsDecisionWord),
    areaNames,
    tokenWordText,
    tokenWords,
 )
import State.Requirement qualified as Requirement
import State.Role (FlowName (..), RoleDef (..), Rung (..), role, roleText)
import State.Run.Ask (Cond (..), Kind, Rule (..), authority, kindName)
import State.Run.Codec (areaText)
import State.Run.Gap (Severity, gapLineRule, severityMeaning, severityText)
import State.Run.Work qualified as Work
import State.Run.Work.Reviewer qualified as Reviewer
import State.Run.Work.Slice qualified as Slice
import State.Run.Work.Task qualified as Task
import State.Show (tshow)
import State.Step.Build (Sing (Refactor))
import State.Step.Catalog (AnyStep (..), shownEdges, stepNamed)
import State.Step.Gather (Sing (Research))
import State.Step.Review (Sing (PickRows))
import State.Table (Row (runner), Runner (..), Steps, row)

{- | The flow's states in the term's order: who runs each, and where each of
its outcomes goes. An optional block's skip is a state of its own, the
lead's: 'fuel' says when a level takes its @skip@.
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

{- | The engineer's rows of the Fuel table: the meters a level caps
differently, the steps it lets the agent skip, read off the flow's graph,
which carries its term's budgets, and 'fullReview', with each level's depth prose
after it. A meter is a row by its name, in the flow's order, a choice's
actions in the order the term declares them. One
capped alike at every level is no row. A step the flow draws as optional
('State.Flow.Combinator.skippable') is skippable by its block's name.
The work graph's caps ('workCaps') follow the meters.
-}
fuel :: [(Name, PerFuel SkipWhen)] -> OpenGraph -> Text
fuel skips g =
    rows $
        [ someMeterName cap.meter
            : map (\level -> meterCell cap.meter level (atFuel level cap.limit)) levels
        | (_, cap) <- sortOn (uncurry shownOrder) (Map.toList g.caps)
        , varies cap.limit
        ]
            <> [ name : map (\level -> "up to " <> tshow (atFuel level limit)) levels
               | (name, limit) <- workCaps
               , varies limit
               ]
            <> [ "Requirement groups"
                    : map (groupsCell . (`atFuel` Requirement.requirementGroups)) levels
               ]
            <> [ "Skippable when trivial" : map skippable levels
               , "Refactor"
                    : map
                        (\level -> refactor (skipAt level (stepName Refactor)) <> refactorDepth level)
                        levels
               , "Full review of a fix to" : map (areasText . fullReview) levels
               ]
  where
    levels = [minBound .. maxBound]
    varies :: (Eq a) => PerFuel a -> Bool
    varies limit = nub (map (`atFuel` limit) levels) /= [atFuel Low limit]
    optSteps :: [(StateName, PerFuel SkipWhen)]
    optSteps = nub [(namedState name, when) | (name, when) <- skips]
    skippable level = case [ "`" <> stateNameText name <> "`"
                           | (name, when) <- optSteps
                           , atFuel level when == Skippable
                           ] of
        [] -> "none"
        names -> Text.intercalate ", " names
    skipAt level step = maybe Never (atFuel level) (lookup step optSteps)
    refactor = \case
        Never -> "always"
        AtOrBelow most -> "above about " <> tshow most <> " changed lines"
        Skippable -> "unless trivial"
    areasText areas =
        Text.intercalate
            ", "
            [ Text.replace "-" " " (areaText area)
            | area <- [minBound .. maxBound]
            , Set.member area areas
            ]

{- | Every work kind's caps per Fuel, named as the Fuel table's rows: the
engineer's slices, a review's reviewers, then the 10x's tasks. One alike at
every level is no row.
-}
workCaps :: [(Text, PerFuel Natural)]
workCaps =
    Work.spanCaps Slice.kind <> Work.spanCaps Reviewer.kind <> Work.caps Task.kind

-- | How many requirement groups a review draws at a level: Max's no cap is all.
groupsCell :: Limit -> Text
groupsCell = \case
    UpTo most -> "up to " <> tshow most
    PerGroup -> "all"

{- | A meter's cell: what the level allows, and for researchers and
re-reviews how deep each goes.
-}
meterCell :: SomeMeter -> Fuel -> Limit -> Text
meterCell meter level limit
    | meter == SomeMeter Research = researchers limit <> researchDepth level
    | meter == SomeMeter PickRows = upTo limit <> reReviewDepth level
    | otherwise = upTo limit
  where
    researchers = \case
        UpTo 1 -> "1 for all"
        other -> upTo other
    upTo = \case
        UpTo most -> "up to " <> tshow most
        PerGroup -> "one per group"

-- | How far each researcher goes, beyond how many run.
researchDepth :: Fuel -> Text
researchDepth = \case
    Low -> ", 8 calls, notes past the hand-back limit"
    Balanced -> ", 15 calls, notes"
    Max -> ", 30 calls, notes, top 5 facts re-checked"

-- | How deep a refactor goes, beyond whether it runs.
refactorDepth :: Fuel -> Text
refactorDepth = \case
    Low -> ", quick: items 1-3, no `tests.md`"
    Balanced -> ""
    Max -> ""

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
    -- A lead's and the orchestrator's column is headed by the role on that rung.
    rungText = \case
        Worker -> "worker"
        Lead -> roleText (role EngineerFlow).name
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
spawn and hand-back rules are the advice's own ('missedStepSpawn',
'missedHandback'), wrapped as Markdown.
-}
hooksRule :: Text
hooksRule =
    Text.unlines . wrap 76 . Text.words $
        "**Hooks are best effort.** "
            <> capitalised (missedStepSpawn code)
            <> ". A worker's hand-back line lands in its own transcript, so the hooks may miss it. "
            <> capitalised (missedHandback code "<role>")
            <> "."
  where
    code command = "`" <> command <> "`"
    capitalised text = case Text.uncons text of
        Just (first, rest) -> Text.cons (toUpper first) rest
        Nothing -> text

{- | The @Gap:@ line every agent hands back, as a malformed one is told
('gapLineRule'), then when each severity fits.
-}
gaps :: Text
gaps =
    Text.unlines $
        ["`" <> gapLineRule <> "`", ""]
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

line :: [Text] -> Text
line cells = "| " <> Text.intercalate " | " cells <> " |"
