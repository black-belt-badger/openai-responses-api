#!/usr/bin/env bash
set -euo pipefail
cd -- "$(dirname -- "$0")/../../.."

directory=docs/coverage/chatkit
pin=b57471ba09de77c5231462977761e579eacef78f
catalog=tools/inventory/catalog.tsv
session_rows() {
  awk -F '\t' '$1 ~ /\/chatkit\/subresources\/sessions\// ||
               $7 ~ /^\/chatkit\/sessions(\/|$)/' | LC_ALL=C sort
}

pinned=$(git show "$pin:$catalog" | session_rows)
current=$(session_rows < "$catalog")
expected=$(cat <<'ROWS'
beta/subresources/chatkit/subresources/sessions/methods/cancel.md	138	unresolved	HTTP	v1	POST	/chatkit/sessions/{}/cancel	2a8d5513615f43114b2f8cd67e56cd5bb28bde0f78d86be898852fc35a12854e
beta/subresources/chatkit/subresources/sessions/methods/create.md	138	unresolved	HTTP	v1	POST	/chatkit/sessions	a8f1c7a144988db2351a09268b5a19a5b8ea057d7a4ac97824f5f9e1d43a20e9
ROWS
)
if [[ "$pinned" != "$expected" || "$current" != "$pinned" ]]; then
  echo 'ChatKit session inventory drift. Reconcile the changed, missing or new rows before replay.' >&2
  exit 1
fi
echo 'PASS both pinned ChatKit session rows'

thread_rows() {
  awk -F '\t' '$1 ~ /\/chatkit\/subresources\/threads\// ||
               $7 ~ /^\/chatkit\/threads(\/|$)/' | LC_ALL=C sort
}

pinned=$(git show "$pin:$catalog" | thread_rows)
current=$(thread_rows < "$catalog")
expected=$(cat <<'ROWS'
beta/subresources/chatkit/subresources/threads/methods/delete.md	138	unresolved	HTTP	v1	DELETE	/chatkit/threads/{}	763ff30b0d396b1d084ba04eaedcb18c3997f243c8397c42e3a434089996fe5a
beta/subresources/chatkit/subresources/threads/methods/list.md	138	unresolved	HTTP	v1	GET	/chatkit/threads	3ee1dc9f66970e207de020aa78e97b08454b82bd3c7691637096789628271e81
beta/subresources/chatkit/subresources/threads/methods/list_items.md	138	unresolved	HTTP	v1	GET	/chatkit/threads/{}/items	636ec0e2a82f40ad9f123907db8ecc4f8dac0c46a80ba8e2731d1186e7a4c8e5
beta/subresources/chatkit/subresources/threads/methods/retrieve.md	138	unresolved	HTTP	v1	GET	/chatkit/threads/{}	d05ed0728d4106f46a669b1ddc9cf4c4ae7d63b356e0c2060ac2196cc888fe30
ROWS
)
if [[ "$pinned" != "$expected" || "$current" != "$pinned" ]]; then
  echo 'ChatKit thread inventory drift. Reconcile the changed, missing or new rows before replay.' >&2
  exit 1
fi
echo 'PASS four pinned ChatKit thread and item rows'

python3 -B "$directory/fixture_json.py" "$directory/fixtures.json"

jq -e '
  # The raw response and browser credential exist only in this process.
  def raw_session:
    .session + {client_secret: "synthetic-client-secret"};
  def record:
    {user, status, expires_at, client_secret: "[REDACTED]"};
  def legacy_gate($session; $principal; $now):
    if $session.user != $principal then "wrong_user"
    elif $session.status == "cancelled" then "cancelled"
    elif $session.status == "expired" or $now >= $session.expires_at then "expired"
    elif $session.status == "active" then "active"
    else "invalid_status"
    end;
  def replay:
    raw_session as $raw |
    legacy_gate($raw; .principal; .now) as $result |
    {result: $result, record: ($raw | record),
     history: (if $result == "active" and .history.owner == .principal
               then .history.id else null end)};
  def input_shape:
    keys == ["case", "expected", "history", "now", "principal", "session"] and
    (.session | keys == ["expires_at", "status", "user"]) and
    (.history | keys == ["id", "owner"]) and
    ([.principal, .session.user, .history.owner] | all(. == "fixture-alice" or . == "fixture-bob")) and
    .history.id == "fixture-history" and
    ([.now, .session.expires_at] | all(type == "number" and floor == .));
  def scenario($case):
    .[] | select(.case == $case);
  if type != "array" then false else
  map(.case) == ["active", "expiry-boundary", "expired", "cancelled", "wrong-user", "wrong-history-owner"] and
  (scenario("active") | replay | .result == "active" and .history == "fixture-history") and
  (scenario("expiry-boundary") |
    .session.status == "active" and .now == .session.expires_at and (replay.result == "expired")) and
  (scenario("expired") |
    .session.status == "expired" and .now < .session.expires_at and (replay.result == "expired")) and
  (scenario("cancelled") |
    .now < .session.expires_at and (replay.result == "cancelled")) and
  (scenario("wrong-user") |
    .session.status == "active" and .now < .session.expires_at and (replay.result == "wrong_user")) and
  (scenario("wrong-history-owner") | replay | .result == "active" and .history == null) and
  all(.[];
    input_shape and
    replay == .expected and
    (replay | tostring | contains("synthetic-client-secret") | not))
  end
' "$directory/fixtures.json" >/dev/null
echo 'PASS lifecycle, per-user history isolation and redacted records'

python3 -B "$directory/replay_threads.py" "$directory/thread-fixtures.json"
