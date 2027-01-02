# Organization usage and costs · first offline design handoff

[#197](https://github.com/black-belt-badger/openai-responses-api/issues/197)
under [#142](https://github.com/black-belt-badger/openai-responses-api/issues/142)
and [#125](https://github.com/black-belt-badger/openai-responses-api/issues/125).
Keep these read-only reports in the restricted inventory. This handoff records
their wire shapes and a synthetic aggregation example for a reporting caller.
Proposed next owner is Marek, to confirm a reporting consumer and eligibility
for a separately approved read-only check before any package or client work.

## Pinned route map

Source date is **2027-01-01**. Use the
[#127 manifest](../../../tools/inventory/sources.tsv) for the exact hashes of
`new.json` (OpenAPI revision `8485dc76e807cb2a35b6aa1dee6843ae8f73286e`),
`full.txt` (reference prose), and `deprecations.md`. The
[pinned catalog](https://github.com/black-belt-badger/openai-responses-api/blob/b57471ba09de77c5231462977761e579eacef78f/tools/inventory/catalog.tsv)
has twelve matching HTTP v1 GET rows under #142, all restricted. The route
and classification comparison found no added, missing, moved, or retired
rows. The method sections in the prose agree with the OpenAPI group enums
and matching result property names. The #127 raw operation-object hashes
and catalog fingerprints cover different inputs. The catalog includes
transitive schema references.

Paths below follow `/v1/organization/`. **Identity** means
`project_id,user_id,api_key_id`. **Model** means Identity plus `model`.
**Inference** means Model plus `batch,service_tier,api_source`.

| GET path | `group_by` dimensions | Measures and units |
| --- | --- | --- |
| `costs` | Identity + `line_item,model_family,api_source,completion_window` | `amount` and optional `list_amount` each carry a decimal value and currency. `quantity` uses its own `quantity_unit`. |
| `usage/audio_speeches` | Model | `characters` and `num_model_requests` |
| `usage/audio_transcriptions` | Model | `seconds` and `num_model_requests` |
| `usage/code_interpreter_sessions` | `project_id` | `num_sessions` in sessions |
| `usage/completions` | Inference + `completion_window` | Input/output, modality and cache counters in tokens, plus `num_model_requests` |
| `usage/decisions` | Inference | Input/output, modality and cache counters in tokens, plus `num_model_requests` |
| `usage/embeddings` | Model | `input_tokens` and `num_model_requests` |
| `usage/file_search_calls` | Identity + `vector_store_id` | `num_requests` in file search calls |
| `usage/images` | Model + `size,source` | `images` and `num_model_requests` |
| `usage/moderations` | Model | `input_tokens` and `num_model_requests` |
| `usage/vector_stores` | `project_id` | `usage_bytes` in bytes |
| `usage/web_search_calls` | Model + `context_level,api_source` | `num_requests` in web search calls and `num_model_requests` in model requests |

Use inclusive start and exclusive end in Unix seconds. Costs uses daily
buckets. Keep the query window, bucket width, filters and grouping when
passing the opaque `next_page` value as `page`. Keep nulls in the group
key. `api_source=unlabeled` includes unattributed activity when grouped,
and the ungrouped value is null. Completion-window reporting distinguishes
`2h`, `8h`, and `unlabeled` and can omit the field when unavailable.
Preserve the distinction between absent fields, nulls and zero values.

Aggregate a single measure over compatible windows and identical grouping
keys. Token subtotals can overlap with their parent counters. Keep request
counts, token categories and stored bytes as separate measures. For costs,
partition by currency and measure, and keep quantity units separate.
`list_amount` is a separate list-price measure, documented as null for
buckets before 2026-12-17 UTC. The costs result has billing metadata such as
`model` and `token_type` outside the group enum. The dedicated costs response
schema carries fields that the generic `CostsResult` lacks. File and web search
use the result tags `organization.usage.file_searches.result` and
`organization.usage.web_searches.result`.

The synthetic checks cover the costs pagination scenario only. This
inventory excludes usage-route runtime behavior, mixed-currency
availability, and live errors. For example, the pinned Decisions operation
declares 400, 403 and 429, and the costs prose documents a 400 for unsupported
`user_id` and project grouping or filter combinations. The observed status
and entitlement in a real organization remain unknown. Stable support,
SDK-only entries and release are outside this handoff. Provider budget is
zero calls and zero dollars.

## Reproduce locally

[costs.json](costs.json) contains two request/response pairs for fictional
daily buckets. The request object records query parameters. The response
object is the synthetic wire payload for each page. The first page carries
`fixture_cursor`, and the second terminates with null. Expected totals are:

| Project | Line item | Amount | Quantity |
| --- | --- | --- | --- |
| null | fixture-text | 0.30 usd | 30 tokens |
| null | fixture-text | 0.05 eur | 7 tokens |
| proj_fixture | fixture-speech | 0.07 usd | 4 characters |

Run from the checkout root in offline Bash with jq and Python 3.8+ (standard
library only). Set `REF` to the local #127 pinned bundle. The first three
comparisons succeed silently, and the extraction prints twelve TSV rows
with route, group enum and result properties. In `full.txt`, inspect each
method heading's `group_by` enum and its matching tagged result block.

```bash
set -euo pipefail
D=docs/coverage/usage
: "${REF:?set REF to the pinned reference directory}"
awk -F '\t' '$2 ~ /^(new.json|full.txt|deprecations.md)$/ {print $1 "  " $2}' \
  tools/inventory/sources.tsv | (cd "$REF" && sha256sum --check --quiet)
diff -u \
  <(awk -F '\t' '$7 ~ /^\/organization\/(usage\/|costs$)/ && $2 == 142 && $3 == "restricted" && $4 == "HTTP" && $5 == "v1" && $6 == "GET" {print $7}' tools/inventory/catalog.tsv | sort) \
  <(jq -rf "$D/routes.jq" "$REF/new.json" | cut -f1 | sort)
diff -u \
  <(jq -rf "$D/routes.jq" "$REF/new.json" | cut -f1 | sort) \
  <(sed -nE 's#^\*\*get\*\* `(/organization/(usage/[^ `]+|costs))`$#\1#p' "$REF/full.txt" | sort -u)
jq -rf "$D/routes.jq" "$REF/new.json"

python3 "$D/check-fixture.py" < "$D/costs.json"
# 2 buckets; 3 currency totals; 3 quantity totals

if output=$(jq '.[1].request.page = "wrong_cursor"' "$D/costs.json" |
    python3 "$D/check-fixture.py" 2>&1); then
  exit 1
fi
test "$output" = "invalid continuation cursor"
printf '%s\n' "$output"
# invalid continuation cursor
```
