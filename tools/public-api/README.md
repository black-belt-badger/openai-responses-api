# Offline public API comparison

Use GHC and ghc-pkg 9.10.3, Python 3.11 or later, and Cabal 3.16.1.0 for
the archive builds. Use a private scratch directory outside the checkout.
The portable test uses the compiler's bundled packages and two fresh build
trees. It checks export order, comments, private implementation changes,
re-export origin, a removed selector, signature and class method changes,
an added constructor, a reachable orphan, accidental exposure, missing
interfaces, and archive input rejection. Repair controls also check alpha-equivalent
signatures, hidden record label renames, and the loss of pattern builders
and COMPLETE sets through a re-export. External modules compile against a
registered fixture unit with no local source search path. The hidden import
must name the hidden module and its package in GHC's diagnostic. The same
import succeeds when the module is exposed.

~~~sh
python3 -B tools/public-api/test.py --scratch "$scratch"
~~~

The suite compares the two JSON evidence files byte for byte. It does not need
package archives, a package index, or network access.

## Prepare the release comparison

Use the approved #112 manifests and the exact replacements and older Client
control listed in the [#110 scope decision][scope]. Treat SHA256SUMS as a trusted
manifest. Pin the Cabal freeze file and index state to that decision. Keep all
archives immutable and credentials and live-service opt-ins unset. Run the
following under the host's offline wrapper where available.

~~~sh
for series in baseline candidate comment-control; do
  python3 -B tools/public-api/check.py verify-inputs "$series" "$inputs/$series" || exit
done
~~~

This checks the exact package/version filenames and all digests before opening
any archive in that manifest. It then inspects archive members, the Cabal name
and version, and license presence without extracting. Use fresh projects built
from those verified archives only. The control project uses the verified
baseline Responses API and the older Client. Check package bounds with the
frozen solver and retain the plan and archive evidence. Disable network access
and use pre-existing compatible dependencies. Use identical compiler flags and
optimization settings in every project. In each project, build the selected
libraries from the archive paths. Save Cabal's plan as
evidence/interface-plan.json and put the absolute database paths, one per file,
in evidence/package-db and evidence/third-party-db. The private library DB
must contain the selected library units. A registered demo library in the plan
is allowed and excluded from the public root set. Keep external consumer units
in a separate DB or snapshot the library DB before consumer builds. The third
party DB can contain cached packages from other plans. The selected closure
must resolve to the frozen units.

Record the exact inputs, Cabal project and freeze file, build commands, logs,
and toolchain. The comparison checks the resolved component IDs and origins.
The prepared-plan interface assumes that the operator actually built from the
verified tarballs and recorded the compiler settings. It cannot authenticate
an arbitrary Cabal build directory against an archive.

## Compare the prepared builds

Supply the trusted #112 resolved plan as --frozen-plan. Use each tuple's own
project directory with the evidence layout above. Use a fresh output directory.
The reader binary can be reused on the same host and GHC installation.

~~~sh
mkdir -p "$scratch/reader-build"
ghc -dynamic -package ghc -Wall -Werror -outputdir "$scratch/reader-build" \
  -o "$scratch/inventory-reader" tools/public-api/Inventory.hs

python3 -B tools/public-api/check.py compare-prepared \
  --reader "$scratch/inventory-reader" \
  --baseline "$projects/baseline" \
  --candidate "$projects/candidate" \
  --comment-control "$projects/comment-control" \
  --frozen-plan "$frozen_resolved_plan" \
  --output "$scratch/api-comparison"
~~~

Baseline and candidate inventories cover the four libraries. The comment
inventory covers the old Client, with its own API and dependencies available
for origin and instance lookup. Changes are keyed by consumer package and
module, defining package and module, and symbol namespace or instance
signature. Exit 0 means both comparisons were equal. Exit 1 means there is a
candidate or comment-control diff to inspect. Exit 2 means invalid or
incomplete comparison evidence. Retain the inventories and both diff files,
including on exit 1.

The reader uses GHC's binary interface decoder and registered import
directories. It follows export origins and interface dependency, orphan and
family-instance references. It separates declaration headers from exported
constructors, selectors and methods. It compares instance dictionary
signatures and family equations, excluding generated dictionary and axiom
names. Rendered references use the registered package identity in place of
build-specific unit IDs. Export records and instance records are sorted by
identity. Fixities, type and kind details, and constructor argument order are
retained. Whole-interface fingerprints, unfoldings, comments and serialized
file ordering are excluded. The format is deliberately pinned to this GHC
release. Unsupported registrations such as Backpack signatures or package-level
module aliases require explicit support before comparison.

Under the [PVP][pvp], removals and changed source contracts are flagged as
breaking. Added constructors, class members and instances are flagged as
potentially breaking, including for exhaustive matches, existing class
instances or overlap. Other additions still need review for import collisions.
Review the full diff and the confidence in the evidence before taking a
versioning or release decision.

## Downstream verification on the evidence host

Use new consumer packages outside the source trees. For each of baseline and
candidate, select the exact unit IDs from that tuple's plan and use only its
library and frozen dependency DBs plus the global compiler DB. Compile typed
stable and beta streaming and resume, tool continuation, and Batch JSONL
reconciliation with public imports. Repeat the hidden import test against a
known internal module and save the exact GHC visibility diagnostic. Build both
demos from the comparison tuple, install from the local archives, and run the
installed Responses CLI controls and loopback walkthrough, including
standalone compaction. Run the installed Batch controls, including mixed
status reconciliation. Save command lines, stdout, stderr, statuses and binary
provenance. These checks complement the interface comparison and remain
separate from hosted qualification.

[scope]: https://github.com/black-belt-badger/openai-responses-api/issues/110#issuecomment-8274574982
[pvp]: https://pvp.haskell.org/
