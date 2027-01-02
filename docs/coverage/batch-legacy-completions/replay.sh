#!/usr/bin/env bash
set -euo pipefail

here=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
milestone=${BATCH_MILESTONE:?set BATCH_MILESTONE to the retained #126 directory}
archive=$milestone/archives/openai-batch-demo-0.2.0.0.tar.gz
demo=$milestone/installed/batch-demo
: "${TMPDIR:?set TMPDIR to a writable scratch directory}"

check_hash() {
  printf '%s  %s\n' "$1" "$2" | sha256sum --check
}

check_hash a0021d25f5260081ca6d32c08b3fde478da4df8b0bb691575b74c12f95ea1d3c "$milestone/manifest.json"
check_hash 5157199b352ba843419ad5d3d6492af202d53a449a42ec4ac4022522a5e54f1e "$archive"
check_hash f31de7635f9a2cacc9ad54b6493ef5e033af494fcefe3a15c333e4a6a3259085 "$demo"
check_hash 19d37c6490597edda53794090110054ccb3bf8e9697264fa016b8facb5081d50 "$here/legacy.jsonl"

fail() {
  printf '%s: %s (see %s)\n' "$probe" "$1" "$scratch" >&2
  exit 1
}

for probe in historical wrong-url mixed responses; do
  scratch=$(mktemp -d "$TMPDIR/batch-$probe.XXXXXXXX")
  package=openai-batch-demo-0.2.0.0
  tar -xzf "$archive" -C "$scratch" "$package/fixtures"
  datadir=$scratch/$package
  input=$datadir/fixtures/inputs.jsonl
  check_hash 532c8e9326573cb0f12ec9d2d28280588414527cdb948c442f2e883ca7099fda "$input"

  line=1
  case $probe in
    historical) cp "$here/legacy.jsonl" "$input" ;;
    wrong-url)
      sed '1s|/v1/responses|/v1/completions|' "$input" > "$scratch/inputs.jsonl"
      mv "$scratch/inputs.jsonl" "$input"
      ;;
    mixed)
      head -n 1 "$input" > "$scratch/inputs.jsonl"
      sed 's/"blue"/"green"/; s/"blue?"/"green?"/' "$here/legacy.jsonl" >> "$scratch/inputs.jsonl"
      mv "$scratch/inputs.jsonl" "$input"
      line=2
      ;;
  esac

  out=$scratch/stdout
  err=$scratch/stderr
  status=0
  env -i PATH="$PATH" TMPDIR="$TMPDIR" LC_ALL=C \
    openai_batch_demo_datadir="$datadir" \
    timeout --signal=KILL 45s "$demo" completed > "$out" 2> "$err" || status=$?

  if [[ $probe == responses ]]; then
    [[ $status == 0 ]] || fail "expected exit 0, got $status"
    printf 'blue ok resp-blue\ngreen ok resp-green\n' > "$scratch/expected"
    cmp -s "$scratch/expected" "$out" || fail "unexpected stdout"
    [[ $(grep -Fxc 'trace POST /v1/files' "$err") == 1 ]] || fail "expected one upload"
    [[ $(grep -Fxc 'trace POST /v1/batches' "$err") == 1 ]] || fail "expected one job creation"
    printf '%s: exit 0, ordered results, one upload and one create (%s)\n' "$probe" "$scratch"
  else
    [[ $status == 1 ]] || fail "expected exit 1, got $status"
    [[ ! -s $out ]] || fail "unexpected stdout"
    grep -Eq "^.*RowError \{errorLine = $line, .*expected POST /v1/responses" "$err" ||
      fail "missing endpoint rejection on line $line"
    if grep -Fq 'trace ' "$err"; then
      fail "unexpected HTTP trace"
    fi
    printf '%s: exit 1, rejected line %s, empty stdout and no HTTP trace (%s)\n' "$probe" "$line" "$scratch"
  fi
done
