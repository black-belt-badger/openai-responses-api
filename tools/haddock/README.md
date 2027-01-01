# Stage and check local Haddock links

Run from the Responses API repository root. This standalone tool works on
the flat, already staged Haddock 2.31.1 layout used for #112. It needs no
SDK credentials. HTTP and HTTPS hrefs are preserved without fetching them.
The published package and its build do not depend on this directory.

## Portable check

Use GHC 9.10.3, Stack 3.11.1, Python 3.10+ and a warm cache for the
repository's locked LTS 24.67 snapshot. The build uses TagSoup 0.14.8,
temporary 1.3, network-uri 2.6.4.2 and aeson 2.2.5.1 from that snapshot.
Choose a new writable, executable scratch directory outside the checkout
and all documentation roots.

```sh
tools/haddock/check "$scratch/build"
```

This compiles with warnings as errors and runs synthetic fixtures twice.
The tests compare input hashes, sorted JSON, output bytes, parsed text
and ordered hrefs. They also check an already repaired copy, both
`Response` definitions, five classes, missing and conflicting evidence,
unrecognized roots, truncated tags, misleading metadata, symlink escapes
and an existing destination. No external corpus is
needed. For Linux loopback-only execution with cached dependencies, use
the same wrapper for this command and the repository tests.

```sh
offline() {
  env -u OPENAI_API_KEY -u OPENAI_RUN_LIVE -u HSPEC_OPTIONS \
    unshare --map-current-user --keep-caps --net \
    bash -ec 'ip link set lo up; "$@"' -- "$@"
}
offline tools/haddock/check "$scratch/build"
offline stack --system-ghc --no-install-ghc --lock-file error-on-write test
bash .agents/commands/check-patch.sh
```

To compare source distributions, set `base` to the captured base commit.
Use a fresh scratch subdirectory. Run the following in Bash with Cabal
3.16.1.0 and compare extracted manifests and files if the hashes differ.

```sh
set -euo pipefail
mkdir "$scratch/base"
git archive "$base" | tar -xf - -C "$scratch/base"
(cd "$scratch/base" && offline cabal sdist --output-directory "$scratch/base-dist")
offline cabal sdist --output-directory "$scratch/candidate-dist"
sha256sum "$scratch"/{base-dist,candidate-dist}/*.tar.gz
cmp "$scratch"/{base-dist,candidate-dist}/*.tar.gz
```

## Evidence host

Supply the preserved evidence directory as `evidence`. Set `ghc_docs` to
the canonical GHC HTML libraries directory and `store` to the canonical
compiler-specific Cabal store directory containing the referenced package
docs. Use only trusted, read-only roots. Each absolute file URI must fall
under one of the explicit dependency roots. Pass additional roots as
separate arguments if needed. The tool reads only referenced dependency
pages. It never walks or copies those stores.

The input must contain exactly `openai-batch-api`, `openai-batch-client`,
`openai-responses-api` and `openai-responses-client`, each with an
`index.html`, UTF-8 `.html` pages and sibling assets. Use the staged input
with page targets already resolved. Symlinks, nested input directories,
unresolved package placeholders and missing files fail the check. Keep
the new destination absent and reserve it for this run.

```sh
set -euo pipefail
input="$evidence/staged-docs"
dest="$scratch/repaired"
report="$scratch/mappings.json"
(cd "$input" && sha256sum */*) > "$scratch/input.sha256"
"$scratch/build/repair" "$input" "$dest" "$ghc_docs" "$store" > "$report"
(cd "$input" && sha256sum --check "$scratch/input.sha256")
python3 -B tools/haddock/verify.py "$evidence/check-links.py" \
  "$evidence/evidence/staged-audit.json" "$input" "$dest" "$report" \
  > "$scratch/independent.json"
sha256sum "$report" "$scratch/independent.json"
```

The staging report groups occurrences by package, page and original href
as decoded by the HTML parser. Each row gives the replacement href,
exact target (package-relative to the staging root or an absolute
dependency path), fragment and count. Keep reports private because file
URIs contain host paths. Require successful exit before using any output.

For a missing method, the toggle associates the details with the instance
header. The class itself must be linked at the start of the instance head
after any constraints. Links in constraints may repeat that destination.
A missing head link or conflicting evidence stops staging. Both the label
and self-link must agree with the method signature and the exact fragment
must exist on that class page. For a missing cross-package type
on `OpenAI.Responses.Types`, the tool follows interface module declarations
to a unique definition, including transitive exports through Stable.
It only splices proven quoted href values at TagSoup positions. The parsed
result must match the original token stream with just those replacements.

The separate Python process checks the saved auditor and audit hashes,
loads the auditor without running its staging entry point and audits both
trees. It rejects symlinked package directories and files before auditing.
It independently associates each changed method with the linked class in
the enclosing instance head and reconstructs the permitted byte changes.
Both programs require an element ID or a legacy name on an `a` element for
each output fragment. Duplicate identity attributes fail the check. The
stager also rejects TagSoup warnings, including unfinished opening tags.
The independent audit must have zero failures. Expect 18,128 distinct
input edges and 92,866 local
occurrences preserved, with 207 method edges (24,838 occurrences) and 23
type edges (58 occurrences) repaired. Record both reports and the candidate
revision for #112. If the corpus is unavailable, leave that check pending.
A different layout, including hosted documentation, needs regenerated
evidence and a new review of provenance and counts.
