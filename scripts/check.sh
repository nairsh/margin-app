#!/bin/bash
# Fast checks before you commit. No Mac or simulator needed.
#   scripts/check.sh                    everything; on Linux with docker also MarginCore's tests (scripts/linux-core)
#   scripts/check.sh --fast             only the static checks (a few seconds)
#   scripts/check.sh --update-baseline  after removing design-token bypasses: lower the saved counts
#   scripts/check.sh --self-test        proves each static check fails on bad input
# What each check does, and what to do when it fails: scripts/check/README.md
exec python3 -B "$(dirname "$0")/check/check.py" "$@"
