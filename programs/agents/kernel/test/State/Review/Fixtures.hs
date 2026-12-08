-- | The review domain's values from a test's literals, which always parse.
module State.Review.Fixtures (
    path,
    line,
    no,
    round',
    findingId,
    rid,
    text,
) where

import Data.Maybe (fromMaybe)
import Data.Text (Text)
import Numeric.Natural (Natural)
import State.Requirement.Id (RequirementId, parseRequirementId)
import State.Review.Finding (
    FindingId,
    FindingNo,
    Line,
    Path,
    Round,
    findingNoFrom,
    lineFrom,
    parseFindingId,
    parsePath,
    roundFrom,
 )
import State.Step.Artifact (NonBlank, parseNonBlank)

path :: Text -> Path
path = known . parsePath

line :: Natural -> Line
line = known . lineFrom

no :: Natural -> FindingNo
no = known . findingNoFrom

round' :: Natural -> Round
round' = known . roundFrom

findingId :: Text -> FindingId
findingId = known . parseFindingId

rid :: Text -> RequirementId
rid = known . parseRequirementId

text :: Text -> NonBlank
text = known . parseNonBlank

known :: Maybe a -> a
known = fromMaybe (error "a test's literal parses")
