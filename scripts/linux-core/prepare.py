#!/usr/bin/env python3
"""Writes the Linux package: copies of MarginCore's sources and tests plus the Apple shims.

Usage: prepare.py <repo root> <package dir>

Only files whose text changed are rewritten, so builds stay incremental. The copies differ from the originals in these ways:
- line 1 is a #sourceLocation, so errors, failures and #filePath name the real file and line;
- `import Darwin` becomes `import CoreGraphics` (the shim carries the few Darwin names used);
- `x as NSData` (and the other bridging casts) becomes `x.linuxAsNSData()`: Linux Swift has no `as` bridging;
- @MainActor XCTest methods become async, and the lines in slow_lines.py get type annotations.
"""
import os, re, sys
from slow_lines import SLOW_LINES

root, pkg = os.path.abspath(sys.argv[1]), os.path.abspath(sys.argv[2])
here = os.path.dirname(os.path.abspath(__file__))
CAST = re.compile(r"(?<=[\w)\]}\"]) as ((?:NS|CF)(?:Data|String|URL|Array|Dictionary)|Data)\b(\?)?")


def bridge(m):
    if re.search(r"\b(?:let|var) \w+$", m.string[:m.start()]):
        return m[0]  # `case let d as Data` is a pattern, not a bridging cast
    call = f"linuxAs{m[1]}()"
    return f".map {{ $0.{call} }}" if m[2] else f".{call}"


wanted = {}
for sub in ("Sources/MarginCore", "Tests/MarginCoreTests"):
    base = os.path.join(root, "MarginCore", sub)
    for folder, _, names in os.walk(base):
        for name in names:
            if name.endswith(".swift"):
                path = os.path.join(folder, name)
                lines = open(path, encoding="utf-8").read().split("\n")
                # No shim module may be called Darwin: SwiftPM's test runner would take it for a Mac.
                lines = [re.sub(r"^import Darwin\b", "import CoreGraphics", l) for l in lines]
                text = "\n".join(l if l.lstrip().startswith("//") else CAST.sub(bridge, l) for l in lines)
                # Linux XCTest can't call a synchronous @MainActor test; as an async one it runs on the main actor too.
                if "import XCTest" in text:
                    text = re.sub(r"(@MainActor func test\w+\(\)) (throws )?\{", r"\1 async \2{", text)
                name = os.path.relpath(path, base)
                for old, new in SLOW_LINES.get(name, []):
                    text = text.replace(old, new)
                wanted[os.path.join(sub, name)] = f'#sourceLocation(file: "{path}", line: 1)\n{text}'
shims = os.path.join(here, "shims")
for folder, _, names in os.walk(shims):
    for name in names:
        path = os.path.join(folder, name)
        rel = os.path.relpath(path, shims).replace("InTarget/", "MarginCore/")
        wanted[os.path.join("Sources", rel)] = open(path, encoding="utf-8").read()
        if name == "RectContains.swift":
            wanted[os.path.join("Tests/MarginCoreTests", name)] = wanted[os.path.join("Sources", rel)]
wanted["Package.swift"] = open(os.path.join(here, "Package.swift.in"), encoding="utf-8").read()

for folder, _, names in os.walk(pkg):
    for name in names:
        path = os.path.join(folder, name)
        if os.path.relpath(path, pkg) not in wanted:
            os.remove(path)
for rel, text in wanted.items():
    path = os.path.join(pkg, rel)
    try:
        if open(path, encoding="utf-8").read() == text:
            continue
    except FileNotFoundError:
        os.makedirs(os.path.dirname(path), exist_ok=True)
    with open(path, "w", encoding="utf-8") as f:
        f.write(text)
