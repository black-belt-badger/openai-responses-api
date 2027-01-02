# Responses coverage for #40

The source of truth is [openai/openai-openapi at 62d7cac5fbb5ed2cc44ebe113812ed4b490a18a4][spec].
The [inventory](responses-inventory.tsv) lists every operation, its authorization, parameters, body,
media types, results and errors, then every reachable named schema and the inline delete result.
The Haskell column names the public constructor or type in `OpenAI.Responses`. Shared beta
shapes use the stable type when the entire reference graph matches. See the [SDK comparison](sdk-comparison.md).

## Reproduce the check offline

Use the original bytes of `openapi.json`, SHA-256
`b615d725c7c9044243f884e3a50c02b34f724b9b956e7e84d447df5f403ea1a3`.
With Python 3.9+ (standard library), Stack 3.11.1 and the locked dependencies installed, run from the project root.

```sh
stack test
python3 tools/responses.py /path/to/openapi.json --examples
stack exec -- runghc -Wall -Werror -package=openai-responses-api docs/user/Example.hs
bash .agents/commands/check-patch.sh
```

The Python command without `--examples` only checks the inventory and generated code.
It enumerates the Responses operations against a fixed ID map, follows schema and shared
response references (including error bodies), adds the socket roots, and recomputes
both the TSV and the Haskell sources. It rejects missing or additional operations,
unmapped references, a different snapshot or drift in any generated file. It
also follows the generated field types from the six HTTP bodies and two socket
command roots. If an extensible reply union becomes reachable, the check reports
the path to that union. Opaque extension maps and caller-supplied JSON remain
outside that traversal. An added
union member changes the inventory and codec even when the new member has no component name.
Use `--write` to regenerate after editing the generator. Ordinary builds need neither Python
nor the snapshot. No code or curl command from the document is executed.

In the TSV, `?` marks optional properties, `|` alternatives and `&` intersections.
`inherited` marks a required name declared outside the current property block, including
the dangling names discussed below. The digest is the first 16 hex characters of SHA-256
of the sorted JSON row source. It covers details like formats, numeric constraints, defaults
and inline schema changes. The full file hash protects the pin.

`--examples` checks every generated fixture against the built public package, independently
of Hspec dry-run and filter settings. An empty fixture set fails. At this pin there are 293
positive checks, including JSON extracted from curl request bodies, JSON successes, SSE data,
shared HTTP errors, component examples and matching socket payloads. A payload used
on two transports is checked twice. Another 482 negative checks supply only the
discriminator for events, items, tools and content whose other fields are required.
The independent tests in [HttpSpec](../../test/HttpSpec.hs) and [ProtocolSpec](../../test/ProtocolSpec.hs)
also test construction, projections, malformed known variants and forward compatibility.
[FilterAttributesSpec](../../test/FilterAttributesSpec.hs) and
[WireConstraintsSpec](../../test/WireConstraintsSpec.hs) exercise the #75 review
fixtures, recursive filters, map limits, identifiers and audio appends.

## HTTP

All operations inherit `ApiKeyAuth` (HTTP bearer, no additional scopes). No admin key,
credential or IO is part of the wire model. Paths below are relative to `/v1`.
Every row also has a `Beta…` request constructor and its own `beta_…` operation ID.
Beta adds `?beta=true` and optionally `OpenAI-Beta: responses_multi_agent=v1`.
All bodies are JSON. All successes are HTTP 200. Only create and retrieve advertise
`text/event-stream` as an alternative to `application/json`.

| Method and path | Request constructor and parameters | Success | Documented error statuses |
| --- | --- | --- | --- |
| POST /responses | `Create`, `CreateResponse` body | `Response` or `ResponseStreamEvent` | 400, 404, 429, 503 |
| GET /responses/{response_id} | `Retrieve`, include, stream, starting_after, include_obfuscation | Same as create | 404, 429 |
| DELETE /responses/{response_id} | `Delete`, ID | `DeletedResponse` | 404, 429 |
| POST /responses/{response_id}/cancel | `Cancel`, ID, for background responses | `Response` | 404, 429 |
| GET /responses/{response_id}/input_items | `ListInputs`, limit, order, after, include | `ResponseItemList` | 404, 429 |
| POST /responses/input_tokens | `CountInputTokens`, `TokenCountsBody` | `TokenCountsResource` | 400, 429 |
| POST /responses/compact | `Compact`, `CompactResponseMethodPublicBody` | `CompactResource` | 400, 429, 503 |

The ID is a required opaque path segment. Query fields are optional. The input page size
is 1–100 with a server default of 20, and order defaults to descending. An include list
is a form array. `starting_after` is an exclusive event sequence number on retrieve.
`include_obfuscation` defaults to true upstream. The model preserves delta extensions.
HTTP errors use `ErrorResponse`, distinct from a failed response's `ResponseError`,
a flat `ResponseErrorEvent`, and a nested `ResponseWsError`. The 429 and 503 shared
responses allow a `Retry-After` delay of at least one second when present. The client
supplies status and request ID diagnostics and decides how to handle non-JSON failures.

## Beta multi-agent deployment settings

`Beta` selects the beta query parameter. `MultiAgentV1` also selects the
`OpenAI-Beta: responses_multi_agent=v1` header for HTTP. For raw WebSocket
connections the caller supplies the opt-in header at connection setup. The
request body enables multi-agent mode explicitly with
`"multi_agent":{"enabled":true}`. An omitted setting or `enabled: false`
does not explicitly enable the mode.

For requests that enable multi-agent mode, omit caller-requested reasoning
summaries (`reasoning.summary`) and `max_tool_calls`, and do not use the
explicit `POST /responses/compact` operation for that workflow. The
[deployment checklist](https://developers.openai.com/api/docs/guides/deployment-checklist#use-multi-agent-for-parallel-work)
describes these restrictions. The shared beta wire schema still carries the
create fields and the explicit compact operation for use outside enabled mode.
See the [beta create reference](https://developers.openai.com/api/reference/resources/beta/subresources/responses/methods/create/)
and [beta compact reference](https://developers.openai.com/api/reference/resources/beta/subresources/responses/methods/compact/).
The caller selects supported settings. The codecs preserve these wire shapes,
including combinations the guide rules out. The offline checks in
[HttpSpec](../../test/HttpSpec.hs) cover header and body independence, the
shared create fields and the typed compact reply. Model and account
eligibility and provider behavior remain unverified.

### Automatic service compaction

The deployment checklist describes automatic compaction of the root context
and every subagent context in multi-agent mode. This is service behavior
separate from calling the explicit compact endpoint.

### Async and parallel tool calls

The deployment checklist advises against combining async tools with parallel
tool calls in multi-agent mode. Callers apply that advice when configuring
their tools.

## Objects and events

The inventory covers 493 stable and 513 beta named schemas. Counts below are union
branches, including some with a shared discriminator. The generated definitions remain
the field-level reference for nested records, arrays, enums and inline alternatives.

| Boundary | Stable / beta | Wire treatment |
| --- | --- | --- |
| `InputParam`, `InputItem`, `Item` | 3 / 3, 6 / 6, 30 / 33 | Text, normal items, media-capable items, easy messages, references, replay and tool results. The socket input union also accepts buffer references in user messages. |
| `InputContent`, `ReturnedInputContent`, `OutputMessageContent`, `OutputContent` | 3 / 3, 5 / 5, 2 / 2, 3 / 3 | Text, images, files, returned audio and video references, answer, refusal and reasoning text. Annotation has four alternatives. |
| `Tool` and `RequestTool`, `ResponseContextTool` | 17 / 17, 16 / 16 | Function, file search, computer and preview, web search and preview, MCP, code interpreter, clock, programmatic calling, image generation, shell, custom, namespace, tool search, apply patch and video read. Count uses its own context subset. |
| `OutputItem`, `ItemResource`, `ItemField` | 35 / 38, 36 / 39, 27 / 30 | Output, input pages and compacted history have different allowed items and required fields. Includes tool calls and outputs, approvals, search, reasoning, compaction, configuration and media. Beta adds multi-agent call, result and agent message. |
| `ResponseStreamEvent` | 59 / 59 | Lifecycle, item/content boundaries, deltas and done events, annotations, refusals, reasoning, tool progress, argument fragments, image/audio and flat error. |
| `ResponsesClientEvent` | 5 / 6 | Flat `response.create`, `response.steer`, buffer create/append/delete. Beta adds `response.inject`. |
| `ResponsesWebSocketStreamEvent`, `ResponsesServerEvent` | 58 / 58, 65 / 67 | The 58 shared non-error events carry an optional `stream_id`. Server messages also include nested error, steer accepted/pending/failed, buffer created/appended/deleted, and beta inject created/failed. |

### WebSocket semantics

The socket roots are siblings of the HTTP schemas in [the snapshot][spec]. Walking
HTTP paths alone misses them. The [WebSocket mode guide][ws], consulted 2026-12-27,
also describes behavior outside the HTTP operation table. An upgrade uses the
Responses path. Each new turn sends a flat `response.create`. A warmup can set
`generate` false. Carry forward the returned response ID with new input on the next turn.
Routing by `stream_id` is independent of lineage. A connection can have concurrent lanes.
There is no success on close without a terminal event. A connection-level error can lack
a lane. A missing prior response can require full context and a cleared previous ID.
The wire package never retries, resumes, opens sockets or executes tools.

The snapshot's steering description distinguishes acceptance from a subsequent
`response.created`. A pending steer can require saved tool outputs or approvals.
Do not resend accepted steering input. A consumed buffer belongs to its connection
and lane. Audio, images and encrypted content stay in their JSON wire representation.
There is no advertised binary HTTP success for these operations.

The pinned `ResponseContentPartBufferAppendEvent` requires a nonempty standard
base64 string. Both command decoders check each chunk independently, including
padding and the 256 KiB decoded limit. The limit comes from the event description.
The client must check the 512 KiB control frame limit on the actual JSON bytes.
An Aeson object no longer carries the original whitespace and escapes. Buffer
lifetime, cumulative size, duration and acknowledgement ordering also require
session state.

### Reconciliation and limits

* `ResponsesClientEventResponseCreate` inherits HTTP creation properties, but its own
  description rules out `stream` and `background`. The socket record excludes those
  flags and their options. Both socket encoders also remove these four keys from
  extensions. Conversely, stable and beta HTTP create decoders reject a top-level
  `stream_id` and their encoders remove it from extensions. The socket envelope
  carries the lane alongside the create fields, with no nested `response`.
* The snapshot gives token counts and loaded search results different tool sets.
  `ResponseContextTool` has 16 alternatives, including `clock` and excluding
  `video_read`. `ToolSearchOutputTool` has 15, with its own namespace definition
  and neither of those tags. Both request unions reject unknown tags. Returned
  search results use `ReplayTool` to preserve unfamiliar definitions. Failed
  injections retain the original input even if it contains an invalid tool.
* The snapshot reuses `ToolsArray`, `Tool`, `ReplayTool` and `ConfigurationToolUpdate`
  for both directions. The inventory names the reply types. The generator also
  emits their `Request`-prefixed counterparts for HTTP and WebSocket create,
  compaction, `additional_tools` and `configuration_update` input items. These
  closed types include configuration definitions and references in add, remove
  and replace. They prevent passing unknown reply variants to request encoders.
  Caller-provided JSON such as function parameter schemas stays untouched.
* File search has separate `RequestFileSearchTool` and `FileSearchTool` records.
  `RequestFilters` admits the eight comparison operators and recursive `and`
  and `or` groups. The same type is used inside each group. Replies preserve
  new filter tags at every depth. `replayFileSearchTool` reports the first
  unsupported object. Result attributes enforce `maxProperties`, `propertyNames`
  and the string branch of `additionalProperties` independently. The nullable map
  wraps `VectorStoreFileAttributesValue`. Its entries can be strings, numbers
  or booleans. Metadata has the same 16/64/512 limits and accepts only strings.
  The snapshot describes these metadata limits, the 1–50 result count and
  the 0–1 score and ranking threshold ranges in prose.
* Create and token counting use `RequestResponseTextParam` for text output
  options. A returned `ResponseTextParam` can include an unfamiliar format.
  The request JSON schema format name accepts 1–64 ASCII letters, digits,
  underscores or dashes. The schema itself remains opaque. The token-count
  personality is an open string of up to 64 characters.
* Six call records are shared between `Item` and `OutputItem` upstream.
  Replay uses `Replay…` records for computer, web search, function, custom,
  code interpreter and MCP calls. Their nested actions, results, callers,
  outputs and errors have closed discriminators. `replayItem` and
  `betaReplayItem` check for request compatibility. The original output types
  remain extensible inside responses and instruction lists.
* On input, `NamespaceToolParam` admits only function and custom members.
  On output, `ReturnedNamespace` keeps the same fields and non-empty membership.
  An unfamiliar string tag yields `UnknownReturnedNamespaceMember` with the raw
  object. Missing tags and malformed known members fail. This applies to
  snapshots, terminal events, returned items and array-valued `instructions`.
  `ReturnedInstruction` uses the input item shapes for this last case, with
  reply tool codecs for tool search results, extra tools and configuration.
  In a tool-search instruction `ReturnedSearchTool` and `ReturnedSearchNamespace`
  follow the loaded function schema. It allows dots in addition to the ASCII
  letters, digits, underscores and dashes allowed in an ordinary namespace.
* The inventory shows `ToolChoiceParam` and `InputItem` where the snapshot shares
  request and reply schemas. Stable and beta replies use `ReturnedToolChoice`
  for the three string modes and eight object alternatives. Only objects with
  an unfamiliar string `type` become `UnknownReturnedToolChoice`. Requests keep
  the closed `ToolChoiceParam` union.
* Instruction arrays preserve unfamiliar tagged objects in order. The generator
  collects known tags from each route's nested item unions, including optional
  message tags and nullable reference tags. A malformed known item still fails
  decoding. For example, `multi_agent_call` must pass the beta item decoder
  and is unfamiliar on the stable route. Request instructions accept text or
  null, and request input items keep their closed tag sets.
* Message instructions with part arrays use `ReturnedInputContent` for input
  and `OutputMessageContent` for assistant output. Each branch excludes tags
  known to the other so a malformed known part cannot pass as an unfamiliar
  object. The input variant retains the optional message tag, phase, status
  and beta agent. Audio and video references remain excluded. Custom tool
  instructions reuse `CustomToolCallOutput` with the snapshot's
  `ToolOutputWithAudio` exclusion. Function results and beta agent messages
  retain their own part schemas with an unfamiliar-tag fallback. These rules
  apply to HTTP snapshots and to the snapshots in SSE and WebSocket events.
* The MCP endpoint fields are individually optional. Their descriptions require
  a request to supply at least one of `server_url`, `connector_id` or `tunnel_id`.
  Request decoders check their presence. A supplied server URL must be a URI.
  A tunnel ID must match `^tunnel_[a-z0-9]{32}$` even if a second endpoint
  is present. The token-count `input` union has
  independent limits of 131,072 items or 10,485,760 characters.
* Hosted video checks MCP approval against the active method scope.
  At this pin, `MCPToolFilter` selects on both `tool_names` and `read_only`,
  while `McpToolRefParam` selects a single method when `name` is supplied.
  Removing a method from a discovered scope excludes that name. Other methods
  may still be discovered, so any applicable approval requirement continues
  to block hosted video. Method references use the latest known server definition.
  Where the schema leaves approval-filter precedence unspecified, an applicable
  `always` filter requires approval and every remaining active method needs an
  applicable `never` exemption.
* The inventory shows the snapshot's `ResponseSteerInputItem` union. Its description
  reserves function outputs for future use, and `ResponseSteerInput` narrows the
  referenced `UserMessageItemParam`. Both stable and beta `response.steer` accept
  a string or a non-empty list of user messages. The generated item record requires
  `role: "user"` and `content`, preserves an optional `type: "message"`, and rejects
  every other field, including `id`, `status` and beta `agent`. Content uses the
  existing string or text, image and file part codecs. Send tool results with
  `response.create`.
* `ResponseSteerFailedEvent` references the same input schema, yet its description
  promises the original input even after validation fails. Both failure codecs
  require `steer.input` and retain it as an Aeson `Value`. The surrounding event,
  steering identifiers and error remain typed. This preserves rejected messages
  for inspection without admitting them into outgoing steering commands.
* `BetaResponseInjectEvent` references the full `BetaInputItem` union. Its description
  limits injection to client-owned tool results that resume a waiting agent.
  `BetaInjectToolResult` uses the output tags identified by the snapshot's
  `BetaResponseSteerRequiredInput` stubs and the corresponding `BetaItem` codecs
  for function, custom, computer, shell, apply patch and tool search results.
  Tool search requires `execution: "client"`. The two explicit audio alternatives
  support function and custom tools. Messages, approval decisions and hosted
  results are excluded. The server checks whether the agent is waiting for
  those calls and commits the batch atomically.
* `BetaResponseInjectFailedEvent` promises the raw uncommitted input. Its required
  `input` array keeps each Aeson `Value` in order, even when the item would fail
  request validation. The response ID, sequence, optional lane and error remain typed.
* `Item` references `CustomToolCallOutput` with a `ToolOutputWithAudio` exclusion.
  The generator maps this branch to `CustomToolCallOutputItemParam` and its beta
  counterpart. The non-audio parts match the closed `InputContent` union of text,
  images and files. Separate audio variants require an audio part. This applies to
  create, token counting, compaction and beta injection. A buffer reference cannot
  serve as a tool result. Returned outputs, input pages and compacted history keep
  the extensible `FunctionAndCustomToolCallOutput` union for unfamiliar parts.
* The `video_metadata_call_output` input union includes diagnostic strings. Its
  conditional schema specifies an object for client or omitted execution. To keep
  diagnostics usable in both cases, the codecs apply the `source_fps` requirement
  only to metadata objects. Server metadata can omit the frame rate. Both video
  metadata and video read diagnostics in requests must be 1–2,000 characters long.
* Three audio events require an undeclared `response_id`. The examples show strings.
  Require the ID there and keep it optional on audio delta.
* MCP approval responses list an undeclared `request_id` alongside `approval_request_id`.
  Require the declared approval ID and keep a supplied legacy request ID separately.
* Both Functions request examples omit the required nullable `strict`. Both compact
  response examples omit the required nullable `safety_identifier`. The guide's
  `websocket_connection_limit_reached` error omits `param`. Model each as optional
  and nullable. Preserve an explicit null on re-encoding.
* The schema allows overlapping message and media input alternatives. An untagged
  item with `role` or `content` must pass a message parser even if it has an `id`.
  A bare `id` still denotes an item reference. The inventory lists `OutputMessage`
  for the shared assistant schema. Requests use `ReplayMessage` or `BetaReplayMessage`
  with closed text, refusal and annotation variants. The `replayMessage` and
  `betaReplayMessage` conversions return the first unsupported object. This
  keeps buffer references in user messages on socket create and preserves
  unfamiliar parts on returned messages.
* `allOf` combines required sets and uses the refined property type, e.g.
  non-null create `top_logprobs`. The snapshot permits
  absent response status. A present terminal status must agree with the event.
* These are wire codecs. They enforce JSON shapes, literals, required keys, known
  discriminators, closed objects, direct field bounds, string and array lengths within unions
  and selected cross-field rules. For example, a function result string in a request
  can contain up to 10,485,760 characters. Lengths count Unicode code points.
  Video IDs with an explicit 64-byte limit also check UTF-8 length. URI
  checks are purely syntactic. UTC clock, reminder and deadline fields
  require `Z` on output and also accept `+00:00` on input.
  Cross-field checks cover mutually exclusive conversation and parent IDs, streaming
  options, raw PCM format, execution-dependent video IDs and media payloads.
* Inline audio and video read data URLs follow the [Fetch processing order][data-url]
  (checked 2026-12-28). The decoder percent-decodes the payload once, keeps
  literal `+` signs and checks strict base64. It preserves the original URL
  for replay. The pinned `_VideoAudioParam` and `_VideoFrameParam` patterns
  also require the first base64 character to be literal. Bare WebSocket
  buffer appends reject percent escapes.
* The codecs do not provide full JSON Schema validation, media decoding, model-specific
  option validation or execution of caller-provided JSON schemas. Record construction
  itself does not check every value constraint. Keep field extensions for forward
  compatibility. Never treat an unknown event as completion.
* [#4](https://github.com/black-belt-badger/openai-responses-api/pull/4) supplied
  the smaller text and outcome projection retained in `OpenAI.Responses.API`.
  This stage adds the full wire model. HTTP/SSE framing, pagination loops, retry and
  socket lifecycle are client work. CLI demonstration is demo work. Realtime, other API
  families, publication and hosted interoperability remain outside this check.

[spec]: https://github.com/openai/openai-openapi/blob/62d7cac5fbb5ed2cc44ebe113812ed4b490a18a4/openapi.json
[ws]: https://developers.openai.com/api/docs/guides/websocket-mode/
[data-url]: https://fetch.spec.whatwg.org/#data-url-processor
