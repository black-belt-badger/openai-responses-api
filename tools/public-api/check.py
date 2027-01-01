#!/usr/bin/env python3
"""Compare normalized GHC interfaces from explicitly selected package databases."""

import argparse
import hashlib
import json
import os
from pathlib import Path
import re
import shlex
import subprocess
import sys
import tarfile
import tempfile

GHC = "9.10.3"
CABAL = "3.16.1.0"
FREEZE_SHA256 = "36a6b771f51d9d2fae7d6c47279f84d97367b095fe1803a66c7ffa4a6b68bb28"
VERSION = "0.2.0.0"
CLIENT = "openai-responses-client"
LIBRARIES = {
    "openai-responses-api", CLIENT, "openai-batch-api", "openai-batch-client",
}
RELEASE = LIBRARIES | {"openai-responses-demo", "openai-batch-demo"}
CONTROL = {"openai-responses-api", CLIENT}
WIRED = {"base", "ghc-bignum", "ghc-internal", "ghc-prim", "rts", "template-haskell"}
MODULE = re.compile(r"[A-Z][\w']*(?:\.[A-Z][\w']*)*", re.ASCII)


def demand(condition, message):
    if not condition:
        raise ValueError(message)


def command(*args):
    env = dict(os.environ, GHC_ENVIRONMENT="-")
    env.pop("GHC_PACKAGE_PATH", None)
    return subprocess.check_output(args, text=True, env=env)


def dump(*args):
    records = []
    output = command("ghc-pkg", "--expand-pkgroot", *args, "dump")
    for block in re.split(r"^---$", output, flags=re.MULTILINE):
        fields = {}
        for line in block.strip("\n").splitlines():
            if line[:1].isspace() or not line:
                demand(bool(fields), "registration continuation without a field")
                fields[field] += " " + line.strip()
            else:
                field, value = line.split(":", 1)
                demand(field not in fields, f"duplicate registration field {field}")
                fields[field] = value.strip()
        if fields:
            demand(all(fields.get(key) for key in ("id", "name", "version")),
                   "registration missing unit identity")
            records.append({key: value.strip() for key, value in fields.items()})
    return records


def read_plan(path):
    plan = json.loads(path.read_text())
    demand(plan["compiler-id"] == f"ghc-{GHC}", "unexpected plan compiler")
    rows = plan["install-plan"]
    demand(bool(rows) and len({row["id"] for row in rows}) == len(rows),
           "empty or ambiguous Cabal plan")
    return plan


def prepared(project, frozen, control):
    evidence = project / "evidence"
    plan = read_plan(evidence / "interface-plan.json")
    frozen_plan = read_plan(frozen)
    for field in ("os", "arch", "compiler-id", "compiler-abi", "cabal-version", "cabal-lib-version"):
        demand(plan[field] == frozen_plan[field], f"toolchain differs from the frozen plan: {field}")
    demand(plan["cabal-version"] == CABAL, "unexpected Cabal version")
    with (project / "cabal.project.freeze").open("rb") as stream:
        demand(hashlib.file_digest(stream, "sha256").hexdigest() == FREEZE_SHA256,
               "unexpected Cabal freeze file")
    rows = plan["install-plan"]
    expected = CONTROL if control else RELEASE
    third_party = {row["id"]: (row["pkg-name"], row["pkg-version"])
                   for row in frozen_plan["install-plan"] if not row["pkg-name"].startswith("openai-")}
    local = set()
    targets = {}
    for row in rows:
        name, version, unit = row["pkg-name"], row["pkg-version"], row["id"]
        source = row.get("pkg-src", {})
        demand(source.get("type") in (None, "local", "repo-tar"),
               f"unsupported or Git plan source for {name}")
        if name.startswith("openai-"):
            demand(name in expected and version == VERSION and source.get("type") == "local"
                   and Path(source["path"]).resolve() == project / f"{name}-{VERSION}",
                   f"unexpected local package, version or origin: {name}")
            local.add(name)
            if name in LIBRARIES and row.get("component-name") == "lib":
                demand(name not in targets,
                       f"unexpected or ambiguous public library component: {name}")
                targets[name] = unit
        else:
            demand(source.get("type") != "local" and third_party.get(unit) == (name, version),
                   f"unit outside the frozen dependency plan: {unit}")
    demand(local == expected and set(targets) == expected & LIBRARIES,
           "missing or unexpected archive components in Cabal plan")

    def private_db(marker):
        path = Path((evidence / marker).read_text().strip()).resolve(strict=True)
        demand(path.is_dir() and path.is_relative_to(project), f"{marker} outside tuple project")
        return dump(f"--package-db={path}")

    private = private_db("package-db")
    deps = dump("--global") + private_db("third-party-db")
    demand(not any(row["name"].startswith("openai-") for row in deps),
           "unexpected OpenAI registration in global or third-party DB")
    rows_by_id = {row["id"]: row for row in rows}
    demo_units = {row["id"] for row in rows
                  if row["pkg-name"] in RELEASE - LIBRARIES and row.get("component-name") == "lib"}
    private_ids = {row["id"] for row in private}
    demand(set(targets.values()) <= private_ids <= set(targets.values()) | demo_units,
           "private package registrations differ from the selected library units")
    for reg in private:
        row = rows_by_id[reg["id"]]
        demand((reg["name"], reg["version"]) == (row["pkg-name"], row["pkg-version"]),
               "private registration identity differs from plan")
        demand(set(reg.get("depends", "").split()) == set(row["depends"]),
               f"private registration dependencies differ from plan for {reg['id']}")
        dirs = import_dirs(reg)
        demand(dirs and all(Path(path).resolve().is_relative_to(project) for path in dirs),
               f"private imports outside tuple project for {reg['id']}")
    return targets, private + deps


def import_dirs(reg):
    paths = shlex.split(reg.get("import-dirs", ""))
    demand(all(Path(path).is_absolute() for path in paths), "non-absolute registered import dir")
    return paths


def tsv(rows):
    for row in rows:
        for field in row:
            demand(bool(field) and not any(c in field for c in "\t\r\n"),
                   "unsupported empty or multiline registration field")
    return "".join("\t".join(row) + "\n" for row in rows)


def inventory(reader, targets, registrations, work):
    demand(command("ghc", "--numeric-version").strip() == GHC, "unexpected GHC version")
    demand(command("ghc-pkg", "--version").strip().endswith(" " + GHC),
           "unexpected ghc-pkg version")
    by_unit = {reg["id"]: reg for reg in registrations}
    demand(len(by_unit) == len(registrations), "ambiguous registered unit ID")
    # Keep package versions and genuine sublibrary identities. Fail if multiple
    # installed units could normalize to the same identity.
    selected = set()
    todo = list(targets.values())
    while todo:
        unit = todo.pop()
        if unit not in selected:
            demand(unit in by_unit, f"unregistered package dependency {unit}")
            selected.add(unit)
            todo.extend(by_unit[unit].get("depends", "").split())
    by_label = {}
    registry = {}
    for unit in sorted(selected):
        reg = by_unit[unit]
        name = reg["name"]
        label = f"{name}-{reg['version']}"
        demand(label not in by_label, f"ambiguous normalized package identity {label}")
        by_label[label] = unit
        registry[unit] = [label, *import_dirs(reg)]
        if name in WIRED and name != unit:
            demand(name not in by_unit and name not in registry, f"ambiguous wired unit {name}")
            registry[name] = registry[unit]
    roots = []
    expected = set()
    for name, unit in sorted(targets.items()):
        reg = by_unit[unit]
        demand(reg["name"] == name, f"wrong registration for {name}")
        modules = reg.get("exposed-modules", "").split()
        demand(modules and len(modules) == len(set(modules))
               and all(MODULE.fullmatch(module) for module in modules),
               f"missing or unsupported exposed-module registration for {name}")
        roots.extend((unit, module) for module in modules)
        expected.update(("module", registry[unit][0], module) for module in modules)
    with tempfile.TemporaryDirectory(dir=work) as directory:
        units_path = Path(directory) / "units"
        roots_path = Path(directory) / "roots"
        units_path.write_text(tsv([[uid, *data] for uid, data in sorted(registry.items())]))
        roots_path.write_text(tsv(roots))
        libdir = command("ghc", "--print-libdir").strip()
        output = command(str(reader.resolve()), libdir, str(units_path), str(roots_path))
    result = {}
    for line in output.splitlines():
        key, value = json.loads(line)
        key = tuple(key)
        demand(key not in result, f"ambiguous inventory record {key}")
        demand(key[:1] and ("module", *key[1:3]) in expected, f"unexpected scope {key}")
        kind = key[0]
        recognized = (
            (kind == "module" and len(key) == 3 and value == [])
            or (kind == "export" and len(key) == 7 and len(value) in (6, 7))
            or (kind == "instance" and len(key) == 10 and len(value) == 2)
            or (kind == "complete" and len(key) >= 8 and value == [])
            or (kind == "family-instance" and len(key) >= 11 and len(value) == 1)
        )
        demand(recognized and all(isinstance(part, str) for part in (*key, *value)),
               f"unrecognized inventory record {key}")
        result[key] = value
    demand({key for key in result if key[0] == "module"} == expected,
           "missing required module inventory")
    return result


def compare(before, after):
    changes = []
    for key in sorted(before.keys() | after.keys()):
        old, new = before.get(key), after.get(key)
        if old == new:
            continue
        if old is None:
            action = "added"
            owner_key = (*key[:3], *new[:4]) if key[0] == "export" else None
            if owner_key in before and new[4] in {"constructor", "method", "associated-type"}:
                pvp = "potentially-breaking"
            elif key[0] in {"instance", "family-instance"}:
                pvp = "potentially-breaking"
            else:
                pvp = "addition"
        else:
            action = "removed" if new is None else "changed"
            pvp = "breaking"
        changes.append(dict(key=key, action=action, pvp=pvp, before=old, after=new))
    return changes


def write_json(path, value):
    path.write_text(json.dumps(value, ensure_ascii=False, indent=2, sort_keys=True) + "\n")


def verify_inputs(series, directory):
    expected = {CLIENT} if series == "comment-control" else RELEASE
    filenames = {f"{package}-{VERSION}.tar.gz" for package in expected}
    hashes = {}
    for line in (directory / "SHA256SUMS").read_text().splitlines():
        match = re.fullmatch(r"([0-9a-f]{64}) [ *](?:\./)?([a-z0-9.-]+)", line)
        demand(match is not None, "malformed SHA256SUMS entry")
        digest, filename = match.groups()
        demand(filename not in hashes, f"duplicate archive: {filename}")
        hashes[filename] = digest
    demand(hashes.keys() == filenames and {p.name for p in directory.glob("*.tar.gz")} == filenames,
           "missing, mixed-version or unexpected archive manifest entries")
    for filename, digest in sorted(hashes.items()):
        with (directory / filename).open("rb") as stream:
            demand(hashlib.file_digest(stream, "sha256").hexdigest() == digest,
                   f"SHA-256 mismatch: {filename}")
    for filename in sorted(hashes):
        root = filename.removesuffix(".tar.gz")
        package = root.removesuffix(f"-{VERSION}")
        with tarfile.open(directory / filename, "r:gz") as archive:
            members = set()
            for item in archive:
                parts = Path(item.name).parts
                demand(parts and parts[0] == root and ".." not in parts
                       and not {".git", "cabal.project", "cabal.project.local"} & set(parts)
                       and (item.isdir() or item.isfile()) and item.name not in members,
                       f"unexpected archive member: {item.name}")
                members.add(item.name)
            cabal = archive.extractfile(f"{root}/{package}.cabal")
            demand(cabal is not None and f"{root}/LICENSE" in members,
                   f"missing package metadata: {filename}")
            metadata = cabal.read().decode()
            for field, value in (("name", package), ("version", VERSION)):
                actual = re.findall(rf"^{field}:\s*(\S+)[ \t]*$", metadata, re.M | re.I)
                demand(actual == [value], f"unexpected Cabal {field}: {filename}")
    return hashes


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    sub = parser.add_subparsers(dest="operation", required=True)
    inputs = sub.add_parser("verify-inputs")
    inputs.add_argument("series", choices=("baseline", "candidate", "comment-control"))
    inputs.add_argument("directory", type=Path)
    prepared_cmd = sub.add_parser("compare-prepared")
    for arg in ("reader", "baseline", "candidate", "comment-control", "frozen-plan", "output"):
        prepared_cmd.add_argument(f"--{arg}", type=Path, required=True)
    args = parser.parse_args()
    if args.operation == "verify-inputs":
        print(json.dumps(verify_inputs(args.series, args.directory), sort_keys=True))
        return 0
    args.output.mkdir()
    inventories = {}
    for name in ("baseline", "candidate", "comment_control"):
        targets, regs = prepared(getattr(args, name).resolve(), args.frozen_plan,
                                 name == "comment_control")
        if name == "comment_control":
            targets = {CLIENT: targets[CLIENT]}
        result = inventory(args.reader, targets, regs, args.output)
        inventories[name] = result
        write_json(args.output / f"{name}.json", sorted(result.items()))
    baseline = inventories["baseline"]
    demand(sum(key[0] == "module" for key in baseline) == 12,
           "baseline must inventory twelve exposed modules")
    changes = compare(baseline, inventories["candidate"])
    comment = compare({key: value for key, value in baseline.items() if key[1] == f"{CLIENT}-{VERSION}"},
                      inventories["comment_control"])
    write_json(args.output / "changes.json", changes)
    write_json(args.output / "comment-control-changes.json", comment)
    print(f"Candidate changes: {len(changes)}. Comment-control changes: {len(comment)}.")
    return 1 if changes or comment else 0


if __name__ == "__main__":
    try:
        sys.exit(main())
    except (ValueError, KeyError, TypeError, OSError, tarfile.TarError, subprocess.CalledProcessError) as err:
        print(f"public API evidence error: {err}", file=sys.stderr)
        sys.exit(2)
