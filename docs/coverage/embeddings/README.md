# Embeddings ownership proposal

[#209](https://github.com/black-belt-badger/openai-responses-api/issues/209) records an open decision for [#65](https://github.com/black-belt-badger/openai-responses-api/issues/65#issuecomment-8284313157).
Start with local replay to exercise the protocol boundary with one request and
one saved reply. Before [#148](https://github.com/black-belt-badger/openai-responses-api/issues/148),
Marek should choose the protocol owner and public import boundary.

| Candidate | Dependency direction and hypothetical caller imports | Release coupling and consequence for #154 |
| --- | --- | --- |
| Embeddings repository with a protocol library and replay executable | Replay depends on `OpenAI.Embeddings`. A downstream Batch caller imports `OpenAI.Batch` and `OpenAI.Embeddings`. The protocol library has no dependency on either caller. | The embedding protocol and replay can advance independently of other inference endpoints. For #154, evaluate a separately versioned protocol dependency and compile the downstream caller against its archive. |
| Shared inference package | Replay imports `OpenAI.Inference.Embeddings`. A downstream Batch caller imports that module and `OpenAI.Batch`. The shared protocol package stays below both callers. | Embeddings and other modules in that package share a release version. For #154, evaluate the broader dependency and check downstream imports and compatibility across the shared release. |

Keep HTTP and Batch file handling downstream of the embedding protocol in either
option. The module names illustrate imports. The four existing Responses and
Batch API/client libraries retain their current interfaces in this handoff.

## Two callers

- **Replay first.** Read the fifth request and its saved reply. Derive the
  expected count from validated input, require exactly one row for each index
  in `0..N-1`, then attach vectors in input order. The reply arrives as
  `[1, 0]` and yields tea → `[1,0]`, coffee → `[0,1]`, with usage 3/3.
  Reject a duplicate, gap, negative, fractional or out-of-range index before
  returning any vectors.
- **Batch second.** Keep an ordered manifest of `custom_id` and request pairs.
  In a local sketch, let IDs A and B label the fifth and sixth requests. Read
  results in order B, A and join by ID, then apply the replay check inside each
  successful body. The output follows manifest order A, B and each body has
  vector indices `[0, 1]` after replay. IDs are sketch labels. Reject blank,
  duplicate, unknown or missing IDs for a complete replay and surface failed
  lines as failures. Correlation is at request level and index is within a
  reply. Completion events alone cannot establish successful vector coverage.

The first four #65 requests represent text, text batch, tokens and token batches
with expected counts 1, 2, 1 and 2. Reject an empty string, ambiguous `[]`,
empty nested sequences and mixed text/token shapes before transport. Token IDs
must be nonnegative integers. Omitted dimensions stay omitted. With explicit
dimensions, require a positive integer and the corresponding float vector
length, subject to model support. Float is the default and float vectors must
contain finite numbers. Base64 replies remain opaque bytes unless the caller
explicitly selects a verified layout. The #65 fixture strings represent
little-endian IEEE-754 float32 with four bytes per dimension. The reference
promises base64 encoding and leaves binary layout unspecified.

## Offline evidence

The 1 January 2027 [#127 snapshot](https://github.com/black-belt-badger/openai-responses-api/issues/127)
is pinned in [the inventory manifest](../../../tools/inventory/sources.tsv).
The [OpenAPI revision](https://github.com/openai/openai-openapi/blob/8485dc76e807cb2a35b6aa1dee6843ae8f73286e/openapi.json)
and pinned `full.txt` cover Create Embeddings and Batch endpoint support.
The pinned deprecations, webhook and unwrap references cover retirement and
event context. The caller sketches assume eventual access to output bodies.
The wire inputs and replies here are exclusively the [#65 examples](https://github.com/black-belt-badger/openai-responses-api/issues/65#issuecomment-8284313157).
The local checker mutates those fixtures in memory for malformed-shape controls
and uses labeled bodies for the Batch sketch.

From the checkout root, with Python 3 and the coordinator's offline wrapper:

```sh
"$OFFLINE" python3 -B docs/coverage/embeddings/check-fixtures.py
bash .agents/commands/check-patch.sh
git diff --check b57471ba09de77c5231462977761e579eacef78f
```

Expect `OK: six requests, two reordered replies, Batch ID join and 23 rejection controls`,
then silent patch checks. The checker has no third-party dependencies. It covers
fixture shapes, ordering and the fixture-specific byte layout. Model token
limits, model-specific dimensions, Batch JSONL parsing, transport and hosted
behavior remain outside this evidence. The coordinator owns the
[offline CI tasks](../../../.github/workflows/ci.yml) and should collect both
independent reviews and green CI for the exact commit before advancing the
design. Ownership, implementation and release remain separate decisions.
