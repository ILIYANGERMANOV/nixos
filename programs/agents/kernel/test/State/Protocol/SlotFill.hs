{- | A fix line's agent-only slots filled as an agent fills them, so the
line runs as written: a free-text value holds a space, which a quoted slot
keeps one word.
-}
module State.Protocol.SlotFill (fill, filler) where

import Data.Text (Text)
import State.Protocol.Record (Slot (..), fillWith)

-- | The line with each slot filled by 'filler'.
fill :: Text -> Text
fill = fillWith (Just . filler)

-- | A value an agent would give the slot.
filler :: Slot -> Text
filler = \case
    WhySlot -> "it is so"
    AnswerSlot -> "yes please"
    CostSlot -> "an hour"
    BriefSlot -> "do the thing"
    TextSlot -> "it must hold"
    QuestionSlot -> "which one, a or b?"
    TitleSlot -> "a title"
    -- A task's, slice's and epic's id, and a group's reviewer's.
    IdSlot -> "G9"
    BranchSlot -> "feat-x"
    ShaSlot -> "0123456789abcdef0123456789abcdef01234567"
    PrSlot -> "https://github.com/o/r/pull/1"
    SeqSlot -> "3"
    NotesSlot -> "/tmp/notes-x/"
    RequirementsSlot -> "/tmp/notes-x/requirements.md"
    RunSlot -> "0a1b2c3d"
    OwnerSlot -> "o"
    RepoSlot -> "r"
    SlugSlot -> "s"
    PathSlot -> "/tmp/notes-x/plan one.md"
    BaseSlot -> "main"
    FuelSlot -> "balanced"
    TierSlot -> "code"
    DecisionSlot -> "kept:minor:bug:potential"
    CheckSlot -> "ci / build"
    UrlSlot -> "https://github.com/o/r/issues/1"
    VerdictSlot -> "met"
    StateSlot -> "plan"
    DropReasonSlot -> "outside_diff"
    LaneSlot -> "blockers"
