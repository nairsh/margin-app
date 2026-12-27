#!/bin/bash
# One command for builds and tests that follows AGENTS.md "Machine limits". Mac only.
#   scripts/build.sh core [swift test options]   MarginCore tests, e.g. core --filter Search
#   scripts/build.sh ios                         build the app for the iOS Simulator
#   scripts/build.sh mac                         build the app for macOS
#   scripts/build.sh uitest-build                build the app and the UI tests for the iOS Simulator, run nothing
#   scripts/build.sh ui <Class|Class/test>... [--no-build]
#                                                run these iPad UI tests (through scripts/ui-affected.sh --only)
#
# Everything runs under scripts/heavy.sh (one heavy job at a time) with at most 4 jobs. The app is built in .build/dd,
# like ui-affected.sh and ui-shot.sh do. ios, mac and uitest-build run `xcodegen generate` first and compile for Apple
# silicon only: without ARCHS a generic destination compiles everything for Intel as well.
set -eu
ROOT=$(cd "$(dirname "$0")/.." && pwd)
cd "$ROOT"

usage() { sed -n '2,8p' "$ROOT/scripts/build.sh"; }

what=${1:-}; [ $# -eq 0 ] || shift
case $what in
    core) cd MarginCore; exec "$ROOT/scripts/heavy.sh" swift test -j 4 "$@" ;;
    ui)
        tests=; nobuild=
        for arg in "$@"; do
            case $arg in
                --no-build) nobuild=--no-build ;;
                -*) usage >&2; exit 2 ;;
                *) tests="${tests:+$tests,}$arg" ;;
            esac
        done
        [ -n "$tests" ] || { echo "build.sh: ui needs test names (to pick them from your diff: scripts/ui-affected.sh --run)" >&2; exit 2; }
        # Not wrapped in heavy.sh here: ui-affected.sh takes the lock itself, for the build and for each chunk of tests.
        # It also deletes the result bundles, skips test diagnostics and shuts the simulator down.
        exec scripts/ui-affected.sh --only "$tests" $nobuild ;;
    ios|mac|uitest-build) [ $# -eq 0 ] || { usage >&2; exit 2; } ;;
    -h|--help) usage; exit 0 ;;
    *) usage >&2; exit 2 ;;
esac

# Take the lock first: heavy.sh may link .build to another disk, so nothing may create .build before it.
scripts/heavy.sh --held || exec scripts/heavy.sh "$ROOT/scripts/build.sh" "$what"

xcodegen generate -q
destination='generic/platform=iOS Simulator'; action=build
case $what in
    mac) destination='generic/platform=macOS' ;;
    uitest-build) action=build-for-testing ;;
esac
exec xcodebuild -quiet -project Margin.xcodeproj -scheme Margin -destination "$destination" -derivedDataPath .build/dd \
    -jobs 4 CODE_SIGNING_ALLOWED=NO ARCHS=arm64 $action
