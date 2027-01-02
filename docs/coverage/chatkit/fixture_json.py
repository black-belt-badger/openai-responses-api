import json
import sys
from dataclasses import dataclass


@dataclass(frozen=True)
class FractionalNumber:
    """Keep the original token for opaque JSON numbers with a fraction or exponent."""

    token: str


def unique_object(pairs):
    result = {}
    for key, value in pairs:
        if key in result:
            raise ValueError("duplicate object key")
        result[key] = value
    return result


def load_fixture(path):
    try:
        with open(path, encoding="utf-8") as fixture:
            return json.load(fixture, object_pairs_hook=unique_object,
                             parse_float=FractionalNumber, parse_constant=invalid_constant)
    except (OSError, UnicodeError, ValueError):
        sys.exit("ChatKit fixtures must contain one JSON document with unique object keys.")


def invalid_constant(_):
    raise ValueError("invalid JSON constant")


if __name__ == "__main__":
    load_fixture(sys.argv[1])
