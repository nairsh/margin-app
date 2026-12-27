#!/bin/bash
# Runs the benchmarks through heavy.sh and appends a dated results table to docs/benchmarks.md.
#   core: MarginCore benchmark tests (MARGIN_BENCH=1, debug build, this Mac)
#   app:  MarginUITests/BenchmarkUITests on the one allowed simulator (cold launch, 500-page PDF open)
#
#   scripts/bench.sh          # core + app
#   scripts/bench.sh core     # core only
#
# The app part runs on the simulator scripts/sim-udid.sh finds; MARGIN_SIM=<udid> picks another.
set -uo pipefail
cd "$(dirname "$0")/.."
export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
HEAVY="$PWD/scripts/heavy.sh"
if [ "${1:-all}" != core ]; then SIM=$(scripts/sim-udid.sh) || exit 1; fi
LOG=$(mktemp -t margin-bench)
trap 'rm -f "$LOG"' EXIT

MARGIN_BENCH=1 "$HEAVY" swift test --package-path MarginCore --scratch-path .build/core -j 4 --no-parallel \
    --filter 'benchmark|cancelledOCR' 2>&1 | tee -a "$LOG" | grep -E '\[bench\]|error:|✘'

if [ "${1:-all}" != core ]; then
    # TEST_RUNNER_ passes MARGIN_BENCH=1 to the UI test runner; without it BenchmarkUITests skips itself.
    app_log=.build/ui-logs/chunk0.log
    rm -f "$app_log"
    TEST_RUNNER_MARGIN_BENCH=1 scripts/ui-affected.sh --only BenchmarkUITests
    if [ -f "$app_log" ]; then tee -a "$LOG" < "$app_log" | grep -E 'app-bench|measured|error:|failed'; fi
fi

# One row: label, target, pattern of the log line, sed expression that turns the line into the result.
after_colon='s/^[^]]*\] [^:]*: //'
row() {
    local v; v=$(grep -m1 -E "$3" "$LOG" | sed -E "$4")
    echo "| $1 | $2 | ${v:-not run} |"
}
where=
if [ "${1:-all}" != core ]; then where=", app on simulator ($(xcrun simctl list devices | grep "$SIM" | sed -E 's/^ *//; s/ \(.*//'))"; fi
{
    echo
    echo "## $(date +%F): $(sysctl -n hw.model), debug build$where"
    echo
    echo "Simulator and debug numbers. They show trends and catch regressions; they are not device numbers."
    echo
    echo "| Benchmark | Target (docs/backlog.md) | Result |"
    echo "|---|---|---|"
    row "Cold launch (app, empty library; simulator, debug, includes test-runner overhead, not comparable)" "< 400 ms to library, reference iPad" 'AppLaunch' 's/.*average: ([0-9.]+).*/\1 s (average of 3)/'
    row "Import + open 500-page PDF (app)" "first page < 300 ms from tap" 'app-bench\] 500-page PDF Import' 's/.*Import \+ open: ([^;]*);.*/\1/'
    row "App memory with 500-page PDF open" "< 400 MB" 'app-bench\] 500-page PDF open' 's/.*open Memory: ([0-9]+ MB).*/\1/'
    row "Open 500-page handwritten notebook (core)" "100-page notebook to first page < 200 ms" 'open 500-page notebook \(load' "$after_colon"
    row "First page read + render at 2x (core)" "(same)" 'first page read' "$after_colon"
    row "Memory per loaded page (core)" "< 25 MB per visible page; 500 pages < 300 MB" 'memory per loaded page' "$after_colon"
    row "Search query at 10k pages (core)" "first result < 100 ms" 'query @10k' "$after_colon"
    row "Launch search re-check, 1,000 pages, no checkpoint" "launch should not redo work" 'no checkpoint' "$after_colon"
    row "Launch search re-check, 1,000 pages, with checkpoint" "launch should not redo work" 'with checkpoint' "$after_colon"
    row "OCR one handwritten page (core)" "page indexed < 2 s after writing pauses" 'OCR one handwritten' "$after_colon"
    row "Cancel a running OCR (core)" "stale OCR stops quickly" 'OCR cancel' "$after_colon"
    row "Import 500-page PDF (core)" "first page < 300 ms" 'import 500-page PDF' "$after_colon"
    row "256 px previews, 500 PDF pages (core)" "first screen < 500 ms" '256px previews' "$after_colon"
    row "Scanned (picture) 500-page PDF (core)" "first page < 300 ms" 'scanned 500-page PDF' "$after_colon"
    row "Stroke eraser, 5,000 strokes (core)" "no target yet" 'stroke eraser, 500 samples' "$after_colon"
    row "Pixel eraser, 5,000 strokes (core)" "no target yet" 'pixel eraser, 500 samples' "$after_colon"
    row "Lasso, 5,000 strokes (core)" "no target yet" 'lasso of 500 points' "$after_colon"
    row "Drawing on a page with 12 photos (core)" "pen-up < 2 ms on the main thread" 'page with 12 photos' "$after_colon"
    row "200 text boxes in one tile (core)" "no target yet" '200 text boxes' "$after_colon"
    row "Launch with 2,000 notebooks (core)" "main thread < 100 ms before the first screen" 'launch with 2,000' "$after_colon"
    row "Autosave in a 2,000-notebook library (core)" "main thread held < 2 ms" 'autosave with 2,000' "$after_colon"
} >> docs/benchmarks.md
echo "bench.sh: appended results to docs/benchmarks.md"
