-- | Where a run may work: at most one live run per worktree, whatever starts, takes over, moves or ends.
module State.Run.PlaceSpec (spec) where

import Data.Map.Strict (Map)
import Data.Map.Strict qualified as Map
import Data.Text qualified as Text
import Hedgehog (Gen, annotateShow, assert, forAll)
import Hedgehog.Gen qualified as Gen
import Hedgehog.Range qualified as Range
import State.Artifact (AbsPath)
import State.Run.Event (RunId)
import State.Run.EventGen (absolutePath, runId)
import State.Run.Place
import Test.Hspec (Spec, describe, it, shouldBe)
import Test.Hspec.Hedgehog (hedgehog)
import Text.Printf (printf)

spec :: Spec
spec = describe "State.Run.Place" $ do
    describe "relocate" $ do
        it "keeps a live run at the worktree it is at" $
            relocate r1 Live w1 w1 [Held r1 "/n1"] `shouldBe` Stays
        it "moves a live run to a worktree no live run holds" $
            relocate r1 Live w1 w2 [] `shouldBe` Moves
        it "moves a run whose worktree is gone to a new one" $
            relocate r1 Live w1 w2 [] `shouldBe` Moves
        it "refuses a worktree another live run holds, naming it" $
            relocate r1 Live w1 w2 [Held r2 "/n2"]
                `shouldBe` Refused (HeldBy (Held r2 "/n2"))
        it "refuses a run that ended, saying why" $
            relocate r1 (Ended "finished") w1 w2 [] `shouldBe` Refused (RunEnded "finished")
    describe "heldBy" $
        it "names another live run, never the run itself" $
            (heldBy r1 [Held r1 "/n1"], heldBy r2 [Held r1 "/n1"])
                `shouldBe` (Nothing, Just (Held r1 "/n1"))
    it
        "keeps at most one live run per worktree over any starts, take-overs, moves and ends"
        . hedgehog
        $ do
            ops <- forAll (Gen.list (Range.linear 0 40) genOp)
            let placed = foldl' applied Map.empty (zip [0 ..] ops)
            annotateShow placed
            assert
                ( all
                    (\w -> length [() | (Live, at) <- Map.elems placed, at == w] <= 1)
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
    Map RunId (Liveness, AbsPath) -> (Int, Op) -> Map RunId (Liveness, AbsPath)
applied placed (n, op) = case op of
    Start w -> case heldBy (idOf n) (heldAt (worktrees !! w)) of
        Nothing -> Map.insert (idOf n) (Live, worktrees !! w) placed
        Just _ -> placed
    Take k w -> case Map.lookup (idOf k) placed of
        Nothing -> placed
        Just (alive, at) -> case relocate (idOf k) alive at (worktrees !! w) (heldAt (worktrees !! w)) of
            Stays -> placed
            Moves -> Map.insert (idOf k) (alive, worktrees !! w) placed
            Refused _ -> placed
    End k -> Map.adjust (\(_, at) -> (Ended "finished", at)) (idOf k) placed
  where
    heldAt w = [Held run "/notes" | (run, (Live, at)) <- Map.toList placed, at == w]

idOf :: Int -> RunId
idOf n = runId (Text.pack (printf "%08x" n))

worktrees :: [AbsPath]
worktrees = map absolutePath ["/w0", "/w1", "/w2"]

r1, r2 :: RunId
r1 = idOf 1
r2 = idOf 2

w1, w2 :: AbsPath
w1 = absolutePath "/w1"
w2 = absolutePath "/w2"
