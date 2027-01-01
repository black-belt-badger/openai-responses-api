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

The [source release candidate](../docs/developer/api-source-release.md) for
#111 is version `0.2.0.0`, based on `4c0fe71`. The development and CI
Stack project enables strict compiler warnings. A default Cabal build
keeps warnings enabled and allows them. Certification and publication
are separate from the local archive checks.

The repository also owns the cross-repository milestone launcher. Its dry-run suite uses only local disposable Git remotes and a fake ZeroShot command. See the [launcher contract](../docs/developer/milestone-launcher.md).

Pending delivery for #5, the launcher checks the main upstream and canonical responses-reviewed-v1 PR profile on every submission, including recovery. It checks GitHub and fetched history, then uses responses-certify-v1 for immutable tests and two independent reviewer verdicts. Only a certified revision may advance the numbered branch and preserved repair PR from their verified tips. Explicit rejection preserves the original synchronized #75 mapping and records new unconfirmed PRs as evidence only, even on a stage's first attempt. The operator guide covers recovery and the real PR probe. SDK execution and full provider qualification remain separate operator actions.

The pending #76 repair stages the probe's fetch repository before use. The launcher and probe check any existing receipt, record the validated terminal and evidence together, then publish the receipt. They restore a missing receipt byte for byte from the ledger only after the native status matches. When a legacy ledger has only the terminal, they recover evidence from the matching receipt or reconstruct it from that terminal. An unfinished legacy attempt without either copy of the evidence can recover an invalid terminal from the same certification run.

The pending repair for the #77 rejection reads reports through files or standard input in the launcher and probe. Repair tasks identify the base, candidate and PR. They select the authoritative reports in the ledger by attempt key and delivery run ID, even if the exported receipt is missing or has changed. Existing attempts retain their inputs, submission keys and pins.

Pending delivery after the #78 review, the launcher and PR probe require a nonblank string part ID matching the current part before accepting any terminal. They record a verified delivery terminal and receipt together. Replay checks both records and fills a missing legacy receipt only on a matching success. A later failure cannot replace that success.

Pending delivery after the #79 review, both commands require a nonblank reason and no success output or delivery receipt for a run failure. A malformed pending certification failure can recover on a validated reply for that run under the existing evidence guards.

Pending delivery after the #80 review, the launcher uses the same native failure checks for recording and explicit rejection across all delivery graph and runtime reasons. New failure records pin the current part ID. Rejection requires a matching PR with verified ancestry or a successful GitHub check that the managed head has no PR. A closed, unmerged PR counts only as failure evidence. A merge blocks recovery. The attempt stays charged. Only the original synchronized run `01a2b8c6-9411-7323-a5ba-15a1de505a99` for `black-belt-badger/openai-responses-api#75` can establish a repair mapping.

Pending delivery after the #81 review, required tests verify that Stack resolves the package named in `package.yaml` at the archive root and target its declared test components explicitly. The step ignores ambient selectors and rejects extra project test arguments and skipped Stack components. The runner clears Hspec extension annotations and both selection predicates, rejects focused, pending and empty suites and checks the result count against the examples each suite constructed. Each suite must produce exactly one successful runner record. Console output is diagnostic only.

Auto-discovered suites use the same runner and `checks` output even when `hspec-discover` receives `--formatter`. The step resolves YAML aliases in `package.yaml`, extends explicit `other-modules` lists in the archive and keeps Hpack discovery for suites without a list. Standard Hspec properties require a positive QuickCheck success limit even when local modifiers silence the output. The independent reviews still cover executable test code. `tools/milestone/profile/qualify --offline` exercises the checkout's step with disposable packages and simulated reviewer verdicts. The coordinator still needs to install the reviewed step and qualify a real PR.

Issue #122 adds an offline comparison of compiled public library interfaces
and a portable external-import fixture suite. The [operator instructions](../tools/public-api/README.md)
describe the prepared archive databases, complete inventories and downstream
evidence required for a release decision.
