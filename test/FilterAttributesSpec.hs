{-# LANGUAGE AllowAmbiguousTypes #-}
{-# LANGUAGE OverloadedStrings #-}
{-# LANGUAGE ScopedTypeVariables #-}
{-# LANGUAGE TypeApplications #-}

module FilterAttributesSpec (spec) where

import Data.Aeson (FromJSON, ToJSON, Value, fromJSON, object, toJSON, (.=))
import qualified Data.Aeson as JSON
import Data.Aeson.Key (fromString)
import Data.Text (Text)
import qualified OpenAI.Responses as R
import Test.Hspec

spec :: Spec
spec = do
  describe "file-search filter union" $ do
    it "accepts a pinned comparison filter in HTTP create" $
      preserves @R.CreateResponse (createWithFilter knownFilter)
    it "rejects an unmapped top-level filter in stable HTTP create" $
      rejects @R.CreateResponse (createWithFilter newFilter)
    it "rejects an unmapped nested filter in beta HTTP create" $
      rejects @R.BetaCreateResponse (createWithFilter (object ["type" .= ("and" :: Text), "filters" .= [knownFilter, newFilter]]))
    it "rejects an unmapped filter in stable WebSocket create" $
      rejects @R.ResponsesClientEvent (socketWithFilter newFilter)
    it "rejects a malformed known comparison filter" $
      rejects @R.CreateResponse (createWithFilter (object ["type" .= ("eq" :: Text)]))
  describe "file-search response attributes" $ do
    it "accepts a map with sixteen entries and a 64-character key" $
      preserves @R.OutputItem (searchResult (attributes 16 64))
    it "rejects seventeen entries in a known file-search output item" $
      rejects @R.OutputItem (searchResult (attributes 17 64))
    it "rejects a 65-character key in a known file-search output item" $
      rejects @R.OutputItem (searchResult (attributes 1 65))

preserves :: forall a. (FromJSON a, ToJSON a) => Value -> Expectation
preserves input = case fromJSON @a input of
  JSON.Error reason -> expectationFailure reason
  JSON.Success result -> toJSON result `shouldBe` input

rejects :: forall a. (FromJSON a, ToJSON a) => Value -> Expectation
rejects input = case fromJSON @a input of
  JSON.Error _ -> pure ()
  JSON.Success result -> expectationFailure ("accepted " ++ show (toJSON result))

knownFilter, newFilter :: Value
knownFilter = object ["type" .= ("eq" :: Text), "key" .= ("tag" :: Text), "value" .= ("example" :: Text)]
newFilter = object ["type" .= ("invented_filter" :: Text), "key" .= ("tag" :: Text)]

fileSearch :: Value -> Value
fileSearch filters = object
  ["type" .= ("file_search" :: Text), "vector_store_ids" .= (["vs_local"] :: [Text]), "filters" .= filters]

createWithFilter, socketWithFilter :: Value -> Value
createWithFilter filters = object ["input" .= ("hello" :: Text), "tools" .= [fileSearch filters]]
socketWithFilter filters = object
  ["type" .= ("response.create" :: Text), "input" .= ("hello" :: Text), "tools" .= [fileSearch filters]]

searchResult :: Value -> Value
searchResult attrs = object
  [ "type" .= ("file_search_call" :: Text), "id" .= ("fs_local" :: Text), "status" .= ("completed" :: Text)
  , "queries" .= ([] :: [Text]), "results" .= [object ["attributes" .= attrs]]
  ]

attributes :: Int -> Int -> Value
attributes count keyLength = object
  ((fromString (replicate keyLength 'x') .= True) :
    [(fromString ("key" ++ show i) .= True) | i <- [2 .. count]])
