# MarginCore on Linux

`scripts/linux-core/test.sh` compiles `MarginCore` and runs its tests on the Linux server, in a Swift 6.2 container. No Mac needed.

```sh
scripts/linux-core/test.sh                   # build, run everything that can run here
scripts/linux-core/test.sh --filter Search   # only matching tests (regex, repeatable)
scripts/linux-core/test.sh --build           # compile only
scripts/linux-core/test.sh --list            # test names, excluded ones marked
MARGIN_UNDO_RUNS=500 scripts/linux-core/test.sh --filter undoBesideAnotherDevice   # with a test setting
```

Every `MARGIN_*` variable reaches the tests (`MARGIN_SYNC_SEEDS`, `MARGIN_SYNC_MIX`, `MARGIN_UNDO_RUNS`, ...). The run prints the ones it passed on, and the lines in which the seeded tests (`[sync]`, `[undo]`) say what they ran.

Run it from any worktree, by its full path if that branch doesn't have the script. It exits nonzero on a compile error, a failed, crashed or hung test, a test with no result, or when nothing ran. The build folder is `.build/linux-core` in the tested worktree (gitignored). A run is limited to 6 CPUs (`LINUX_CORE_JOBS=4` for fewer) and 10 GB.

**A pass here is not a pass on a Mac.** The Mac's `swift test` stays the final check.

## How it works

- `prepare.py` copies the sources and tests into a generated package. The originals are never changed. The copies differ only where Linux Swift needs it: `x as NSData` casts, `import Darwin`, `@MainActor` XCTest methods, and the type annotations in `slow_lines.py`.
- `shims/` holds small modules named after Apple's. Three kinds:
  - **Real:** geometry (`CGAffineTransform`, `CGPath` with its boxes and hit tests), SHA-256 (OpenSSL), DEFLATE and LZFSE compression, SQLite with FTS5.
  - **Crash if used** (`appleOnly`): drawing, real PDFs, fonts, images, OCR. They never return a made-up value.
  - **Blank PDFs only:** a PDF of empty pages can be written and read back, as fixture data for sync and storage tests.
- `excluded-tests.txt` names every test that needs one of the crashing parts, with the reason. The run prints how many there are.

- `timing-tests.txt` names the tests with a wall-clock limit. They run last, one at a time, with up to 3 attempts; every retry is printed.

## When it goes red

- **`APPLE-ONLY: ...`:** the test reached a crashing stub. If it really needs Apple's code, add its name to `excluded-tests.txt`.
- **A name doesn't exist on Linux:** add it to `shims/`: real behaviour, or `appleOnly()`. `shims/InTarget` is for things missing from Foundation.
- **Anything else:** treat it as a real failure.

## Not covered

- `MarginCloud` (CloudKit) and its tests, and everything in `App/`.
- Known differences: Linux Foundation, ICU and SQLite versions are not Apple's; the outline of an arc or a stroked line has other points (same area); `Logger` output is dropped unless `MARGIN_LINUX_LOG` is set; tests run in several processes, not one; benchmark timings mean nothing here.
