# ChatKit legacy session migration audit

[#186](https://github.com/black-belt-badger/openai-responses-api/issues/186)
covers the two legacy session rows under [#138](https://github.com/black-belt-badger/openai-responses-api/issues/138)
and [#125](https://github.com/black-belt-badger/openai-responses-api/issues/125).
This repository owns the audit. The 2 January 2027 discussion on #138
identifies a new ChatKit integration with an application-owned server as
the migration audience. Package ownership, a named downstream package consumer
and a supported SDK version remain undecided on #138. This example introduces
no SDK surface.

## Inventory and source dates

| Pinned HTTP v1 row | 1 January 2027 inventory | 2 January 2027 disposition |
| --- | --- | --- |
| `POST /chatkit/sessions` | #138, unresolved | Still listed with the same route. Historical contract. The hosted exchange requires a retired workflow dependency. Excluded from hosted proof. |
| `POST /chatkit/sessions/{}/cancel` | #138, unresolved | Still listed with the same route. Historical contract. Cancellation mutates a legacy session. Excluded from live use. |

The [pinned catalog](https://github.com/black-belt-badger/openai-responses-api/blob/b57471ba09de77c5231462977761e579eacef78f/tools/inventory/catalog.tsv)
and the checkout have identical rows, including their operation digests.
Neither row is missing or changed in the pinned source replay. The change in
disposition comes from the retirement of Agent Builder, which the dated
deprecations snapshot records as announced 3 June 2026 and shut down
30 November 2026. Preserve both catalog rows. Stop on any row, source or
operation drift until the affected evidence is reconciled.
[1 January inventory sources](../../../tools/inventory/sources.tsv) ·
[2 January parent contract check](https://github.com/black-belt-badger/openai-responses-api/issues/138#issuecomment-8303500487) ·
[2 January owner scope](https://github.com/black-belt-badger/openai-responses-api/issues/186#issuecomment-8303526370) ·
[Agent Builder retirement notice](https://developers.openai.com/api/docs/guides/agent-builder)

In the pinned OpenAPI revision `8485dc7`, create requires `workflow` and
`user`, and the session resource carries `expires_at` (Unix seconds),
`status` and an ephemeral `client_secret`. Cancel takes a session identifier
and returns a session resource. The reference example has status
`cancelled` and an empty secret. The documented statuses are `active`,
`expired` and `cancelled`. The 2 January owner notes still list both beta
reference pages. Route access, authentication behavior, HTTP outcomes and
account eligibility remain unverified.
[Create reference](https://developers.openai.com/api/reference/resources/beta/subresources/chatkit/subresources/sessions/methods/create) ·
[Cancel reference](https://developers.openai.com/api/reference/resources/beta/subresources/chatkit/subresources/sessions/methods/cancel)

## Migration example

OpenAI's ChatKit guide directs new integrations to the supported custom-server
path, independently of historical hosted Agent Builder workflows.
Authenticate the browser with the application's own mechanism. Derive the
principal server-side and use it to scope every thread or item lookup and
write. Start the custom flow from that authenticated identity and use
application-owned history. Omit the old workflow ID, session ID and client
secret from the new backend's authorization and data import.
[ChatKit guide, as referenced on 2 January](https://developers.openai.com/api/docs/guides/chatkit)

For example, authenticate `fixture-alice` and resolve `fixture-history` only
when it belongs to Alice. Bob's history remains outside Alice's scope even
when the legacy session check passes. The example uses an in-memory replay
to illustrate a transition check for a legacy record. A failed transition
gives no history and the custom flow starts with fresh application
authentication. The custom server itself requires only the new application's
authentication and ownership checks. Apply both checks again when an
authenticated user requests a specific resource.

| Fixture | Observed input | Local replay result |
| --- | --- | --- |
| Active | Alice owns the active session and the history at time 99, expiry 100 | `active`, returns `fixture-history` |
| Expiry boundary | Stored status is active, time and expiry both 100 | `expired`, no history |
| Explicitly expired | Stored status is expired at time 99, expiry 100 | `expired`, no history |
| Cancelled | Stored status is cancelled at time 99, expiry 100 | `cancelled`, no history even before expiry |
| Wrong user | Bob presents Alice's active session at time 99 | `wrong_user`, no history |
| Wrong history owner | Alice presents her active session, history belongs to Bob | `active` for the legacy gate, no history from the ownership check |

These are synthetic local decisions. Keep detailed denial reasons internal
and expose a generic access failure to the browser. The checker adds a
simulated secret in memory and projects the audit record onto an allowlist
with a literal `[REDACTED]` marker. Recorded fixtures contain synthetic IDs,
statuses, timestamps and redacted expectations. The checker rejects extra
fields in fixture inputs and compares the entire projected record against
the expectation, including its redaction. Successful diagnostics contain only
check names.

## Offline verification and handoff

From the repository root, use Bash, Git with the pinned commit available
locally, Python 3, and jq. The synthetic checker reads only the checkout and pin.
It exits nonzero on catalog drift or a fixture mismatch.

```sh
docs/coverage/chatkit/check.sh
tools/inventory/run summary
tools/inventory/test
bash .agents/commands/check-patch.sh
```

With the separately retained 1 January source bundle and the repository's
locked Stack environment, also replay the source comparison. Set
`CHATKIT_SOURCE_BUNDLE` to the local bundle directory and `TMPDIR` to the
shared scratch directory before running.

```sh
set -e
tools/inventory/run snapshot "$CHATKIT_SOURCE_BUNDLE" > "$TMPDIR/chatkit-snapshot.tsv"
tools/inventory/run compare "$TMPDIR/chatkit-snapshot.tsv"
```

For #138, the verified subset is the two pinned rows and their historical
contract, local lifecycle decisions, per-user history isolation and redacted
recording. This inventory-only slice has no new wire client or package
artifact to exercise on loopback or compile downstream. The provider budget
is $0 and zero calls. Hosted eligibility, session charges and cleanup remain
open. Any future hosted work needs an independently supported route, access
and billing checks, request and cleanup caps, a dollar ceiling and explicit
approval under #125.

[#187](https://github.com/black-belt-badger/openai-responses-api/issues/187)
owns thread export and pagination. Carry forward server-derived ownership and
synthetic data. Check ordered messages, tool items, unknown variants, page and
cursor boundaries, and deleted-thread behavior offline. Compare separately
with [Conversations #59](https://github.com/black-belt-badger/openai-responses-api/issues/59).
Thread access and retention remain open. Live deletion requires separate
approval.
