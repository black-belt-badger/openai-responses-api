{-# LANGUAGE OverloadedStrings #-}
module ReturnedCallerSpec (spec) where

import Data.Aeson (FromJSON, Value(..), Result(..), fromJSON, object, (.=), ToJSON, toJSON)
import qualified Data.Aeson.KeyMap as KM
import Data.Proxy (Proxy(..))
import qualified OpenAI.Responses as R
import Test.Hspec

spec :: Spec
spec = mapM_ fixture
  [ ("preserves direct callers", True, object ["type" .= String "direct"])
  , ("rejects malformed program callers", False, object ["type" .= String "program"])
  , ("preserves unfamiliar returned callers", True, object ["type" .= String "future_caller", "context" .= String "keep"])
  ]
  where
    fixture (label, valid, caller) = it label $ do
      let item = object
            [ "type" .= String "function_call_output", "id" .= String "fco_fixture"
            , "call_id" .= String "call_fixture", "output" .= String "ok"
            , "status" .= String "completed", "caller" .= caller
            ]
          snapshot = object
            [ "object" .= String "response", "id" .= String "resp_fixture"
            , "created_at" .= (1 :: Int), "access_programs" .= Null
            , "metadata" .= object [], "error" .= Null, "incomplete_details" .= Null
            , "instructions" .= Null, "temperature" .= (1 :: Int), "top_p" .= (1 :: Int)
            , "tools" .= ([] :: [Value]), "tool_choice" .= String "auto"
            , "model" .= String "fixture-model", "parallel_tool_calls" .= False
            , "output" .= [item], "status" .= String "completed"
            ]
          event = object
            [ "type" .= String "response.output_item.done", "sequence_number" .= (2 :: Int)
            , "output_index" .= (0 :: Int), "item" .= item
            ]
          socketEvent = case event of
            Object fields -> Object (KM.insert "stream_id" (String "lane.fixture") fields)
            _ -> event
      check (Proxy :: Proxy R.Response) valid "stable HTTP" snapshot
      check (Proxy :: Proxy R.BetaResponse) valid "beta HTTP" snapshot
      check (Proxy :: Proxy R.ResponseStreamEvent) valid "stable SSE" event
      check (Proxy :: Proxy R.BetaResponseStreamEvent) valid "beta SSE" event
      check (Proxy :: Proxy R.ResponsesServerEvent) valid "stable WebSocket" socketEvent
      check (Proxy :: Proxy R.BetaResponsesServerEvent) valid "beta WebSocket" socketEvent

check :: (FromJSON a, ToJSON a) => Proxy a -> Bool -> String -> Value -> Expectation
check ty valid label payload = case fromJSON payload of
  Error msg | valid -> expectationFailure (label ++ " rejected: " ++ msg)
            | otherwise -> pure ()
  Success result | valid -> toJSON (asType ty result) `shouldBe` payload
                 | otherwise -> expectationFailure (label ++ " accepted a malformed caller")
  where
    asType :: Proxy a -> a -> a
    asType _ = id
