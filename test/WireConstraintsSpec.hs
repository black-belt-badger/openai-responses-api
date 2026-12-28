{-# LANGUAGE AllowAmbiguousTypes #-}
{-# LANGUAGE OverloadedStrings #-}
{-# LANGUAGE ScopedTypeVariables #-}
{-# LANGUAGE TypeApplications #-}
module WireConstraintsSpec (spec) where

import Control.Monad (forM_)
import Data.Aeson (FromJSON, Value(..), eitherDecode, encode, object, toJSON, (.=))
import qualified Data.ByteString.Lazy as B
import Data.Either (isLeft)
import Data.Text (Text)
import qualified OpenAI.Responses as R
import Test.Hspec

expectReject :: forall a. (FromJSON a, Show a) => B.ByteString -> Expectation
expectReject raw = eitherDecode @a raw `shouldSatisfy` isLeft

spec :: Spec
spec = do
  describe "failure paths that work" $ do
    it "preserves the retry and request metadata on a malformed HTTP error" $ do
      let failure = R.httpFailure 503 (Just "req_fixture") (Just 2) (String "broken body")
      (R.httpStatus failure, R.requestId failure, R.retryAfterSeconds failure)
        `shouldBe` (503, Just "req_fixture", Just 2)
      R.errorBody failure `shouldSatisfy` isLeft
    it "never projects one nonterminal SSE data event as success" $ do
      event <- either fail pure (eitherDecode @R.ResponseStreamEvent delta)
      R.terminal event `shouldBe` Nothing
      eventBeta <- either fail pure (eitherDecode @R.BetaResponseStreamEvent delta)
      R.betaTerminal eventBeta `shouldBe` Nothing
    it "rejects every proper prefix of a terminal event even after a valid event was received" $ do
      response <- either fail pure (eitherDecode @Value completedResponse)
      let terminal = encode (object ["type" .= String "response.completed", "sequence_number" .= (2 :: Int),
                                     "stream_id" .= String "lane.1", "response" .= response])
      eitherDecode @R.ResponseStreamEvent terminal `shouldSatisfy` (not . isLeft)
      eitherDecode @R.BetaResponseStreamEvent terminal `shouldSatisfy` (not . isLeft)
      eitherDecode @R.ResponsesServerEvent terminal `shouldSatisfy` (not . isLeft)
      eitherDecode @R.BetaResponsesServerEvent terminal `shouldSatisfy` (not . isLeft)
      forM_ [0 .. B.length terminal - 1] $ \n -> do
        let interrupted = B.take n terminal
        expectReject @R.ResponseStreamEvent interrupted
        expectReject @R.BetaResponseStreamEvent interrupted
        expectReject @R.ResponsesServerEvent interrupted
        expectReject @R.BetaResponsesServerEvent interrupted
    it "preserves steering input and routing in a failure after acceptance" $ do
      let raw = "{\"type\":\"response.steer.failed\",\"sequence_number\":7,\"stream_id\":\"lane.1\",\"steer\":{\"id\":\"steer_1\",\"previous_response_id\":\"resp_1\",\"input\":[false,null,{\"bad\":42}]},\"error\":{\"type\":\"invalid_request_error\",\"code\":\"future_error\",\"message\":\"rejected\"}}"
      wanted <- either fail pure (eitherDecode @Value raw)
      case eitherDecode @R.ResponsesServerEvent raw of
        Right (R.ServerSteerFailed event) -> do
          R.responseSteerFailedEventStreamId event `shouldBe` R.Present "lane.1"
          toJSON (R.ServerSteerFailed event) `shouldBe` wanted
        _ -> expectationFailure "expected typed stable steering failure"
      case eitherDecode @R.BetaResponsesServerEvent raw of
        Right (R.BetaServerSteerFailed event) ->
          toJSON (R.BetaServerSteerFailed event) `shouldBe` wanted
        _ -> expectationFailure "expected typed beta steering failure"
    it "keeps raw rejected beta injection input for recovery" $ do
      let raw = "{\"type\":\"response.inject.failed\",\"response_id\":\"r\",\"stream_id\":\"lane.1\",\"input\":[false,null],\"sequence_number\":7,\"error\":{\"code\":\"response_not_found\",\"message\":\"gone\"}}"
      wanted <- either fail pure (eitherDecode @Value raw)
      case eitherDecode @R.BetaResponsesServerEvent raw of
        Right (R.BetaServerInjectFailed event) -> do
          R.betaResponseInjectFailedEventInput event `shouldBe` [Bool False, Null]
          toJSON (R.BetaServerInjectFailed event) `shouldBe` wanted
        _ -> expectationFailure "expected typed beta injection failure"
  describe "valid controls" $ do
    it "accepts standard base64 buffer bytes on both routes" $ do
      let raw = "{\"type\":\"content_part_buffer.append\",\"buffer_id\":\"buf\",\"data\":\"AAE=\"}"
      eitherDecode @R.ResponsesClientEvent raw `shouldSatisfy` (not . isLeft)
      eitherDecode @R.BetaResponsesClientEvent raw `shouldSatisfy` (not . isLeft)
    it "accepts a qualified name in a loaded namespace on the same three paths" $ do
      let item = search "good.name-1"
      eitherDecode @R.CreateResponse (encode (object ["input" .= [item]])) `shouldSatisfy` (not . isLeft)
      eitherDecode @R.ResponsesClientEvent (encode (object ["type" .= String "response.create", "input" .= [item]]))
        `shouldSatisfy` (not . isLeft)
      eitherDecode @R.BetaResponsesClientEvent (encode (object
        ["type" .= String "response.inject", "response_id" .= String "r", "input" .= [item]]))
        `shouldSatisfy` (not . isLeft)
    it "accepts a well-formed tunnel under the same conditions" $ do
      let raw = "{\"tools\":[{\"type\":\"mcp\",\"server_label\":\"fixture\",\"tunnel_id\":\"tunnel_0123456789abcdef0123456789abcdef\"}]}"
      eitherDecode @R.CreateResponse raw `shouldSatisfy` (not . isLeft)
      eitherDecode @R.BetaCreateResponse raw `shouldSatisfy` (not . isLeft)
  describe "boundary defects" $ do
    it "rejects non-base64 audio in a stable buffer append" $
      expectReject @R.ResponsesClientEvent invalidAppend
    it "rejects non-base64 audio in a beta buffer append" $
      expectReject @R.BetaResponsesClientEvent invalidAppend
    it "checks the loaded function name pattern in stable HTTP create" $
      expectReject @R.CreateResponse (encode (object ["input" .= [badSearch]]))
    it "checks the loaded function name pattern in stable WebSocket create" $
      expectReject @R.ResponsesClientEvent (encode (object ["type" .= String "response.create", "input" .= [badSearch]]))
    it "checks the loaded function name pattern in beta WebSocket injection" $
      expectReject @R.BetaResponsesClientEvent (encode (object
        ["type" .= String "response.inject", "response_id" .= String "r", "input" .= [badSearch]]))
    it "rejects a malformed tunnel ID as the only MCP endpoint in stable HTTP create" $
      expectReject @R.CreateResponse invalidMcp
    it "rejects a malformed tunnel ID as the only MCP endpoint in beta HTTP create" $
      expectReject @R.BetaCreateResponse invalidMcp

delta :: B.ByteString
delta = "{\"type\":\"response.output_text.delta\",\"sequence_number\":1,\"output_index\":0,\"content_index\":0,\"item_id\":\"m\",\"delta\":\"part\",\"logprobs\":[]}"

completedResponse :: B.ByteString
completedResponse = "{\"id\":\"r\",\"object\":\"response\",\"status\":\"completed\",\"access_programs\":null,\"created_at\":1,\"error\":null,\"incomplete_details\":null,\"instructions\":null,\"model\":\"fixture\",\"tools\":[],\"output\":[],\"parallel_tool_calls\":true,\"metadata\":{},\"tool_choice\":\"auto\",\"temperature\":1,\"top_p\":1}"

invalidAppend :: B.ByteString
invalidAppend = "{\"type\":\"content_part_buffer.append\",\"buffer_id\":\"buf\",\"data\":\"!!!!\"}"

badSearch :: Value
badSearch = search "bad name"

search :: Text -> Value
search name = object
  [ "type" .= String "tool_search_output", "call_id" .= String "search_1"
  , "execution" .= String "client", "tools" .= [namespace] ]
  where
    namespace = object
      [ "type" .= String "namespace", "name" .= String "crm", "description" .= String "contacts"
      , "tools" .= [object ["type" .= String "function", "name" .= name]] ]

invalidMcp :: B.ByteString
invalidMcp = "{\"tools\":[{\"type\":\"mcp\",\"server_label\":\"fixture\",\"tunnel_id\":\"tunnel_bad\"}]}"
