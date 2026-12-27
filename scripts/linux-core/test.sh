#!/bin/bash
# MarginCore's tests on Linux, in a Swift 6.2 container. See README.md.
#   scripts/linux-core/test.sh                    build and run everything that can run here
#   scripts/linux-core/test.sh --filter X         only tests whose name matches the regex X (repeatable)
#   scripts/linux-core/test.sh --build            compile only (sources and tests)
#   scripts/linux-core/test.sh --list             list the tests, with the excluded ones marked
# It tests the worktree you run it from, so one copy of this script serves every worktree on the machine.
exec python3 -B "$(dirname "$(readlink -f "$0")")/run.py" "$@"
