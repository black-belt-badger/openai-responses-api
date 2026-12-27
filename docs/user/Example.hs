{-# LANGUAGE OverloadedStrings #-}

-- Run with stack exec -- runghc -package=openai-responses-api docs/user/Example.hs
module Main (main) where

import Data.Aeson (eitherDecode, encode)
import qualified Data.ByteString.Lazy.Char8 as B
import qualified OpenAI.Responses as R

main :: IO ()
main = do
  let tool = (R.mkFunctionTool "lookup" (Just mempty))
        { R.functionToolStrict = R.Present (Just False) }
      request = (R.textCreate "fixture-model" "Look up the opening time")
        { R.createResponseTools = R.Present [R.RequestToolFunction tool] }
      socket = (R.socketCreate "fixture-model" (R.ResponsesWebSocketInputText "Look up the opening time"))
        { R.responsesClientEventResponseCreateTools = R.Present [R.RequestToolFunction tool] }
  B.putStrLn (encode (R.body (R.requestParts (R.Create request))))
  B.putStrLn (encode (R.ClientCreate socket))
  -- A synthetic reply to either first turn. Never execute arbitrary model output.
  previous <- either fail pure (eitherDecode reply)
  case R.responseOutput previous of
    [R.OutputItemFunctionCall call] | R.functionToolCallName call == "lookup" -> do
      B.putStrLn (encode (R.continueFunction previous call "09:00"))
      B.putStrLn (encode (R.ClientCreate (R.socketContinueFunction previous call "09:00")))
    _ -> fail "expected one lookup call"

reply :: B.ByteString
reply = "{\"object\":\"response\",\"id\":\"resp_A\",\"status\":\"completed\",\
  \\"created_at\":1,\"access_programs\":null,\"metadata\":{},\"error\":null,\
  \\"incomplete_details\":null,\"instructions\":null,\"temperature\":1,\"top_p\":1,\
  \\"tools\":[],\"tool_choice\":\"auto\",\"model\":\"fixture-model\",\"parallel_tool_calls\":false,\
  \\"output\":[{\"type\":\"function_call\",\"id\":\"item_B\",\"call_id\":\"call_C\",\
  \\"name\":\"lookup\",\"arguments\":\"{}\"}]}"
