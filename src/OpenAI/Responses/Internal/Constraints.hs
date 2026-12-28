{-# LANGUAGE OverloadedStrings #-}

-- | Cross-field rules and request constraints on shared wire types.
module OpenAI.Responses.Internal.Constraints
  ( lineage, streamingOptions, mcpEndpoint, itemReference, audioFormat
  , identifierField, tunnelField, base64Field, mapBounds
  , videoSource, videoMetadata, videoOutput, inlineMedia
  ) where

import Control.Monad (unless, when)
import Data.Aeson (Key, Object, Value(..), (.:))
import qualified Data.Aeson.Key as Key
import qualified Data.ByteString.Base64 as Base64
import qualified Data.Text.Encoding as TE
import qualified Data.Aeson.KeyMap as KM
import Data.Aeson.Types (Parser)
import Data.Char (isAscii, isAlphaNum)
import Data.Foldable (toList)
import Data.List (nub)
import qualified Data.Text as T
import OpenAI.Responses.Internal.Wire (check, forbid, tagOf)

-- Non-string and absent values are handled by the enclosing field decoder.
textField :: Object -> Key -> (T.Text -> Bool) -> Parser ()
textField o key predicate = case KM.lookup key o of
  Just (String value) -> check (predicate value) ("invalid " ++ T.unpack (Key.toText key))
  _ -> pure ()

identifierField :: Object -> Key -> Parser ()
identifierField o key = textField o key $ T.all $ \c ->
  isAscii c && (isAlphaNum c || c `elem` ("_.-" :: String))

tunnelField :: Object -> Key -> Parser ()
tunnelField o key = textField o key $ \value -> case T.stripPrefix "tunnel_" value of
  Just suffix -> T.length suffix == 32 && T.all lowerOrDigit suffix
  Nothing -> False
  where lowerOrDigit c = ('a' <= c && c <= 'z') || ('0' <= c && c <= '9')

base64Field :: Object -> Key -> Parser ()
base64Field o key = textField o key $ either (const False) (const True) . Base64.decode . TE.encodeUtf8

mapBounds :: Int -> Int -> Object -> Parser ()
mapBounds count keyLength o =
  check (KM.size o <= count && all ((<= keyLength) . T.length . Key.toText) (KM.keys o))
    "attribute map exceeds the maximum count or key length"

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
  let (prefix, rest) = T.breakOn ";" url
      declared = KM.lookup "format" o >>= tagOf
      formats =
        [ ("data:audio/" <> alias, "audio/" <> canonical)
        | (canonical, aliases) <- [ ("pcm", ["pcm"]), ("wav", ["wav","wave","x-wav"])
                                  , ("mpeg", ["mpeg","mp3"]), ("mp4", ["mp4","m4a","x-m4a"])
                                  , ("webm", ["webm"]), ("ogg", ["ogg"]) ]
        , alias <- aliases ]
  case lookup prefix formats of
    Just expected | not (T.null rest) ->
      check (declared == Just expected || (declared == Nothing && expected /= "audio/pcm"))
        "audio format missing or incompatible with data URL"
    _ -> fail "expected an audio data URL"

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
  let (header, bytes) = T.breakOn "," (T.stripStart url)
      allowed = if key == "image_url" then ["image/png","image/jpeg"]
                else map ("audio/" <>) ["pcm","wav","wave","x-wav","mp4","m4a","x-m4a"]
      isBase64 c = isAscii c && (isAlphaNum c || c == '+' || c == '/')
  case T.splitOn ";" header of
    media : params -> do
      check (media `elem` map ("data:" <>) allowed && "base64" `elem` map T.toLower params)
        "expected inline base64 media"
      check (maybe False (isBase64 . fst) (T.uncons (T.stripStart (T.drop 1 bytes))))
        "missing base64 media"
    [] -> fail "empty media URL"
