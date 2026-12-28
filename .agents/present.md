# Current state

Issue #40 is implemented in the working tree, pending review and delivery to main.
OpenAI.Responses exposes the Responses-only HTTP, SSE and WebSocket wire contracts
for stable and beta operations. HTTP create rejects `stream_id` on decode and
filters it from extensions on encode. WebSocket create keeps it as an optional
lane. Request decoding also checks discounted background windows, compaction
trigger placement and video-read compatibility with Conversations and beta multi-agent mode.
It applies tool changes in input order and checks active hosted video reads for client handoffs.
A configuration update must supply reasoning, text or tools.
Request decoders check string and array lengths within unions and distinguish
replayed assistant output from input media. `ItemMessage` and `BetaItemMessage`
accept closed replay records. Use `replayMessage` or `betaReplayMessage` to check
the parts and annotations of a returned message before reuse. WebSocket
steering accepts text or user messages with an optional message tag. A failed
steer retains the original input as JSON alongside the typed error. Beta socket
injection accepts client-owned tool results. A failed injection keeps the raw
input array alongside the typed error. Outgoing custom tool results, tool
definitions and tool references use closed unions, including recursive file
filters, namespace members and configuration changes. Replayed calls and text
formats also use closed request types. Use `replayItem`, `betaReplayItem` or
`replayFileSearchTool` before reusing returned values. Request decoders require
an MCP endpoint, validate supplied URIs, tunnel IDs and loaded names, and limit
token counts to 131,072 input items. `bufferAppend` builds standard base64
chunks from up to 256 KiB of nonempty audio. Both socket decoders check the
decoded length and reject URL escapes in appends. Inline audio and video read
data URLs retain percent escapes after validation. File attributes and metadata
enforce their respective map limits. Replies preserve unfamiliar tagged content,
tools, namespace members, tool choices and instruction items, including
tagged parts inside instruction messages and tool results.
Requests keep the closed `ToolChoiceParam` union. Record construction still leaves field
bounds and cross-field checks to callers. OpenAI.Responses.API retains the smaller
text and outcome interface. Transport lives in the client.

Stack tests use synthetic data. The [coverage guide](../docs/developer/responses-coverage.md) describes the
additional offline snapshot checks and known limits. Hosted interoperability and
package publication remain unverified.

The repository also owns the cross-repository milestone launcher. Its dry-run suite uses only local disposable Git remotes and a fake ZeroShot command. See the [launcher contract](../docs/developer/milestone-launcher.md).

The dedicated responses-reviewed-v1 profile adds post-delivery tests and two independent reviewer verdicts. For this profile the launcher exports receipts from native terminal data. See the operator guide for disposable qualification.
