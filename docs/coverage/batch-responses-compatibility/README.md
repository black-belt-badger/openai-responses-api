# Batch Responses byte compatibility

Refs #153. This check covers the two Responses upload rows used by the Batch
Demo. The Batch API and Demo input fixtures are pinned at revisions
`7e29e8c6c2d16728a577c387000bae550e3a2c48` and
`3356c97228533162b0127987d8f152f31ff0a791` respectively. The input fixtures
start with `method`, while the encoder output starts with `body`.
[encoded.jsonl](encoded.jsonl) is the independent encoder output retained
from the #129 scoping probe. Each baseline is 206 bytes with two LF-terminated
rows, blue then green. The key order is specific to these pinned packages.

Set `OFFLINE` to the loopback-only wrapper, `TMPDIR` to writable executable
scratch space, `BATCH_MILESTONE` to the accepted #126 artifact directory and
`CANDIDATE` to its prepared build directory. Use GHC and ghc-pkg 9.10.3 on
`PATH`. The candidate needs the frozen plan, the two unpacked fixture paths
and the `evidence/package-db.original` and `evidence/third-party-db` database
pointers. The original registration matches the compiled libraries' dependency
IDs. The public interface snapshot has different dependency IDs and is used
for import checks. Run from the repository root:

```sh
"$OFFLINE" bash docs/coverage/batch-responses-compatibility/replay.sh
```

The check verifies the manifest, archive and freeze hashes, compares both
source fixtures with the archive members and each other, and compiles only the
external caller against the prepared databases. It compares raw output from
decode/encode and independently constructed typed rows with the frozen bytes.
It then rejects reordered keys, a missing final LF and swapped rows using the
same exact comparison. The reordered source fixture also serves as the
structural control for the ordered POST `/v1/responses` JSON values. Missing or
corrupt pinned inputs fail the command. Scratch outputs are retained under the
path printed by the command.

Remaining #153 work includes the Moderations license decision, result and
per-line error round trips, mixed targets, duplicate IDs and separately
approved integration and archive checks.
