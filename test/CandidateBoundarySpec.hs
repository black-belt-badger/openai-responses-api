{-# LANGUAGE AllowAmbiguousTypes #-}
{-# LANGUAGE OverloadedStrings #-}
{-# LANGUAGE ScopedTypeVariables #-}
{-# LANGUAGE TypeApplications #-}
module CandidateBoundarySpec (spec) where

import Data.Aeson (FromJSON, Result(..), Value(..), eitherDecode, encode, fromJSON, object, toJSON, (.=))
import Data.Aeson.Types (Pair)
import qualified Data.Aeson.KeyMap as KM
import qualified Data.ByteString.Lazy as B
import Data.Either (isLeft)
import Data.List (isInfixOf)
import Data.Maybe (isNothing)
import qualified Data.Text as T
import qualified OpenAI.Responses as R
import qualified OpenAI.Responses.API as Legacy
import Test.Hspec

accepts :: forall a. FromJSON a => Value -> Bool
accepts value = case fromJSON @a value of
  Success _ -> True
  Error _ -> False

sixRoutes :: [Pair] -> [Bool]
sixRoutes = map isNothing . sixRouteErrors

sixRouteErrors :: [Pair] -> [Maybe String]
sixRouteErrors fields =
  [ decodeError @R.CreateResponse http, decodeError @R.BetaCreateResponse http
  , decodeError @R.ResponsesClientEvent socket, decodeError @R.BetaResponsesClientEvent socket
  , decodeError @R.CompactResponseMethodPublicBody compact
  , decodeError @R.BetaCompactResponseMethodPublicBody compact
  ]
  where
    decodeError :: forall a. FromJSON a => Value -> Maybe String
    decodeError value = case fromJSON @a value of
      Success _ -> Nothing
      Error message -> Just message
    http = object fields
    socket = object (("type" .= String "response.create") : fields)
    compact = object (("model" .= String "fixture") : fields)

videoResult :: [Int] -> Value
videoResult = videoOutput "client" "c" . videoFrames

videoFrames :: [Int] -> Value
videoFrames seconds = object ["frames" .= map frame seconds]
  where
    frame n = object ["timestamp_seconds" .= n, "image_url" .= String
      "data:image/png;base64,iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+aESsAAAAASUVORK5CYII="]

videoOutput :: T.Text -> T.Text -> Value -> Value
videoOutput execution callId output =
  object ["type" .= String "video_read_call_output", "call_id" .= callId, "execution" .= execution,
          "status" .= String "completed", "output" .= output]

videoCall :: T.Text -> T.Text -> [T.Text] -> Value
videoCall execution callId modalities =
  object ["type" .= String "video_read_call", "call_id" .= callId, "execution" .= execution,
          "id" .= String "vrc_fixture", "status" .= String "completed", source .= String "clip",
          "start_seconds" .= (2 :: Int), "end_seconds" .= (4 :: Int), "modalities" .= modalities,
          "frames" .= object ["fps" .= (1 :: Int)]]
  where
    source = if execution == "server" then "file_id" else "video_id"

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
  let frameCall = videoCall "client" "c" ["frames"]
      videoInput items = ["input" .= items]
      acceptsVideo items = sixRoutes (videoInput items) `shouldBe` replicate 6 True
      rejectsVideo items message =
        map (maybe False (isInfixOf message)) (sixRouteErrors (videoInput items))
          `shouldBe` replicate 6 True
  it "checks every correlated client frame against the half-open interval on all six routes" $ do
    acceptsVideo [frameCall, videoResult [2,3]]
    rejectsVideo [frameCall, videoResult [1,2]] "outside the requested interval"
    rejectsVideo [frameCall, videoResult [2,4]] "outside the requested interval"
    rejectsVideo [frameCall, videoResult [5]] "outside the requested interval"
    rejectsVideo [videoCall "client" "c" ["audio"], videoResult [4]] "outside the requested interval"
  let metadataCall source = object
        ["type" .= String "video_metadata_call", "call_id" .= String "metadata",
         "id" .= String "vmc_fixture", "execution" .= String "client", "video_id" .= String source]
      metadataOutput fields output = object
        (["type" .= String "video_metadata_call_output", "call_id" .= String "metadata",
          "output" .= output] ++ fields)
      clipMetadata duration = object
        ["width" .= (1 :: Int), "height" .= (1 :: Int), "duration_seconds" .= (duration :: Int),
         "source_fps" .= (1 :: Int), "has_audio" .= False]
      clientMetadata = metadataOutput [] (clipMetadata 3)
      replayedMetadata = metadataOutput
        ["id" .= String "vmco_fixture", "execution" .= String "client"] (clipMetadata 3)
  it "caps the exclusive frame end at earlier client metadata on all six routes" $ do
    let readWith output frames = [metadataCall "clip", output, frameCall, videoResult frames]
        outside = "outside the requested interval"
    acceptsVideo (readWith clientMetadata [2])
    rejectsVideo (readWith clientMetadata [2,3]) outside
    rejectsVideo (readWith (metadataOutput [] (clipMetadata 2)) [3]) outside
    rejectsVideo (readWith replayedMetadata [3]) outside
    rejectsVideo (readWith (metadataOutput [] (clipMetadata 8)) [4]) outside
    rejectsVideo [metadataCall "clip", frameCall, clientMetadata, videoResult [3]] outside
  it "uses only earlier correlated client duration evidence on all six routes" $ do
    let readFrames = [frameCall, videoResult [3]]
    acceptsVideo (metadataCall "other" : clientMetadata : readFrames)
    acceptsVideo readFrames
    acceptsVideo (clientMetadata : readFrames)
    acceptsVideo (clientMetadata : metadataCall "clip" : readFrames)
    acceptsVideo (metadataCall "clip" : readFrames ++ [clientMetadata])
    acceptsVideo (metadataCall "clip" : metadataOutput [] (String "unreadable") : readFrames)
    acceptsVideo (metadataCall "clip" :
      metadataOutput ["execution" .= String "server"] (clipMetadata 3) : readFrames)
  it "requires nonempty frames in correlated client media on all six routes" $ do
    let missingFrames = "client video media requires at least one requested frame"
        audio = object ["audio_url" .= String "data:audio/wav;base64,AAA="]
    rejectsVideo [frameCall, videoResult []] missingFrames
    rejectsVideo [frameCall, videoOutput "client" "c" (object ["frames" .= Null])] missingFrames
    rejectsVideo [videoCall "client" "c" ["frames", "audio"],
                  videoOutput "client" "c" (object ["audio" .= audio])] missingFrames
  it "preserves diagnostics, unpaired outputs, request order and hosted replay on all six routes" $ do
    acceptsVideo [frameCall, videoOutput "client" "c" (String "unreadable")]
    acceptsVideo [frameCall, videoOutput "client" "other" (videoFrames [4])]
    acceptsVideo [videoResult []]
    acceptsVideo [videoResult [4], frameCall]
    acceptsVideo [videoCall "client" "c" ["audio"], videoResult []]
    acceptsVideo [videoCall "server" "c" ["frames"], videoOutput "server" "c" (videoFrames [4])]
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
  it "distinguishes namespaced tools and detects whole-server MCP overlap" $ do
    let fn ns = object ["type" .= String "function", "name" .= String "lookup", "namespace" .= String ns]
        mcp fields = object (["type" .= String "mcp", "server_label" .= String "catalog"] ++ fields)
        actual add remove = sixRoutes ["input" .= [object ["type" .= String "configuration_update",
              "tools" .= object ["add" .= [object ["reference" .= add]], "remove" .= [remove]]]]]
        method name = mcp ["name" .= String name]
    actual (fn "sales") (fn "support") `shouldBe` replicate 6 True
    actual (fn "sales") (fn "sales") `shouldBe` replicate 6 False
    actual (method "lookup") (method "search") `shouldBe` replicate 6 True
    actual (method "lookup") (mcp []) `shouldBe` replicate 6 False
    actual (mcp []) (method "lookup") `shouldBe` replicate 6 False
  it "rejects contradictory completion details on HTTP, SSE and WebSockets" $ do
    let problem = object ["code" .= String "server_error", "message" .= String "model failed"]
    event <- either fail pure (eitherDecode @Value (completion problem))
    case event of
      Object envelope | Just (Object response) <- KM.lookup "response" envelope -> do
        let interrupted = Object (KM.insert "incomplete_details" (object ["reason" .= String "steered"])
                            (KM.insert "error" Null response))
            stream = Object (KM.insert "response" interrupted envelope)
        map (\body -> [accepts @R.Response body, accepts @R.BetaResponse body, accepts @Legacy.Response body])
          [Object response, interrupted] `shouldBe` replicate 2 (replicate 3 False)
        [accepts @R.ResponseStreamEvent stream, accepts @R.BetaResponseStreamEvent stream,
         accepts @R.ResponsesServerEvent stream, accepts @R.BetaResponsesServerEvent stream]
          `shouldBe` replicate 4 False
      _ -> expectationFailure "expected completion fixture with response object"
  it "rejects video references in Conversations without an explicit tool" $ do
    let ref = object ["type" .= String "input_video_reference", "execution" .= String "client",
                      "video_id" .= String "clip1"]
    take 4 (sixRoutes ["conversation" .= String "conv_1",
                       "input" .= [object ["role" .= String "user", "content" .= [ref]]]])
      `shouldBe` replicate 4 False
  it "rejects video tools introduced by configuration in token counting" $ do
    let tool = object ["type" .= String "video_read", "execution" .= String "server"]
        request key = object ["input" .= [object ["type" .= String "configuration_update",
                       "tools" .= object [key .= [object ["definition" .= tool]]]]]]
        actual body = [accepts @R.TokenCountsBody body, accepts @R.BetaTokenCountsBody body]
    actual (request "add") `shouldBe` [False, False]
    actual (request "replace") `shouldBe` [False, False]
  it "applies video restrictions to inherited tools and respects explicit replacement" $ do
    let video mode key = object ["role" .= String "user", "content" .=
          [object ["type" .= String "input_video_reference", "execution" .= String mode, key .= String "file1"]]]
        client = video "client" "video_id"
        server = video "server" "file_id"
        prior = "previous_response_id" .= String "resp_prior"
        tool = object ["type" .= String "video_read", "execution" .= String "client"]
        update entries = object ["type" .= String "configuration_update",
                                 "tools" .= object ["replace" .= entries]]
    take 2 (sixRoutes [prior, "background" .= True, "store" .= False, "input" .= [client]])
      `shouldBe` [False, False]
    let fields = [prior, "multi_agent" .= object ["enabled" .= True], "input" .= [server]]
    accepts @R.BetaCreateResponse (object fields) `shouldBe` False
    accepts @R.BetaResponsesClientEvent (object (("type" .= String "response.create") : fields))
      `shouldBe` False
    sixRoutes [prior, "tools" .= [tool], "input" .= [update ([] :: [Value]), client]]
      `shouldBe` replicate 6 False
    sixRoutes [prior, "input" .= [update [object ["definition" .= tool]], client]]
      `shouldBe` replicate 6 True
  it "rejects a completion timestamp on incomplete HTTP, SSE and WebSocket responses" $ do
    event <- either fail pure (eitherDecode @Value (completion Null))
    case event of
      Object envelope | Just (Object response) <- KM.lookup "response" envelope -> do
        let partial = KM.insert "status" (String "incomplete") $
              KM.insert "incomplete_details" (object ["reason" .= String "steered"]) response
            checkBody body = do
              let snapshot = Object body
                  stream = Object (KM.insert "type" (String "response.incomplete") $
                                    KM.insert "response" snapshot envelope)
              pure [accepts @R.Response snapshot, accepts @R.BetaResponse snapshot,
                    accepts @R.ResponseStreamEvent stream, accepts @R.BetaResponseStreamEvent stream,
                    accepts @R.ResponsesServerEvent stream, accepts @R.BetaResponsesServerEvent stream]
        checkBody partial `shouldReturn` replicate 6 True
        checkBody (KM.insert "completed_at" (Number 2) partial) `shouldReturn` replicate 6 False
      _ -> expectationFailure "expected completion fixture with response object"
  it "enforces the 50 MiB decoded frame boundary within one base64 quartet" $ do
    let frame suffix = object ["timestamp_seconds" .= Number 0, "image_url" .= String
          ("data:image/png;base64," <> T.replicate ((50 * 1024 * 1024) `div` 3 * 4) "A" <> suffix)]
    accepts @R.VideoFrameParam (frame "AAA=") `shouldBe` True
    accepts @R.VideoFrameParam (frame "AAAA") `shouldBe` False
  it "requires a completed status or envelope for a non-null completion timestamp" $ do
    event <- either fail pure (eitherDecode @Value (completion Null))
    case event of
      Object envelope | Just (Object response) <- KM.lookup "response" envelope -> do
        let absentStatus = KM.delete "status" response
            timed = KM.insert "completed_at" (Number 2) absentStatus
            eventBody kind body = Object (KM.insert "type" (String kind) $
                                           KM.insert "response" (Object body) envelope)
            http body = [accepts @R.Response (Object body), accepts @R.BetaResponse (Object body)]
            stream body = [accepts @R.ResponseStreamEvent body, accepts @R.BetaResponseStreamEvent body,
                           accepts @R.ResponsesServerEvent body, accepts @R.BetaResponsesServerEvent body]
        http absentStatus `shouldBe` [True, True]
        http (KM.insert "completed_at" Null absentStatus) `shouldBe` [True, True]
        http timed `shouldBe` [False, False]
        stream (eventBody "response.queued" absentStatus) `shouldBe` replicate 4 True
        stream (eventBody "response.queued" timed) `shouldBe` replicate 4 False
        stream (eventBody "response.completed" timed) `shouldBe` replicate 4 True
      _ -> expectationFailure "expected completion fixture with response object"
  it "requires in-progress event snapshots to agree with the envelope" $ do
    event <- either fail pure (eitherDecode @Value (completion Null))
    case event of
      Object envelope | Just (Object response) <- KM.lookup "response" envelope -> do
        let actual status = let body = Object (KM.insert "type" (String "response.in_progress") $
                                  KM.insert "response" (Object (KM.insert "status" (String status) response)) envelope)
                            in [accepts @R.ResponseStreamEvent body, accepts @R.BetaResponseStreamEvent body,
                                accepts @R.ResponsesServerEvent body, accepts @R.BetaResponsesServerEvent body]
        actual "in_progress" `shouldBe` replicate 4 True
        actual "completed" `shouldBe` replicate 4 False
      _ -> expectationFailure "expected completion fixture with response object"
  it "preserves omitted and explicit null legacy response status" $ do
    let body fields = object (["id" .= String "resp", "output" .= ([] :: [Value])] ++ fields)
    accepts @Legacy.TextResponse (body []) `shouldBe` True
    accepts @Legacy.TextResponse (body ["status" .= Null]) `shouldBe` True
  it "limits combined inline media in video-read inputs" $ do
    let url = "data:image/png;base64," <> T.replicate (20 * 1024 * 1024) "A"
        image = object ["type" .= String "input_image", "image_url" .= String url, "detail" .= String "auto"]
        tool = object ["type" .= String "video_read", "execution" .= String "client"]
        body count = object ["tools" .= [tool], "input" .=
                     [object ["role" .= String "user", "content" .= replicate count image]]]
    accepts @R.CreateResponse (body 1) `shouldBe` True
    accepts @R.CreateResponse (body 26) `shouldBe` False
  it "accepts legacy completions with no meaningful incomplete reason" $ do
    let body fields = object (["id" .= String "resp", "output" .= ([] :: [Value])] ++ fields)
        completed = ["status" .= String "completed"]
        details = map (pure . ("incomplete_details" .=))
          [Null, object [], object ["reason" .= Null], object ["reason" .= String "  "]]
    mapM_ (\fields -> do
      fromJSON @Legacy.Response (body (completed ++ fields))
        `shouldBe` Success (Legacy.Response "resp" Legacy.Completed [])
      map (fromJSON @Legacy.TextResponse . body . (++ fields)) [completed, [], ["status" .= Null]]
        `shouldBe` replicate 3 (Success (Legacy.TextResponse "resp" []))) ([] : details)
  it "rejects meaningful incomplete reasons for explicit and implied legacy completion" $ do
    let body reason status = object (["id" .= String "resp", "output" .= ([] :: [Value]),
              "incomplete_details" .= object ["reason" .= String reason]] ++ status)
        completed = ["status" .= String "completed"]
    mapM_ (\reason -> do
      accepts @Legacy.Response (body reason completed) `shouldBe` False
      map (accepts @Legacy.TextResponse . body reason) [completed, [], ["status" .= Null]]
        `shouldBe` replicate 3 False) ["max_output_tokens", "steered", "future_reason"]
  it "excludes MCP tools that require approval from hosted video requests" $ do
    let hosted = object ["type" .= String "video_read", "execution" .= String "server"]
        mcp policy = object (["type" .= String "mcp", "server_label" .= String "fixture",
                             "server_url" .= String "https://example.invalid/mcp"] ++ policy)
        request policy = sixRoutes ["tools" .= [hosted, mcp policy]]
    request ["require_approval" .= String "never"] `shouldBe` replicate 6 True
    request ["require_approval" .= String "always"] `shouldBe` replicate 6 False
    request [] `shouldBe` replicate 6 False
    request ["require_approval" .= object ["always" .= object ["tool_names" .= [String "lookup"]]]]
      `shouldBe` replicate 6 False
    let names = [String "lookup"]
        exemptions n = "require_approval" .= object ["never" .= object ["tool_names" .= n]]
    request ["allowed_tools" .= names, exemptions names] `shouldBe` replicate 6 True
    request ["allowed_tools" .= object ["tool_names" .= names], exemptions names] `shouldBe` replicate 6 True
    request ["allowed_tools" .= names, exemptions [String "search"]] `shouldBe` replicate 6 False
    request [exemptions names] `shouldBe` replicate 6 False
    let readScope readOnly = object ["tool_names" .= names, "read_only" .= Bool readOnly]
        readPolicy readOnly = "require_approval" .= object
          ["always" .= readScope readOnly, "never" .= object ["tool_names" .= names]]
    request ["allowed_tools" .= readScope True, readPolicy False] `shouldBe` replicate 6 True
    request ["allowed_tools" .= readScope False, readPolicy True] `shouldBe` replicate 6 True
    request ["allowed_tools" .= readScope True, readPolicy True] `shouldBe` replicate 6 False
    request ["allowed_tools" .= names, readPolicy False] `shouldBe` replicate 6 False
    request ["allowed_tools" .= readScope True, "require_approval" .= object
      ["never" .= readScope False]] `shouldBe` replicate 6 False
  it "keeps the sibling of a removed dummy MCP method active until separately removed" $ do
    let mcp fields = object (["type" .= String "mcp", "server_label" .= String "fixture"] ++ fields)
        server = mcp ["server_url" .= String "https://example.invalid",
                      "allowed_tools" .= [String "dummy_a", String "dummy_b"]]
        update fields = object ["type" .= String "configuration_update", "tools" .= object fields]
        remove name = update ["remove" .= [mcp ["name" .= String name]]]
        hosted = update ["add" .= [object ["definition" .= object
          ["type" .= String "video_read", "execution" .= String "server"]]]]
        errors changes = sixRouteErrors ["tools" .= [server], "input" .= (changes ++ [hosted])]
        handoff = maybe False (isInfixOf "hosted video_read cannot use a client-handoff tool")
    map handoff (errors [remove "dummy_a", remove "dummy_a"]) `shouldBe` replicate 6 True
    errors [remove "dummy_a", remove "dummy_b"] `shouldBe` replicate 6 Nothing
  it "applies MCP method removals in order before enabling hosted video across all six routes" $ do
    let mcp label fields = object (["type" .= String "mcp", "server_label" .= String label] ++ fields)
        server fields = mcp "catalog" (("server_url" .= String "https://example.invalid/mcp") : fields)
        update key entries = object ["type" .= String "configuration_update", "tools" .= object [key .= entries]]
        removeMethod label name = update "remove" [mcp label ["name" .= String name]]
        removeLookup = removeMethod "catalog" "lookup"
        removeSearch = removeMethod "catalog" "search"
        removeServer = update "remove" [mcp "catalog" []]
        hosted key = update key [object ["definition" .= object
          ["type" .= String "video_read", "execution" .= String "server"]]]
        reference label fields = object ["reference" .= mcp label fields]
        method name = reference "catalog" ["name" .= String name]
        restore label fields = update "add" [reference label fields]
        restoreServer = restore "catalog" []
        restoreMethod name = update "add" [method name]
        names = [String "lookup", String "search"]
        exemption = "require_approval" .= object ["never" .= object ["tool_names" .= [String "search"]]]
        request fields changes = ["tools" .= [server fields], "input" .= changes]
        checkChanges fields changes expected =
          sixRoutes (request fields changes) `shouldBe` replicate 6 expected
        checkHandoff fields changes =
          map (maybe False (isInfixOf "hosted video_read cannot use a client-handoff tool"))
            (sixRouteErrors (request fields changes)) `shouldBe` replicate 6 True
    let allowed = ["allowed_tools" .= names, exemption]
    checkChanges allowed [removeSearch, hosted "add"] False
    checkChanges allowed [removeLookup, hosted "add"] True
    checkChanges allowed [hosted "add", removeLookup] False
    checkChanges allowed [removeMethod "other" "lookup", hosted "add"] False
    checkChanges allowed [removeMethod "catalog" "missing", hosted "add"] False
    checkChanges allowed [removeLookup, hosted "add", restoreServer] False
    checkChanges allowed [removeServer, hosted "add"] True
    checkChanges allowed [removeSearch, hosted "replace"] True
    checkChanges ["allowed_tools" .= names] [removeLookup, removeSearch, hosted "add"] True
    checkChanges [] [removeLookup, removeSearch, hosted "add"] False
    let filtered = ["allowed_tools" .= object ["tool_names" .= names, "read_only" .= True],
                    "require_approval" .= object ["never" .= object
                      ["tool_names" .= [String "search"], "read_only" .= True]]]
    checkChanges filtered [removeLookup, hosted "add"] True
    checkChanges filtered [removeSearch, hosted "add"] False
    let approval always = "require_approval" .= object
          ["always" .= always, "never" .= object ["tool_names" .= [String "search"]]]
        explicit = approval (object ["tool_names" .= [String "lookup"]])
        scoped = ["allowed_tools" .= names, explicit]
    checkChanges scoped [removeLookup, hosted "add"] True
    checkChanges scoped [removeSearch, hosted "add"] False
    checkChanges scoped [removeLookup, hosted "add", restoreServer] False
    checkChanges [explicit] [removeLookup, hosted "add"] False
    checkChanges ["allowed_tools" .= names, approval (object ["read_only" .= True])]
      [removeLookup, hosted "add"] False
    checkChanges ["allowed_tools" .= [String "search"], explicit] [hosted "add"] True
    checkChanges [explicit] [removeServer, restoreMethod "search", hosted "add"] True
    checkChanges [explicit] [removeServer, restoreMethod "lookup", hosted "add"] False
    checkChanges [explicit] [removeServer, restoreServer, hosted "add"] False
    checkChanges [explicit] [removeServer, restoreMethod "search", hosted "add", restoreMethod "lookup"] False
    checkChanges [explicit] [removeServer, restoreMethod "lookup", removeLookup, hosted "add"] True
    checkChanges [explicit] [removeServer, restore "unknown" ["name" .= String "search"], hosted "add"] False
    let noApproval = "require_approval" .= String "never"
        searchOnly = ["allowed_tools" .= [String "search"], noApproval]
    checkChanges [noApproval] [removeServer, restoreMethod "search", hosted "add"] True
    checkChanges searchOnly [removeSearch, restoreMethod "search", hosted "add"] True
    checkChanges searchOnly [removeSearch, restoreServer, hosted "add"] True
    checkChanges searchOnly [removeSearch, restoreMethod "lookup", hosted "add"] False
    checkChanges filtered [removeServer, restoreMethod "search", hosted "add"] True
    let discovered = ["require_approval" .= object
          ["always" .= object ["tool_names" .= [String "lookup"]], "never" .= object []]]
    checkChanges discovered [removeLookup, hosted "add"] True
    checkChanges discovered [removeLookup, removeLookup, hosted "add"] True
    checkChanges discovered [removeSearch, hosted "add"] False
    checkChanges discovered [removeLookup, hosted "add", restoreMethod "lookup"] False
    checkChanges discovered [removeLookup, hosted "add", restoreMethod "search"] True
    let redefine fields = update "add" [object ["definition" .= server fields]]
        approvalRequired = ["require_approval" .= String "always"]
        refresh fields = [restoreMethod "lookup", redefine fields, removeServer,
                          restoreMethod "lookup", hosted "add"]
    checkChanges approvalRequired (refresh [noApproval]) True
    checkChanges [noApproval] (refresh approvalRequired) False
    checkChanges [noApproval] (refresh searchOnly) False
    checkChanges approvalRequired [restoreMethod "lookup", redefine [noApproval], hosted "add"] True
    checkChanges approvalRequired
      [restoreMethod "lookup", redefine [noApproval], removeLookup, restoreMethod "lookup", hosted "add"] True
    let replayTools fields = object ["type" .= String "additional_tools",
          "role" .= String "developer", "tools" .= [server fields]]
    checkChanges approvalRequired [restoreMethod "lookup", replayTools [noApproval], hosted "add"] True
    checkChanges [noApproval]
      [restoreMethod "lookup", replayTools approvalRequired, removeServer, restoreMethod "lookup", hosted "add"] False
    -- Both method selections stay active, independent of their order.
    let selectBoth first second = [removeServer, restoreMethod first, restoreMethod second]
        searchNeedsApproval = ["allowed_tools" .= names, "require_approval" .= object
          ["always" .= object ["tool_names" .= [String "search"]],
           "never" .= object ["tool_names" .= [String "lookup"]]]]
    checkHandoff scoped (selectBoth "lookup" "search" ++ [hosted "add"])
    checkHandoff scoped (selectBoth "search" "lookup" ++ [hosted "add"])
    checkChanges scoped (selectBoth "lookup" "search" ++ [removeLookup, hosted "add"]) True
    checkHandoff scoped (selectBoth "lookup" "search" ++ [removeSearch, hosted "add"])
    checkHandoff searchNeedsApproval (selectBoth "lookup" "search" ++ [hosted "add"])
    checkHandoff searchNeedsApproval (selectBoth "search" "lookup" ++ [hosted "add"])
    checkChanges searchNeedsApproval (selectBoth "lookup" "search" ++ [removeSearch, hosted "add"]) True
    checkHandoff searchNeedsApproval (selectBoth "lookup" "search" ++ [removeLookup, hosted "add"])

    -- Replacement definitions provide the policy for same-update and later references.
    let definition fields = object ["definition" .= server fields]
        replacePolicy fields = update "replace" [definition fields]
        replaceAndRestore fields = [replacePolicy fields, removeServer, restoreMethod "lookup", hosted "add"]
        replaceWithMethod fields = update "replace" [method "lookup", definition fields]
    checkChanges approvalRequired (replaceAndRestore [noApproval]) True
    checkHandoff [noApproval] (replaceAndRestore approvalRequired)
    checkChanges approvalRequired [replaceWithMethod [noApproval], hosted "add"] True
    checkChanges [noApproval] [replacePolicy searchOnly, hosted "add"] True
    checkHandoff [noApproval] [replaceWithMethod searchOnly, hosted "add"]

    -- Policy changes are checked before any subsequent update can make them safe.
    checkChanges [noApproval] [hosted "add", redefine [noApproval]] True
    checkHandoff [noApproval] [hosted "add", redefine approvalRequired, removeServer]
    checkHandoff [noApproval] [hosted "add", replayTools approvalRequired, removeServer]

    -- Server metadata must not change the result of an ordered method update.
    let metadata = ["name" .= String "catalog display name", "namespace" .= String "inventory"]
    checkChanges (metadata ++ allowed) [removeLookup, hosted "add"] True
    checkChanges (metadata ++ allowed) [removeSearch, hosted "add"] False
  it "validates returned function audio on HTTP, SSE and WebSockets" $ do
    event <- either fail pure (eitherDecode @Value (completion Null))
    case event of
      Object envelope | Just (Object response) <- KM.lookup "response" envelope -> do
        let actual source = let audio = object (("type" .= String "input_audio") : source)
                                outputItem = object ["type" .= String "function_call_output",
                                  "id" .= String "out_1", "call_id" .= String "call_1",
                                  "status" .= String "completed", "output" .= [audio]]
                                body = Object (KM.insert "output" (toJSON [outputItem]) response)
                                stream = Object (KM.insert "response" body envelope)
                            in [accepts @R.Response body, accepts @R.BetaResponse body,
                                accepts @R.ResponseStreamEvent stream, accepts @R.BetaResponseStreamEvent stream,
                                accepts @R.ResponsesServerEvent stream, accepts @R.BetaResponsesServerEvent stream]
        actual ["audio_url" .= String "data:audio/wav;base64,AA=="] `shouldBe` replicate 6 True
        actual ["file_id" .= String "file1"] `shouldBe` replicate 6 True
        actual ["audio_url" .= String "data:audio/wav;base64,!!!!"] `shouldBe` replicate 6 False
        actual ["audio_url" .= String "https://example.invalid/clip.wav"] `shouldBe` replicate 6 False
      _ -> expectationFailure "expected completion fixture with response object"
