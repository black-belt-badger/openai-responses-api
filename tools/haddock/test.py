"""Portable offline regression fixtures for the standalone Haddock tool."""

from hashlib import sha256
from html.parser import HTMLParser
import json
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest


REPAIR = Path(sys.argv.pop(1)).resolve()
API = "openai-responses-api"
TYPES = "OpenAI-Responses-Types.html"
CLIENT = "openai-responses-client"
PAGE = "Client.html"
CLASSES = {"Eq": "-61--61-", "Ord": "compare", "Show": "show",
           "ToJSON": "toJSON", "FromJSON": "parseJSON"}
TYPES_BY_MODULE = {"Resources": "Response", "Stable": "ResponseStreamEvent",
                   "Beta": "BetaResponse"}


def hashes(root):
    return {p.relative_to(root): sha256(p.read_bytes()).hexdigest()
            for p in root.glob("*/*") if p.is_file()}


def module(name):
    return f"OpenAI-Responses-Internal-{name}.html"


def exports(*names):
    rows = "".join(f'<div class="top"><p class="src">module <a href="{module(name)}">'
                   f'OpenAI.Responses.Internal.{name}</a></p></div>' for name in names)
    return f'<div id="interface">{rows}</div>'


def definition(name):
    return f'<a id="t:{name}" class="def">{name}</a>'


class Links(HTMLParser):
    def __init__(self, data):
        super().__init__()
        self.text = []
        self.hrefs = []
        self.feed(data.decode())
        self.close()

    def handle_starttag(self, tag, attrs):
        self.hrefs.extend(value for key, value in attrs if key == "href")

    def handle_data(self, value):
        self.text.append(value)


class Repair(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.root = Path(temp.name).resolve()
        self.docs = self.root / "docs"
        self.deps = self.root / "dependency docs"
        self.deps.mkdir()
        for pkg in (API, CLIENT, "openai-batch-api", "openai-batch-client"):
            (self.docs / pkg).mkdir(parents=True)
            (self.docs / pkg / "index.html").write_bytes(b'<a href="index.html">Index</a>')
        self.api = self.docs / API
        self.client = self.docs / CLIENT / PAGE
        self.out = self.root / "out"
        self.types = self.api / TYPES
        self.types.write_text(exports("Stable", "Beta") +
                              '<p>module <a href="OpenAI-Responses-API.html">OpenAI.Responses.API</a></p>')
        (self.api / "OpenAI-Responses-API.html").write_text(definition("Response"))
        (self.api / "asset.png").write_bytes(b"\x00\xff")
        self.changes = {}
        for name, typ in TYPES_BY_MODULE.items():
            body = definition(typ) + (exports("Resources") if name == "Stable" else "")
            (self.api / module(name)).write_text(body)
            self.changes[f"../{API}/{TYPES}#t:{typ}"] = f"../{API}/{module(name)}#t:{typ}"
        for cls, method in CLASSES.items():
            path = self.deps / f"{cls}.html"
            path.write_text(f'<a id="t:{cls}"></a><a name="v:{method}"></a>')
            self.changes[f"{PAGE}#v:{method}"] = f"{path.as_uri()}#v:{method}"
        self.client.write_bytes(self.body(False))

    def body(self, repaired):
        def link(old):
            return self.changes[old] if repaired else old

        rows = [f"""<a href='../{API}/OpenAI-Responses-API.html#t:Response'>✓</a>
<a href="https://example.org/a?x=1&amp;y=2">remote</a>
<!-- <a href="{PAGE}#v:show"> --> <p data-href="{PAGE}#v:show">π &amp; text</p>"""]
        for cls, method in CLASSES.items():
            label = "(==)" if cls == "Eq" else method
            key = f"i:id:Thing:{cls}:1"
            url = (self.deps / f"{cls}.html").as_uri()
            header = f'<a href="{url}#t:{cls}">{cls}</a>'
            href = link(f"{PAGE}#v:{method}")
            rows.append(f'''<span class="inst-left"><span class="instance" data-details-id="{key}"></span>
{header} a =&gt; {header} Thing</span><details id="{key}"><div class="subs methods">
<p class="src">π <a href="{href}">{label}</a> :: Thing <a href='{href}' class="selflink">#</a></p>
</div></details>''')
        for typ in TYPES_BY_MODULE.values():
            href = link(f"../{API}/{TYPES}#t:{typ}")
            rows.append(f'<a href="{href}">{typ}</a>' * 2)
        return "\r\n".join(rows).encode()

    def run_tool(self, dest, success=True, root=None):
        original = hashes(self.docs)
        result = subprocess.run([REPAIR, self.docs, dest, root or self.deps], capture_output=True)
        self.assertEqual(hashes(self.docs), original)
        if success:
            self.assertEqual(result.returncode, 0, result.stderr)
        else:
            self.assertNotEqual(result.returncode, 0)
            self.assertEqual(result.stdout, b"")
            self.assertFalse(dest.exists())
        return result.stdout

    def test_exact_and_repeatable(self):
        second = self.root / "second"
        data = self.run_tool(self.out)
        self.assertEqual(data, self.run_tool(second))
        self.assertEqual(hashes(self.out), hashes(second))
        expected = hashes(self.docs)
        expected[Path(CLIENT, PAGE)] = sha256(self.body(True)).hexdigest()
        self.assertEqual(hashes(self.out), expected)
        before = Links(self.client.read_bytes())
        after = Links((self.out / CLIENT / PAGE).read_bytes())
        self.assertEqual(before.text, after.text)
        self.assertEqual([self.changes.get(h, h) for h in before.hrefs], after.hrefs)
        rows = json.loads(data)["mappings"]
        self.assertEqual([(r["package"], r["page"], r["href"], r["replacement"], r["occurrences"])
                          for r in rows], [(CLIENT, PAGE, h, self.changes[h], 2)
                                          for h in sorted(self.changes)])
        result = subprocess.run([REPAIR, self.out, self.root / "again", self.deps],
                                check=True, capture_output=True)
        self.assertEqual(json.loads(result.stdout)["mappings"], [])
        self.assertEqual(hashes(self.root / "again"), expected)

    def test_missing_and_ambiguous_class_target(self):
        show = self.deps / "Show.html"
        other = self.deps / "Other.html"
        other.write_bytes(show.read_bytes())
        show.write_text('<a id="t:Show"></a><a id="v:showList"></a>')
        self.run_tool(self.out, False)
        show.write_bytes(other.read_bytes())
        self.client.write_bytes(self.body(False).replace(b"Show.html", b"Other.html", 1))
        self.run_tool(self.out, False)

    def test_requires_linked_instance_head(self):
        from verify import Replacements

        page = self.body(False)
        self.assertEqual(Replacements(page, self.changes).expected(), self.body(True))
        show = self.deps / "Show.html"
        other = self.deps / "Actual.html"
        other.write_bytes(show.read_bytes())
        head = f'<a href="{show.as_uri()}#t:Show">Show</a>'.encode()
        nested = b'<span>' + head.replace(b"Show.html", b"Actual.html") + b'</span>'
        for replacement in [b"Show", nested, b"Show " + head]:
            with self.subTest(replacement=replacement):
                altered = page.replace(head + b" Thing", replacement + b" Thing")
                self.client.write_bytes(altered + b"<p>" + head + b"</p>")
                self.run_tool(self.out, False)
                with self.assertRaises(SystemExit):
                    Replacements(self.client.read_bytes(), self.changes)

    def test_requires_navigable_complete_anchors(self):
        from verify import Anchors

        show = self.deps / "Show.html"
        original = show.read_bytes()
        for bad in ['<meta name="v:show" content="metadata">', '<input name="v:show">',
                    '<a id="v:show"', '<a id="v:show" ', '<a name="v:show"',
                    '<a id="other" ID="v:show"></a>', '<a name="v:show" name="other"></a>']:
            with self.subTest(anchor=bad):
                show.write_text('<a id="t:Show"></a>' + bad)
                self.run_tool(self.out, False)
                if "other" in bad:
                    with self.assertRaises(SystemExit):
                        Anchors(show)
                else:
                    self.assertNotIn("v:show", Anchors(show).targets)
        show.write_bytes(original)
        resources = self.api / module("Resources")
        for bad in ['<a class="def" id="t:Response"', '<a id="t:Response" id="x" class="def"></a>']:
            resources.write_text(bad)
            self.run_tool(self.out, False)

    def test_verifier_rejects_escaped_package(self):
        from verify import inventory

        self.run_tool(self.out)
        packages = [p.name for p in self.docs.iterdir()]
        self.assertEqual(inventory(self.docs, packages), inventory(self.out, packages))
        package = self.out / "openai-batch-client"
        outside = self.root / "outside"
        package.rename(outside)
        package.symlink_to(outside, target_is_directory=True)
        with self.assertRaisesRegex(SystemExit, "invalid package"):
            inventory(self.out, packages)

    def test_inconsistent_method_evidence(self):
        for old, new in [(b">show</a>", b">showList</a>"), (b'class="selflink"', b''),
                         (b"data-details-id=", b"other=")]:
            self.client.write_bytes(self.body(False).replace(old, new))
            self.run_tool(self.out, False)

    def test_reexport_proof(self):
        for modules in [exports("Beta"), exports("Stable", "Beta", "Extra")]:
            (self.api / module("Extra")).write_text(definition("Response"))
            self.types.write_text(modules + f'<a href="{module("Resources")}#t:Response">Response</a>')
            self.run_tool(self.out, False)

    def test_unsupported(self):
        for href in ["missing.html", "#missing", f"{PAGE}#v:show", "../../elsewhere",
                     "${pkgroot}/unknown.html", "../openai-responses-api/asset.png#bad"]:
            with self.subTest(href=href):
                self.client.write_bytes(self.body(False) + f'<a href="{href}">bad</a>'.encode())
                self.run_tool(self.out, False)

    def test_roots_and_fresh_destination(self):
        other = self.root / "unknown"
        other.mkdir()
        self.run_tool(self.out, False, other)
        self.run_tool(self.docs / "nested", False)
        self.run_tool(self.deps / "nested", False)
        self.out.mkdir()
        marker = self.out / "keep"
        marker.write_bytes(b"original")
        result = subprocess.run([REPAIR, self.docs, self.out, self.deps], capture_output=True)
        self.assertNotEqual(result.returncode, 0)
        self.assertEqual(marker.read_bytes(), b"original")


if __name__ == "__main__":
    unittest.main()
