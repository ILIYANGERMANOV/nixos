{- | A finished review as a report states each finding, in SARIF 2.1.0's
terms: how it stands against the earlier rounds, how bad it is, and where
the posted review shows it, or that the lead suppressed it.
-}
module State.Review.Report (
    BaselineState (..),
    Level (..),
    level,
    Shown (..),
    Reported (..),
    reported,
) where

import State.Review.Finding (
    Decision (..),
    DropReason (..),
    Finding (..),
    FindingId,
    Origin (..),
    Round,
    Severity (..),
    origin,
 )
import State.Review.Render (Hunks, Placement, placement)

{- | SARIF's @baselineState@: a finding raised this round is new; an
earlier one kept at its posted severity is unchanged, at another updated;
one fixed since is absent; one refuted or rejected still stands as posted.
-}
data BaselineState = New | Unchanged | Updated | Absent
    deriving stock (Eq, Show, Enum, Bounded)

-- | SARIF's @level@ (§3.27.10), never its @kind@: every finding is a problem.
data Level = Error | Warning | Note
    deriving stock (Eq, Show, Enum, Bounded)

level :: Severity -> Level
level = \case
    Blocker -> Error
    Major -> Error
    Minor -> Warning
    Nit -> Note

{- | Where the report shows a finding: posted where 'placement' put it, or
suppressed by the lead's drop, with its reason, and posted nowhere.
-}
data Shown = Posted Placement | Suppressed DropReason
    deriving stock (Eq, Show)

{- | A finding as the report states it. The severity is the one its level
derives from: the kept one, else the one it was raised or posted at.
-}
data Reported = Reported {baseline :: BaselineState, severity :: Severity, shown :: Shown}
    deriving stock (Eq, Show)

reported :: Hunks -> Round -> (Finding FindingId, Decision) -> Reported
reported hunks current (finding, decision) = case (origin current finding.id, decision) of
    (ThisRound, Kept kept) -> Reported New kept posted
    (ThisRound, Dropped reason) -> Reported New finding.severity (Suppressed reason)
    (Earlier _, Kept kept)
        | kept == finding.severity -> Reported Unchanged kept posted
        | otherwise -> Reported Updated kept posted
    (Earlier _, Dropped Fixed) -> Reported Absent finding.severity (Suppressed Fixed)
    (Earlier _, Dropped Refuted) -> Reported Unchanged finding.severity (Suppressed Refuted)
    (Earlier _, Dropped reason@(Rejected _)) ->
        Reported Unchanged finding.severity (Suppressed reason)
  where
    posted = Posted (placement hunks current finding)
