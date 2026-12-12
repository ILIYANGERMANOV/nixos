{- | How a row of an older event type reads today (ADR 0023): the alias
table renames a type that kept its shape, the retired set names the types
that left the domain, whose rows the fold skips, and each type's upcasters
read its older payload versions as its latest. A decode takes them as a
parameter, so a test can pass a table of its own.
-}
module Data.Payload.Upcast (
    Upcasts (..),
    Upcaster (..),
    shipped,
    typeOf,
    versionOf,
    upcastFrom,
) where

import Data.Aeson (Object, Value (..))
import Data.Aeson.KeyMap qualified as KeyMap
import Data.Int (Int64)
import Data.Map.Strict (Map)
import Data.Map.Strict qualified as Map
import Data.Set (Set)
import Data.Set qualified as Set
import Data.Text (Text)
import State.Category.Flow (unqualify)

data Upcasts = Upcasts
    { aliases :: Map Text Text
    -- ^ An old type name and the name it reads as.
    , retired :: Set Text
    , upcasters :: Map Text [Upcaster]
    {- ^ By a type's name inside its scopes, its upcasters in order: the
    first reads version 1 as 2, the next 2 as 3.
    -}
    }
    deriving stock (Eq, Show)

-- | One total step of a type's payload from a version to the next.
data Upcaster
    = {- | @pick.*@ v1 to v2: a verdict keyed by the requirement's text is a
      @legacy@ one, its @requirement@ key its @text@.
      -}
      PickVerdictsByText
    | {- | @triaged@ v1 to v2: a kept finding is of category @other@; a
      dropped one's old word reads as the closed reason nearest it:
      @out_of_scope@ as @outside_diff@, and @no_rule@, @not_reproduced@ and
      @duplicate@, which name no target or evidence, as @disputed@ with
      the word as the dispute. @fixed@ and @refuted@ stay.
      -}
      TriagedWithCategory
    | {- | @gathered@ v1 to v2: a diff file's @generated@ flag is its
      @filtered@ filter, @generated@ when true, none when false.
      -}
      FilesFiltered
    | {- | @shard@ and @reviewer_planted@ v1 to v2: the @after@ key goes
      with the shards' second wave (#838).
      -}
      AfterRetired
    deriving stock (Eq, Show)

{- | What this kernel ships: @context_warned@ read as @hard_stop_crossed@,
its name while #649 was built, whose probe runs logged it; @await_reviewers.done@
retired, as the reviewers' await now goes on by itself and its row carried
nothing; @focused@, @suspended@ and @target@ retired with the chief flow, the
only one that wrote them; @tier.done@, @group.done@ and @judge.done@ retired
with the review run's steps that wrote them, which @review_plan@ and
@triage@ replace; @cleanup.done@ retired with the engineer's cleaner step
(#810), which the review's unasked-scope duty replaces; the picks',
@triaged@'s, the gathered diff's, and the shards' and planted reviewers'
upcasters.
-}
shipped :: Upcasts
shipped =
    Upcasts
        { aliases = Map.singleton "context_warned" "hard_stop_crossed"
        , retired =
            Set.fromList
                [ "await_reviewers.done"
                , "focused"
                , "suspended"
                , "target"
                , "tier.done"
                , "group.done"
                , "judge.done"
                , "cleanup.done"
                ]
        , upcasters =
            Map.fromList
                [ ("gathered", [FilesFiltered])
                , ("pick.final", [PickVerdictsByText])
                , ("pick.loop", [PickVerdictsByText])
                , ("reviewer_planted", [AfterRetired])
                , ("shard", [AfterRetired])
                , ("triaged", [TriagedWithCategory])
                ]
        }

-- | The type a stored type name reads as.
typeOf :: Upcasts -> Text -> Text
typeOf upcasts stored = Map.findWithDefault stored stored upcasts.aliases

{- | The type's payload version today, which a new row of it is written
at: from 1, one more per upcaster.
-}
versionOf :: Upcasts -> Text -> Int64
versionOf upcasts kind = 1 + fromIntegral (length (upcastersOf upcasts kind))

{- | The payload of a row of the type at this version, read at the type's
version today; none for a version under 1 or past today's.
-}
upcastFrom :: Upcasts -> Text -> Int64 -> Object -> Maybe Object
upcastFrom upcasts kind version payload
    | version < 1 || version > versionOf upcasts kind = Nothing
    | otherwise =
        Just
            ( foldl
                (flip upcast)
                payload
                (drop (fromIntegral (version - 1)) (upcastersOf upcasts kind))
            )

upcastersOf :: Upcasts -> Text -> [Upcaster]
upcastersOf upcasts kind =
    Map.findWithDefault [] (snd (unqualify kind)) upcasts.upcasters

{- | Total: a payload of another shape passes as it is, and its decode
refuses it.
-}
upcast :: Upcaster -> Object -> Object
upcast = \case
    PickVerdictsByText -> \payload -> case KeyMap.lookup "verdicts" payload of
        Just verdicts -> KeyMap.insert "verdicts" (overArray legacyVerdict verdicts) payload
        Nothing -> payload
    TriagedWithCategory -> \payload -> case (KeyMap.lookup "decision" payload, KeyMap.lookup "reason" payload) of
        (Just (String "kept"), _) -> KeyMap.insert "category" (String "other") payload
        (Just (String "dropped"), Just (String word)) -> case word of
            "out_of_scope" -> KeyMap.insert "reason" (String "outside_diff") payload
            _
                | word `elem` ["no_rule", "not_reproduced", "duplicate"] ->
                    KeyMap.insert
                        "dispute"
                        (String word)
                        (KeyMap.insert "reason" (String "disputed") payload)
                | otherwise -> payload
        _ -> payload
    FilesFiltered -> \payload -> case KeyMap.lookup "files" payload of
        Just files -> KeyMap.insert "files" (overArray filtered files) payload
        Nothing -> payload
    AfterRetired -> KeyMap.delete "after"
  where
    overArray f = \case
        Array verdicts -> Array (fmap (overObject f) verdicts)
        other -> other
    overObject f = \case
        Object verdict -> Object (f verdict)
        other -> other
    legacyVerdict verdict = case KeyMap.lookup "requirement" verdict of
        Just text ->
            KeyMap.insert "kind" (String "legacy")
                . KeyMap.insert "text" text
                $ KeyMap.delete "requirement" verdict
        Nothing -> verdict
    filtered file =
        ( case KeyMap.lookup "generated" file of
            Just (Bool True) -> KeyMap.insert "filtered" (String "generated")
            _ -> id
        )
            (KeyMap.delete "generated" file)
