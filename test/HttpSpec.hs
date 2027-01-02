{-# LANGUAGE OverloadedStrings #-}
{-# LANGUAGE TypeApplications #-}
module HttpSpec (spec) where

import Control.Monad (forM_)
import Data.Aeson (Result(..), Value(..), decode, eitherDecode, encode, fromJSON, object, toJSON, (.=))
import qualified Data.Aeson.KeyMap as KM
import Data.Either (isLeft)
import Data.List.NonEmpty (NonEmpty(..))
import qualified Data.Text as T
import qualified OpenAI.Responses as R
import Test.Hspec
import Test.QuickCheck (property)

spec :: Spec
spec = do
  it "constructs all fourteen operations without dereferencing any IDs" $ do
    let create = R.textCreate "m" "hi"
        betaCreate = R.mkBetaCreateResponse
          { R.betaCreateResponseModel = R.Present "m"
          , R.betaCreateResponseInput = R.Present (R.BetaInputParamText "hi") }
        count = R.mkTokenCountsBody { R.tokenCountsBodyModel = R.Present (Just "m") }
        betaCount = R.mkBetaTokenCountsBody { R.betaTokenCountsBodyModel = R.Present (Just "m") }
        stable =
          [ R.requestParts (R.Create create)
          , R.requestParts (R.Retrieve "a/b" R.retrieveDefaults)
          , R.requestParts (R.Delete "a/b")
          , R.requestParts (R.Cancel "a/b")
          , R.requestParts (R.ListInputs "a/b" R.listDefaults)
          , R.requestParts (R.CountInputTokens count)
          , R.requestParts (R.Compact (R.mkCompactResponseMethodPublicBody (Just "m")))
          ]
        beta =
          [ R.requestParts (R.BetaCreate R.MultiAgentV1 betaCreate)
          , R.requestParts (R.BetaRetrieve R.MultiAgentV1 "a/b" R.retrieveDefaults)
          , R.requestParts (R.BetaDelete R.MultiAgentV1 "a/b")
          , R.requestParts (R.BetaCancel R.MultiAgentV1 "a/b")
          , R.requestParts (R.BetaListInputs R.MultiAgentV1 "a/b" R.listDefaults)
          , R.requestParts (R.BetaCountInputTokens R.MultiAgentV1 betaCount)
          , R.requestParts (R.BetaCompact R.MultiAgentV1 (R.mkBetaCompactResponseMethodPublicBody (Just "m")))
          ]
        model = Just (object ["model" .= String "m"])
        expected =
          [ R.RequestParts R.POST ["responses"] [] [] (Just (object ["model" .= String "m", "input" .= String "hi"]))
          , R.RequestParts R.GET ["responses","a/b"] [] [] Nothing
          , R.RequestParts R.DELETE ["responses","a/b"] [] [] Nothing
          , R.RequestParts R.POST ["responses","a/b","cancel"] [] [] Nothing
          , R.RequestParts R.GET ["responses","a/b","input_items"] [] [] Nothing
          , R.RequestParts R.POST ["responses","input_tokens"] [] [] model
          , R.RequestParts R.POST ["responses","compact"] [] [] model
          ]
        optIn p = p { R.query = [R.Scalar "beta" "true"], R.headers = [("OpenAI-Beta","responses_multi_agent=v1")] }
    stable `shouldBe` expected
    beta `shouldBe` map optIn expected
    R.headers (R.requestParts (R.BetaDelete R.Beta "id")) `shouldBe` []

  it "keeps retrieval resume controls, includes and pagination independent" $ do
    size <- maybe (fail "page size") pure (R.pageSize 100)
    let get = R.RetrieveOptions (R.Present [R.IncludeEnumFileSearchCallResults, R.IncludeEnumReasoningEncryptedContent])
                (R.Present True) (R.Present 7) (R.Present False)
        page = R.ListOptions (R.Present size) (R.Present R.Ascending) (R.Present "x ?") (R.Present [])
    R.query (R.requestParts (R.BetaRetrieve R.Beta "id" get)) `shouldBe`
      [ R.Scalar "beta" "true", R.ArrayParam "include" ["file_search_call.results","reasoning.encrypted_content"]
      , R.Scalar "stream" "true", R.Scalar "starting_after" "7", R.Scalar "include_obfuscation" "false" ]
    R.query (R.requestParts (R.ListInputs "id" page)) `shouldBe`
      [R.Scalar "limit" "100", R.Scalar "order" "asc", R.Scalar "after" "x ?", R.ArrayParam "include" []]
    map R.pageSize [0,101] `shouldBe` [Nothing, Nothing]

  it "distinguishes omitted, null, empty and false without filling defaults" $ do
    let fixture = "{\"store\":false,\"input\":[],\"metadata\":{},\"instructions\":\"\",\"include\":null}"
    req <- either fail pure (eitherDecode @R.CreateResponse fixture)
    R.createResponseInclude req `shouldBe` R.Present Nothing
    R.createResponseInput req `shouldBe` R.Present (R.InputParamItems [])
    R.createResponseStream req `shouldBe` R.Omitted
    Just (toJSON req) `shouldBe` decode fixture
    eitherDecode @R.CreateResponse "{\"tools\":null}" `shouldSatisfy` isLeft
    eitherDecode @R.CreateResponse "{\"top_logprobs\":21}" `shouldSatisfy` isLeft

  it "encodes nested tool parameters and explicit beta settings" $ do
    let tool = R.RequestToolFunction ((R.mkFunctionTool "lookup" (Just mempty)) { R.functionToolStrict = R.Present Nothing })
        req = R.mkBetaCreateResponse
          { R.betaCreateResponseMultiAgent = R.Present (Just (R.mkBetaMultiAgentParam True))
          , R.betaCreateResponseTools = R.Present [tool] }
    Just (toJSON req) `shouldBe` decode
      "{\"multi_agent\":{\"enabled\":true},\"tools\":[{\"type\":\"function\",\"name\":\"lookup\",\"parameters\":{},\"strict\":null}]}"

  describe "beta multi-agent wire settings" $ do
    it "keeps header opt-in independent of enablement and shared create fields" $ do
      let reasoning = R.mkReasoning
            { R.reasoningSummary = R.Present (Just R.ReasoningSummaryValueConcise) }
          shared = R.mkBetaCreateResponse
            { R.betaCreateResponseReasoning = R.Present (Just reasoning)
            , R.betaCreateResponseMaxToolCalls = R.Present (Just 4) }
          settings = ["reasoning" .= object ["summary" .= String "concise"], "max_tool_calls" .= (4 :: Int)]
          enabled flag = R.Present (Just (R.mkBetaMultiAgentParam flag))
          agent flag = "multi_agent" .= object ["enabled" .= flag]
          header = [("OpenAI-Beta", "responses_multi_agent=v1")]
          parts mode body = R.RequestParts R.POST ["responses"] [R.Scalar "beta" "true"] mode (Just body)
      R.requestParts (R.BetaCreate R.Beta shared) `shouldBe` parts [] (object settings)
      forM_ [ (shared, settings)
            , (shared { R.betaCreateResponseMultiAgent = enabled False }, agent False : settings)
            , (R.mkBetaCreateResponse { R.betaCreateResponseMultiAgent = enabled True }, [agent True])
            -- The shared codec also preserves this deployment-unsupported combination.
            , (shared { R.betaCreateResponseMultiAgent = enabled True }, agent True : settings)
            ] $ \(req, fields) -> do
        let body = object fields
        R.requestParts (R.BetaCreate R.MultiAgentV1 req) `shouldBe` parts header body
        fromJSON body `shouldBe` Success req

    it "keeps explicit beta compact requests and typed replies available on the wire" $ do
      let req = R.mkBetaCompactResponseMethodPublicBody (Just "fixture-model")
          parts = R.RequestParts R.POST ["responses", "compact"] [R.Scalar "beta" "true"]
            [] (Just (object ["model" .= String "fixture-model"]))
      R.requestParts (R.BetaCompact R.Beta req) `shouldBe` parts
      R.requestParts (R.BetaCompact R.MultiAgentV1 req) `shouldBe`
        parts { R.headers = [("OpenAI-Beta", "responses_multi_agent=v1")] }
      compact <- either fail pure (eitherDecode @R.BetaCompactResource
        "{\"object\":\"response.compaction\",\"id\":\"c\",\"created_at\":1,\
        \\"output\":[{\"type\":\"compaction\",\"id\":\"cmp\",\"encrypted_content\":\"opaque\"}],\
        \\"usage\":{\"input_tokens\":8,\"output_tokens\":2,\"total_tokens\":10,\
        \\"input_tokens_details\":{\"cached_tokens\":0,\"cache_write_tokens\":0},\
        \\"output_tokens_details\":{\"reasoning_tokens\":1}}}")
      R.betaCompactResourceOutput compact `shouldBe`
        [R.BetaItemFieldCompaction (R.mkBetaCompactionBody "cmp" "opaque")]

  it "uses closed tool lists for HTTP create, compaction and WebSocket create" $ do
    let function = R.NamespaceToolParamToolsElementFunction (R.mkFunctionToolParam "lookup")
        tool = R.RequestToolNamespace (R.mkNamespaceToolParam "crm" "contacts" (function :| []))
        tools = R.Present [tool]
        compactTools = R.Present (Just [tool])
        extra = KM.singleton "tools" (toJSON [object ["type" .= String "future_tool"]])
        stable = R.mkCreateResponse { R.createResponseTools = tools, R.createResponseExtra = extra }
        beta = R.mkBetaCreateResponse { R.betaCreateResponseTools = tools, R.betaCreateResponseExtra = extra }
        compact = (R.mkCompactResponseMethodPublicBody (Just "m"))
          { R.compactResponseMethodPublicBodyTools = compactTools }
        betaCompact = (R.mkBetaCompactResponseMethodPublicBody (Just "m"))
          { R.betaCompactResponseMethodPublicBodyTools = compactTools }
        socket = R.mkResponsesClientEventResponseCreate { R.responsesClientEventResponseCreateTools = tools }
        betaSocket = R.mkBetaResponsesClientEventResponseCreate { R.betaResponsesClientEventResponseCreateTools = tools }
        expected = "tools" .= [object
          [ "type" .= String "namespace", "name" .= String "crm", "description" .= String "contacts"
          , "tools" .= [object ["type" .= String "function", "name" .= String "lookup"]] ]]
        compactBody = Just (object ["model" .= String "m", expected])
        command = object ["type" .= String "response.create", expected]
    R.body (R.requestParts (R.Create stable)) `shouldBe` Just (object [expected])
    R.body (R.requestParts (R.BetaCreate R.Beta beta)) `shouldBe` Just (object [expected])
    R.body (R.requestParts (R.Compact compact)) `shouldBe` compactBody
    R.body (R.requestParts (R.BetaCompact R.Beta betaCompact)) `shouldBe` compactBody
    toJSON (R.ClientCreate socket) `shouldBe` command
    toJSON (R.BetaClientCreate betaSocket) `shouldBe` command
    toJSON R.mkCreateResponse { R.createResponseExtra = extra } `shouldBe` object []

  it "constructs additional tools and configuration changes with request definitions and references" $ do
    let tools = [R.RequestReplayToolCustom (R.mkCustomToolParam "notify")]
        tool = R.RequestConfigurationToolDefinitionCustom (R.mkCustomToolParam "notify")
        entry = R.RequestConfigurationToolEntryToolDefinitionEntryParam (R.RequestToolDefinitionEntryParam tool)
        ref = R.RequestConfigurationToolRefFunction (R.mkFunctionToolRefParam "lookup")
        changes = R.RequestConfigurationToolUpdateIncrementalToolUpdateParam
          (R.RequestIncrementalToolUpdateParam (R.Present [entry]) (R.Present [ref]))
        stable = R.mkResponseConfigurationUpdateItemParam { R.responseConfigurationUpdateItemParamTools = R.Present changes }
        beta = R.mkBetaResponseConfigurationUpdateItemParam { R.betaResponseConfigurationUpdateItemParamTools = R.Present changes }
        custom = object ["type" .= String "custom", "name" .= String "notify"]
        added = object ["type" .= String "additional_tools", "role" .= String "developer", "tools" .= [custom]]
        updated = object ["type" .= String "configuration_update", "tools" .= object
          [ "add" .= [object ["definition" .= custom]]
          , "remove" .= [object ["type" .= String "function", "name" .= String "lookup"]] ]]
    toJSON (R.mkAdditionalToolsItemParam tools) `shouldBe` added
    toJSON (R.mkBetaAdditionalToolsItemParam tools) `shouldBe` added
    toJSON stable `shouldBe` updated
    toJSON beta `shouldBe` updated

  it "keeps status, request ID and retry delay on service and malformed HTTP errors" $ do
    raw <- either fail pure (eitherDecode
      "{\"error\":{\"type\":\"rate_limit_error\",\"code\":\"slow_down\",\"param\":null,\"message\":\"wait\"}}")
    let failure = R.httpFailure 429 (Just "r") (Just 4) raw
    (R.httpStatus failure, R.requestId failure, R.retryAfterSeconds failure) `shouldBe` (429, Just "r", Just 4)
    (R.errorCode . R.errorResponseError <$> R.errorBody failure) `shouldBe` Right (Just "slow_down")
    let bad = R.httpFailure 503 Nothing Nothing (object ["error" .= object []])
    R.httpStatus bad `shouldBe` 503
    R.errorBody bad `shouldSatisfy` isLeft

  it "preserves the service error for a missing response" $ do
    let body = object ["error" .= object
          ["type" .= String "invalid_request_error", "code" .= Null,
           "param" .= Null, "message" .= String "Response not found"]]
        failure = R.httpFailure 404 (Just "req_missing") Nothing body
    (R.httpStatus failure, R.requestId failure) `shouldBe` (404, Just "req_missing")
    fmap toJSON (R.errorBody failure) `shouldBe` Right body

  it "preserves arbitrary opaque IDs in path segments and JSON" $ property $ \raw ->
    let rid = T.pack raw
        parts = R.requestParts (R.Delete rid)
        result = R.mkDeletedResponse True rid
    in R.pathSegments parts == ["responses",rid] && decode (encode result) == Just result

  it "rejects conflicting create settings and allows clearing the parent" $ do
    let conflicting = "{\"previous_response_id\":\"prev\",\"conversation\":\"conv\"}"
    eitherDecode @R.CreateResponse conflicting `shouldSatisfy` isLeft
    eitherDecode @R.BetaTokenCountsBody conflicting `shouldSatisfy` isLeft
    eitherDecode @R.CreateResponse "{\"stream\":false,\"stream_options\":{}}" `shouldSatisfy` isLeft
    req <- either fail pure (eitherDecode @R.CreateResponse
      "{\"previous_response_id\":null,\"conversation\":\"conv\"}")
    R.createResponsePreviousResponseId req `shouldBe` R.Present Nothing

  it "rejects WebSocket stream_id in stable and beta HTTP create bodies" $ do
    let body = "{\"input\":\"hi\",\"stream\":true,\"stream_id\":\"lane.1\"}"
    eitherDecode @R.CreateResponse body `shouldSatisfy` isLeft
    eitherDecode @R.BetaCreateResponse body `shouldSatisfy` isLeft

  it "removes stream_id from both HTTP create extension maps and keeps unrelated keys" $ do
    extensions <- either fail pure (eitherDecode "{\"stream_id\":\"lane.1\",\"future\":42}")
    let stable = R.mkCreateResponse { R.createResponseExtra = extensions }
        beta = R.mkBetaCreateResponse { R.betaCreateResponseExtra = extensions }
        expected = Just (object ["future" .= Number 42])
    R.body (R.requestParts (R.Create stable)) `shouldBe` expected
    R.body (R.requestParts (R.BetaCreate R.Beta beta)) `shouldBe` expected

  it "requires a single audio source and a matching format for raw PCM" $ do
    let raw = "{\"type\":\"input_audio\",\"audio_url\":\"data:audio/pcm;base64,AA==\",\
              \\"format\":{\"type\":\"audio/pcm\",\"sample_rate\":24000}}"
    audio <- either fail pure (eitherDecode @R.InputAudioParam raw)
    Just (toJSON audio) `shouldBe` decode raw
    eitherDecode @R.InputAudioParam "{\"type\":\"input_audio\",\"audio_url\":\"data:audio/pcm;base64,AA==\"}"
      `shouldSatisfy` isLeft
    eitherDecode @R.InputAudioParam "{\"type\":\"input_audio\",\"audio_url\":\"data:audio/wav;base64,AA==\",\"file_id\":\"a\"}"
      `shouldSatisfy` isLeft
    eitherDecode @R.InputAudioParam "{\"type\":\"input_audio\",\"audio_url\":\"data:audio/mp3;base64,AA==\",\"format\":{\"type\":\"audio/wav\"}}"
      `shouldSatisfy` isLeft

  it "checks the execution-dependent video source and payload" $ do
    let server = "{\"type\":\"video_metadata_call\",\"id\":\"v\",\"call_id\":\"k\",\"execution\":\"server\",\"file_id\":\"file_a\"}"
    video <- either fail pure (eitherDecode @R.VideoInputItemParam server)
    Just (toJSON video) `shouldBe` decode server
    eitherDecode @R.VideoInputItemParam
      "{\"type\":\"video_metadata_call\",\"id\":\"v\",\"call_id\":\"k\",\"execution\":\"server\",\"video_id\":\"v\"}"
      `shouldSatisfy` isLeft
    eitherDecode @R.BetaVideoInputItemParam
      "{\"type\":\"video_read_call_output\",\"call_id\":\"k\",\"execution\":\"server\",\"status\":\"completed\",\"output\":{}}"
      `shouldSatisfy` isLeft
