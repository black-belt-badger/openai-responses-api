# Offline fixture checks

From the checkout root, set `REFERENCE` to the #127 raw capture directory
(`reference-8485dc76e807cb2a35b6aa1dee6843ae8f73286e`) and `OFFLINE` to
the coordinator's offline wrapper. Use Python 3 and the prepared scratch
`TMPDIR`. The check reads local files and uses the Python standard library.

```sh
"$OFFLINE" python3 - "$REFERENCE" <<'PY'
import csv
import hashlib
import json
from pathlib import Path
import sys

reference = Path(sys.argv[1])
inventory = Path("tools/inventory")
with (inventory / "catalog.tsv").open() as source:
    catalog = {row["source"]: row for row in csv.DictReader(source, delimiter="\t")}
pins = dict(
    (name, digest)
    for digest, name, url in csv.reader(
        (inventory / "sources.tsv").read_text().splitlines(), delimiter="\t"
    )
    if name in {"webhooks.md", "webhooks_methods_unwrap.md", "new.json", "deprecations.md"}
)
for name in ("webhooks.md", "webhooks_methods_unwrap.md", "new.json", "deprecations.md"):
    assert hashlib.sha256((reference / name).read_bytes()).hexdigest() == pins[name]

keys = ("issue", "evidence", "transport", "version", "method", "path")
event = catalog["webhooks.md"]
helper = catalog["webhooks/methods/unwrap.md"]
assert tuple(event[key] for key in keys) == ("132", "reference", "event", "v1", "-", "/webhooks.md")
assert tuple(helper[key] for key in keys) == ("132", "helper", "local", "SDK", "-", "-")
assert event["sha256"] == pins["webhooks.md"]
assert helper["sha256"] == pins["webhooks_methods_unwrap.md"]
assert "webhook" not in (reference / "deprecations.md").read_text().lower()

spec = json.loads((reference / "new.json").read_text())
post = spec["webhooks"]["batch_completed"]["post"]
schema_ref = post["requestBody"]["content"]["application/json"]["schema"]["$ref"]
assert schema_ref == "#/components/schemas/WebhookBatchCompleted"
schema = spec["components"]["schemas"]["WebhookBatchCompleted"]
assert set(schema["required"]) == {"created_at", "id", "data", "type"}
props = schema["properties"]
assert props["created_at"]["type"] == "integer"
assert props["created_at"]["format"] == "unixtime"
assert props["id"]["type"] == props["data"]["properties"]["id"]["type"] == "string"
assert props["data"]["required"] == ["id"]
assert props["object"]["const"] == "event"
assert props["type"]["const"] == "batch.completed"
print("2 inventory rows match; Batch completion schema matches")

cases = json.loads(Path("docs/coverage/webhooks/sequence.json").read_text())
by_case = {row["case"]: row for row in cases}
newer = by_case["newer arrival"]
older = by_case["older arrival"]
raw = newer["rawBody"].encode("utf-8")
headers = newer["headers"]
assert set(headers) == {"webhook-id", "webhook-timestamp", "webhook-signature"}
assert raw.endswith(b"\n")
changed = by_case["changed body"]
assert changed["rawBody"].encode("utf-8") == raw[:-1]
assert json.loads(changed["rawBody"]) == json.loads(raw)
assert changed["headers"] == headers
missing = by_case["missing header"]
assert missing["rawBody"] == newer["rawBody"]
assert missing["headers"] == {k: v for k, v in headers.items() if k != "webhook-signature"}
changed = by_case["changed header"]
assert changed["rawBody"] == newer["rawBody"]
assert changed["headers"] == headers | {"webhook-timestamp": "1798761701"}
replay = by_case["duplicate event"]
assert replay["rawBody"] == newer["rawBody"]
assert replay["headers"]["webhook-id"] != headers["webhook-id"]
assert cases.index(newer) < cases.index(older) < cases.index(replay)
assert json.loads(newer["rawBody"])["created_at"] > json.loads(older["rawBody"])["created_at"]

def outcome(row, seen, dispatched):
    if row["verification"] == "reject":
        return "verification rejected"
    assert row["verification"] == "pass"
    try:
        event = json.loads(row["rawBody"])
    except json.JSONDecodeError:
        return "invalid JSON"
    if (
        not isinstance(event, dict)
        or not isinstance(event.get("id"), str)
        or type(event.get("created_at")) is not int
        or not isinstance(event.get("type"), str)
        or not isinstance(event.get("data"), dict)
        or event.get("object", "event") != "event"
    ):
        return "invalid envelope"
    if event["type"] != "batch.completed":
        return "unknown type"
    if not isinstance(event["data"].get("id"), str):
        return "invalid envelope"
    if event["id"] in seen:
        return "duplicate"
    seen.add(event["id"])
    dispatched.append(event["data"]["id"])
    return "dispatch"

seen = set()
dispatched = []
for row in cases:
    result = outcome(row, seen, dispatched)
    assert result == row["expected"], row["case"]
    print(f'{row["case"]}: {result}')
assert dispatched == ["batch_fixture_newer", "batch_fixture_older"]
print("2 total dispatches")
PY
```

Expected output:

```text
2 inventory rows match; Batch completion schema matches
changed body: verification rejected
missing header: verification rejected
changed header: verification rejected
newer arrival: dispatch
older arrival: dispatch
duplicate event: duplicate
unknown type: unknown type
invalid envelope: invalid envelope
malformed JSON: invalid JSON
2 total dispatches
```

Also run the patch checks from the checkout root. Both succeed without output.

```sh
bash .agents/commands/check-patch.sh
git diff --check b57471ba09de77c5231462977761e579eacef78f
```

The coordinator runs the existing [CI workflow](../../../.github/workflows/ci.yml)
in a separate offline export. It covers Stack tests, inventory, fixture
checker, public API checks, generated files, milestone dry-run and profile
export. This fixture requires no candidate binary.
