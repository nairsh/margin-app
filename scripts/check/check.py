#!/usr/bin/env python3
"""The checks behind scripts/check.sh. See README.md in this folder."""
import collections, concurrent.futures, fnmatch, os, re, shutil, subprocess, sys, tempfile, time

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
from swift_scan import line_of, scan

SKIPPED = "skipped"
Outcome = collections.namedtuple("Outcome", "problems note")   # problems: list of lines; note: one line, or SKIPPED + why


def read(path):
    with open(path, encoding="utf-8") as f:
        return f.read()


def swift_files(root, *folders):
    out = []
    for folder in folders:
        for at, dirs, names in os.walk(os.path.join(root, folder)):
            dirs[:] = [d for d in dirs if not d.startswith(".")]
            out += [os.path.relpath(os.path.join(at, n), root) for n in names if n.endswith(".swift")]
    return sorted(out)


# MARK: 1. Syntax

IMAGE = "swift:6.2"


def docker_has(image):
    return bool(shutil.which("docker")) and subprocess.run(["docker", "image", "inspect", image], capture_output=True).returncode == 0


def check_syntax(root):
    """Every Swift file parses. No type checking: a wrong name or type still needs a build."""
    libraries = swift_files(root, "App", "MarginCore/Sources", "MarginCore/Tests", "MarginUITests", "MarginMacUITests", "MarginIntegrationTests")
    scripts = swift_files(root, "scripts")   # each is a program of its own: parsed alone, top-level code is allowed
    scripts = [s for s in scripts if "/shims/" not in s]
    env = dict(os.environ)
    if sys.platform == "darwin":
        xcode = "/Applications/Xcode.app/Contents/Developer"
        if "DEVELOPER_DIR" not in env and os.path.isdir(xcode):
            env["DEVELOPER_DIR"] = xcode
        prefix = ["xcrun"]
    elif shutil.which("swiftc"):
        prefix = []
    elif docker_has(IMAGE):
        prefix = None
    else:
        return Outcome([f"No Swift compiler: install Swift, or docker and `docker pull {IMAGE}`. Nothing was parsed."], "")
    size = -(-len(libraries) // 6)
    groups = [libraries[i:i + size] for i in range(0, len(libraries), size)] + [[s] for s in scripts]
    if prefix is None:
        # One container for all groups. File names go in as arguments, one group per line of the script.
        quoted = "\n".join("( swiftc -frontend -parse -swift-version 6 " + " ".join("'" + f.replace("'", "'\\''") + "'" for f in g)
                           + " || touch /tmp/failed ) 2>&1 | cat > /tmp/$BASHPID.log &" for g in groups if g)
        script = quoted + "\nwait; cat /tmp/*.log; [ ! -e /tmp/failed ]"
        r = subprocess.run(["docker", "run", "--rm", "-i", "--network", "none", "--cpus", str(min(6, os.cpu_count() or 1)), "--memory", "4g", "-u", f"{os.getuid()}:{os.getgid()}",
                            "-v", f"{root}:{root}:ro", "-w", root, IMAGE, "bash", "-s"], input=script, capture_output=True, text=True)
        runs = [r]
    else:
        with concurrent.futures.ThreadPoolExecutor(4) as pool:
            runs = list(pool.map(lambda g: subprocess.run([*prefix, "swiftc", "-frontend", "-parse", "-swift-version", "6", *g],
                                                          cwd=root, env=env, capture_output=True, text=True), [g for g in groups if g]))
    output = "\n".join(r.stdout + r.stderr for r in runs)
    problems = list(dict.fromkeys(l.replace(root + "/", "") for l in output.split("\n") if re.match(r"\S.*:\d+:\d+: error: ", l)))
    if not problems and any(r.returncode for r in runs):
        problems = ["the parser failed:", *output.strip().split("\n")[-10:]]
    return Outcome(problems, f"{len(libraries) + len(scripts)} files")


# MARK: 2. MarginCore stays free of UI frameworks

def check_core_imports(root):
    problems, files = [], swift_files(root, "MarginCore/Sources/MarginCore")
    for path in files:
        code, _ = scan(read(os.path.join(root, path)))
        for m in re.finditer(r"^[ \t]*(?:@\w+(?:\([^)]*\))?[ \t]+)*(?:(?:public|package|internal|fileprivate|private)[ \t]+)?import[ \t]+(?:(?:struct|class|enum|protocol|typealias|func|var|let)[ \t]+)?(SwiftUI|UIKit|AppKit)\b", code, re.M):
            problems.append(f"{path}:{line_of(code, m.start(1))}: MarginCore must not import {m[1]}. Put UI code in App/.")
    return Outcome(problems, f"{len(files)} files")


# MARK: 3. UI-test identifiers exist in the app

def is_id(text):
    """`toolPen`, `folderTile_School`, `command.document.rename`; not a label ("Rename", "Move to page 2")."""
    return re.match(r"[a-z][A-Za-z0-9]*(?:[._]|$)", text) is not None


def check_ui_ids(root):
    literals, patterns = set(), []
    for path in swift_files(root, "App", "MarginCore/Sources/MarginCore/Commands"):
        for l in scan(read(os.path.join(root, path)))[1]:
            if l.text is not None:
                literals.add(l.text)
            elif len(l.parts[0]) >= 3:
                patterns.append(l.parts)
    allowed = {}
    for line in read(os.path.join(HERE, "ui-ids-allowed.txt")).split("\n"):
        entry, _, reason = line.partition("#")
        if entry.strip():
            allowed[entry.strip()] = reason.strip()
    used = set()

    def built(text):
        """The app builds this id with an interpolation. Only a prefix that ends in "_" or "." is a namespace of its own;
        after any other (`tool\\(name)`) only a number counts, or `toolOptionsDone` would match and a rename would pass."""
        for parts in patterns:
            if not text.startswith(parts[0]) or not re.fullmatch("(.*)".join(map(re.escape, parts)), text, re.S):
                continue
            rest = text[len(parts[0]):]
            if parts[0] == "command.":
                if rest in literals:
                    return True
            elif parts[0][-1] in "_." or re.match(r"\d", rest):
                return True
        return False

    def known(parts):
        if len(parts) == 1:
            if parts[0] in literals or built(parts[0]):
                return True
        else:   # the test builds the id too: some app literal must fit, or the app must build it from the same prefix
            shape = re.compile(".+".join(map(re.escape, parts)), re.S)
            if any(shape.fullmatch(l) for l in literals) or any(p[0] == parts[0] for p in patterns):
                return True
        sample = "x".join(parts)
        for entry in allowed:
            if fnmatch.fnmatchcase(sample, entry):
                used.add(entry)
                return True
        return False

    problems, count = [], 0
    for path in swift_files(root, "MarginUITests", "MarginMacUITests"):
        source = read(os.path.join(root, path))
        code, found = scan(source)
        for l in found:
            before = code[max(0, l.start - 60):l.start]
            queried = (re.search(r"[\w)\]]\[$", before) and code[l.end:l.end + 1] == "]" and not re.search(r"[eE]nvironment\[$", before)
                       or re.search(r"\bidentifier: $|\.identifier [!=]= $|\.element\($", before))
            # Ids also travel through helpers and arrays: any literal shaped like toolPen or folderTile_School counts.
            shaped = l.text is not None and re.fullmatch(r"[a-z]+[A-Z_]\w*", l.text)
            names = [l.parts] if is_id(l.parts[0]) and (queried or shaped) else []
            if names:
                count += 1
                if not known(l.parts):
                    problems.append(f"{path}:{l.line}: \"{'…'.join(l.parts)}\" is not an identifier in App/ or CommandCatalog.swift")
            for op, name in re.findall(r"identifier (BEGINSWITH|==|!=) '([^']+)'", "\0".join(l.parts)):
                count += 1
                ok = known([name]) if op != "BEGINSWITH" else any(x.startswith(name) for x in literals) or any(
                    p[0].startswith(name) for p in patterns) or any(fnmatch.fnmatchcase(name + "x", a) for a in allowed)
                if not ok:
                    problems.append(f"{path}:{l.line}: no identifier in App/ {'starts with' if op == 'BEGINSWITH' else 'is'} \"{name}\"")
    if problems:
        problems.append("Renamed in the app? Rename it in the test. Built in a way this check can't see, or absent on purpose? "
                        "Add it to scripts/check/ui-ids-allowed.txt with the reason.")
    return Outcome(problems, f"{count} uses")


# MARK: 4. Design-token ratchet

COLOURS = "red|orange|yellow|green|mint|teal|cyan|blue|indigo|purple|pink|brown|white|gray|black"
TEXT_STYLES = "largeTitle|title|title2|title3|headline|subheadline|body|callout|footnote|caption|caption2"
RULES = collections.OrderedDict([
    ("raw-font", (r"\bFont\.(?:system|custom|" + TEXT_STYLES + r")\b|\.font\(\s*\.(?:system|custom|" + TEXT_STYLES + r")\b|\b(?:UI|NS)Font\b",
                  "a font that isn't a design token. Use `.mText`")),
    ("raw-colour", (r"\bColor\(\s*(?:red|white|hue|hex|uiColor|nsColor|cgColor)\s*:|\bColor\(\s*\.(?:sRGB|displayP3)|\bColor\.(?:" + COLOURS + r"|primary|secondary|accentColor)\b"
                    r"|\b(?:UI|NS|Platform)Color\b\s*[.(]|\.(?:foregroundStyle|foregroundColor|fill|background|tint|stroke|strokeBorder|border|shadow)\(\s*(?:color:\s*)?\.(?:"
                    + COLOURS + r"|primary|secondary|tertiary|quaternary)\b", "a colour that isn't a design token. Use `DS.token`")),
    ("legacy-ds", (r"\bDS\.(?:surface|text|type|accent|line)\b", "the old DS groups. Use `DS.token` and `.mText`")),
    ("raw-radius", (r"\bcornerRadius:\s*(?:[\w.]+\s*\?\s*)?\d", "a corner radius written as a number. Use `DS.radius`")),
    ("size-class", (r"\bhorizontalSizeClass\b", "horizontalSizeClass. Use `WidthClass`")),
    ("legacy-type", (r"\b(?:struct|class|enum|actor|protocol|typealias)\s+(?:WS|DS)[A-Z]\w*", "a new WS*/DS* type. Use or add an `M*` component")),
    ("motion", (None, "an animation of its own. Use `DS.motion` (App/DesignSystem/Motion.swift): it checks Reduce Motion")),
    ("test-hook", (r"\bprocessInfo\s*\.\s*(?:environment|arguments)\b|\bCommandLine\s*\.\s*arguments\b",
                   "a launch-flag read outside Platform/TestHooks.swift and Debug/")),
])


def balanced(code, at):
    """The text from the "(" at `at` to its match."""
    depth = 0
    for i in range(at, len(code)):
        depth += {"(": 1, ")": -1}.get(code[i], 0)
        if depth == 0:
            return code[at:i + 1]
    return code[at:]


def hits(code, rule):
    if rule != "motion":
        return [m.start() for m in re.finditer(RULES[rule][0], code)]
    out = []
    for m in re.finditer(r"\bwithAnimation\b|\.(?:animation|transition)(?=\()", code):
        if code[:m.start()].endswith("TimelineView("):
            continue
        call = balanced(code, m.end()) if code[m.end():m.end() + 1] == "(" else ""
        if not re.search(r"\bDS\.motion\.\w|^\(nil\b", call):
            out.append(m.start())
    return out


def count_bypasses(root):
    counts, places = {}, {}
    for path in swift_files(root, "App"):
        if path.startswith("App/Debug/") or path.endswith("Tokens.generated.swift"):
            continue
        code, _ = scan(read(os.path.join(root, path)))
        for rule in RULES:
            if rule == "test-hook" and path == "App/Platform/TestHooks.swift":
                continue
            found = hits(code, rule)
            if found:
                counts[rule, path] = len(found)
                places[rule, path] = [line_of(code, i) for i in found]
    return counts, places


BASELINE = os.path.join(HERE, "token-baseline.tsv")


def read_baseline(path):
    out = {}
    for line in read(path).split("\n"):
        if line and not line.startswith("#"):
            rule, file, n = line.split("\t")
            out[rule, file] = int(n)
    return out


def check_tokens(root, baseline=None):
    saved = read_baseline(baseline or BASELINE)
    counts, places = count_bypasses(root)
    known_files = {f for _, f in saved}
    problems = []
    for rule, (_, what) in RULES.items():
        now, was = sum(n for (r, _), n in counts.items() if r == rule), sum(n for (r, _), n in saved.items() if r == rule)
        for (r, file), n in sorted(counts.items()):
            before = saved.get((r, file), 0)
            if r != rule or n <= before:
                continue
            # Code moved into a new file is fine as long as the app as a whole has no more than before.
            if file not in known_files and now <= was:
                continue
            lines = places[r, file]
            problems.append(f"{file}: {rule} went from {before} to {n}: {what}. Lines {', '.join(map(str, lines[:12]))}{', …' if len(lines) > 12 else ''}")
    lower = sum(1 for k, n in saved.items() if counts.get(k, 0) < n)
    totals = ", ".join(f"{r} {sum(n for (x, _), n in counts.items() if x == r)}" for r in RULES)
    if lower and not problems:
        totals += f". {lower} counts went down: run scripts/check.sh --update-baseline to keep the gain"
    return Outcome(problems, totals)


def update_baseline(root, allow_increase):
    counts, _ = count_bypasses(root)
    if os.path.exists(BASELINE) and not allow_increase:
        problems = check_tokens(root).problems
        if problems:
            print("\n".join(problems))
            print("Some counts went up, so the baseline was not changed. Use design tokens instead. "
                  "If the increase is right, add --allow-increase and say why in the commit.")
            return 1
    order = list(RULES)
    with open(BASELINE, "w") as f:
        f.write("# Design-token bypasses per file. Counts may only go down. Written by scripts/check.sh --update-baseline.\n")
        for (rule, file), n in sorted(counts.items(), key=lambda x: (order.index(x[0][0]), x[0][1])):
            f.write(f"{rule}\t{file}\t{n}\n")
    print(f"Wrote {os.path.relpath(BASELINE, root)}")
    return 0


# MARK: 5. The generated Xcode project knows every file

def check_project(root):
    project = os.path.join(root, "Margin.xcodeproj", "project.pbxproj")
    if not os.path.exists(project):
        return Outcome([], f"{SKIPPED}: no Margin.xcodeproj here (it is generated by xcodegen on a Mac)")
    text = read(project)
    missing = [f for f in swift_files(root, "App", "MarginUITests", "MarginMacUITests", "MarginIntegrationTests")
               if not re.search(r"(?<![\w+-])" + re.escape(os.path.basename(f)) + r"(?![\w+-])", text)]
    return Outcome([f"{f} is not in Margin.xcodeproj. Run: xcodegen generate" for f in missing], "")


CHECKS = collections.OrderedDict([
    ("Swift syntax", check_syntax), ("No UI imports in MarginCore", check_core_imports), ("UI-test identifiers", check_ui_ids),
    ("Design tokens", check_tokens), ("Xcode project", check_project)])


# MARK: Self-test

def self_test(root):
    """Copies the sources, breaks one thing per case, and checks that exactly the right check notices."""
    def edit(path, old, new):
        def go(top):
            full = os.path.join(top, path)
            text = read(full) if os.path.exists(full) else ""
            assert old in text, f"self-test is out of date: {old!r} not in {path}"
            with open(full, "w") as f:
                f.write(text.replace(old, new, 1) if old else text + new)
        return go

    def add(path, text):
        return edit(path, "", text)

    new_view = 'import SwiftUI\nstruct Bad: View { var body: some View { Text("Hi").%s } }\n'
    cases = [
        ("clean copy", None, lambda top: None),
        ("a missing brace", "Swift syntax", add("App/SelfTest.swift", "func broken() {\n")),
        ("import UIKit in MarginCore", "No UI imports in MarginCore", add("MarginCore/Sources/MarginCore/SelfTest.swift", "@preconcurrency import UIKit\n")),
        ("the words in a comment only", None, add("MarginCore/Sources/MarginCore/SelfTest.swift", "// never:\n/*\nimport UIKit\n*/\n")),
        ("an id renamed in the app", "UI-test identifiers", edit("App/Library/HomePage.swift", '"quickCreateNotebook"', '"quickCreateDocument"')),
        ("a test that queries an unknown id", "UI-test identifiers", add("MarginUITests/SelfTest.swift", 'import XCTest\n@MainActor func f(_ app: XCUIApplication) { app.buttons["toolOptionsGone"].tap() }\n')),
        ("an unknown id in a predicate", "UI-test identifiers", add("MarginUITests/SelfTest.swift", "let p = \"identifier BEGINSWITH 'nothingLikeThis_'\"\n")),
        ("a raw font", "Design tokens", add("App/SelfTest.swift", new_view % "font(.system(size: 12))")),
        ("a raw colour", "Design tokens", add("App/SelfTest.swift", new_view % "foregroundStyle(.red)")),
        ("a legacy DS group", "Design tokens", add("App/SelfTest.swift", new_view % "font(DS.type.section)")),
        ("a corner radius as a number", "Design tokens", add("App/SelfTest.swift", new_view % "clipShape(RoundedRectangle(cornerRadius: 12))")),
        ("horizontalSizeClass", "Design tokens", add("App/SelfTest.swift", "import SwiftUI\nstruct Bad { @Environment(\\.horizontalSizeClass) var s }\n")),
        ("a new DS type", "Design tokens", add("App/SelfTest.swift", "struct DSBad {}\n")),
        ("an animation without Reduce Motion", "Design tokens", add("App/SelfTest.swift", new_view % "transition(.opacity)")),
        ("a launch flag read outside TestHooks", "Design tokens", add("App/SelfTest.swift", 'import Foundation\nlet bad = ProcessInfo.processInfo.environment["X"]\n')),
        ("one more raw font in an old file", "Design tokens", add("App/Library/HomePage.swift", "\nprivate let selfTestFont = Font.system(size: 3)\n")),
        ("a file missing from the project", "Xcode project", add("Margin.xcodeproj/project.pbxproj", "// no files here\n")),
    ]

    def run(case):
        title, expected, change = case
        with tempfile.TemporaryDirectory(prefix="margin-check-") as top:
            top = os.path.realpath(top)
            for folder in ("App", "MarginCore/Sources", "MarginUITests"):
                shutil.copytree(os.path.join(root, folder), os.path.join(top, folder), ignore=lambda d, n: [x for x in n if not (x.endswith(".swift") or os.path.isdir(os.path.join(d, x)))])
            os.makedirs(os.path.join(top, "Margin.xcodeproj"), exist_ok=True)
            change(top)
            red = {}
            for name, check in CHECKS.items():
                problems = check(top).problems
                if problems:
                    red[name] = problems[0]
        return title, expected, red

    bad = 0
    with concurrent.futures.ThreadPoolExecutor(6) as pool:
        for title, expected, red in pool.map(run, cases):
            ok = list(red) == ([expected] if expected else [])
            bad += not ok
            print(f"{'✔' if ok else '✘'} {title}: " + (f"{expected} fails: {red.get(expected, 'NO')}" if expected else "all pass")
                  + ("" if ok else f"   GOT {red}"), flush=True)
    print(f"\nSelf-test: {len(cases) - bad} of {len(cases)} cases behave")
    return 1 if bad else 0


# MARK: Main

def main():
    args = set(sys.argv[1:])
    unknown = args - {"--fast", "--update-baseline", "--allow-increase", "--self-test"}
    if unknown or args & {"-h", "--help"}:
        print("usage: scripts/check.sh [--fast | --self-test | --update-baseline [--allow-increase]]")
        return 2
    root = os.path.dirname(os.path.dirname(HERE))
    if "--self-test" in args:
        return self_test(root)
    if "--update-baseline" in args:
        return update_baseline(root, "--allow-increase" in args)

    started, failed = time.time(), []
    core = None
    if "--fast" not in args and sys.platform == "linux" and shutil.which("docker"):
        core = tempfile.TemporaryFile("w+")
        core_run = subprocess.Popen([os.path.join(root, "scripts/linux-core/test.sh"), "--root", root], stdout=core, stderr=subprocess.STDOUT)

    def timed(check):
        t = time.time()
        try:
            return check(root), time.time() - t
        except Exception as e:   # a check that breaks has not passed
            return Outcome([f"the check itself failed: {type(e).__name__}: {e}"], ""), time.time() - t

    with concurrent.futures.ThreadPoolExecutor(len(CHECKS)) as pool:
        for name, (outcome, seconds) in zip(CHECKS, pool.map(timed, CHECKS.values())):
            if outcome.problems:
                failed.append(name)
                print(f"✘ {name}")
                for p in outcome.problems[:40]:
                    print(f"    {p}")
                if len(outcome.problems) > 40:
                    print(f"    … and {len(outcome.problems) - 40} more")
            elif outcome.note.startswith(SKIPPED):
                print(f"- {name} {outcome.note}")
            else:
                print(f"✔ {name} ({outcome.note + ', ' if outcome.note else ''}{seconds:.1f} s)")
            sys.stdout.flush()

    if core:
        print("… MarginCore tests on Linux", flush=True)
        code = core_run.wait()
        core.seek(0)
        lines = core.read().strip().split("\n")
        if code:
            failed.append("MarginCore tests on Linux")
            print("✘ MarginCore tests on Linux")
        else:
            print("✔ MarginCore tests on Linux")
        for l in lines[-60:] if code else [l for l in lines if l.startswith(("Tests:", "Excluded", "Note"))]:
            print(f"    {l}")
    elif "--fast" in args:
        print("- MarginCore tests skipped: --fast")
    elif sys.platform == "darwin":
        print("- MarginCore tests skipped: on a Mac run `scripts/heavy.sh swift test -j 4` in MarginCore")
    else:
        print("- MarginCore tests skipped: no docker here")
    print(f"\n{'FAILED: ' + ', '.join(failed) if failed else 'PASSED'} in {time.time() - started:.0f} s")
    return 1 if failed else 0


if __name__ == "__main__":
    sys.exit(main())
