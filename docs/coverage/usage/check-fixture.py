"""Check the two synthetic costs pages read from standard input."""

import json
import sys
from collections import defaultdict
from decimal import Decimal
from fractions import Fraction


def require(condition, message):
    if not condition:
        raise SystemExit(message)


pages = json.load(sys.stdin, parse_float=Decimal)
first, second = pages
query = first["request"]
require(query["group_by"] == ["project_id", "line_item"], "unexpected grouping")
require(query["bucket_width"] == "1d" and query["limit"] == 1, "unexpected bucket settings")
require("page" not in query, "unexpected initial cursor")
cursor = first["response"]["next_page"]
require(
    first["response"]["has_more"] is True and isinstance(cursor, str) and cursor
    and second["request"].get("page") == cursor,
    "invalid continuation cursor",
)
require(second["request"] == dict(query, page=cursor), "continuation changed the query")
require(
    second["response"]["has_more"] is False and second["response"]["next_page"] is None,
    "invalid terminal page",
)

amounts = defaultdict(Fraction)
quantities = defaultdict(Fraction)
start = query["start_time"]
for page in pages:
    response = page["response"]
    require(response["object"] == "page" and len(response["data"]) == 1, "invalid page")
    bucket, = response["data"]
    require(
        bucket["object"] == "bucket" and bucket["start_time"] == start
        and bucket["end_time"] == start + 86400,
        "unexpected bucket window",
    )
    start = bucket["end_time"]
    for row in bucket["results"]:
        require(row["object"] == "organization.costs.result", "invalid result tag")
        group = (row["project_id"], row["line_item"])
        amount = row["amount"]
        amounts[(*group, amount["currency"])] += Fraction(amount["value"])
        quantities[(*group, amount["currency"], row["quantity_unit"])] += Fraction(row["quantity"])

require(start == query["end_time"], "unexpected exclusive end")
require(
    amounts == {
        (None, "fixture-text", "usd"): Fraction("0.30"),
        (None, "fixture-text", "eur"): Fraction("0.05"),
        ("proj_fixture", "fixture-speech", "usd"): Fraction("0.07"),
    },
    "unexpected currency totals",
)
require(
    quantities == {
        (None, "fixture-text", "usd", "tokens"): 30,
        (None, "fixture-text", "eur", "tokens"): 7,
        ("proj_fixture", "fixture-speech", "usd", "characters"): 4,
    },
    "unexpected quantity totals",
)
print("2 buckets; 3 currency totals; 3 quantity totals")
