{- | A gap: a flaw a run met in the flow, its prose or its tools, typed so a
report can rank it, and where its fix stands (#552's Appendix B, Gaps). A
gap is logged open; a status event moves it along 'transition', in the
gap's own run, whatever state that run is in. A closed gap stays closed: a
gap that comes back is a new gap, its evidence pointing at the old one.
-}
module State.Run.Gap (
    Gap (..),
    GapSource (..),
    gapSourceText,
    gapSourceMeaning,
    GapKind (..),
    gapKindText,
    Severity (..),
    severityText,
    severityMeaning,
    GapArea (..),
    gapAreaText,
    Evidence (..),
    GapText,
    gapTextText,
    parseGapText,
    GapDraft (..),
    draft,
    filed,
    GapLine (..),
    parseGapLine,
    gapLineText,
    gapLineRule,
    lineGap,
    GapStatus (..),
    Closure (..),
    GapMove (..),
    GapChange (..),
    Transition (..),
    transition,
    Tracked (..),
    isOpen,
    StatusCase (..),
    statusCase,
    openCase,
) where

import Control.Applicative ((<|>))
import Data.Char (isSpace)
import Data.Foldable (asum)
import Data.Maybe (fromMaybe)
import Data.Text (Text)
import Data.Text qualified as Text
import State.Artifact (Uri)
import State.Category.Flow (AgentRole)
import State.Category.Fuel (choices, parseByName)
import State.Run.Ask (OneLine, oneLineText, parseOneLine)
import State.Run.Id (EventRef)

data Gap = Gap
    { source :: GapSource
    , kind :: GapKind
    , severity :: Severity
    , area :: GapArea
    , text :: GapText
    , reporter :: AgentRole
    -- ^ The role that saw it: the run's lead, or the worker whose hand-back named it.
    , evidence :: [Evidence]
    -- ^ In the order given (POSIX Guideline 11 for a repeated option).
    }
    deriving stock (Eq, Show)

{- | Who owns the gap's fix: the agent harness, the project's code, or the
project's tooling and CI. A gap logged before sources were named is 'Harness'.
-}
data GapSource = Harness | Code | Setup
    deriving stock (Eq, Show, Enum, Bounded)

-- | A gap source as the log, the CLI and a hand-back's @Gap:@ line spell it.
gapSourceText :: GapSource -> Text
gapSourceText = \case
    Harness -> "harness"
    Code -> "code"
    Setup -> "setup"

{- | What a source means: whose fix it is. The gaps table's comment and the
agents' prose (@state render gaps@) both read it.
-}
gapSourceMeaning :: GapSource -> Text
gapSourceMeaning = \case
    Harness -> "the agent harness: its flow, prose, tools and hooks"
    Code -> "the project's own code"
    Setup -> "the project's tooling, CI and environment"

data GapKind = Kernel | Prose | Tool | Permission | Ci | Process | Other
    deriving stock (Eq, Show, Enum, Bounded)

-- | A gap kind as the log, the CLI and a hand-back's @Gap:@ line spell it.
gapKindText :: GapKind -> Text
gapKindText = \case
    Kernel -> "kernel"
    Prose -> "prose"
    Tool -> "tool"
    Permission -> "permission"
    Ci -> "ci"
    Process -> "process"
    Other -> "other"

-- | Worst first: the order @state resume@ lists open gaps in.
data Severity = Blocker | Slowdown | Papercut
    deriving stock (Eq, Ord, Show, Enum, Bounded)

severityText :: Severity -> Text
severityText = \case
    Blocker -> "blocker"
    Slowdown -> "slowdown"
    Papercut -> "papercut"

{- | When a severity fits: how much the gap hurt the run. The gaps table's
comment and the agents' prose (@state render gaps@) both read it.
-}
severityMeaning :: Severity -> Text
severityMeaning = \case
    Blocker -> "the run could not go on"
    Slowdown -> "it cost time or tokens"
    Papercut -> "an annoyance"

{- | Where the gap was met: by default the step the run was at, or a hand-back
closed; any one line, not blank, @--area@ gives.
-}
newtype GapArea = GapArea OneLine
    deriving stock (Eq, Show)

gapAreaText :: GapArea -> Text
gapAreaText (GapArea area) = oneLineText area

-- | What shows the gap: a line of any run, as an artifact's line names a file, or a URL.
data Evidence = OfEvent EventRef | OfUrl Uri
    deriving stock (Eq, Show)

-- | A gap's text: one line, not blank. Only 'parseGapText' builds one.
newtype GapText = GapText OneLine
    deriving stock (Eq, Show)

gapTextText :: GapText -> Text
gapTextText (GapText text) = oneLineText text

parseGapText :: Text -> Maybe GapText
parseGapText raw
    | Text.null (Text.strip raw) = Nothing
    | otherwise = GapText <$> parseOneLine raw

{- | A gap as @state record gap@ gives it, before the run fills in the area
it left out and the reporter.
-}
data GapDraft = GapDraft
    { source :: GapSource
    , kind :: GapKind
    , severity :: Severity
    , area :: Maybe GapArea
    , text :: GapText
    , evidence :: [Evidence]
    }
    deriving stock (Eq, Show)

{- | A bare gap's defaults (#552's Appendix B): kind other, severity slowdown,
no evidence; and source harness, as an unsourced @Gap:@ line reads.
-}
draft :: GapText -> GapDraft
draft text = GapDraft Harness Other Slowdown Nothing text []

-- | The gap a draft logs, met here by this role.
filed :: GapArea -> AgentRole -> GapDraft -> Gap
filed here reporter d =
    Gap
        { source = d.source
        , kind = d.kind
        , severity = d.severity
        , area = fromMaybe here d.area
        , text = d.text
        , reporter
        , evidence = d.evidence
        }

{- | A hand-back's @Gap: [<source>] <kind> <severity> <text>@ line, the
source 'Harness' when left out, or one whose words do not read so: never
refused, it logs the whole value with the defaults.
-}
data GapLine = WellFormed GapSource GapKind Severity GapText | Malformed GapText
    deriving stock (Eq, Show)

{- | A hand-back line that starts @Gap:@, indented or as a @- @ or @* @ list
item as agents write it; a blank value is no gap, nor is any other line.
-}
parseGapLine :: Text -> Maybe GapLine
parseGapLine line = Text.stripPrefix "Gap:" (unlisted (Text.stripStart line)) >>= parseGapValue
  where
    unlisted text =
        maybe
            text
            Text.stripStart
            (asum [Text.stripPrefix marker text | marker <- ["- ", "* "]])

{- | The value after @Gap:@: source, kind and severity, else kind and
severity with source 'Harness', else malformed. No source word is a kind
word, so the two forms never read the same line two ways.
-}
parseGapValue :: Text -> Maybe GapLine
parseGapValue raw =
    asum [sourced, unsourced] <|> (Malformed <$> parseGapText value)
  where
    value = Text.strip raw
    sourced = do
        let (sourceWord, rest) = word value
        source <- parseByName gapSourceText sourceWord
        rated source rest
    unsourced = rated Harness value
    rated source words' = do
        let (kindWord, afterKind) = word words'
            (severityWord, rest) = word afterKind
        WellFormed source
            <$> parseByName gapKindText kindWord
            <*> parseByName severityText severityWord
            <*> parseGapText (Text.strip rest)
    word = Text.break isSpace . Text.stripStart

-- | The value a @Gap:@ line holds, as 'parseGapLine' reads it back after @Gap: @.
gapLineText :: GapLine -> Text
gapLineText = \case
    WellFormed source kind severity text ->
        Text.unwords
            [ gapSourceText source
            , gapKindText kind
            , severityText severity
            , gapTextText text
            ]
    Malformed text -> gapTextText text

-- | The words a @Gap:@ line takes, as a malformed one is told.
gapLineRule :: Text
gapLineRule =
    "Gap: <source> <kind> <severity> <text>, source "
        <> choices gapSourceText
        <> ", kind "
        <> choices gapKindText
        <> ", severity "
        <> choices severityText

-- | The gap a hand-back's line logs, met at the step it closes by the worker that sent it.
lineGap :: GapArea -> AgentRole -> GapLine -> Gap
lineGap here reporter = \case
    WellFormed source kind severity text ->
        filed here reporter (GapDraft source kind severity Nothing text [])
    Malformed text -> filed here reporter (draft text)

-- | Where a gap's fix stands.
data GapStatus = Open | FixProposed Uri | Closed Closure
    deriving stock (Eq, Show)

-- | How a gap closed: fixed by a PR, or left as it is, and why.
data Closure = Fixed Uri | WontFix OneLine
    deriving stock (Eq, Show)

-- | A status event: a fix proposed in a PR, or the gap closed.
data GapMove = Propose Uri | Close Closure
    deriving stock (Eq, Show)

{- | What a later event does to a logged gap, naming it by its seq: move its
status on, or name who owns its fix.
-}
data GapChange = Moves GapMove | Sources GapSource
    deriving stock (Eq, Show)

-- | What a status event does to a gap.
data Transition
    = To GapStatus
    | -- | The PR proposed already is proposed again: a no-op.
      Again
    | -- | The gap closed already, so: every move is refused.
      Shut Closure
    deriving stock (Eq, Show)

{- | Appendix B's gap table: an open gap or one with a fix proposed takes
every move, a new PR replacing the last; a closed one takes none.
-}
transition :: GapStatus -> GapMove -> Transition
transition status move = case status of
    Closed closure -> Shut closure
    Open -> To (after move)
    FixProposed current -> case move of
        Propose pr | pr == current -> Again
        Propose _ -> To (after move)
        Close _ -> To (after move)
  where
    after = \case
        Propose pr -> FixProposed pr
        Close closure -> Closed closure

-- | A gap the run logged, and where its fix stands.
data Tracked = Tracked {gap :: Gap, status :: GapStatus}
    deriving stock (Eq, Show)

-- | Open, or a fix proposed and not yet merged: still a gap.
isOpen :: GapStatus -> Bool
isOpen = openCase . statusCase

-- | A status by its case alone, its PR and reason dropped, as a gap's row spells it.
data StatusCase = OpenCase | FixProposedCase | FixedCase | WontFixCase
    deriving stock (Eq, Show, Enum, Bounded)

statusCase :: GapStatus -> StatusCase
statusCase = \case
    Open -> OpenCase
    FixProposed _ -> FixProposedCase
    Closed (Fixed _) -> FixedCase
    Closed (WontFix _) -> WontFixCase

{- | Whether gaps of this case are open: the one open-gap rule, which
'isOpen', resume's open gaps and the runs report's count share.
-}
openCase :: StatusCase -> Bool
openCase = \case
    OpenCase -> True
    FixProposedCase -> True
    FixedCase -> False
    WontFixCase -> False
