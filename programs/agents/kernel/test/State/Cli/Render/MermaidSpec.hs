module State.Cli.Render.MermaidSpec (spec) where

import Data.List (nub)
import Data.Text (Text)
import Data.Text qualified as Text
import State.Category.Flow (Flow (..), Group (..), Runner (..))
import State.Category.Graph (graph)
import State.Category.Ty (NotSum)
import State.Cli.Render.Mermaid (mermaid)
import State.Flow.Combinator (parallel)
import State.Flow.Role.Architect (architect)
import State.Flow.Role.Chief (chief)
import State.Flow.Role.Engineer (engineer)
import State.Flow.Role.Review (reviewRun)
import State.Flow.Role.TenX (tenX)
import State.Flow.Triage (triaged)
import State.FlowName (FlowName (..))
import State.Golden (golden)
import State.Step.Build (Sing (..))
import State.Step.Fan qualified as Fan
import State.Step.Review (Sing (..))
import State.Step.Ship (Sing (..))
import Test.Hspec (Spec, describe, it, shouldBe, shouldSatisfy)

spec :: Spec
spec = describe "State.Cli.Render.Mermaid" $ do
    it "draws the engineer flow" $
        golden "engineer.mmd" (render engineer)

    it "draws the 10x flow" $
        golden "10x.mmd" (render tenX)

    it "draws the architect flow" $
        golden "architect.mmd" (render architect)

    it "draws the review flow" $
        golden "review.mmd" (render reviewRun)

    it "draws the chief flow" $
        golden "chief.mmd" (render chief)

    it "draws a flow that branches, one edge per summand" $
        golden "triage.mmd" (render triaged)

    it "declares a scoped state by an id Mermaid takes, labelled with its name" $
        render (Scope "s" (Do SimplifyPR) :> Do FixPR)
            `shouldBe` Text.unlines
                [ "stateDiagram-v2"
                , "  direction TB"
                , "  state \"s/simplify_pr\" as s__simplify_pr"
                , "  [*] --> s__simplify_pr"
                , "  s__simplify_pr --> fix_pr: done"
                , "  fix_pr --> [*]: done"
                ]

    it "classes a scheduler, a sub-flow and a join, after the edges" $
        render
            ( parallel implementers (Do ImplementSlice)
                :> Do Implement
                :> Fork reviews reviewRun
                :> Await reviews
                :> Do Judged
            )
            `shouldBe` Text.unlines
                [ "stateDiagram-v2"
                , "  direction TB"
                , "  [*] --> implement_slice"
                , "  implement_slice --> implementers: each_done"
                , "  implement_slice --> implement_slice: spawned"
                , "  implementers --> implement: done"
                , "  implementers --> implementers: handed_back"
                , "  implement --> spawn_review: done"
                , "  spawn_review --> review: spawned"
                , "  review --> judged: done"
                , "  review --> review: handed_back"
                , "  judged --> [*]: done"
                , "  classDef scheduler fill:#dbeafe,stroke:#2563eb,stroke-width:2px,color:#1e3a8a"
                , "  classDef subflow stroke:#9333ea,stroke-width:3px,stroke-dasharray:6 4"
                , "  classDef join fill:#fde68a,stroke:#b45309,stroke-width:2px,color:#451a03"
                , "  class implement_slice,implementers scheduler"
                , "  class spawn_review,review subflow"
                , "  class implement,judged join"
                ]

    it "classes each state of every flow at most once, and only its own states" $
        mapM_
            ((`shouldSatisfy` classedOnceAmongOwn) . Text.lines)
            [render engineer, render tenX, render architect, render reviewRun, render chief]
  where
    implementers = Group Fan.implementers (Agents Fan.implementer)
    reviews = Group "review" (ChildRuns ReviewFlow)

{- | Every state a @class@ line names is a state an edge line names, and no
state is in two @class@ lines.
-}
classedOnceAmongOwn :: [Text] -> Bool
classedOnceAmongOwn rendered = all (`elem` states) classed && nub classed == classed
  where
    classed =
        [ state
        | line <- rendered
        , Just rest <- [Text.stripPrefix "  class " line]
        , state <- Text.splitOn "," (Text.takeWhile (/= ' ') rest)
        ]
    states =
        [ state
        | line <- rendered
        , let (from, arrow) = Text.breakOn " --> " line
        , Just to <- [Text.stripPrefix " --> " arrow]
        , state <- [Text.strip from, Text.takeWhile (/= ':') to]
        ]

render :: (NotSum i, NotSum o) => Flow s i e o -> Text
render = either (Text.pack . show) mermaid . graph
