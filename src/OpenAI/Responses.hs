-- | Pure Responses protocol. Import qualified. The HTTP client supplies
-- credentials, framing, transport, timeouts, retries and resource management.
module OpenAI.Responses
  ( module OpenAI.Responses.Types
  , module OpenAI.Responses.HTTP
  , replayMessage, betaReplayMessage, replayItem, betaReplayItem, replayFileSearchTool
  , textCreate, socketCreate, bufferAppend, functionResult, continueFunction, socketContinueFunction
  , Terminal(..), terminal, betaTerminal
  ) where

import Data.Aeson (FromJSON, Object, ToJSON, fromJSON, toJSON)
import qualified Data.Aeson as JSON
import qualified Data.ByteString as BS
import qualified Data.ByteString.Base64 as Base64
import Data.Text (Text)
import qualified Data.Text.Encoding as TE
import OpenAI.Responses.HTTP
import OpenAI.Responses.Internal.Constraints (audioChunkLimit)
import OpenAI.Responses.Types

textCreate :: Text -> Text -> CreateResponse
textCreate model prompt = mkCreateResponse
  { createResponseModel = Present model
  , createResponseInput = Present (InputParamText prompt)
  }

-- | A flat response.create message. Use the record fields for generate,
-- stream_id, tools and the other creation options.
socketCreate :: Text -> ResponsesWebSocketInput -> ResponsesClientEventResponseCreate
socketCreate model input = mkResponsesClientEventResponseCreate
  { responsesClientEventResponseCreateModel = Present model
  , responsesClientEventResponseCreateInput = Present input
  }

-- | Construct an independent WebSocket audio append from one byte to 256 KiB
-- of raw audio. The buffer ID and optional lane must also pass the wire checks.
bufferAppend :: Text -> Optional Text -> BS.ByteString -> Maybe ResponseContentPartBufferAppendEvent
bufferAppend buffer lane bytes
  | BS.null bytes || BS.length bytes > audioChunkLimit = Nothing
  | otherwise = checkedConversion (ResponseContentPartBufferAppendEvent buffer lane encoded)
  where
    encoded = TE.decodeUtf8 (Base64.encode bytes)

-- | Only items supported by the request schema can be replayed. Keep the
-- original output if conversion fails, including any unknown nested objects.
replayItem :: OutputItem -> Maybe Item
replayItem = checkedConversion

-- | Like 'replayItem', retaining beta agent fields.
betaReplayItem :: BetaOutputItem -> Maybe BetaItem
betaReplayItem = checkedConversion

-- Use the generated request decoder so that nested limits and discriminator
-- rules agree with a request read directly from the wire.
checkedConversion :: (ToJSON a, FromJSON b) => a -> Maybe b
checkedConversion value = case fromJSON (toJSON value) of
  JSON.Success result -> Just result
  JSON.Error _ -> Nothing

-- | Copy a returned file-search tool into a request. Report the first
-- unsupported filter, even inside several nested and/or groups.
replayFileSearchTool :: FileSearchTool -> Either Object RequestFileSearchTool
replayFileSearchTool tool = do
  filters <- case fileSearchToolFilters tool of
    Omitted -> Right Omitted
    Present value -> Present <$> traverse convert value
  pure RequestFileSearchTool
    { requestFileSearchToolVectorStoreIds = fileSearchToolVectorStoreIds tool
    , requestFileSearchToolMaxNumResults = fileSearchToolMaxNumResults tool
    , requestFileSearchToolRankingOptions = fileSearchToolRankingOptions tool
    , requestFileSearchToolFilters = filters
    , requestFileSearchToolExtra = fileSearchToolExtra tool
    }
  where
    convert (FiltersComparisonFilter f) = Right (RequestFiltersComparisonFilter f)
    convert (FiltersCompoundFilter f) = compound f
    convert (UnknownFilters raw) = Left raw
    compound (CompoundFilter op children) =
      RequestFiltersCompoundFilter . RequestCompoundFilter op <$> traverse child children
    child (CompoundFilterFiltersElementComparisonFilter f) = Right (RequestFiltersComparisonFilter f)
    child (CompoundFilterFiltersElementCompoundFilter f) = compound f
    child (UnknownCompoundFilterFiltersElement raw) = Left raw

-- | Prepare an assistant message for 'ItemMessage'. Return the first
-- unsupported part or annotation intact, without dropping any content.
replayMessage :: OutputMessage -> Either Object ReplayMessage
replayMessage message = do
  parts <- traverse replayPart (outputMessageContent message)
  pure ReplayMessage
    { replayMessageId = outputMessageId message
    , replayMessageContent = parts
    , replayMessagePhase = outputMessagePhase message
    , replayMessageStatus = outputMessageStatus message
    , replayMessageExtra = outputMessageExtra message
    }

-- | Like 'replayMessage', retaining the agent on the beta route.
betaReplayMessage :: BetaOutputMessage -> Either Object BetaReplayMessage
betaReplayMessage message = do
  parts <- traverse replayPart (betaOutputMessageContent message)
  pure BetaReplayMessage
    { betaReplayMessageAgent = betaOutputMessageAgent message
    , betaReplayMessageId = betaOutputMessageId message
    , betaReplayMessageContent = parts
    , betaReplayMessagePhase = betaOutputMessagePhase message
    , betaReplayMessageStatus = betaOutputMessageStatus message
    , betaReplayMessageExtra = betaOutputMessageExtra message
    }

replayPart :: OutputMessageContent -> Either Object RequestOutputMessageContent
replayPart (UnknownOutputMessageContent raw) = Left raw
replayPart (OutputMessageContentRefusal refusal) = Right (RequestOutputMessageContentRefusal refusal)
replayPart (OutputMessageContentOutputText part) = do
  annotations <- traverse replayAnnotation (outputTextContentAnnotations part)
  pure (RequestOutputMessageContentOutputText RequestOutputTextContent
    { requestOutputTextContentText = outputTextContentText part
    , requestOutputTextContentAnnotations = annotations
    , requestOutputTextContentLogprobs = outputTextContentLogprobs part
    , requestOutputTextContentExtra = outputTextContentExtra part
    })

replayAnnotation :: Annotation -> Either Object RequestAnnotation
replayAnnotation annotation = case annotation of
  AnnotationFileCitation a -> Right (RequestAnnotationFileCitation a)
  AnnotationUrlCitation a -> Right (RequestAnnotationUrlCitation a)
  AnnotationContainerFileCitation a -> Right (RequestAnnotationContainerFileCitation a)
  AnnotationFilePath a -> Right (RequestAnnotationFilePath a)
  UnknownAnnotation raw -> Left raw

-- | The call ID and the output item's own ID can be different.
functionResult :: FunctionToolCall -> Text -> InputItem
functionResult call result = InputItemItem (ItemFunctionCallOutput item)
  where
    item = (mkFunctionCallOutputItemParam (FunctionCallOutputItemParamOutputText result))
      { functionCallOutputItemParamCallId = Present (Just (functionToolCallCallId call)) }

-- | Build a new turn from the previous result. Explicitly supply any settings
-- (including instructions or tools) needed on the new turn.
continueFunction :: Response -> FunctionToolCall -> Text -> CreateResponse
continueFunction previous call result = mkCreateResponse
  { createResponsePreviousResponseId = Present (Just (responseId previous))
  , createResponseModel = Present (responseModel previous)
  , createResponseInput = Present (InputParamItems [functionResult call result])
  }

socketContinueFunction :: Response -> FunctionToolCall -> Text -> ResponsesClientEventResponseCreate
socketContinueFunction previous call result =
  (socketCreate (responseModel previous) (ResponsesWebSocketInputItems [functionResult call result]))
    { responsesClientEventResponseCreatePreviousResponseId = Present (Just (responseId previous)) }

-- | A completed response can still contain refusals and tool calls.
-- Preserve the whole snapshot for all outcomes. No event means no outcome.
data Terminal response problem
  = Finished response
  | Partial response
  | Unsuccessful response
  | StreamingError problem
  deriving (Eq, Show)

terminal :: ResponseStreamEvent -> Maybe (Terminal Response ResponseErrorEvent)
terminal event = case event of
  StreamCompleted e -> Just (Finished (responseCompletedEventResponse e))
  StreamIncomplete e -> Just (Partial (responseIncompleteEventResponse e))
  StreamFailed e -> Just (Unsuccessful (responseFailedEventResponse e))
  StreamError e -> Just (StreamingError e)
  _ -> Nothing

betaTerminal :: BetaResponseStreamEvent -> Maybe (Terminal BetaResponse BetaResponseErrorEvent)
betaTerminal event = case event of
  BetaStreamCompleted e -> Just (Finished (betaResponseCompletedEventResponse e))
  BetaStreamIncomplete e -> Just (Partial (betaResponseIncompleteEventResponse e))
  BetaStreamFailed e -> Just (Unsuccessful (betaResponseFailedEventResponse e))
  BetaStreamError e -> Just (StreamingError e)
  _ -> Nothing
