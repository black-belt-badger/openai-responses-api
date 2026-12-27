-- | Pure Responses protocol. Import qualified. The HTTP client supplies
-- credentials, framing, transport, timeouts, retries and resource management.
module OpenAI.Responses
  ( module OpenAI.Responses.Types
  , module OpenAI.Responses.HTTP
  , replayMessage, betaReplayMessage
  , textCreate, socketCreate, functionResult, continueFunction, socketContinueFunction
  , Terminal(..), terminal, betaTerminal
  ) where

import Data.Aeson (Object)
import Data.Text (Text)
import OpenAI.Responses.HTTP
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
