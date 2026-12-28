{-# LANGUAGE AllowAmbiguousTypes #-}
{-# LANGUAGE OverloadedStrings #-}
{-# LANGUAGE ScopedTypeVariables #-}
{-# LANGUAGE TypeApplications #-}
module WireConstraintsSpec (spec) where

import Control.Monad (forM_)
import Data.Aeson (FromJSON, Result(..), Value(..), eitherDecode, encode, fromJSON, object, toJSON, (.=))
import qualified Data.ByteString as BS
import qualified Data.ByteString.Lazy as B
import Data.Either (isLeft)
import Data.Text (Text)
import qualified Data.Text as T
import qualified OpenAI.Responses as R
import Test.Hspec
import Test.QuickCheck (property)

expectReject :: forall a. (FromJSON a, Show a) => B.ByteString -> Expectation
expectReject raw = eitherDecode @a raw `shouldSatisfy` isLeft

accepts :: forall a. FromJSON a => Value -> Bool
accepts value = case fromJSON @a value of
  Success _ -> True
  Error _ -> False

spec :: Spec
spec = do
  describe "request combinations from the PR 85 reviews" $ do
    let http body = [accepts @R.CreateResponse body, accepts @R.BetaCreateResponse body]
        socket fields = let body = object (("type" .= String "response.create") : fields)
                        in [accepts @R.ResponsesClientEvent body, accepts @R.BetaResponsesClientEvent body]
        video mode = "tools" .= [object ["type" .= String "video_read", "execution" .= String mode]]
        readTool mode = object ["type" .= String "video_read", "execution" .= String mode]
        reference mode = object ["type" .= String "input_video_reference", "execution" .= String mode,
                                 (if mode == "client" then "video_id" else "file_id") .= String "file1"]
        userVideo parts = object ["role" .= String "user", "content" .= parts]
        allSix fields = let compact = object (("model" .= String "fixture") : fields)
                        in http (object fields) ++ socket fields ++
                           [accepts @R.CompactResponseMethodPublicBody compact, accepts @R.BetaCompactResponseMethodPublicBody compact]
        update key entries = object ["type" .= String "configuration_update", "tools" .= object [key .= entries]]
        definition tool = object ["definition" .= tool]
        function = object ["type" .= String "function", "name" .= String "lookup",
                           "strict" .= Null, "parameters" .= object []]
    it "rejects a client-owned function alongside hosted video across all six routes" $ do
      let request mode other = ["tools" .= (readTool mode : other), "input" .= [userVideo [reference mode]]]
      allSix (request "server" []) `shouldBe` replicate 6 True
      allSix (request "client" [function]) `shouldBe` replicate 6 True
      allSix (request "server" [function]) `shouldBe` replicate 6 False
    it "checks hosted video introduced by configuration updates in beta multi-agent mode" $ do
      let check key mode enabled wanted = do
            let fields = ["multi_agent" .= object ["enabled" .= Bool enabled],
                          "input" .= [update key [definition (readTool mode)], userVideo [reference mode]]]
            accepts @R.BetaCreateResponse (object fields) `shouldBe` wanted
            accepts @R.BetaResponsesClientEvent (object (("type" .= String "response.create") : fields)) `shouldBe` wanted
      forM_ ["replace", "add"] $ \key -> do
        check key "server" True False
        check key "server" False True
        check key "client" True True
    it "tracks replacements and removals before adding a hosted video tool" $ do
      let removeFunction = update "remove" [object ["type" .= String "function", "name" .= String "lookup"]]
          hosted key = update key [definition (readTool "server")]
          actual changes = allSix ["tools" .= [function], "input" .= (changes ++ [userVideo [reference "server"]])]
      actual [hosted "add"] `shouldBe` replicate 6 False
      actual [hosted "replace"] `shouldBe` replicate 6 True
      actual [removeFunction, hosted "add"] `shouldBe` replicate 6 True
    it "restores the execution mode of a referenced tool after a replacement" $ do
      let toolSearch mode = object ["type" .= String "tool_search", "execution" .= String mode]
          restore = object ["reference" .= object ["type" .= String "tool_search"]]
          changes = [update "replace" [definition (readTool "server")], update "add" [restore]]
          actual mode = allSix ["tools" .= [toolSearch mode], "input" .= changes]
      actual "server" `shouldBe` replicate 6 True
      actual "client" `shouldBe` replicate 6 False
    it "requires a configuration update to supply reasoning, text or tools" $ do
      let actual fields = allSix ["input" .= [object (("type" .= String "configuration_update") : fields)]]
      actual [] `shouldBe` replicate 6 False
      actual ["id" .= String "update1"] `shouldBe` replicate 6 False
      actual ["reasoning" .= object ["effort" .= String "low"]] `shouldBe` replicate 6 True
      actual ["tools" .= object ["replace" .= ([] :: [Value])]] `shouldBe` replicate 6 True
    it "matches every new video reference to the tool execution mode" $
      forM_ [("server", "client"), ("client", "server")] $ \(mode, other) -> do
        let matching = reference mode
            check messages = allSix [video mode, "input" .= messages]
        check [userVideo [matching]] `shouldBe` replicate 6 True
        check [userVideo [matching], userVideo [matching, reference other]] `shouldBe` replicate 6 False
    it "allows one video_read definition across create and compact routes" $
      forM_ ["client", "server"] $ \second ->
        allSix ["tools" .= [readTool "client", readTool second]] `shouldBe` replicate 6 False
    it "requires explicit store=false and inline history for background video" $
      forM_ ["server", "client"] $ \mode -> do
        let body fields = object ([video mode, "input" .= [userVideo [reference mode]], "background" .= True] ++ fields)
        http (body ["store" .= False]) `shouldBe` [True, True]
        forM_ [[], ["store" .= True], ["store" .= Null],
               ["store" .= False, "previous_response_id" .= String "resp_prior"]] $ \fields ->
          http (body fields) `shouldBe` [False, False]
    it "checks discounted windows on stable and beta HTTP create" $ do
      let request window fields = object (("background_options" .= object ["completion_window" .= String window]) : fields)
      forM_ ["2h", "8h"] $ \window -> do
        let enabled = "background" .= True
        forM_ [[], ["background" .= False], [enabled, "stream" .= True],
               [enabled, "stream" .= Null], [enabled, "service_tier" .= String "priority"]] $ \fields ->
          http (request window fields) `shouldBe` [False, False]
        forM_ [[enabled], [enabled, "stream" .= False, "service_tier" .= String "default"]] $ \fields ->
          http (request window fields) `shouldBe` [True, True]
      http (request "soonest" []) `shouldBe` [True, True]
    it "requires the compaction trigger to be final on all six create and compact routes" $ do
      let trigger = object ["type" .= String "compaction_trigger"]
          message = object ["role" .= String "user", "content" .= String "a"]
          check items wanted = do
            let fields = ["input" .= items]
                compact = object (("model" .= String "fixture") : fields)
            http (object fields) ++ socket fields ++
              [accepts @R.CompactResponseMethodPublicBody compact, accepts @R.BetaCompactResponseMethodPublicBody compact]
              `shouldBe` replicate 6 wanted
      check [message, trigger] True
      check [trigger, message] False
      check [trigger, trigger] False
    it "rejects either video execution mode in conversations" $
      forM_ ["client", "server"] $ \mode -> do
        let fields = [video mode, "conversation" .= String "conv_1"]
        http (object fields) ++ socket fields `shouldBe` replicate 4 False
    it "rejects only hosted video reads with beta multi-agent enabled" $ do
      let check :: Text -> Bool -> Bool -> Expectation
          check mode enabled wanted = do
            let fields = [video mode, "multi_agent" .= object ["enabled" .= enabled]]
            accepts @R.BetaCreateResponse (object fields) `shouldBe` wanted
            accepts @R.BetaResponsesClientEvent (object (("type" .= String "response.create") : fields)) `shouldBe` wanted
      check "server" True False
      check "server" False True
      check "client" True True

  describe "transport error and recovery payloads" $ do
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
  describe "accepted wire values" $ do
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
  describe "malformed wire values" $ do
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

  describe "inline media data URLs" $ do
    let check valid expected result
          | valid = (toJSON <$> result) `shouldBe` Success expected
          | otherwise = case result of
              Error _ -> pure ()
              Success _ -> expectationFailure ("accepted malformed media in " ++ show expected)
        input valid payload = do
          let audio = object ["type" .= String "input_audio", "audio_url" .= String ("data:audio/wav;base64," <> payload)]
              message = object ["role" .= String "user", "content" .= [audio]]
              body = object ["input" .= [message]]
              command = object ["type" .= String "response.create", "input" .= [message]]
          check valid audio (fromJSON @R.InputAudioUrlParam audio)
          check valid body (fromJSON @R.CreateResponse body)
          check valid body (fromJSON @R.BetaCreateResponse body)
          check valid command (fromJSON @R.ResponsesClientEvent command)
          check valid command (fromJSON @R.BetaResponsesClientEvent command)
        replay valid payload = do
          let audio = object ["start_seconds" .= Number 0, "audio_url" .= String ("data:audio/wav;base64," <> payload)]
              frame = object ["timestamp_seconds" .= Number 0, "image_url" .= String ("data:image/png;base64," <> payload)]
              item = object ["type" .= String "video_read_call_output", "call_id" .= String "c",
                             "execution" .= String "client", "status" .= String "completed",
                             "output" .= object ["audio" .= audio]]
          check valid item (fromJSON @R.VideoReadCallOutputItemParam item)
          check valid item (fromJSON @R.BetaVideoReadCallOutputItemParam item)
          check valid frame (fromJSON @R.VideoFrameParam frame)
    it "preserves literal and escaped padding on a mono 8 kHz WAV in create and video replay" $ do
      let wav = "UklGRvAAAABXQVZFZm10IBAAAAABAAEAQB8AAIA+AAACABAAZGF0Ycw" <> T.replicate 276 "A"
      forM_ ["=", "%3D", "%3d"] $ \padding -> do
        input True (wav <> padding)
        replay True (wav <> padding)
    it "preserves literal plus signs and decodes escapes throughout the payload" $
      forM_ ["A%2b%2F+", "+%2f8%3D", "A%51%3D%3d"] $ \payload -> do
        input True payload
        replay True payload
    it "requires a literal initial base64 character only on video media" $ do
      input True "%41AE%3D"
      replay False "%41AE%3D"
    it "rejects malformed, double-encoded and non-base64 escapes" $
      forM_ ["AAE%", "AAE%3", "AAE%3G", "AAE%253D", "AAE%21", "AAE%FF", "AB%3D%3D"] $ \payload -> do
        input False payload
        replay False payload
    it "checks escape syntax even for image URLs with only a URI constraint" $ do
      let image suffix = object ["type" .= String "input_image", "detail" .= String "auto",
                                 "image_url" .= String ("data:image/png;base64,AAE" <> suffix)]
      accepts @R.InputImageContent (image "%3D") `shouldBe` True
      forM_ ["%", "%3", "%GG", "%3D%"] $ \bad ->
        accepts @R.InputImageContent (image bad) `shouldBe` False

  describe "independent WebSocket audio appends" $ do
    let append bytes = object
          ["type" .= String "content_part_buffer.append", "buffer_id" .= String "buf", "data" .= String bytes]
        check valid bytes = do
          accepts @R.ResponsesClientEvent (append bytes) `shouldBe` valid
          accepts @R.BetaResponsesClientEvent (append bytes) `shouldBe` valid
    it "checks the alphabet, padding and pad bits for each chunk" $ do
      forM_ ["AA==", "AAE=", "+/8=", "AAAA"] (check True)
      forM_ ["", "AA", "AB==", "AAB=", "-_8=", "AA==AA==", "AA==\n", "AAE%3D", "AA%3D%3D",
             "data:audio/wav;base64,AA=="]
        (check False)
    it "checks decoded bytes even when encoded lengths agree at 256 KiB" $ do
      let prefix = T.replicate 87381 "AAAA" -- 262143 decoded zero bytes
      check True (prefix <> "AA==")
      check False (prefix <> "AAA=")
      check False (prefix <> "AAAA")
      check False (prefix <> "AAAAAA==")
      let chunk size = R.bufferAppend "buf" R.Omitted (BS.replicate size 0)
      (toJSON <$> chunk 262144) `shouldBe` Just (append (prefix <> "AA=="))
      chunk 262145 `shouldBe` Nothing
      chunk 0 `shouldBe` Nothing
    it "builds a named append from raw bytes for both routes" $ do
      let raw = BS.pack [251, 255]
          command = R.bufferAppend "buf" (R.Present "s.1") raw
          expected = object ["type" .= String "content_part_buffer.append", "buffer_id" .= String "buf",
                             "stream_id" .= String "s.1", "data" .= String "+/8="]
      (toJSON . R.ClientContentPartBufferAppend <$> command) `shouldBe` Just expected
      (toJSON . R.BetaClientContentPartBufferAppend <$> command) `shouldBe` Just expected
      R.bufferAppend "" R.Omitted raw `shouldBe` Nothing
      R.bufferAppend (T.replicate 33 "x") R.Omitted raw `shouldBe` Nothing
      R.bufferAppend "buf" (R.Present "bad lane") raw `shouldBe` Nothing
    it "accepts arbitrary nonempty short byte sequences in either envelope" $ property $ \bytes ->
      let raw = BS.pack (0 : bytes)
      in case R.bufferAppend "buf" R.Omitted raw of
        Nothing -> False
        Just event -> let value = toJSON event in
          accepts @R.ResponsesClientEvent value && accepts @R.BetaResponsesClientEvent value

  describe "schema-specific identifiers and formats" $ do
    it "distinguishes qualified loaded names from ordinary namespace functions" $
      forM_ [("a_b-9", True, True), ("a.b", True, False), (T.replicate 128 "x", True, True),
             (T.replicate 129 "x", False, False), ("", False, False), ("a\n", False, False),
             ("a\r", False, False), ("ø", False, False)] $ \(name, loaded, ordinary) -> do
        let member = object ["type" .= String "function", "name" .= name]
            result = search name
            body = object ["input" .= [result]]
            command = object ["type" .= String "response.create", "input" .= [result]]
            inject = object ["type" .= String "response.inject", "response_id" .= String "r", "input" .= [result]]
        accepts @R.FunctionToolParam member `shouldBe` ordinary
        accepts @R.CreateResponse body `shouldBe` loaded
        accepts @R.BetaCreateResponse body `shouldBe` loaded
        accepts @R.ResponsesClientEvent command `shouldBe` loaded
        accepts @R.BetaResponsesClientEvent command `shouldBe` loaded
        accepts @R.BetaResponsesClientEvent inject `shouldBe` loaded
    it "checks every supplied tunnel and server URI, including when another endpoint is valid" $ do
      let base = ["type" .= String "mcp", "server_label" .= String "server"]
          url = "server_url" .= String "https://example.invalid/mcp?x=%20"
          tunnel suffix = "tunnel_id" .= String ("tunnel_" <> suffix)
          good = tunnel (T.replicate 32 "z")
          check fields valid = do
            let tool = object (base ++ fields)
            accepts @R.RequestTool tool `shouldBe` valid
            accepts @R.ResponseContextTool tool `shouldBe` valid
            accepts @R.ToolSearchOutputTool tool `shouldBe` valid
            accepts @R.RequestReplayTool tool `shouldBe` valid
            accepts @R.RequestConfigurationToolDefinition tool `shouldBe` valid
      check [good] True
      check [url] True
      forM_ [T.replicate 31 "a", T.replicate 33 "a", T.replicate 32 "Z", T.replicate 32 "é"] $ \bad ->
        check [url, tunnel bad] False
      forM_ ["", "relative/path", "not a URI", "https://example.invalid/%zz"] $ \bad ->
        check [good, "server_url" .= String bad] False
    it "checks reference labels, hosted file IDs, review targets and nullable namespaces" $ do
      let label v = object ["type" .= String "mcp", "server_label" .= String v]
          video v = object ["type" .= String "input_video_reference", "execution" .= String "server", "file_id" .= String v]
          target v = object ["review_target" .= v]
          result v = object ["type" .= String "function_call_output", "output" .= String "", "namespace" .= v]
      accepts @R.McpToolRefParam (label "s_1") `shouldBe` True
      forM_ ["", "9name", "a.b"] $ \bad -> accepts @R.McpToolRefParam (label bad) `shouldBe` False
      accepts @R.HostedVideoReferenceParam (video "file-X_0") `shouldBe` True
      accepts @R.HostedVideoReferenceParam (video "xfile-X") `shouldBe` False
      accepts @R.MisalignmentErrorDetailsResource (target (String "id._~:-7")) `shouldBe` True
      accepts @R.MisalignmentErrorDetailsResource (target (String "id/7")) `shouldBe` False
      accepts @R.MisalignmentErrorDetailsResource (target Null) `shouldBe` True
      accepts @R.FunctionCallOutputItemParam (result Null) `shouldBe` True
      accepts @R.FunctionCallOutputItemParam (result (String "a.b")) `shouldBe` False
    it "enforces format names without inspecting the caller's JSON schema" $ do
      let schema name = object ["type" .= String "json_schema", "name" .= String name,
                                "schema" .= object ["example" .= String "bad name"]]
          preset n = object ["personality" .= T.replicate n "é"]
      accepts @R.TextResponseFormatJsonSchema (schema (T.replicate 64 "x")) `shouldBe` True
      forM_ ["", "a.b", T.replicate 65 "x"] $ \bad ->
        accepts @R.TextResponseFormatJsonSchema (schema bad) `shouldBe` False
      accepts @R.TokenCountsBody (preset 64) `shouldBe` True
      accepts @R.BetaTokenCountsBody (preset 65) `shouldBe` False
    it "counts UTF-8 bytes for video IDs and checks the full inline payload" $ do
      let ref ident = object ["type" .= String "input_video_reference", "execution" .= String "client",
                              "video_id" .= String ident]
          call ident = object ["type" .= String "video_metadata_call", "execution" .= String "client",
                               "call_id" .= String "c", "id" .= String "v", "video_id" .= String ident]
          frame url = object ["timestamp_seconds" .= Number 0, "image_url" .= String url]
          audio url = object ["type" .= String "input_audio", "audio_url" .= String url]
          limit = T.replicate 32 "é"
      forM_ [(limit, True), (limit <> "x", False)] $ \(ident, valid) -> do
        accepts @R.ClientVideoReferenceParam (ref ident) `shouldBe` valid
        accepts @R.VideoMetadataCallItemParam (call ident) `shouldBe` valid
      accepts @R.VideoFrameParam (frame " data:image/png;x=1;BASE64, AQ==") `shouldBe` True
      accepts @R.VideoFrameParam (frame "data:image/png;broken;base64,AQ==") `shouldBe` False
      accepts @R.VideoFrameParam (frame "data:image/png;base64,AA!!") `shouldBe` False
      accepts @R.InputAudioParam (audio "data:audio/x-wav;base64,AQ==") `shouldBe` True
      forM_ ["data:audio/wav;base64,!!!!", "data:audio/wav;,AA==", "data:audio/wav;base64,"] $ \bad ->
        accepts @R.InputAudioParam (audio bad) `shouldBe` False
    it "accepts explicit zero offsets only on input and requires real UTC timestamps" $ do
      let clock t = object ["type" .= String "clock_call_output", "id" .= String "i",
                            "call_id" .= String "c", "output" .= String t]
          stamp = "2024-02-29T11:22:33.123"
      forM_ [(stamp <> "Z", True, True), (stamp <> "+00:00", True, False),
             (stamp <> "+01:00", False, False), ("2025-02-29T00:00:00Z", False, False),
             ("Z", False, False)] $ \(time, input, output) -> do
        accepts @R.ClockCallOutputItemParam (clock time) `shouldBe` input
        accepts @R.ClockCallOutput (clock time) `shouldBe` output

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
