-- | Where a run may work: at most one live run per worktree, whatever starts, takes over, moves or ends.
module State.Run.PlaceSpec (spec) where

import Control.Monad (when)
import Data.Foldable (for_)
import Data.Map.Strict (Map)
import Data.Map.Strict qualified as Map
import Data.Text qualified as Text
import Hedgehog (Gen, annotateShow, assert, forAll, (===))
import Hedgehog.Gen qualified as Gen
import Hedgehog.Range qualified as Range
import State.Artifact (AbsPath, absPathText)
import State.Run.Ask (Link (..), Parent (..), Principal (..))
import State.Run.Event (RunId, Stop (..), StopReason (..))
import State.Run.EventGen (
    absolutePath,
    genAbsPath,
    genPrincipal,
    genRunId,
    genShape,
    runId,
 )
import State.Run.Fold (Standing (..))
import State.Run.Id (runIdText)
import State.Run.Place
import System.FilePath (takeDirectory, takeFileName, (</>))
import Test.Hspec (Spec, describe, it, shouldBe)
import Test.Hspec.Hedgehog (hedgehog)
import Text.Printf (printf)

spec :: Spec
spec = describe "State.Run.Place" $ do
    describe "relocate" $ do
        it "keeps a live run at the worktree it is at" $
            relocate r1 RunActive w1 w1 [Held r1 "/n1"] `shouldBe` Stays
        it "moves a live run to a worktree no live run holds" $
            relocate r1 RunActive w1 w2 [] `shouldBe` Moves
        it "refuses a worktree another live run holds, naming it" $
            relocate r1 RunActive w1 w2 [Held r2 "/n2"]
                `shouldBe` Refused (HeldBy (Held r2 "/n2"))
        it "refuses a stopped run, naming it and its stop, wherever it goes" $
            [relocate r1 (RunStopped stop) w1 top [] | top <- [w1, w2]]
                `shouldBe` replicate 2 (Refused (Stopped r1 stop))
        it "refuses a finished run, wherever it goes" $
            [relocate r1 RunFinished w1 top [] | top <- [w1, w2]]
                `shouldBe` replicate 2 (Refused Finished)
    describe "heldBy" $
        it "names another live run, never the run itself" $
            (heldBy r1 [Held r1 "/n1"], heldBy r2 [Held r1 "/n1"])
                `shouldBe` (Nothing, Just (Held r1 "/n1"))
    describe "place" $ do
        it "starts any run at a worktree no live run holds" . hedgehog $ do
            principal <- forAll genPrincipal
            place principal Nothing === Here
        it "gives a parent's child its own worktree where the parent holds this one"
            . hedgehog
            $ do
                (parent, shape, plan) <-
                    forAll ((,,) <$> genParent <*> genShape <*> Gen.enumBounded)
                place (ByRole parent shape plan) (Just (Held parent.run "/n")) === Own
        it "gives a caller's child its own worktree, whoever holds this one" . hedgehog $ do
            (shape, held) <- forAll ((,) <$> genShape <*> genHeld)
            place (ByCaller shape) (Just held) === Own
        it "refuses a parent's child where another run holds the worktree, naming it"
            . hedgehog
            $ do
                (parent, shape, plan) <-
                    forAll ((,,) <$> genParent <*> genShape <*> Gen.enumBounded)
                held <- forAll (Gen.filter ((/= parent.run) . (.run)) genHeld)
                place (ByRole parent shape plan) (Just held) === Refuse held
        it "refuses the user's run where a live run holds the worktree, naming it"
            . hedgehog
            $ do
                (shape, held) <- forAll ((,) <$> genShape <*> genHeld)
                place (ByUser shape) (Just held) === Refuse held
    describe "childWorktree" $ do
        it "puts a minted id's worktree in the state home's worktrees" $
            childWorktree (StateHome (absolutePath "/home/u/.local/state/state")) r1
                `shouldBe` Just (absolutePath "/home/u/.local/state/state/worktrees/00000001")
        it "places none for an id that would leave the worktrees dir" $
            map (childWorktree home . runId) ["..", ".", "a/b"]
                `shouldBe` [Nothing, Nothing, Nothing]
        it "keeps each run's worktree in the state home's worktrees, its own name"
            . hedgehog
            $ do
                (at, run) <- forAll ((,) <$> genAbsPath <*> genRunId)
                for_ (childWorktree (StateHome at) run) $ \path -> do
                    takeDirectory (absPathText path) === absPathText at </> "worktrees"
                    takeFileName (absPathText path) === Text.unpack (runIdText run)
        it "gives distinct runs distinct worktrees" . hedgehog $ do
            (a, b) <- forAll ((,) <$> genRunId <*> genRunId)
            when (a /= b) $
                case (childWorktree home a, childWorktree home b) of
                    (Just pa, Just pb) -> assert (pa /= pb)
                    _ -> pure ()
    describe "ownWorktreeGoes" $ do
        it "keeps a live run's worktree, whatever its lead did" $
            map (`ownWorktreeGoes` RunActive) [minBound .. maxBound]
                `shouldBe` [False, False, False]
        it
            "keeps an over run's worktree while its lead works on, to hand back from there"
            $ map (ownWorktreeGoes LeadWorks) [RunFinished, RunStopped stop]
                `shouldBe` [False, False]
        it "removes an over run's worktree once its lead hands back or ends" $
            [ ownWorktreeGoes lead standing
            | lead <- [LeadHandsBack, LeadEnded]
            , standing <- [RunFinished, RunStopped stop]
            ]
                `shouldBe` [True, True, True, True]
    it
        "keeps at most one live run per worktree over any starts, take-overs, moves and ends"
        . hedgehog
        $ do
            ops <- forAll (Gen.list (Range.linear 0 40) genOp)
            let placed = foldl' applied Map.empty (zip [0 ..] ops)
            annotateShow placed
            assert
                ( all
                    (\w -> length [() | (RunActive, at) <- Map.elems placed, at == w] <= 1)
                    worktrees
                )

-- | A start of a new run, a take-over or move of one, or its end.
data Op = Start Int | Take Int Int | End Int
    deriving stock (Show)

genOp :: Gen Op
genOp =
    Gen.choice
        [ Start <$> index
        , Take <$> Gen.int (Range.linear 0 40) <*> index
        , End <$> Gen.int (Range.linear 0 40)
        ]
  where
    index = Gen.int (Range.linear 0 (length worktrees - 1))

-- | Each op as the shell decides it: a start by 'heldBy', a take-over or move by 'relocate'.
applied ::
    Map RunId (Standing, AbsPath) -> (Int, Op) -> Map RunId (Standing, AbsPath)
applied placed (n, op) = case op of
    Start w -> case heldBy (idOf n) (heldAt (worktrees !! w)) of
        Nothing -> Map.insert (idOf n) (RunActive, worktrees !! w) placed
        Just _ -> placed
    Take k w -> case Map.lookup (idOf k) placed of
        Nothing -> placed
        Just (alive, at) -> case relocate (idOf k) alive at (worktrees !! w) (heldAt (worktrees !! w)) of
            Stays -> placed
            Moves -> Map.insert (idOf k) (alive, worktrees !! w) placed
            Refused _ -> placed
    End k -> Map.adjust (\(_, at) -> (RunFinished, at)) (idOf k) placed
  where
    heldAt w = [Held run "/notes" | (run, (RunActive, at)) <- Map.toList placed, at == w]

stop :: Stop
stop = Stop Failed "no access"

idOf :: Int -> RunId
idOf n = runId (Text.pack (printf "%08x" n))

worktrees :: [AbsPath]
worktrees = map absolutePath ["/w0", "/w1", "/w2"]

r1, r2 :: RunId
r1 = idOf 1
r2 = idOf 2

home :: StateHome
home = StateHome (absolutePath "/state")

genHeld :: Gen Held
genHeld = Held <$> genRunId <*> pure "/notes"

genParent :: Gen Parent
genParent = (`Parent` Direct) <$> genRunId

w1, w2 :: AbsPath
w1 = absolutePath "/w1"
w2 = absolutePath "/w2"
