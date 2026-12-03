{- | The review flow, led by the review-lead: on a PR or a diff from a base,
at the Fuel given it, it tiers the diff with its facts, groups the
requirements, which seeds the locked reviewers ("State.Review.Seed"),
awaits its reviewers, judges their findings and hands back once. It stands
alone or runs as a child; the engineer's own review is the 'Diff' block of
"State.Flow.Block".
-}
module State.Flow.Role.Review (reviewRun, ReviewRunS) where

import State.Category.Flow (Flow (..), Shape (..))
import State.Category.Ty (TyOf (..))
import State.Step.Fuel (FuelStep (Fuel), Sing (Fuel))
import State.Step.ReviewRun (ReviewRunStep (..), Sing (..))

reviewRun :: Flow ReviewRunS 'Ctx 'Nothing 'Findings
reviewRun =
    Do Fuel
        :> Do TierS
        :> Do GroupS
        :> Do AwaitReviewers
        :> Do Judge
        :> Do HandBack

type ReviewRunS =
    DoS Fuel
        :>> DoS TierS
        :>> DoS GroupS
        :>> DoS AwaitReviewers
        :>> DoS Judge
        :>> DoS HandBack
