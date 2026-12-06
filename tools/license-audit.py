#!/usr/bin/env python3
"""Lists the licences of every Rust crate the engine links and flags the ones to look at.

usage: tools/license-audit.py [--check]     (run inside the toolbox; needs cargo)

Quill itself is GPL-3.0-or-later. Anything MIT/Apache/BSD/ISC/Zlib/Unicode-style is compatible. Flagged:
  * no licence field at all (the crate may carry a LICENSE file: check by hand),
  * copyleft (GPL, AGPL, LGPL, MPL, EPL, CDDL): allowed only after reading why,
  * an SPDX expression with no permissive alternative.
--check exits 1 if anything is flagged and not in tools/license-allow.txt ("crate licence reason" per line).
"""
import json
import os
import re
import subprocess
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
ENGINE = os.path.join(HERE, "..", "engine")
PERMISSIVE = {
    "MIT", "MIT-0", "Apache-2.0", "Apache-2.0 WITH LLVM-exception", "BSD-2-Clause", "BSD-3-Clause", "ISC", "Zlib",
    "Unicode-3.0", "Unicode-DFS-2016", "CC0-1.0", "0BSD", "Unlicense", "BSL-1.0", "OFL-1.1", "NCSA", "MIT-advertising",
    "bzip2-1.0.6", "CDLA-Permissive-2.0", "HPND", "FTL", "Libpng", "IJG",
}
COPYLEFT = re.compile(r"GPL|LGPL|AGPL|MPL|EPL|CDDL|EUPL|OSL|CPL", re.I)


def acceptable(expr):
    """Evaluates an SPDX expression: True if the terms we would have to accept are all permissive.

    OR lets us choose, AND needs both, WITH attaches an exception to a licence. The pre-SPDX "/"
    separator some crates still use means OR.
    """
    tokens = re.findall(r"\(|\)|[^\s()]+", expr.replace("/", " OR "))
    pos = 0

    def peek():
        return tokens[pos] if pos < len(tokens) else None

    def take():
        nonlocal pos
        pos += 1
        return tokens[pos - 1]

    def term():
        if peek() == "(":
            take()
            value = disjunction()
            take()  # ")"
            return value
        name = take()
        if peek() == "WITH":
            take()
            name += " WITH " + take()
        return name in PERMISSIVE

    def conjunction():
        value = term()
        while peek() == "AND":
            take()
            value = term() and value
        return value

    def disjunction():
        value = conjunction()
        while peek() == "OR":
            take()
            value = conjunction() or value
        return value

    return disjunction()


def main():
    meta = json.loads(subprocess.check_output(
        ["cargo", "metadata", "--format-version", "1", "--locked"], cwd=ENGINE, text=True))
    # Only crates actually linked into the cdylib: resolve the dependency graph for the root.
    nodes = {n["id"]: n for n in meta["resolve"]["nodes"]}
    root = meta["resolve"]["root"] or next(p["id"] for p in meta["packages"] if p["name"] == "quill-engine")
    seen, stack = set(), [root]
    while stack:
        i = stack.pop()
        if i in seen:
            continue
        seen.add(i)
        for dep in nodes[i]["deps"]:
            # skip build/dev-only edges: keep normal dependencies
            if any(k.get("kind") in (None, "normal") for k in dep["dep_kinds"]):
                stack.append(dep["pkg"])
    pkgs = {p["id"]: p for p in meta["packages"]}
    allow = {}
    allow_path = os.path.join(HERE, "license-allow.txt")
    if os.path.exists(allow_path):
        for line in open(allow_path):
            line = line.strip()
            if line and not line.startswith("#"):
                name, _, rest = line.partition(" ")
                allow[name] = rest

    by_license, flagged = {}, []
    for i in sorted(seen, key=lambda i: pkgs[i]["name"]):
        p = pkgs[i]
        if p["name"] == "quill-engine":
            continue
        lic = (p.get("license") or "").strip()
        by_license.setdefault(lic or "(none)", []).append(f'{p["name"]} {p["version"]}')
        if not lic:
            flagged.append((p["name"], p["version"], "(none)", "no licence field"))
        elif not acceptable(lic):
            why = "copyleft term" if COPYLEFT.search(lic) else "no permissive alternative"
            flagged.append((p["name"], p["version"], lic, why))

    total = sum(len(v) for v in by_license.values())
    print(f"{total} linked crates\n")
    for lic, names in sorted(by_license.items(), key=lambda kv: -len(kv[1])):
        print(f"{len(names):4}  {lic}")
    print()
    unresolved = [f for f in flagged if f[0] not in allow]
    if flagged:
        print("Flagged:")
        for name, ver, lic, why in flagged:
            note = f"  [allowed: {allow[name]}]" if name in allow else ""
            print(f"  {name} {ver}: {lic} ({why}){note}")
    else:
        print("Nothing flagged.")
    if "--check" in sys.argv and unresolved:
        sys.exit(1)


main()
