module State.RoleSpec (spec) where

import Data.Either (isRight)
import Data.Type.Equality ((:~:) (..))
import State.Category.Effect (Eff (..), Handler (..))
import State.Category.Flow (Effects, Flow (Handle), Shape (HandleS))
import State.Category.Graph (graph)
import State.Category.Ty (TyOf (..))
import State.Flow.Block (agree)
import State.Flow.Combinator (ParallelS)
import State.Flow.Role.Architect (ArchitectS)
import State.Flow.Role.Engineer (EngineerS)
import State.Flow.Role.TenX (TenXS)
import State.Role (
    AgentRole (..),
    RoleDef (..),
    Rung (..),
    SomeFlow (..),
    flowOut,
    role,
 )
import Test.Hspec (Spec, describe, it, shouldBe, shouldSatisfy)

spec :: Spec
spec = describe "State.Role" $ do
    describe "RoleDef" $ do
        it "leads a flow that ends in a plan, not a PR" $ do
            let planner =
                    RoleDef
                        (AgentRole "planner")
                        (SomeFlow (Handle AskHandler (Handle PickHandler agree)))
                        Lead
            flowOut planner.flow `shouldBe` Plan
            case planner.flow of
                SomeFlow flow -> graph flow `shouldSatisfy` isRight

        it
            "keeps the engineer's and the 10x's flows ending in a PR, the architect's in its child engineers' PRs, the review's in findings"
            $ map (flowOut . (.flow) . role) [minBound .. maxBound]
                `shouldBe` [PR, PR, List PR, Findings]

    describe "Effects"
        $ it
            "each registered flow raises picks and questions, one that ships or forks PRs its waits, a forked engineer its questions and waits, a root none: checked as this module compiles"
        $ do
            effectsRaised `shouldBe` (Refl, Refl, Refl, Refl)
            rootsHandled `shouldBe` (Refl, Refl, Refl)

{- | The effects each registered flow's body leaves to its handlers. The 10x
and the architect fork handled engineers: their picks are their own, their
questions and waits bubble up to the forking flow.
-}
effectsRaised ::
    ( Effects EngineerS :~: '[PickE, AskE, AwaitE]
    , Effects TenXS :~: '[PickE, AskE, AwaitE]
    , Effects ArchitectS :~: '[PickE, AskE, AwaitE]
    , Effects (ParallelS (HandleS PickE EngineerS)) :~: '[AskE, AwaitE]
    )
effectsRaised = (Refl, Refl, Refl, Refl)

-- | A registered flow, at the root, leaves nothing: its principal answers its questions, its waits settle there.
rootsHandled ::
    ( Effects (HandleS AskE (HandleS AwaitE (HandleS PickE EngineerS))) :~: '[]
    , Effects (HandleS AskE (HandleS AwaitE (HandleS PickE TenXS))) :~: '[]
    , Effects (HandleS AskE (HandleS AwaitE (HandleS PickE ArchitectS))) :~: '[]
    )
rootsHandled = (Refl, Refl, Refl)
