{-# LANGUAGE OverloadedStrings #-}

-- | Shared implementation of the generated codecs.
module OpenAI.Responses.Internal.Wire
  ( Optional(..), Field, required, optional, build, extras, field
  , literal, closed, forbid, check, hasTag, tagOf, audioSource, limits, addLane
  , boundedText, boundedArray, withoutParts, terminalStatus, completionFields, completionSnapshot, completedEventResponse
  ) where

import Control.Monad (unless, when)
import Data.Aeson (FromJSON(parseJSON), Key, Object, ToJSON(toJSON), Value(..), withText, (.:))
import qualified Data.Aeson.KeyMap as KM
import Data.Aeson.Types (Parser)
import Data.Scientific (Scientific)
import Data.Text (Text)
import qualified Data.Text as T

-- | Presence is independent of nullability. For example, an optional nullable
-- list can be Omitted, Present Nothing, or Present (Just []).
data Optional a = Omitted | Present a deriving (Eq, Show)

type Field = (Key, Maybe Value)

required :: ToJSON a => Key -> a -> Field
required key x = (key, Just (toJSON x))

optional :: ToJSON a => Key -> Optional a -> Field
optional key Omitted = (key, Nothing)
optional key (Present x) = required key x

-- Known fields always win over extensions, even when omitted.
build :: Object -> [Field] -> Value
build other fields = Object (KM.union known (extras other (map fst fields)))
  where
    known = KM.fromList [(key, x) | (key, Just x) <- fields]

extras :: Object -> [Key] -> Object
extras = foldr KM.delete

field :: FromJSON a => Object -> Key -> Parser (Optional a)
field o key
  | KM.member key o = Present <$> o .: key
  | otherwise = pure Omitted

literal :: Object -> Key -> Text -> Parser ()
literal o key expected = do
  actual <- o .: key
  check (actual == expected) ("expected " ++ show key ++ " = " ++ show expected)

closed :: Object -> [Key] -> Parser ()
closed o keys = check (null (extras o keys)) "unexpected field in closed object"

forbid :: Object -> [Key] -> Parser ()
forbid o keys = check (not (any (`KM.member` o) keys)) ("unexpected field from " ++ show keys)

check :: Bool -> String -> Parser ()
check ok reason = unless ok (fail reason)

tagOf :: Value -> Maybe Text
tagOf (Object o) | Just (String t) <- KM.lookup "type" o = Just t
tagOf _ = Nothing

hasTag :: Object -> Key -> [Text] -> Bool
hasTag o key tags = case KM.lookup key o of
  Just (Array xs) -> any (maybe False (`elem` tags) . tagOf) xs
  _ -> False

-- Apply exclusions before an extensible part codec can treat a tag as new.
withoutParts :: FromJSON a => Key -> [Text] -> Value -> Parser a
withoutParts key tags value@(Object o) =
  check (not (hasTag o key tags)) ("unexpected part in " ++ show key) *> parseJSON value
withoutParts _ _ _ = fail "expected an object with content or output"

audioSource :: Object -> Parser ()
audioSource o =
  check (KM.member "audio_url" o /= KM.member "file_id" o) "expected one audio source"

-- Numeric bounds apply to numbers, lengths to strings and arrays. The field
-- codec separately checks the wire type and whether null is allowed.
limits :: Object -> Key -> Maybe Scientific -> Maybe Scientific -> Bool -> Parser ()
limits o key low high exclusive = case KM.lookup key o of
  Just (Number x) -> within x
  Just (String x) -> within (fromIntegral (T.length x))
  Just (Array x) -> within (fromIntegral (length x))
  _ -> pure ()
  where
    within x = when (maybe False (if exclusive then (>= x) else (> x)) low
                  || maybe False (< x) high) (fail ("out of range: " ++ show key))

-- Bounds inside a union apply only to the matching alternative.
checkLength :: Maybe Int -> Maybe Int -> Int -> Parser ()
checkLength low high size =
  check (maybe True (<= size) low && maybe True (size <=) high) "length out of range"

boundedText :: Maybe Int -> Maybe Int -> Value -> Parser Text
boundedText low high = withText "string" $ \s -> do
  checkLength low high (T.length s)
  pure s

boundedArray :: FromJSON a => Maybe Int -> Maybe Int -> Value -> Parser a
boundedArray low high value@(Array items) =
  checkLength low high (length items) *> parseJSON value
boundedArray _ _ _ = fail "expected an array"

addLane :: Optional Text -> Value -> Value
addLane lane (Object o) = build o [optional "stream_id" lane]
addLane _ value = value

terminalStatus :: Object -> Text -> Parser ()
terminalStatus o expected = do
  response <- o .: "response"
  when (KM.member "status" response) (literal response "status" expected)
  completionFields response expected

completionFields :: Object -> Text -> Parser ()
completionFields response status
  | status == "completed" = do
      check (KM.lookup "error" response `elem` [Nothing, Just Null])
        "a completed response cannot carry an error"
      check (KM.lookup "incomplete_details" response `elem` [Nothing, Just Null])
        "a completed response cannot carry incomplete details"
  | otherwise = check (KM.lookup "completed_at" response `elem` [Nothing, Just Null])
      "only a completed response can carry a completion timestamp"

completionSnapshot :: Object -> Parser ()
completionSnapshot o
  | KM.member "status" o = o .: "status" >>= completionFields o
  | otherwise = completionFields o ""

-- The completed envelope supplies the status for validation only. Preserve
-- its omission in the typed payload so round trips keep the original shape.
completedEventResponse :: FromJSON a => (a -> a) -> Object -> Parser a
completedEventResponse omitStatus envelope = do
  response <- envelope .: "response"
  if KM.member "status" response
    then parseJSON (Object response)
    else omitStatus <$> parseJSON (Object (KM.insert "status" (String "completed") response))
