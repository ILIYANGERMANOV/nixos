{- | The engineer's slices end to end over the test doubles: the lead draws
them, @state next@ sends their implementers, and the slices' await ends by
itself only once every slice is merged.
-}
module State.Cli.Shell.SliceSpec (spec) where

import Data.IORef (IORef, modifyIORef')
import Data.List.NonEmpty (NonEmpty (..))
import Data.Set qualified as Set
import Data.Text qualified as Text
import State.Category.Fuel (Area (..))
import State.Category.Step (SomeOutcome (..))
import State.Cli.Shell.World
import State.Requirement (Version (..))
import State.Run.Event (
    Envelope (..),
    Event (SliceAdded, SliceChanged, SliceMoved, Took),
    Label (..),
    Problem (..),
    Slice (..),
    SliceJob (..),
    SliceMove (SliceMerged),
    VerdictKey (..),
 )
import State.Run.EventGen (requirementId, titled)
import State.Step.Artifact (Commit (touches), shaText)
import State.Step.Catalog (AnyOutcome (..), Layer (ReviewLayer))
import State.Step.Review (Outcome (FixDone), Sing (Fix))
import Test.Hspec (
    Spec,
    before,
    describe,
    expectationFailure,
    it,
    shouldBe,
    shouldContain,
    shouldNotContain,
    shouldReturn,
 )

spec :: Spec
spec = describe "the engineer's slices over the doubles" $ before newWorld $ do
    it
        "leaves the slices' await and joins only once all three are merged, S3 sent only after S1 and S2 merged, with no record by the lead"
        $ \world -> do
            outs <-
                driveOut
                    world
                    ( atSliceStep
                        <> [ Slicing ["add", "S1", "Build", "one"]
                           , Slicing ["add", "S2", "Build", "two"]
                           , Slicing ["add", "S3", "--after", "S1,S2", "Join", "them"]
                           , Record ["slice.done"]
                           , Slicing ["spawned", "S1"]
                           , Slicing ["spawned", "S2"]
                           , SliceHandback "S1" ready
                           , Merged "S1"
                           , SliceHandback "S2" ready
                           , Merged "S2"
                           ]
                        <> sentDoneMerged "S3"
                    )
            -- The first next's output, then one per act: S2's merge is the tenth act past the slice step.
            case splitAt (length atSliceStep + 10) outs of
                (beforeBoth, mergedBoth : _) -> do
                    concat beforeBoth `shouldNotContain` [spawnOf "S3"]
                    mergedBoth `shouldContain` [spawnOf "S3"]
                (_, []) -> expectationFailure "no output after S2's merge"
            recorded (concat (drop (length atSliceStep + 1) outs))
                `shouldBe` [ "slice_added -> slice"
                           , "slice_added -> slice"
                           , "slice_added -> slice"
                           , "slice.done -> implementers"
                           , "slice_spawned -> implementers"
                           , "slice_spawned -> implementers"
                           , "slice_handed_back -> implementers"
                           , "slice_merged -> implementers"
                           , "slice_handed_back -> implementers"
                           , "slice_merged -> implementers"
                           , "slice_spawned -> implementers"
                           , "slice_handed_back -> implementers"
                           , "slice_merged -> skip_refactor"
                           , "skip_refactor.skip -> spawn_review"
                           ]

    it "sends both of two independent slices at once" $ \world -> do
        outs <-
            driveOut
                world
                ( atSliceStep
                    <> [ Slicing ["add", "S1", "Build", "one"]
                       , Slicing ["add", "S2", "Build", "two"]
                       , Record ["slice.done"]
                       ]
                )
        last outs `shouldContain` [spawnOf "S1", spawnOf "S2"]

    describe "a running slice's changed brief" $ do
        it "shows v2, takes a successor after a v1 hand-back, and is done on a v2 READY" $ \world -> do
            _ <-
                drive
                    world
                    ( atSliceStep
                        <> [ Slicing ["add", "S1", "Build", "it"]
                           , Record ["slice.done"]
                           , Slicing ["spawned", "S1"]
                           ]
                    )
            _ <- succeeded =<< state world ["slice", "change", "S1", "Build it twice"]
            changed <- succeeded =<< state world ["next"]
            changed
                `shouldContain` [ "  slice S1: running; its brief changed while running, so its worker must hand back for brief v2"
                                ]

            _ <- handBack world "S1" "READY\nBrief: v1\n"
            stale <- succeeded =<< state world ["next"]
            take 1 stale `shouldBe` [spawnOf "S1"]
            stale
                `shouldContain` [ "  slice S1: its brief changed to v2 after its worker took an older one: spawn a successor now, from that worker's commit"
                                ]

            _ <- succeeded =<< state world ["slice", "spawned", "S1"]
            _ <- handBack world "S1" "READY\nBrief: v2\n"
            done <- succeeded =<< state world ["next"]
            take 1 done `shouldBe` ["RUN state slice merged S1 <sha>"]
            done
                `shouldContain` ["  slice S1: done at brief v2; merge its branch into the PR branch"]

    describe "state slice" $ do
        it "adds, changes and drops a slice at a step before implement" $ \world -> do
            _ <- drive world [Record ["fuel.set", "balanced"]]
            ran <-
                traverse
                    (state world)
                    [ ["slice", "add", "S1", "Build", "it"]
                    , ["slice", "change", "S1", "Build", "it", "well"]
                    , ["slice", "drop", "S1"]
                    ]
            map (.code) ran `shouldBe` [0, 0, 0]
            events <- loggedEvents world
            drop (length events - 3) events
                `shouldBe` ["slice_added", "slice_changed", "slice_dropped"]

        it "makes a fix slice of --row and --unmet among the brief's words" $ \world -> do
            _ <- drive world [Record ["fuel.set", "balanced"]]
            addRequirements world
            _ <-
                succeeded
                    =<< state world ["slice", "add", "S1", "Fix", "--row", "A", "it", "--unmet", "R2"]
            _ <-
                succeeded =<< state world ["slice", "change", "S1", "--row", "B", "--row", "B"]
            _ <- succeeded =<< state world ["slice", "change", "S1", "Fix", "it", "well"]
            events <- logged world
            let unmetR2 = Unmet (Keyed (requirementId 2) (Version 1))
            [(slice.brief, slice.job) | slice <- slicesLogged events]
                `shouldBe` [ (titled "Fix it", Fixes (Row (Label "A") :| [unmetR2]))
                           , (titled "Fix it", Fixes (Row (Label "B") :| []))
                           , (titled "Fix it well", Fixes (Row (Label "B") :| []))
                           ]

        it "adds a slice with neither flag as one that builds" $ \world -> do
            _ <- drive world [Record ["fuel.set", "balanced"]]
            _ <- succeeded =<< state world ["slice", "add", "S1", "Build", "it"]
            events <- logged world
            map (.job) (slicesLogged events) `shouldBe` [Builds]

        it "refuses a fix slice's --unmet requirement the run does not hold" $ \world -> do
            _ <- drive world [Record ["fuel.set", "balanced"]]
            refused <- state world ["slice", "add", "S1", "--unmet", "R9", "Fix", "it"]
            refused.code `shouldBe` 2
            loggedEvents world >>= (`shouldNotContain` ["slice_added"])

        it "refuses a cycle, an unknown slice and a duplicate id, each with a fix line" $ \world -> do
            _ <- drive world [Record ["fuel.set", "balanced"]]
            _ <- succeeded =<< state world ["slice", "add", "S1", "Build", "one"]
            _ <-
                succeeded
                    =<< state world ["slice", "add", "S2", "--after", "S1", "Build", "two"]
            refused <-
                traverse
                    (state world)
                    [ ["slice", "change", "S1", "--after", "S2"]
                    , ["slice", "add", "S3", "--after", "S9", "Build", "three"]
                    , ["slice", "add", "S1", "Build", "again"]
                    ]
            map (.code) refused `shouldBe` [2, 2, 2]
            map (any ("fix: " `Text.isPrefixOf`) . (.err)) refused
                `shouldBe` [True, True, True]

    describe "the hooks and the lead recording one move" $ do
        it "log a spawn once, the hook's first or the lead's" $ \world -> do
            _ <- drive world drawnOnly
            _ <- succeeded =<< hook world "spawn" (spawnedSlice "s1")
            again <- succeeded =<< state world ["slice", "spawned", "s1"]
            hookFirst <- count "slice_spawned" world

            again
                `shouldBe` ["slice s1 spawned v1 already: nothing written", "next: state next"]
            hookFirst `shouldBe` 1

        it "log a spawn once, the lead's first" $ \world -> do
            _ <- drive world (drawnOnly <> [Slicing ["spawned", "s1"]])
            _ <- succeeded =<< hook world "spawn" (spawnedSlice "s1")

            (,) <$> count "slice_spawned" world <*> count "span_started" world
                `shouldReturn` (1, 1)

        it "log a hand-back once, the hook's first" $ \world -> do
            _ <- drive world drawnOnly
            sentByHook world
            _ <- succeeded =<< hook world "handback" (handedBack "implementer")
            piped <- handBack world "s1" "READY\nDone.\n"

            piped
                `shouldBe` ["slice s1 handed back v1 done already: nothing written", "next: state next"]
            count "slice_handed_back" world `shouldReturn` 1

        it "log a hand-back once, the lead's first: the hook's is held, no refusal" $ \world -> do
            _ <- drive world drawnOnly
            sentByHook world
            _ <- handBack world "s1" "READY\nDone.\n"
            piped <- loggedEvents world
            late <- hook world "handback" (handedBack "implementer")
            held <- loggedEvents world

            (late.code, late.out, late.err, held) `shouldBe` (0, [], [], piped)
            (,) <$> count "slice_handed_back" world <*> count "span_ended" world
                `shouldReturn` (1, 1)

        it
            "refuses a change of a slice's job once its implementer was sent, its fix adding a new fix slice"
            $ \world -> do
                _ <- drive world drawnOnly
                sentByHook world
                _ <- handBack world "s1" "READY\nDone.\n"
                before' <- loggedEvents world

                (said, fixes) <- refusal world "" ["slice", "change", "s1", "--row", "A"]

                (said, fixes)
                    `shouldBe` ( "state slice: slice change s1 - a worker was sent to it, and this job takes a fixer: a slice keeps its worker's role once one was sent"
                               ,
                                   [ "state slice drop s1 && state slice add \"<id>\" --row A \"<brief>\"  # a new slice takes the new job"
                                   ]
                               )
                filter (== "slice_changed") . drop (length before') <$> loggedEvents world
                    `shouldReturn` []
                mapM_ (ranAsWritten world) fixes
                map (.job) . slicesLogged <$> logged world
                    `shouldReturn` [Builds, Fixes (Row (Label "A") :| [])]

        it "log a stop once, the hook's first" $ \world -> do
            _ <- drive world drawnOnly
            sentByHook world
            _ <- succeeded =<< hook world "stop" (stopCall "a1")
            again <- succeeded =<< state world ["slice", "stopped", "s1"]

            again
                `shouldBe` ["slice s1 stopped already: nothing written", "next: state next"]
            (,) <$> count "slice_stopped" world <*> count "span_ended" world
                `shouldReturn` (1, 1)

        it "log a stop once, the lead's first" $ \world -> do
            _ <- drive world drawnOnly
            sentByHook world
            _ <- succeeded =<< state world ["slice", "stopped", "s1"]
            _ <- succeeded =<< hook world "stop" (stopCall "a1")

            (,) <$> count "slice_stopped" world <*> count "span_ended" world
                `shouldReturn` (1, 1)

    describe "a fix slice" $ do
        it "is sent a fixer, whose spawn the hook logs, never an implementer's" $ \world -> do
            outs <- driveOut world fixDrawn
            last outs `shouldContain` ["SPAWN fixer --slice s1 background: yes"]
            _ <- succeeded =<< hook world "spawn" (spawnedSlice "s1")
            byImplementer <- count "slice_spawned" world
            _ <- succeeded =<< hook world "spawn" (spawnedWith "fixer" "a2" (fixBrief "s1"))
            (byImplementer,) <$> count "slice_spawned" world `shouldReturn` (0, 1)

    describe "the lead's records when a hook misses" $ do
        it
            "walks three slices from the spawns past the slices' await and its join, with no hook firing and no override"
            $ \world -> do
                outs <-
                    driveOut
                        world
                        ( atSliceStep
                            <> [ Slicing ["add", "S1", "Build", "one"]
                               , Slicing ["add", "S2", "Build", "two"]
                               , Slicing ["add", "S3", "--after", "S1", "Build", "on", "one"]
                               , Record ["slice.done"]
                               , Slicing ["spawned", "S1"]
                               , Slicing ["spawned", "S2"]
                               , SliceHandback "S1" ready
                               , Merged "S1"
                               , Slicing ["spawned", "S3"]
                               , SliceHandback "S2" ready
                               , Merged "S2"
                               , SliceHandback "S3" ready
                               , Merged "S3"
                               ]
                        )
                events <- loggedEvents world

                recorded (concat (drop (length atSliceStep + 1) outs))
                    `shouldBe` [ "slice_added -> slice"
                               , "slice_added -> slice"
                               , "slice_added -> slice"
                               , "slice.done -> implementers"
                               , "slice_spawned -> implementers"
                               , "slice_spawned -> implementers"
                               , "slice_handed_back -> implementers"
                               , "slice_merged -> implementers"
                               , "slice_spawned -> implementers"
                               , "slice_handed_back -> implementers"
                               , "slice_merged -> implementers"
                               , "slice_handed_back -> implementers"
                               , "slice_merged -> skip_refactor"
                               , "skip_refactor.skip -> spawn_review"
                               ]
                filter (`elem` ["overridden", "implement.done"]) events `shouldBe` []

        it
            "merges a slice whose hand-back was never recorded, leaving the slices' await"
            $ \world -> do
                _ <- drive world (drawnOnly <> [Slicing ["spawned", "s1"]])
                merged <-
                    succeeded =<< state world ["slice", "merged", "s1", Text.replicate 40 "a"]
                said <- succeeded =<< state world ["next"]

                recorded (merged <> said)
                    `shouldBe` ["slice_merged -> skip_refactor", "skip_refactor.skip -> spawn_review"]
                count "slice_handed_back" world `shouldReturn` 0

    describe "a worker that ended with no hand-back recorded" $ do
        it "is flagged by next until its hand-back is piped in" $ \world -> do
            _ <- drive world drawnOnly
            sentByHook world
            _ <- succeeded =<< hook world "stop" (agentStop "implementer" "a1" [])
            flagged <- succeeded =<< state world ["next"]
            _ <- handBack world "s1" "READY\nDone.\n"
            piped <- succeeded =<< state world ["next"]

            take 1 flagged `shouldBe` ["RUN state handback implementer --slice s1"]
            flagged
                `shouldContain` [ "  slice s1: its worker ended with no hand-back recorded: pipe it in with state handback implementer --slice s1"
                                ]
            take 1 piped `shouldBe` ["RUN state slice merged s1 <sha>"]
            filter ("no hand-back recorded" `Text.isInfixOf`) piped `shouldBe` []

        it "keeps its pipe ahead of the handover while the run drains" $ \world -> do
            _ <- drive world drawnOnly
            sentByHook world
            _ <- succeeded =<< hook world "stop" (agentStop "implementer" "a1" [])
            drained world

            flagged <- succeeded =<< state world ["next"]

            take 1 flagged `shouldBe` ["RUN state handback implementer --slice s1"]

        it "has its piped hand-back end its own span, never another slice's" $ \world -> do
            _ <-
                drive
                    world
                    ( atSliceStep
                        <> [ Slicing ["add", "s1", "Build", "one"]
                           , Slicing ["add", "s2", "Build", "two"]
                           , Record ["slice.done"]
                           ]
                    )
            _ <- succeeded =<< hook world "spawn" (spawnedSliceBy "s1" "a1")
            _ <- succeeded =<< hook world "bind" (spawnResultOf "implementer" "a1")
            _ <- succeeded =<< hook world "spawn" (spawnedSliceBy "s2" "a2")
            _ <- succeeded =<< hook world "bind" (spawnResultOf "implementer" "a2")
            _ <- succeeded =<< hook world "stop" (agentStop "implementer" "a1" ["a2"])
            _ <- handBack world "s1" "READY\nDone.\n"
            _ <- succeeded =<< hook world "stop" (agentStop "implementer" "a2" [])
            said <- succeeded =<< state world ["next"]

            said
                `shouldContain` [ "  slice s2: its worker ended with no hand-back recorded: pipe it in with state handback implementer --slice s2"
                                ]

        it "shows the closing message its worker stopped with, its first line cut short" $ \world -> do
            _ <- drive world drawnOnly
            sentByHook world
            let closing = "\n" <> Text.replicate 130 "x" <> "\nmore"
            _ <-
                succeeded =<< hook world "stop" (agentStopSaying "implementer" "a1" closing)
            flagged <- succeeded =<< state world ["next"]

            flagged
                `shouldContain` [ "  slice s1: its worker ended with no hand-back recorded: pipe it in with state handback implementer --slice s1; it closed on: "
                                    <> Text.replicate 120 "x"
                                    <> "..."
                                ]

        it "is not flagged once its real hand-back follows its closing message" $ \world -> do
            _ <- drive world drawnOnly
            sentByHook world
            _ <-
                succeeded =<< hook world "stop" (agentStopSaying "implementer" "a1" "All done.")
            _ <-
                succeeded
                    =<< hook world "handback" (handedBackBy "implementer" "a1" "READY\nDone.\n")
            said <- succeeded =<< state world ["next"]

            take 1 said `shouldBe` ["RUN state slice merged s1 <sha>"]
            filter ("no hand-back recorded" `Text.isInfixOf`) said `shouldBe` []

        it "is not flagged once its stop is recorded" $ \world -> do
            _ <- drive world drawnOnly
            sentByHook world
            _ <- succeeded =<< hook world "stop" (stopCall "a1")
            said <- succeeded =<< state world ["next"]

            filter ("no hand-back recorded" `Text.isInfixOf`) said `shouldBe` []

        it "ends a worker's span the lead stops after the run stopped, moving no slice" $ \world -> do
            _ <- drive world drawnOnly
            sentByHook world
            _ <- succeeded =<< state world ["stop", "blocked", "no", "access"]

            _ <- succeeded =<< hook world "stop" (stopCall "a1")

            (,) <$> count "slice_stopped" world <*> count "span_ended" world
                `shouldReturn` (0, 1)

    describe "a slice's merge" $
        it "warns and logs no size when git cannot count the slice's lines" $ \world -> do
            _ <- drive world drawnOnly
            -- Its worker starts past main's commit, the one base the git double counts from.
            modifyIORef' world (\w -> w {commits = 1})
            sentByHook world
            _ <-
                succeeded
                    =<< hook world "handback" (handedBackBy "implementer" "a1" "READY\nDone.\n")
            let range = shaText (headOf 1) <> "..." <> shaText (headOf 1)

            merged <-
                succeeded =<< state world ["slice", "merged", "s1", shaText (headOf 1)]
            events <- logged world

            take 1 merged
                `shouldBe` [ "changed lines unknown - git diff --numstat -M "
                                <> range
                                <> ": fatal: ambiguous argument '"
                                <> range
                                <> "': unknown revision or path not in the working tree."
                           ]
            [counted | SliceMoved _ (SliceMerged _ counted) <- map (.event) events]
                `shouldBe` [Nothing]

    describe "a fix round's slices at the pick" $ do
        it
            "refuses a pick.loop leaving a picked row in no fix slice, its fix adding one"
            $ \world -> do
                _ <- drive world (atFirstPick 3 <> [fixSlice "f1" (rowFlags [1, 2])])

                (said, fixes) <- refusal world "" ["record", "pick.loop"]

                (said, fixes)
                    `shouldBe` ( "state record: pick.loop - row 1.blockers.3 sit in no fix slice: each picked problem sits in one"
                               ,
                                   [ "state slice add \"<id>\" --row 1.blockers.3 \"<brief>\"  # or add them to a live fix slice with state slice change"
                                   ]
                               )
                loopedAfter world fixes `shouldReturn` ["pick.loop -> fixers"]

        it
            "refuses a fix slice holding a row the pick does not pick, its fix narrowing it"
            $ \world -> do
                _ <-
                    drive
                        world
                        ( atFirstPick 4
                            <> [fixSlice "f1" (rowFlags [1, 2]), fixSlice "f2" (rowFlags [3, 4])]
                        )

                (said, fixes) <- refusal world "" (pickLoop [1, 2, 3])

                (said, fixes)
                    `shouldBe` ( "state record: pick.loop - the fix slices hold row 1.blockers.4, which the pick does not pick"
                               ,
                                   [ "state slice change f2 --row 1.blockers.3  # so they fix only what the pick picks"
                                   ]
                               )
                mapM_ (ranAsWritten world) fixes
                recorded <$> (succeeded =<< state world (pickLoop [1, 2, 3]))
                    `shouldReturn` ["pick.loop -> fixers"]

        it "refuses a row in two fix slices, its fix keeping it in the first" $ \world -> do
            _ <-
                drive
                    world
                    ( atFirstPick 3
                        <> [fixSlice "f1" (rowFlags [1, 2]), fixSlice "f2" (rowFlags [2, 3])]
                    )

            (said, fixes) <- refusal world "" ["record", "pick.loop"]

            (said, fixes)
                `shouldBe` ( "state record: pick.loop - row 1.blockers.2 sit in more than one fix slice: each sits in exactly one"
                           ,
                               [ "state slice change f2 --row 1.blockers.3  # so each stays in its first fix slice only"
                               ]
                           )
            loopedAfter world fixes `shouldReturn` ["pick.loop -> fixers"]

        it "refuses two fix slices for two problems, its fix merging them into one" $ \world -> do
            _ <-
                drive
                    world
                    (atFirstPick 2 <> [fixSlice "f1" (rowFlags [1]), fixSlice "f2" (rowFlags [2])])

            (said, fixes) <- refusal world "" ["record", "pick.loop"]

            (said, fixes)
                `shouldBe` ( "state record: pick.loop - 2 fix slices for row 1.blockers.1, row 1.blockers.2: 2 problems or fewer take one, as a fixer's start costs more than the split saves"
                           ,
                               [ "state slice change f1 --row 1.blockers.1 --row 1.blockers.2 && state slice drop f2  # so one fix slice holds them all"
                               ]
                           )
            loopedAfter world fixes `shouldReturn` ["pick.loop -> fixers"]

        it "refuses a pick.final while a fix slice is live, its fix dropping it" $ \world -> do
            _ <- drive world (atFirstPick 1 <> [fixSlice "f1" (rowFlags [1])])

            (said, fixes) <- refusal world "" ["record", "pick.final"]

            (said, fixes)
                `shouldBe` ( "state record: pick.final - fix slices f1 are live: a final pick fixes nothing"
                           ,
                               [ "state slice drop f1  # a final pick needs no fixer"
                               , "state record pick.loop  # with the same flags: their fixers fix them"
                               ]
                           )
            mapM_ (ranAsWritten world) (take 1 fixes)
            recorded <$> (succeeded =<< state world ["record", "pick.final"])
                `shouldReturn` ["pick.final -> describe"]

        it "keeps on the fix's join the union of its round's fixers' Touches" $ \world -> do
            _ <- drive world (atFirstPick 3 <> touchedRound "f1" "f2" "auth" "interface")

            joinedTouches world `shouldReturn` [Set.fromList [Interface, Auth]]

        it "keeps an earlier round's Touches off a later fix's join" $ \world -> do
            _ <-
                drive
                    world
                    ( atFirstPick 3
                        <> touchedRound "f1" "f2" "auth" "interface"
                        <> [ Commit
                           , Handback "review-lead" reviewed
                           , fixSlice "f3" ["--row", "A"]
                           , Record ["pick.loop", "--row", "A"]
                           ]
                        <> fixed "f3"
                    )

            joinedTouches world `shouldReturn` [Set.fromList [Interface, Auth], Set.empty]

        it
            "asks the re-review for the whole branch once a fixer touched an area its Fuel reviews whole"
            $ \world -> do
                _ <- drive world (atFirstPick 3 <> touchedRound "f1" "f2" "auth" "none")

                said <- succeeded =<< state world ["next"]

                said `shouldContain` ["  fixers touched: auth - a full review, no --fixes"]

        it "asks the re-review for the fixes alone when no fixer touched such an area" $ \world -> do
            _ <- drive world (atFirstPick 3 <> touchedRound "f1" "f2" "interface" "none")

            said <- succeeded =<< state world ["next"]

            said `shouldContain` ["  fixers touched: interface - a --fixes review"]
  where
    -- Slice s1 drawn and the run at the slices' await, no worker sent.
    drawnOnly = atSliceStep <> [Slicing ["add", "s1", "Build", "it"], Record ["slice.done"]]
    fixDrawn =
        atSliceStep
            <> [Slicing ["add", "s1", "--row", "A", "Fix", "it"], Record ["slice.done"]]
    fixBrief slice = "Slice: " <> slice <> "\nBrief: v1\n\nFix it.\n"
    -- The spawn hook sends s1's implementer a1, its spawner's hook binding it.
    sentByHook world = do
        _ <- succeeded =<< hook world "spawn" (spawnedSlice "s1")
        _ <- succeeded =<< hook world "bind" (spawnResult "implementer")
        pure ()
    count kind world = length . filter (== kind) <$> loggedEvents world
    spawnOf slice = "SPAWN implementer --slice " <> slice <> " background: yes"
    sentDoneMerged slice = [Slicing ["spawned", slice], SliceHandback slice ready, Merged slice]
    handBack world slice report =
        succeeded =<< stateIn world report ["handback", "implementer", "--slice", slice]
    -- At Balanced, the first pick after a child review that kept this many rows ('childFindings').
    atFirstPick kept = atReview <> [Commit, ChildReview [] kept []]
    -- The @--row@ flags of these of the child's rows, by number.
    rowFlags = concatMap (\k -> ["--row", childRow k])
    childRow k = "1.blockers." <> Text.pack (show (k :: Int))
    pickLoop rows = ["record", "pick.loop"] <> rowFlags rows
    -- The first fix line run as written, then the pick.loop it refused: its recorded lines.
    loopedAfter world fixes = do
        mapM_ (ranAsWritten world) (take 1 fixes)
        recorded <$> (succeeded =<< state world ["record", "pick.loop"])
    {- The child's three rows fixed by two fix slices, the first holding two,
    each fixer's Touches: line naming these areas, then the fix's join.
    -}
    touchedRound first second firstAreas secondAreas =
        [ fixSlice first (rowFlags [1, 2])
        , fixSlice second (rowFlags [3])
        , Record ["pick.loop"]
        , Slicing ["spawned", first]
        , Slicing ["spawned", second]
        , FixerHandback first (touching firstAreas)
        , FixerHandback second (touching secondAreas)
        , Merged first
        , Merged second
        , FixJoined
        ]
    touching areas _ = "READY\nDone.\nTouches: " <> areas <> "\n"
    -- The areas each fix's join logged, in log order.
    joinedTouches :: IORef World -> IO [Set.Set Area]
    joinedTouches world =
        ( \events ->
            [ commit.touches
            | Took _ (AnyOutcome ReviewLayer (SomeOutcome Fix _ (FixDone commit))) <-
                map (.event) events
            ]
        )
            <$> logged world

-- | From the start to @slice@, at Balanced.
atSliceStep :: [Act]
atSliceStep = Record ["fuel.set", "balanced"] : toSliceStep

-- | The slices adds and changes logged whole, in log order.
slicesLogged :: [Envelope] -> [Slice]
slicesLogged events =
    concat
        [ [s | SliceAdded s <- [e.event]] <> [s | SliceChanged s <- [e.event]]
        | e <- events
        ]
