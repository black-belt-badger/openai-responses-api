# Offline API inventory

Use this developer tool for [#127](https://github.com/black-belt-badger/openai-responses-api/issues/127)
when refreshing the [#125 roadmap](https://github.com/black-belt-badger/openai-responses-api/issues/125).
It reads local files. It does not need a credential, fetch documentation, call
a model, or change the package. Run from the repository root with the
repository's Stack 3.11.1 snapshot, system GHC 9.10.3, Bash and GNU coreutils.
Use a populated Stack environment as for `stack test`. The checker uses
the snapshot's Aeson 2.2.5.1 and the compiler's bundled packages.

~~~sh
tools/inventory/run summary
tools/inventory/test
tools/inventory/run compare tools/inventory/catalog.tsv
~~~

## Dated record

[Source manifest](sources.tsv) records SHA-256, local filename and original
URL for 1 January 2027. It pins the reference index, full export, 17 event
pages, six socket pages, webhook helper, two permission aliases, changelog,
retirement guidance, OpenAPI revision 8485dc7 and Python SDK revision
3b72e6a. Public documentation URLs can change. Retain the original bytes
outside the checkout. The checked-in [catalog](catalog.tsv) is sufficient
for comparing normalized snapshots and running CI without those raw files.

| Evidence | Count | Interpretation |
| --- | ---: | --- |
| HTTP offline | 11 | Seven Responses and four Batch lifecycle methods with offline evidence |
| HTTP restricted | 178 | 175 administration and three access-sensitive routes. Check permissions separately |
| HTTP retired | 26 | Self-serve fine-tuning, hosted Evals and image variations |
| HTTP migration | 2 | Legacy Completions and audio translation. See the dated retirement guidance |
| HTTP unresolved | 106 | Documented routes without an offline support decision |
| WebSocket | 6 | Responses has offline evidence. Five remain unresolved |
| Local helper | 1 | Webhook unwrap |
| Event pages | 17 | Page fingerprints, not counts of event variants |
| SDK only | 74 | 64 Agents and ten Vaults signatures in a separate namespace |

The 331 indexed pages include 324 HTTP pages for 323 keys. The two
[checkpoint permission pages](https://github.com/black-belt-badger/openai-responses-api/issues/127#issuecomment-8289237346)
are byte-identical and count once. The checker allows only this exact pair
with the same retired key, issue and digest. Adding 17 event pages and 74
SDK signatures gives 422 source rows. No category establishes account access,
current model availability, hosted verification or publication.

## Refreshing the evidence

Place a local copy of each file under its exact manifest filename in one
directory. Preserve the previous bundle and use a separate output file.

~~~sh
tools/inventory/run snapshot "$bundle" > candidate.tsv
tools/inventory/run compare candidate.tsv
~~~

Check the exit status of **both** commands. Snapshot reports changes on
stderr and emits candidate TSV on stdout. A missing input, invalid document
or dangling reference may stop extraction early. Discard partial output on
such errors. Compare checks the rows only. A source-only change can leave
the rows identical and still fail snapshot. Never overwrite the baseline
by redirecting output into it.

- The source column is the slug relative to the reference resources directory,
  or an SDK signature. Issue numbers belong to openai-responses-api and
  identify planning ownership. Evidence is a reviewed decision. A new
  method or event remains visible as unowned until someone classifies it.
- Keys use transport, version, uppercased verb and path with positional
  placeholders. Relative paths assume v1. Explicit index routes override
  the reviewed mappings. For pages without an inline route, review the
  full export and the dedicated socket pages before updating catalog keys.
  The tool never guesses a route from a page title.
- HTTP fingerprints cover the operation and its transitive local references,
  including recursive schemas. They use Aeson encoding under the locked
  toolchain. Socket, helper and event rows hash the page bytes. SDK rows
  hash the signature. Full input hashes also guard against unparsed changes,
  including prose, SDK sections outside Agents and Vaults, and new schema-only
  paths. These require manual triage even when no individual row changed.
- Compare reports missing or new sources, unowned rows, ownership, schema,
  route and status changes, duplicate keys and attempts to reuse retired
  keys. Assign a successor issue before accepting new scope. Preserve
  historical rows and reconcile retirement dates against the changelog.
  After confirming a retired page disappeared, change its evidence to
  `removed` manually and keep its last key, owner and digest. Snapshot
  carries this history while the page is absent. A returning page or
  new explicit route reusing the key triggers review. A missing OpenAPI
  operation alone is reported separately from a lost deprecation marker.
  The permission method remains retired until both aliases are removed.
  Only pages still present must agree on their fingerprint.
  A `reactivated` warning means a retired key appeared with unconfirmed
  or changed status. Check the actual retirement guidance even if a new
  page uses the old route. This warning cannot establish availability.
  Review the candidate against the old catalog before updating either
  manifest in a linked PR. Re-run the raw replay and tests after review.

CI checks the dated counts and invokes the executable on synthetic local
inputs including a recursive schema. It does not download the raw snapshot.
For release work keep the [Responses schema audit](https://github.com/black-belt-badger/openai-responses-api/issues/128)
and the separate hosted approval process independent.
