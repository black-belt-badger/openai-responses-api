{-# LANGUAGE OverloadedStrings #-}
module OpenAI.Responses.API
  ( TextRequest(..), TextResponse(..), Response(..), Outcome(..), Output(..)
  , FunctionCall(..), ServiceError(..), completedText
  ) where

import Data.Aeson
import Data.Aeson.Types (Parser)
import qualified Data.Aeson.KeyMap as KM
import Data.Text (Text)
import qualified Data.Text as T
import OpenAI.Responses.Internal.Wire (completionFields)

data TextRequest = TextRequest { model :: Text, input :: Text } deriving (Eq, Show)

instance ToJSON TextRequest where
  toJSON req = object ["model" .= model req, "input" .= input req]

data TextResponse = TextResponse { responseId :: Text, textSegments :: [Text] }
  deriving (Eq, Show)

data Response = Response { identifier :: Text, outcome :: Outcome, output :: [Output] }
  deriving (Eq, Show)

data Outcome = Completed | Incomplete (Maybe Text) | Failed (Maybe ServiceError)
             | OtherStatus Text deriving (Eq, Show)

data Output = Answer Text | Refusal Text | ToolCall FunctionCall | OtherOutput Text
  deriving (Eq, Show)

data FunctionCall = FunctionCall { callId :: Text, functionName :: Text, arguments :: Text }
  deriving (Eq, Show)

data ServiceError = ServiceError { errorCode :: Maybe Text, errorMessage :: Text }
  deriving (Eq, Show)

instance FromJSON ServiceError where
  parseJSON = withObject "Service error" $ \o -> ServiceError <$> o .:? "code" <*> o .: "message"

-- Legacy projections ignore incomplete details unless they supply a reason.
legacyCompletionFields :: Object -> Text -> Parser ()
legacyCompletionFields o
  | Just (Object details) <- KM.lookup "incomplete_details" o
  , Just (String reason) <- KM.lookup "reason" details
  , not (T.null (T.strip reason)) = completionFields o
  | otherwise = completionFields (KM.delete "incomplete_details" o)

instance FromJSON Response where
  parseJSON = withObject "Response" $ \o -> do
    status <- o .: "status"
    legacyCompletionFields o status
    state <- case status of
      "completed" -> pure Completed
      "incomplete" -> do
        details <- o .:? "incomplete_details"
        Incomplete <$> maybe (pure Nothing) (.:? "reason") details
      "failed" -> Failed <$> o .:? "error"
      _ -> pure (OtherStatus status)
    Response <$> o .: "id" <*> pure state <*> parseOutput o

parseOutput :: Object -> Parser [Output]
parseOutput o = (o .: "output" :: Parser [Value]) >>= fmap concat . traverse item
  where
    item = withObject "Output item" $ \v -> do
      kind <- v .: "type"
      case kind of
        "message" -> (v .: "content" :: Parser [Value]) >>= traverse part
        "function_call" -> do
          call <- FunctionCall <$> v .: "call_id" <*> v .: "name" <*> v .: "arguments"
          pure [ToolCall call]
        _ -> pure [OtherOutput kind]
    part = withObject "Content part" $ \v -> do
      kind <- v .: "type"
      case kind of
        "output_text" -> Answer <$> v .: "text"
        "refusal" -> Refusal <$> v .: "refusal"
        _ -> pure (OtherOutput kind)

-- | Project a finished text response. Other outcomes remain available in 'Response'.
completedText :: Response -> Either String TextResponse
completedText r = case outcome r of
  Completed -> case [t | Refusal t <- output r] of
    [] -> Right (TextResponse (identifier r) [t | Answer t <- output r])
    reasons -> Left ("Refusal: " ++ show reasons)
  state -> Left ("Response status: " ++ show state)

instance FromJSON TextResponse where
  parseJSON = withObject "Text response" $ \o -> do
    -- Earlier versions also accepted text fixtures without a status.
    -- Legacy text callers also treat explicit null as an omitted status.
    status <- o .:? "status" :: Parser (Maybe Text)
    r <- case status of
      Nothing -> do
        legacyCompletionFields o "completed"
        Response <$> o .: "id" <*> pure Completed <*> parseOutput o
      Just _ -> parseJSON (Object o)
    either fail pure (completedText r)
