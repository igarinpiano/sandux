#!/usr/bin/env python3
"""Prints the licences of everything that cargo builds into the executable for the given targets: licenses.py TARGET...

Fails if something comes without its licence, so that nothing is released without it. (package.sh adds the ones of Rust's own
library and of musl)
"""
import json
import pathlib
import subprocess
import sys

found = {}
for target in sys.argv[1:]:
    command = ["cargo", "metadata", "--format-version", "1", "--locked", "--filter-platform", target]
    data = json.loads(subprocess.run(command, check=True, stdout=subprocess.PIPE).stdout)
    needs = {node["id"]: node["deps"] for node in data["resolve"]["nodes"]}
    # Follow only what ends up in the executable (what is needed just to build or to test has a kind)
    todo, seen = [data["resolve"]["root"]], set()
    while todo:
        package = todo.pop()
        if package not in seen:
            seen.add(package)
            todo += [d["pkg"] for d in needs[package] if any(k["kind"] is None for k in d["dep_kinds"])]
    seen.remove(data["resolve"]["root"])
    found.update((p["id"], p) for p in data["packages"] if p["id"] in seen)

print("sandux itself is under the Apache License 2.0 (LICENSE). It contains the following, each under its own licence.")
missing = []
for p in sorted(found.values(), key=lambda p: (p["name"], p["version"])):
    print(f"\n{'=' * 80}\n{p['name']} {p['version']}  ({p['license']})\n{p['repository'] or p['homepage'] or ''}")
    names = ("licen", "copying", "unlicense", "notice", "copyright")
    texts = sorted(f for f in pathlib.Path(p["manifest_path"]).parent.iterdir() if f.is_file() and f.name.lower().startswith(names))
    if not texts:
        missing.append(p["name"])
    for f in texts:
        print(f"\n--- {f.name}\n\n{f.read_text(encoding='utf-8').strip()}")
if missing or not found:
    sys.exit("no licence found for: " + (", ".join(missing) or "anything"))
