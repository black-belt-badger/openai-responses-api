{-# LANGUAGE OverloadedStrings #-}
{-# LANGUAGE TypeApplications #-}
module ProtocolSpec (spec) where

import Control.Monad (forM_)
import Data.Aeson (FromJSON, Result(..), Value(..), decode, eitherDecode, fromJSON, object, toJSON, (.=))
import qualified Data.Aeson.KeyMap as KM
import Data.Bifunctor (first)
import qualified Data.ByteString.Lazy.Char8 as B
import Data.Either (isLeft)
import Data.List.NonEmpty (NonEmpty(..))
import qualified Data.Text as T
import qualified OpenAI.Responses as R
import Test.Hspec

wire :: FromJSON a => B.ByteString -> IO a
wire = either fail pure . eitherDecode

-- Share the same JSON value across decoders, including the 10 MiB fixtures.
accepted :: Result a -> Bool
accepted (Success _) = True
accepted (Error _) = False

checkCreate :: Bool -> Value -> Expectation
checkCreate valid item = do
  let body = object ["input" .= [item]]
      command = object ["type" .= String "response.create", "input" .= [item]]
  accepted (fromJSON @R.CreateResponse body) `shouldBe` valid
  accepted (fromJSON @R.BetaCreateResponse body) `shouldBe` valid
  accepted (fromJSON @R.ResponsesClientEvent command) `shouldBe` valid
  accepted (fromJSON @R.BetaResponsesClientEvent command) `shouldBe` valid

inject :: [Value] -> Value
inject items = object ["type" .= String "response.inject", "response_id" .= String "r", "input" .= items]

buffer :: Value
buffer = object ["type" .= String "content_part_buffer_reference", "buffer_id" .= String "buf_1"]

searchResult :: T.Text -> [Value] -> Value
searchResult mode tools = object
  [ "type" .= String "tool_search_output", "call_id" .= String "c"
  , "execution" .= String mode, "tools" .= tools ]

-- Independent JSON, including the inherited required fields in Response.
snapshot :: B.ByteString -> B.ByteString -> B.ByteString -> B.ByteString -> B.ByteString
snapshot status err details items = B.concat
  [ "{\"object\":\"response\",\"id\":\"opaque/resp\",\"created_at\":123.5,"
  , "\"model\":\"fixture\",\"access_programs\":null,\"metadata\":{},"
  , "\"temperature\":null,\"top_p\":1,\"parallel_tool_calls\":false,"
  , "\"instructions\":null,\"tools\":[],\"tool_choice\":\"auto\","
  , "\"status\":\"", status, "\",\"error\":", err, ",\"incomplete_details\":", details
  , ",\"output\":", items, "}"
  ]

mixed :: B.ByteString
mixed = "[{\"type\":\"message\",\"id\":\"m\",\"role\":\"assistant\",\"status\":\"completed\",\
  \\"content\":[{\"type\":\"output_text\",\"text\":\"a\",\"annotations\":[],\"logprobs\":[]},\
  \{\"type\":\"refusal\",\"refusal\":\"no\"},{\"type\":\"later\",\"payload\":[1,null]}]},\
  \{\"type\":\"function_call\",\"id\":\"item\",\"call_id\":\"call_X\",\"name\":\"lookup\",\"arguments\":\"{}\"},\
  \{\"type\":\"future\",\"value\":{\"x\":false}}]"

streamed :: B.ByteString -> B.ByteString -> B.ByteString
streamed tag value = B.concat
  ["{\"sequence_number\":5,\"type\":\"response.", tag, "\",\"response\":", value, "}"]

-- A bad field must fail the whole known event, even on a named socket lane.
checkReply :: Bool -> Value -> Expectation
checkReply valid reply = do
  let fields = ["type" .= String "response.completed", "sequence_number" .= Number 1, "response" .= reply]
      event = object fields
      socket = object (("stream_id" .= String "lane-1") : fields)
      check expected result
        | valid = (toJSON <$> result) `shouldBe` Success expected
        | otherwise = accepted result `shouldBe` False
  check reply (fromJSON @R.Response reply)
  check reply (fromJSON @R.BetaResponse reply)
  check event (fromJSON @R.ResponseStreamEvent event)
  check event (fromJSON @R.BetaResponseStreamEvent event)
  check socket (fromJSON @R.ResponsesServerEvent socket)
  check socket (fromJSON @R.BetaResponsesServerEvent socket)

spec :: Spec
spec = do
  describe "media inputs" $ do
    let http item = "{\"input\":[" <> item <> "]}"
        socket item = "{\"type\":\"response.create\",\"input\":[" <> item <> "]}"
        message part = "{\"id\":\"item_1\",\"role\":\"user\",\"content\":[" <> part <> "]}"
        buffered = message "{\"type\":\"content_part_buffer_reference\",\"buffer_id\":\"buf_1\"}"
        metadata execution output = "{\"type\":\"video_metadata_call_output\",\"call_id\":\"call_1\","
          <> execution <> "\"output\":" <> output <> "}"

    it "keeps untagged audio messages with IDs as typed media in both HTTP requests" $ do
      let raw = message "{\"type\":\"input_audio\",\"file_id\":\"file_1\"}"
      audio <- wire @R.ResponsesAudioUserMessage raw
      let file = R.InputAudioParamInputAudioFileParam (R.mkInputAudioFileParam "file_1")
      R.responsesAudioUserMessageContent audio `shouldBe` [R.ResponsesUserInputContentInputAudioParam file]
      Just (toJSON audio) `shouldBe` decode raw
      stable <- wire @R.CreateResponse (http raw)
      beta <- wire @R.BetaCreateResponse (http raw)
      R.createResponseInput stable `shouldBe` R.Present
        (R.InputParamMediaItems [R.ResponsesAudioInputItemResponsesAudioUserMessage audio])
      R.betaCreateResponseInput beta `shouldBe` R.Present
        (R.BetaInputParamMediaItems [R.BetaResponsesAudioInputItemResponsesAudioUserMessage audio])

    it "routes untagged buffer messages with IDs to the WebSocket user message constructors" $ do
      stable <- wire @R.ResponsesClientEventResponseCreate (socket buffered)
      beta <- wire @R.BetaResponsesClientEventResponseCreate (socket buffered)
      case R.responsesClientEventResponseCreateInput stable of
        R.Present (R.ResponsesWebSocketInputSocketItems [R.ResponsesWebSocketInputItemResponsesWebSocketUserMessage m]) ->
          Just (toJSON m) `shouldBe` decode buffered
        other -> expectationFailure (show other)
      case R.betaResponsesClientEventResponseCreateInput beta of
        R.Present (R.BetaResponsesWebSocketInputSocketItems [R.BetaResponsesWebSocketInputItemResponsesWebSocketUserMessage m]) ->
          Just (toJSON m) `shouldBe` decode buffered
        other -> expectationFailure (show other)

    it "rejects malformed audio and socket-only buffers even when the HTTP message has an ID" $ do
      forM_ [message "{\"type\":\"input_audio\"}", buffered] $ \item -> do
        eitherDecode @R.CreateResponse (http item) `shouldSatisfy` isLeft
        eitherDecode @R.BetaCreateResponse (http item) `shouldSatisfy` isLeft

    it "still decodes bare IDs as item references" $ do
      let ref = "{\"id\":\"item_1\"}"
      wire @R.InputItem ref `shouldReturn` R.InputItemItemReferenceParam (R.mkItemReferenceParam "item_1")
      wire @R.BetaInputItem ref `shouldReturn` R.BetaInputItemItemReferenceParam (R.mkBetaItemReferenceParam "item_1")

    it "accepts video metadata diagnostics with client, omitted or server execution" $ do
      forM_ ["\"execution\":\"client\",", "", "\"execution\":\"server\","] $ \execution -> do
        let item = metadata execution "\"video unavailable\""
        stable <- wire @R.VideoMetadataCallOutputItemParam item
        beta <- wire @R.BetaVideoMetadataCallOutputItemParam item
        R.videoMetadataCallOutputItemParamOutput stable `shouldBe`
          R.VideoMetadataCallOutputItemParamOutputText "video unavailable"
        R.betaVideoMetadataCallOutputItemParamOutput beta `shouldBe`
          R.BetaVideoMetadataCallOutputItemParamOutputText "video unavailable"
        body <- wire (http item)
        command <- wire (socket item)
        (toJSON <$> wire @R.CreateResponse (http item)) `shouldReturn` body
        (toJSON <$> wire @R.BetaCreateResponse (http item)) `shouldReturn` body
        (toJSON <$> wire @R.ResponsesClientEvent (socket item)) `shouldReturn` command
        (toJSON <$> wire @R.BetaResponsesClientEvent (socket item)) `shouldReturn` command

    it "requires source_fps on client metadata objects, including when execution is omitted" $ do
      let output fps = "{\"width\":640,\"height\":480,\"duration_seconds\":10,\"has_audio\":false" <> fps <> "}"
          server = metadata "\"execution\":\"server\"," (output "")
      forM_ ["\"execution\":\"client\",", ""] $ \execution -> do
        checkCreate False =<< wire (metadata execution (output ""))
        checkCreate False =<< wire (metadata execution (output ",\"source_fps\":null"))
        checkCreate True =<< wire (metadata execution (output ",\"source_fps\":24"))
      checkCreate True =<< wire server
      video <- wire @R.VideoInputItemParam server
      Just (toJSON video) `shouldBe` decode server

  describe "assistant replay" $ do
    let message role parts = object
          [ "type" .= String "message", "id" .= String "msg_1", "role" .= String role
          , "status" .= String "completed", "content" .= (parts :: [Value]) ]
        refusal = object ["type" .= String "refusal", "refusal" .= String "no"]
        answer annotations = object
          [ "type" .= String "output_text", "text" .= String "answer", "logprobs" .= ([] :: [Value])
          , "annotations" .= (annotations :: [Value]), "extra" .= Bool True ]
        future = object ["type" .= String "future", "data" .= [Null, Bool True]]

    it "rejects known input parts in the assistant output branch" $ do
      forM_ [ [buffer], [object ["type" .= String "input_audio"]]
            , [object ["type" .= String "input_audio", "file_id" .= String "file_1"]]
            , [refusal, object ["type" .= String "input_video_reference", "execution" .= String "client",
                                "video_id" .= String "v"]]
            , [refusal, object ["type" .= String "input_image"]]
            ] $ \parts -> checkCreate False (message "assistant" parts)

    it "still accepts ordinary input text in an assistant message" $
      checkCreate True (message "assistant" [object ["type" .= String "input_text", "text" .= String "hi"]])

    it "preserves unfamiliar parts on replies and reports them before encoding either replay" $ do
      forM_ [ ([buffer], buffer), ([future], future), ([answer [], future], future)
            , ([refusal, future, buffer], future)
            , ([answer [future]], future), ([answer [buffer]], buffer) ] $ \(parts, bad) -> do
        let reply = message "assistant" parts
        (toJSON <$> fromJSON @R.OutputItem reply) `shouldBe` Success reply
        (toJSON <$> fromJSON @R.BetaOutputItem reply) `shouldBe` Success reply
        (first Object . R.replayMessage <$> fromJSON reply) `shouldBe` Success (Left bad)
        (first Object . R.betaReplayMessage <$> fromJSON reply) `shouldBe` Success (Left bad)
        checkCreate False reply

    it "replays text, annotations and refusals through both HTTP and socket encoders" $ do
      let citation = object ["type" .= String "file_path", "file_id" .= String "f", "index" .= Number 0]
          reply = object
            [ "id" .= String "m", "type" .= String "message", "role" .= String "assistant"
            , "content" .= [answer [citation], refusal], "phase" .= Null, "status" .= String "completed"
            , "agent" .= object ["agent_name" .= String "worker"], "extra" .= Number 7 ]
          convert (Success (Right x)) = pure x
          convert other = fail (show other)
      stable <- convert (R.replayMessage <$> fromJSON reply)
      beta <- convert (R.betaReplayMessage <$> fromJSON reply)
      R.betaReplayMessageAgent beta `shouldBe` R.Present (Just (R.mkBetaAgentTag "worker"))
      let item = R.InputItemItem (R.ItemMessage stable)
          betaItem = R.BetaInputItemItem (R.BetaItemMessage beta)
          request = R.mkCreateResponse { R.createResponseInput = R.Present (R.InputParamItems [item]) }
          betaRequest = R.mkBetaCreateResponse { R.betaCreateResponseInput = R.Present (R.BetaInputParamItems [betaItem]) }
          command = R.ClientCreate R.mkResponsesClientEventResponseCreate
            { R.responsesClientEventResponseCreateInput = R.Present (R.ResponsesWebSocketInputItems [item]) }
          betaCommand = R.BetaClientCreate R.mkBetaResponsesClientEventResponseCreate
            { R.betaResponsesClientEventResponseCreateInput = R.Present (R.BetaResponsesWebSocketInputItems [betaItem]) }
          body = object ["input" .= [reply]]
          socket = object ["type" .= String "response.create", "input" .= [reply]]
      R.body (R.requestParts (R.Create request)) `shouldBe` Just body
      R.body (R.requestParts (R.BetaCreate R.Beta betaRequest)) `shouldBe` Just body
      toJSON command `shouldBe` socket
      toJSON betaCommand `shouldBe` socket
      fromJSON body `shouldBe` Success request
      fromJSON body `shouldBe` Success betaRequest
      fromJSON socket `shouldBe` Success command
      fromJSON socket `shouldBe` Success betaCommand

    it "accepts a tagged user buffer only on the socket" $ do
      let input = [message "user" [buffer]]
          body = object ["input" .= input]
          command = object ["type" .= String "response.create", "input" .= input]
      accepted (fromJSON @R.CreateResponse body) `shouldBe` False
      accepted (fromJSON @R.BetaCreateResponse body) `shouldBe` False
      (toJSON <$> fromJSON @R.ResponsesClientEvent command) `shouldBe` Success command
      (toJSON <$> fromJSON @R.BetaResponsesClientEvent command) `shouldBe` Success command

  describe "custom tool results" $ do
    let result parts = object
          [ "type" .= String "custom_tool_call_output", "call_id" .= String "c"
          , "output" .= (parts :: [Value]) ]
        buffered = result [buffer]
        body = object ["input" .= [buffered]]
        command = object ["type" .= String "response.create", "input" .= [buffered]]
        text = object ["type" .= String "input_text", "text" .= String "ok"]
        audio = object ["type" .= String "input_audio", "file_id" .= String "file_1"]
        future = object ["type" .= String "future_part", "payload" .= [Null, Bool True]]

    it "rejects a buffer reference in stable HTTP create" $
      accepted (fromJSON @R.CreateResponse body) `shouldBe` False
    it "rejects a buffer reference in beta HTTP create" $
      accepted (fromJSON @R.BetaCreateResponse body) `shouldBe` False
    it "rejects a buffer reference in stable WebSocket create" $
      accepted (fromJSON @R.ResponsesClientEvent command) `shouldBe` False
    it "rejects a buffer reference in beta WebSocket create" $
      accepted (fromJSON @R.BetaResponsesClientEvent command) `shouldBe` False
    it "rejects a buffer reference in beta WebSocket injection" $
      accepted (fromJSON @R.BetaResponsesClientEvent (inject [buffered])) `shouldBe` False

    it "checks every part, including mixed audio results" $
      forM_ [[text, buffer], [audio, buffer], [text, future], [audio, future]] $ \parts -> do
        let item = result parts
        checkCreate False item
        accepted (fromJSON @R.BetaResponsesClientEvent (inject [item])) `shouldBe` False

    it "constructs stable and beta requests from the same input parts" $ do
      let parts = [R.InputContentInputText (R.mkInputTextContent "ok")]
          stable = R.ItemCustomToolCallOutput (R.mkCustomToolCallOutputItemParam "c"
            (R.CustomToolCallOutputItemParamOutputItems parts))
          beta = R.mkBetaCustomToolCallOutputItemParam "c" (R.BetaCustomToolCallOutputItemParamOutputItems parts)
      fromJSON (result [text]) `shouldBe` Success stable
      fromJSON (result [text]) `shouldBe` Success (R.BetaItemCustomToolCallOutput beta)
      fromJSON (result [text]) `shouldBe` Success (R.BetaInjectCustomToolCallOutput beta)

    it "accepts text, image and file parts with or without audio" $ do
      let parts = [ text
                  , object ["type" .= String "input_image", "file_id" .= String "img", "detail" .= String "auto"]
                  , object ["type" .= String "input_file", "file_id" .= String "file_2"] ]
      forM_ [result parts, result (parts ++ [audio])] $ \item -> do
        checkCreate True item
        (toJSON <$> fromJSON @R.BetaResponsesClientEvent (inject [item])) `shouldBe` Success (inject [item])

    it "preserves unknown returned parts in outputs, input pages and compacted history" $ do
      let reply = object
            [ "type" .= String "custom_tool_call_output", "call_id" .= String "c"
            , "id" .= String "item_1", "status" .= String "completed", "output" .= [text, future] ]
      (toJSON <$> fromJSON @R.OutputItem reply) `shouldBe` Success reply
      (toJSON <$> fromJSON @R.BetaOutputItem reply) `shouldBe` Success reply
      (toJSON <$> fromJSON @R.ItemResource reply) `shouldBe` Success reply
      (toJSON <$> fromJSON @R.BetaItemResource reply) `shouldBe` Success reply
      (toJSON <$> fromJSON @R.ItemField reply) `shouldBe` Success reply
      (toJSON <$> fromJSON @R.BetaItemField reply) `shouldBe` Success reply

  describe "returned tool choices and instructions" $ do
    let payload = object ["values" .= [Null, Bool True, object ["nested" .= Number 4]]]
        choice = object ["type" .= String "future_choice", "settings" .= payload]
        message = object ["type" .= String "message", "role" .= String "developer", "content" .= String "go"]
        item = object ["type" .= String "future_instruction", "id" .= String "i", "payload" .= payload]
        withField key value = do
          base <- wire (snapshot "completed" "null" "null" "[]")
          pure (Object (KM.insert key value base))
        checkInstructions valid items = checkReply valid =<< withField "instructions" (toJSON (items :: [Value]))
        text = object ["type" .= String "input_text", "text" .= String "known"]
        future = object ["type" .= String "future_part", "payload" .= payload]
        developer parts = object
          ["type" .= String "message", "role" .= String "developer", "content" .= (parts :: [Value])]
        assistant parts = object
          [ "type" .= String "message", "role" .= String "assistant", "id" .= String "m"
          , "status" .= String "completed", "content" .= (parts :: [Value]) ]
        result tag parts = object
          ["type" .= String tag, "call_id" .= String "call_1", "output" .= (parts :: [Value])]
        custom = result "custom_tool_call_output"
        functionOutput = result "function_call_output"
        agent parts = object
          [ "type" .= String "agent_message", "author" .= String "a", "recipient" .= String "b"
          , "content" .= (parts :: [Value]) ]

    it "retains an unfamiliar tool choice in HTTP replies and terminal events" $ do
      reply <- withField "tool_choice" choice
      checkReply True reply
      case R.responseToolChoice <$> fromJSON @R.Response reply of
        Success (R.UnknownReturnedToolChoice raw) -> Object raw `shouldBe` choice
        other -> expectationFailure (show other)

    it "retains a future instruction beside a typed developer message and an untagged reference" $ do
      reply <- withField "instructions" (toJSON [message, item, object ["id" .= String "ref"]])
      checkReply True reply
      case R.responseInstructions <$> fromJSON @R.Response reply of
        Success (Just (R.ResponseInstructionsValueItems
          [ R.ReturnedInstructionInputItem (R.InputItemEasyInputMessage _)
          , R.UnknownReturnedInstruction raw
          , R.ReturnedInstructionInputItem (R.InputItemItemReferenceParam _) ])) ->
            Object raw `shouldBe` item
        other -> expectationFailure (show other)

    it "keeps known and unfamiliar message parts in HTTP replies, SSE and socket completions" $ do
      let tagged = developer [text, future]
          untagged = object ["role" .= String "user", "content" .= [future], "id" .= String "m"]
          output = assistant [object ["type" .= String "refusal", "refusal" .= String "no"], future]
      checkInstructions True [tagged, untagged, output, developer [future]]
      case fromJSON @R.ReturnedInstruction tagged of
        Success (R.ReturnedInstructionInputMessage m) -> case R.returnedInstructionInputMessageItemContent m of
          [R.ReturnedInputContentInputText t, R.UnknownReturnedInputContent raw] ->
            (R.inputTextContentText t, Object raw) `shouldBe` ("known", future)
          other -> expectationFailure (show other)
        other -> expectationFailure (show other)
      forM_ [tagged, untagged, output] (checkCreate False)

    it "uses the returned custom tool part codec in HTTP replies, SSE and socket completions" $ do
      let part = object ["type" .= String "future_tool_result_part", "payload" .= payload]
          instruction = custom [text, part]
      checkInstructions True [custom [part], instruction, functionOutput [text, part], agent [text, part]]
      case fromJSON @R.BetaReturnedInstruction instruction of
        Success (R.BetaReturnedInstructionCustomToolCallOutput output) ->
          case R.betaCustomToolCallOutputOutput output of
            R.BetaCustomToolCallOutputOutputItems
              [R.FunctionAndCustomToolCallOutputInputText t, R.UnknownFunctionAndCustomToolCallOutput raw] ->
                (R.inputTextContentText t, Object raw) `shouldBe` ("known", part)
            other -> expectationFailure (show other)
        other -> expectationFailure (show other)
      forM_ [instruction, functionOutput [part], agent [part]] (checkCreate False)

    it "rejects malformed or excluded instruction parts even next to unfamiliar parts" $ do
      let audio = object ["type" .= String "input_audio", "file_id" .= String "file_1"]
          missingText = object ["type" .= String "input_text"]
      forM_ [ missingText, object ["type" .= String "input_image", "detail" .= Bool False]
            , object ["type" .= String "input_file", "file_id" .= Number 1]
            , audio, object [], object ["type" .= Null], Null ] $ \bad ->
        forM_ [developer, assistant, custom, functionOutput] $ \build ->
          checkInstructions False [item, build [future, bad]]
      forM_ [object ["type" .= String "output_text"], object ["type" .= String "refusal"]] $ \bad ->
        checkInstructions False [assistant [bad, future]]
      checkInstructions False [custom [audio]]
      checkInstructions False [object ["type" .= String "custom_tool_call_output", "output" .= [future]]]
      accepted (fromJSON @R.BetaReturnedInstruction (agent [future, missingText])) `shouldBe` False

    it "keeps known tool choices typed, including string modes and hosted tool tags" $ do
      let function = object ["type" .= String "function", "name" .= String "lookup"]
          hosted = object ["type" .= String "file_search"]
      fromJSON (String "auto") `shouldBe` Success (R.ReturnedToolChoiceOptions R.ToolChoiceOptionsAuto)
      fromJSON hosted `shouldBe` Success (R.ReturnedToolChoiceTypes (R.mkToolChoiceTypes R.ToolChoiceTypesTypeFileSearch))
      fromJSON function `shouldBe` Success (R.ReturnedToolChoiceFunction (R.mkToolChoiceFunction "lookup"))
      fromJSON function `shouldBe` Success (R.ToolChoiceParamFunction (R.mkToolChoiceFunction "lookup"))

    it "rejects malformed known choices, invalid tags and unknown string modes" $
      forM_ [ object ["type" .= String "function", "name" .= Bool False]
            , object ["type" .= String "allowed_tools"], object ["type" .= String "mcp"]
            , object [], object ["type" .= Null], object ["type" .= Number 1], String "later", Null
            ] $ \bad -> checkReply False =<< withField "tool_choice" bad

    it "rejects malformed known instructions alongside an unfamiliar item" $
      forM_ [ object ["type" .= String "message", "id" .= String "m"], object ["type" .= String "item_reference"]
            , object ["type" .= String "additional_tools", "role" .= String "developer", "tools" .= Bool False]
            , object ["type" .= String "function_call"], object ["type" .= String "program"]
            , object [], object ["type" .= Bool True], Null
            ] $ \bad -> checkReply False =<< withField "instructions" (toJSON [item, bad])

    it "validates beta-only instruction tags only on the beta route" $ do
      let incomplete = object ["type" .= String "multi_agent_call"]
      case fromJSON @R.ReturnedInstruction incomplete of
        Success (R.UnknownReturnedInstruction raw) -> Object raw `shouldBe` incomplete
        other -> expectationFailure (show other)
      accepted (fromJSON @R.BetaReturnedInstruction incomplete) `shouldBe` False

    it "rejects reply-only choices and instructions in requests on both routes" $ do
      accepted (fromJSON @R.ToolChoiceParam choice) `shouldBe` False
      forM_ ["tool_choice" .= choice, "instructions" .= [message, item], "input" .= [item]] $ \entry -> do
        let body = object [entry]
            command = object ["type" .= String "response.create", entry]
        accepted (fromJSON @R.CreateResponse body) `shouldBe` False
        accepted (fromJSON @R.BetaCreateResponse body) `shouldBe` False
        accepted (fromJSON @R.ResponsesClientEvent command) `shouldBe` False
        accepted (fromJSON @R.BetaResponsesClientEvent command) `shouldBe` False
        accepted (fromJSON @R.TokenCountsBody body) `shouldBe` False
        accepted (fromJSON @R.BetaTokenCountsBody body) `shouldBe` False

  describe "tool definitions in requests and replies" $ do
    let function = object
          ["type" .= String "function", "name" .= String "lookup", "parameters" .= object []]
        clock = object ["type" .= String "clock"]
        video = object ["type" .= String "video_read", "execution" .= String "server"]
        future = object ["type" .= String "future_tool", "settings" .= [Null, Bool True]]
        namespace members = object
          [ "type" .= String "namespace", "name" .= String "crm"
          , "description" .= String "contacts", "tools" .= (members :: [Value]) ]
        member = object ["type" .= String "function", "name" .= String "lookup"]
        unusual = namespace [member, future]
        additional tool = object
          [ "type" .= String "additional_tools", "id" .= String "a", "role" .= String "developer"
          , "tools" .= [tool :: Value] ]
        update fields = object
          ["type" .= String "configuration_update", "id" .= String "u", "tools" .= object fields]
        definition tool = object ["definition" .= (tool :: Value)]
        returnedSearch tool = object
          [ "type" .= String "tool_search_output", "call_id" .= String "c", "id" .= String "i"
          , "execution" .= String "client", "status" .= String "completed", "tools" .= [tool :: Value] ]
        checkToolPaths valid tool = do
          let fields = ["model" .= String "m", "tools" .= [tool]]
              body = object fields
              command = object (("type" .= String "response.create") : fields)
              result = searchResult "client" [tool]
          accepted (fromJSON @R.CreateResponse body) `shouldBe` valid
          accepted (fromJSON @R.BetaCreateResponse body) `shouldBe` valid
          accepted (fromJSON @R.ResponsesClientEvent command) `shouldBe` valid
          accepted (fromJSON @R.BetaResponsesClientEvent command) `shouldBe` valid
          accepted (fromJSON @R.CompactResponseMethodPublicBody body) `shouldBe` valid
          accepted (fromJSON @R.BetaCompactResponseMethodPublicBody body) `shouldBe` valid
          accepted (fromJSON @R.TokenCountsBody body) `shouldBe` valid
          accepted (fromJSON @R.BetaTokenCountsBody body) `shouldBe` valid
          accepted (fromJSON @R.BetaResponsesClientEvent (inject [result])) `shouldBe` valid
          forM_ [result, additional tool, update ["add" .= [definition tool]],
                 update ["replace" .= [definition tool]]] (checkCreate valid)

    it "keeps known and unfamiliar namespace members typed and ordered in snapshots and terminal events" $ do
      base <- wire (snapshot "completed" "null" "null" "[]")
      let reply = Object (KM.insert "tools" (toJSON [unusual]) base)
      case R.responseTools <$> fromJSON @R.Response reply of
        Success [R.ToolNamespace ns] -> case R.returnedNamespaceTools ns of
          R.ReturnedNamespaceMemberFunction f :| [R.UnknownReturnedNamespaceMember raw] -> do
            R.functionToolParamName f `shouldBe` "lookup"
            Object raw `shouldBe` future
          other -> expectationFailure (show other)
        other -> expectationFailure (show other)
      checkReply True reply

    it "preserves returned namespaces in search results, extra tools, configuration and instructions" $ do
      let items = [returnedSearch unusual, additional unusual, update ["replace" .= [definition unusual]]]
      forM_ items $ \item -> do
        (toJSON <$> fromJSON @R.OutputItem item) `shouldBe` Success item
        (toJSON <$> fromJSON @R.BetaOutputItem item) `shouldBe` Success item
        (toJSON <$> fromJSON @R.ItemResource item) `shouldBe` Success item
        (toJSON <$> fromJSON @R.BetaItemResource item) `shouldBe` Success item
        (toJSON <$> fromJSON @R.ItemField item) `shouldBe` Success item
        (toJSON <$> fromJSON @R.BetaItemField item) `shouldBe` Success item
      base <- wire (snapshot "completed" "null" "null" "[]")
      let reply = Object (KM.insert "instructions" (toJSON items) base)
      (toJSON <$> fromJSON @R.Response reply) `shouldBe` Success reply
      (toJSON <$> fromJSON @R.BetaResponse reply) `shouldBe` Success reply

    it "rejects malformed known and untagged members even alongside a future member" $
      forM_ [object ["type" .= String "function"], object ["type" .= String "custom"],
             object [], object ["type" .= Null], Null] $ \bad -> do
        let invalid = namespace [future, bad]
        accepted (fromJSON @R.Tool invalid) `shouldBe` False
        accepted (fromJSON @R.ReplayTool invalid) `shouldBe` False
        accepted (fromJSON @R.ConfigurationToolDefinition invalid) `shouldBe` False
        accepted (fromJSON @R.OutputItem (returnedSearch invalid)) `shouldBe` False
        accepted (fromJSON @R.BetaOutputItem (returnedSearch invalid)) `shouldBe` False

    it "loads a function through HTTP and WebSocket create and beta injection" $ do
      let item = searchResult "client" [function]
      checkCreate True item
      (toJSON <$> fromJSON @R.BetaResponsesClientEvent (inject [item])) `shouldBe` Success (inject [item])

    forM_ [("a buffer reference", buffer), ("clock", clock), ("video_read", video), ("an unknown tool", future)] $
      \(label, invalid) -> it ("rejects " ++ label ++ " in loaded search tools") $ do
        let item = searchResult "client" [function, invalid]
        checkCreate False item
        accepted (fromJSON @R.BetaResponsesClientEvent (inject [item])) `shouldBe` False

    it "counts clock tools and rejects video_read in token counts while accepting both in create" $ do
      let count = object ["tools" .= [clock]]
          create = object ["tools" .= [clock, video]]
      (toJSON <$> fromJSON @R.TokenCountsBody count) `shouldBe` Success count
      (toJSON <$> fromJSON @R.BetaTokenCountsBody count) `shouldBe` Success count
      (toJSON <$> fromJSON @R.CreateResponse create) `shouldBe` Success create
      (toJSON <$> fromJSON @R.BetaCreateResponse create) `shouldBe` Success create
      forM_ [video, buffer, future] $ \invalid -> do
        let body = object ["tools" .= [clock, invalid]]
        accepted (fromJSON @R.TokenCountsBody body) `shouldBe` False
        accepted (fromJSON @R.BetaTokenCountsBody body) `shouldBe` False

    it "preserves unfamiliar ReplayTool definitions in returned search results" $ do
      let reply = returnedSearch future
      (toJSON <$> fromJSON @R.OutputItem reply) `shouldBe` Success reply
      (toJSON <$> fromJSON @R.BetaOutputItem reply) `shouldBe` Success reply

    it "checks request tools and namespace members without inspecting function parameter schemas" $ do
      let nested = object ["type" .= String "function", "name" .= String "lookup",
                           "parameters" .= object ["example" .= buffer]]
          custom = object ["type" .= String "custom", "name" .= String "notify"]
          malformed = namespace [object ["type" .= String "function"]]
      forM_ [(buffer, False), (future, False), (nested, True), (namespace [member, custom], True),
             (unusual, False), (namespace [], False), (malformed, False)] $ \(tool, valid) -> checkToolPaths valid tool

    it "requires a server URL, connector or tunnel for MCP definitions on input" $ do
      let tool endpoint = object (["type" .= String "mcp", "server_label" .= String "crm"] ++ endpoint)
      forM_ [ ([], False), (["server_url" .= Null], False)
            , (["server_url" .= String "https://example.invalid/mcp"], True)
            , (["connector_id" .= String "connector_gmail"], True)
            , (["tunnel_id" .= String "tunnel_0123456789abcdef0123456789abcdef"], True)
            ] $ \(endpoint, valid) -> checkToolPaths valid (tool endpoint)

    it "limits additional tools and configuration updates on input and keeps unfamiliar replies" $ do
      let changes tool =
            [ update ["add" .= [definition tool]]
            , update ["replace" .= [object ["reference" .= tool]]]
            , update ["remove" .= [tool]] ]
      checkCreate True (additional function)
      forM_ [clock, video, buffer, future] $ \tool -> checkCreate False (additional tool)
      forM_ (changes clock) (checkCreate True)
      forM_ (changes buffer ++ changes future) (checkCreate False)
      forM_ (additional future : changes future) $ \reply -> do
        (toJSON <$> fromJSON @R.OutputItem reply) `shouldBe` Success reply
        (toJSON <$> fromJSON @R.BetaOutputItem reply) `shouldBe` Success reply

    it "checks recursive filters on every outgoing tool path and preserves new reply tags" $ do
      base <- wire (snapshot "completed" "null" "null" "[]")
      let group op children = object ["type" .= String op, "filters" .= (children :: [Value])]
          comparison = object ["type" .= String "eq", "key" .= String "x", "value" .= Bool True]
          missing = object ["type" .= String "eq", "key" .= String "x"]
          fs filt = object ["type" .= String "file_search", "vector_store_ids" .= [String "vs"], "filters" .= filt]
      forM_ [(comparison, True, True), (future, False, True), (missing, False, False)] $
        \(leaf, outgoing, incoming) -> forM_ [leaf, group "or" [comparison, group "and" [leaf]]] $ \filt -> do
          let tool = fs filt
              changes = update ["replace" .= [definition tool]]
          checkToolPaths outgoing tool
          checkReply incoming (Object (KM.insert "tools" (toJSON [tool]) base))
          checkReply incoming (Object (KM.insert "output" (toJSON [returnedSearch tool, additional tool, changes]) base))

    it "retains dotted loaded names beside future namespace members in returned instructions" $ do
      base <- wire (snapshot "completed" "null" "null" "[]")
      let loaded name = searchResult "client"
            [namespace [object ["type" .= String "function", "name" .= String name], future]]
          reply name = Object (KM.insert "instructions" (toJSON [loaded name]) base)
      checkReply True (reply "get.contact")
      checkReply False (reply "bad name")
      checkCreate False (loaded "get.contact")

  describe "nested replay variants" $ do
    let future = object ["type" .= String "future", "details" .= [Null, Bool True]]
        tag name = object ["type" .= String name]
        call kind fields = object (["type" .= String kind, "id" .= String "i"] ++ fields)
        computer field = call "computer_call"
          ["call_id" .= String "c", "status" .= String "completed", "pending_safety_checks" .= ([] :: [Value]), field]
        web field = call "web_search_call" ["status" .= String "completed", field]
        variants =
          [ ("computer action", \v -> computer ("action" .= v), tag "wait", tag "click")
          , ("batched actions", \v -> computer ("actions" .= [tag "wait", v]), tag "wait", tag "click")
          , ("web action", \v -> web ("action" .= v), tag "search", tag "find_in_page")
          , ("web result", \v -> web ("results" .= [v]), tag "text_result", tag "image_result")
          , ("interpreter output", \v -> call "code_interpreter_call"
              ["status" .= String "completed", "container_id" .= String "b", "code" .= Null, "outputs" .= [v]],
              object ["type" .= String "logs", "logs" .= String ""], tag "image")
          , ("MCP error", \v -> call "mcp_call"
              ["server_label" .= String "s", "name" .= String "n", "arguments" .= String "{}", "error" .= v],
              object ["type" .= String "mcp_tool_execution_error", "content" .= Null], tag "http_error")
          , ("function caller", \v -> call "function_call"
              ["call_id" .= String "c", "name" .= String "f", "arguments" .= String "{}", "caller" .= v],
              tag "direct", tag "program")
          , ("custom caller", \v -> call "custom_tool_call"
              ["call_id" .= String "c", "name" .= String "f", "input" .= String "", "caller" .= v],
              tag "direct", tag "program")
          ]
    forM_ variants $ \(label, wrap, valid, malformed) ->
      it ("checks " ++ label ++ " on replay while retaining unfamiliar replies") $ do
        base <- wire (snapshot "completed" "null" "null" "[]")
        forM_ [(valid, True, True), (future, False, True), (malformed, False, False)] $
          \(part, outgoing, incoming) -> do
            let item = wrap part
                expected = if outgoing then Just item else Nothing
            checkCreate outgoing item
            forM_ ["instructions", "output"] $ \field ->
              checkReply incoming (Object (KM.insert field (toJSON [item]) base))
            case (fromJSON item, fromJSON item) of
              (Success stable, Success beta) -> do
                (toJSON <$> R.replayItem stable) `shouldBe` expected
                (toJSON <$> R.betaReplayItem beta) `shouldBe` expected
              _ -> incoming `shouldBe` False
    it "keeps text formats extensible only on replies" $ do
      base <- wire (snapshot "completed" "null" "null" "[]")
      let requestFormat = R.RequestTextResponseFormatConfigurationJsonObject R.mkResponseFormatJsonObject
          text = R.mkRequestResponseTextParam { R.requestResponseTextParamFormat = R.Present requestFormat }
          options fmt = object ["format" .= fmt]
      toJSON text `shouldBe` options (tag "json_object")
      forM_ [(tag "json_object", True, True), (future, False, True), (tag "json_schema", False, False)] $
        \(fmt, outgoing, incoming) -> do
          let body = object ["text" .= options fmt]
              command = object ["type" .= String "response.create", "text" .= options fmt]
          accepted (fromJSON @R.CreateResponse body) `shouldBe` outgoing
          accepted (fromJSON @R.BetaCreateResponse body) `shouldBe` outgoing
          accepted (fromJSON @R.ResponsesClientEvent command) `shouldBe` outgoing
          accepted (fromJSON @R.BetaResponsesClientEvent command) `shouldBe` outgoing
          accepted (fromJSON @R.TokenCountsBody body) `shouldBe` outgoing
          accepted (fromJSON @R.BetaTokenCountsBody body) `shouldBe` outgoing
          checkReply incoming (Object (KM.insert "text" (options fmt) base))

  it "applies the 131072-item limit to the array alternative of token-count input" $
    forM_ [(131072, True), (131073, False)] $ \(size, valid) -> do
      let body = object ["input" .= replicate size (object ["id" .= String "ref"])]
      accepted (fromJSON @R.TokenCountsBody body) `shouldBe` valid
      accepted (fromJSON @R.BetaTokenCountsBody body) `shouldBe` valid

  describe "string alternatives" $ do
    forM_ [ ("video_metadata_call_output", [])
          , ("video_read_call_output", ["status" .= String "completed"])
          ] $ \(tag, fields) ->
      forM_ [(0, False), (1, True), (2000, True), (2001, False)] $ \(size, valid) ->
        it (T.unpack tag ++ " diagnostic of length " ++ show size) $
          checkCreate valid $ object $
            [ "type" .= String tag, "call_id" .= String "call_1", "execution" .= String "server"
            , "output" .= T.replicate size "\x1F3AC" ] ++ fields

    forM_ [(0, True), (10485760, True), (10485761, False)] $ \(size, valid) -> do
      let content = String (T.replicate size "x")
      it ("function output at " ++ show size ++ " characters") $
        checkCreate valid $ object
          ["type" .= String "function_call_output", "call_id" .= String "call_1", "output" .= content]
      it ("token count and steering input at " ++ show size ++ " characters") $ do
        let body = object ["input" .= content]
            user = object ["type" .= String "message", "role" .= String "user", "content" .= content]
            steer = object ["type" .= String "response.steer", "previous_response_id" .= String "r", "input" .= [user]]
        accepted (fromJSON @R.TokenCountsBody body) `shouldBe` valid
        accepted (fromJSON @R.BetaTokenCountsBody body) `shouldBe` valid
        accepted (fromJSON @R.ResponsesClientEvent steer) `shouldBe` valid
        accepted (fromJSON @R.BetaResponsesClientEvent steer) `shouldBe` valid

    it "limits string file attributes while accepting numbers and booleans" $ do
      let attributes size = object ["s" .= T.replicate size "x", "n" .= (5 :: Int), "b" .= True]
      accepted (fromJSON @R.VectorStoreFileAttributes (attributes 512)) `shouldBe` True
      accepted (fromJSON @R.VectorStoreFileAttributes (attributes 513)) `shouldBe` False

  describe "typed outputs" $ do
    it "decodes deleted, counted, paginated and compacted results" $ do
      deleted <- wire @R.DeletedResponse "{\"id\":\"r\",\"object\":\"response.deleted\",\"deleted\":true}"
      R.deletedResponseDeleted deleted `shouldBe` True
      counted <- wire @R.TokenCountsResource "{\"object\":\"response.input_tokens\",\"input_tokens\":19}"
      R.tokenCountsResourceInputTokens counted `shouldBe` 19
      page <- wire @R.ResponseItemList
        "{\"object\":\"list\",\"first_id\":\"a\",\"last_id\":\"b\",\"has_more\":true,\"data\":[\
        \{\"type\":\"message\",\"id\":\"a\",\"role\":\"user\",\"content\":[{\"type\":\"input_text\",\"text\":\"hi\"}]},\
        \{\"type\":\"future\",\"id\":\"b\"}]}"
      (R.responseItemListHasMore page, R.responseItemListLastId page) `shouldBe` (True, "b")
      case R.responseItemListData page of
        [R.ItemResourceInputMessageResource m, R.UnknownItemResource _] -> R.inputMessageResourceId m `shouldBe` "a"
        items -> expectationFailure (show items)
      compact <- wire @R.CompactResource
        "{\"object\":\"response.compaction\",\"id\":\"c\",\"safety_identifier\":null,\"created_at\":1,\
        \\"output\":[{\"type\":\"compaction\",\"id\":\"cmp\",\"encrypted_content\":\"opaque\"}],\
        \\"usage\":{\"input_tokens\":8,\"output_tokens\":2,\"total_tokens\":10,\
        \\"input_tokens_details\":{\"cached_tokens\":0,\"cache_write_tokens\":0},\
        \\"output_tokens_details\":{\"reasoning_tokens\":1}}}"
      R.compactResourceOutput compact `shouldBe` [R.ItemFieldCompaction (R.mkCompactionBody "cmp" "opaque")]

    it "preserves an already-terminal HTTP response on stable and beta routes" $ do
      let raw = snapshot "failed" "{\"code\":\"server_error\",\"message\":\"job stopped\"}" "null" mixed
      expected <- wire @Value raw
      stable <- wire @R.Response raw
      beta <- wire @R.BetaResponse raw
      R.responseStatus stable `shouldBe` R.Present R.ResponseStatusFailed
      R.betaResponseStatus beta `shouldBe` R.Present R.BetaResponseStatusFailed
      mapM_ (`shouldBe` expected) [toJSON stable, toJSON beta]

    it "retains ordered refusal and text, call IDs and whole unknown objects" $ do
      let fixture = snapshot "completed" "null" "null" mixed
      response <- wire @R.Response fixture
      Just (toJSON response) `shouldBe` decode fixture
      case R.responseOutput response of
        [R.OutputItemMessage m, R.OutputItemFunctionCall call, R.UnknownOutputItem _] -> do
          case R.outputMessageContent m of
            [R.OutputMessageContentOutputText t, R.OutputMessageContentRefusal r, R.UnknownOutputMessageContent _] ->
              (R.outputTextContentText t, R.refusalContentRefusal r) `shouldBe` ("a","no")
            content -> expectationFailure (show content)
          let http = R.continueFunction response call "answer"
              socket = R.ClientCreate (R.socketContinueFunction response call "answer")
          Just (toJSON http) `shouldBe` decode
            "{\"model\":\"fixture\",\"previous_response_id\":\"opaque/resp\",\"input\":[{\"type\":\"function_call_output\",\"call_id\":\"call_X\",\"output\":\"answer\"}]}"
          Just (toJSON socket) `shouldBe` decode
            "{\"type\":\"response.create\",\"model\":\"fixture\",\"previous_response_id\":\"opaque/resp\",\"input\":[{\"type\":\"function_call_output\",\"call_id\":\"call_X\",\"output\":\"answer\"}]}"
        other -> expectationFailure (show other)

    it "round-trips an empty final input page on stable and beta routes" $ do
      let fields = KM.fromList ["object" .= String "list", "data" .= ([] :: [Value]),
                                "first_id" .= String "", "last_id" .= String "", "has_more" .= False]
          raw = Object fields
      (toJSON <$> fromJSON @R.ResponseItemList raw) `shouldBe` Success raw
      (toJSON <$> fromJSON @R.BetaResponseItemList raw) `shouldBe` Success raw
      forM_ ["first_id", "last_id"] $ \key ->
        forM_ [KM.delete key fields, KM.insert key Null fields] $ \invalid -> do
          accepted (fromJSON @R.ResponseItemList (Object invalid)) `shouldBe` False
          accepted (fromJSON @R.BetaResponseItemList (Object invalid)) `shouldBe` False

    it "retains unknown statuses and distinguishes beta-only output" $ do
      let fixture = snapshot "future" "null" "null"
            "[{\"type\":\"multi_agent_call\",\"id\":\"i\",\"call_id\":\"k\",\"action\":\"list_agents\",\"arguments\":\"{}\"}]"
      response <- wire @R.Response fixture
      R.responseStatus response `shouldBe` R.Present (R.ResponseStatusUnknown "future")
      beta <- wire @R.BetaResponse fixture
      case R.betaResponseOutput beta of
        [R.BetaOutputItemMultiAgentCall c] -> R.betaMultiAgentCallCallId c `shouldBe` "k"
        other -> expectationFailure (show other)

    it "correlates parallel function results when the second call finishes first" $ do
      let calls = "[{\"type\":\"function_call\",\"id\":\"item1\",\"call_id\":\"c1\",\"name\":\"lookup\",\"arguments\":\"{}\"},\
                  \{\"type\":\"function_call\",\"id\":\"item2\",\"call_id\":\"c2\",\"name\":\"lookup\",\"arguments\":\"{}\"}]"
      fields <- wire (snapshot "completed" "null" "null" calls)
      case fromJSON @R.Response (Object (KM.insert "parallel_tool_calls" (Bool True) fields)) of
        Success previous | [R.OutputItemFunctionCall firstCall, R.OutputItemFunctionCall secondCall]
                             <- R.responseOutput previous -> do
          let output cid result = object ["type" .= String "function_call_output",
                                          "call_id" .= String cid, "output" .= String result]
          toJSON (R.InputParamItems [R.functionResult secondCall "second", R.functionResult firstCall "first"])
            `shouldBe` toJSON [output "c2" "second", output "c1" "first"]
        other -> expectationFailure (show other)

    it "rejects malformed known variants instead of treating them as future ones" $ do
      forM_ [ "{}", "{\"type\":false}", "{\"type\":\"function_call\",\"arguments\":{}}"
            , "{\"type\":\"message\",\"id\":\"a\",\"role\":\"assistant\",\"status\":\"completed\",\"content\":[{\"type\":\"refusal\",\"refusal\":false}]}"
            , "{\"type\":\"reasoning\",\"id\":\"x\"}", "{\"type\":\"compaction\",\"encrypted_content\":\"x\"}"
            ] $ \raw -> eitherDecode @R.OutputItem raw `shouldSatisfy` isLeft
      eitherDecode @R.Tool "{\"type\":\"function\",\"name\":\"lookup\"}" `shouldSatisfy` isLeft
      eitherDecode @R.DeletedResponse "{\"object\":\"response\",\"id\":\"x\",\"deleted\":true}" `shouldSatisfy` isLeft
      eitherDecode @R.TokenCountsResource "{\"object\":\"response.input_tokens\",\"input_tokens\":\"19\"}" `shouldSatisfy` isLeft
      eitherDecode @R.BetaOutputItem "{\"type\":\"agent_message\",\"author\":\"x\"}" `shouldSatisfy` isLeft

  describe "stream outcomes" $ do
    it "projects terminal events without discarding partial output or error detail" $ do
      let incomplete = snapshot "incomplete" "null" "{\"reason\":\"max_output_tokens\"}" mixed
          failed = snapshot "failed" "{\"code\":\"server_error\",\"message\":\"gone\"}" "null" "[]"
      partial <- wire @R.ResponseStreamEvent (streamed "incomplete" incomplete)
      case R.terminal partial of
        Just (R.Partial r) -> do
          length (R.responseOutput r) `shouldBe` 3
          (R.responseIncompleteDetailsValueReason <$> R.responseIncompleteDetails r)
            `shouldBe` Just (R.Present R.ResponseIncompleteDetailsValueReasonMaxOutputTokens)
        other -> expectationFailure (show other)
      failure <- wire @R.BetaResponseStreamEvent (streamed "failed" failed)
      case R.betaTerminal failure of
        Just (R.Unsuccessful r) -> (R.responseErrorValueMessage <$> R.betaResponseError r) `shouldBe` Just "gone"
        other -> expectationFailure (show other)
      completed <- wire @R.ResponseStreamEvent (streamed "completed" (snapshot "completed" "null" "null" "[]"))
      case R.terminal completed of
        Just (R.Finished r) -> R.responseId r `shouldBe` "opaque/resp"
        other -> expectationFailure (show other)
      eitherDecode @R.ResponseStreamEvent (streamed "completed" incomplete) `shouldSatisfy` isLeft

    it "distinguishes stream errors, future events, and malformed terminal events" $ do
      let future = "{\"type\":\"response.next\",\"data\":[null,{},true]}"
      new <- wire @R.ResponseStreamEvent future
      R.terminal new `shouldBe` Nothing
      Just (toJSON new) `shouldBe` decode future
      err <- wire @R.ResponseStreamEvent "{\"type\":\"error\",\"sequence_number\":8,\"code\":null,\"message\":\"bad\",\"param\":null}"
      R.terminal err `shouldBe` Just (R.StreamingError (R.mkResponseErrorEvent Nothing "bad" Nothing 8))
      forM_ [ "{\"type\":\"response.completed\",\"sequence_number\":4,\"response\":{}}"
            , "{\"type\":\"response.output_text.delta\",\"delta\":\"x\"}"
            , "{\"type\":\"response.output_item.added\",\"item\":{\"type\":\"function_call\"},\"output_index\":0,\"sequence_number\":2}"
            , "{\"type\":\"error\",\"error\":{}}"
            ] $ \raw -> eitherDecode @R.ResponseStreamEvent raw `shouldSatisfy` isLeft

    it "keeps indices, sequence, obfuscation and tool argument fragments" $ do
      let raw = "{\"type\":\"response.output_text.delta\",\"sequence_number\":3,\"item_id\":\"msg\",\
                \\"output_index\":2,\"content_index\":1,\"delta\":\"a\",\"logprobs\":[],\"obfuscation\":\"xyz\"}"
      delta <- wire @R.ResponseStreamEvent raw
      R.eventSequence delta `shouldBe` Just 3
      R.terminal delta `shouldBe` Nothing
      Just (toJSON delta) `shouldBe` decode raw
      tool <- wire @R.ResponseStreamEvent
        "{\"type\":\"response.function_call_arguments.delta\",\"item_id\":\"f\",\"sequence_number\":12,\"output_index\":4,\"delta\":\"{\"}"
      tool `shouldBe` R.StreamFunctionCallArgumentsDelta (R.mkResponseFunctionCallArgumentsDeltaEvent "f" 4 12 "{")

  describe "WebSocket steering" $ do
    let tag = "type" .= String "message"
        user fields = object (["role" .= String "user", "content" .= String "hi"] ++ fields)
        assistant = object [tag, "role" .= String "assistant", "content" .= String "hi"]
        steer items = object
          [ "type" .= String "response.steer", "previous_response_id" .= String "r"
          , "input" .= (items :: [Value]) ]
        reject item = do
          accepted (fromJSON @R.ResponsesClientEvent (steer [item])) `shouldBe` False
          accepted (fromJSON @R.BetaResponsesClientEvent (steer [item])) `shouldBe` False

    it "preserves omitted and explicit message tags in the same command" $ do
      let command = steer [user [], user [tag]]
      (toJSON <$> fromJSON @R.ResponsesClientEvent command) `shouldBe` Success command
      (toJSON <$> fromJSON @R.BetaResponsesClientEvent command) `shouldBe` Success command

    it "requires the user role and checks the message tag when supplied" $ do
      reject assistant
      reject (object [tag, "content" .= String "hi"])
      reject (user ["type" .= Null])
      reject (user ["type" .= String "other"])

    it "rejects message fields outside type, role and content" $
      forM_ ["id" .= String "m", "status" .= String "completed", "agent" .= Null, "future" .= Null] $ \extra ->
        reject (user [tag, extra])

    it "reserves function outputs for response.create" $ do
      let result = object
            ["type" .= String "function_call_output", "call_id" .= String "c", "output" .= String "ok"]
      reject result
      checkCreate True result

    forM_ [("successor_creation_failed", user []), ("invalid_input", assistant)] $ \(code, item) ->
      it ("retains the original input and typed error for " ++ T.unpack code) $ do
        let input = toJSON [item]
            failed = object
              [ "type" .= String "response.steer.failed", "sequence_number" .= (5 :: Int)
              , "steer" .= object ["previous_response_id" .= String "r", "input" .= input]
              , "error" .= object ["type" .= String "invalid_request_error", "code" .= code,
                                   "message" .= String "failed"] ]
            stable = R.ServerSteerFailed (R.mkResponseSteerFailedEvent 5
              (R.mkResponseSteerFailedEventSteer "r" input) (R.mkResponseSteerFailedEventError code "failed"))
            beta = R.BetaServerSteerFailed (R.mkBetaResponseSteerFailedEvent 5
              (R.mkBetaResponseSteerFailedEventSteer "r" input) (R.mkBetaResponseSteerFailedEventError code "failed"))
        fromJSON failed `shouldBe` Success stable
        fromJSON failed `shouldBe` Success beta
        toJSON stable `shouldBe` failed
        toJSON beta `shouldBe` failed

  describe "beta WebSocket injection" $ do
    let result tag output = object
          ["type" .= String tag, "call_id" .= String "c", "output" .= (output :: Value)]
        function = result "function_call_output"
        custom = result "custom_tool_call_output"
        failed fields = object $
          [ "type" .= String "response.inject.failed", "response_id" .= String "r"
          , "sequence_number" .= (9 :: Int)
          , "error" .= object ["code" .= String "response_not_found", "message" .= String "gone"] ] ++ fields

    it "rejects a user turn alone or mixed with results while create still accepts it" $ do
      let fields = ["role" .= String "user", "content" .= String "hi"]
      forM_ [object fields, object (("type" .= String "message") : fields)] $ \user -> do
        checkCreate True user
        forM_ [[user], [function (String "ok"), user]] $ \items ->
          accepted (fromJSON @R.BetaResponsesClientEvent (inject items)) `shouldBe` False

    it "encodes and decodes function and custom tool results with text or audio" $ do
      let text = String "ok"
          audio = toJSON [object ["type" .= String "input_audio", "file_id" .= String "file_1"]]
          command = inject [function text, custom text, function audio, custom audio]
          file = R.InputAudioParamInputAudioFileParam (R.mkInputAudioFileParam "file_1")
          plain = (R.mkBetaFunctionCallOutputItemParam (R.BetaFunctionCallOutputItemParamOutputText "ok"))
            { R.betaFunctionCallOutputItemParamCallId = R.Present (Just "c") }
          recorded = (R.mkBetaResponsesFunctionCallOutputItemParam
            [R.BetaResponsesFunctionCallOutputItemParamOutputElementInputAudioParam file])
            { R.betaResponsesFunctionCallOutputItemParamCallId = R.Present (Just "c") }
          expected = R.BetaClientInject (R.mkBetaResponseInjectEvent "r"
            [ R.BetaInjectFunctionCallOutput plain
            , R.BetaInjectCustomToolCallOutput (R.mkBetaCustomToolCallOutputItemParam "c"
                (R.BetaCustomToolCallOutputItemParamOutputText "ok"))
            , R.BetaInjectFunctionCallOutputWithAudio recorded
            , R.BetaInjectCustomToolCallOutputWithAudio (R.mkBetaResponsesCustomToolCallOutputItemParam "c"
                [R.BetaResponsesCustomToolCallOutputItemParamOutputElementInputAudioParam file]) ])
      fromJSON command `shouldBe` Success expected
      toJSON expected `shouldBe` command

    it "accepts computer, shell, patch and client search results" $ do
      let screenshot = object ["type" .= String "computer_screenshot", "file_id" .= String "image"]
          patch = object
            ["type" .= String "apply_patch_call_output", "call_id" .= String "c", "status" .= String "completed"]
          command = inject
            [ result "computer_call_output" screenshot, result "shell_call_output" (toJSON ([] :: [Value]))
            , patch, searchResult "client" [] ]
      (toJSON <$> fromJSON @R.BetaResponsesClientEvent command) `shouldBe` Success command

    it "rejects server search, approvals, unknown items and malformed results" $ do
      let badAudio = toJSON [object ["type" .= String "input_audio", "file_id" .= String ""]]
          approval = object
            ["type" .= String "mcp_approval_response", "approval_request_id" .= String "a", "approve" .= True]
      forM_ [ searchResult "server" [], approval, result "future" Null
            , function (Number 42), function badAudio, custom badAudio ] $ \item ->
        accepted (fromJSON @R.BetaResponsesClientEvent (inject [item])) `shouldBe` False

    it "keeps the typed failure and exact uncommitted values even for invalid input" $ do
      let input = [ function (Number 42), custom (toJSON [buffer]), searchResult "client" [buffer]
                  , Null, object ["future" .= [Bool True, Null]] ]
          event = failed ["input" .= input]
          problem = R.mkBetaResponseInjectFailedEventError
            R.BetaResponseInjectFailedEventErrorCodeResponseNotFound "gone"
          expected = R.BetaServerInjectFailed (R.mkBetaResponseInjectFailedEvent "r" input problem 9)
      fromJSON event `shouldBe` Success expected
      toJSON expected `shouldBe` event

    it "still requires the failed input to be an array" $
      forM_ [[], ["input" .= Null], ["input" .= function (Number 42)]] $ \fields ->
        accepted (fromJSON @R.BetaResponsesServerEvent (failed fields)) `shouldBe` False

  describe "Responses WebSockets" $ do
    it "keeps stream_id as a typed lane on stable and beta WebSocket create" $ do
      let command = object ["type" .= String "response.create", "stream_id" .= String "lane.1"]
          stable = R.ClientCreate R.mkResponsesClientEventResponseCreate
            { R.responsesClientEventResponseCreateStreamId = R.Present "lane.1" }
          beta = R.BetaClientCreate R.mkBetaResponsesClientEventResponseCreate
            { R.betaResponsesClientEventResponseCreateStreamId = R.Present "lane.1" }
      fromJSON command `shouldBe` Success stable
      fromJSON command `shouldBe` Success beta
      toJSON stable `shouldBe` command
      toJSON beta `shouldBe` command

    it "reserves HTTP-only fields in both create encoders and preserves unrelated extensions" $ do
      extensions <- wire
        "{\"stream\":true,\"background\":false,\"stream_options\":{},\"background_options\":{},\"future\":42}"
      let stable = R.ClientCreate R.mkResponsesClientEventResponseCreate
            { R.responsesClientEventResponseCreateExtra = extensions }
          beta = R.BetaClientCreate R.mkBetaResponsesClientEventResponseCreate
            { R.betaResponsesClientEventResponseCreateExtra = extensions }
          expected = "{\"type\":\"response.create\",\"future\":42}"
      Just (toJSON stable) `shouldBe` decode expected
      Just (toJSON beta) `shouldBe` decode expected

    it "encodes a flat warmup and rejects HTTP-only flags, invalid lanes and missing input to steer" $ do
      let cmd = (R.socketCreate "m" (R.ResponsesWebSocketInputText "hi"))
            { R.responsesClientEventResponseCreateGenerate = R.Present False
            , R.responsesClientEventResponseCreateStreamId = R.Present "a.b-1" }
      Just (toJSON (R.ClientCreate cmd)) `shouldBe` decode
        "{\"type\":\"response.create\",\"model\":\"m\",\"input\":\"hi\",\"generate\":false,\"stream_id\":\"a.b-1\"}"
      forM_ [ "{\"type\":\"response.create\",\"stream\":true}"
            , "{\"type\":\"response.create\",\"background\":false}"
            , "{\"type\":\"response.create\",\"stream_id\":\"not valid\"}"
            , "{\"type\":\"response.create\",\"stream_id\":\"\"}"
            , "{\"type\":\"response.steer\",\"previous_response_id\":\"r\",\"input\":[]}"
            , "{\"type\":\"response.steer\",\"previous_response_id\":\"r\",\"input\":\"x\",\"stream_id\":\"wrong\"}"
            , "{\"type\":\"content_part_buffer.append\",\"buffer_id\":\"buf\"}"
            ] $ \raw -> eitherDecode @R.ResponsesClientEvent raw `shouldSatisfy` isLeft

    it "carries socket stream IDs and agent attribution alongside regular stream events" $ do
      let raw = "{\"type\":\"response.output_text.delta\",\"sequence_number\":2,\"item_id\":\"m\",\
                \\"output_index\":0,\"content_index\":0,\"delta\":\"yo\",\"logprobs\":[],\
                \\"stream_id\":\"s\",\"agent\":{\"agent_name\":\"review\"}}"
      event <- wire @R.BetaResponsesServerEvent raw
      Just (toJSON event) `shouldBe` decode raw
      case event of
        R.BetaServerStream envelope -> do
          R.betaSocketStreamId envelope `shouldBe` R.Present "s"
          let shared = R.betaAsStreamEvent (R.betaSocketPayload envelope)
          R.betaEventSequence shared `shouldBe` Just 2
          case shared of
            R.BetaStreamOutputTextDelta d ->
              R.betaResponseTextDeltaEventAgent d `shouldBe` R.Present (Just (R.mkBetaAgentTag "review"))
            other -> expectationFailure (show other)
        other -> expectationFailure (show other)

    it "keeps nested socket errors separate from flat SSE errors" $ do
      let raw = "{\"type\":\"error\",\"status\":400,\"error\":{\"type\":\"invalid_request_error\",\
                \\"code\":\"websocket_connection_limit_reached\",\"message\":\"expired\"}}"
      problem <- wire @R.ResponsesServerEvent raw
      case problem of
        R.ServerError e -> do
          R.responseWsErrorStatus e `shouldBe` R.Present 400
          R.responseWsErrorErrorParam (R.responseWsErrorError e) `shouldBe` R.Omitted
        other -> expectationFailure (show other)
      eitherDecode @R.ResponseStreamEvent raw `shouldSatisfy` isLeft
      eitherDecode @R.ResponsesServerEvent "{\"type\":\"error\",\"error\":{}}" `shouldSatisfy` isLeft
      eitherDecode @R.ResponsesServerEvent "{\"type\":\"response.completed\",\"stream_id\":2}" `shouldSatisfy` isLeft
      let unknown = "{\"type\":\"later\",\"payload\":{\"x\":1}}"
      new <- wire @R.ResponsesServerEvent unknown
      Just (toJSON new) `shouldBe` decode unknown

    it "decodes steering, buffer references, and beta injection" $ do
      let steer = R.ClientSteer (R.ResponseSteerEvent "r" (R.ResponseSteerInputText "change"))
      Just (toJSON steer) `shouldBe` decode
        "{\"type\":\"response.steer\",\"previous_response_id\":\"r\",\"input\":\"change\"}"
      steering <- wire @R.ResponsesServerEvent
        "{\"type\":\"response.steer.pending\",\"sequence_number\":7,\"reason\":\"waiting_for_required_input\",\
        \\"steer\":{\"id\":\"s\",\"previous_response_id\":\"r\"},\
        \\"required_input\":[{\"type\":\"function_call_output\",\"call_id\":\"k\",\"name\":\"f\"}]}"
      case steering of
        R.ServerSteerPending x -> length (R.responseSteerPendingEventRequiredInput x) `shouldBe` 1
        other -> expectationFailure (show other)
      let buffered = "{\"type\":\"response.create\",\"input\":[{\"role\":\"user\",\"content\":[\
                     \{\"type\":\"content_part_buffer_reference\",\"buffer_id\":\"b\"}]}]}"
      cmd <- wire @R.ResponsesClientEvent buffered
      Just (toJSON cmd) `shouldBe` decode buffered
      added <- wire @R.ResponsesServerEvent
        "{\"type\":\"content_part_buffer.appended\",\"buffer_id\":\"b\",\"expires_at\":57}"
      case added of
        R.ServerContentPartBufferAppended e -> R.responseContentPartBufferAppendedEventExpiresAt e `shouldBe` 57
        other -> expectationFailure (show other)
      let injection = "{\"type\":\"response.inject\",\"response_id\":\"r\",\"input\":[]}"
      eitherDecode @R.ResponsesClientEvent injection `shouldSatisfy` isLeft
      event <- wire @R.BetaResponsesClientEvent injection
      event `shouldBe` R.BetaClientInject (R.mkBetaResponseInjectEvent "r" [])
