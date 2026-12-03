{- | The engineer's slices end to end over the test doubles: the lead draws
them, @state next@ sends their implementers, and @implement@ ends only once
every slice is merged.
-}
module State.Cli.Shell.SliceSpec (spec) where

import Data.Text qualified as Text
import State.Cli.Shell.World
import Test.Hspec (
    Spec,
    before,
    describe,
    expectationFailure,
    it,
    shouldBe,
    shouldContain,
    shouldNotContain,
 )

spec :: Spec
spec = describe "the engineer's slices over the doubles" $ before newWorld $ do
    it
        "ends implement only once all three are merged, S3 sent only after S1 and S2 merged"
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
                           , "slice.done -> implement"
                           , "slice_spawned -> implement"
                           , "slice_spawned -> implement"
                           , "slice_handed_back -> implement"
                           , "slice_merged -> implement"
                           , "slice_handed_back -> implement"
                           , "slice_merged -> implement"
                           , "slice_spawned -> implement"
                           , "slice_handed_back -> implement"
                           , "slice_merged -> implement"
                           , "implement.done -> skip_refactor"
                           , "skip_refactor.skip -> review"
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
  where
    spawnOf slice = "SPAWN implementer --slice " <> slice <> " background: yes"
    sentDoneMerged slice = [Slicing ["spawned", slice], SliceHandback slice ready, Merged slice]
    handBack world slice report =
        succeeded =<< stateIn world report ["handback", "implementer", "--slice", slice]

-- | From the start to @slice@, at Balanced.
atSliceStep :: [Act]
atSliceStep = Record ["fuel.set", "balanced"] : toSliceStep
