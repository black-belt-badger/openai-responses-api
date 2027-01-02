# Model discovery design · #158

Use the two read-only Models routes as inputs to [#125 candidate selection](https://github.com/black-belt-badger/openai-responses-api/issues/125). This handoff records the discovery contract and synthetic evidence for [#130](https://github.com/black-belt-badger/openai-responses-api/issues/130).

## Route reconciliation · 1 January 2027

The [base inventory](../../../tools/inventory/catalog.tsv) at
`b57471ba09de77c5231462977761e579eacef78f` and the
[#127 source manifest](../../../tools/inventory/sources.tsv) pin the catalog,
`full.txt`, `deprecations.md` and [OpenAPI 8485dc7](https://github.com/openai/openai-openapi/blob/8485dc76e807cb2a35b6aa1dee6843ae8f73286e/openapi.json).
The raw route paths are relative to the v1 API base. The inventory normalizes
the path parameter to `{}`.

| Inventory route | Inventory status | Pinned contract and design eligibility |
| --- | --- | --- |
| GET `/models` | Unresolved | `listModels`, eligible for read-only design |
| GET `/models/{}` | Unresolved | `retrieveModel`, eligible for read-only design |
| DELETE `/models/{}` | Unresolved | `deleteModel`, excluded as destructive and restricted |

Both requested route rows match the pinned reference and OpenAPI. Neither is
changed, missing or retired in this comparison. The deprecations snapshot
covers individual model shutdowns, which can occur independently of these routes.

## Field and fixture matrix

| Field | List envelope | List entry | Detail success |
| --- | --- | --- | --- |
| `object` | Required, `list` | Required, `model` | Required, `model` |
| `data` | Required array of `Model` | — | — |
| `first_id`, `last_id` | Required, string or null | — | — |
| `has_more` | Required boolean | — | — |
| `id`, `owned_by` | — | Required strings | Required strings |
| `created` | — | Required Unix seconds | Required Unix seconds |
| `shutdown_date` | — | Optional ISO calendar date or null | Optional ISO calendar date or null |

| Synthetic case | Observed fixture values | Candidate selection consequence |
| --- | --- | --- |
| Empty | 200, empty array, null cursors, `has_more: false` | No candidates from the listing |
| Open ID | 200, `fixture:unlisted-v2` with omitted date | Preserve the ID verbatim. Responses eligibility is unknown |
| Null date | 200 detail for the same ID with explicit null | No shutdown date supplied. Eligibility remains unknown |
| Dated | 200 detail for `fixture:scheduled` with `2027-06-30` | Exclude on or after the shutdown date. Earlier eligibility still requires separate evidence |
| Denied | 403 detail with a permission error | Detail unavailable for this credential |
| Inaccessible | 404 detail with a structured error | Detail unavailable. The status leaves absence and inaccessibility ambiguous |
| Delete | No discovery fixture calls DELETE. The check injects a DELETE and rejects it | No write is needed |

List pagination uses `limit` (1–10,000, default 10,000), `order` (default
`desc`) and `after` (the previous `last_id` when `has_more` is true). Keep
the order across pages. Each request uses current visibility. A cursor that
becomes invisible can produce 400. Listing can also return 403. These list
failures and multipage behavior have source evidence only.

Discovery shows visibility in the context of a request. Responses eligibility
requires separate evidence for the intended route, features and account.
Check the exact model ID against the dated retirement guidance (base ID for
fine-tunes) and use separate route compatibility evidence. An absent or null
date leaves lifecycle information incomplete.

## Reproduce locally

From the repository root, use Bash, Git, awk and jq with the retained #127
snapshot. Set `REFERENCE_DIR` to the directory containing the pinned files.
The manifest supplies the original URLs and checksums for provenance.

```bash
bash docs/coverage/models/check.sh "$REFERENCE_DIR/new.json"
bash .agents/commands/check-patch.sh
git diff --check b57471ba09de77c5231462977761e579eacef78f
```

The fixture command prints the following. Both patch checks exit zero silently.

```text
PASS pinned inventory and schema
PASS discovery-only routes and DELETE rejection
PASS six discovery fixtures
```

This design covers two discovery routes and the destructive exclusion. Live
availability, account access, route compatibility, implementation and package
verification remain open. Proposed next owner for review and #130 tracking is
Marek, the repository maintainer.
