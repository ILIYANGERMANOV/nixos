{- | What makes an advice hard for a small model to act on, found in the
text @state next@ prints: a placeholder the kernel could have filled, a
terse placeholder or a code, an event named outside the command that
records it, a line that reads as a refusal, a first line that names a wait
with no words on what to do, a hook's fallback twice, a line holding more
than one fact. No allowlist: a golden or a
generated run that breaks a rule fails.
-}
module State.Protocol.AdviceLint (
    Violation (..),
    Problem (..),
    lint,
    lintFree,
    firstLineProblems,
) where

import Data.Char (isAsciiLower, isAsciiUpper, isDigit, isSpace)
import Data.Maybe (isNothing)
import Data.Set (Set)
import Data.Set qualified as Set
import Data.Text (Text)
import Data.Text qualified as Text
import State.Category.Flow (unqualify)
import State.Protocol.Advice (Action, Advice (..), copiedAsWritten)
import State.Protocol.Record (Recordable (..), recordables)
import State.Run.Event (Start)
import State.Run.Fold (RunState (..))
import Test.Hspec (Expectation, shouldBe)

-- | A line of the advice and what is wrong with it.
data Violation = Violation {line :: Text, problem :: Problem}
    deriving stock (Eq, Show)

data Problem
    = -- | A placeholder no agent supplies: the kernel knows its value, or should name it in words.
      Unfilled Text
    | -- | A one-letter placeholder, @<w>@: a word says what goes there.
      Terse Text
    | -- | A worker named by its span, @span 7@: the kernel's id, not the reader's.
      SpanCode
    | -- | An event, @plan.done@, named outside the @state record@ command that records it.
      BareEvent Text
    | -- | An unindented @fix:@ line, which reads as a refusal ('analyze.py' counts it as one).
      UnindentedFix
    | -- | A first line whose first word is not an all-capitals token, @SPAWN@ or @AWAIT@.
      NoToken
    | -- | A first line naming a wait or a child, not taken as written, with no @ - @ words on what to do.
      NoTail
    | -- | A second @if a hook missed:@ line: the fallback is said once per block.
      FallbackAgain
    | -- | An indented line over 'factWidth' characters, the fallback aside: more than one fact.
      LongFact Int
    deriving stock (Eq, Show)

{- | The lines of the advice printed for this run that break a rule, each
with its problem. The advice's action decides whether its first line owes a
words tail.
-}
lint :: RunState -> Advice -> Text -> [Violation]
lint run advice text = case Text.lines text of
    [] -> []
    first : rest ->
        [ Violation first problem
        | problem <- firstLineProblems run.start advice.action first
        ]
            <> [ Violation line problem
               | line <- first : rest
               , problem <- lineProblems run line
               ]
            <> [Violation line FallbackAgain | line <- drop 1 (filter isFallback rest)]

-- | The run's printed advice breaks no rule.
lintFree :: RunState -> Advice -> Text -> Expectation
lintFree run advice text = lint run advice text `shouldBe` []

{- | What is wrong with the advice's first line: its token, and, where the
kernel's 'copiedAsWritten' says the agent does not take it as written, its
words tail. No list of tokens: one the kernel adds is held to the same rule.
-}
firstLineProblems :: Start -> Action -> Text -> [Problem]
firstLineProblems start action line =
    [NoToken | not (isToken (Text.takeWhile (not . isSpace) line))]
        <> [NoTail | not (copiedAsWritten start action), not (" - " `Text.isInfixOf` line)]
  where
    isToken word = not (Text.null word) && Text.all (\c -> isAsciiUpper c || c == '_') word

lineProblems :: RunState -> Text -> [Problem]
lineProblems run line =
    [ Terse p | p <- found, Text.length p == 1, isNothing (Text.find (== '|') p)
    ]
        <> [Unfilled p | p <- found, Text.length p > 1, not (supplied run p)]
        <> [SpanCode | spanCode line]
        <> [BareEvent e | e <- bareEvents line]
        <> [UnindentedFix | "fix: " `Text.isPrefixOf` line]
        <> [ LongFact width
           | " " `Text.isPrefixOf` line
           , not (isFallback line)
           , let width = Text.length (Text.strip line)
           , width > factWidth
           ]
  where
    found = placeholders line

-- | The line a block names what to do when a hook missed its spawn or hand-back.
isFallback :: Text -> Bool
isFallback = Text.isPrefixOf "if a hook missed:" . Text.stripStart

{- | The widest indented line, in characters: one fact fits it. A named
proxy for one fact per line, as no standard sets a number. The fallback
line, naming two filled commands, is exempt.
-}
factWidth :: Int
factWidth = 160

{- | Whether the agent supplies this placeholder: the kernel cannot know it
yet. A PR's url, base and branch are the agent's until the run records its
draft; the Fuel until it is given. The list is this test's own, never the
kernel's 'State.Protocol.Advice.known': a slot the kernel forgets to fill
fails here.
-}
supplied :: RunState -> Text -> Bool
supplied run p =
    Set.member p agentSupplied
        || (isNothing run.drafted && p `elem` ["pr-url", "base", "branch"])
        || (isNothing run.fuel && p == "fuel")

-- | What only the agent knows: its words, the ids it picks, what its work wrote.
agentSupplied :: Set Text
agentSupplied =
    Set.fromList
        [ "why"
        , "answer"
        , "cost"
        , "brief"
        , "text"
        , "question"
        , "title"
        , "id"
        , "sha"
        , "head sha"
        , "seq"
        , "path"
        , "check"
        , "correction"
        , "label"
        , "kind"
        , "level"
        , "topic"
        , "finding"
        , "task"
        , "number"
        , "event-id"
        , "run:seq"
        , "step"
        , "role"
        , "where the work stands"
        , "the next step"
        , -- A ticket's url, and a task's PR its child opened.
          "url"
        , "docs-only|code|sensitive"
        , "harness|code|setup"
        , "met|not-met|unverified"
        , "finding-id"
        , "concern-id"
        , "decision"
        , -- A decision's parts, as `kept:<severity>:<category>` and `dropped:<reason>`.
          "severity"
        , "category"
        , "reason"
        , "Design|Scope"
        ]

-- | The text inside each @<...>@ of the line: letters, digits and @|:- @, nothing nested.
placeholders :: Text -> [Text]
placeholders line = case Text.breakOn "<" line of
    (_, "") -> []
    (_, rest) ->
        let (inside, after) = Text.span placeholderChar (Text.drop 1 rest)
         in case Text.uncons after of
                Just ('>', more) | not (Text.null inside) -> inside : placeholders more
                _ -> placeholders after
  where
    placeholderChar c =
        isAsciiLower c || isAsciiUpper c || isDigit c || c `elem` ("|:- " :: String)

-- | @span@ then a number: how the kernel once named a worker.
spanCode :: Text -> Bool
spanCode line =
    any
        (maybe False (isDigit . fst) . Text.uncons . Text.drop 5 . snd)
        (Text.breakOnAll "span " line)

{- | Each event a recordable names, @plan.done@ or scoped
@gather/research.spawned@, that does not follow @state record@.
-}
bareEvents :: Text -> [Text]
bareEvents line =
    [ word
    | (twoBack, oneBack, word) <- zip3 ("" : "" : ws) ("" : ws) ws
    , isEvent word
    , (twoBack, oneBack) /= ("state", "record")
    ]
  where
    ws = Text.words (Text.map (\c -> if eventChar c then c else ' ') line)
    eventChar c = isAsciiLower c || isDigit c || c `elem` ("_/." :: String)

-- | A step's outcome as @state record@ takes it, its scope aside.
isEvent :: Text -> Bool
isEvent word =
    "." `Text.isInfixOf` name && Set.member name eventNames
  where
    name = snd (unqualify (Text.dropWhileEnd (== '.') word))

eventNames :: Set Text
eventNames = Set.fromList (map (.name) recordables)
