"""Offline assertions for the #65 examples and local shape controls."""

import base64
import json
import math
from pathlib import Path
import struct


def require(condition):
    if not condition:
        raise ValueError("fixture shape or correlation mismatch")


def tokens(value):
    return type(value) is list and bool(value) and all(
        type(item) is int and item >= 0 for item in value
    )


def input_count(value):
    if type(value) is str and value:
        return 1
    if tokens(value):
        return 1
    require(type(value) is list and bool(value))
    require(all(type(item) is str and item for item in value) or all(map(tokens, value)))
    return len(value)


def ordered_vectors(request, reply):
    count = input_count(request["input"])
    dimensions = request.get("dimensions")
    if "dimensions" in request:
        require(type(dimensions) is int and dimensions > 0)

    vectors = {}
    for row in reply["data"]:
        index = row["index"]
        require(type(index) is int and 0 <= index < count and index not in vectors)
        vector = row["embedding"]
        if request.get("encoding_format", "float") == "base64":
            require(type(vector) is str)
            vector = base64.b64decode(vector, validate=True)
        else:
            require(type(vector) is list and bool(vector))
            require(all(type(item) in (float, int) and math.isfinite(item) for item in vector))
            require(dimensions is None or len(vector) == dimensions)
        vectors[index] = vector
    require(len(vectors) == count)
    return [vectors[index] for index in range(count)]


def batch_replay(manifest, results):
    requests = dict(manifest)
    require(len(requests) == len(manifest) and all(requests))
    joined = {}
    for custom_id, body in results:
        require(custom_id in requests and custom_id not in joined)
        joined[custom_id] = ordered_vectors(requests[custom_id], body)
    require(len(joined) == len(requests))
    return [(custom_id, joined[custom_id]) for custom_id, _ in manifest]


def rejects(check, *args):
    try:
        check(*args)
    except ValueError:
        return 1
    raise AssertionError(f"{check.__name__} accepted a malformed control")


def main():
    directory = Path(__file__).parent
    requests = [json.loads(line) for line in (directory / "requests.jsonl").read_text().splitlines()]
    assert [input_count(request["input"]) for request in requests] == [1, 2, 1, 2, 2, 2]
    assert all(set(request) == {"model", "input"} for request in requests[:4])
    float_request, encoded_request = requests[4:]
    float_reply = json.loads((directory / "reordered-float.json").read_text())
    encoded_reply = json.loads((directory / "reordered-base64.json").read_text())

    for reply in (float_reply, encoded_reply):
        assert [row["index"] for row in reply["data"]] == [1, 0]
        assert reply["usage"] == {"prompt_tokens": 3, "total_tokens": 3}
    floats = ordered_vectors(float_request, float_reply)
    encoded = ordered_vectors(encoded_request, encoded_reply)
    assert floats == [[1, 0], [0, 1]]
    # Decode only under the #65 fixture's explicit layout assumption.
    assert [list(struct.unpack("<2f", vector)) for vector in encoded] == floats

    manifest = [("A", float_request), ("B", encoded_request)]
    assert batch_replay(manifest, [("B", encoded_reply), ("A", float_reply)]) == [
        ("A", floats), ("B", encoded)
    ]

    rejected = sum(
        rejects(input_count, control)
        for control in ("", [], [""], [[]], ["tea", 12], [12, [34]], [-1], [1.5])
    )
    for index in (0, -1, 2, 0.5, True):
        # The second row already has index zero.
        rows = [dict(float_reply["data"][0], index=index), float_reply["data"][1]]
        rejected += rejects(ordered_vectors, float_request, dict(float_reply, data=rows))
    rejected += rejects(ordered_vectors, float_request, dict(float_reply, data=float_reply["data"][:1]))
    for dimensions in (0, -1):
        rejected += rejects(ordered_vectors, dict(float_request, dimensions=dimensions), float_reply)
    rejected += rejects(ordered_vectors, dict(float_request, dimensions=3), float_reply)
    rejected += rejects(ordered_vectors, encoded_request, float_reply)
    rejected += rejects(ordered_vectors, float_request, encoded_reply)
    invalid_encoding = [dict(encoded_reply["data"][0], embedding="!"), encoded_reply["data"][1]]
    rejected += rejects(ordered_vectors, encoded_request, dict(encoded_reply, data=invalid_encoding))
    for results in (
        [("A", float_reply), ("A", float_reply)],
        [("C", float_reply), ("B", encoded_reply)],
        [("A", float_reply)],
    ):
        rejected += rejects(batch_replay, manifest, results)

    print(f"OK: six requests, two reordered replies, Batch ID join and {rejected} rejection controls")


if __name__ == "__main__":
    main()
