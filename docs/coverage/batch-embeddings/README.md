# Batch Embeddings pairing

[#154](https://github.com/black-belt-badger/openai-responses-api/issues/154)
proposes an additive typed Batch target in `openai-batch-api`. An isolated
downstream Batch replay is the first caller. The
[#129 compatibility review](https://github.com/black-belt-badger/openai-responses-api/issues/129#issuecomment-8291226236)
identifies the Responses-specific job creation endpoint, input row and success
constructors used by the Batch client and demo. Preserve their signatures and
encoded Responses rows, Files, all four #69 operations and the six accepted
[#126 packages](https://github.com/black-belt-badger/openai-responses-api/issues/110#issuecomment-8284074844).
[#65](https://github.com/black-belt-badger/openai-responses-api/issues/65)
owns the Embeddings protocol. This draft proposes neither SDK imports nor reuse terms.

## Typed boundary

A proposed `Target request expected result` value pairs the endpoint with a
request encoder, a function deriving per-request expectations, and a decoder
taking those expectations and an HTTP response body. Use the same target to
create the job, encode each POST row and decode each success. Select it
explicitly at construction and retain it with the job handle. Shared body
fields such as `model` never select a decoder.

Keep an ordered manifest of `custom_id`, model, input count, optional dimensions
and encoding per request. Bind the retrieved job ID and endpoint to that
manifest via the input file ID. Validate the output and error file IDs against
the job, then parse strict UTF-8 JSONL without a byte order mark. JSONL rows have no job ID,
so production provenance depends on retaining the caller's job/input association
and fetching bytes by authenticated file ID. The fixture passes labeled local
bytes into that boundary. Job counts describe requests and HTTP outcomes before
typed body decoding.

Index both files by `custom_id`, requiring unique nonblank custom IDs in the
manifest and across result files, and unique nonblank Batch result row IDs.
Each result must carry both nullable envelope fields and exactly one of
`response` or `error` must be populated. A 2xx response belongs in the
output file. Non-2xx responses and line errors belong in the error file.
Validate the HTTP status, request ID and body field before routing.
For each valid success, reorder the body by a complete zero-based index
permutation. Emit rows in manifest order:

- `Success` carries all vectors and usage for that row. Float vectors use
  finite numbers and the requested dimension, or the fixture model's default
  of 1,536 when omitted. Base64 produces opaque decoded bytes. Hex in
  [expected.json](expected.json) is a display format for those bytes.
- `HttpError` carries the non-2xx status. `LineError` carries the line error
  code. `Invalid` carries a validation reason and yields no vectors for that
  row. An invalid Embeddings body leaves independent valid rows recoverable.
- `Missing` accounts for a manifest entry never seen in either file of an
  expired or cancelled job. A completed job with a missing result, broken
  file association, malformed JSONL, ambiguous membership or contradictory
  envelope fails the replay. Full vector coverage requires every row to be
  a valid success. Terminal job status alone gives no such guarantee.

The complete case wraps requests 5 and 6 and the two saved replies from the
[Embeddings fixtures](../embeddings/). The output arrives B, A with each
body's indices ordered 1, 0. A yields tea → `[1,0]` and coffee → `[0,1]`.
B yields the two opaque byte strings in request order. Both carry usage 3/3.
The partial case reuses the same successful bytes with its own job and manifest.
It adds an HTTP failure, a line error and a missing row. Cancellation and
nonlexical IDs are exercised by in-memory variants.

A flat token list counts as one input. Per request, the checker applies the
pinned shape limits of 2,048 array entries, 8,192 tokens per input and 300,000
tokens across inputs where token arrays supply exact counts. Text tokenization,
model-specific dimension support beyond this fixture, and provider base64
layout require separate evidence. The Batch limits are 50,000 requests,
200 MB of input JSONL and, separately, 50,000 Embeddings inputs. The checker
guards byte size without allocating a 200 MB test file. Its generated
25-request boundary accepts 24 × 2,048 + 848 inputs, then rejects one more on
line 25.

## Dated source reconciliation

The [#129 inventory](https://github.com/black-belt-badger/openai-responses-api/issues/129#issuecomment-8284459752),
[catalog](../../../tools/inventory/catalog.tsv) and
[#127 source pins](../../../tools/inventory/sources.tsv) agree on the following
normalized operation rows. There were no relevant additions, changes or
omissions in this comparison.

| Method and path (v1) | OpenAPI operation | Catalog evidence |
| --- | --- | --- |
| `POST /batches` | `createBatch` | #129 offline |
| `GET /batches` | `listBatches` | #129 offline |
| `GET /batches/{}` | `retrieveBatch` | #129 offline |
| `POST /batches/{}/cancel` | `cancelBatch` | #129 offline |
| `POST /embeddings` | `createEmbedding` | #65 unresolved at snapshot |

The historical Embeddings entry predates the
[#149 private replay](https://github.com/black-belt-badger/openai-responses-api/issues/149#issuecomment-8299259849)
of the separate 0.1.0.0 pair. The
[Batch guide](https://developers.openai.com/api/docs/guides/batch) target list
for this scope agrees with the pinned full reference's seven targets:
Responses, Chat Completions, Embeddings, legacy Completions, Moderations,
image generations and image edits. The [pinned OpenAPI](https://github.com/openai/openai-openapi/blob/8485dc76e807cb2a35b6aa1dee6843ae8f73286e/openapi.json)
enum additionally lists `/v1/videos` with a deprecation marker. The pinned
[deprecation guidance](https://developers.openai.com/api/docs/deprecations.md#2026-03-24-sora-2-video-generation-models-and-videos-api)
records the September 24, 2026 shutdown. Exclude Videos and keep legacy
Completions documentation-only. This draft models only Embeddings.

Set `REFERENCE_BUNDLE` to the local #127 directory containing `new.json`,
`full.txt` and `deprecations.md`. The checker verifies their hashes, checks
the five catalog row fingerprints as a group, compares path/method keys with
the OpenAPI and full reference, and checks target and retirement evidence.
Stop on unexplained drift. The guide comparison above is dated scope evidence.
The offline command reads the pinned full reference as its reproducible target
list.

## Offline review

From the repository root with Python 3.10+ and the coordinator's
network-disabled wrapper at `OFFLINE`:

```sh
"$OFFLINE" python3 -B docs/coverage/batch-embeddings/check-fixtures.py "${REFERENCE_BUNDLE:?}"
"$OFFLINE" python3 -B docs/coverage/embeddings/check-fixtures.py
bash .agents/commands/check-patch.sh
git diff --check 9ef2b8174d1f30a2a136ef8d618dcad7f5c2d45f
```

With Python 3.13.5, the new checker reports three source hashes, five operation
rows, seven guide targets and the Videos exclusion, followed by both joins,
both partial states, six input counts, the 50,000-input boundary and 96
rejection controls. The original checker reports 23 rejection controls.
Both patch checks are silent on success. The fixture checker can also run
without the bundle argument for fixture-only review.

Keep the draft at review until independent contract and failure reviews and
green CI cover the exact candidate SHA. Report the verified subset to #129.
Before adoption, confirm owner, supported version and reuse terms, then
link separate numbered implementation and verification issues under #129
with native Development branches. Supported code requires loopback,
existing caller builds and downstream replay from a clean hashed archive.
This evidence covers local fixtures only. Hosted Batch, release and publication
require separate authorization.
