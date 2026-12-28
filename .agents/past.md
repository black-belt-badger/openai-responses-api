# Decisions

The bootstrap splits protocol, transport and demonstration into independently buildable Stack packages. Git pins identify sibling dependencies before the first Hackage release.

Issue #72 uses repository-scoped ZeroShot submissions with an idempotency key and a persistent ledger. Qualification uses local Git remotes and a fake runner to exercise dependency handoff and interruption before any SDK workload.

For issue #5 the first disposable qualification exposed an ambiguous reviewer assignment: both sessions evaluated the public contract and a seeded missing-input bug passed. Separate role-specific input fields and instructions fixed it. With the revised profile, only the all-pass fixture advanced; a pending Hspec example and each isolated reviewer rejection blocked the first downstream submission.

For #40, the full wire model needed nested records, separate server and client
events and a distinction between omitted and nullable properties. Retaining the
small projection as a separate module kept existing clients source-compatible.
The checked-in generator follows the pinned document and the separate socket
roots. Snapshot examples exposed omissions in function definitions and compacted
results that the schema labels required. The [reconciliation notes](../docs/developer/responses-coverage.md)
explain the compatibility choices. Verification here covers offline wire behavior.

Review of #40 found that JSON round trips hid untagged media messages decoded
as ID references. Constructor checks now cover stable and beta requests. Socket
creation also filters HTTP fields from extensions, and the frame-rate check
applies only to client metadata objects so diagnostic text can pass through.

Further #40 fixtures exposed two gaps in request decoding. The generator now
checks each string alternative's length independently of other union members.
Assistant replay checks input tags before reusing the output message parser,
which still preserves unfamiliar content in server replies.

The #40 steering probes exposed two problems with reusing the snapshot's input
union. It required a message tag and allowed fields and tool outputs that the
steering description excludes. Applying it to a failure also lost the event
when the server echoed rejected input. Stable and beta now use a closed user
message record for commands and keep the original JSON inside typed failures.

The #40 injection probes showed that the broad beta input union admitted a
user turn into a waiting agent's results and rejected a failure echo containing
a numeric function output. The generator now selects client-owned tool outputs
for injection, including the two audio variants. Failed injections retain each
raw array element so a malformed result cannot hide the response ID or error.

The #40 buffer fixtures showed that reusing the returned custom tool result
allowed a temporary buffer reference through the unknown content fallback in
HTTP create, socket create and beta injection. Request records now use the
closed input content union and a separate audio variant. Returned items and
raw injection failure echoes retain unfamiliar content for inspection.

The #40 transport probes found that HTTP create forwarded a socket lane even
when the caller supplied it directly in an extension map. The generator now
reserves `stream_id` on HTTP input and output while keeping the typed socket
field. Separate probes found that a buffer reference or clock could stand in
for a loaded search tool and that token counts accepted video read. Both
request unions now follow their own tool lists. Tests also caught the same
buffer in create and compaction tools, additional tools and configuration
updates. Those fields share types with responses, so the request decoders
check the parsed constructors. Returned tools including `ReplayTool` stay
extensible, and invalid input remains visible in failure echoes.

A subsequent #40 probe copied the tools from a reply into a new turn. Both
HTTP and WebSocket encoders emitted an unfamiliar tool that the request
decoders rejected. Conversely, an unfamiliar member of a known namespace
prevented a complete server result from decoding. The generator now separates
outgoing definitions, references and updates from returned tool unions. Only
the returned namespace preserves unfamiliar members as raw objects. Known
members still use their own codecs. The same review identified a missing MCP
endpoint check and the array limit on the token-count input union. The request
decoders now check both.

The #40 reply probes found that a new tool choice or instruction tag could
hide a complete HTTP response, SSE completion or socket completion. Both
routes now use `ReturnedToolChoice` and retain unfamiliar instruction items
as objects. The generator checks the tag before decoding so missing fields
on known choices and instructions still fail. It derives the tags separately
for stable and beta instruction lists to keep beta-only items typed on beta.

Further #40 probes put unfamiliar parts inside known instructions. Request
decoders rejected the entire snapshot on HTTP, SSE and WebSocket. The reply
codecs now preserve these objects inside typed messages and tool results,
while checking known tags and the custom result's audio exclusion. A separate
probe copied a returned buffer reference into an assistant message. The earlier
decoder check left both public request encoders able to send it. Replay now
has closed part and annotation types. Checked conversions return the first
unsupported object before a caller can put the message in a request.

The #75 review of `9f07ac8` found that file search reused the extensible
reply filter even inside request groups. Map entry parsing also missed
cardinality and key lengths. The request graph now checks for reachable
reply fallbacks, including text formats and nested tool calls. The generated
attribute map checks its own bounds before decoding its entries.

The same review found that a buffer append accepted invalid base64, a loaded
function admitted spaces and a malformed tunnel counted as an MCP endpoint.
The generator now dispatches checks by pattern and format. The original
reviewer fixtures are offline regression tests. New controls cover the
decoded chunk boundary and distinguish dotted loaded names from ordinary
namespace names. The findings and fixes concern wire behavior in the
candidate. Publication and hosted interoperability remain unverified.

A follow-up #40 probe used the same WAV with literal and percent-escaped
padding. The escaped form failed in audio inputs and video read replay.
The decoder now percent-decodes the payload once for the base64 check and
keeps the original URL. Bare buffer appends still require plain base64.
