{- | Whether a shell command's @state@ calls reach the run its agent is bound
to (#402). An agent's hooks fire in its spawner's directory, and so may its
shell: a child engineer's @state next@ from its parent's checkout would read
the parent's run. @state-hook route@ denies such a call, naming the fix, as it
does a subagent's @state init@ that would start a user's run ('parentlessInit')
and a @state init@ some later command follows ('initNotLast').

The command is read as a shell would only as far as is simple: simple
commands split at @&&@, @||@, @;@, @|@, @&@ and newlines, quotes and
redirections read, and a @cd <dir>@ moving the calls after it. What this
reader leaves be (a subshell, a substitution, a heredoc, an open quote, a
@cd@ to a variable) routes nothing: the call goes on.

An agent bound to no run is gated instead (#378): a lead's write waits for
its run ('gate'), so its record starts before its work does.
-}
module State.Cli.Route (
    StateCall (..),
    Target (..),
    stateCalls,
    Segment (..),
    segments,
    stateCommands,
    callsState,
    parentlessInit,
    initNotLast,
    route,
    takenOver,
    cdThen,
    Lead (..),
    leadOf,
    gate,
    Unbound (..),
    initFixes,
) where

import Control.Monad (guard)
import Data.Char (isDigit, isSpace)
import Data.List (inits, isInfixOf, tails)
import Data.List.NonEmpty (NonEmpty (..))
import Data.Maybe (fromMaybe, isJust, listToMaybe)
import Data.Text (Text)
import Data.Text qualified as Text
import State.Cli.Command (
    Command (..),
    Exit (..),
    Failure (..),
    InitArgs (..),
    Origin (..),
    RunCommand (..),
    failureText,
    initLineOf,
    parseCommand,
    pathWord,
    resumeInit,
 )
import State.FlowName (FlowName (..))
import State.Protocol.Hook (
    Agent (..),
    Caller (..),
    Claim (..),
    Gate (..),
    LeadSkill (..),
 )
import State.Protocol.Record (Recording (NeedDone), commented)
import State.Role (leads, ledBy)
import State.Run.Event (RunId, SessionId (..), runIdText)
import State.Table (Steps)
import System.FilePath ((</>))

-- | A @state@ call that reads a run: the directory it runs in, its subcommand and its text as written.
data StateCall = StateCall {dir :: FilePath, sub :: Text, written :: Text}
    deriving stock (Eq, Show)

{- | The worktree a call's directory is in: its top, and the parent of the
run it holds, if that run is a child.
-}
data Target = Target {top :: FilePath, parent :: Maybe RunId}
    deriving stock (Eq, Show)

{- | The calls of a command run in this directory that read a run, in order.
@init@, @help@, @roles@, @render@, @reviewers@, @show@, @dump@, @artifact show@, @resume@, @report@, @sql@ and argv @state@
refuses never route.
-}
stateCalls :: Steps -> FilePath -> Text -> [StateCall]
stateCalls steps cwd command =
    [ StateCall at sub written
    | (Just at, sub, parsed, written) <- stateCommands steps (Just cwd) command
    , readsOne parsed
    ]
  where
    readsOne = \case
        Init _ -> False
        -- It names its run, and takes it over wherever it runs.
        InitResume {} -> False
        Help -> False
        ListRoles -> False
        Render _ _ -> False
        RenderFuel _ -> False
        Reviewers {} -> False
        Next _ -> True
        HandbackOf {} -> True
        ConcernRaise _ -> True
        MergeSlice _ _ -> True
        Move _ -> True
        Tasks -> True
        -- It names its run and writes nothing, whatever directory it runs in.
        Dump _ -> False
        ShowArtifact _ -> False
        -- It names the gap's run, whatever directory it runs in.
        ChangeGap _ _ -> False
        HandOver _ _ -> True
        RelaySuccessor _ -> True
        RelayEnded -> True
        Wake _ -> True
        Register {} -> True
        -- It writes nothing, whatever run it reads.
        Resume _ _ -> False
        -- It opens with the run's id, so it reads another run's state safely (#432).
        OnRun ShowRun -> False
        -- It names the need's run, whatever directory it runs in, as a gap move does.
        OnRun (Record (NeedDone _ _)) -> False
        OnRun _ -> True
        -- They read every run and write nothing, whatever directory they run in.
        Report _ _ -> False
        ReportReview _ _ -> False
        Sql _ -> False

{- | Why a subagent's command is denied: a @state init@ in it starts a user's
run, which may spawn in the background and ask the user, neither of which a
subagent can (#459). Its run is a child: of its fan-out's run, or, spawned
outside one, of its caller ('FromCaller').
-}
parentlessInit :: Steps -> Text -> Maybe Text
parentlessInit steps command =
    listToMaybe
        [ denial sub written
        | (_, sub, Init args, written) <- stateCommands steps Nothing command
        , FromUser _ <- [args.origin]
        ]
  where
    denial sub written =
        failureText
            sub
            Showing
                { exit = BadInput
                , what = written <> " starts a user's run"
                , why =
                    "a subagent's run is a child: it neither asks the user nor spawns in the background"
                , shown = ""
                , fixes =
                    pure
                        "rerun it with --parent <run> from your brief, plus --task <id> under a fan-out; with no parent run, with --child"
                }

{- | Why a command is denied when a @state init@, new or @--resume@, is not
its last command: the bind hook fires only once the whole call succeeds, and
reads the run line init prints, so a command after it, listed or piped, can
leave the agent bound elsewhere. A @cd@ before it goes on. Read by its
words, not parsed: an init line a typo breaks is still told to run alone.
Its fix is the init as written, after the @cd@s before it, so it runs where
the agent aimed it.
-}
initNotLast :: Text -> Maybe Text
initNotLast command =
    listToMaybe
        [ denial segment.written (map (.written) (filter isCd before <> [segment]))
        | (before, segment : _ : _) <- zip (inits found) (tails found)
        , "state" : "init" : _ <- [segment.tokens]
        ]
  where
    found = fromMaybe [] (segments command)
    isCd segment = take 1 segment.tokens == ["cd"]
    denial written alone =
        failureText
            "init"
            ( Failure
                BadInput
                (written <> " is followed by another command")
                "a later command can fail the call or cut the run line init prints"
                ( pure
                    ( Text.intercalate " && " alone
                        `commented` (runInitAlone <> "; then follow the lines it prints")
                    )
                )
            )

-- | How a @state init@ binds its agent, as a denial's fix names it.
runInitAlone :: Text
runInitAlone = "run state init alone: it binds you only when its call succeeds"

{- | Every @state@ call of a command that parses, in order: the directory it
runs in ('Nothing': unknown, as a @cd@ this reader leaves be moved it, or
none was given), its subcommand, the command and its text as written.
-}
stateCommands ::
    Steps -> Maybe FilePath -> Text -> [(Maybe FilePath, Text, Command, Text)]
stateCommands steps cwd command = maybe [] (walk cwd) (segments command)
  where
    walk dir = \case
        [] -> []
        segment : rest -> case segment.tokens of
            ["cd", target] -> walk ((</> Text.unpack target) <$> (guard (plainDir target) *> dir)) rest
            "cd" : _ -> walk Nothing rest
            _
                | Just argv <- stateArgv segment
                , Right (sub, Right parsed) <- parseCommand steps argv ->
                    (dir, sub, parsed, segment.written) : walk dir rest
            _ -> walk dir rest
    -- A directory the shell reads as written: no home, variable or previous directory.
    plainDir target = case Text.uncons target of
        Just (first, _) -> first `notElem` ['~', '-'] && not (Text.any (== '$') target)
        Nothing -> False

-- | Whether a command calls @state@ at all, one that does not parse included.
callsState :: Text -> Bool
callsState = maybe False (any (isJust . stateArgv)) . segments

-- | A simple command's arguments to @state@, when it calls @state@.
stateArgv :: Segment -> Maybe [Text]
stateArgv segment = case segment.tokens of
    "state" : argv -> Just argv
    _ -> Nothing

{- | Why the first call aimed at another worktree than the bound run's is
denied, by the worktree each call's directory is in ('Nothing': none). A
call goes on in the bound run's worktree or a direct child run's: a parent
records its child's awaited CI, answers its question, stops its dead run
(#479) and drives its child review run there (#625). Tops are compared
whole, never as a prefix: a worktree may sit inside another. The bound run's
worktree is the one the run store places it at.
-}
route :: RunId -> FilePath -> [(StateCall, Maybe Target)] -> Maybe Text
route bound at calls =
    listToMaybe
        [ denial call ((.top) <$> target)
        | (call, target) <- calls
        , not (maybe False reaches target)
        ]
  where
    reaches target = target.top == at || target.parent == Just bound
    denial call top =
        failureText
            call.sub
            Showing
                { exit = BadInput
                , what =
                    maybe
                        (Text.pack call.dir <> " is in no git worktree")
                        (\other -> "the run at " <> Text.pack other <> " is not this agent's")
                        top
                , why =
                    "this agent is bound to run "
                        <> runIdText bound
                        <> " at "
                        <> Text.pack at
                , shown = ""
                , fixes = pure (cdThen at call.written)
                }

{- | Why a session's first call is denied once another session's
@state init@ bound its run since ('Hook.latestClaim'): the run is that
session's now, as a take-over means the old agent stopped. It names no
directory to follow the run to, so two sessions never lead one run.
Nothing for the session whose bind is the run's latest, or a run no
session bound.
-}
takenOver :: RunId -> SessionId -> Maybe Claim -> [StateCall] -> Maybe Text
takenOver bound session latest calls = do
    claim <- latest
    call <- listToMaybe calls
    guard (claim.session /= session)
    let SessionId by = claim.session
    pure
        ( failureText
            call.sub
            Showing
                { exit = BadInput
                , what =
                    "run "
                        <> runIdText bound
                        <> " was taken over by session "
                        <> by
                        <> " at seq "
                        <> Text.pack (show claim.seq)
                , why =
                    "the session that took a run over leads it, and this one stopped leading it"
                , shown = ""
                , fixes = pure "stop: make no more calls for this run, and end your turn"
                }
        )

-- | Whether an agent leads a run, and so where its @state init@ line is.
data Lead
    = NotLead
    | -- | It began a lead skill (@/engineer@): its init is the skill's.
      SkillLead LeadSkill
    | -- | A role that leads a flow, spawned: its prompt holds its init line.
      RoleLead
    | -- | The root session, started as the role that leads this flow: its init is the flow's own.
      RootLead FlowName
    deriving stock (Eq, Show)

{- | A caller by its role and the lead skill it began, if any. A spawned role
leads by 'leads', a root one by 'ledBy' (a review-lead too), whatever skill
it began; any other caller leads only by a skill.
-}
leadOf :: Caller -> Maybe LeadSkill -> Lead
leadOf caller began = case (byRole, began) of
    (Just lead, _) -> lead
    (Nothing, Just skill) -> SkillLead skill
    (Nothing, Nothing) -> NotLead
  where
    byRole = case caller of
        SpawnedAgent agent -> RoleLead <$ (leads =<< agent.role)
        Root role -> RootLead <$> (ledBy =<< role)

{- | Why an unbound agent's call is denied: a lead edits, writes, commits,
pushes, opens or merges a PR and spawns only once its run exists. Reads,
research and @state@ itself go on, as does every call of an agent that leads
nothing. A command this reader leaves be goes on: the gate is a nudge, not a
sandbox.

A skill lead in a worktree whose live run binds no session, as a session
taking a run over, is told the init that takes that run over and binds it
first, then its skill's init for a new run. A spawned lead's prompt names
its init, which resumes its run too. A root lead is told its flow's init.
-}
gate :: Lead -> Maybe RunId -> Gate -> Maybe Text
gate lead resumable call = case lead of
    NotLead -> Nothing
    SkillLead skill ->
        denial (initFixes (maybe (NewRun skill) (`LiveHere` skill) resumable))
            <$> writeOf call
    RoleLead ->
        denial (pure "run the `state init` line in your prompt, as written")
            <$> writeOf call
    RootLead flow -> denial (pure (initLineOf flow)) <$> writeOf call
  where
    denial fixes act =
        failureText
            "init"
            Showing
                { exit = BadInput
                , what = "this lead has no run, so " <> act <> " waits"
                , why = "a lead's writes go in its run's record, which `state init` starts"
                , shown = ""
                , fixes
                }

-- | What the kernel knows of a session with no run in its worktree, which names the init it takes.
data Unbound
    = -- | Its session is bound to a run whose worktree stands there: this command, run there.
      BoundAt FilePath Text
    | -- | Its session is bound to a run whose worktree is gone.
      BoundGone RunId
    | -- | A live run here binds no session; the lead skill it began, else the engineer.
      LiveHere RunId LeadSkill
    | -- | Nothing to take over; the lead skill it began, else the engineer.
      NewRun LeadSkill
    deriving stock (Eq, Show)

{- | The fix lines of a session with no run here, the likeliest first: the
command in its bound run's worktree, else the init that takes a run over, else
its lead skill's init of a new run.
-}
initFixes :: Unbound -> NonEmpty Text
initFixes = \case
    BoundAt dir command -> pure (cdThen dir command)
    -- init --resume takes the run over here, from any worktree, even one removed.
    BoundGone run -> pure (resumeInit run)
    LiveHere run skill ->
        ( resumeInit run
            -- The hook binds from the init's printed run line, which a pipe can cut.
            `commented` ( "takes run "
                            <> runIdText run
                            <> " over and binds this session; "
                            <> runInitAlone
                            <> ", and a piped or filtered init binds none"
                        )
        )
            :| [skillInit ["a new run"] skill]
    NewRun skill -> pure (skillInit [] skill)

-- | The init a lead skill's run starts with, as its skill names it, these conditions and where it runs as its comment.
skillInit :: [Text] -> LeadSkill -> Text
skillInit conditions skill = case conditions <> place of
    [] -> line
    said -> line `commented` Text.intercalate ", " said
  where
    line = initLineOf flow
    (flow, place) = case skill of
        EngineerSkill -> (EngineerFlow, [])
        TenXSkill -> (TenXFlow, ["in the run directory Intake or Resume names"])
        ArchitectSkill -> (ArchitectFlow, [])

-- | A write a run must see, as a denial names it; 'Nothing' for any other call.
writeOf :: Gate -> Maybe Text
writeOf = \case
    Edits _ -> Just "its edit"
    Writes _ -> Just "its write"
    Spawns _ _ -> Just "its spawn"
    RunsShell command ->
        listToMaybe
            [ "`" <> segment.written <> "`"
            | segment <- fromMaybe [] (segments command)
            , recorded segment.tokens
            ]

-- | A command a run records: a commit, a push, a PR opened or merged. @git -C <dir>@ is git still.
recorded :: [Text] -> Bool
recorded = \case
    "git" : "-C" : _ : rest -> recorded ("git" : rest)
    "git" : sub : _ -> sub `elem` ["commit", "push"]
    "gh" : "pr" : sub : _ -> sub `elem` ["create", "merge"]
    _ -> False

-- | A shell line that runs this command in this directory.
cdThen :: FilePath -> Text -> Text
cdThen dir command = "cd " <> pathWord dir <> " && " <> command

-- | A simple command: its text as written, and its words, quotes read and redirections dropped.
data Segment = Segment {written :: Text, tokens :: [Text]}

-- | Reading so far: the segments done, then the current one's text and words, each reversed.
data Acc = Acc {done :: [Segment], raw :: String, ws :: [String], word :: Maybe String}

-- | A command's simple commands, those with words; 'Nothing' for syntax this reader leaves be.
segments :: Text -> Maybe [Segment]
segments = fmap (reverse . (.done) . close) . scan (Acc [] "" [] Nothing) . Text.unpack

scan :: Acc -> String -> Maybe Acc
scan acc = \case
    [] -> Just acc
    '\'' : rest -> case break (== '\'') rest of
        (quoted, '\'' : after) -> scan (wrote ('\'' : quoted <> "'") (inWord quoted acc)) after
        _ -> Nothing
    '"' : rest -> doubleQuoted acc "" "" rest
    '$' : '\'' : rest -> ansiQuoted acc "" "" rest
    -- A line continuation is no character at all.
    '\\' : '\n' : rest -> scan acc rest
    '\\' : c : rest -> scan (wrote ['\\', c] (inWord [c] acc)) rest
    '`' : _ -> Nothing
    '$' : '(' : _ -> Nothing
    '(' : _ -> Nothing
    ')' : _ -> Nothing
    '<' : '<' : rest -> heredoc acc rest
    '&' : '&' : rest -> scan (close acc) rest
    '|' : '|' : rest -> scan (close acc) rest
    '&' : '>' : rest -> redirect "&>" acc rest
    c : rest
        | c `elem` ['<', '>'] -> redirect [c] (dropFd acc) rest
        | c `elem` [';', '|', '&', '\n'] -> scan (close acc) rest
        | isSpace c -> scan (wrote [c] (endWord acc)) rest
        | c == '#', Nothing <- acc.word -> scan acc (dropWhile (/= '\n') rest)
        | otherwise -> scan (wrote [c] (inWord [c] acc)) rest

{- | A here-document: its operator and delimiter stay in the written text;
its body, the lines up to the delimiter's own, is no command. A line with
another here-document, or a body with no end, is left be.
-}
heredoc :: Acc -> String -> Maybe Acc
heredoc acc input = case (delimiter, break (== '\n') afterMarker) of
    (_ : _, (line, '\n' : body))
        | not ("<<" `isInfixOf` line)
        , (_, _ : after) <- break ((== delimiter) . stripTabs) (lines body) ->
            scan
                (wrote ("<<" <> dash <> spaces <> marker) (endWord acc))
                (line <> "\n" <> unlines after)
    _ -> Nothing
  where
    -- @<<-@ strips the body's leading tabs, the delimiter's line's too.
    (dash, afterDash) = span (== '-') input
    (spaces, afterSpaces) = span (== ' ') afterDash
    (marker, afterMarker) =
        break
            (\c -> isSpace c || c `elem` [';', '|', '&', '<', '>', '(', ')'])
            afterSpaces
    delimiter = filter (`notElem` ['\'', '"', '\\']) marker
    stripTabs = if null dash then id else dropWhile (== '\t')

-- | Inside double quotes: the word's text so far and the text as written, each reversed.
doubleQuoted :: Acc -> String -> String -> String -> Maybe Acc
doubleQuoted acc value text = \case
    '"' : rest -> scan (wrote ('"' : reverse text <> "\"") (inWord (reverse value) acc)) rest
    '\\' : c : rest
        | c `elem` ['"', '\\', '$', '`'] ->
            doubleQuoted acc (c : value) (c : '\\' : text) rest
        | otherwise -> doubleQuoted acc (c : '\\' : value) (c : '\\' : text) rest
    -- A substitution may nest quotes this reader would misread.
    '`' : _ -> Nothing
    '$' : '(' : _ -> Nothing
    c : rest -> doubleQuoted acc (c : value) (c : text) rest
    [] -> Nothing

{- | Inside @$'...'@ (XCU 2.2.4): the word's text so far and the text as
written, each reversed. It reads the escapes a fix line's words carry,
@\\n@, @\\t@, @\\\\@, @\\'@ and @\\"@; any other stays as written, a
backslash and its character, as bash leaves an unknown one.
-}
ansiQuoted :: Acc -> String -> String -> String -> Maybe Acc
ansiQuoted acc value text = \case
    '\'' : rest -> scan (wrote ("$'" <> reverse text <> "'") (inWord (reverse value) acc)) rest
    '\\' : c : rest -> ansiQuoted acc (escaped c <> value) (c : '\\' : text) rest
    c : rest -> ansiQuoted acc (c : value) (c : text) rest
    [] -> Nothing
  where
    escaped = \case
        'n' -> "\n"
        't' -> "\t"
        c
            | c `elem` ['\\', '\'', '"'] -> [c]
            | otherwise -> [c, '\\']

{- | A redirection, out of the words: its operator's rest (@>>@, @>&@) and
its target word, kept in the written text. A target quoted whole, as a
fix line quotes a path, is read to its closing quote, spaces and all.
-}
redirect :: String -> Acc -> String -> Maybe Acc
redirect operator acc input = scan (wrote (operator <> more <> spaces <> target) (endWord acc)) after
  where
    (more, afterOperator) = span (`elem` ['>', '&', '|']) input
    (spaces, afterSpaces) = span (== ' ') afterOperator
    (target, after) = case afterSpaces of
        quote : rest
            | quote `elem` ['"', '\'']
            , (quoted, closing : after') <- break (== quote) rest ->
                (quote : quoted <> [closing], after')
        _ ->
            break
                (\c -> isSpace c || c `elem` [';', '|', '&', '<', '>', '(', ')'])
                afterSpaces

-- | The file descriptor a redirection names (@2>@) is no word.
dropFd :: Acc -> Acc
dropFd acc = case acc.word of
    Just fd | all isDigit fd -> acc {word = Nothing}
    _ -> endWord acc

wrote :: String -> Acc -> Acc
wrote text acc = acc {raw = reverse text <> acc.raw}

inWord :: String -> Acc -> Acc
inWord text acc = acc {word = Just (reverse text <> fromMaybe "" acc.word)}

endWord :: Acc -> Acc
endWord acc = case acc.word of
    Just w -> acc {ws = reverse w : acc.ws, word = Nothing}
    Nothing -> acc

-- | The current simple command done; one with no words is none.
close :: Acc -> Acc
close acc = Acc (segment <> acc.done) "" [] Nothing
  where
    ended = endWord acc
    segment = case reverse ended.ws of
        [] -> []
        found -> [Segment (Text.strip (Text.pack (reverse ended.raw))) (map Text.pack found)]
