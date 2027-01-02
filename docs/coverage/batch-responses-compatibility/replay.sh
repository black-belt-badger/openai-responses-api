#!/usr/bin/env bash
set -euo pipefail

here=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
milestone=${BATCH_MILESTONE:?set BATCH_MILESTONE to the retained #126 directory}
candidate=${CANDIDATE:?set CANDIDATE to the retained #126 candidate}
: "${TMPDIR:?set TMPDIR to writable scratch space}"
export LC_ALL=C
unset GHC_PACKAGE_PATH
export GHC_ENVIRONMENT=-

check_hash() {
  printf '%s  %s\n' "$1" "$2" | sha256sum --check
}

api=openai-batch-api-0.2.0.0
demo=openai-batch-demo-0.2.0.0
responses=openai-responses-api-0.2.0.0
archives=$milestone/archives
golden=$here/encoded.jsonl
check_hash a0021d25f5260081ca6d32c08b3fde478da4df8b0bb691575b74c12f95ea1d3c "$milestone/manifest.json"
check_hash 504f287e4489fd6388d0e899a7b739d4b7a7ba16611be72691e82970652a0e52 "$archives/$responses.tar.gz"
check_hash a3c8390412b59e7ac2e1180cce94df2efe33482edcba2e9cc04a245c9b73cdf4 "$archives/$api.tar.gz"
check_hash 5157199b352ba843419ad5d3d6492af202d53a449a42ec4ac4022522a5e54f1e "$archives/$demo.tar.gz"
check_hash 36a6b771f51d9d2fae7d6c47279f84d97367b095fe1803a66c7ffa4a6b68bb28 "$candidate/cabal.project.freeze"
check_hash c86b390ddda07966c021954e591059c1178aa7ad096202bcc7677b514f2996d3 "$golden"

scratch=$(mktemp -d "$TMPDIR/batch-responses-compat.XXXXXXXX")
printf 'Scratch: %s\n' "$scratch"
api_member=$api/test/fixtures/inputs.jsonl
demo_member=$demo/fixtures/inputs.jsonl
source=$candidate/$api_member
tar -xOzf "$archives/$api.tar.gz" "$api_member" > "$scratch/api.jsonl"
tar -xOzf "$archives/$demo.tar.gz" "$demo_member" > "$scratch/demo.jsonl"
check_hash 532c8e9326573cb0f12ec9d2d28280588414527cdb948c442f2e883ca7099fda "$source"
cmp "$source" "$scratch/api.jsonl"
cmp "$candidate/$demo_member" "$scratch/demo.jsonl"
cmp "$scratch/api.jsonl" "$scratch/demo.jsonl"
printf 'API and Demo fixtures match both archive members.\n'

compiler=$(ghc --numeric-version)
[[ $compiler == 9.10.3 ]] || { printf 'Expected GHC 9.10.3, got %s\n' "$compiler" >&2; exit 1; }
public_db=$(cat "$candidate/evidence/package-db.original")
third_party_db=$(cat "$candidate/evidence/third-party-db")
for db in "$public_db" "$third_party_db"; do
  [[ $db == /* && -f $db/package.cache ]] ||
    { printf 'Missing absolute package database: %s\n' "$db" >&2; exit 1; }
done

aeson=aeson-2.2.5.1-71381c018490299932b3f3b71007123067138b10767f060a5d7010e81f856e7d
bytestring=bytestring-0.12.2.0-c657
for sdk in "$api-inplace" "$responses-inplace"; do
  deps=$(ghc-pkg --global --no-user-package-db --package-db="$third_party_db" \
    --package-db="$public_db" field --ipid "$sdk" depends --simple-output)
  for dep in "$aeson" "$bytestring"; do
    [[ " $deps " == *" $dep "* ]] ||
      { printf '%s lacks expected dependency %s\n' "$sdk" "$dep" >&2; exit 1; }
  done
done
printf 'GHC %s, package IDs %s %s %s %s\n' \
  "$compiler" "$api-inplace" "$responses-inplace" "$aeson" "$bytestring"

ghc -package-env - -clear-package-db -global-package-db \
  -package-db "$third_party_db" -package-db "$public_db" -hide-all-packages \
  -package-id base-4.20.2.0-9cd7 -package filepath -package-id "$bytestring" \
  -package-id "$aeson" -package-id "$api-inplace" -package-id "$responses-inplace" \
  -Wall -Werror -outputdir "$scratch" -o "$scratch/replay" "$here/Replay.hs"
"$scratch/replay" "$source" "$golden" "$scratch"
