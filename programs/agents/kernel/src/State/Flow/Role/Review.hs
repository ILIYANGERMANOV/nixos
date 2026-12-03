{- | The review flow, led by the review-lead: on a PR or a diff from a base,
at the Fuel given it, it tiers the diff with its facts, groups the
requirements, which seeds the locked reviewers ("State.Review.Seed"), forks
a reviewer per locked lane and per group, judges their findings once every
reviewer is done and hands back once. It stands alone or runs as a child;
the engineer's own review is the 'Diff' block of "State.Flow.Block".
-}
module State.Flow.Role.Review (reviewRun, ReviewRunS) where

import State.Category.Flow (Flow (..), Group (..), Runner (..), Shape (..))
import State.Category.Ty (TyOf (..))
import State.Flow.Combinator (ParallelS, parallel)
import State.Step.Fan qualified as Fan
import State.Step.Fuel (FuelStep (Fuel), Sing (Fuel))
import State.Step.ReviewRun (ReviewRunStep (..), Sing (..))

reviewRun :: Flow ReviewRunS 'Ctx 'Nothing 'Findings
reviewRun =
    Do Fuel
        :> Do TierS
        :> Do GroupS
        :> parallel reviewers (Do ReviewGroup)
        :> Do Judge
        :> Do HandBack
  where
    -- The run's reviewers: the await waits on them too ('Fan.awaitedNamed').
    reviewers = Group Fan.reviewAgents (Agents Fan.reviewer)

type ReviewRunS =
    DoS Fuel
        :>> DoS TierS
        :>> DoS GroupS
        :>> ParallelS (DoS ReviewGroup)
        :>> DoS Judge
        :>> DoS HandBack
