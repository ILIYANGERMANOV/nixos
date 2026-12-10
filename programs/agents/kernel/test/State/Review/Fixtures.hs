-- | The review domain's values from a test's literals, which always parse.
module State.Review.Fixtures (
    path,
    line,
    no,
    round',
    findingId,
    concernId,
    rid,
    text,
    prUrl,
    bareRun,
    findingAt,
    known,
    reviewFacts,
) where

import Data.Aeson (Value)
import Data.Aeson qualified as Aeson
import Data.Aeson.KeyMap qualified as KeyMap
import Data.Map.Strict qualified as Map
import Data.Maybe (fromMaybe)
import Data.Text (Text)
import Numeric.Natural (Natural)
import State.Requirement.Id (RequirementId, parseRequirementId)
import State.Review.Finding (
    ConcernId,
    Finding (..),
    FindingId,
    FindingNo,
    Line,
    Location,
    Path,
    Round,
    Severity,
    findingNoFrom,
    lineFrom,
    parseConcernId,
    parseFindingId,
    parsePath,
    roundFrom,
 )
import State.Review.Render (RunFacts (..))
import State.Review.Report (Format (Json), ReviewReport, printed)
import State.Step.Artifact (NonBlank, Url (..), knownNonBlank)

-- | The PR every review fixture is on.
prUrl :: Url
prUrl = Url "https://github.com/o/r/pull/1"

-- | A run's facts with no reviewer span, no time passed and no tokens known.
bareRun :: RunFacts
bareRun = RunFacts {reviewers = Map.empty, wallTime = 0, reviewerTokens = Nothing}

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

concernId :: Text -> ConcernId
concernId = known . parseConcernId

rid :: Text -> RequirementId
rid = known . parseRequirementId

text :: Text -> NonBlank
text = knownNonBlank

{- | A finding with the id, at the location, of the severity. Its texts match
the golden payload's, @test/golden/payload/finding.json@.
-}
findingAt :: Text -> Location -> Severity -> Finding FindingId
findingAt fid location severity =
    Finding
        (findingId fid)
        location
        severity
        (text "the limiter resets on restart")
        (text "its count lives in memory")
        (text "keep the count in the store")

known :: Maybe a -> a
known = fromMaybe (error "a test's literal parses")

-- | The verdict, shortfalls and coverage the report's JSON states.
reviewFacts :: ReviewReport -> Maybe Value
reviewFacts report = do
    Aeson.Object json <- Aeson.decodeStrictText (printed Json report)
    pure
        ( Aeson.Object
            ( KeyMap.filterWithKey
                (\key _ -> key `elem` ["verdict", "shortfalls", "coverage"])
                json
            )
        )
