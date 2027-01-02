# ChatKit thread and item migration audit

[#187](https://github.com/black-belt-badger/openai-responses-api/issues/187#issuecomment-8304238690)
continues the landed #186 session audit at base
`fb7dfbcaccecd13d72d8f9b18a2c1eae5b3ce48c` on
[187-chatkit-thread-migration-replay](https://github.com/black-belt-badger/openai-responses-api/tree/187-chatkit-thread-migration-replay).
The Responses API repository owns this audit. The 2 January 2027 #138
contract check names new ChatKit integrations with an application-owned
server as the migration audience. Package ownership, a named downstream
package consumer and a supported SDK version remain undecided on #138.
The authorized deliverable is an inventory comparison and synthetic replay.
[Parent decision](https://github.com/black-belt-badger/openai-responses-api/issues/138#issuecomment-8303500487)

## Dated source reconciliation

The four HTTP v1 rows match the 1 January 2027 pinned catalog and a replay
of its retained source bundle, including the operation digests from OpenAPI
`8485dc7`. All four have owner #138 and catalog status `unresolved`. The
2 January parent and owner checks keep the surviving beta reference as
historical evidence. Changed rows: none. Missing rows: none. Rows marked
retired in the inventory: none. The Agent Builder shutdown described in
the [session audit](README.md) applies to the legacy workflow dependency.
The current ChatKit guide directs new integrations to a custom server.
[Catalog pin](https://github.com/black-belt-badger/openai-responses-api/blob/b57471ba09de77c5231462977761e579eacef78f/tools/inventory/catalog.tsv) ·
[Dated source manifest](../../../tools/inventory/sources.tsv) ·
[ChatKit guide referenced by #138 on 2 January](https://developers.openai.com/api/docs/guides/chatkit)

| Pinned operation | Historical beta reference | Offline disposition |
| --- | --- | --- |
| [GET /chatkit/threads](https://developers.openai.com/api/reference/resources/beta/subresources/chatkit/subresources/threads/methods/list) | Lists thread records with a `user` field. Omitting the optional `user` filter spans all users in the historical description. | Require scope from the authenticated application principal and reject an entire capture on an owner mismatch. |
| [GET /chatkit/threads/{id}](https://developers.openai.com/api/reference/resources/beta/subresources/chatkit/subresources/threads/methods/retrieve) | Returns a `chatkit.thread` with its user and status. | Require the requested ID and returned owner to match before accepting any item pages. |
| [GET /chatkit/threads/{id}/items](https://developers.openai.com/api/reference/resources/beta/subresources/chatkit/subresources/threads/methods/list_items) | Lists items for the path thread. Both list methods describe `after`, `before`, `limit` (0–100, default 20), creation order (default descending), and a list envelope with `first_id`, `last_id` and `has_more`. | Replay a fixed ascending capture using `after`. Validate item membership, order and both boundaries. |
| [DELETE /chatkit/threads/{id}](https://developers.openai.com/api/reference/resources/beta/subresources/chatkit/subresources/threads/methods/delete) | Documented to delete the thread, items and stored attachments. The acknowledgement has its ID, `object: chatkit.thread.deleted` and `deleted`. | Excluded from live use as destructive, per the dated beta reference above. Replay only synthetic evidence of deletion with a separate pre-deletion capture. |

## Local replay

The application supplies the authenticated principal independently of the
capture. Every live list record and every retrieved thread, including archived
history, must match that principal. A thread's validated identity scopes each
item. The example uses only a fixed export with one direction and no concurrent
writes. `after` is local capture metadata recording the input cursor, while
the other page fields illustrate the beta list envelope. Preserve source order
through equal timestamps. A continuation uses the preceding page's last ID
only when `has_more` is true. Keep unknown item objects as opaque JSON values,
including their nested fields. Tool arguments and output remain inert strings.

| Scenario | Observed input and result |
| --- | --- |
| Thread pages | Alice sees `fixture-live`, then `fixture-empty`. The next cursors are `fixture-live`, then null. The empty thread has an empty final item page with null boundaries. |
| Item pages | `fixture-user`, `fixture-tool`, `fixture-unknown`, `fixture-answer` remain in capture order. The tool and unknown item both have creation time 11. The second page starts after `fixture-tool` and the chain ends with a null next cursor. |
| Tool and unknown contents | The `fixture-call` tool keeps arguments `{"key":"sample"}` and output `{"status":"ready"}`. The unknown item retains its nested object, null, boolean, exact fractional number and large exponent. The checker compares complete records and a second replay of the same capture. |
| Ownership and membership | A missing principal, Bob replaying Alice's capture, or a foreign owner in a list record, retrieval or archived thread aborts the replay. A different requested thread or an item pointing to a foreign thread also aborts it. |
| Page failures | A stale cursor, false boundary, missing continuation, decreasing timestamp or repeated boundary record aborts the replay. Failure produces no history. |
| Deleted history | `fixture-deleted` stays out of the active listing. Its saved `fixture-old` item and matching acknowledgement stay together in Alice's archived history. A wrong acknowledgement ID or an acknowledged thread still in the live list aborts the replay. |

The custom server owns its datastore and retention policy. The archive here
represents data captured before deletion and kept under the application's
policy. The acknowledgement supplies neither ownership nor recoverable history.
Use the same application authorization when reading archived records. Import
only data the application is authorized to retain. The example holds synthetic
JSON in memory, reads local files and writes no history, attachment or
credential. It shares #186's single-document, unique-key fixture check and
prints only check results.

[Conversations #59](https://github.com/black-belt-badger/openai-responses-api/issues/59)
covers a separate `openai-conversations-api` candidate (0.1.0.0) with offline
lifecycle and item transport evidence. Its documented container deletion leaves
items intact, so its cleanup plan removes items before deleting the container.
Historical ChatKit thread deletion includes items and stored attachments. The
ChatKit example keeps only pre-captured history in application-owned archival
storage and exercises no deletion transport or Conversations continuation.

## Reproduce and hand off to #138

Use Bash, Git with the pinned commit, Python 3 and jq from the repository root.
Use the [inventory workflow](../../../tools/inventory/README.md) with Stack
3.11.1, GHC 9.10.3 and the repository lock for the source comparison. Set
`CHATKIT_SOURCE_BUNDLE` to the retained 1 January bundle and `TMPDIR` to
external scratch. Run in an offline environment.

```sh
set -e
docs/coverage/chatkit/check.sh
tools/inventory/run summary
tools/inventory/test
tools/inventory/run snapshot "$CHATKIT_SOURCE_BUNDLE" > "$TMPDIR/chatkit-snapshot.tsv"
tools/inventory/run compare "$TMPDIR/chatkit-snapshot.tsv"
bash .agents/commands/check-patch.sh
```

A snapshot or comparison failure stops the audit pending reconciliation. The
checker also fails before fixture replay when a scoped catalog row changes.
The verified subset for #138 is the four historical rows and synthetic
per-user isolation, page continuity, opaque item preservation and archival
behavior. Package, loopback and downstream archive checks apply when a
supported SDK is approved. Hosted listing and export eligibility, actual
retention, storage charges and attachment cleanup remain unverified. Provider
budget and usage for this audit are $0 and zero calls. Any hosted proof needs
separate approval under [#125](https://github.com/black-belt-badger/openai-responses-api/issues/125)
with eligibility, request and cleanup caps, storage and retention bounds, and
a dollar ceiling.
