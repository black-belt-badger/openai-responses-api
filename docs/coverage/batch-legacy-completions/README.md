# Migrating legacy Completions Batch input

[#157](https://github.com/black-belt-badger/openai-responses-api/issues/157)
covers historical inputs under [#129](https://github.com/black-belt-badger/openai-responses-api/issues/129).
The pinned Batch demo accepts `POST /v1/responses` rows and creates jobs with
endpoint `/v1/responses`. It validates the whole input before uploading it.

The [historical row](legacy.jsonl) is inert test data. For this simple question,
keep the `custom_id` and question, move `prompt` to `input`, and switch both
the row URL and Batch job endpoint to `/v1/responses`. Use the demo's synthetic
`fixture` model for offline replay. The first row of the unchanged
[Responses golden](https://github.com/black-belt-badger/openai-batch-demo/blob/3356c97228533162b0127987d8f152f31ff0a791/fixtures/inputs.jsonl)
shows the result.

```json
{"method":"POST","url":"/v1/responses","custom_id":"blue","body":{"model":"fixture","input":"blue?"}}
```

Changing only the URL leaves a legacy `prompt` body and its historical model.
Update the caller's result handling to read a Responses result, and review
legacy options individually. For example, `suffix` has no direct equivalent.

## Dated source comparison

The January 2, 2027 scope review records seven targets in the
[Batch guide](https://developers.openai.com/api/docs/guides/batch). The January 1
[#127 source pins](../../../tools/inventory/sources.tsv) give the same list in
the full reference: Responses, Chat Completions, Embeddings, legacy
Completions, Moderations, image generations and image edits.

| Operation (v1) | Pinned evidence and disposition |
| --- | --- |
| `POST /completions` | `createCompletion` is deprecated in OpenAPI and still present in the full reference. The catalog retains [#57](https://github.com/black-belt-badger/openai-responses-api/issues/57) as migration-only. |
| `POST /chat/completions` | `createChatCompletion` is a separate Batch guide target and catalog entry under #56. |
| `POST /responses` | `createResponse` is a separate Batch guide target and the one exercised by this demo. |
| `POST /videos` | Deprecated `createVideo` and a deprecated Batch endpoint enum value remain in OpenAPI. The guide and full reference target lists omit Videos, and the catalog has no Videos operation row. The Videos API shut down on September 24, 2026. Keep it excluded. |

There are no additions, changes or missing rows in the scoped catalog entries
between the issue's recorded inventory and the January 2 base. The Videos
omission is explained by retirement. The pinned OpenAPI and
[deprecations](https://developers.openai.com/api/docs/deprecations#2025-09-26-legacy-gpt-model-snapshots)
record the September 28, 2026 shutdowns of `gpt-3.5-turbo-instruct`,
`babbage-002` and `davinci-002`. Those three retirements concern models.
The legacy endpoint remains listed and deprecated in the pinned sources.
A Batch target listing does not establish hosted model eligibility.

### Reproduce the comparison

Run from the repository root with `REFERENCE_BUNDLE` pointing to the local
#127 bundle and `OFFLINE` to the loopback-only wrapper. The first command
reuses #214's source digest, catalog, Batch operations, target-set and Videos
checks. The remaining commands display the operation and model evidence.
Stop on unexplained drift.

```bash
"${OFFLINE:?}" python3 -B docs/coverage/batch-embeddings/check-fixtures.py "${REFERENCE_BUNDLE:?}"
git diff b57471ba09de77c5231462977761e579eacef78f HEAD -- tools/inventory/catalog.tsv |
  rg '^[+-](batches/|completions/|chat/subresources/completions/methods/create|responses/methods/create|videos/)'
jq -r '.paths | to_entries[] |
  select(.key | IN("/completions", "/chat/completions", "/responses", "/videos")) |
  [.key, .value.post.operationId, .value.post.deprecated] | @tsv' "$REFERENCE_BUNDLE/new.json"
jq '.components.schemas.CreateCompletionRequest.properties.model.anyOf[] |
  select(has("enum")) | ."x-openai-enum-deprecations"' "$REFERENCE_BUNDLE/new.json"
rg '^\*\*post\*\* `/(completions|chat/completions|responses|videos)`$' "$REFERENCE_BUNDLE/full.txt" | sort -u
rg 'Sep 28, 2026.*`(gpt-3\.5-turbo-instruct|babbage-002|davinci-002)`' "$REFERENCE_BUNDLE/deprecations.md"
```

The catalog diff filter is empty (ripgrep exit 1). The reference route
filter lists the three text operations. The two model checks show the same
three shutdown dates.

## Replay offline

Use the retained [#126 artifacts](https://github.com/black-belt-badger/openai-responses-api/issues/110#issuecomment-8284074844)
for Batch Demo 0.2.0.0, source revision
`3356c97228533162b0127987d8f152f31ff0a791`. Set `BATCH_MILESTONE` to the
directory containing `manifest.json`, `archives/` and `installed/`. Set
`TMPDIR` to writable scratch space and use the loopback-only wrapper.

```bash
export BATCH_MILESTONE TMPDIR
"${OFFLINE:?}" bash docs/coverage/batch-legacy-completions/replay.sh
```

The replay checks the manifest, archive, installed binary, historical row
and original input golden against SHA-256 pins. Each case extracts its own
fixture directory, changes only the scratch input as needed, and runs
`batch-demo completed` with a clean environment and a 45-second bound.
Scratch files retain stdout and stderr. A timeout is inconclusive.

| Probe | Observed result |
| --- | --- |
| Historical row | Exit 1, line 1 |
| First golden URL changed to `/v1/completions` with the Responses body intact | Exit 1, line 1 |
| Valid blue row followed by a legacy green row | Exit 1, line 2 |
| Original two-row Responses golden | Exit 0, `blue ok resp-blue` then `green ok resp-green`, despite reverse arrival order. One local Files upload and one local Batch creation. |

Each rejection reports `expected POST /v1/responses` with empty stdout and
no HTTP trace. The mixed case shows that the valid prefix never uploads.
This evidence covers local input validation and migration of the sample
only. Hosted eligibility and interoperability require separate evidence.
