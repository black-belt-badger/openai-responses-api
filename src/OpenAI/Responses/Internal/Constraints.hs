{-# LANGUAGE OverloadedStrings #-}

-- | Cross-field rules and request constraints on shared wire types.
module OpenAI.Responses.Internal.Constraints
  ( lineage, streamingOptions, mcpEndpoint, itemReference, audioFormat, toolAudioUrl
  , backgroundWindow, finalCompactionTrigger, videoTools, configurationUpdate
  , distinctToolChanges, increasingFrameTimes, tokenCountVideo
  , identifierField, fileIdField, serverLabelField, tunnelField, utcField, uriField
  , audioChunkField, audioChunkLimit, mapBounds, metadataField, utf8Limit
  , videoSource, videoMetadata, videoOutput, inlineMedia
  ) where

import Control.Monad (unless, when)
import Data.Aeson (Key, Object, Value(..), (.:))
import qualified Data.Aeson.Key as Key
import qualified Data.Aeson.KeyMap as KM
import Data.Aeson.Types (Parser)
import qualified Data.ByteString as BS
import qualified Data.ByteString.Base64 as Base64
import Data.Char (isAscii, isAlpha, isAlphaNum, isHexDigit)
import Data.Foldable (toList)
import Data.List (find, nub)
import Data.Maybe (maybeToList, fromMaybe, isJust, mapMaybe)
import qualified Data.Text as T
import qualified Data.Text.Encoding as TE
import Data.Time (UTCTime, defaultTimeLocale, parseTimeM)
import Network.HTTP.Types.URI (urlDecode)
import Network.URI (isURI)
import OpenAI.Responses.Internal.Wire (check, forbid, tagOf)

-- Non-string and absent values are handled by the enclosing field decoder.
textField :: Object -> Key -> (T.Text -> Bool) -> Parser ()
textField o key predicate = case KM.lookup key o of
  Just (String value) -> check (predicate value) ("invalid " ++ T.unpack (Key.toText key))
  _ -> pure ()

utf8Limit :: Int -> Object -> Key -> Parser ()
utf8Limit bytes o key = textField o key ((<= bytes) . BS.length . TE.encodeUtf8)

identifierChar :: String -> Char -> Bool
identifierChar extra c = isAscii c && (isAlphaNum c || c `elem` extra)

identifierField :: String -> Object -> Key -> Parser ()
identifierField extra o key = textField o key $ \value ->
  not (T.null value) && T.all (identifierChar extra) value

fileIdField :: Object -> Key -> Parser ()
fileIdField o key = textField o key $ \value ->
  "file" `T.isPrefixOf` value && T.all (identifierChar "_-") value

serverLabelField :: Object -> Key -> Parser ()
serverLabelField o key = textField o key $ \value -> case T.uncons value of
  Just (c, rest) -> isAscii c && isAlpha c && T.all (identifierChar "_-") rest
  Nothing -> False

tunnelField :: Object -> Key -> Parser ()
tunnelField o key = textField o key $ \value -> case T.stripPrefix "tunnel_" value of
  Just suffix -> T.length suffix == 32 && T.all lowerOrDigit suffix
  Nothing -> False
  where lowerOrDigit c = ('a' <= c && c <= 'z') || ('0' <= c && c <= '9')

-- Input timestamps also permit an explicit zero offset. Keep the original text.
utcField :: Bool -> Object -> Key -> Parser ()
utcField allowOffset o key = textField o key $ \value ->
  case T.stripSuffix "Z" value of
    Just stamp -> valid stamp
    Nothing -> allowOffset && maybe False valid (T.stripSuffix "+00:00" value)
  where
    valid stamp = not ("." `T.isSuffixOf` stamp)
      && isJust (parseTimeM False defaultTimeLocale "%Y-%m-%dT%H:%M:%S%Q" (T.unpack stamp) :: Maybe UTCTime)

uriField :: Object -> Key -> Parser ()
uriField o key = textField o key valid
  where
    -- Avoid building a linked list of characters for multi-MiB inline media.
    valid url
      | "data:" `T.isPrefixOf` url
      , (header, bytes) <- T.breakOn "," url
      , not (T.null bytes)
      , T.all (identifierChar "+/=%") (T.drop 1 bytes) =
          isURI (T.unpack header) && all validEscape (drop 1 (T.splitOn "%" bytes))
      | otherwise = isURI (T.unpack url)
    validEscape chunk = let hex = T.take 2 chunk in T.length hex == 2 && T.all isHexDigit hex

-- Each append is an independently padded standard Base64 stream. The last
-- quartet can encode one, two or three bytes, even at the same encoded length.
audioChunkLimit :: Int
audioChunkLimit = 256 * 1024

audioChunkField :: Object -> Key -> Parser ()
audioChunkField o key = textField o key $ \value ->
  T.length value <= 4 * ((audioChunkLimit + 2) `div` 3)
    && case Base64.decode (TE.encodeUtf8 value) of
      Right bytes -> BS.length bytes <= audioChunkLimit
      Left _ -> False

mapBounds :: Int -> Int -> Object -> Parser ()
mapBounds count keyLength o =
  check (KM.size o <= count && all ((<= keyLength) . T.length . Key.toText) (KM.keys o))
    "map exceeds the maximum count or key length"

-- Metadata has the same size limits as file attributes but only string values.
-- Leave omitted and null metadata to the enclosing record.
metadataField :: Object -> Key -> Parser ()
metadataField o key = case KM.lookup key o of
  Just (Object entries) -> do
    mapBounds 16 64 entries
    check (all valid (KM.elems entries)) "invalid metadata value"
  _ -> pure ()
  where
    valid (String value) = T.length value <= 512
    valid _ = False

supplied :: Object -> Key -> Bool
supplied o key = case KM.lookup key o of
  Nothing -> False
  Just Null -> False
  _ -> True

lineage :: Object -> Parser ()
lineage o =
  check (not (supplied o "conversation" && supplied o "previous_response_id"))
    "conversation and previous_response_id are mutually exclusive"

streamingOptions :: Object -> Parser ()
streamingOptions o =
  when (supplied o "stream_options") $
    check (KM.lookup "stream" o == Just (Bool True)) "stream_options requires stream=true"

-- An automatic tier is resolved by the service using the project's settings.
-- Reject explicit nonstandard tiers; the wire payload cannot reveal that default.
backgroundWindow :: Object -> Parser ()
backgroundWindow o = case KM.lookup "background_options" o of
  Just (Object options)
    | KM.lookup "completion_window" options `elem` [Just (String "2h"), Just (String "8h")] -> do
        check (KM.lookup "background" o == Just (Bool True)) "discounted windows require background=true"
        check (KM.lookup "stream" o `elem` [Nothing, Just (Bool False)]) "discounted windows cannot stream"
        check (KM.lookup "service_tier" o `elem` [Nothing, Just Null, Just (String "auto"), Just (String "default")])
          "discounted windows require Standard processing"
  _ -> pure ()

finalCompactionTrigger :: Value -> Parser ()
finalCompactionTrigger (Array items) = check (ordered (toList items)) "compaction_trigger must be the final input item"
  where
    ordered (item : rest@(_ : _)) = tagOf item /= Just "compaction_trigger" && ordered rest
    ordered _ = True
finalCompactionTrigger _ = pure ()

configurationUpdate :: Object -> Parser ()
configurationUpdate o = check (any (supplied o) ["reasoning", "text", "tools"])
  "configuration_update requires reasoning, text or tools"

arrayField :: Object -> Key -> [Value]
arrayField fields key = case KM.lookup key fields of
  Just (Array values) -> toList values
  _ -> []

-- Names distinguish client functions, custom tools and namespaces. The
-- execution-selectable built-ins (shell, tool_search, video_read) are singletons.
sameTool :: Value -> Value -> Bool
sameTool (Object a) (Object b) =
  all (\k -> selectorField a k == selectorField b k) ["type", "name", "server_label", "namespace"]
sameTool _ _ = False

selectorField :: Object -> Key -> Maybe Value
selectorField o key = if supplied o key then KM.lookup key o else Nothing

overlappingTools :: Value -> Value -> Bool
overlappingTools a@(Object left) b@(Object right)
  | tagOf a == Just "mcp", tagOf b == Just "mcp" =
      selectorField left "server_label" == selectorField right "server_label"
        && (not (supplied left "name" && supplied right "name") || sameTool a b)
overlappingTools a b = sameTool a b

-- An MCP definition identifies a server. Preserve extension fields on the wire,
-- but only a reference can select a method in the validation state.
definitionTool :: Value -> Value
definitionTool tool@(Object fields)
  | tagOf tool == Just "mcp" = Object (KM.delete "namespace" (KM.delete "name" fields))
definitionTool tool = tool

toolEntries :: Object -> Key -> [Value]
toolEntries update key =
  [tool | Object entry <- arrayField update key,
          tool <- map definitionTool (maybeToList (KM.lookup "definition" entry)) ++ maybeToList (KM.lookup "reference" entry)]

distinctToolChanges :: Object -> Parser ()
distinctToolChanges update =
  check (not (any overlaps additions)) "tools.add and tools.remove must select different tools"
  where
    additions = toolEntries update "add"
    overlaps tool = any (overlappingTools tool) (arrayField update "remove")

tokenCountVideo :: Object -> Parser ()
tokenCountVideo request = check (all ((/= Just "video_read") . tagOf) (topLevel ++ nested))
  "video_read does not support token counting"
  where
    topLevel = arrayField request "tools"
    nested = concatMap toolsIn (arrayField request "input")
    toolsIn item@(Object fields) = case tagOf item of
      Just "configuration_update" | Just (Object update) <- KM.lookup "tools" fields ->
        toolEntries update "add" ++ toolEntries update "replace"
      Just "additional_tools" -> arrayField fields "tools"
      _ -> []
    toolsIn _ = []

increasingFrameTimes :: Object -> Parser ()
increasingFrameTimes media =
  check (and (zipWith (<) times (drop 1 times))) "frame timestamps must increase strictly"
  where
    times = [n | Object frame <- arrayField media "frames",
                 Just (Number n) <- [KM.lookup "timestamp_seconds" frame]]

-- Discovery leaves the set open. A removal excludes a name even before
-- discovery, while still allowing for other methods to exist.
data MethodScope = NamedMethods [Value] | DiscoveredExcept [Value]

data ActiveTool = ActiveTool Value | ActiveMcp Value MethodScope

methodScope :: Object -> MethodScope
methodScope fields = case KM.lookup "allowed_tools" fields of
  Just (Array names) -> NamedMethods (toList names)
  Just (Object scope) -> filterNames scope
  _ -> DiscoveredExcept []

filterNames :: Object -> MethodScope
filterNames fields = case KM.lookup "tool_names" fields of
  Just (Array names) -> NamedMethods (toList names)
  _ -> DiscoveredExcept []

includesMethod :: MethodScope -> Value -> Bool
includesMethod (NamedMethods names) name = name `elem` names
includesMethod (DiscoveredExcept excluded) name = name `notElem` excluded

scopesOverlap :: MethodScope -> MethodScope -> Bool
scopesOverlap (NamedMethods names) scope = any (includesMethod scope) names
scopesOverlap scope (NamedMethods names) = any (includesMethod scope) names
scopesOverlap (DiscoveredExcept _) (DiscoveredExcept _) = True

mcpRequiresHandoff :: Object -> MethodScope -> Bool
mcpRequiresHandoff fields methods = any needsApproval applicable
  where
    allowed = case KM.lookup "allowed_tools" fields of
      Just (Object scope) -> selectorField scope "read_only"
      _ -> Nothing
    applicable = [Bool readOnly | readOnly <- [False, True],
                                  maybe True (== Bool readOnly) allowed]
    needsApproval readOnly = case KM.lookup "require_approval" fields of
      Just (String "never") -> False
      Just (Object filters) ->
        scopesOverlap methods (approvalScope filters "always" readOnly)
          || not (coveredBy (approvalScope filters "never" readOnly))
      _ -> not (coveredBy (NamedMethods []))
    approvalScope filters key readOnly = case KM.lookup key filters of
      Just (Object scope) | maybe True (== readOnly) (selectorField scope "read_only") ->
        filterNames scope
      _ -> NamedMethods []
    coveredBy (DiscoveredExcept _) = True -- An approval filter cannot exclude names.
    coveredBy (NamedMethods exempt) = case methods of
      NamedMethods names -> all (`elem` exempt) names
      DiscoveredExcept _ -> False

requiresHandoff :: ActiveTool -> Bool
requiresHandoff (ActiveMcp (Object fields) methods) = mcpRequiresHandoff fields methods
requiresHandoff (ActiveTool tool@(Object fields)) = case tagOf tool of
  Just "tool_search" -> KM.lookup "execution" fields == Just (String "client")
  Just "shell" -> case KM.lookup "environment" fields >>= tagOf of
    Just "container_auto" -> False
    Just "container_reference" -> False
    _ -> True
  tag -> tag `elem` map Just ["function", "custom", "namespace", "computer", "computer_use_preview", "apply_patch"]
requiresHandoff _ = False

activate :: Value -> ActiveTool
activate tool@(Object fields) | tagOf tool == Just "mcp" = ActiveMcp tool (methodScope fields)
activate tool = ActiveTool tool

activeValue :: ActiveTool -> Value
activeValue (ActiveTool tool) = tool
activeValue (ActiveMcp tool _) = tool

mcpMethodReference :: Value -> Maybe Value
mcpMethodReference ref@(Object fields) | tagOf ref == Just "mcp" = selectorField fields "name"
mcpMethodReference _ = Nothing

removeActiveTool :: ActiveTool -> Value -> Maybe ActiveTool
removeActiveTool active@(ActiveMcp server methods) ref
  | not (overlappingTools server ref) = Just active
  | Just name <- mcpMethodReference ref = Just (ActiveMcp server (exclude name methods))
  | otherwise = Nothing -- A matching server reference with no method removes the server.
  where
    exclude name (NamedMethods names) = NamedMethods (filter (/= name) names)
    exclude name scope@(DiscoveredExcept excluded)
      | includesMethod scope name = DiscoveredExcept (name : excluded)
      | otherwise = scope
removeActiveTool active@(ActiveTool tool) ref
  | sameTool tool ref = Nothing
  | otherwise = Just active

resolveToolReference :: [Value] -> Value -> ActiveTool
resolveToolReference known ref@(Object selector)
  | Just name <- mcpMethodReference ref =
      case find (sameTool (Object (KM.delete "name" selector))) known of
        Just server@(Object fields) | includesMethod (methodScope fields) name ->
          ActiveMcp server (NamedMethods [name])
        -- Without a matching definition the method's approval policy is unknown.
        _ -> ActiveMcp (Object (KM.delete "name" selector)) (NamedMethods [name])
resolveToolReference known ref = activate (fromMaybe ref (find (sameTool ref) known))

-- Keep definitions independently of the active set so references can restore
-- disabled tools. Method selections only belong to the active set.
applyToolUpdate :: [Value] -> [ActiveTool] -> Object -> ([Value], [ActiveTool])
applyToolUpdate known active update = (known', next)
  where
    replacing = KM.member "replace" update
    entries = [entry | Object entry <- arrayField update (if replacing then "replace" else "add")]
    definitions = map definitionTool (mapMaybe (KM.lookup "definition") entries)
    known' = definitions ++ filter (not . superseded definitions) known
    references = mapMaybe (KM.lookup "reference") entries
    additions = map activate definitions ++ map (resolveToolReference known') references
    wholeTools = definitions ++ filter (not . isJust . mcpMethodReference) references
    superseded tools tool = any (sameTool tool) tools
    next | replacing = additions
         | otherwise = additions ++ foldl' remove retained (arrayField update "remove")
    retained = filter (not . superseded wholeTools . activeValue) active
    remove tools ref = mapMaybe (`removeActiveTool` ref) tools

videoTools :: Bool -> Object -> Parser ()
videoTools beta request = do
  validateReadFrames input
  validateActive activeInitial >>= walk False initial activeInitial input
  where
    input = arrayField request "input"
    initial = map definitionTool (arrayField request "tools")
    activeInitial = map activate initial
    walk _ _ _ [] _ = pure ()
    walk reset known active (item@(Object fields) : rest) mode = case tagOf item of
      Just "configuration_update" | Just (Object update) <- KM.lookup "tools" fields ->
        let (known', active') = applyToolUpdate known active update
        in validateActive active' >>= walk (reset || KM.member "replace" update) known' active' rest
      Just "additional_tools" ->
        let added = map definitionTool (arrayField fields "tools")
            updatedMcp tool = any (sameTool tool) (filter ((== Just "mcp") . tagOf) added)
            active' = map activate added ++ filter (not . updatedMcp . activeValue) active
        in validateActive active' >>= walk reset (added ++ known) active' rest
      _ -> do
        when (supplied fields "content" && KM.lookup "role" fields == Just (String "user")
              && tagOf item `elem` [Nothing, Just "message"]) $
          mapM_ (checkReference reset active mode) (arrayField fields "content")
        walk reset known active rest mode
    walk reset known active (_ : rest) mode = walk reset known active rest mode

    checkReference reset active mode part@(Object fields) | tagOf part == Just "input_video_reference" = do
      check (not (supplied request "conversation")) "video references cannot be used with a conversation"
      validateVideoRequest active (KM.lookup "execution" fields)
      case mode of
        Just execution ->
          check (KM.lookup "execution" fields == Just execution)
            "video_read and each new video reference must have matching execution"
        Nothing ->
          check (not reset && supplied request "previous_response_id")
            "a fresh video reference requires video_read"
    checkReference _ _ _ _ = pure ()

    validateActive tools = case [o | ActiveTool t@(Object o) <- tools, tagOf t == Just "video_read"] of
      [] -> pure Nothing
      [tool] -> do
        let execution = KM.lookup "execution" tool
        validateVideoRequest tools execution
        pure execution
      _ -> fail "video_read can only be supplied once"

    -- Count the wire representation, including prefixes and escape characters.
    mediaBytes = foldl' (\total url -> total + fromIntegral (BS.length (TE.encodeUtf8 url))) (0 :: Integer)
      [ url | Object item <- arrayField request "input"
      , key <- ["content", "output"], part@(Object media) <- arrayField item key
      , (kind, field) <- [("input_image", "image_url"), ("input_audio", "audio_url")]
      , tagOf part == Just kind
      , Just (String url) <- [KM.lookup field media], "data:" `T.isPrefixOf` T.stripStart url ]

    validateVideoRequest tools execution = do
      check (mediaBytes < 512 * 1024 * 1024) "inline video request media must be below 512 MiB"
      when (execution == Just (String "server")) $ do
        check (not (any requiresHandoff tools)) "hosted video_read cannot use a client-handoff tool"
        case KM.lookup "multi_agent" request of
          Just (Object config) | beta -> check (KM.lookup "enabled" config /= Just (Bool True))
            "hosted video_read cannot use multi-agent mode"
          _ -> pure ()
      when (KM.lookup "background" request == Just (Bool True)) $ do
        check (KM.lookup "store" request == Just (Bool False)) "background video_read requires store=false"
        check (not (supplied request "previous_response_id")) "background video_read requires inline history"
      check (not (supplied request "conversation")) "video_read cannot be used with a conversation"

-- Only earlier inline items provide context here. A continuation can supply
-- an output without replaying its call or the metadata for its source.
validateReadFrames :: [Value] -> Parser ()
validateReadFrames = walk KM.empty KM.empty KM.empty
  where
    walk calls metadataCalls durations (item@(Object fields) : rest)
      | Just (String callId) <- KM.lookup "call_id" fields =
          let key = Key.fromText callId
          in case tagOf item of
            Just "video_metadata_call"
              | isClient fields
              , Just source <- videoKey fields ->
                  walk calls (KM.insert key source metadataCalls) durations rest
              | otherwise -> walk calls (KM.delete key metadataCalls) durations rest
            Just "video_metadata_call_output"
              | not (isServer fields) -- Omitted execution defaults to client.
              , Just source <- KM.lookup key metadataCalls
              , Just (Object metadata) <- KM.lookup "output" fields
              , Just (Number duration) <- KM.lookup "duration_seconds" metadata ->
                  walk calls metadataCalls (KM.insert source duration durations) rest
            Just "video_read_call"
              | isClient fields
              , Just (Number start) <- KM.lookup "start_seconds" fields
              , Just (Number end) <- KM.lookup "end_seconds" fields ->
                  let framesRequested = String "frames" `elem` arrayField fields "modalities"
                      call = (start, end, framesRequested, videoKey fields)
                  in walk (KM.insert key call calls) metadataCalls durations rest
              | otherwise -> walk (KM.delete key calls) metadataCalls durations rest
            Just "video_read_call_output"
              | isClient fields
              , Just (start, end, framesRequested, source) <- KM.lookup key calls
              , Just (Object media) <- KM.lookup "output" fields -> do
                  let frames = arrayField media "frames"
                      cappedEnd = maybe end (min end) (source >>= (`KM.lookup` durations))
                  when framesRequested $
                    check (not (null frames)) "client video media requires at least one requested frame"
                  mapM_ (checkTimestamp start cappedEnd) frames
                  walk calls metadataCalls durations rest
            _ -> walk calls metadataCalls durations rest
    walk calls metadataCalls durations (_ : rest) = walk calls metadataCalls durations rest
    walk _ _ _ [] = pure ()

    isClient fields = KM.lookup "execution" fields == Just (String "client")
    videoKey fields = case KM.lookup "video_id" fields of
      Just (String source) -> Just (Key.fromText source)
      _ -> Nothing
    checkTimestamp start end (Object frame)
      | Just (Number timestamp) <- KM.lookup "timestamp_seconds" frame =
          check (start <= timestamp && timestamp < end)
            "video frame timestamp is outside the requested interval"
    checkTimestamp _ _ _ = pure () -- The frame decoder checks the field's shape.

-- Each endpoint field is optional, but the request must supply one of them.
mcpEndpoint :: Object -> Parser ()
mcpEndpoint o = check (any (supplied o) ["server_url", "connector_id", "tunnel_id"])
  "MCP requires server_url, connector_id or tunnel_id"

-- A message can have an ID without a type. Leave its content to the
-- message codecs, including the transport-specific media alternatives.
itemReference :: Object -> Parser ()
itemReference o = unless (supplied o "type") $ forbid o ["role", "content"]

-- Handle MIME aliases before comparing a supplied format. Raw PCM has no
-- container and requires an explicit sample rate (checked by its own codec).
audioFormat :: Object -> Parser ()
audioFormat o = do
  url <- o .: "audio_url"
  let declared = KM.lookup "format" o >>= tagOf
      formats =
        [ ("audio/" <> alias, "audio/" <> canonical)
        | (canonical, aliases) <- [ ("pcm", ["pcm"]), ("wav", ["wav","wave","x-wav"])
                                  , ("mpeg", ["mpeg","mp3"]), ("mp4", ["mp4","m4a","x-m4a"])
                                  , ("webm", ["webm"]), ("ogg", ["ogg"]) ]
        , alias <- aliases ]
  (media, _, _) <- dataUrl url
  case lookup media formats of
    Just expected ->
      check (declared == Just expected || (declared == Nothing && expected /= "audio/pcm"))
        "audio format missing or incompatible with data URL"
    _ -> fail "expected an audio data URL"

-- Returned audio formats are extensible. Validate the transport encoding
-- without applying the closed request format union to replies.
toolAudioUrl :: Object -> Parser ()
toolAudioUrl o = when (supplied o "audio_url") $ do
  url <- o .: "audio_url"
  (media, _, _) <- dataUrl url
  check (not (T.null (T.drop 6 media)) && "audio/" `T.isPrefixOf` media)
    "expected an audio data URL"

isServer :: Object -> Bool
isServer o = KM.lookup "execution" o == Just (String "server")

videoSource :: Object -> Parser ()
videoSource o = do
  let (source, other) = if isServer o then ("file_id", "video_id") else ("video_id", "file_id")
  check (supplied o source && not (supplied o other)) "video source does not match execution"
  case KM.lookup "modalities" o of
    Just (Array xs) -> do
      check (length xs <= 2 && length xs == length (nub (toList xs))) "invalid video modalities"
      when (String "frames" `elem` xs) $
        check (supplied o "frames") "missing video frame options"
    _ -> pure ()

videoMetadata :: Object -> Parser ()
videoMetadata o = case KM.lookup "output" o of
  Just (Object result) | not (isServer o) ->
    check (supplied result "source_fps") "client video metadata requires source_fps"
  _ -> pure () -- The output union also accepts diagnostic strings.

videoOutput :: Object -> Parser ()
videoOutput o = case KM.lookup "output" o of
  Just (Object result) -> do
    let frames = case KM.lookup "frames" result of
          Just (Array xs) -> not (null xs)
          _ -> False
    when (isServer o) $
      check (frames || supplied result "audio") "empty server media"
    case KM.lookup "audio" result of
      Just (Object audio) -> do
        url <- audio .: "audio_url"
        let pcm = "data:audio/pcm;" `T.isPrefixOf` T.stripStart url
        check (pcm == isServer o) "audio encoding does not match video execution"
      _ -> pure ()
  _ -> pure () -- A diagnostic string is also allowed.

inlineMedia :: Object -> Key -> Parser ()
inlineMedia o key = do
  url <- o .: key
  (media, payload, decodedBytes) <- dataUrl (T.stripStart url)
  -- The video frame and audio patterns require a literal first base64 character.
  check (not ("%" `T.isPrefixOf` payload)) "escaped initial video media character"
  let allowed = if key == "image_url" then ["image/png","image/jpeg"]
                else map ("audio/" <>) ["pcm","wav","wave","x-wav","mp4","m4a","x-m4a"]
  check (media `elem` allowed) "invalid inline media type"
  when (key == "image_url") $
    check (decodedBytes <= 50 * 1024 * 1024) "decoded video frame exceeds 50 MiB"

-- Validate the encoding but keep the original spelling for the wire record.
dataUrl :: T.Text -> Parser (T.Text, T.Text, Int)
dataUrl url = do
  body <- maybe (fail "expected a data URL") pure (T.stripPrefix "data:" url)
  let (header, rest) = T.breakOn "," body
      payload = T.stripStart (T.drop 1 rest)
      bytes = TE.encodeUtf8 payload
      -- Decode once, keeping literal '+' bytes. A malformed escape leaves a
      -- '%' behind, which the strict base64 decoder rejects.
      base64 = if "%" `T.isInfixOf` payload then urlDecode False bytes else bytes
      marker p = T.toLower p == "base64"
      parameter p = let (name, value) = T.breakOn "=" p in not (T.null name || T.null value)
  case T.splitOn ";" header of
    media : params -> do
      check (length (filter marker params) == 1 && all (\p -> marker p || parameter p) params)
        "invalid data URL parameters"
      check (not (T.null payload)) "missing base64 media"
      case Base64.decode base64 of
        Left _ -> fail "invalid base64 media"
        Right decoded -> pure (media, payload, BS.length decoded)
    [] -> fail "empty media URL"
