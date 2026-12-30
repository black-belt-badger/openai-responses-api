# Sourced in a subshell by dry-run. Generate authentic delivery and certification
# pairs first, then move them to an archive and start a different campaign.
fixture merged
invoke 0
mv "$FIXTURE/state" "$FIXTURE/history"
archive="$FIXTURE/history/ledger.json"
jq 'del(.accepted.demo)' "$archive" > "$FIXTURE/source"
cp "$FIXTURE/source" "$archive"
config="$FIXTURE/config.json"
for stage in api client; do
  repo="fixture/$stage"
  reviewed=$(jq -er --arg s "$stage" '.accepted[$s].sha' "$archive")
  original=$(jq -er --arg s "$stage" '.stages[$s].base' "$config")
  landed=$(git -C "$FIXTURE/$stage" commit-tree "$reviewed^{tree}" -p "$original" -p "$reviewed" -m merge)
  git -C "$FIXTURE/$stage" push -q origin "$landed:refs/heads/main"
  echo ".state=\"closed\" | .merged=true | .merge_commit_sha=\"$landed\"" > "$FIXTURE/$stage-75.edit"
  jq -n --arg repo "$repo" --arg sha "$landed" '{id:123,repository:{full_name:$repo},
    path:".github/workflows/ci.yml",event:"push",head_branch:"main",head_sha:$sha,status:"completed",conclusion:"success"}' > "$FIXTURE/$stage-123.ci"
  jq --arg s "$stage" --arg sha "$landed" '.stages[$s].base=$sha' "$config" > "$config.new"
  mv "$config.new" "$config"
done
cp "$config" "$FIXTURE/live-config"
configure() {
  jq --arg old "$archive" --arg digest "$(sha256sum "$archive" | cut -d' ' -f1)" \
    --arg base "$(git -C "$FIXTURE/demo" rev-parse HEAD)" '
    .stages.demo.base=$base | .mergedUpstreams={ledger:$old,sha256:$digest,ciRuns:{api:"123",client:"123"}}' \
    "$FIXTURE/live-config" > "$config"
}
# Every rejection must precede both upstream acceptance and new submissions.
reject_import() {
  rm -rf "$FIXTURE/state"
  invoke 2
  jq -e '.accepted=={} and .attempts==[]' "$FIXTURE/state/ledger.json" >/dev/null
  order api,client,demo
}
for change in '.accepted.demo=.accepted.client' 'del(.attempts[1].delivery)' \
  '.attempts[1].pins.api="wrong"' '.attempts[1].evidence.reviews[0].verdict="reject"'; do
  jq "$change" "$FIXTURE/source" > "$archive"
  configure
  reject_import
done
cp "$FIXTURE/source" "$archive"
configure
echo ' ' >> "$archive"
reject_import
cp "$FIXTURE/source" "$archive"
cp "$FIXTURE/client-75.edit" "$FIXTURE/merged-pr"
for change in '.merged=false' '.number=76' '.head.repo.full_name="fixture/other"' '.head.sha="wrong"'; do
  echo "$(cat "$FIXTURE/merged-pr") | $change" > "$FIXTURE/client-75.edit"
  reject_import
done
cp "$FIXTURE/merged-pr" "$FIXTURE/client-75.edit"
cp "$FIXTURE/client-123.ci" "$FIXTURE/green-ci"
jq '.conclusion="failure"' "$FIXTURE/green-ci" > "$FIXTURE/client-123.ci"
reject_import
cp "$FIXTURE/green-ci" "$FIXTURE/client-123.ci"
# A real descendant on main with the wrong tree must still fail.
landed=$(jq -r .stages.client.base "$config")
wrong=$(git -C "$FIXTURE/client" commit-tree "$landed^1^{tree}" -p "$landed" -m mismatch)
git -C "$FIXTURE/client" push -q origin "$wrong:refs/heads/main"
echo ".state=\"closed\" | .merged=true | .merge_commit_sha=\"$wrong\"" > "$FIXTURE/client-75.edit"
jq --arg sha "$wrong" '.stages.client.base=$sha' "$config" > "$config.new"
mv "$config.new" "$config"
reject_import
grep -q 'history or tree' "$FIXTURE/stderr"
cp "$FIXTURE/merged-pr" "$FIXTURE/client-75.edit"
configure
rm -rf "$FIXTURE/state"
expect_exit 0 "$launcher" --verify-merged "$config" "$FIXTURE/state"
order api,client,demo
invoke 0
invoke 0
order api,client,demo,demo
[[ $(wc -l < "$FIXTURE/certifications") == 4 ]]
jq -e --slurpfile old "$archive" '
  (.accepted|{api,client})==$old[0].accepted and [.attempts[].stage]==["demo"] and
  .attempts[0].pins==($old[0].accepted|map_values(.sha)) and .accepted.demo.sha==.attempts[0].delivery.headRevision
' "$FIXTURE/state/ledger.json" >/dev/null
cmp "$archive" "$FIXTURE/source"
echo 'PASS merged receipts, exact landed CI and trees, Demo-only submission and replay'
