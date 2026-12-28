#!/bin/bash
# Records the app while it is used, to review afterwards: for every test in a `CaptureCase` class a video, lossless
# screenshots and a step list with times (MarginUITests/CaptureSupport.swift).
#
#   scripts/capture.sh [--no-build] <run name> <Class|Class/test>...     e.g. capture.sh before CaptureJourneys
#
# Results: /Volumes/MarginDev/captures/<date>-<run name>/ on the MacBook Air, .build/captures/<date>-<run name>/ elsewhere.
# Frames around second 3.2 of a video (it has a frame only when the screen changed, hence passthrough):
#   ffmpeg -ss 3.2 -t 0.5 -i video.mp4 -fps_mode passthrough -frame_pts 1 f%05d.png
set -eu
usage() { sed -n '2,9p' "$self"; }
self=$(cd "$(dirname "$0")" && pwd)/capture.sh
cd "$(git rev-parse --show-toplevel)"
export DEVELOPER_DIR=${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}
build=1; [ "${1:-}" = --no-build ] && { build=0; shift; }
[ $# -ge 2 ] || { usage; exit 2; }
# One lock for the build and the recording. TMPDIR and .build may move to the SSD in heavy.sh, so nothing comes before it.
if [ -z "${CAPTURE_NO_LOCK:-}" ] && ! scripts/heavy.sh --held; then
    [ $build = 1 ] || set -- --no-build "$@"
    exec scripts/heavy.sh "$self" "$@"
fi
name=$1; shift
udid=${MARGIN_SIM:-$(scripts/sim-udid.sh)}
root=.build/captures; [ -d /Volumes/MarginDev/captures ] && root=/Volumes/MarginDev/captures
mkdir -p "$root"; root=$(cd "$root" && pwd -P)
out="$root/$(date +%Y-%m-%d)-$name"; mkdir -p "$out"; rm -f "$out/ask"

if [ $build = 1 ]; then
    xcodegen generate -q
    xcodebuild -project Margin.xcodeproj -scheme Margin -destination "id=$udid" -derivedDataPath .build/dd \
        -jobs 4 CODE_SIGNING_ALLOWED=NO build-for-testing -quiet
fi
xctestrun=$(ls -t .build/dd/Build/Products/*.xctestrun 2>/dev/null | head -1)
[ -n "$xctestrun" ] || { echo "capture: no build in .build/dd; drop --no-build" >&2; exit 1; }
tests=(); for t in "$@"; do tests+=("-only-testing:MarginUITests/$t"); done

# Does what the test asks for (`CaptureCase.host`): it runs in the simulator and can't start programs on the Mac.
helper() {
    local what arg recorder=
    stop() { [ -z "$recorder" ] || { kill -INT "$recorder" 2>/dev/null; wait "$recorder"; recorder=; }; }
    set +e
    trap 'stop; exit' TERM
    while sleep 0.03; do
        [ -f "$out/ask" ] || continue
        read -r what arg < "$out/ask"
        case $what in
            record)
                stop   # a test that crashed never asked for it
                xcrun simctl io "$udid" recordVideo --codec=h264 --force "$out/$arg/video.mp4" 2> "$out/$arg/recorder.log" &
                recorder=$!
                # The time in the video counts from here. Without the file the test fails: nothing is being recorded.
                for _ in $(seq 400); do
                    grep -q started "$out/$arg/recorder.log" && { stat -f %Fm "$out/$arg/recorder.log" > "$out/$arg/started"; break; }
                    sleep 0.02
                done ;;
            stop) stop ;;
            contrast) xcrun simctl ui "$udid" increase_contrast "$arg" ;;
        esac
        rm -f "$out/ask"
    done
}
helper=; tester=
finish() {
    [ -z "$tester" ] || kill "$tester" 2>/dev/null
    [ -z "$helper" ] || { kill "$helper" 2>/dev/null; wait "$helper" 2>/dev/null; }
    xcrun simctl ui "$udid" increase_contrast disabled 2>/dev/null
    xcrun simctl shutdown "$udid" 2>/dev/null
    rm -rf "$out/run.xcresult" "$out/ask"
}
trap 'finish || true' EXIT
trap 'exit 130' INT TERM
xcrun simctl bootstatus "$udid" -b > /dev/null
helper & helper=$!

rm -rf "$out/run.xcresult"; status=0
TEST_RUNNER_MARGIN_CAPTURE="$out" xcodebuild test-without-building -xctestrun "$xctestrun" -destination "id=$udid" \
    -parallel-testing-enabled NO -test-timeouts-enabled YES -default-test-execution-time-allowance 600 \
    -maximum-test-execution-time-allowance 600 -collect-test-diagnostics never -resultBundlePath "$out/run.xcresult" \
    "${tests[@]}" > "$out/xcodebuild.log" 2>&1 & tester=$!   # in the background, so a signal reaches the trap at once
wait "$tester" || status=$?
tester=
grep -E "^Test Case .*(passed|failed|skipped)|error:" "$out/xcodebuild.log" || true
echo "Captures: $out"
exit $status
