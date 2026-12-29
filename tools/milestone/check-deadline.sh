# Sourced by dry-run with disposable repositories and the offline CLI doubles.
check_deadline() (
  local mode=$1 ledger run deadline held_at rc=0 timer=''
  fixture "deadline-$mode"
  # Seed a genuine, already-submitted delivery that can be observed on restart.
  jq '.pollSeconds=30' "$FIXTURE/config.json" > "$FIXTURE/config.new"
  mv "$FIXTURE/config.new" "$FIXTURE/config.json"
  touch "$FIXTURE/suspended"
  invoke 2
  rm "$FIXTURE/suspended"
  ledger=$FIXTURE/state/ledger.json
  run=$(jq -er '.attempts[0].runId' "$ledger")
  cp "$FIXTURE/requests" "$FIXTURE/requests.before"
  mkdir "$FIXTURE/bin"
  cat > "$FIXTURE/bin/zeroshot" <<'STUB'
#!/usr/bin/env bash
set -eu
if [[ $1 == status ]]; then
  echo "$2" >> "$FIXTURE/status-ids"
  if flock -n "$FIXTURE/state/lock" true; then exit 90; fi
  case $DEADLINE_CASE in
    stall) trap '' TERM; exec sleep 30 ;;
    inherited)
      sleep 30 &
      cat "$FIXTURE/$2.status"
      touch "$FIXTURE/reply-written"
      exit 0 ;;
    poll) jq '.status={phase:"running"}' "$FIXTURE/$2.status"; exit ;;
    late)
      # The CLI finishes on time. Delay only the coordinator consuming its reply.
      kill -STOP "$COORDINATOR_PID"
      echo "$COORDINATOR_PID" > "$FIXTURE/stopped"
      ;;
  esac
fi
exec "$OFFLINE_CLI" "$@"
STUB
  chmod +x "$FIXTURE/bin/zeroshot"
  export OFFLINE_CLI=$root/bin/zeroshot DEADLINE_CASE=$mode PATH=$FIXTURE/bin:$PATH
  # Model the elapsed portion of this disposable campaign before invoking resume.
  deadline=$(($(date +%s) + 3))
  if [[ $mode == expired ]]; then deadline=$(date +%s); fi
  jq --argjson d "$deadline" '.deadline=$d' "$ledger" > "$FIXTURE/before"
  cp "$FIXTURE/before" "$ledger"
  if [[ $mode == late ]]; then
    (
      while [[ ! -s $FIXTURE/stopped ]] || (( $(date +%s) < deadline )); do sleep 0.02; done
      kill -CONT "$(cat "$FIXTURE/stopped")"
    ) &
    timer=$!
    trap 'kill "$timer" 2>/dev/null || true' EXIT
  fi
  # Outer bound distinguishes the coordinator's own exit 2 from a hung fixture.
  timeout -k 1 6 bash -c 'export COORDINATOR_PID=$$; exec "$@"' _ \
    "$launcher" "$FIXTURE/config.json" "$FIXTURE/state" >"$FIXTURE/stdout" 2>"$FIXTURE/stderr" || rc=$?
  [[ $rc == 2 ]] || { cat "$FIXTURE/stderr" >&2; echo "$mode: expected hold, got $rc" >&2; exit 1; }
  grep -q 'time budget exhausted' "$FIXTURE/stderr"
  held_at=$(date +%s%3N)
  # A fresh wait should finish at the boundary, allowing for runner scheduling.
  (( held_at >= deadline * 1000 ))
  [[ $mode == expired ]] || (( held_at < deadline * 1000 + 1000 )) ||
    { echo "$mode: hold at $held_at ms for deadline $deadline s" >&2; exit 1; }
  if [[ $mode == expired ]]; then
    [[ ! -e $FIXTURE/status-ids ]]
  else
    [[ $(cat "$FIXTURE/status-ids") == "$run" ]]
  fi
  if [[ $mode == inherited ]]; then [[ -e $FIXTURE/reply-written ]]; fi
  flock -n "$FIXTURE/state/lock" true
  cmp "$FIXTURE/before" "$ledger"
  # The same expired ledger stays on hold without polling or submitting again.
  invoke 2
  grep -q 'time budget exhausted' "$FIXTURE/stderr"
  if [[ -e $FIXTURE/status-ids ]]; then [[ $(cat "$FIXTURE/status-ids") == "$run" ]]; fi
  cmp "$FIXTURE/before" "$ledger"
  cmp "$FIXTURE/requests.before" "$FIXTURE/requests"
  flock -n "$FIXTURE/state/lock" true
  echo "PASS $mode: hold $((held_at - deadline * 1000)) ms after deadline, unlocked ledger and original run on resume"
)
for deadline_case in inherited stall late poll expired; do check_deadline "$deadline_case"; done

fixture deadline-timely
touch "$FIXTURE/suspended"
invoke 2
first=$(jq -er '.attempts[0].runId' "$FIXTURE/state/ledger.json")
first_key=$(jq -er '.attempts[0].key' "$FIXTURE/state/ledger.json")
rm "$FIXTURE/suspended"
invoke 0
jq -e --arg id "$first" '.accepted.api.runId==$id' "$FIXTURE/state/ledger.json" >/dev/null
order api,client,demo
jq -se --arg k "$first_key" '[.[]|select(.key==$k)]|length==1' "$FIXTURE/requests" >/dev/null
flock -n "$FIXTURE/state/lock" true
echo 'PASS timely finished reply: resumed the recorded delivery and completed the campaign'
