#!/bin/bash
# Capture a disposable Debug launch of the Mac app; hold the machine-wide lock for build + app lifetime.
#   scripts/ui-shot.sh <state> <light|dark>
#   scripts/ui-shot.sh --compare <margin.png> <reference.png> <out.png>   Margin | reference | RGB difference
set -euo pipefail
ROOT=$(cd "$(dirname "$0")/.." && pwd)

if [ "${1:-}" = "--compare" ]; then
    shift
    [ "$#" -eq 3 ] || { echo "usage: $0 --compare <margin.png> <reference.png> <out.png>" >&2; exit 2; }
    command -v ffmpeg >/dev/null || { echo "ffmpeg is required on PATH" >&2; exit 1; }
    for input in "$1" "$2"; do [ -r "$input" ] || { echo "Missing input: $input" >&2; exit 1; }; done
    # Refuse dimension mismatch instead of silently stretching a window or hiding a bad capture.
    size() { sips -g pixelWidth -g pixelHeight "$1" | awk '/pixelWidth|pixelHeight/ { printf "%s ", $2 }'; }
    [ "$(size "$1")" = "$(size "$2")" ] || { echo "Image dimensions differ; capture matching point size and display scale first." >&2; exit 1; }
    [ "$3" != "$1" ] && [ "$3" != "$2" ] || { echo "Output must differ from inputs." >&2; exit 2; }
    ffmpeg -hide_banner -loglevel error -y -i "$1" -i "$2" \
        -filter_complex '[0:v]format=rgb24,split=2[a][ad];[1:v]format=rgb24,split=2[b][bd];[ad][bd]blend=all_mode=difference[d];[a][b][d]hstack=inputs=3[out]' \
        -map '[out]' -frames:v 1 -update 1 "$3"
    printf '%s\n' "$3"
    exit 0
fi

state=${1:-}; appearance=${2:-}
case "$state" in ""|*[!a-z0-9-]*) echo "usage: $0 <state: a-z, 0-9, -> <light|dark> | --compare a.png b.png out.png" >&2; exit 2;; esac
case "$appearance" in light|dark) ;; *) echo "appearance must be light or dark" >&2; exit 2;; esac
"$ROOT/scripts/heavy.sh" --held || exec "$ROOT/scripts/heavy.sh" "$ROOT/scripts/ui-shot.sh" "$@"
export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
export LANG=en_US.UTF-8 TZ=UTC
cd "$ROOT"
mkdir -p .build
app="$ROOT/.build/dd/Build/Products/Debug/Margin.app"
for existing in $(pgrep -x Margin || true); do
    if [ "$(ps -p "$existing" -o comm=)" = "$app/Contents/MacOS/Margin" ]; then
        echo "This checkout's Margin is already running. Close it before capturing; no existing app will be quit." >&2
        exit 1
    fi
done
stamp="$ROOT/.build/ui-shot-build.stamp"
# Hash names and contents so additions, deletions, and edits all invalidate the reusable build.
signature=$(find App MarginCore/Sources project.yml MarginCore/Package.swift -type f -exec shasum -a 256 {} + | LC_ALL=C sort | shasum -a 256 | cut -d ' ' -f 1)
if [ ! -x "$app/Contents/MacOS/Margin" ] || [ ! -f "$stamp" ] ||
   [ "$(cat "$stamp" 2>/dev/null)" != "$signature" ]; then
    log="$ROOT/.build/ui-shot-build.log"
    scripts/build.sh mac >"$log" 2>&1 || { tail -80 "$log" >&2; exit 1; }
    printf '%s\n' "$signature" > "$stamp"
fi
helper="$ROOT/.build/ui-shot-window"
if [ ! -x "$helper" ] || [ scripts/ui-shot-window.swift -nt "$helper" ]; then
    xcrun swiftc scripts/ui-shot-window.swift -o "$helper"
fi
scratch=$(mktemp -d "${TMPDIR:-/tmp}/MarginShot.XXXXXX")
pid=
cleanup() {
    if [ -n "$pid" ] && kill -0 "$pid" 2>/dev/null; then
        kill -TERM "$pid"
        wait "$pid" 2>/dev/null || true
    fi
    rm -rf "$scratch"
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM
export MARGIN_SCREENSHOT_READY="$scratch/ready"
export MARGIN_SCREENSHOT_LIBRARY_ROOT="$scratch/library"
"$app/Contents/MacOS/Margin" -MarginUITestReset YES -MarginScreenshotState "$state" \
    -MarginScreenshotAppearance "$appearance" -AppleLanguages '(en)' -AppleLocale en_US \
    -NSQuitAlwaysKeepsWindows NO -ApplePersistenceIgnoreState YES >"$scratch/app.log" 2>&1 &
pid=$!
if ! window=$("$helper" "$pid" "$MARGIN_SCREENSHOT_READY"); then
    cp "$scratch/app.log" "$ROOT/.build/ui-shot-run.log"
    if [ -f "$MARGIN_SCREENSHOT_READY" ]; then
        read -r owner failedWindow < "$MARGIN_SCREENSHOT_READY"
        /usr/sbin/screencapture -x -o -l "$failedWindow" "$ROOT/.build/ui-shot-failed.png" || true
    fi
    cat "$scratch/app.log" >&2
    exit 1
fi
out="${MARGIN_SHOTS_DIR:-$HOME/.margin-tools/margin-shots}/$appearance"
mkdir -p "$out"
# Wait for asynchronous thumbnails and native layout to settle. Exact consecutive PNG equality
# is a visual readiness check, not a fixed launch delay. Give an unstable state a useful failure.
last= stable=0
for ((attempt=0; attempt<80; attempt++)); do
    /usr/sbin/screencapture -x -o -l "$window" "$scratch/frame.png"
    hash=$("$helper" --digest "$scratch/frame.png")
    if [ "$hash" = "$last" ]; then stable=$((stable + 1)); else stable=0; fi
    last=$hash
    if [ "$stable" -ge 3 ]; then
        cp "$scratch/frame.png" "$out/$state.png"; cp "$scratch/app.log" "$ROOT/.build/ui-shot-run.log"
        printf '%s\n' "$out/$state.png"
        exit 0
    fi
    sleep 0.2
done
echo "Window did not settle within 16 seconds; no screenshot published." >&2
exit 1
