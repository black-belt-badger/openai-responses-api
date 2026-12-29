{-# LANGUAGE AllowAmbiguousTypes #-}
{-# LANGUAGE ScopedTypeVariables #-}
{-# LANGUAGE TypeApplications #-}

-- Invoked by tools/responses.py --examples, using only the frozen document.
module Main (main) where

import Control.Monad (unless, when)
import Data.Aeson (FromJSON, ToJSON, Value, eitherDecode, fromJSON, toJSON)
import qualified Data.Aeson as JSON
import qualified Data.ByteString.Lazy as B
import qualified OpenAI.Responses as R
import System.Exit (die)
import System.IO (hPutStrLn, stderr)

main :: IO ()
main = do
  fixtures <- either fail pure . eitherDecode =<< B.getContents
  when (null fixtures) (die "empty fixture set")
  let failures =
        [ unwords [show number, typ, name ++ ":", reason]
        | (number, (valid, typ, name, value)) <- zip [1 :: Int ..] fixtures
        , Left reason <- [checkExample typ valid value]
        ]
      positives = length [() | (True, _, _, _) <- fixtures]
      negatives = length fixtures - positives
  mapM_ (hPutStrLn stderr) failures
  putStrLn $ show positives ++ " positive, " ++ show negatives ++ " negative fixtures checked"
  unless (null failures) (die (show (length failures) ++ " fixture(s) failed"))

checkExample :: String -> Bool -> Value -> Either String ()
checkExample typ = case typ of
  "CreateResponse" -> verify @R.CreateResponse
  "BetaCreateResponse" -> verify @R.BetaCreateResponse
  "Response" -> verify @R.Response
  "BetaResponse" -> verify @R.BetaResponse
  "DeletedResponse" -> verify @R.DeletedResponse
  "ResponseItemList" -> verify @R.ResponseItemList
  "BetaResponseItemList" -> verify @R.BetaResponseItemList
  "TokenCountsBody" -> verify @R.TokenCountsBody
  "BetaTokenCountsBody" -> verify @R.BetaTokenCountsBody
  "TokenCountsResource" -> verify @R.TokenCountsResource
  "CompactResponseMethodPublicBody" -> verify @R.CompactResponseMethodPublicBody
  "BetaCompactResponseMethodPublicBody" -> verify @R.BetaCompactResponseMethodPublicBody
  "CompactResource" -> verify @R.CompactResource
  "BetaCompactResource" -> verify @R.BetaCompactResource
  "ErrorResponse" -> verify @R.ErrorResponse
  "ResponseStreamEvent" -> verify @R.ResponseStreamEvent
  "BetaResponseStreamEvent" -> verify @R.BetaResponseStreamEvent
  "ResponsesClientEvent" -> verify @R.ResponsesClientEvent
  "BetaResponsesClientEvent" -> verify @R.BetaResponsesClientEvent
  "ResponsesServerEvent" -> verify @R.ResponsesServerEvent
  "BetaResponsesServerEvent" -> verify @R.BetaResponsesServerEvent
  "OutputItem" -> verify @R.OutputItem
  "BetaOutputItem" -> verify @R.BetaOutputItem
  "Tool" -> verify @R.Tool
  "ItemResource" -> verify @R.ItemResource
  "BetaItemResource" -> verify @R.BetaItemResource
  "ItemField" -> verify @R.ItemField
  "BetaItemField" -> verify @R.BetaItemField
  "Annotation" -> verify @R.Annotation
  "OutputMessageContent" -> verify @R.OutputMessageContent
  "ReturnedInputContent" -> verify @R.ReturnedInputContent
  "OutputContent" -> verify @R.OutputContent
  _ -> \_ _ -> Left ("unmapped public type " ++ typ)

verify :: forall a. (FromJSON a, ToJSON a) => Bool -> Value -> Either String ()
verify valid value = case fromJSON @a value of
  JSON.Error err | valid -> Left err
                 | otherwise -> pure ()
  JSON.Success parsed
    | not valid -> Left "accepted malformed known variant"
    | toJSON parsed == value -> Right ()
    | otherwise -> Left ("round-trip mismatch: expected " ++ show value ++ ", got " ++ show (toJSON parsed))
