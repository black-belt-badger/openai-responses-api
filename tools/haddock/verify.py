"""Fresh-process comparison for the saved #112 layout only."""

import argparse
from collections import Counter
from functools import cache
import hashlib
from html.parser import HTMLParser
import json
from pathlib import Path
import runpy


def require(condition, reason):
    if not condition:
        raise SystemExit(reason)


def edge(row):
    return row["package"], row["page"], row["href"]


# Separate oracle for the reviewed layout. These are expectations for this
# evidence only. The stager must obtain its answers from HTML provenance.
def expected_type(fragment, output):
    name = fragment[2:]
    if name in {"CreateResponse", "Response"}:
        module = "Resources"
    elif name.startswith("Beta"):
        module = "Beta"
    else:
        module = "Stable"
    return output / "openai-responses-api" / f"OpenAI-Responses-Internal-{module}.html"


def method_class(fragment):
    classes = {
        "Eq": {"-61--61-", "-47--61-"},
        "Ord": {"compare", "-60-", "-60--61-", "-62-", "-62--61-", "min", "max"},
        "Show": {"show", "showsPrec", "showList"},
        "ToJSON": {"toJSON", "toJSONList", "toEncoding", "toEncodingList", "omitField"},
        "FromJSON": {"parseJSON", "parseJSONList", "omittedField"},
    }
    cls, = [name for name, members in classes.items() if fragment[2:] in members]
    return cls


def inventory(root, packages):
    require(sorted(p.name for p in root.iterdir()) == sorted(packages), "package set")
    files = []
    for pkg in packages:
        directory = root / pkg
        require(not directory.is_symlink() and directory.is_dir()
                and directory.resolve(strict=True) == directory, f"invalid package {pkg}")
        for page in sorted(directory.iterdir()):
            require(not page.is_symlink() and page.is_file()
                    and page.resolve(strict=True).parent == directory, f"invalid file {page}")
            files.append(page.relative_to(root))
    return files


class Anchors(HTMLParser):
    """The saved auditor includes name attributes on non-anchor elements."""

    def __init__(self, path):
        super().__init__()
        self.targets = set()
        self.feed(path.read_text(encoding="utf-8"))
        self.close()

    def handle_starttag(self, tag, attrs):
        seen = set()
        for key, value in attrs:
            if key in ("id", "name"):
                require(key not in seen, f"duplicate {key} attribute")
                seen.add(key)
                if value and (key == "id" or tag == "a"):
                    self.targets.add(value)


class Replacements(HTMLParser):
    """Reconstruct expected bytes independently using Python parser positions."""

    def __init__(self, data, changes):
        super().__init__()
        self.source = data.decode("utf-8")
        self.starts = [0]
        self.starts.extend(i + 1 for i, char in enumerate(self.source) if char == "\n")
        self.changes = changes
        self.details = []
        self.heads = {}
        self.header = None
        self.parts = []
        self.end = 0
        self.feed(self.source)
        self.close()

    def handle_starttag(self, tag, attrs):
        fields = dict(attrs)
        href = fields.get("href")
        classes = fields.get("class", "").split()
        if tag == "details":
            self.details.append(fields.get("id"))
        if tag == "span" and "inst-left" in classes:
            require(self.header is None, "nested instance header")
            self.header = ""
            self.control = None
            self.in_control = False
            self.links = []
            self.open_link = None
        elif self.header is not None:
            if tag == "span" and "instance" in classes and self.control is None:
                self.control = fields["data-details-id"]
                self.in_control = True
            elif tag == "a" and href and not self.in_control and self.open_link is None:
                self.open_link = len(self.header), href
            else:
                raise SystemExit("unsupported instance header")
        if href in self.changes:
            fragment = href.partition("#")[2]
            if fragment.startswith("v:"):
                cls = method_class(fragment)
                target = self.changes[href].partition("#")[0]
                require(self.details and self.heads.get(self.details[-1]) == (cls, target),
                        f"wrong instance for {href}")
            line, column = self.getpos()
            start = self.starts[line - 1] + column + len('<a href="')
            openings = (f'<a href="{href}"', f"<a href='{href}'")
            require(tag == "a" and self.get_starttag_text().startswith(openings),
                    "unexpected original spelling")
            self.parts.extend((self.source[self.end:start], self.changes[href]))
            self.end = start + len(href)

    def handle_data(self, data):
        if self.header is not None:
            self.header += data

    def handle_endtag(self, tag):
        if tag == "details":
            self.details.pop()
        if tag == "a" and self.header is not None:
            require(self.open_link is not None, "unexpected link end in instance header")
            offset, href = self.open_link
            self.links.append((offset, self.header[offset:], href))
            self.open_link = None
        if tag != "span" or self.header is None:
            return
        if self.in_control:
            self.in_control = False
            return
        # Locate the class by its offset in the rendered instance signature.
        # A link in a constraint or elsewhere on this page is insufficient.
        key = self.control
        require(key and key not in self.heads, "missing or repeated instance control")
        cls = key.split(":")[-2]
        signature = self.header.rpartition("=>")[2].lstrip()
        start = len(self.header) - len(signature)
        candidates = [h for pos, label, h in self.links if pos == start and label == cls]
        require(len(candidates) == 1 and signature.split()[:1] == [cls]
                and candidates[0].endswith("#t:" + cls)
                and self.header.count("=>") <= 1, f"unlinked instance head {key}")
        href = candidates[0]
        require(all(h == href for _, label, h in self.links
                    if label == cls or h.endswith("#t:" + cls)),
                f"conflicting instance links {key}")
        self.heads[key] = cls, href.partition("#")[0]
        self.header = None

    def expected(self):
        return ("".join(self.parts) + self.source[self.end:]).encode("utf-8")


def verify(args):
    # Load only the preserved auditor, without invoking its staging command.
    require(hashlib.sha256(args.auditor.read_bytes()).hexdigest() ==
            "9f1830a24c860a1cb62f5567ff3afe6b81a232312dc9a30d0db4d2e7614e9b8b",
            "unexpected #112 auditor")
    audit = runpy.run_path(str(args.auditor))
    saved_bytes = args.saved.read_bytes()
    require(hashlib.sha256(saved_bytes).hexdigest() ==
            "a5a411b32e8af10b9548dd1204cb5e3e6b1492e0bf5eef3d9e18dd5bfd7860d2",
            "unexpected #112 audit")
    saved = json.loads(saved_bytes)
    report = json.loads(args.report.read_bytes())
    packages = audit["PACKAGES"]
    before, after = args.input.resolve(), args.output.resolve()
    require(before != after and not args.output.is_symlink(), "expected a fresh copy")
    files = inventory(before, packages)
    require(files == inventory(after, packages), "file inventory changed")
    anchors = cache(Anchors)
    original = audit["audit"]({pkg: before / pkg for pkg in packages})
    keys = {edge(row) for row in original["failures"]}
    require(original["checked_local_href_edges"] == saved["checked_local_href_edges"]
            == report["checked_local_href_edges"] == 18128, "input edge count")
    require(keys == {edge(row) for row in saved["failures"]}
            and len(keys) == len(saved["failures"]) == 230, "input failures differ")
    rows = report["mappings"]
    require([edge(row) for row in rows] == sorted(keys), "mapping keys differ")
    by_key = {edge(row): row for row in rows}
    counts = Counter()
    local = 0
    for relative in files:
        pkg = relative.parent.name
        page = before / relative
        dest = after / relative
        expected = page.read_bytes()
        if page.suffix == ".html":
            old = audit["read_page"](page).hrefs
            new = audit["read_page"](dest).hrefs
            changes = {}
            for href, actual in zip(old, new, strict=True):
                key = pkg, page.name, href
                link = audit["local_link"](page, href)
                local += link is not None
                if key not in keys:
                    require(href == actual, f"unexplained change {key}")
                    continue
                row = by_key[key]
                target, fragment, _ = audit["local_link"](dest, actual)
                require(actual == row["replacement"] and target == after / row["target"]
                        and fragment == row["fragment"] == link[1] and fragment,
                        f"destination mismatch {key}")
                if fragment.startswith("t:"):
                    require(target == expected_type(fragment, after), f"wrong definition {key}")
                changes[href] = actual
                counts[key] += 1
            if changes:
                expected = Replacements(expected, changes).expected()
            for actual in set(new):
                link = audit["local_link"](dest, actual)
                if link and link[1]:
                    target, fragment, _ = link
                    require(fragment in anchors(target).targets, f"missing anchor {actual}")
        require(dest.read_bytes() == expected, f"unexplained bytes in {dest}")
    require(local == report["local_href_occurrences"] == 92866, "local occurrence count")
    require(dict(counts) == {key: row["occurrences"] for key, row in by_key.items()},
            "occurrences differ")
    for family, edges, occurrences in [("v:", 207, 24838), ("t:", 23, 58)]:
        group = [counts[key] for key in keys if by_key[key]["fragment"].startswith(family)]
        require((len(group), sum(group)) == (edges, occurrences), f"wrong totals for {family}")
    result = audit["audit"]({pkg: after / pkg for pkg in packages})
    require(not result["failures"], str(result["failures"][:3]))
    print(json.dumps({"input_edges": original["checked_local_href_edges"],
                      "changed_edges": len(keys), "changed_occurrences": sum(counts.values()),
                      "local_occurrences": local, "output_audit": result}, sort_keys=True))


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    for name in ("auditor", "saved", "input", "output", "report"):
        parser.add_argument(name, type=Path)
    verify(parser.parse_args())
