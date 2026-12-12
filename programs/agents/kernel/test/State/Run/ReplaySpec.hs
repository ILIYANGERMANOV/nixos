{- | In-flight logs, as rows a kernel stored, replay to the same run: what
@state show@, @state next@ and @state resume@ print of each is pinned. The
rows are fixed text written once (@state dump@'s JSON Lines), so the test
reads old bytes through the store's decode path, never a re-encode by this
kernel.
-}
module State.Run.ReplaySpec (spec) where

import Data.Aeson (Value, eitherDecodeStrictText, encode, withObject, (.:))
import Data.Aeson qualified as Aeson
import Data.Aeson.Types (Parser, parseEither)
import Data.Bifunctor qualified as Bifunctor
import Data.ByteString.Lazy qualified as LBS
import Data.Entity.Event (EventRow (..))
import Data.Foldable (toList)
import Data.List (sort)
import Data.List.NonEmpty (NonEmpty (..))
import Data.List.NonEmpty qualified as NonEmpty
import Data.Map.Strict qualified as Map
import Data.Maybe (mapMaybe)
import Data.Projection (Table (..))
import Data.Projection qualified as Projection
import Data.Projection.Context qualified as Context
import Data.Projection.Registry qualified as Registry
import Data.Projection.Runs qualified as Runs
import Data.Projection.Tasks qualified as Tasks
import Data.Set qualified as Set
import Data.Text (Text)
import Data.Text qualified as Text
import Data.Text.Encoding (decodeUtf8)
import Data.Text.IO qualified as Text
import Effects.Log (Logged (..), loggedUntil, shipped)
import Effects.Store.Projected (inserted)
import State.Category.Fuel (Fuel (Max))
import State.Category.Graph (Node (Out), OpenGraph)
import State.Category.Step (eventText)
import State.Cli.Packet (utf8Bytes)
import State.Cli.Resume qualified as Resume
import State.Cli.Shell.World qualified as World
import State.Cli.View (showRun)
import State.Golden (golden)
import State.Protocol.Advice (advise, nothingRead)
import State.Protocol.AdviceLint (lint)
import State.Protocol.Printed (printed)
import State.Review.Finding qualified as Finding
import State.Review.Fixtures (findingId, prUrl, reviewFacts, text)
import State.Review.Log qualified as Log
import State.Review.Report qualified as Report
import State.Review.Reviewer (Lane (ScreamLane), ReviewerId (..))
import State.Review.Slot (Placed (..), Slot (..))
import State.Run.Codec qualified as Codec
import State.Run.Event (
    Envelope (..),
    Picks (..),
    StateName (..),
    stepTook,
 )
import State.Run.EventGen (shardId)
import State.Run.Fold (
    Refusal (NoEdge),
    RunState (..),
    Standing (RunActive, RunFinished),
    nodeName,
    replay,
    replayLenient,
    standingOf,
    unvoided,
 )
import State.Run.RunGen (architectGraph, g, loadSteps, reviewGraph, tenXGraph)
import State.Run.Work qualified as Work
import State.Run.Work.Reviewer qualified as Reviewer
import State.Step.Review (Outcome (PickFinal))
import State.Step.Ship (Outcome (GapsDone))
import State.Table (Steps)
import Test.Hspec (Spec, describe, it, runIO, shouldBe, shouldNotBe)

spec :: Spec
spec = describe "an in-flight log, as stored" $ do
    steps <- runIO loadSteps
    {- Written by the kernel of the fan-out ("State.Run.Fan"), never since: a
    breakdown of six tasks, a stacked one rebased once its base merged, one
    merged, one in CI with a held wake acted on and one still held, one in
    review, one in a round and respawned, one parked, one added, then a
    restart and a resume.
    -}
    tenXLog <- runIO (stored "10x-inflight")
    {- Written before verdicts were keyed by requirement id: an engineer run
    at its second fix, its two picks at version 1, each judging the
    requirements by their text, the same row and one not met in both.
    -}
    midReview <- runIO (stored "engineer-mid-review")
    -- The same run on to its third review and a final pick at version 1 too.
    textVerdicts <- runIO (stored "engineer-text-verdicts")
    {- The same run cut after its slice's merge and the implement.done that
    merge logged, before implement was a pure join past the slices' await,
    then its cleanup.done, a step since retired (#810).
    -}
    implemented <- runIO (stored "engineer-implemented")
    {- An engineer run's fix round, through the commands over the doubles:
    after a child review kept three rows, two fix slices of one row each and
    a pick.loop on two rows refused for them, the second widened to the
    third row and the pick.loop on all three, then each fixer sent, handed
    back (the first touching an interface) and merged, and the fix's join.
    -}
    fixSlices <- runIO (stored "engineer-fix-slices")
    {- A review run cut after its reviewers handed back and the
    await_reviewers.done the lead recorded, before the reviewers were a fork
    whose await goes on by itself.
    -}
    awaited <- runIO (stored "review-awaited")
    {- The same run on to its judge.done and handback.done, written by hand in
    the dump's shape: a review run of the tier, group and judge steps that
    finished.
    -}
    judged <- runIO (stored "review-judged")
    oldReviewSpec awaited judged
    retiredLaneSpec awaited
    {- An architect run that parked a forwarded question, reached out, then
    logged its answer, a note and a report: the rows the live store holds
    after out.
    -}
    afterOut <- runIO (stored "architect-logged-after-out")
    {- An engineer run that stopped at gather with a question to triage, one
    forwarded and one parked, then logged its gaps' moves and was reopened.
    -}
    reopened <- runIO (stored "engineer-stopped-reopened")
    {- A 10x lead and its child, as the binary logged them: the lead's session
    restarted, the child stopped to re-plan, the lead stopped and reopened,
    then reopened the child under its id; the child's reopened keyed by the
    lead's hook.
    -}
    childReopenedLead <- runIO (stored "10x-child-reopened")
    childReopened <- runIO (stored "engineer-child-reopened")
    {- The text-verdicts run above, as the flow before derisk,
    generalize_plan, cleanup and gaps logged it, with no row of theirs, on
    through describe, CI and ready.done: a run that finished. The tail is
    written by hand in the dump's shape.
    -}
    beforeDerisk <- runIO (stored "engineer-finished-before-derisk")
    oldFlowSpec beforeDerisk textVerdicts
    {- The same run with three gaps logged by hand in the dump's shape: at
    seq 9, before plan.done, and at 23 and 27, past it; the last of source
    code, the others harness.
    -}
    beforeDeriskGaps <- runIO (stored "engineer-finished-before-derisk-gaps")
    oldFlowGapsSpec beforeDeriskGaps
    {- An architect run from before finalize, written by hand in the dump's
    shape: its talk picked issue itself, wrote the ticket, noted it and
    ended on enough.
    -}
    oldIssue <- runIO (stored "architect-old-issue")
    oldArchitectSpec oldIssue
    {- A review run from before its gather lost the context loop, written by
    hand in the dump's shape: past gather, it took the context loop's
    enough and notes.
    -}
    oldContext <- runIO (stored "review-old-context")
    oldContextSpec oldContext
    {- A review run as #805's run C logged it, through the commands and hooks
    over the doubles: an override past review_plan before any plan, its
    shards dropped, two reviewers whose briefs name no slot handing back READY
    with a Blocker, then triage and the hand-back with no finding logged.
    -}
    runC <- runIO (stored "review-run-c")
    it "reports run C's review incomplete, never mergeable: no plan, no file read" $
        ( reviewFacts
            <$> Bifunctor.first
                show
                ( uncurry
                    (Report.reviewReport prUrl)
                    (replayed reviewGraph runC)
                )
        )
            `shouldBe` Right
                ( Just
                    ( Aeson.object
                        [ "verdict" Aeson..= ("incomplete" :: Text)
                        , "shortfalls"
                            Aeson..= [ Aeson.object ["kind" Aeson..= ("no_plan" :: Text)]
                                     , Aeson.object ["kind" Aeson..= ("low_coverage" :: Text)]
                                     ]
                        , "coverage"
                            Aeson..= Aeson.object ["read" Aeson..= (0 :: Int), "total" Aeson..= (4 :: Int)]
                        ]
                    )
                )
    {- A review run at Max under the caps before a reviewer's 4 workers in
    all: 5 workers on its group's slot, 3 handed over and 2 failed, written
    by hand in the dump's shape.
    -}
    fiveSpans <- runIO (stored "review-five-spans")
    it
        "replays a slot's 5th worker past today's cap: the slot failed at 4, sent no more"
        $ ( \state ->
                ( [ ( length (Work.attemptsOf state.reviewers slot)
                    , Reviewer.lifecycle Max state.reviewers slot
                    )
                  | slot <- Reviewer.liveSlots state.reviewers
                  ]
                , Reviewer.sendable Max state.reviewers
                )
          )
            <$> replay reviewGraph (logOf fiveSpans)
            `shouldBe` Right ([(4, Reviewer.Failed)], [])
    -- The same run's first 4 workers, its 5th recorded by the lead as a hook missed it.
    fiveSent <- runIO (stored "review-five-sent")
    it
        "replays a slot's 5th worker the lead recorded past today's cap: the slot failed at 4"
        $ ( \state ->
                [ ( length (Work.attemptsOf state.reviewers slot)
                  , Reviewer.lifecycle Max state.reviewers slot
                  )
                | slot <- Reviewer.liveSlots state.reviewers
                ]
          )
            <$> replay reviewGraph (logOf fiveSent)
            `shouldBe` Right [(4, Reviewer.Failed)]
    {- A review run from before the shards' second wave was retired (#838),
    written by hand at version 1: ui after api, seams after both, and the
    tests lane's slot on each, waiting on those of the shards before it.
    -}
    oldWave <- runIO (stored "review-old-wave")
    it
        "replays a version 1 log of shards waiting on shards, every slot sent at once"
        $ ( \state ->
                ( Map.keys state.review.plan
                , map (.shard) (Reviewer.sendable Max state.reviewers)
                )
          )
            <$> replay reviewGraph (logOf oldWave)
            `shouldBe` Right
                ( map shardId ["api", "seams", "ui"]
                , map (Log.Planned . shardId) ["api", "ui", "seams"]
                )
    {- Run C with five findings and their triage written by hand at
    version 1, the shape before #805's categories and closed discard
    reasons: one kept, one dropped for each reason a new finding had.
    -}
    oldTriage <- runIO (stored "review-old-triage")
    it "replays a review's version 1 triage as the decisions it upcasts to" $
        let dropped reason =
                Log.Triaged
                    (Finding.Dropped (Finding.Discarded (Finding.Discard reason Nothing)))
         in [ (fid, logged.triage)
            | (fid, logged) <- Map.toList (snd (replayed reviewGraph oldTriage)).review.found
            ]
                `shouldBe` [
                               ( findingId "1.blockers.1"
                               , Log.Triaged (Finding.Kept Finding.Major Finding.Other)
                               )
                           , (findingId "1.blockers.2", dropped Finding.OutsideDiff)
                           , (findingId "1.blockers.3", dropped (Finding.Disputed (text "no_rule")))
                           , (findingId "1.blockers.4", dropped (Finding.Disputed (text "not_reproduced")))
                           , (findingId "1.blockers.5", dropped (Finding.Disputed (text "duplicate")))
                           ]
    it "prints for each pinned run an advice no lint rule flags" $
        [ violation
        | (graph, rows) <-
            [ (tenXGraph, childReopenedLead)
            , (g, childReopened)
            , (architectGraph, afterOut)
            , (g, rowsUpTo 14 reopened)
            , (g, reopened)
            , (tenXGraph, tenXLog)
            , (g, midReview)
            , (g, implemented)
            , (g, fixSlices)
            , (g, textVerdicts)
            ]
        , let state = snd (replayed graph rows)
        , let advice = advise steps graph nothingRead state
        , violation <- lint state advice (printed state advice)
        ]
            `shouldBe` []
    it
        "replays a lead that reopened its stopped child: the child runs again, waiting on the lead to rejoin it"
        ( golden
            "replay/10x-child-reopened.txt"
            (views steps tenXGraph childReopenedLead)
        )
    it
        "replays a child its lead reopened to the live run where it stopped"
        ( golden
            "replay/engineer-child-reopened.txt"
            (views steps g childReopened)
        )
    it
        "replays a finished run's answer, note and artifact logged after out, still at out"
        ( golden
            "replay/architect-logged-after-out.txt"
            (views steps architectGraph afterOut)
        )
    it
        "replays gap moves logged after a stop, the run still stopped where it stopped"
        ( golden
            "replay/engineer-stopped-gaps-moved.txt"
            (views steps g (rowsUpTo 14 reopened))
        )
    it
        "replays a stop then a reopen to the live run at the stopping step, its pending, forwarded and parked questions back"
        ( golden
            "replay/engineer-stopped-reopened.txt"
            (views steps g reopened)
        )
    it
        "replays a 10x to the run it was: its tasks, held wakes, children and the advice at its await"
        ( golden
            "replay/10x-inflight.txt"
            (views steps tenXGraph tenXLog)
        )
    it
        "replays an engineer run mid-review, its verdicts by text read as legacy ones, to the stuck ask they repeat in"
        (golden "replay/engineer-mid-review.txt" (views steps g midReview))
    it
        "replays an old engineer run's implement.done after its last merge as a no-op, and skips its retired cleanup.done, to skip_refactor"
        ( golden
            "replay/engineer-implemented.txt"
            (views steps g implemented)
        )
    it
        "replays a fix round's two fix slices, merged and joined, to re_review with their fixers' Touches"
        ( golden
            "replay/engineer-fix-slices.txt"
            (views steps g fixSlices)
        )
    it
        "replays an engineer run past its review by text verdicts to describe"
        ( golden
            "replay/engineer-text-verdicts.txt"
            (views steps g textVerdicts)
        )
    it
        "takes a new pick with no verdict at that run's third review: it holds no requirement"
        $ let atPick = Text.unlines (init (Text.lines textVerdicts))
              (logged, _) = replayed g atPick
              lastRow = NonEmpty.last logged
              -- After the last row's seq: the retired cleanup.done row leaves a gap in the logged rows.
              final =
                lastRow
                    { seq = lastRow.seq + 1
                    , event = stepTook (PickFinal (Picks Set.empty Map.empty))
                    }
           in nodeName . (.at) <$> replay g (logged <> (final :| []))
                `shouldBe` Right (StateName "describe")

{- | A log the flow before derisk wrote replays under the current graph up
to @gather/notes.done@, its last line still on both. Past it, @plan.done@ has
no edge at derisk: the log is refused, finished or not, and every command
prints the fix the shell gives a log that does not replay. Such a run holds
no worktree, so it never revives: a finished one stays over.
-}
oldFlowSpec :: Text -> Text -> Spec
oldFlowSpec old current = describe "a log of the flow before derisk" $ do
    it "replays cut at gather/notes.done to derisk, the step after it now" $
        nodeName (snd (replayed g (rowsUpTo 7 old))).at
            `shouldBe` StateName "derisk"
    it "is refused at plan.done past gather/notes, finished at ready.done or not" $
        [refusedAt (rowsUpTo n old) | n <- [9, length (Text.lines old)]]
            `shouldBe` [Just "plan.done", Just "plan.done"]
    it
        "with the new steps' rows put in, its ready.done leaves the run live at gaps, and gaps.done ends it"
        $ let (logged, _) = replayed g current
              -- describe.done on to ready.done, then gaps.done.
              tail' = map (.event) (drop 31 (toList (logOf old))) <> [stepTook GapsDone]
              renumbered =
                zipWith
                    (\n event -> (NonEmpty.last logged) {seq = (NonEmpty.last logged).seq + n, event})
                    [1 ..]
                    tail'
              standings k = case replay g (logged <> NonEmpty.fromList (take k renumbered)) of
                Right state -> Right (nodeName state.at, standingOf state)
                Left refused -> Left (show refused)
           in map standings [5, 6]
                `shouldBe` [ Right (StateName "gaps", RunActive)
                           , Right (StateName "out", RunFinished)
                           ]
    it
        "is refused by show and next with the shell's fix, still dumps, and holds no worktree: init starts afresh"
        $ do
            world <- World.newWorld
            run <- World.startedRun world
            World.editLog
                world
                ( \rows ->
                    foldl
                        (flip World.appendEvent)
                        (take 1 rows)
                        (map (.event) (NonEmpty.tail (logOf old)))
                )
            refusals <- traverse (World.refusal world "" . pure) ["show", "next"]
            refusals
                `shouldBe` [ ( "state "
                                <> command
                                <> ": run "
                                <> run
                                <> " does not replay - plan.done - no such arrow out of the end"
                             ,
                                 [ "state dump "
                                    <> run
                                    <> " prints its events; state init --notes <a new dir> starts afresh"
                                 ]
                             )
                           | command <- ["show", "next"]
                           ]
            dumped <- World.succeeded =<< World.state world ["dump", run]
            length dumped `shouldBe` length (Text.lines old)
            afresh <- World.startedRun world
            afresh `shouldNotBe` run
  where
    refusedAt rows = case replay g (logOf rows) of
        Left (NoEdge _ event) -> Just (eventText event)
        _ -> Nothing

{- | A log of the architect before finalize: its talk's @architect.issue@
is a pick no flow draws, which still reads typed ('historicalSteps'). A
strict replay refuses it; a lenient one drops it and the ticket after it,
so what needs no edge, as its note, still reads.
-}
oldArchitectSpec :: Text -> Spec
oldArchitectSpec old = describe "a log of the architect before finalize" $ do
    it "reads every row typed, the old pick under its own name" $
        map (Codec.eventType . (.event)) (toList (logOf old))
            `shouldBe` [ "started"
                       , "fuel.set"
                       , "architect.issue"
                       , "ticket.written"
                       , "note"
                       , "architect.enough"
                       , "architect/notes.done"
                       ]
    it "is refused at the old pick on a strict replay" $
        ( \case
            Left (NoEdge _ event) -> Just (eventText event)
            _ -> Nothing
        )
            (replay architectGraph (logOf old))
            `shouldBe` Just "architect.issue"
    it "replays leniently past the old pick and its ticket, its note kept, to out" $
        (\state -> (state.at, state.ticket, Map.size state.tiers))
            <$> replayLenient architectGraph (logOf old)
            `shouldBe` Right (Out, Nothing, 1)

{- | A log of a review whose gather ran a @context@ loop: its
@context.enough@ is a pick no flow draws, which still reads typed
('historicalSteps'), as does its scoped @notes.done@. A strict replay
refuses it; a lenient one drops both, and stands at the risk loop.
-}
oldContextSpec :: Text -> Spec
oldContextSpec old = describe "a log of a review with a context loop" $ do
    it "reads every row typed, the old pick under its own name" $
        map (Codec.eventType . (.event)) (toList (logOf old))
            `shouldBe` [ "started"
                       , "fuel.set"
                       , "gather.done"
                       , "context.enough"
                       , "context/notes.done"
                       ]
    it "is refused at the old pick on a strict replay" $
        ( \case
            Left (NoEdge _ event) -> Just (eventText event)
            _ -> Nothing
        )
            (replay reviewGraph (logOf old))
            `shouldBe` Just "context.enough"
    it "replays leniently past the old loop, to the risk loop's pick" $
        nodeName . (.at) <$> replayLenient reviewGraph (logOf old)
            `shouldBe` Right (StateName "risk")

{- | A review run of the tier, group and judge steps: their rows are retired
(ADR 0023), so each reads and the fold skips it. Its reviewers' rows then
need no edge, so one cut at its reviewers' await replays to gather. One that
handed back does not replay: every command that folds it refuses with the
start-afresh fix, while @state dump@ still reads it. @state report@ needs
SQLite: the E2E spec runs it over the same rows.
-}
oldReviewSpec :: Text -> Text -> Spec
oldReviewSpec awaited judged = describe "a review run of the tier, group and judge steps" $ do
    it "reads every row, its retired tier, group, await and judge rows skipped" $
        map (Codec.eventType . (.event)) (toList (logOf judged))
            `shouldBe` [ "started"
                       , "fuel.set"
                       , "requirement_added"
                       , "requirement_added"
                       , "reviewer_planted"
                       , "reviewer_planted"
                       , "reviewer_spawned"
                       , "reviewer_spawned"
                       , "reviewer_handed_back"
                       , "reviewer_handed_back"
                       , "handback.done"
                       ]
    it "replays cut at its reviewers' await to gather, the step after fuel now" $
        nodeName (snd (replayed reviewGraph awaited)).at
            `shouldBe` StateName "gather"
    it
        "is refused by show, next and resume at handback.done with the start-afresh fix, while dump reads it"
        $ do
            world <- World.newWorld
            run <- World.startedRun world
            World.editLog
                world
                (const (map (\row -> (rowOf row) {runId = run}) (Text.lines judged)))
            refusals <- traverse (World.refusal world "" . pure) ["show", "next", "resume"]
            refusals
                `shouldBe` [ ( "state "
                                <> command
                                <> ": run "
                                <> run
                                <> " does not replay - handback.done - no such arrow out of the end"
                             ,
                                 [ "state dump "
                                    <> run
                                    <> " prints its events; state init --notes <a new dir> starts afresh"
                                 ]
                             )
                           | command <- ["show", "next", "resume"]
                           ]
            dumped <- World.succeeded =<< World.state world ["dump", run]
            length dumped `shouldBe` length (Text.lines judged)

{- | A review whose blockers lane was the scream lane, retired since: its
rows still read, and the run replays with the scream reviewer in its plan.
-}
retiredLaneSpec :: Text -> Spec
retiredLaneSpec awaited =
    describe "a review run of the retired scream lane" $
        it "reads its scream rows and replays to gather, the scream slot planted" $
            let screamed =
                    Text.replace "\"reviewer\":\"blockers\"" "\"reviewer\":\"scream\""
                        . Text.replace ",\"depth\":\"standard\"" ""
                        $ awaited
                (_, state) = replayed reviewGraph screamed
             in ( nodeName state.at
                , map (.reviewer) (Reviewer.liveSlots state.reviewers)
                )
                    `shouldBe` (StateName "gather", [LaneId ScreamLane, GroupId 1])

{- | A log the graph refuses still tells what needs no edge of it: each gap
it logged is projected, and takes a status or source event. Every other
command still refuses the run ('oldFlowSpec').
-}
oldFlowGapsSpec :: Text -> Spec
oldFlowGapsSpec old = describe "a log of the flow before derisk, with gaps" $ do
    it "projects each gap it logged, and no row of a group that reads its steps" $
        let inserts = Registry.rows (logOf old)
         in ( gapRows inserts
            , [t | (t, _) <- Set.toList (inserted inserts), t `elem` stepTables]
            )
                `shouldBe` (
                               [
                                   [ Projection.SqlInteger 9
                                   , Projection.SqlText "harness"
                                   , Projection.SqlText "open"
                                   , Projection.SqlNull
                                   ]
                               ,
                                   [ Projection.SqlInteger 23
                                   , Projection.SqlText "harness"
                                   , Projection.SqlText "open"
                                   , Projection.SqlNull
                                   ]
                               ,
                                   [ Projection.SqlInteger 27
                                   , Projection.SqlText "code"
                                   , Projection.SqlText "open"
                                   , Projection.SqlNull
                                   ]
                               ]
                           , []
                           )
    it "takes a gap's fix and source, each in the gap's row" $ do
        world <- World.newWorld
        run <- World.startedRun world
        World.editLog
            world
            ( \rows ->
                foldl
                    (flip World.appendEvent)
                    (take 1 rows)
                    (map (.event) (NonEmpty.tail (logOf old)))
            )
        _ <-
            World.succeeded
                =<< World.state
                    world
                    ["gap", "fixed", run <> ":23", "--pr", "https://github.com/o/r/pull/2"]
        _ <-
            World.succeeded =<< World.state world ["gap", "source", run <> ":9", "code"]
        after <- World.logged world
        gapRows (Registry.rows (NonEmpty.fromList after))
            `shouldBe` [
                           [ Projection.SqlInteger 9
                           , Projection.SqlText "code"
                           , Projection.SqlText "open"
                           , Projection.SqlNull
                           ]
                       ,
                           [ Projection.SqlInteger 23
                           , Projection.SqlText "harness"
                           , Projection.SqlText "fixed"
                           , Projection.SqlText "https://github.com/o/r/pull/2"
                           ]
                       ,
                           [ Projection.SqlInteger 27
                           , Projection.SqlText "code"
                           , Projection.SqlText "open"
                           , Projection.SqlNull
                           ]
                       ]
  where
    gapRows inserts =
        sort
            [ mapMaybe (`Map.lookup` columns) ["id", "source", "status", "fix_pr_url"]
            | (t, columns) <- Set.toList (inserted inserts)
            , t == "gaps"
            ]
    stepTables =
        [ t.name
        | p <- [Runs.projection, Tasks.projection, Context.projection]
        , t <- toList p.tables
        ]

-- | The fixture's rows, as @state dump@ printed them.
stored :: String -> IO Text
stored name = Text.readFile ("test/golden/replay/" <> name <> ".jsonl")

-- | The fixture's first @n@ rows: the run as it stood at that seq.
rowsUpTo :: Int -> Text -> Text
rowsUpTo n = Text.unlines . take n . Text.lines

-- | The run's log, read from the rows as the store reads them, and the run it replays to.
replayed :: OpenGraph -> Text -> (NonEmpty Envelope, RunState)
replayed graph rows =
    let logged = logOf rows
     in (logged, either (error . show) id (replay graph logged))

-- | The run's log, read from the rows as the store reads them.
logOf :: Text -> NonEmpty Envelope
logOf rows = case loggedUntil shipped Nothing (map rowOf (Text.lines rows)) of
    Left unread -> error ("a stored row does not read: " <> show unread)
    Right Logged {events = []} -> error "the fixture holds no event"
    Right Logged {events = first : rest} -> first :| rest

{- | What @state show@, @state next@ and @state resume@ print of the run its
rows replay to.
-}
views :: Steps -> OpenGraph -> Text -> Text
views steps graph rows =
    Text.unlines
        [ "== state show"
        , showRun steps graph state (fst (unvoided (toList logged)))
        , "== state next"
        , printed state (advise steps graph nothingRead state)
        , "== state resume"
        , Resume.packet
            Resume.Input
                { state
                , logged
                , notesDirs = Map.empty
                , bodies = Map.empty
                , logBytes = utf8Bytes rows
                }
        ]
  where
    (logged, state) = replayed graph rows

{- | A row from its @state dump@ line. Its @data@ object is printed again by
aeson, which keeps every key and value: the event decoder reads the JSON, not
its spacing or key order.
-}
rowOf :: Text -> EventRow
rowOf line = either (error . ("not a dump line: " <>)) id $ do
    value <- eitherDecodeStrictText line
    parseEither parser value
  where
    parser :: Value -> Parser EventRow
    parser = withObject "dump line" $ \o -> do
        payload <- o .: "data"
        EventRow
            <$> o .: "run_id"
            <*> o .: "seq"
            <*> o .: "schema_version"
            <*> o .: "type"
            <*> o .: "time"
            <*> o .: "session_id"
            <*> o .: "head_sha"
            <*> o .: "hook_digest"
            <*> pure (decodeUtf8 (LBS.toStrict (encode (payload :: Value))))
