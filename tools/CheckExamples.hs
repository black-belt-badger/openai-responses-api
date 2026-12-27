{-# LANGUAGE AllowAmbiguousTypes #-}
{-# LANGUAGE ScopedTypeVariables #-}
{-# LANGUAGE TypeApplications #-}

-- Invoked by tools/responses.py --examples, using only the frozen document.
module Main (main) where

import Control.Monad (forM_)
import Data.Aeson (FromJSON, ToJSON, Value, eitherDecode, fromJSON, toJSON)
import qualified Data.Aeson as JSON
import qualified Data.ByteString.Lazy as B
import qualified OpenAI.Responses as R
import Test.Hspec

main :: IO ()
main = do
  fixtures <- either fail pure . eitherDecode =<< B.getContents
  hspec $ forM_ (zip [1 :: Int ..] fixtures) $ \(number, (valid, typ, name, value)) ->
    it (unwords [show number, typ, name]) (checkExample typ valid value)

checkExample :: String -> Bool -> Value -> Expectation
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
  _ -> \_ _ -> expectationFailure ("unmapped public type " ++ typ)

verify :: forall a. (FromJSON a, ToJSON a) => Bool -> Value -> Expectation
verify valid value = case fromJSON @a value of
  JSON.Error err | valid -> expectationFailure err
                 | otherwise -> pure ()
  JSON.Success parsed | valid -> toJSON parsed `shouldBe` value
                      | otherwise -> expectationFailure "accepted malformed known variant"
