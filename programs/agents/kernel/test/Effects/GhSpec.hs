{- | GraphQL queries through the real interpreter, with a stub @gh@ first on
PATH: it records the arguments it got and answers as the test scripts it.
-}
module Effects.GhSpec (spec) where

import Control.Exception (bracket)
import Data.Aeson (Value (Null), encode, object, (.=))
import Data.ByteString.Lazy.Char8 qualified as LBS
import Data.List.NonEmpty (NonEmpty (..))
import Data.Text (Text)
import Data.Text qualified as Text
import Effectful (runEff)
import Effectful.Exception (try)
import Effects.Gh (GhOutage (..), graphql, runGhIO)
import State.Review.Gather (GraphQl (..), gatherQuery, similarPrsQuery)
import State.Step.Artifact (PrAddress (..), Repo (..), Sha (..))
import System.Directory (getPermissions, setOwnerExecutable, setPermissions)
import System.Environment (getEnv, setEnv)
import System.FilePath ((</>))
import System.IO.Temp (withSystemTempDirectory)
import Test.Hspec (Spec, around, describe, it, shouldBe)

spec :: Spec
spec = describe "Effects.Gh" $ around withStubDir $ do
    it
        "sends a Gather query as gh api graphql, the number as an integer, and reads the reply"
        $ \dir -> do
            let query = gatherQuery (PrAddress (Repo "acme" "api") 42)
            stubGh dir (answering reply)

            got <- runEff (runGhIO (graphql query))

            argv <- argvOf dir
            (got, argv)
                `shouldBe` ( reply
                           ,
                               [ "api"
                               , "graphql"
                               , "-f"
                               , "query=" <> Text.unpack query.document
                               , "-f"
                               , "owner=acme"
                               , "-f"
                               , "name=api"
                               , "-F"
                               , "number=42"
                               ]
                           )

    it "sends each similar commit's sha as a string variable" $ \dir -> do
        let query = similarPrsQuery (Repo "acme" "api") (Sha hexA :| [Sha hexB])
        stubGh dir (answering reply)

        _ <- runEff (runGhIO (graphql query))

        argv <- argvOf dir
        drop 4 argv
            `shouldBe` [ "-f"
                       , "owner=acme"
                       , "-f"
                       , "name=api"
                       , "-f"
                       , "c0=" <> Text.unpack hexA
                       , "-f"
                       , "c1=" <> Text.unpack hexB
                       ]

    it "throws an outage with gh's stderr when gh fails" $ \dir -> do
        stubGh dir "echo 'HTTP 502: Bad Gateway' >&2\nexit 1\n"

        got <-
            runEff
                ( runGhIO
                    (try @GhOutage (graphql (gatherQuery (PrAddress (Repo "acme" "api") 42))))
                )

        either (\(GhOutage why) -> Just why) (const Nothing) got
            `shouldBe` Just "gh api graphql: HTTP 502: Bad Gateway\n"

    it "throws an outage when gh's reply is no JSON" $ \dir -> do
        stubGh dir "echo 'not json'\n"

        got <-
            runEff
                ( runGhIO
                    (try @GhOutage (graphql (gatherQuery (PrAddress (Repo "acme" "api") 42))))
                )

        either
            (\(GhOutage why) -> Just (Text.takeWhile (/= ':') (Text.drop 16 why)))
            (const Nothing)
            got
            `shouldBe` Just "a reply that is no JSON"

    it "returns a partial reply, data with errors, though gh exits 1 on it" $ \dir -> do
        stubGh dir (answering partial <> "echo 'gh: Could not resolve' >&2\nexit 1\n")

        got <-
            runEff (runGhIO (graphql (gatherQuery (PrAddress (Repo "acme" "api") 42))))

        got `shouldBe` partial

    it "throws an outage with gh's stderr on a request error, which has no data" $ \dir -> do
        stubGh
            dir
            ( answering
                (object ["errors" .= [object ["message" .= ("undefinedField" :: Text)]]])
                <> "echo 'gh: undefinedField' >&2\nexit 1\n"
            )

        got <- outageOf

        got `shouldBe` Just "gh api graphql: gh: undefinedField\n"

    it "throws an outage with gh's stderr when data is null" $ \dir -> do
        stubGh
            dir
            ( answering
                (object ["data" .= Null, "errors" .= [object ["message" .= ("down" :: Text)]]])
                <> "echo 'gh: down' >&2\nexit 1\n"
            )

        got <- outageOf

        got `shouldBe` Just "gh api graphql: gh: down\n"
  where
    outageOf =
        either (\(GhOutage why) -> Just why) (const Nothing)
            <$> runEff
                ( runGhIO
                    (try @GhOutage (graphql (gatherQuery (PrAddress (Repo "acme" "api") 42))))
                )

-- | A reply as GitHub shapes one.
reply :: Value
reply =
    object
        [ "data"
            .= object
                [ "repository"
                    .= object ["pullRequest" .= object ["body" .= ("Adds a limiter." :: Text)]]
                ]
        ]

{- | A partial reply as gh 2.106 printed one: @data@ with the field that
failed null, and the execution error naming it by @path@.
-}
partial :: Value
partial =
    object
        [ "data" .= object ["repository" .= object ["pullRequest" .= Null]]
        , "errors"
            .= [ object
                    [ "type" .= ("NOT_FOUND" :: Text)
                    , "path" .= ["repository", "pullRequest" :: Text]
                    , "message" .= ("Could not resolve" :: Text)
                    ]
               ]
        ]

hexA, hexB :: Text
hexA = Text.replicate 40 "a"
hexB = Text.replicate 40 "b"

-- | A stub body that prints this reply and exits 0.
answering :: Value -> String
answering value = "cat <<'EOF'\n" <> LBS.unpack (encode value) <> "\nEOF\n"

{- | A temp dir first on PATH for the test, PATH restored after. The suite
runs its items one at a time, so no other item sees the stub.
-}
withStubDir :: (FilePath -> IO ()) -> IO ()
withStubDir test = withSystemTempDirectory "state-gh" $ \dir ->
    bracket (getEnv "PATH") (setEnv "PATH") $ \path -> do
        setEnv "PATH" (dir <> ":" <> path)
        test dir

{- | A @gh@ in the dir that writes its arguments to @argv@, each ended by a
NUL, then runs this body.
-}
stubGh :: FilePath -> String -> IO ()
stubGh dir body = do
    let gh = dir </> "gh"
    writeFile
        gh
        ( "#!/bin/sh\nfor a in \"$@\"; do printf '%s\\0' \"$a\"; done > '" <> dir
            </> "argv" <> "'\n" <> body
        )
    getPermissions gh >>= setPermissions gh . setOwnerExecutable True

argvOf :: FilePath -> IO [String]
argvOf dir = splitNul <$> readFile (dir </> "argv")
  where
    splitNul s = case break (== '\0') s of
        ("", "") -> []
        (arg, rest) -> arg : splitNul (drop 1 rest)
