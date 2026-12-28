{-# LANGUAGE GADTs #-}
{-# LANGUAGE OverloadedStrings #-}

-- | Operation signatures and transport-independent HTTP request components.
-- Supply authentication, URL encoding, framing and IO in the client.
module OpenAI.Responses.HTTP
  ( Request(..), BetaOptions(..), RetrieveOptions(..), retrieveDefaults
  , ListOptions(..), listDefaults, Order(..), PageSize, pageSize, pageSizeValue
  , Method(..), RequestParts(..), QueryParam(..), requestParts
  , HttpFailure(..), httpFailure
  ) where

import Data.Aeson (Value, fromJSON, toJSON)
import qualified Data.Aeson as JSON
import Data.Text (Text)
import qualified Data.Text as T
import Data.Void (Void)
import OpenAI.Responses.Types

-- | The first index is the JSON success type. The second is the type of
-- an individual SSE data payload. Void rules out SSE for JSON-only operations.
data Request result event where
  Create :: CreateResponse -> Request Response ResponseStreamEvent
  Retrieve :: Text -> RetrieveOptions -> Request Response ResponseStreamEvent
  Delete :: Text -> Request DeletedResponse Void
  Cancel :: Text -> Request Response Void
  ListInputs :: Text -> ListOptions -> Request ResponseItemList Void
  CountInputTokens :: TokenCountsBody -> Request TokenCountsResource Void
  Compact :: CompactResponseMethodPublicBody -> Request CompactResource Void
  BetaCreate :: BetaOptions -> BetaCreateResponse -> Request BetaResponse BetaResponseStreamEvent
  BetaRetrieve :: BetaOptions -> Text -> RetrieveOptions -> Request BetaResponse BetaResponseStreamEvent
  BetaDelete :: BetaOptions -> Text -> Request DeletedResponse Void
  BetaCancel :: BetaOptions -> Text -> Request BetaResponse Void
  BetaListInputs :: BetaOptions -> Text -> ListOptions -> Request BetaResponseItemList Void
  BetaCountInputTokens :: BetaOptions -> BetaTokenCountsBody -> Request TokenCountsResource Void
  BetaCompact :: BetaOptions -> BetaCompactResponseMethodPublicBody -> Request BetaCompactResource Void

-- | Both select the beta route. Only the second opts in to the feature header.
data BetaOptions = Beta | MultiAgentV1 deriving (Eq, Show)

data RetrieveOptions = RetrieveOptions
  { retrieveInclude :: Optional [IncludeEnum]
  , stream :: Optional Bool
  , startingAfter :: Optional Integer
  , includeObfuscation :: Optional Bool
  } deriving (Eq, Show)

retrieveDefaults :: RetrieveOptions
retrieveDefaults = RetrieveOptions Omitted Omitted Omitted Omitted

data ListOptions = ListOptions
  { limit :: Optional PageSize
  , order :: Optional Order
  , after :: Optional Text
  , listInclude :: Optional [IncludeEnum]
  } deriving (Eq, Show)

listDefaults :: ListOptions
listDefaults = ListOptions Omitted Omitted Omitted Omitted

data Order = Ascending | Descending deriving (Eq, Show)

newtype PageSize = PageSize Int deriving (Eq, Show)

pageSize :: Int -> Maybe PageSize
pageSize n | n >= 1 && n <= 100 = Just (PageSize n)
           | otherwise = Nothing

pageSizeValue :: PageSize -> Int
pageSizeValue (PageSize n) = n

data Method = GET | POST | DELETE deriving (Eq, Show)

-- | Arrays are kept distinct from scalar values and missing parameters.
data QueryParam = Scalar Text Text | ArrayParam Text [Text] deriving (Eq, Show)

-- | Segments are relative to /v1. Each opaque ID is one unescaped segment,
-- even when it contains a slash. Headers contain only operation-specific fields.
data RequestParts = RequestParts
  { method :: Method
  , pathSegments :: [Text]
  , query :: [QueryParam]
  , headers :: [(Text, Text)]
  , body :: Maybe Value
  } deriving (Eq, Show)

requestParts :: Request result event -> RequestParts
requestParts request = case request of
  Create payload -> post [] (toJSON payload)
  Retrieve rid opts -> getResponse rid opts
  Delete rid -> delete rid
  Cancel rid -> cancel rid
  ListInputs rid opts -> inputs rid opts
  CountInputTokens payload -> post ["input_tokens"] (toJSON payload)
  Compact payload -> post ["compact"] (toJSON payload)
  BetaCreate flags payload -> beta flags (post [] (toJSON payload))
  BetaRetrieve flags rid opts -> beta flags (getResponse rid opts)
  BetaDelete flags rid -> beta flags (delete rid)
  BetaCancel flags rid -> beta flags (cancel rid)
  BetaListInputs flags rid opts -> beta flags (inputs rid opts)
  BetaCountInputTokens flags payload -> beta flags (post ["input_tokens"] (toJSON payload))
  BetaCompact flags payload -> beta flags (post ["compact"] (toJSON payload))
  where
    post suffix payload = RequestParts POST ("responses" : suffix) [] [] (Just payload)
    delete rid = RequestParts DELETE ["responses", rid] [] [] Nothing
    cancel rid = RequestParts POST ["responses", rid, "cancel"] [] [] Nothing
    getResponse rid opts = RequestParts GET ["responses", rid] (retrieveQuery opts) [] Nothing
    inputs rid opts = RequestParts GET ["responses", rid, "input_items"] (listQuery opts) [] Nothing
    beta flags parts = parts
      { query = Scalar "beta" "true" : query parts
      , headers = case flags of
          Beta -> []
          MultiAgentV1 -> [("OpenAI-Beta", "responses_multi_agent=v1")]
      }

param :: (a -> QueryParam) -> Optional a -> [QueryParam]
param _ Omitted = []
param render (Present x) = [render x]

include :: [IncludeEnum] -> QueryParam
include = ArrayParam "include" . map includeEnumText

retrieveQuery :: RetrieveOptions -> [QueryParam]
retrieveQuery opts = concat
  [ param include (retrieveInclude opts)
  , param (Scalar "stream" . boolean) (stream opts)
  , param (Scalar "starting_after" . T.pack . show) (startingAfter opts)
  , param (Scalar "include_obfuscation" . boolean) (includeObfuscation opts)
  ]
  where
    boolean True = "true"
    boolean False = "false"

listQuery :: ListOptions -> [QueryParam]
listQuery opts = concat
  [ param (Scalar "limit" . T.pack . show . pageSizeValue) (limit opts)
  , param (Scalar "order" . direction) (order opts)
  , param (Scalar "after") (after opts)
  , param include (listInclude opts)
  ]
  where
    direction Ascending = "asc"
    direction Descending = "desc"

-- | Keep transport diagnostics even if the body is missing or malformed.
-- Retry-After is in seconds. No retry policy is implied.
data HttpFailure = HttpFailure
  { httpStatus :: Int
  , requestId :: Maybe Text
  , retryAfterSeconds :: Maybe Integer
  , errorBody :: Either String ErrorResponse
  } deriving (Eq, Show)

httpFailure :: Int -> Maybe Text -> Maybe Integer -> Value -> HttpFailure
httpFailure status rid delay value = HttpFailure status rid delay $ case fromJSON value of
  JSON.Success problem -> Right problem
  JSON.Error reason -> Left reason
