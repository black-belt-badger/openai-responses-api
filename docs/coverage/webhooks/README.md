# Webhook receipt design · #167

Propose a receiver for a Batch consumer that dispatches work on
`batch.completed`. The completion event identifies the batch in `data.id`
and carries no batch result. Its top-level `id` identifies the event,
`created_at` is the completion time in Unix seconds, and `type` selects
the event schema. `object` may be absent and must equal `event` when present.

## Documented boundary

The event reference describes the JSON body. The separate SDK reference
documents `client.webhooks.unwrap(body, headers, options?)` as a combined
signature verification and JSON parsing helper. The pinned OpenAPI
`webhooks.batch_completed` describes an incoming delivery and documents
HTTP 200 as acknowledgement and retries on non-200 responses. It does
not specify signature headers or a retry schedule in that operation.

At consumer ingress, capture the exact received body bytes and original
header values before JSON middleware. Give the maintained verifier the raw
body and incoming headers, including `webhook-id`, `webhook-timestamp`
and `webhook-signature` as used by the [webhook guide][guide]. Preserve
whitespace, including a final LF. If a maintained SDK takes text, use its
documented raw-body representation. Keep verifier configuration with the
receiver. The event timestamp and event ID are body fields and do not
substitute for the delivery timestamp and ID headers.

## Proposed consumer policy

Verification failure, invalid JSON or a malformed supported envelope
produces zero dispatches and a non-200 response. A verified, well-formed
unknown type is acknowledged and ignored. Confirm a known event's shape
before recording it. Deduplicate accepted completions by event ID, scoped
to the configured receiver, with durable deduplication and dispatch
enqueueing as one atomic operation. Acknowledge a successful enqueue or
recognized duplicate with 200. Arrival order and `created_at` do not
suppress distinct completions. The fixture delivers two distinct batches
in reverse completion order and repeats one event using a different
synthetic delivery ID. The expected dispatch counts for reordered,
duplicate, unknown and invalid deliveries are 2, 0, 0 and 0 respectively.

These choices are proposed consumer policy. Verifier exceptions, header
normalization, replay tolerance, retry timing and receiver persistence
remain untested. Resolving other Batch terminal types and correlating
conflicting events for the same batch would require a separate policy.
The fixture uses predetermined verifier outcomes and inert header values.
It proves dispatch expectations given those outcomes. Future verification
with a maintained receiver dependency and a loopback consumer requires a
separate implementation decision.

## Source reconciliation

Compare the two #132 rows in the base [inventory][catalog] against the
1 January 2027 #127 [source manifest][sources] and raw capture. Both
fingerprints match, with no changed, retired or missing rows in scope.

| Source | Inventory classification | Verified subset |
| --- | --- | --- |
| [webhooks.md][events] | reference · event · v1 · `/webhooks.md` | `WebhookBatchCompleted` fields align with the [pinned OpenAPI][openapi] |
| [webhooks/methods/unwrap.md][unwrap] | helper · local · SDK · no method or path | Verifies the signature and parses JSON. No corresponding REST method is expected. |

Webhook endpoint management and administration are outside receipt coverage.
The captured retirement guidance adds no webhook retirement entry. Proposed
next owner is the Batch consumer maintainer. Confirm owner, consumer package
and version in #132 before implementation. Hosted gates require separate
approval and the local design has a provider budget of zero calls.

[Fixture checks](checks.md) reproduce the source and dispatch evidence.

[catalog]: https://github.com/black-belt-badger/openai-responses-api/blob/b57471ba09de77c5231462977761e579eacef78f/tools/inventory/catalog.tsv
[sources]: https://github.com/black-belt-badger/openai-responses-api/blob/b57471ba09de77c5231462977761e579eacef78f/tools/inventory/sources.tsv
[events]: https://developers.openai.com/api/reference/resources/webhooks.md#batch.completed
[unwrap]: https://developers.openai.com/api/reference/resources/webhooks/methods/unwrap.md
[openapi]: https://raw.githubusercontent.com/openai/openai-openapi/8485dc76e807cb2a35b6aa1dee6843ae8f73286e/openapi.json
[guide]: https://developers.openai.com/api/docs/guides/webhooks
