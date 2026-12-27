{-# LANGUAGE OverloadedStrings #-}
module OpenAI.Responses.API (TextRequest(..), TextResponse(..)) where

import Data.Aeson
import Data.Aeson.Types (Parser)
import Data.Text (Text)

data TextRequest = TextRequest { model :: Text, input :: Text }
  deriving (Eq, Show)

instance ToJSON TextRequest where
  toJSON req = object ["model" .= model req, "input" .= input req]

-- | Text segments in wire order. Tool calls and other non-text output are skipped.
data TextResponse = TextResponse { responseId :: Text, textSegments :: [Text] }
  deriving (Eq, Show)

instance FromJSON TextResponse where
  parseJSON = withObject "Response" $ \o ->
    TextResponse <$> o .: "id" <*> ((o .: "output" :: Parser [Value]) >>= fmap concat . traverse messageText)

messageText :: Value -> Parser [Text]
messageText = withObject "Output item" $ \o -> do
  kind <- o .: "type"
  if kind == ("message" :: Text)
    then (o .: "content" :: Parser [Value]) >>= fmap concat . traverse contentText
    else pure []

contentText :: Value -> Parser [Text]
contentText = withObject "Content part" $ \o -> do
  kind <- o .: "type"
  if kind == ("output_text" :: Text) then (:[]) <$> o .: "text" else pure []
