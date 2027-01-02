"""Offline check of the Batch Embeddings fixture profile."""
import base64
from copy import deepcopy
from dataclasses import dataclass
import hashlib
import json
import math
from pathlib import Path
import re
import sys

HERE = Path(__file__).resolve().parent
EMBEDDINGS = HERE.parent / "embeddings"
ENDPOINT = "/v1/embeddings"
MODEL = "text-embedding-3-small"
LIMIT = 50_000


class Invalid(ValueError):
    pass


def require(condition, reason):
    if not condition:
        raise Invalid(reason)


def reject_constant(value):
    raise Invalid(f"invalid JSON number: {value}")


def unique_object(pairs):
    result = {}
    for key, value in pairs:
        require(key not in result, "duplicate JSON key")
        result[key] = value
    return result


def decode(raw):
    try:
        return json.loads(raw, object_pairs_hook=unique_object, parse_constant=reject_constant)
    except (ValueError, UnicodeError) as exc:
        raise Invalid(str(exc)) from exc


def rows(raw):
    lines = raw.removesuffix(b"\n").split(b"\n") if raw else []
    for line in lines:
        require(bool(line.strip()), "blank JSONL line")
        try:
            decoded = line.decode("utf-8")
        except UnicodeDecodeError as exc:
            raise Invalid("JSONL requires UTF-8") from exc
        require(not decoded.startswith("\ufeff"), "JSONL forbids a BOM")
        row = decode(decoded)
        require(isinstance(row, dict), "JSONL row must be an object")
        yield row


def nonblank(value):
    return isinstance(value, str) and bool(value.strip())


def integer(value, minimum=0):
    return type(value) is int and value >= minimum


def input_count(value):
    if isinstance(value, str):
        require(bool(value), "empty text input")
        return 1
    require(isinstance(value, list) and 1 <= len(value) <= 2048, "input array size")
    if all(isinstance(item, str) and item for item in value):
        return len(value)
    if all(integer(item) for item in value):
        return 1
    require(all(isinstance(item, list) and item and all(map(integer, item))
                for item in value), "input shape or token ID")
    require(all(len(item) <= 8192 for item in value), "tokens per input")
    require(sum(map(len, value)) <= 300_000, "tokens per request")
    return len(value)


@dataclass(frozen=True)
class Expected:
    model: str
    count: int
    dimensions: int | None
    encoding: str


def manifest(raw):
    require(len(raw) <= 200_000_000, "input file bytes")
    pending = {}
    total = 0
    for line, row in enumerate(rows(raw), 1):
        require(line <= LIMIT, "request count")
        key = row.get("custom_id")
        require(nonblank(key) and key not in pending, "input custom_id")
        require(row.get("method") == "POST" and row.get("url") == ENDPOINT, "input target")
        body = row.get("body")
        require(isinstance(body, dict) and body.get("model") == MODEL, "input model")
        require("stream" not in body, "streaming field")
        dimensions = body.get("dimensions")
        require("dimensions" not in body or integer(dimensions, 1), "dimensions")
        encoding = body.get("encoding_format", "float")
        require(encoding in ("float", "base64"), "request encoding")
        count = input_count(body.get("input"))
        total += count
        require(total <= LIMIT, f"embedding input limit at line {line}")
        pending[key] = Expected(MODEL, count, dimensions, encoding)
    require(bool(pending), "empty input file")
    return pending, total


def finite_number(value):
    if type(value) not in (int, float):
        return False
    try:
        return math.isfinite(value)
    except OverflowError:
        return False


def vector(expected, value):
    if expected.encoding == "float":
        # The fixture profile has a known model default when dimensions are omitted.
        require(isinstance(value, list) and len(value) == (expected.dimensions or 1536)
                and all(map(finite_number, value)), "invalid float vector")
        return value
    require(nonblank(value), "invalid base64 vector")
    try:
        opaque = base64.b64decode(value, validate=True)
    except ValueError as exc:
        raise Invalid("invalid base64 vector") from exc
    require(base64.b64encode(opaque).decode("ascii") == value, "invalid base64 vector")
    return opaque


def embeddings(expected, body):
    require(isinstance(body, dict) and body.get("object") == "list"
            and body.get("model") == expected.model and "error" not in body, "reply body")
    data = body.get("data")
    require(isinstance(data, list) and len(data) == expected.count, "reply count")
    indexed = {}
    for item in data:
        require(isinstance(item, dict) and item.get("object") == "embedding", "embedding item")
        index = item.get("index")
        require(integer(index) and index < expected.count and index not in indexed, "embedding index")
        indexed[index] = vector(expected, item.get("embedding"))
    usage = body.get("usage")
    require(isinstance(usage, dict), "reply usage")
    prompt, total = usage.get("prompt_tokens"), usage.get("total_tokens")
    require(integer(prompt) and integer(total) and prompt == total, "reply usage")
    return dict(status="success", vectors=[indexed[i] for i in range(expected.count)],
                usage=[prompt, total])


@dataclass(frozen=True)
class File:
    id: str
    raw: bytes


def correlate(job, job_id, input_file, output_file, error_file):
    require(isinstance(job, dict) and nonblank(job_id) and job.get("id") == job_id
            and job.get("object") == "batch" and job.get("endpoint") == ENDPOINT
            and job.get("model", MODEL) == MODEL and job.get("completion_window") == "24h",
            "job binding")
    status = job.get("status")
    require(status in ("completed", "expired", "cancelled"), "terminal status")
    require(input_file is not None and nonblank(input_file.id), "input file binding")
    files = (input_file, output_file, error_file)
    names = ("input_file_id", "output_file_id", "error_file_id")
    ids = []
    for name, file in zip(names, files):
        require(name in job and job[name] == (None if file is None else file.id), "file binding")
        if file is not None:
            require(nonblank(file.id) and file.id not in ids, "file binding")
            ids.append(file.id)
    pending, _ = manifest(input_file.raw)
    found = {}
    row_ids = set()
    succeeded = failed = 0
    for is_output, file in ((True, output_file), (False, error_file)):
        if file is None:
            continue
        for row in rows(file.raw):
            key, row_id = row.get("custom_id"), row.get("id")
            require(nonblank(key) and key in pending and key not in found, "result custom_id")
            require(nonblank(row_id) and row_id not in row_ids, "result id")
            row_ids.add(row_id)
            require("response" in row and "error" in row, "missing envelope field")
            response, error = row["response"], row["error"]
            require((response is None) != (error is None), "contradictory envelope")
            if response is None:
                require(not is_output and isinstance(error, dict) and nonblank(error.get("code"))
                        and nonblank(error.get("message")), "line error envelope")
                found[key] = dict(status="line_error", code=error["code"])
                failed += 1
                continue
            require(isinstance(response, dict) and nonblank(response.get("request_id"))
                    and "body" in response, "HTTP response envelope")
            code = response.get("status_code")
            require(integer(code, 100) and code <= 599, "HTTP status")
            require(is_output == (200 <= code < 300), "wrong result file")
            if not is_output:
                require(isinstance(response["body"], dict), "HTTP error body")
                found[key] = dict(status="http_error", status_code=code)
                failed += 1
                continue
            succeeded += 1
            try:
                found[key] = embeddings(pending[key], response["body"])
            except Invalid as exc:
                found[key] = dict(status="invalid", reason=str(exc))

    missing = len(pending) - len(found)
    require(status != "completed" or not missing, "missing completed result")
    counts = job.get("request_counts")
    require(isinstance(counts, dict) and all(integer(counts.get(k)) and counts[k] == v
            for k, v in (("total", len(pending)), ("completed", succeeded), ("failed", failed))),
            "job request counts")
    results = [dict(custom_id=key, **found.get(key, dict(status="missing"))) for key in pending]
    return dict(job_status=status, full_coverage=all(row["status"] == "success" for row in results),
                rows=results)


def jsonl(*records):
    return "".join(json.dumps(record) + "\n" for record in records).encode()


def replay(partial=False):
    prefix = "partial-" if partial else ""
    name = "partial" if partial else "complete"
    return [
        decode((HERE / f"{prefix}job.json").read_bytes()),
        f"batch_{name}",
        File(f"file_{name}_input", (HERE / f"{prefix}input.jsonl").read_bytes()),
        File("file_shared_output", (HERE / "output.jsonl").read_bytes()),
        File("file_partial_error", (HERE / "partial-error.jsonl").read_bytes()) if partial else None,
    ]


def serialized(result):
    # Hex is just a printable representation of the opaque decoded bytes.
    return json.loads(json.dumps(result, default=lambda opaque: opaque.hex()))


def check():
    count = 0

    def rejects(reason, action, *args):
        nonlocal count
        try:
            action(*args)
        except Invalid as exc:
            require(reason in str(exc), f"expected {reason!r}, got {exc}")
            count += 1
        else:
            raise Invalid(f"accepted invalid case: {reason}")

    expected = decode((HERE / "expected.json").read_bytes())
    complete = replay()
    partial = replay(True)
    input_rows = list(rows(complete[2].raw))
    output_rows = list(rows(complete[3].raw))
    bodies = list(rows((EMBEDDINGS / "requests.jsonl").read_bytes()))
    require([input_count(body["input"]) for body in bodies] == expected["input_counts"],
            "six input counts")
    require([r["body"] for r in input_rows] == bodies[4:6], "request fixture provenance")
    for row, encoding in zip(output_rows, ("base64", "float"), strict=True):
        reply = decode((EMBEDDINGS / f"reordered-{encoding}.json").read_bytes())
        require(row["response"]["body"] == reply and [i["index"] for i in reply["data"]] == [1, 0],
                "reordered reply fixture provenance")
    require([r["custom_id"] for r in output_rows] == ["B", "A"], "output ordering fixture")
    require(serialized(correlate(*complete)) == expected["complete"], "complete replay")
    require(serialized(correlate(*partial)) == expected["expired"], "expired replay")
    cancelled_job = dict(partial[0], status="cancelled")
    require(serialized(correlate(cancelled_job, *partial[1:]))
            == dict(expected["expired"], job_status="cancelled"), "cancelled replay")

    renamed = {"A": "z-first", "B": "a-second"}

    def renamed_file(file):
        return File(file.id, jsonl(*(dict(row, custom_id=renamed[row["custom_id"]])
                                    for row in rows(file.raw))))

    result = correlate(*complete[:2], renamed_file(complete[2]), renamed_file(complete[3]), None)
    require(serialized(result) == dict(expected["complete"], rows=[
        dict(row, custom_id=renamed[row["custom_id"]]) for row in expected["complete"]["rows"]
    ]), "manifest order differs from lexical order")

    for field, value, reason in [
        ("custom_id", " ", "input custom_id"), ("custom_id", "A", "input custom_id"),
        ("method", "GET", "input target"), ("url", "/v1/responses", "input target"),
        ("url", "/v1/videos", "input target"), ("body", [], "input model"),
    ]:
        rejects(reason, manifest, jsonl(input_rows[0], dict(input_rows[1], **{field: value})))
    for field, value, reason in [
        ("model", "text-embedding-3-large", "input model"), ("stream", False, "streaming field"),
        ("dimensions", True, "dimensions"), ("dimensions", 0, "dimensions"),
        ("dimensions", 2.0, "dimensions"), ("dimensions", None, "dimensions"),
        ("encoding_format", "hex", "request encoding"),
    ]:
        second = dict(input_rows[1], body=dict(bodies[5], **{field: value}))
        rejects(reason, manifest, jsonl(input_rows[0], second))
    for value, reason in [
        ("", "empty text input"), ([], "input array size"), ([[]], "input shape"),
        (["tea", [1]], "input shape"), ([True], "input shape"), ([-1], "input shape"),
        ([1.5], "input shape"), (["tea", ""], "input shape"),
        ([0] * 2049, "input array size"), ([[0] * 8193], "tokens per input"),
        ([[0] * 8192] * 37, "tokens per request"),
    ]:
        rejects(reason, input_count, value)
    require(input_count([0] * 2048) == 1 and input_count([[0] * 8192]) == 1
            and input_count([[0] * 8192] * 36 + [[0] * 5088]) == 37, "token boundary")

    def boundary(last):
        sizes = [2048] * 24 + [last]
        return jsonl(*(dict(input_rows[0], custom_id=str(i),
                            body=dict(bodies[4], input=["x"] * size))
                       for i, size in enumerate(sizes, 1)))

    pending, total = manifest(boundary(848))
    require((len(pending), total) == (25, LIMIT), "25 requests, 50000 inputs")
    rejects("embedding input limit at line 25", manifest, boundary(849))
    single = dict(input_rows[0], body=bodies[0])
    singles = jsonl(*(dict(single, custom_id=str(i)) for i in range(LIMIT + 1)))
    rejects("request count", manifest, singles)
    require(manifest(jsonl(single))[0]["A"].encoding == "float", "default float encoding")
    require(vector(Expected(MODEL, 1, 2, "base64"), "eA==") == b"x", "opaque layout")

    for raw, reason in [(b"", "empty input file"), (b"\n", "blank JSONL line"),
                        (b"[]\n", "must be an object"), (b"{\n", "Expecting"),
                        (b'{"url":0,"url":1}\n', "duplicate JSON key"),
                        (b'{"body":NaN}\n', "invalid JSON number")]:
        rejects(reason, manifest, raw)

    def with_output(*records):
        return [*complete[:3], File(complete[3].id, jsonl(*records)), None]

    b, a = output_rows
    for field, value, reason in [
        ("custom_id", "", "result custom_id"), ("custom_id", "X", "result custom_id"),
        ("custom_id", "B", "result custom_id"), ("id", b["id"], "result id"),
        ("id", None, "result id"), ("response", None, "contradictory envelope"),
        ("error", {}, "contradictory envelope"),
    ]:
        rejects(reason, correlate, *with_output(b, dict(a, **{field: value})))
    for field in ("error", "response"):
        rejects("missing envelope field", correlate,
                *with_output(b, {k: v for k, v in a.items() if k != field}))
    rejects("missing completed result", correlate, *with_output(b))
    for field, value, reason in [
        ("status_code", True, "HTTP status"), ("status_code", 200.0, "HTTP status"),
        ("status_code", 600, "HTTP status"), ("status_code", 400, "wrong result file"),
        ("request_id", " ", "HTTP response envelope"),
    ]:
        changed = dict(a, response=dict(a["response"], **{field: value}))
        rejects(reason, correlate, *with_output(b, changed))
    for field, value, reason in [
        ("id", "batch_other", "job binding"), ("endpoint", "/v1/responses", "job binding"),
        ("model", "other", "job binding"), ("status", "in_progress", "terminal status"),
        ("completion_window", "12h", "job binding"), ("input_file_id", "file_other", "file binding"),
        ("output_file_id", None, "file binding"), ("error_file_id", "file_other", "file binding"),
        ("request_counts", dict(total=2, completed=2, failed=False), "job request counts"),
        ("request_counts", dict(total=3, completed=2, failed=0), "job request counts"),
    ]:
        rejects(reason, correlate, dict(complete[0], **{field: value}), *complete[1:])
    rejects("input file binding", correlate, dict(complete[0], input_file_id=None),
            complete[1], None, *complete[3:])
    for raw, reason in [
        (b"\n".join(line.decode("utf-8").encode("utf-16le")
                    for line in complete[3].raw.splitlines()) + b"\n", "Expecting"),
        (b"\xef\xbb\xbf" + complete[3].raw, "JSONL forbids a BOM"),
        (b"\xff" + complete[3].raw, "JSONL requires UTF-8"),
    ]:
        rejects(reason, correlate, *complete[:3], File(complete[3].id, raw), None)
    errors = list(rows(partial[4].raw))
    for change, reason in [
        ({"custom_id": "A"}, "result custom_id"), ({"custom_id": "C"}, "result custom_id"),
        ({"custom_id": "unknown"}, "result custom_id"), ({"custom_id": " "}, "result custom_id"),
        ({"id": a["id"]}, "result id"), ({"error": {}}, "line error envelope"),
        ({"response": a["response"], "error": None}, "wrong result file"),
    ]:
        error_file = File(partial[4].id, jsonl(errors[0], dict(errors[1], **change)))
        rejects(reason, correlate, *partial[:4], error_file)
    bad_http = dict(errors[0], response=dict(errors[0]["response"], body=None))
    rejects("HTTP error body", correlate, *partial[:4],
            File(partial[4].id, jsonl(bad_http, errors[1])))
    rejects("blank JSONL line", correlate, *complete[:3],
            File(complete[3].id, complete[3].raw + b"\n"), None)

    def invalid_row(key, reason, *args):
        nonlocal count
        result = serialized(correlate(*args))
        valid, invalid = (1, 0) if key == "A" else (0, 1)
        require(not result["full_coverage"] and result["rows"][valid] == expected["complete"]["rows"][valid]
                and result["rows"][invalid] == dict(custom_id=key, status="invalid", reason=reason),
                f"row {key} must fail atomically with {reason}")
        count += 1

    for value in (None, -1, 0.5, True, 2, 0):
        changed = deepcopy(a)
        item = changed["response"]["body"]["data"][0]
        if value is None:
            del item["index"]
        else:
            item["index"] = value
        invalid_row("A", "embedding index", *with_output(b, changed))
    for value in ([1], [1, False], ["1", 0], [10**400, 0], "AACAPwAAAAA="):
        changed = deepcopy(a)
        changed["response"]["body"]["data"][0]["embedding"] = value
        invalid_row("A", "invalid float vector", *with_output(b, changed))
    raw = complete[3].raw.replace(b'"embedding":[0,1]', b'"embedding":[1e999,1]')
    invalid_row("A", "invalid float vector", *complete[:3], File(complete[3].id, raw), None)
    for value in ("!bad", "", "Zh==", [1, 0]):
        changed = deepcopy(b)
        changed["response"]["body"]["data"][0]["embedding"] = value
        invalid_row("B", "invalid base64 vector", *with_output(changed, a))
    for field, value, reason in [
        ("model", "different", "reply body"), ("object", "embedding", "reply body"),
        ("error", {}, "reply body"), ("data", [], "reply count"),
        ("usage", None, "reply usage"), ("usage", {"prompt_tokens": 3}, "reply usage"),
        ("usage", {"prompt_tokens": 3, "total_tokens": 4}, "reply usage"),
        ("usage", {"prompt_tokens": True, "total_tokens": 1}, "reply usage"),
        ("usage", {"prompt_tokens": 3.0, "total_tokens": 3}, "reply usage"),
        ("usage", {"prompt_tokens": -1, "total_tokens": -1}, "reply usage"),
    ]:
        response = dict(a["response"], body=dict(a["response"]["body"], **{field: value}))
        invalid_row("A", reason, *with_output(b, dict(a, response=response)))
    return count


def compare_sources(bundle):
    inventory = HERE.parents[2] / "tools" / "inventory"
    catalog = [line for line in (inventory / "catalog.tsv").read_bytes().splitlines(keepends=True)
               if line.startswith((b"batches/", b"embeddings/", b"completions/methods/create.md\t"))]
    batch_and_embeddings = b"".join(line for line in catalog if not line.startswith(b"completions/"))
    require(hashlib.sha256(batch_and_embeddings).hexdigest()
            == "72e7bbe8057f4e9b9c2d66d385ed44585955ccedbe5cd9d75d1c68741fae41c2", "catalog row drift")
    legacy = [line.decode().split("\t")[1:7] for line in catalog if line.startswith(b"completions/")]
    require(legacy == [["57", "migration", "HTTP", "v1", "POST", "/completions"]],
            "legacy classification drift")
    pins = {name: digest for digest, name, _ in
            (line.split("\t") for line in (inventory / "sources.tsv").read_text().splitlines())}
    sources = {}
    for name in ("new.json", "full.txt", "deprecations.md"):
        raw = (bundle / name).read_bytes()
        require(hashlib.sha256(raw).hexdigest() == pins.get(name), f"source hash drift: {name}")
        sources[name] = raw

    schema = decode(sources["new.json"])
    relevant = {path: operations for path, operations in schema["paths"].items()
                if path.split("/")[1] in ("batches", "embeddings")}
    ids = {("POST", "/batches"): "createBatch", ("GET", "/batches"): "listBatches",
           ("GET", "/batches/{}"): "retrieveBatch", ("POST", "/batches/{}/cancel"): "cancelBatch",
           ("POST", "/embeddings"): "createEmbedding"}

    def normalized(method, path):
        return method.upper(), re.sub(r"{[^{}]+}", "{}", path)

    require({normalized(method, path): operation.get("operationId")
             for path, operations in relevant.items() for method, operation in operations.items()}
            == ids, "OpenAPI operation drift")
    require({tuple(line.decode().split("\t")[5:7])
             for line in batch_and_embeddings.splitlines()} == ids.keys(), "catalog operation drift")

    full = sources["full.txt"].decode()
    routes = {normalized(method, path) for method, path in
              re.findall(r"^\*\*(get|post|put|patch|delete|head|options|trace)\*\* "
                         r"`(/(?:batches|embeddings)(?:/[^`\n]*)?)`$", full, re.M)}
    require(routes == ids.keys(), "reference operation drift")
    endpoint = schema["components"]["schemas"]["CreateBatchRequest"]["properties"]["endpoint"]
    guide_targets = {"/v1/responses", "/v1/chat/completions", ENDPOINT, "/v1/completions",
                     "/v1/moderations", "/v1/images/generations", "/v1/images/edits"}
    guide_line = next((line for line in full.splitlines()
                       if "The endpoint to be used for all requests in the batch." in line), "")
    require(set(re.findall(r"`(/v1/[^`]+)`", guide_line)) == guide_targets, "reference target drift")
    deprecations = sources["deprecations.md"].decode()
    require(set(endpoint["enum"]) == guide_targets | {"/v1/videos"}
            and set(endpoint["x-openai-enum-deprecations"]) == {"/v1/videos"}
            and re.search(r"^\|.*Sep 24, 2026.*Videos API", deprecations, re.M),
            "target or retirement drift")
    print("OK: three source hashes, five operation rows, seven guide targets, Videos retired")


if __name__ == "__main__":
    if len(sys.argv) > 2:
        sys.exit("Usage: check-fixtures.py [REFERENCE_BUNDLE]")
    try:
        if len(sys.argv) == 2:
            compare_sources(Path(sys.argv[1]))
        count = check()
    except (ValueError, OSError) as exc:
        sys.exit(f"FAIL: {exc}")
    print(f"OK: A/B and nonlexical joins, expired/cancelled partials, "
          f"six input counts, 50000 inputs in 25 requests, {count} rejection controls")
