# Responses API source release

The source candidate for Responses and Batch is `openai-responses-api-0.2.0.0`
from the packaging change based on `4c0fe71854c672cb3567944d6927929a1f718123`.
The older Batch pin `1219d52` declared `0.1.0.0`. The current baseline also
declared `0.1.0.0`, but its legacy response decoder rejects a completed
payload with a nonblank incomplete reason. The new version distinguishes
that observable behavior for downstream consumers. Record the accepted
packaging commit and the SHA-256 of its archive together in the handoff.
Use that same archive for both consumer checks.

The package targets the GHC 9.10 base series. Dependency bounds cover the
API series used by the locked LTS snapshot. Stack enables the manual
`strict` flag for development and CI. A default Cabal build keeps `-Wall`
and permits warnings. Pass `-fstrict` to Cabal to treat warnings as errors.

## Verify the archive offline

Use the locked Stack toolchain and a cached Cabal index and dependencies.
Run with hosted credentials removed. Start in the candidate checkout and
set `release_dir` to a new absolute scratch directory outside that checkout.

```sh
stack --system-ghc --no-install-ghc --lock-file error-on-write test
cabal check
cabal sdist --output-directory "$release_dir"
archive="$release_dir/openai-responses-api-0.2.0.0.tar.gz"
sha256sum "$archive"
tar -tzf "$archive"
tar -xzf "$archive" -C "$release_dir"
cd "$release_dir/openai-responses-api-0.2.0.0"

cabal build --offline --enable-tests
cabal test --offline --enable-tests --test-show-details=direct
cabal haddock --offline
mkdir "$release_dir/example-objects"
cabal exec --offline --enable-tests -- ghc -Wall -Werror \
  -package openai-responses-api-0.2.0.0 \
  -outputdir "$release_dir/example-objects" \
  -o "$release_dir/responses-example" docs/user/Example.hs
"$release_dir/responses-example"
```

Check that the archive contains the license, all four exposed modules,
the checked-in generated wire modules, all Hspec test modules with their
synthetic fixtures, and the public example. Both continuation payloads in the
example must retain response ID `resp_A` and call ID `call_C`.

The checked-in generated sources and synthetic Hspec fixtures are sufficient
for an ordinary build and test. The separate
[snapshot checks](responses-coverage.md) use the pinned OpenAPI input
supplied by the maintainer. The archive includes the generator and example
checker for those checks. There are no package runtime data files.
