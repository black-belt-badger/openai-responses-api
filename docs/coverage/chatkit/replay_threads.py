"""Replay a synthetic export without making requests or executing item content."""

import sys
from copy import deepcopy

from fixture_json import FractionalNumber, load_fixture


class ReplayError(ValueError):
    pass


def require(condition, reason):
    if not condition:
        raise ReplayError(reason)


def record_id(record):
    identifier = record["id"]
    require(isinstance(identifier, str) and bool(identifier), "invalid record ID")
    return identifier


def comparable_json(value):
    if isinstance(value, dict):
        return {key: comparable_json(item) for key, item in value.items()}
    if isinstance(value, list):
        return [comparable_json(item) for item in value]
    return type(value), value


def replay_pages(pages, validate):
    """Walk forward through a fixed capture and retain its order across ties."""
    require(bool(pages), "missing page")
    records, cursors, seen = [], [], set()
    for index, page in enumerate(pages):
        data = page["data"]
        require(isinstance(data, list), "invalid page data")
        ids = [record_id(record) for record in data]
        cursor = cursors[-1] if cursors else None
        require(page["after"] == cursor, "cursor mismatch")
        require(page["object"] == "list", "invalid list object")
        require(page["has_more"] is (index + 1 < len(pages)), "incomplete page chain")
        require(data or not page["has_more"], "empty continuation")
        require(page["first_id"] == (ids[0] if ids else None)
                and page["last_id"] == (ids[-1] if ids else None),
                "boundary mismatch")
        for record, identifier in zip(data, ids):
            validate(record)
            require(type(record["created_at"]) is int, "invalid timestamp")
            require(identifier not in seen, "repeated record")
            require(not records or records[-1]["created_at"] <= record["created_at"],
                    "out of order")
            seen.add(identifier)
            records.append(record)
        cursors.append(page["last_id"] if page["has_more"] else None)
    return records, cursors


def replay(export, principal):
    require(principal in ("fixture-alice", "fixture-bob"), "missing principal")

    def own(thread):
        require(thread["user"] == principal, "owner mismatch")
        require(thread["object"] == "chatkit.thread", "invalid thread object")

    live, thread_cursors = replay_pages(export["thread_pages"], own)
    live_by_id = {thread["id"]: thread for thread in live}
    active, archived = {}, {}
    for capture in export["captures"]:
        thread = capture["thread"]
        own(thread)
        thread_id = record_id(thread)
        require(thread_id == capture["requested_thread"], "thread mismatch")
        require(thread_id not in active and thread_id not in archived, "duplicate capture")
        deletion = capture["deletion"]
        if deletion is None:
            require(comparable_json(live_by_id.get(thread_id)) == comparable_json(thread), "unlisted live thread")
        else:
            require(deletion == {"id": thread_id, "object": "chatkit.thread.deleted",
                                 "deleted": True} and deletion["deleted"] is True,
                    "invalid deletion evidence")
            require(thread_id not in live_by_id, "deleted thread still live")

        def belongs(item):
            require(item["thread_id"] == thread_id, "item thread mismatch")
            require(item["object"] == "chatkit.thread_item", "invalid item object")

        items, cursors = replay_pages(capture["pages"], belongs)
        history = {"thread": thread, "items": items, "next_after": cursors}
        if deletion is None:
            active[thread_id] = history
        else:
            archived[thread_id] = {**history, "deletion": deletion}

    require(active.keys() == live_by_id.keys(), "missing live capture")
    return {"thread_order": list(live_by_id), "thread_next_after": thread_cursors,
            "active": active, "archived": archived}


def check(fixture):
    export = fixture["export"]
    principal = "fixture-alice"  # Stands in for a server-authenticated identity.
    result = replay(export, principal)
    expected = comparable_json(fixture["expected"])
    require(comparable_json(result) == expected
            and comparable_json(replay(deepcopy(export), principal)) == expected,
            "replay differs from expected history")
    altered = deepcopy(export)
    nested = altered["captures"][0]["pages"][1]["data"][0]["payload"]["nested"]
    nested[2] = 0
    require(comparable_json(replay(altered, principal)) != expected,
            "opaque JSON boolean was confused with a number")
    nested[2] = False
    nested[3] = FractionalNumber("9007199254740993.0")
    require(comparable_json(replay(altered, principal)) != expected,
            "opaque JSON number lost precision")
    nested[3] = FractionalNumber("9007199254740992.0")
    nested[4] = FractionalNumber("1e401")
    require(comparable_json(replay(altered, principal)) != expected,
            "opaque JSON exponent was lost")
    print("PASS stable ordered replay, opaque items and archived deletion history")

    def rejects(reason, edit, user=principal):
        altered = deepcopy(export)
        edit(altered)
        try:
            replay(altered, user)
        except ReplayError as error:
            require(str(error) == reason, "unexpected rejection")
        else:
            raise ReplayError("negative control accepted")
        print(f"PASS rejected {reason}")

    rejects("missing principal", lambda _: None, None)
    rejects("owner mismatch", lambda _: None, "fixture-bob")
    rejects("owner mismatch", lambda x: x["thread_pages"][1]["data"][0].update(user="fixture-bob"))
    rejects("owner mismatch", lambda x: x["captures"][0]["thread"].update(user="fixture-bob"))
    rejects("owner mismatch", lambda x: x["captures"][-1]["thread"].update(user="fixture-bob"))
    rejects("thread mismatch", lambda x: x["captures"][0].update(requested_thread="fixture-foreign"))
    rejects("item thread mismatch",
            lambda x: x["captures"][0]["pages"][1]["data"][0].update(thread_id="fixture-foreign"))
    rejects("cursor mismatch", lambda x: x["thread_pages"][1].update(after=None))
    rejects("boundary mismatch", lambda x: x["thread_pages"][0].update(last_id="fixture-foreign"))
    rejects("incomplete page chain", lambda x: x["captures"][0]["pages"].pop())
    rejects("out of order",
            lambda x: x["captures"][0]["pages"][1]["data"][0].update(created_at=0))

    def repeat_boundary(x):
        first, second = x["captures"][0]["pages"]
        second["data"].insert(0, first["data"][-1])
        second["first_id"] = first["last_id"]

    rejects("repeated record", repeat_boundary)

    def null_continuation(x):
        first, second = x["captures"][0]["pages"]
        first["data"][-1]["id"] = None
        first["last_id"] = None
        second["after"] = None

    rejects("invalid record ID", null_continuation)
    rejects("invalid deletion evidence", lambda x: x["captures"][-1]["deletion"].update(id="fixture-foreign"))
    rejects("deleted thread still live", lambda x: x["captures"][0].update(
        deletion={"id": "fixture-live", "object": "chatkit.thread.deleted", "deleted": True}))


if __name__ == "__main__":
    try:
        check(load_fixture(sys.argv[1]))
    except ReplayError as error:
        sys.exit(f"ChatKit thread replay failed: {error}")
    except (KeyError, TypeError, IndexError):
        sys.exit("ChatKit thread replay failed: malformed fixture.")
