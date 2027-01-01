#!/usr/bin/env python3
"""Build disposable packages and compile public consumers in separate directories."""

import argparse
import hashlib
import io
import os
from pathlib import Path
import subprocess
import tempfile
import tarfile

import check

PACKAGE = "api-fixture"
SOURCE = """{-# LANGUAGE NoImplicitPrelude #-}
module Internal (T(..), C(..), f, unused) where
import Prelude (Bool, Int, Maybe)
data T = T { field :: Int }
class C a where
  method :: a -> Int
f :: Int -> Int
f x = x
unused :: Bool -> Bool
unused x = x
"""
PUBLIC = """module Public (T(T, field), C(method), f) where
import Internal
import Orphans ()
"""
ORPHANS = """{-# OPTIONS_GHC -Wno-orphans #-}
module Orphans () where
import Internal (C(..))
instance C Bool where
  method _ = 1
"""
CONSUMER = """module Consumer where
import Public (T(T, field), C(method), f)
value :: Int
value = f (field (T (method True)))
"""


def run(*args, cwd):
    env = dict(os.environ, GHC_ENVIRONMENT="-")
    env.pop("GHC_PACKAGE_PATH", None)
    return subprocess.run(args, cwd=cwd, env=env, text=True, capture_output=True)


def succeed(*args, cwd):
    proc = run(*args, cwd=cwd)
    if proc.returncode:
        raise RuntimeError(proc.stderr or proc.stdout)
    return proc.stdout


def build(work, reader, variant, source=SOURCE, public=PUBLIC, orphans=ORPHANS,
          exposed="Public", consumer=None, consumer_error=None):
    pkg = work / variant
    src = pkg / "src"
    objects = pkg / "compiled"
    external = pkg / "external"
    db = pkg / "package.db"
    for path in (src, objects, external):
        path.mkdir(parents=True)
    for name, body in (("Internal", source), ("Public", public), ("Orphans", orphans),
                       ("Twin", "module Twin (f) where\nf :: Int -> Int\nf x = x\n")):
        (src / f"{name}.hs").write_text(body)
    unit = f"{PACKAGE}-1.0-{variant}"
    global_regs = check.dump("--global")
    base, = [reg["id"] for reg in global_regs if reg["name"] == "base"]
    succeed("ghc", "--make", "-no-link", "-hide-all-packages", "-package-id", base,
            "-this-unit-id", unit, "-i", f"-i{src}", "-outputdir", str(objects),
            "Public.hs", "Twin.hs", "Orphans.hs", cwd=src)
    succeed("ghc-pkg", "init", str(db), cwd=pkg)
    hidden = " ".join(sorted({"Internal", "Orphans", "Twin", "Public"} - set(exposed.split())))
    registration = pkg / "fixture.conf"
    registration.write_text(
        f"name: {PACKAGE}\nversion: 1.0\nid: {unit}\nkey: {unit}\nexposed: True\n"
        f"exposed-modules: {exposed}\nhidden-modules: {hidden}\n"
        f"import-dirs: {objects}\ndepends: {base}\n"
    )
    succeed("ghc-pkg", f"--package-db={db}", "register", str(registration), cwd=pkg)
    if consumer is not None:
        (external / "Consumer.hs").write_text(consumer)
        (external / "Hidden.hs").write_text("{-# LANGUAGE NoImplicitPrelude #-}\nmodule Hidden where\nimport Internal ()\n")
        flags = ("ghc", "-fno-code", "-hide-all-packages", "-no-user-package-db",
                 "-package-db", str(db), "-package-id", unit, "-package-id", base, "-i")
        result = run(*flags, "-Wall", "-Werror", "Consumer.hs", cwd=external)
        if consumer_error is None:
            assert result.returncode == 0, result.stderr
        else:
            assert result.returncode != 0 and consumer_error in result.stderr, result.stderr
        denied = run(*flags, "Hidden.hs", cwd=external)
        assert denied.returncode != 0 and "hidden module" in denied.stderr
        assert "Internal" in denied.stderr and f"{PACKAGE}-1.0" in denied.stderr, denied.stderr
    regs = global_regs + check.dump(f"--package-db={db}")
    result = check.inventory(reader, {PACKAGE: unit}, regs, work)
    return result, regs, unit, objects


def has(changes, action, form, name):
    return any(row["action"] == action and row["key"][-1] == name
               and (row["after"] or row["before"])[4] == form for row in changes)



def archive_controls(work):
    directory = work / "archives"
    directory.mkdir()
    manifest = directory / "SHA256SUMS"

    def archive(package, *, git=False):
        root = f"{package}-{check.VERSION}"
        path = directory / f"{root}.tar.gz"
        with tarfile.open(path, "w:gz") as tar:
            metadata = f"name: {package}\nversion: {check.VERSION}\n"
            entries = [(f"{package}.cabal", metadata), ("LICENSE", "Synthetic")]
            if git:
                entries.append(("cabal.project", "source-repository-package\n  type: git\n"))
            for name, body in entries:
                data = body.encode()
                member = tarfile.TarInfo(f"{root}/{name}")
                member.size = len(data)
                tar.addfile(member, io.BytesIO(data))
        return path

    def write_manifest():
        manifest.write_text("".join(
            f"{hashlib.sha256(path.read_bytes()).hexdigest()}  ./{path.name}\n"
            for path in sorted(directory.glob("*.tar.gz"))
        ))

    def reject(expected):
        try:
            check.verify_inputs("baseline", directory)
        except ValueError as err:
            assert expected in str(err), err
        else:
            raise AssertionError(f"archive control accepted: {expected}")

    paths = {package: archive(package) for package in sorted(check.RELEASE)}
    write_manifest()
    assert len(check.verify_inputs("baseline", directory)) == 6
    client = paths[check.CLIENT]
    original = client.read_bytes()
    client.write_bytes(original + b"mutated")
    reject("SHA-256 mismatch")
    client.write_bytes(original)
    mixed = client.with_name(client.name.replace(check.VERSION, "0.3.0.0"))
    client.rename(mixed)
    write_manifest()
    reject("mixed-version")
    mixed.rename(client)
    paths["openai-batch-api"].unlink()
    write_manifest()
    reject("missing")
    archive("openai-batch-api")
    archive(check.CLIENT, git=True)
    write_manifest()
    reject("unexpected archive member")


def suite(work, reader):
    archive_controls(work)
    baseline, regs, unit, objects = build(work, reader, "original", consumer=CONSUMER)
    reordered = PUBLIC.replace("T(T, field), C(method), f", "f, C(method), T(field, T)")
    mutated = SOURCE.replace("unused x = x", "unused _ = Prelude.False").replace(
        "Bool, Int, Maybe", "Bool(False), Int, Maybe")
    equal, *_ = build(work, reader, "comment-reorder", "-- documentation\n" + mutated, reordered,
                      consumer=CONSUMER)
    assert baseline == equal, check.compare(baseline, equal)

    positional_public = PUBLIC.replace("T, field", "T")
    positional_client = """module Consumer where
import Public (T(T))
value :: T
value = T 1
"""
    positional, *_ = build(work, reader, "positional", public=positional_public,
                           consumer=positional_client)
    renamed, *_ = build(work, reader, "hidden-label", source=SOURCE.replace("field", "privateField"),
                        public=positional_public, consumer=positional_client)
    assert positional == renamed, check.compare(positional, renamed)

    poly = "{-# LANGUAGE ExplicitForAll #-}\n" + SOURCE.replace(
        "f :: Int -> Int", "f :: forall a. a -> a")
    alpha_a, *_ = build(work, reader, "alpha-a", source=poly)
    alpha_b, *_ = build(work, reader, "alpha-b", source=poly.replace("forall a. a -> a", "forall b. b -> b"))
    assert alpha_a == alpha_b, check.compare(alpha_a, alpha_b)

    method_source = "{-# LANGUAGE DefaultSignatures, ExplicitForAll #-}\n" + SOURCE.replace(
        "  method :: a -> Int",
        "  method :: forall b. a -> b -> b\n"
        "  default method :: forall b. a -> b -> b\n"
        "  method _ x = x",
    )
    method_orphans = ORPHANS.replace("method _ = 1", "method _ x = x")
    method_consumer = CONSUMER.replace("method True", "method True (1 :: Int)")
    method_before, *_ = build(work, reader, "method-alpha-before", source=method_source,
                              orphans=method_orphans, consumer=method_consumer)
    method_after, *_ = build(
        work, reader, "method-alpha-after",
        source=method_source.replace("forall b. a -> b -> b", "forall q. a -> q -> q"),
        orphans=method_orphans, consumer=method_consumer,
    )
    assert method_before == method_after, check.compare(method_before, method_after)

    pattern_source = """{-# LANGUAGE PatternSynonyms #-}
module Internal (T, pattern P) where
data T = A | B
pattern P :: T
pattern P = A
{-# COMPLETE P #-}
"""
    pattern_public = """{-# LANGUAGE PatternSynonyms #-}
module Public (T, pattern P) where
import Internal
"""
    builder_client = """{-# LANGUAGE PatternSynonyms #-}
module Consumer where
import Public (T, pattern P)
build :: T
build = P
"""
    match_client = """{-# LANGUAGE PatternSynonyms #-}
module Consumer where
import Public (T, pattern P)
match :: T -> Bool
match P = True
"""
    pattern_args = dict(public=pattern_public, orphans="module Orphans where\n")
    pattern_base, *_ = build(work, reader, "pattern-base", source=pattern_source,
                             consumer=builder_client, **pattern_args)
    match_only, *_ = build(work, reader, "match-only", source=pattern_source.replace("P = A", "P <- A"),
                           consumer=builder_client, consumer_error="GHC-16444", **pattern_args)
    complete, *_ = build(work, reader, "complete", source=pattern_source,
                         consumer=match_client, **pattern_args)
    incomplete, *_ = build(work, reader, "incomplete", source=pattern_source.replace("{-# COMPLETE P #-}", ""),
                           consumer=match_client, consumer_error="GHC-62161", **pattern_args)
    builder_diff = check.compare(pattern_base, match_only)
    complete_diff = check.compare(complete, incomplete)
    assert has(builder_diff, "changed", "pattern", "P"), builder_diff
    assert any(row["key"][0] == "complete" and row["action"] == "removed"
               and row["pvp"] == "breaking" for row in complete_diff), complete_diff

    cases = [
        ("remove-selector", dict(public=PUBLIC.replace("T, field", "T")),
         lambda diff: has(diff, "removed", "selector", "field")),
        ("signature", dict(source=SOURCE.replace("Int -> Int\nf x = x", "Bool -> Bool\nf x = x")),
         lambda diff: has(diff, "changed", "value", "f")),
        ("constructor", dict(source=SOURCE.replace("field :: Int }", "field :: Int } | Added"),
                             public=PUBLIC.replace("T, field", "T, field, Added")),
         lambda diff: has(diff, "added", "constructor", "Added")),
        ("orphan", dict(orphans=ORPHANS.replace("C Bool", "C Int")),
         lambda diff: {row["action"] for row in diff if row["key"][0] == "instance"}
         == {"added", "removed"}),
        ("internal-exposure", dict(exposed="Public Internal"),
         lambda diff: any(row["key"] == ("module", "api-fixture-1.0", "Internal") for row in diff)),
        ("origin", dict(public=PUBLIC.replace("import Internal", "import Internal hiding (f)\nimport Twin (f)")),
         lambda diff: has(diff, "removed", "value", "f") and has(diff, "added", "value", "f")),
        ("method", dict(source=SOURCE.replace("a -> Int", "a -> Bool"),
                        orphans=ORPHANS.replace("= 1", "= True")),
         lambda diff: has(diff, "changed", "method", "method")),
    ]
    outputs = {"baseline": sorted(baseline.items()), "builder": builder_diff, "complete": complete_diff}
    for name, args, predicate in cases:
        candidate, *_ = build(work, reader, name, **args)
        diff = check.compare(baseline, candidate)
        assert predicate(diff), (name, diff)
        outputs[name] = diff
    (objects / "Internal.hi").rename(objects / "Internal.saved")
    try:
        check.inventory(reader, {PACKAGE: unit}, regs, work)
    except subprocess.CalledProcessError:
        pass
    else:
        raise AssertionError("missing origin interface accepted")

    # Near-match negative: the very same hidden import succeeds once the module
    # is intentionally exposed, so the baseline compile diagnoses visibility.
    external = work / "internal-exposure" / "external"
    (external / "Hidden.hs").write_text("{-# LANGUAGE NoImplicitPrelude #-}\nmodule Hidden where\nimport Internal ()\n")
    succeed("ghc", "-fno-code", "-hide-all-packages", "-no-user-package-db",
            "-package-db", str(external.parent / "package.db"),
            "-package-id", f"{PACKAGE}-1.0-internal-exposure", "-i", "Hidden.hs", cwd=external)
    return outputs


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--evidence", type=Path, help="retain the byte-matched fixture evidence")
    parser.add_argument("--scratch", type=Path, default=Path(tempfile.gettempdir()))
    args = parser.parse_args()
    args.scratch = args.scratch.resolve()
    with tempfile.TemporaryDirectory(dir=args.scratch, prefix="public-api-") as directory:
        root = Path(directory)
        first = root / "first"
        second = root / "second"
        first.mkdir()
        second.mkdir()
        reader = root / "inventory-reader"
        succeed("ghc", "-dynamic", "-package", "ghc", "-Wall", "-Werror", "-outputdir", str(root),
                "-o", str(reader), str(Path(__file__).with_name("Inventory.hs").resolve()), cwd=root)
        check.write_json(first / "evidence.json", suite(first, reader))
        check.write_json(second / "evidence.json", suite(second, reader))
        evidence = (first / "evidence.json").read_bytes()
        assert evidence == (second / "evidence.json").read_bytes()
        if args.evidence:
            args.evidence.write_bytes(evidence)
    print("Portable public API checks passed twice with identical evidence.")


if __name__ == "__main__":
    main()
