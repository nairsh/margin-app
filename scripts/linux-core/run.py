#!/usr/bin/env python3
"""Builds and runs MarginCore's tests in a container. Use it through test.sh; how it works is in README.md."""
import argparse, collections, fcntl, hashlib, json, os, queue, re, shutil, signal, subprocess, sys, threading, time

HERE = os.path.dirname(os.path.abspath(__file__))
MODULE = "MarginCoreTests."
SETTINGS = {k: v for k, v in sorted(os.environ.items()) if k.startswith("MARGIN_")}   # test settings: into the container
JOBS, MEMORY = int(os.environ.get("LINUX_CORE_JOBS", min(6, os.cpu_count() or 6))), "10g"          # up to five worktrees run this at once on a 20-thread, 61 GB machine
BATCH, TEST_TIMEOUT = 25, 300    # tests per process; seconds before a process counts as hung
ATTEMPTS = 3                     # only for timing-tests.txt


def say(text=""):
    print(text, flush=True)


def die(text):
    sys.exit(f"linux-core: {text}")


def find_root(given):
    top = given or subprocess.run(["git", "rev-parse", "--show-toplevel"], capture_output=True, text=True).stdout.strip()
    if not given and not os.path.isdir(os.path.join(top, "MarginCore", "Sources")):
        top = os.path.dirname(os.path.dirname(HERE))
    top = os.path.realpath(top)
    if not os.path.isdir(os.path.join(top, "MarginCore", "Sources")):
        die(f"no MarginCore in {top}")
    return top


def ensure_image():
    dockerfile = open(os.path.join(HERE, "Dockerfile"), "rb").read()
    tag = "margin-linux-core:" + hashlib.sha256(dockerfile).hexdigest()[:12]
    have = lambda: subprocess.run(["docker", "image", "inspect", tag], capture_output=True).returncode == 0
    if have():
        return tag
    with open(f"/tmp/margin-linux-core-{os.getuid()}.lock", "w") as lock:   # one image build per machine
        fcntl.flock(lock, fcntl.LOCK_EX)
        if not have():
            say("Building the container image (once per machine)...")
            r = subprocess.run(["docker", "build", "-t", tag, "-"], input=dockerfile, capture_output=True)
            if r.returncode:
                die("the image build failed:\n" + r.stderr.decode()[-3000:])
    return tag


def read_excluded(root):
    """name -> reason, from this script's list and the tested worktree's own copy."""
    out = {}
    for folder in {HERE, os.path.join(root, "scripts", "linux-core")}:
        path = os.path.join(folder, "excluded-tests.txt")
        reason = None
        for n, line in enumerate(open(path, encoding="utf-8") if os.path.exists(path) else [], 1):
            line = line.strip()
            if line.startswith("## "):
                reason = line[3:]
            elif line and not line.startswith("#"):
                if not reason:
                    die(f"{path}:{n}: '{line}' has no '## reason' line above it")
                out[line] = reason
    return out


def read_timing():
    with open(os.path.join(HERE, "timing-tests.txt"), encoding="utf-8") as f:
        return {l.strip() for l in f if l.strip() and not l.startswith("#")}


class Container:
    def __init__(self, image, root, base):
        self.name = "margin-linux-core-" + hashlib.sha256(root.encode()).hexdigest()[:12]
        self.pkg = os.path.join(base, "pkg")
        # The build lock is held, so a container with this name is left over from a killed run.
        subprocess.run(["docker", "rm", "-f", self.name], capture_output=True)
        r = subprocess.run(["docker", "run", "-d", "--rm", "--init", "--name", self.name, "-u", f"{os.getuid()}:{os.getgid()}",
                            "--network", "none", "--cpus", str(JOBS), "--memory", MEMORY, "--memory-swap", MEMORY,
                            *[x for k, v in SETTINGS.items() for x in ("-e", f"{k}={v}")],
                            "-e", "HOME=/tmp", "-e", "SWIFT_BACKTRACE=enable=no", "--tmpfs", "/tmp:exec,mode=1777,size=3g",
                            "-v", f"{root}:{root}:ro", "-v", f"{base}:{base}", "-w", self.pkg, image, "sleep", "7200"],
                           capture_output=True, text=True)
        if r.returncode:
            die("could not start the container: " + r.stderr.strip())

    def command(self, *args):
        return ["docker", "exec", self.name, *args]

    def stop(self):
        subprocess.run(["docker", "rm", "-f", self.name], capture_output=True)


def original_place(path, number):
    """A line in a copied source file -> the worktree's file and line (prepare.py puts a #sourceLocation line first)."""
    try:
        with open(path, encoding="utf-8") as f:
            text = f.read().split("\n")
    except OSError:
        return path, number, None
    m = re.match(r'#sourceLocation\(file: "(.*)", line: 1\)', text[0])
    source = text[number - 1].strip() if 0 < number <= len(text) else None
    return (m[1], number - 1, source) if m else (path, number, source)


def build_errors(lines):
    """[(message, source line or None)], each error once, from the compiler's output."""
    found = {}
    for i, line in enumerate(lines):
        # Errors in code that a macro wrote (#expect, #require, @Test) name the expansion, not a file.
        m = re.match(r"(/.*?|<unknown>|macro expansion \S+?|@__swiftmacro\S+?):(\d+)(?::\d+)?: error: (.*)", line)
        if not m:
            continue
        place, number, message = m[1], int(m[2]), m[3]
        if place.startswith("/"):
            # Read the line from the file: the compiler's own excerpt counts prepare.py's extra first line.
            found.setdefault(line, original_place(place, number)[2])
            continue
        # The file and line that used the macro are in a note just below.
        for note in lines[i + 1:i + 8]:
            origin = re.search(r"`- (/.*?):(\d+):(\d+): note: expanded code originates here", note)
            if origin:
                path, at, source = original_place(origin[1], int(origin[2]))
                found.setdefault(f"{path}:{at}:{origin[3]}: error: {message} (in {place})", source)
                break
        else:
            found.setdefault(line, None)
    return list(found.items())


def build(box, base, root):
    log = os.path.join(base, "build.log")
    started = time.time()
    with open(log, "w") as out:
        code = subprocess.run(box.command("swift", "build", "--build-tests", "-j", str(JOBS), "--scratch-path", os.path.join(base, "build")),
                              stdout=out, stderr=subprocess.STDOUT).returncode
    text = open(log, errors="replace").read()
    if code == 0:
        say(f"Build: OK in {time.time() - started:.0f} s")
        return
    lines = text.split("\n")
    errors = build_errors(lines)
    for message, source in errors[:40]:
        say(message.replace(root + "/", ""))
        if source:
            say("    " + source)
    if not errors:
        say("\n".join(lines[-30:]))
    count = f"{len(errors)} errors" if errors else "no error line recognised, see above and the log,"
    say(f"\nBUILD FAILED: {count} in {time.time() - started:.0f} s. Full log: {log}")
    say("If the code is right for Apple but the name is missing on Linux, add it to scripts/linux-core/shims (see README.md).")
    raise SystemExit(1)


def list_tests(box, base):
    cache, binary = os.path.join(base, "tests.txt"), os.path.join(base, "build/debug/MarginCoreLinuxPackageTests.xctest")
    if not os.path.exists(cache) or os.path.getmtime(cache) < os.path.getmtime(binary):
        r = subprocess.run(box.command("swift", "test", "list", "--skip-build", "--scratch-path", os.path.join(base, "build")), capture_output=True, text=True)
        names = [l for l in r.stdout.split("\n") if l.startswith(MODULE)]
        if r.returncode or not names:
            die("could not list the tests:\n" + r.stderr[-3000:])
        with open(cache, "w") as f:
            f.write("\n".join(names))
    return [l[len(MODULE):] for l in open(cache).read().split("\n")]


Result = collections.namedtuple("Result", "status seconds detail")   # status: passed, failed, skipped, crashed


def is_xctest(name):
    return not name.endswith(")")


def run_process(box, base, names, serial, root):
    """Runs tests in one process. Returns {name: Result}; a test with no result is missing from it. Also the output."""
    binary = os.path.join(base, "build/debug/MarginCoreLinuxPackageTests.xctest")
    results, issues, starts, last_end = {}, collections.defaultdict(list), {}, 0
    if is_xctest(names[0]):
        cmd = [binary, ",".join(MODULE + n for n in names)]
    else:
        events = os.path.join(base, "events", f"{serial}.json")
        pattern = "^" + re.escape(MODULE) + "(" + "|".join(re.escape(n) for n in names) + ")(/|$)"
        cmd = [binary, "--testing-library", "swift-testing", "--filter", pattern.replace("\\ ", " "),
               "--event-stream-output-path", events, "--event-stream-version", "0"]
    r = subprocess.run(box.command("timeout", "-k", "5", str(TEST_TIMEOUT), *cmd), capture_output=True, text=True, errors="replace")
    output = r.stdout + r.stderr
    if r.returncode in (124, 137):
        output += f"\nTIMEOUT after {TEST_TIMEOUT} s"
    if is_xctest(names[0]):
        for m in re.finditer(r"^Test Case '([\w.]+)\.(\w+)' (passed|failed|skipped) \(([\d.]+) seconds", output, re.M):
            name = f"{m[1]}/{m[2]}"
            errors = [l for l in output.split("\n") if "error:" in l and f"{m[1]}.{m[2]}" in l]
            results[name] = Result(m[3], float(m[4]), "\n".join(errors))
    else:
        try:
            lines = open(events).read().split("\n")
        except FileNotFoundError:
            lines = []
        for line in lines:
            try:
                record = json.loads(line)
            except ValueError:
                continue   # empty, or cut off by a crash
            p = record["payload"]
            if record["kind"] != "event" or "testID" not in p:
                continue
            m = re.match(re.escape(MODULE) + r"(.*\))/[^/]+\.swift:\d+:\d+$", p["testID"])
            if not m:
                continue   # a suite
            name, at, kind = m[1], p["instant"]["absolute"], p["kind"]
            text = "\n".join(x["text"] for x in p.get("messages", []))
            if kind == "testStarted":
                starts[name] = at
            elif kind == "testSkipped":
                results[name] = Result("skipped", 0, text)
            elif kind == "issueRecorded" and not p["issue"].get("isKnown"):
                where = p["issue"].get("sourceLocation") or {}
                path = where.get("_filePath", where.get("fileID", "?")).replace(os.path.join(base, "pkg") + "/", "MarginCore/").replace(root + "/", "")
                issues[name].append(f"{path}:{where.get('line', '?')}: {text}")
            elif kind == "testEnded":
                symbols = {x["symbol"] for x in p.get("messages", [])}
                failed = bool(issues[name]) or "fail" in symbols
                # Main-actor tests all "start" at once and then queue, so count from the previous end.
                seconds, last_end = at - max(starts.get(name, at), last_end), at
                results[name] = Result("failed" if failed else "passed", seconds, "\n".join(issues[name]) or (text if failed else ""))
        for name, found in issues.items():
            if name not in results:
                results[name] = Result("failed", 0, "\n".join(found))
    results = {n: x for n, x in results.items() if n in names}
    if r.returncode and all(x.status in ("passed", "skipped") for x in results.values()) and len(results) == len(names):
        # Every test reported success but the process did not: never call that green.
        results[names[-1]] = Result("failed", 0, f"the test process exited with {r.returncode}\n{output[-1500:]}")
    return results, output


def run_all(box, base, names, root):
    shutil.rmtree(os.path.join(base, "events"), ignore_errors=True)
    os.makedirs(os.path.join(base, "events"))
    timings_path = os.path.join(base, "timings.json")
    try:
        timings = json.load(open(timings_path))
    except (OSError, ValueError):
        timings = {"replicasConvergeUnderRandomEditsAndDelivery()": 60}   # by far the longest: start it first
    timing = read_timing()
    timed, names = [n for n in names if n in timing], [n for n in names if n not in timing]
    # Slow tests (known from the last run) go first and alone; the rest in batches, so the six processes finish together.
    slow = sorted((n for n in names if timings.get(n, 0) > 1 and not is_xctest(n)), key=lambda n: -timings[n])
    rest = [n for n in names if n not in set(slow) and not is_xctest(n)]
    xct = [n for n in names if is_xctest(n)]
    size = min(BATCH, max(1, -(-len(rest) // JOBS)))
    batches = [[n] for n in slow] + ([xct] if xct else []) + [rest[i:i + size] for i in range(0, len(rest), size)]
    work, results, lock, serial = queue.Queue(), {}, threading.Lock(), iter(range(10 ** 9))
    for b in batches:
        work.put(b)

    def worker():
        while True:
            try:
                batch = work.get_nowait()
            except queue.Empty:
                return
            with lock:
                number = next(serial)
            try:
                found, output = run_process(box, base, batch, number, root)
            except Exception as e:   # a bug here must not look like a pass
                found, output = {}, f"{type(e).__name__}: {e}"
            missing = [n for n in batch if n not in found]
            if missing and len(batch) > 1:
                for n in missing:     # one crash takes the whole process down: find out which test it was
                    work.put([n])
            elif missing:
                why = re.search(r"APPLE-ONLY: .*", output)
                found[missing[0]] = Result("crashed", 0, why[0] if why else "no result. Last output:\n" + output[-1500:])
            with lock:
                results.update(found)
                if SETTINGS:   # what the seeded tests say they ran, and benchmark results
                    for l in re.findall(r"^\[(?:undo|sync|bench)\] .*", output, re.M):
                        say(l)

    while not work.empty():   # re-queued tests can arrive after a worker has left
        threads = [threading.Thread(target=worker, daemon=True) for _ in range(min(JOBS, work.qsize()))]
        for t in threads:
            t.start()
        for t in threads:
            t.join()
    retried = []   # (name, attempts, why the first one failed)
    for name in timed:   # nothing else of ours is running now
        for attempt in range(1, ATTEMPTS + 1):
            found, output = run_process(box, base, [name], next(serial), root)
            result = found.get(name) or Result("crashed", 0, "no result. Last output:\n" + output[-1500:])
            if result.status == "crashed" and output.endswith(f"\nTIMEOUT after {TEST_TIMEOUT} s"):
                # A busy server can cause this too, so it gets the other attempts. A real crash never does.
                result = Result("failed", TEST_TIMEOUT, f"no result after {TEST_TIMEOUT} s")
            if attempt == 1:
                first = result
            if result.status != "failed":
                break
        if first.status == "failed" and result.status == "passed":
            retried.append((name, attempt, first.detail.split("\n")[0]))
        elif result.status == "failed":
            result = result._replace(detail=f"{result.detail}\n(failed {ATTEMPTS} times, running alone)")
        results[name] = result
    timings.update({n: round(r.seconds, 3) for n, r in results.items()})
    with open(timings_path, "w") as f:
        json.dump(timings, f)
    return results, retried


def main():
    ap = argparse.ArgumentParser(prog="scripts/linux-core/test.sh", description="MarginCore's tests on Linux (see scripts/linux-core/README.md)")
    ap.add_argument("--filter", action="append", default=[], metavar="REGEX", help="only tests whose name matches (repeatable)")
    ap.add_argument("--build", action="store_true", help="compile only")
    ap.add_argument("--list", action="store_true", help="list the tests, excluded ones marked")
    ap.add_argument("--root", help="the worktree to test (default: the one you are in)")
    args = ap.parse_args()
    if sys.platform != "linux":
        die("this is for Linux. On a Mac run: cd MarginCore && swift test")
    if not shutil.which("docker"):
        die("docker is needed")
    try:
        filters = [re.compile(f) for f in args.filter]
    except re.error as e:
        die(f"bad --filter: {e}")
    signal.signal(signal.SIGTERM, lambda *_: sys.exit(143))
    started = time.time()
    root = find_root(args.root)
    base = os.path.join(root, ".build", "linux-core")
    os.makedirs(base, exist_ok=True)
    image = ensure_image()
    lock = open(os.path.join(base, "lock"), "w")
    try:
        fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
    except BlockingIOError:
        say("Waiting: another linux-core run is using this worktree...")
        fcntl.flock(lock, fcntl.LOCK_EX)
    say(f"Testing {root}")
    if SETTINGS:
        say("Settings: " + " ".join(f"{k}={v}" for k, v in SETTINGS.items()))

    # Modules of removed targets would linger in the build folder and still be importable: start clean when targets change.
    with open(os.path.join(HERE, "Package.swift.in"), "rb") as f:
        stamp = image + hashlib.sha256(f.read()).hexdigest()
    stamp_path = os.path.join(base, "stamp")
    if not os.path.exists(stamp_path) or open(stamp_path).read() != stamp:
        shutil.rmtree(os.path.join(base, "build"), ignore_errors=True)
        with open(stamp_path, "w") as f:
            f.write(stamp)
    os.makedirs(os.path.join(base, "build"), exist_ok=True)
    subprocess.run([sys.executable, "-B", os.path.join(HERE, "prepare.py"), root, os.path.join(base, "pkg")], check=True)

    box = Container(image, root, base)
    try:
        build(box, base, root)
        if args.build:
            return 0
        tests, excluded = list_tests(box, base), read_excluded(root)
        chosen = [t for t in tests if not filters or any(f.search(MODULE + t) for f in filters)]
        out = [t for t in chosen if t in excluded]
        if args.list:
            for t in chosen:
                say(f"{t}    EXCLUDED: {excluded[t]}" if t in excluded else t)
            say(f"{len(chosen)} tests, {len(out)} excluded")
            return 0
        run = [t for t in chosen if t not in excluded]
        ran_at = time.time()
        results, retried = run_all(box, base, run, root) if run else ({}, [])
    finally:
        box.stop()

    by = collections.defaultdict(list)
    for t in run:
        by[results[t].status if t in results else "crashed"].append(t)
    for t in by["failed"] + by["crashed"]:
        r = results.get(t)
        say(f"\n✘ {t} {r.status if r else 'crashed: no result'}")
        for line in (r.detail if r else "").split("\n"):
            say(f"    {line}")
    bad = len(by["failed"]) + len(by["crashed"])
    say(f"\nTests: {len(run)} selected, {len(by['passed'])} passed, {len(by['failed'])} failed, {len(by['crashed'])} crashed, "
        f"{len(by['skipped'])} skipped by their own condition. {time.time() - ran_at:.0f} s")
    say(f"Excluded on Linux: {len(out)} of {len(chosen)} (they need a Mac; names and reasons in scripts/linux-core/excluded-tests.txt)")
    for t, attempts, why in retried:
        say(f"Note: {t} missed its time limit first and passed on attempt {attempts}, alone: {why}")
    if filters:
        for t in out:
            say(f"    not run: {t}: {excluded[t]}")
    if not filters:
        stale = [t for t in excluded if t not in tests]
        if stale:
            say(f"Note: {len(stale)} excluded names match no test here (renamed or removed?): {', '.join(stale)}")
    ok = bad == 0 and len(by["passed"]) > 0
    if not bad and not by["passed"]:
        say("Nothing ran, so this is not a pass.")
    say(f"{'PASSED' if ok else 'FAILED'} in {time.time() - started:.0f} s")
    return 0 if ok else 1


if __name__ == "__main__":
    sys.exit(main())
