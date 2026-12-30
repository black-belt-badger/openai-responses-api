#!/usr/bin/env bash
# Shared checks for installation, the launcher and qualification.
# The trusted boundary is the local ZeroShot CLI, the installed profiles, Git
# and GitHub. Never import a status file or a worker-written approval.
set -euo pipefail
IFS=$'\n\t'
die() { echo "$*" >&2; exit 1; }
hold() { echo "Incomplete: $*" >&2; exit 2; }
export GIT_NO_REPLACE_OBJECTS=1
lock_state() {
  [[ -z ${ZEROSHOT_BIN:-} ]] || die 'Use the local ZeroShot CLI without ZEROSHOT_BIN'
  mkdir -p "$1"
  state=$(realpath "$1")
  exec 9>"$state/lock"
  flock -n 9 || hold "another coordinator owns $state"
  ledger=$state/ledger.json
  mkdir -p "$state/evidence"
}
edit() { jq -e "$@" "$ledger" > "$state/new" && mv "$state/new" "$ledger"; }
# Relative seconds for GNU timeout/sleep, measured against the persisted absolute
# deadline. Keep the fractional part so a last poll cannot gain a whole second.
remaining_wait() {
  jq -er --argjson cap "${1:-null}" '
    .deadline - now | select(. > 0) | [., ($cap // .)] | min
  ' "$ledger" || hold 'time budget exhausted'
}
budget() { remaining_wait >/dev/null; }
update_attempt() {
  # Together the terminal and its evidence can exceed the size of one argument.
  edit --arg k "$key" --rawfile data /dev/stdin '(.attempts[]|select(.key==$k)) += ($data|fromjson)' <<<"$1"
  last=$(jq -ec --arg k "$key" '.attempts[]|select(.key==$k)' "$ledger")
}
file_hash() { sha256sum "$1" | cut -d' ' -f1; }
check_input() {
  local digest
  digest=$(file_hash "$state/$key.input.json")
  jq -e --arg h "$digest" '(.inputHash // $h)==$h' <<<"$last" >/dev/null ||
    hold "Changed input for $key"
}
managed_branch() {
  local hash
  hash=$(printf '%s' "$1" | sha256sum)
  printf 'zeroshot/v2-%s\n' "${hash:0:20}"
}
check_origin() {
  [[ $repository =~ ^[A-Za-z0-9._-]+/[A-Za-z0-9._-]+$ &&
     ( $origin == "https://github.com/$repository.git" || $origin == "git@github.com:$repository.git" ) &&
     $(git -C "$cwd" remote get-url --all origin) == "$origin" &&
     $(git -C "$cwd" remote get-url --push --all origin) == "$origin" ]] || die "Unexpected origin for $repository"
}
# Check the exact native success bindings at installation and again before
# submitting, including a retry whose submission receipt never arrived.
check_delivery_profile() {
  local template
  template=$(zeroshot template show software-change </dev/null 9>&-)
  jq -se --argjson template "$template" '
    def success: [..|objects|select(.kind=="succeed")];
    length==1 and (.[0] |
      .runtime.nodes.deliver.kind=="git_delivery" and
      .runtime.nodes.acceptance.kind=="agent" and .runtime.nodes.code.kind=="agent" and
      [.graph|..|objects|select(.name?=="deliver" and .kind=="verifier").worker]==["builtin.git-delivery.pr@2"] and
      (.graph|success)==($template|success) and
      [.graph|success[]|.output.fields|keys]==
        [["headRevision","links","mode","outcome","pullRequestId","repository","targetBranch","version"]])
  ' >/dev/null || die 'Install the canonical PR delivery profile'
}
check_certifier() {
  local installed graph exe
  installed=$(zeroshot profile show responses-certify-v1 9>&-)
  graph=$(jq -c '.graph' <<<"$installed" | jq -cf "$profiles/build.jq")
  exe=$(jq -er --argjson graph "$graph" '
    select(.graph==$graph and (.runtime.nodes|keys)==["contract","failure","required_tests"]) |
    .runtime.nodes | select(all(.contract,.failure; .kind=="agent" and (.sessionScope // "execution")=="execution")) |
    .required_tests | select(.kind=="script" and (.command|length)==1) | .command[0]
  ' <<<"$installed") || die 'Install the matching responses-certify-v1 profile'
  [[ $exe == /* && -x $exe ]] && cmp -s "$profiles/required-tests" "$exe" ||
    die 'Installed required-tests differs from launcher'
}
submit() {
  local receipt
  budget
  receipt=$(zeroshot run --worktree --cwd "$1" --profile "$2" --title "$3" --submission-key "$4" \
    --input "$state/$4.input.json" --detach 9>&-)
  submitted=$(jq -ser 'select(length==1)|.[0].runId|strings|select(test("^[a-zA-Z0-9_-]+$"))' <<<"$receipt") ||
    hold "No submission receipt for $4"
}
read_status() {
  local remaining rc
  remaining=$(remaining_wait) || return $?
  # Only terminate this local status query. The recorded worker runs detached.
  # A CLI child can keep stdout open after the CLI exits. Keep the EOF reader
  # inside the timed process group and preserve the CLI's exit status.
  status=$(timeout --signal=KILL "$remaining" bash -o pipefail -c \
    'zeroshot status "$1" | cat' _ "$1" 9>&-) || {
    rc=$?
    budget
    return "$rc"
  }
  jq -se --arg id "$1" '
    length==1 and (.[0] | .runId==$id and
      (.partId | type=="string" and test("\\S")) and .partId==.currentPartId)
  ' <<<"$status" >/dev/null || hold "Wrong status receipt for $1"
  # The CLI can exit on time while the coordinator receives its reply late.
  budget
}
valid_failure_terminal() {
  jq -e '.status=="failed" and .output==null and
    (.reason|type=="string" and test("\\S"))' >/dev/null
}
validate_failure() {
  jq -ec '.status | select(.phase=="finished" and .metadata.deliveryReceipt==null) |
    .terminalResult' <<<"$status" | valid_failure_terminal ||
    hold 'Incomplete or inconsistent native failure'
}
observe() {
  local phase delay
  while :; do
    read_status "$1"
    phase=$(jq -r .status.phase <<<"$status")
    case $phase in
      finished) return ;;
      running|queued|starting|finalizing)
        delay=$(remaining_wait "$pollSeconds") || return $?
        sleep "$delay" 9>&- ;;
      *) hold "$stage/$1 is $phase; inspect and resume" ;;
    esac
  done
}
check_source() {
  jq -e --arg repo "$repository" --arg base "$attemptBase" '
    .source.repository==$repo and .source.branch=="main" and .source.revision==$base
  ' <<<"$status" >/dev/null || hold "Unexpected source, target or base for $run"
}
# The v2 receipt omits the head branch. Check it independently, even when
# another branch in the same repository points to the exact same object.
# Only failure evidence can refer to a closed, unmerged PR. Delivery and
# preserved repair destinations always require an open, non-draft PR.
verify_pr() {
  local id=$1 ref=$2 revision=$3 ancestor=$4 pr
  [[ $id =~ ^[1-9][0-9]*$ && $revision =~ ^[a-f0-9]{40}$ && $ref != main ]] ||
    hold 'Invalid PR identity'
  git check-ref-format --branch "$ref" >/dev/null || hold 'Invalid PR branch'
  pr=$(gh api --hostname github.com "repos/$repository/pulls/$id" 9>&-) || hold "Cannot read PR #$id"
  jq -se --arg repo "$repository" --arg id "$id" --arg ref "$ref" --arg sha "$revision" --arg use "${5:-delivery}" '
    length==1 and (.[0] | .number==($id|tonumber) and .merged==false and
      ((.state=="open" and .draft==false) or ($use=="evidence" and .state=="closed")) and
      .html_url==("https://github.com/"+$repo+"/pull/"+$id) and
      .base.repo.full_name==$repo and .base.ref=="main" and
      .head.repo.full_name==$repo and .head.ref==$ref and .head.sha==$sha)
  ' <<<"$pr" >/dev/null || hold "PR #$id does not match $repository $ref at $revision targeting main"
  git -C "$cwd" fetch -q --no-tags origin "refs/heads/$ref" || hold "Cannot fetch PR #$id"
  [[ $(git -C "$cwd" rev-parse FETCH_HEAD) == "$revision" ]] || hold "PR #$id changed while fetching"
  git -C "$cwd" merge-base --is-ancestor "$ancestor" "$revision" || hold "Unrelated PR #$id history"
}
# Called only on a fresh status for the pinned delivery run.
read_delivery_receipt() {
  check_source
  delivery=$(jq -ec --arg repo "$repository" '
    select(.status.phase=="finished" and .status.terminalResult.status=="succeeded" and
           .status.metadata.deliveryReceipt==.status.terminalResult.output) |
    .status.metadata.deliveryReceipt |
    select(keys==["headRevision","links","mode","outcome","pullRequestId","repository","targetBranch","version"] and
      .mode=="pr" and .outcome=="ready" and .version=="v2" and .repository==$repo and .targetBranch=="main" and
      (.headRevision|test("^[0-9a-f]{40}$")) and (.pullRequestId|test("^[1-9][0-9]*$")) and
      (.links|keys-["url","commitUrl"]==[]) and .links.url==("https://github.com/"+$repo+"/pull/"+.pullRequestId) and
      ((.links|has("commitUrl")|not) or .links.commitUrl==("https://github.com/"+$repo+"/commit/"+.headRevision)))
  ' <<<"$status") || hold "$run missing native PR delivery or inconsistent terminal output"
  sha=$(jq -r .headRevision <<<"$delivery")
  prId=$(jq -r .pullRequestId <<<"$delivery")
  jq -e --slurpfile native /dev/fd/3 --arg ref "$sourceBranch" '
    .runId==$native[0].runId and (.terminal==null or .terminal==$native[0].status.terminalResult) and
    (.delivery==null or .delivery==$native[0].status.metadata.deliveryReceipt) and
    (.sourceBranch==null or .sourceBranch==$ref)
  ' 3<<<"$status" <<<"$last" >/dev/null || hold "Delivery changed for $run"
}
admit_delivery() {
  read_delivery_receipt
  verify_pr "$prId" "$sourceBranch" "$sha" "$attemptBase"
}
# After admission, commit the pair together. A legacy launcher could have
# saved the matching terminal alone. Never rewrite fields already checked.
record_delivery() {
  local missing
  missing=$(jq -c --slurpfile saved /dev/fd/3 --arg ref "$sourceBranch" '
    .status | {terminal:.terminalResult,delivery:.metadata.deliveryReceipt,sourceBranch:$ref}
    | with_entries(select($saved[0][.key]==null))
  ' 3<<<"$last" <<<"$status")
  if [[ $missing != '{}' ]]; then update_attempt "$missing"; fi
}
# Use a private, persistent seed at the fetched commit. The host wrapper makes
# its own managed worktree from this HEAD. Leave the issue branch untouched.
candidate_checkout() {
  local seed
  candidate=$state/$key.candidate
  if [[ ! -e $candidate ]]; then
    seed=$(mktemp -d "$state/.seed.XXXXXXXX")
    git init -q -b candidate "$seed"
    git -C "$seed" remote add origin "$origin"
    git -C "$seed" fetch -q --no-tags "$cwd" "$sha"
    git -C "$seed" checkout -q -b review "$sha"
    mv -T "$seed" "$candidate"
  fi
  [[ $(git -C "$candidate" rev-parse HEAD) == "$sha" && -z $(git -C "$candidate" status --porcelain) ]] ||
    hold "Changed certification checkout for $run"
}
# Older launchers could save an invalid terminal before validating it. Neither
# a decision nor either copy of the receipt may be superseded on recovery.
require_pending_certification() {
  local destination=$state/evidence/$run.json
  [[ ! -e $destination && ! -L $destination ]] &&
    jq -e --arg k "$key" --arg r "$run" --arg c "$cert" '
      . as $ledger |
      [.attempts[] | select(.key==$k)] | select(length==1) | first |
      .runId==$r and .certification.runId==$c and .evidence==null and .disposition==null and
      (if $ledger.qualification==null then .open==true and $ledger.accepted[.stage]==null
       else $ledger.qualification.runId==$r and ($ledger|has("qualified")|not) end)' "$ledger" >/dev/null ||
    hold "Certification changed for $run/$cert"
}
certify() {
  local certKey=$key-certify input=$state/$key-certify.input.json digest malformedFailure=false
  cert=$(jq -r '.certification.runId // empty' <<<"$last")
  if [[ $(jq -r .certification.terminal.status <<<"$last") == failed ]]; then
    [[ -n $cert ]] || hold 'Missing run ID for recorded certification failure'
    if jq -c .certification.terminal <<<"$last" | valid_failure_terminal; then
      hold "Recorded certification failure for $cert"
    fi
    # Keep the prior terminal for export_certification. On either result,
    # check for intervening evidence after observing this same run.
    malformedFailure=true
  fi
  if [[ -z $cert ]]; then
    check_input
    check_certifier
    candidate_checkout
    if [[ $(jq '.certification==null' <<<"$last") == true ]]; then
      jq --arg id "$run" --arg stage "$stage" --arg sha "$sha" --arg pins "$originalPins" '{
        task,deliveryRunId:$id,stage:$stage,headRevision:$sha,pinsJson:$pins,
        contractBrief:"Verify public API, wire contracts, compatibility and pin handoff for this stage.",
        failureBrief:"Exercise adverse inputs and failure recovery specific to this stage. Reproduce and report boundary defects."
      }' "$state/$key.input.json" > "$input"
      update_attempt "$(jq -n --arg key "$certKey" --arg title "$title (certification)" --arg hash "$(file_hash "$input")" \
        '{certification:{key:$key,title:$title,inputHash:$hash}}')"
    fi
    digest=$(file_hash "$input")
    jq -e --arg hash "$digest" --arg k "$certKey" '.certification|.inputHash==$hash and .key==$k' <<<"$last" >/dev/null ||
      hold 'Changed certification intent'
    submit "$candidate" responses-certify-v1 "$(jq -r .certification.title <<<"$last")" "$certKey"
    cert=$submitted
    update_attempt "$(jq -c --arg id "$cert" '{certification:(.certification+{runId:$id})}' <<<"$last")"
  fi
  [[ $cert != "$run" ]] || hold 'Delivery and certification require distinct runs'
  observe "$cert"
  # A valid failure can replace only an invalid legacy failure, never an
  # existing certification result or a receipt published before a crash.
  if [[ $(jq -r .status.terminalResult.status <<<"$status") == failed ]]; then
    validate_failure
    require_pending_certification
    "$malformedFailure" || jq -e '.certification.terminal==null' <<<"$last" >/dev/null ||
      hold "Certification changed for $run/$cert"
    update_attempt "$(jq -c --slurpfile native /dev/fd/3 \
      '{certification:(.certification+{terminal:$native[0].status.terminalResult})}' 3<<<"$status" <<<"$last")"
    hold "Recorded certification failure for $cert"
  fi
  export_certification record
}
export_certification() {
  local mode=${1:-verify} terminal prior recorded
  local args=("$state/evidence" "$run" "$cert" "$stage" "$sha" "$originalPins")
  terminal=$(jq -c .status.terminalResult <<<"$status")
  prior=$(jq -c .certification.terminal <<<"$last")
  # Check the ledger even when the evidence file needs to be recreated.
  recorded=$(jq -c .evidence <<<"$last")
  if [[ $prior != null ]] && ! jq -e --slurpfile t /dev/fd/3 '.==$t[0]' 3<<<"$terminal" <<<"$prior" >/dev/null; then
    [[ $mode == record ]] || hold "Certification changed for $run/$cert"
    require_pending_certification
  elif [[ $prior != null ]]; then
    # Keep the field order from the original certification on a matching replay.
    terminal=$prior
  fi
  # Commit both records before publishing even the first receipt. If the
  # export is interrupted, replay can check the result against the ledger.
  if [[ $mode == record && ( $recorded == null || $prior == null ) ]]; then
    evidence=$("$profiles/export-receipt" --check @/dev/fd/3 "${args[@]}" @/dev/fd/4 \
      3<<<"$prior" 4<<<"$recorded" <<<"$status") ||
      hold "Missing or inconsistent native certification for $run/$cert"
    if [[ $recorded == null ]]; then recorded=$evidence; fi
    update_attempt "$(jq -c --slurpfile t /dev/fd/3 --slurpfile e /dev/fd/4 \
      '{certification:(.certification+{terminal:$t[0]}),evidence:$e[0]}' 3<<<"$terminal" 4<<<"$recorded" <<<"$last")"
  fi
  evidence=$("$profiles/export-receipt" "${args[@]}" @/dev/fd/4 4<<<"$recorded" <<<"$status") ||
    hold "Missing or inconsistent native certification for $run/$cert"
}
passed() { jq -e 'all(.tests[],.reviews[]; .verdict=="pass")' <<<"$evidence" >/dev/null; }
