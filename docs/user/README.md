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

For a discounted HTTP completion window (`2h` or `8h`), set `background` to
true, omit `stream` or set it to false, and use Standard processing.
Set `service_tier` to `default` to request Standard explicitly. With `auto`
or an omitted tier, the effective processing tier depends on the project.
Place a `compaction_trigger` last in the input array. Use `video_read` outside
Conversations. Supply the tool once and give each new video reference the same
execution mode as the tool. For background video reads, set `store` to false
and send history inline, omitting `previous_response_id`. In beta multi-agent
mode, use client execution for video reads. Hosted video reads also require a
tool set that can run without a client handoff. For example, use client video
execution when supplying a function that your application runs. These checks
follow changes to the active tools in input order. Each `configuration_update`
must supply at least one of `reasoning`, `text`, or `tools`.

Configuration updates can add and remove different tools in one item.
Function and custom tool references include their namespace. An MCP reference
without a method name selects the whole server. Token counts exclude video-read
tools, including definitions supplied through configuration updates.
A completed response carrying an error or incomplete details fails decoding.

For the `text` options on create and token counting, start with
`R.mkRequestResponseTextParam`. Set `R.requestResponseTextParamFormat` to
`R.Present (R.RequestTextResponseFormatConfigurationJsonObject R.mkResponseFormatJsonObject)`
for JSON object output. Reply formats can include unfamiliar server variants.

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

To replay a whole output item, `R.replayItem` returns `Just item` only if the
wire value fits the request schema. Wrap the result with `R.InputItemItem`.
Use `R.betaReplayItem` and `R.BetaInputItemItem` on beta. Keep the original
output when conversion returns `Nothing`. For example, a returned function
call can carry a new caller type that a replay request cannot send. To answer
a call using its original ID, use `R.functionResult` or `R.continueFunction`
as in the [example](Example.hs).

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

For file search, use `mkRequestFileSearchTool`. The same `RequestFilters` type
works at the root and inside each `and` or `or` group.

```haskell
search :: R.RequestTool
search = R.RequestToolFileSearch ((R.mkRequestFileSearchTool ["vs_local"])
  { R.requestFileSearchToolFilters = R.Present (Just selected) })
  where
    selected = R.RequestFiltersComparisonFilter
      (R.ComparisonFilter R.ComparisonFilterTypeEq "tag" (R.ComparisonFilterValueText "example"))
```

Use `R.replayFileSearchTool` to convert a returned `FileSearchTool` into a
`RequestFileSearchTool`. A `Left` holds the first unfamiliar filter object.
Read a non-null result's attributes with `R.vectorStoreFileAttributesEntries`.
The map permits up to 16 entries, keys of up to 64 characters, and values
that are booleans, numbers or strings of up to 512 characters.

For MCP definitions, supply a `server_url` URI, `connector_id` or `tunnel_id`.
A tunnel ID is `tunnel_` followed by 32 lowercase ASCII letters or digits.
Ordinary function names in a namespace accept ASCII letters, digits, `_`
and `-`. Loaded functions inside a tool-search namespace also accept `.`.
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

Inline audio and video read data URLs keep their original spelling, including
padding written as `%3D`. For video read audio and frames, leave the first
base64 character unescaped. Use plain base64 without URL escapes for WebSocket
buffer appends.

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
The pinned stable and beta schemas require string `first_id` and `last_id`
fields even when `data` is empty. The offline fixture uses empty strings for
both IDs. When `has_more` is false, pagination is complete.
A compacted window is an ordered list of `ItemField` values. Keep all retained
items in order when constructing subsequent input.

## Tool resources and results

The wire package describes each call. The service or the caller supplies the
resources at execution time. The [tool inventory](../developer/responses-coverage.md#objects-and-events)
lists the variants. The [wire records](../../src/OpenAI/Responses/Internal/Tools.hs)
give their field names and types.

| Tool | Resource or caller responsibility |
| --- | --- |
| Function, custom, namespace | The caller provides the implementation for each callable member and returns the result with its call ID. A namespace groups definitions. |
| Computer, computer use preview, apply patch | The caller provides the computer session or working tree and returns action results. |
| File search | Supply vector store IDs in `vector_store_ids`. |
| MCP | Supply a `server_url`, `connector_id` or `tunnel_id`. The chosen server or connector supplies the tools. Its policy may require authorization or approval. |
| Code interpreter, shell | Code interpreter takes a `container` configuration or ID. For shell, `environment` selects a hosted container or a caller-managed shell. |
| Web search and preview, image generation, clock | These use service capabilities. Web search may access external sources. |
| Tool search, video read | The `execution` setting determines which side performs the work. Video references also need accessible input media. |
| Programmatic tool calling | Enables orchestration of other tools. Each invoked tool retains its own resource requirements. |

For parallel function calls, keep the decoded call beside the result of its
own execution. For example, if the second call finishes first, include both
results in one continuation:

```haskell
parallelResults previous firstCall firstResult secondCall secondResult =
  R.mkCreateResponse
    { R.createResponseModel = R.Present (R.responseModel previous)
    , R.createResponsePreviousResponseId = R.Present (Just (R.responseId previous))
    , R.createResponseInput = R.Present (R.InputParamItems
        [R.functionResult secondCall secondResult, R.functionResult firstCall firstResult])
    }
```

`functionResult` copies each returned `call_id`. The previous response ID
identifies the turn. Each item also has a separate item ID.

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

To append audio, pass a buffer ID, optional lane and a strict `ByteString` of
raw audio to `R.bufferAppend`. It returns `Nothing` for an invalid ID, lane,
empty input or more than 256 KiB. It encodes each chunk independently with
standard base64. Wrap the result in `R.ClientContentPartBufferAppend` or
`R.BetaClientContentPartBufferAppend`. Wait for `content_part_buffer.appended`
before the next append or create. Do not retry an append after losing the
connection with acceptance uncertain.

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
