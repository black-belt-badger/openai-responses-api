{-# LANGUAGE AllowAmbiguousTypes #-}
{-# LANGUAGE OverloadedStrings #-}
{-# LANGUAGE ScopedTypeVariables #-}
{-# LANGUAGE TypeApplications #-}
module CandidateBoundarySpec (spec) where

import Data.Aeson (FromJSON, Result(..), Value(..), eitherDecode, encode, fromJSON, object, toJSON, (.=))
import Data.Aeson.Types (Pair)
import qualified Data.ByteString.Lazy as B
import Data.Either (isLeft)
import qualified OpenAI.Responses as R
import Test.Hspec

accepts :: forall a. FromJSON a => Value -> Bool
accepts value = case fromJSON @a value of
  Success _ -> True
  Error _ -> False

sixRoutes :: [Pair] -> [Bool]
sixRoutes fields =
  [ accepts @R.CreateResponse http, accepts @R.BetaCreateResponse http
  , accepts @R.ResponsesClientEvent socket, accepts @R.BetaResponsesClientEvent socket
  , accepts @R.CompactResponseMethodPublicBody compact, accepts @R.BetaCompactResponseMethodPublicBody compact
  ]
  where
    http = object fields
    socket = object (("type" .= String "response.create") : fields)
    compact = object (("model" .= String "fixture") : fields)

videoResult :: [Int] -> Value
videoResult seconds =
  object ["type" .= String "video_read_call_output", "call_id" .= String "c", "execution" .= String "client",
          "status" .= String "completed", "output" .= object ["frames" .= map frame seconds]]
  where
    frame n = object ["timestamp_seconds" .= n, "image_url" .= String
      "data:image/png;base64,iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+aESsAAAAASUVORK5CYII="]

configChange :: Value -> Value
configChange remove = object ["type" .= String "configuration_update", "tools" .= object
  ["add" .= [object ["definition" .= object
    ["type" .= String "function", "name" .= String "lookup", "strict" .= Null, "parameters" .= object []]]],
   "remove" .= [object ["type" .= String "function", "name" .= remove]]]]

completion :: Value -> B.ByteString
completion problem = encode $ object
  ["type" .= String "response.completed", "sequence_number" .= (2 :: Int), "response" .= object
    ["object" .= String "response", "id" .= String "resp", "created_at" .= (1 :: Int),
     "model" .= String "fixture", "access_programs" .= Null, "metadata" .= object [],
     "temperature" .= Null, "top_p" .= (1 :: Int), "parallel_tool_calls" .= False,
     "instructions" .= Null, "tools" .= ([] :: [Value]), "tool_choice" .= String "auto",
     "status" .= String "completed", "incomplete_details" .= Null, "error" .= problem, "output" .= ([] :: [Value])]]

stableSseFinished :: B.ByteString -> Bool
stableSseFinished payload = case eitherDecode @R.ResponseStreamEvent payload of
  Right event | Just (R.Finished _) <- R.terminal event -> True
  _ -> False

betaSseFinished :: B.ByteString -> Bool
betaSseFinished payload = case eitherDecode @R.BetaResponseStreamEvent payload of
  Right event | Just (R.Finished _) <- R.betaTerminal event -> True
  _ -> False

stableSocketFinished :: B.ByteString -> Bool
stableSocketFinished payload = case eitherDecode @R.ResponsesServerEvent payload of
  Right (R.ServerStream e) | Just (R.Finished _) <- R.terminal (R.asStreamEvent (R.socketPayload e)) -> True
  _ -> False

betaSocketFinished :: B.ByteString -> Bool
betaSocketFinished payload = case eitherDecode @R.BetaResponsesServerEvent payload of
  Right (R.BetaServerStream e) | Just (R.Finished _) <- R.betaTerminal (R.betaAsStreamEvent (R.betaSocketPayload e)) -> True
  _ -> False

spec :: Spec
spec = do
  it "keeps diagnostics for a malformed HTTP 429 body" $ do
    let h = R.httpFailure 429 (Just "req_test") (Just 4) (object ["error" .= object ["message" .= (7 :: Int)]])
    (R.httpStatus h, R.requestId h, R.retryAfterSeconds h) `shouldBe` (429, Just "req_test", Just 4)
    R.errorBody h `shouldSatisfy` isLeft
  it "keeps an explicit null error code on an HTTP error" $ do
    let body = object ["error" .= object ["type" .= String "rate_limit_error", "message" .= String "slow down",
                                         "param" .= Null, "code" .= Null]]
    fmap toJSON (R.errorBody (R.httpFailure 429 Nothing Nothing body)) `shouldBe` Right body
  it "allows add and remove for different functions" $
    sixRoutes ["input" .= [configChange (String "old")]] `shouldBe` replicate 6 True
  it "rejects add and remove for the same function in one update" $
    sixRoutes ["input" .= [configChange (String "lookup")]] `shouldBe` replicate 6 False
  it "allows strictly increasing frame timestamps" $
    sixRoutes ["input" .= [videoResult [0,1]]] `shouldBe` replicate 6 True
  it "rejects descending frame timestamps" $
    sixRoutes ["input" .= [videoResult [1,0]]] `shouldBe` replicate 6 False
  it "rejects duplicate frame timestamps" $
    sixRoutes ["input" .= [videoResult [1,1]]] `shouldBe` replicate 6 False
  let finished payload = map ($ payload) [stableSseFinished, betaSseFinished, stableSocketFinished, betaSocketFinished]
  it "projects a clean completion on SSE and WebSockets" $
    finished (completion Null) `shouldBe` replicate 4 True
  it "never reports success for a delta followed by a truncated final payload" $ do
    let full = completion Null
        delta = "{\"type\":\"response.output_text.delta\",\"sequence_number\":1,\"item_id\":\"i\",\"output_index\":0,\"content_index\":0,\"delta\":\"part\",\"logprobs\":[]}"
    case eitherDecode @R.ResponseStreamEvent delta of
      Right event -> R.terminal event `shouldBe` Nothing
      Left err -> expectationFailure err
    let cut = B.init full
    eitherDecode @R.ResponseStreamEvent cut `shouldSatisfy` isLeft
    eitherDecode @R.BetaResponseStreamEvent cut `shouldSatisfy` isLeft
    eitherDecode @R.ResponsesServerEvent cut `shouldSatisfy` isLeft
    eitherDecode @R.BetaResponsesServerEvent cut `shouldSatisfy` isLeft
    finished cut `shouldBe` replicate 4 False
  it "never reports success for a completion carrying a model failure" $
    finished (completion (object ["code" .= String "server_error", "message" .= String "model failed"]))
      `shouldBe` replicate 4 False
  it "preserves raw invalid steering input and omits the unallocated steer ID" $ do
    let raw = "{\"type\":\"response.steer.failed\",\"sequence_number\":7,\"steer\":{\"previous_response_id\":\"resp\",\"input\":[false,null]},\"error\":{\"type\":\"invalid_request_error\",\"code\":\"invalid_input\",\"message\":\"rejected\"}}"
    case eitherDecode @R.ResponsesServerEvent raw of
      Right event@(R.ServerSteerFailed _) -> Right (toJSON event) `shouldBe` eitherDecode @Value raw
      _ -> expectationFailure "expected typed stable steering failure"
    case eitherDecode @R.BetaResponsesServerEvent raw of
      Right event@(R.BetaServerSteerFailed _) -> Right (toJSON event) `shouldBe` eitherDecode @Value raw
      _ -> expectationFailure "expected typed beta steering failure"
  it "requires an active video tool for a fresh video reference" $ do
    let video = object ["type" .= String "input_video_reference", "execution" .= String "client",
                        "video_id" .= String "clip1"]
        fields = ["input" .= [object ["role" .= String "user", "content" .= [video]]],
                  "tools" .= ([] :: [Value])]
    sixRoutes fields `shouldBe` replicate 6 False
    sixRoutes (("previous_response_id" .= String "resp_prior") : fields) `shouldBe` replicate 6 True
