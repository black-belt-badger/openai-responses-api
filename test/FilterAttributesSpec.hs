{-# LANGUAGE AllowAmbiguousTypes #-}
{-# LANGUAGE OverloadedStrings #-}
{-# LANGUAGE ScopedTypeVariables #-}
{-# LANGUAGE TypeApplications #-}

module FilterAttributesSpec (spec) where

import Control.Monad (forM_)
import Data.Aeson (FromJSON, ToJSON, Value(..), fromJSON, object, toJSON, (.=))
import qualified Data.Aeson as JSON
import Data.Aeson.Key (fromString, fromText)
import qualified Data.Aeson.KeyMap as KM
import Data.Text (Text)
import qualified Data.Text as T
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
    it "builds a recursive filter and checks a returned tool before reuse" $ do
      let tag = R.RequestFiltersComparisonFilter
            (R.ComparisonFilter R.ComparisonFilterTypeEq "tag" (R.ComparisonFilterValueText "example"))
          group op = R.RequestFiltersCompoundFilter . R.RequestCompoundFilter op
          filters = group R.CompoundFilterTypeAnd [tag, group R.CompoundFilterTypeOr [tag]]
          tool = (R.mkRequestFileSearchTool ["vs_local"])
            { R.requestFileSearchToolFilters = R.Present (Just filters) }
          expected = nested knownFilter
          req = R.mkCreateResponse
            { R.createResponseInput = R.Present (R.InputParamText "hello")
            , R.createResponseTools = R.Present [R.RequestToolFileSearch tool] }
      R.body (R.requestParts (R.Create req)) `shouldBe` Just (createWithFilter expected)
      toJSON (R.ResponseContextToolFileSearch tool) `shouldBe` fileSearch expected
      toJSON (R.ToolSearchOutputToolFileSearch tool) `shouldBe` fileSearch expected
      toJSON (R.RequestConfigurationToolDefinitionFileSearch tool) `shouldBe` fileSearch expected
      toJSON (R.RequestReplayToolFileSearch tool) `shouldBe` fileSearch expected
      case fromJSON (fileSearch expected) of
        JSON.Success reply -> R.replayFileSearchTool reply `shouldBe` Right tool
        JSON.Error reason -> expectationFailure reason
    it "retains omitted, null and empty filters and extension fields during conversion" $ do
      let fields = ["type" .= String "file_search", "vector_store_ids" .= [String "vs"], "future" .= True]
          empty = object ["type" .= String "or", "filters" .= ([] :: [Value])]
      forM_ [[], ["filters" .= Null], ["filters" .= empty]] $ \filters -> do
        let value = object (fields ++ filters)
        case fromJSON value of
          JSON.Success reply -> (toJSON <$> R.replayFileSearchTool reply) `shouldBe` Right value
          JSON.Error reason -> expectationFailure reason
    it "keeps unfamiliar filters in replies and reports the first unsupported child on replay" $
      forM_ [newFilter, nested newFilter] $ \filters -> do
        let value = fileSearch filters
        preserves @R.Tool value
        preserves @R.ReplayTool value
        case fromJSON value of
          JSON.Success reply -> case R.replayFileSearchTool reply of
            Left raw -> Object raw `shouldBe` newFilter
            Right _ -> expectationFailure "unexpected replay of an unfamiliar filter"
          JSON.Error reason -> expectationFailure reason
        rejects @R.RequestTool value
        rejects @R.ResponseContextTool value
        rejects @R.ToolSearchOutputTool value
        rejects @R.RequestConfigurationToolDefinition value
        rejects @R.RequestReplayTool value
    it "rejects malformed comparison members even in extensible reply filters" $
      forM_ [object ["type" .= String "eq"], object ["type" .= Null], object []] $ \bad -> do
        rejects @R.Tool (fileSearch (nested bad))
        rejects @R.RequestFileSearchTool (fileSearch (nested bad))
    it "checks the described result count and score bounds on both sides" $ do
      let options n score = object
            [ "type" .= String "file_search", "vector_store_ids" .= [String "vs"]
            , "max_num_results" .= Number n, "ranking_options" .= object ["score_threshold" .= Number score] ]
          result score = object ["score" .= Number score]
      forM_ [(1, 0), (50, 1)] $ \(n, score) -> do
        preserves @R.RequestFileSearchTool (options n score)
        preserves @R.FileSearchTool (options n score)
        preserves @R.FileSearchToolCallResultsValueElement (result score)
      forM_ [(0, 0), (51, 1), (10, -0.01), (10, 1.01)] $ \(n, score) -> do
        rejects @R.RequestFileSearchTool (options n score)
        rejects @R.FileSearchTool (options n score)
      forM_ [-0.01, 1.01] $ \score -> rejects @R.FileSearchToolCallResultsValueElement (result score)
  describe "file-search response attributes" $ do
    it "accepts a map with sixteen entries and a 64-character key" $
      preserves @R.OutputItem (searchResult (attributes 16 64))
    it "rejects seventeen entries in a known file-search output item" $
      rejects @R.OutputItem (searchResult (attributes 17 64))
    it "rejects a 65-character key in a known file-search output item" $
      rejects @R.OutputItem (searchResult (attributes 1 65))
    it "counts Unicode characters independently in keys and values" $ do
      let attrs k n = object [fromText (T.replicate k "🌍") .= T.replicate n "🌍"]
      preserves @R.BetaOutputItem (searchResult (attrs 64 512))
      rejects @R.BetaOutputItem (searchResult (attrs 65 512))
      rejects @R.BetaOutputItem (searchResult (attrs 64 513))
      rejects @R.OutputItem (searchResult (attrs 1 513))
    it "retains null, empty and mixed typed maps while excluding null entries" $ do
      let mixed = object ["flag" .= True, "score" .= Number 0.25, "note" .= String ""]
      forM_ [Null, object [], mixed] $ \value -> do
        preserves @R.OutputItem (searchResult value)
        preserves @R.BetaOutputItem (searchResult value)
      case fromJSON @R.VectorStoreFileAttributes mixed of
        JSON.Success (Just attrs) -> KM.lookup "flag" (R.vectorStoreFileAttributesEntries attrs)
          `shouldBe` Just (R.VectorStoreFileAttributesValueEntryBool True)
        _ -> expectationFailure "expected typed attributes"
      rejects @R.VectorStoreFileAttributes (object ["entry" .= Null])
      rejects @R.VectorStoreFileAttributes (attributes 17 2)

  it "applies the distinct string-only metadata limits to both create envelopes" $ do
    let pairs n = object [fromString (show i) .= String "ok" | i <- [1 :: Int .. n]]
        entry k n = object [fromText (T.replicate k "x") .= T.replicate n "y"]
        create attrs = object ["metadata" .= attrs]
        command attrs = object ["type" .= String "response.create", "metadata" .= attrs]
    forM_ [Null, object [], pairs 16, entry 64 512] $ \attrs -> do
      preserves @R.CreateResponse (create attrs)
      preserves @R.BetaResponsesClientEvent (command attrs)
    forM_ [object ["score" .= True], pairs 17, entry 65 512, entry 64 513] $ \attrs -> do
      rejects @R.CreateResponse (create attrs)
      rejects @R.BetaCreateResponse (create attrs)
      rejects @R.ResponsesClientEvent (command attrs)
      rejects @R.BetaResponsesClientEvent (command attrs)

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

nested :: Value -> Value
nested leaf = object ["type" .= String "and", "filters" .=
  [knownFilter, object ["type" .= String "or", "filters" .= [leaf]]]]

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
