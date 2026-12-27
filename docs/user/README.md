# Using the wire types

Run `stack test` and then
`stack exec -- runghc -package=openai-responses-api docs/user/Example.hs`.
The [example](Example.hs) prints the first HTTP and WebSocket bodies, decodes a
synthetic function call, and prints both continuation bodies. The item ID is
`item_B`, but the result needs `call_C` and the next turn needs `resp_A`.

## Build a request

Import `OpenAI.Responses` qualified as `R`. The module re-exports
`OpenAI.Responses.Types` and `OpenAI.Responses.HTTP`. The
[inventory](../developer/responses-inventory.tsv) maps wire schemas to type names.
Records use a lower camel case type prefix for their fields. A `mk…` builder takes
required values in record order, leaves optional values `Omitted` and initializes
extension fields to empty objects. Required constant tags are automatic.

```haskell
request :: R.CreateResponse
request = (R.textCreate "fixture-model" "Hello")
  { R.createResponseStore = R.Present (Just False)
  , R.createResponseInclude = R.Present (Just [])
  , R.createResponsePreviousResponseId = R.Present Nothing
  }
```

Here `store` is false, `include` is empty and `previous_response_id` is explicitly
null. Omitted fields stay off the wire. A required nullable field uses `Maybe`
directly. Treat model IDs, response IDs, call IDs and cursors as opaque text.
Use `R.requestParts (R.Create request)` for method, raw path segments, query,
additional headers and an optional Aeson body. The client must encode each
segment once, serialize array parameters, add bearer credentials and choose
the appropriate media type. For example, `R.BetaRetrieve R.MultiAgentV1 rid R.retrieveDefaults`
requests the beta route and feature header. `R.Beta` selects just the beta route.

When supplying tool results, keep function output strings within 10,485,760
characters and video metadata or read diagnostics within 1–2,000 characters.
Request decoders check these limits. Record constructors accept arbitrary text.
Use temporary buffer references only in user messages on a socket `response.create`.

## Replay an assistant message

Use `replayMessage` to check a returned `OutputMessage` before sending it again.
On success, `ItemMessage` takes the resulting `ReplayMessage`. On failure, `Left`
contains the first unsupported part or annotation as an Aeson `Object`. Keep the
original message for inspection. No parts are silently omitted.

```haskell
replay :: R.OutputMessage -> Either Object R.InputItem
replay message = R.InputItemItem . R.ItemMessage <$> R.replayMessage message
```

Import `Object` from `Data.Aeson`. On beta, use `betaReplayMessage` with
`BetaItemMessage` and `BetaInputItemItem` to retain the agent. Both HTTP and
WebSocket create accept these items. To construct a replay directly, use
`mkReplayMessage` or `mkBetaReplayMessage` with `RequestOutputMessageContent`
text and refusal parts.

## Choose tools for a request

HTTP and WebSocket create and compaction take `RequestTool` values. For example,
`R.RequestToolFunction (R.mkFunctionTool "lookup" (Just mempty))` declares a
function. Use `RequestToolNamespace` with `mkNamespaceToolParam` for a non-empty
group of function or custom tools. The same types work on beta routes.

| Request field | Tool type |
| --- | --- |
| Create or compact `tools` | `RequestTool` |
| Create or token count `tool_choice` | `ToolChoiceParam` |
| `additional_tools` input | `RequestReplayTool` |
| `configuration_update` input | `RequestConfigurationToolUpdate` with `RequestConfigurationToolDefinition` and `RequestConfigurationToolRef` |
| Token counting | `ResponseContextTool` includes `clock` and excludes `video_read` |
| Loaded `tool_search_output` tools, including beta injection | `ToolSearchOutputTool` excludes both `clock` and `video_read` |

Reply `Tool` and `ReplayTool` values can contain new server variants. The compiler
prevents copying these lists directly into a request. Select the known tools
you want to reuse and wrap their payloads in the matching request constructors.
For example, a `ToolFunction f` can supply `RequestToolFunction f`. Inspect
`returnedNamespaceTools` for `UnknownReturnedNamespaceMember` before rebuilding
a namespace. That constructor holds the complete unrecognized object.

For MCP definitions, supply `server_url`, `connector_id` or `tunnel_id`.
For token counts, limit array input to 131,072 items. Request decoders check
these conditions. When constructing records directly, check the values yourself.

Build a custom tool result with `mkCustomToolCallOutputItemParam`. Its output
can be a string or a list of `InputContent` text, image and file parts.
Use `mkBetaCustomToolCallOutputItemParam` for beta create and injection.
For example, the following item sends one text part on the stable route.

```haskell
customResult :: R.InputItem
customResult = R.InputItemItem (R.ItemCustomToolCallOutput
  (R.mkCustomToolCallOutputItemParam "call_C" (R.CustomToolCallOutputItemParamOutputItems
    [R.InputContentInputText (R.mkInputTextContent "ok")])))
```

For results containing audio, use `mkResponsesCustomToolCallOutputItemParam`
or its beta counterpart. Check unfamiliar parts in returned tool results before
constructing a new request.

## Inspect replies

Decode the JSON body with Aeson's `eitherDecode` at the result type in the
[operation table](../developer/responses-coverage.md). For HTTP failures,
`httpFailure` combines diagnostics from the client with a JSON error envelope.
The failure body can itself fail to parse. For a response snapshot, inspect
`responseStatus`, `responseError` and `responseIncompleteDetails` alongside
`responseOutput`. Output order matters. Messages can mix text and refusals.
Partial text remains available on incomplete or failed turns. A completed
turn can ask for tools or decline a request. Inspect the entire output before
choosing the next action. Extension objects and unknown tagged results retain
unrecognized data. Treat those fields and tool arguments as untrusted input.

`responseToolChoice` and `betaResponseToolChoice` return `ReturnedToolChoice`.
For example, `ReturnedToolChoiceFunction f` identifies a named function.
To request that function again, use `ToolChoiceParamFunction f`.
`UnknownReturnedToolChoice` holds the entire object for a new tool choice.
When the server returns an instruction list, `UnknownReturnedInstruction`
and `UnknownBetaReturnedInstruction` keep unfamiliar items in their original
positions. These constructors also apply to snapshots inside stream events.
Within a recognized instruction, inspect `ReturnedInstructionInputMessage`
for input parts, `ReturnedInstructionMessage` for assistant output and
`ReturnedInstructionCustomToolCallOutput` for custom tool results. The
corresponding part types preserve unfamiliar tagged objects in
`UnknownReturnedInputContent`, `UnknownOutputMessageContent` and
`UnknownFunctionAndCustomToolCallOutput`. Text-only input messages still
use `ReturnedInstructionInputItem`. Beta has the same part types.

`R.ListInputs` returns a single page. Check `responseItemListHasMore` before
using `responseItemListLastId` as `after`, and guard against repeated cursors.
A compacted window is an ordered list of `ItemField` values. Keep all retained
items in order when constructing subsequent input.

## Stream and continue

For SSE, decode each JSON data payload as `ResponseStreamEvent` or
`BetaResponseStreamEvent` after framing in the client. `eventSequence` exposes
the sequence of known events. To request a resumed stream set `stream` to
`Present True` and `startingAfter` to the last received sequence in
`RetrieveOptions`. `terminal` and `betaTerminal` distinguish `Finished`, `Partial`,
`Unsuccessful` and `StreamingError`. EOF without a terminal event is incomplete.

For a Responses socket, encode `ClientCreate` directly. Use
`responsesClientEventResponseCreateStreamId` to select a lane, and
`responsesClientEventResponseCreateGenerate` for optional warmup.
Stable and beta HTTP create decoders reject a top-level `stream_id`.
The HTTP encoders discard this key even when supplied in an extension map.
Socket encoders discard `stream`, `background`, `stream_options` and
`background_options` from extensions. The decoders reject these HTTP fields.
Decode `ResponsesServerEvent` and route `ServerStream` by `socketStreamId`.
Convert the shared payload with `asStreamEvent (socketPayload envelope)`.
Handle `ServerError`, steering and buffer acknowledgements separately.
Beta has corresponding prefixed types and adds injection. A lane routes events,
while `previous_response_id` identifies a parent. Keep both when continuing
on a named lane. Set the desired lane and any per-turn options on the record
returned by `socketContinueFunction`. Never automatically repeat a turn with
uncertain acceptance.

For `ClientSteer`, supply text or a non-empty list of user messages. For example,
`R.mkResponseSteerInputItem (R.UserMessageItemParamContentText "next")` omits
the optional `type`. A decoded message keeps an explicit `"message"` tag. Supply
results for a pending steer with `ClientCreate`. On `ServerSteerFailed`, inspect the typed
error and the original JSON in `responseSteerFailedEventSteerInput`. Correct
rejected input before reusing it. The same rules apply to beta.

For a waiting agent in an active beta response, `BetaClientInject` sends a batch
of client-owned tool results. Use the active response ID and the original call ID.

```haskell
injection :: R.BetaResponsesClientEvent
injection = R.BetaClientInject (R.mkBetaResponseInjectEvent "resp_A"
  [R.BetaInjectFunctionCallOutput result])
  where
    result = (R.mkBetaFunctionCallOutputItemParam (R.BetaFunctionCallOutputItemParamOutputText "ok"))
      { R.betaFunctionCallOutputItemParamCallId = R.Present (Just "call_C") }
```

Function and custom tool results can include audio using their `WithAudio`
constructors. Keep ordinary messages in `BetaClientCreate`. On
`BetaServerInjectFailed`, inspect `betaResponseInjectFailedEventError` and
`betaResponseInjectFailedEventInput`. The latter contains the original JSON
values, including any malformed results. Validate them before reuse.

## Existing callers

`OpenAI.Responses.API` still supports `TextRequest`, `TextResponse` and the
smaller `Response` projection. Its `completedText` rejects unfinished responses
and refusals. Use the full model for typed tools, message boundaries, pagination,
usage, extensions and unknown payloads.
