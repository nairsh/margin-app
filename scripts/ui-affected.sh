#!/bin/bash
# Runs only the iPad UI tests a change can affect. Builds once, then runs the tests in chunks under ~8 minutes each.
#
#   scripts/ui-affected.sh [base-ref]          list the UI tests affected by base...HEAD + uncommitted changes (default origin/dev)
#   scripts/ui-affected.sh --run [base-ref]    ...and run them
#   scripts/ui-affected.sh --smoke             run the smoke set (scripts/ui-smoke.txt, ~5 min): before opening a PR
#   scripts/ui-affected.sh --full              run every UI test: nightly on the MacBook Pro, or before a release / big merge
#   scripts/ui-affected.sh --only A,B/testX    run just these classes or tests
#   scripts/ui-affected.sh --run --no-build    reuse the last build in .build/dd
#   scripts/ui-affected.sh --list [...]        only print the tests any of the above would run, one Class/test per line (CI)
#
# Every xcodebuild goes through scripts/heavy.sh, on the one simulator 'Margin Main iPad 13', or the newest 13-inch
# iPad Pro on a Mac without it; MARGIN_SIM=<udid> picks another. It is shut down afterwards.
# Per-test durations are appended to .build/ui-durations.txt and used to size later chunks.
set -u
cd "$(git rev-parse --show-toplevel)" || exit 1
export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer

CHUNK_SECONDS=${UI_CHUNK_SECONDS:-480}   # budget per xcodebuild run; each run also pays ~1 min to launch
DEFAULT_SECONDS=30                       # estimate for a test that has no recorded duration yet
DURATIONS=.build/ui-durations.txt

# Changed path (shell glob, first match wins) → UI test classes. SMOKE = the smoke set; "-" = no UI test.
MAP='
scripts/ui-smoke.txt|MarginUITests/UITest*.swift          SMOKE
MarginCore/*|MarginMacUITests/*|docs/*|scripts/*|.github/*|*.md|App/Debug/CaptureFixture.swift  -
*.entitlements|App/Library/*Mac*.swift|App/Editor/*+Mac.swift  -
App/Export/*|App/NotebookTransfer.swift                      ExportSheetUITests TransfersUITests SaveCopyUITests
App/PickedFile.swift|App/Info.plist|App/Library/Import*.swift              PDFSearchUITests TransfersUITests
App/DocumentScanner.swift                                   ScanUITests
App/ImageImport.swift                                       ImageInsertionUITests
App/AI/Spelling.swift                                       SpellcheckUITests AskAIUITests
App/AI/*|App/Debug/AIFixture.swift                          AskAIUITests SpellcheckUITests
App/Study/Audio*|App/Debug/AudioCardsFixture.swift|App/Debug/AudioResetTest.swift          AudioRecordingUITests FlashcardsUITests
App/Study/*                                                 FlashcardsUITests
App/SearchController.swift|App/SearchResults.swift|App/Library/LibrarySearch*.swift  SearchPaletteUITests PDFSearchUITests LibraryIndexingUITests
App/Library/QuickOpenPalette.swift                          SearchPaletteUITests VoiceOverAuditUITests
App/SyncIndicator.swift|App/Library/SyncStateViews.swift|App/Library/RecoveryBanner.swift|App/Debug/SyncStatesFixture.swift|App/Debug/RecoveredNoticeFixture.swift  SyncStatesUITests SyncNoticeUITests
App/Library/AutomaticBackup.swift                           BackupUITests
App/Settings*                                               SettingsEmptyStateUITests AccessibilitySizesUITests VoiceOverAuditUITests
App/Library/NewDocumentSheet.swift                          NewDocumentUITests
App/Library/TagEditor.swift                                 TagEditorUITests
App/Library/SelectMove.swift                                SelectMoveUITests
App/Library/FolderSheet.swift                               FoldersUITests SelectMoveUITests
App/Library/RepairBanner.swift|App/Debug/DamageFixture.swift  RepairUITests LibrarySortUITests FoldersUITests
App/Library/FolderTile.swift|App/Library/OrganisationViews.swift|App/Debug/FoldersFixture.swift  FoldersUITests
App/Platform/AlertText.swift                                FoldersUITests LibrarySortUITests
App/Library/*                                               SMOKE NarrowLayoutUITests/testLibraryAt375 LibraryHomeUITests GlideInkUITests FoldersUITests LibrarySortUITests SettingsEmptyStateUITests AccessibilitySizesUITests
App/Editor/LassoSelection.swift|App/Editor/LineToolbar.swift  LassoUITests LineToolbarUITests
App/Editor/CanvasMenu.swift|App/Editor/TextFormatBar.swift  WritingToolsUITests
App/Editor/SendPagesSheet.swift                             SendPagesUITests
App/Editor/PagePull.swift|App/Editor/PinchZoom.swift        PageDirectionUITests ZoomRotateUITests EditorBasicsUITests
App/Editor/PageFastScroll.swift                             PDFSearchUITests PageNavigatorUITests
App/Editor/PageNavigator.swift|App/Editor/PageManager.swift  PageNavigatorUITests OutlineBookmarksUITests UndoNoticesUITests SendPagesUITests
App/Editor/DocumentTabs.swift|App/Debug/TabsFixture.swift  DocumentTabsUITests SplitViewUITests
App/Editor/SplitEditor.swift                                SplitViewUITests
App/Editor/FindBar.swift|App/Editor/DocumentSearchSidebar.swift  FindInDocumentUITests PageRenderingUITests NarrowLayoutUITests/testEditorAt375
App/Editor/PageLinks.swift                                  PageLinksUITests
App/Editor/PresentationView.swift                           PresentationUITests
App/Editor/ReflowOverlay.swift                              ReflowUITests TransfersUITests
App/Editor/TemplatePicker.swift|App/Editor/OwnTemplates.swift                             PageTemplatesUITests NewDocumentUITests
App/Editor/PageImageShare.swift                             SharePageImageUITests
App/Editor/ConvertTextSheet.swift|App/Debug/ConvertTextFixture.swift  ConvertToTextUITests
App/Editor/PageRecovery.swift|App/Debug/HistoryFixture.swift  VersionHistoryUITests
App/Editor/CustomizeToolbarSheet.swift|App/Editor/DocumentMoreMenu.swift  DocumentMenuUITests NarrowLayoutUITests/testEditorAt375
App/Editor/ToolPopups.swift|App/Editor/EditorPopovers.swift|App/Editor/EditorToolTray.swift|App/Editor/ToolOptionsStore.swift  ToolPopoverUITests PenPresetsUITests ShapesUITests DocumentTabsUITests WritingToolsUITests
App/Editor/EditorView.swift                                 SMOKE NarrowLayoutUITests/testEditorAt375 GlideInkUITests EditorBasicsUITests ToolPopoverUITests DocumentMenuUITests ZoomRotateUITests LassoUITests FocusModeUITests SelectionKeysUITests SheetErrorsUITests PageDirectionUITests
App/Editor/*                                                SMOKE NarrowLayoutUITests/testEditorAt375 GlideInkUITests EditorBasicsUITests ToolPopoverUITests DocumentMenuUITests ZoomRotateUITests LassoUITests FocusModeUITests
App/Debug/ScreenshotFixture.swift                           SplitViewUITests AccessibilitySizesUITests
App/Debug/TransfersFixture.swift                            TransfersUITests ReflowUITests ExportSheetUITests
App/Debug/PDFFixture.swift                                  PDFSearchUITests PageNavigatorUITests OutlineBookmarksUITests
App/Debug/TestProbes.swift                                  AccessibilitySizesUITests DocumentTabsUITests PageNavigatorUITests SelectionKeysUITests SheetErrorsUITests SplitViewUITests AskAIUITests ReflowUITests
App/WindowErrors.swift                                      SMOKE SheetErrorsUITests SelectionKeysUITests
App/Platform/PageGlide.swift                                GlideInkUITests FocusModeUITests
App/Platform/PencilGestures.swift                           ToolPopoverUITests
App/Platform/UnlockedPDF.swift                              PDFSearchUITests
App/Platform/PDFTextLines.swift                             ToolPopoverUITests
App/Platform/WindowTheme.swift                              AccessibilitySizesUITests
App/Platform/TextFocus.swift                                SelectionKeysUITests FindInDocumentUITests LassoUITests
App/Platform/StrokeGesture.swift|App/Platform/PlatformCanvas.swift|App/Platform/CanvasLayers.swift  SMOKE GlideInkUITests ShapesUITests EditorBasicsUITests ZoomRotateUITests PageRenderingUITests WritingToolsUITests
App/Platform/TileLayoutGuard.swift|App/Debug/TileLayoutTest.swift  TileLayoutUITests PageRenderingUITests SMOKE
App/Platform/*                                              SMOKE EditorBasicsUITests ZoomRotateUITests PageRenderingUITests
App/MarginApp.swift                                         SMOKE NarrowLayoutUITests/testLibraryAt375 SheetErrorsUITests SelectionKeysUITests
App/DesignSystem/ReorderDrop.swift|App/DesignSystem/ToggleListPopover.swift  SMOKE SettingsEmptyStateUITests PageNavigatorUITests
App/DesignSystem/*|App/Debug/*|App/AppSession.swift|App/SharedLibrary.swift|App/MarginCommands.swift|App/Commands/*|App/Fonts/*|App/Assets.xcassets/*|App/Info.plist|project.yml  SMOKE
'

# Prints the classes for one changed path ("?" when no row matches). Runs in a subshell without globbing.
classes_for() (
    set -f
    while read -r pattern classes; do
        [ -n "$pattern" ] || continue
        for p in $(echo "$pattern" | tr '|' ' '); do
            # shellcheck disable=SC2254
            case "$1" in $p) echo "$classes"; exit ;; esac
        done
    done <<EOF
$MAP
EOF
    case "$1" in
        MarginUITests/*UITests.swift) [ -f "$1" ] && basename "$1" .swift ;;  # a deleted test file runs nothing
        App/*) echo "?" ;;
        *) echo "-" ;;
    esac
)

# Prints Class/test for every test in MarginUITests/<name>.swift (a file can hold more than one class, e.g. a
# Compact… class next to the main one), or the line itself when it names one test that exists. Prints nothing otherwise.
tests_in() {
    case "$1" in */*) for f in $(all_classes); do tests_in "$f"; done | grep -xF -- "$1"; return ;; esac
    [ -f "MarginUITests/$1.swift" ] || { echo "ui-affected: no MarginUITests/$1.swift" >&2; return; }
    awk 'match($0, /class [A-Za-z0-9_]+: XCTestCase/) { c = substr($0, RSTART + 6, RLENGTH - 18) }
         match($0, /func test[A-Za-z0-9_]*\(/) { print c "/" substr($0, RSTART + 5, RLENGTH - 6) }' "MarginUITests/$1.swift"
}

smoke() { grep -v '^#' scripts/ui-smoke.txt | grep .; }
all_classes() { for f in MarginUITests/*UITests.swift; do basename "$f" .swift; done; }

mode=list; print_tests=0; build=1; base=origin/dev; only=""
for arg in "$@"; do
    if [ "$only" = next ]; then only=$(echo "$arg" | tr ',' '\n' | grep .); continue; fi
    case "$arg" in
        --only) mode=only; only=next ;;
        --run) mode=run ;;
        --smoke) mode=smoke ;;
        --full) mode=full ;;
        --no-build) build=0 ;;
        --list) print_tests=1 ;;
        -h|--help) sed -n '2,14p' "$0"; exit 0 ;;
        *) base=$arg ;;
    esac
done

# The tests to run, one Class or Class/test per line.
case $mode in
    smoke) selection=$(smoke) ;;
    only)
        [ -n "$only" ] && [ "$only" != next ] || { echo "ui-affected: --only needs class names" >&2; exit 1; }
        selection=$only ;;
    full) selection=$(all_classes | grep -v '^BenchmarkUITests$') ;;
    *)
        # Without this a missing or misspelled base would look like "nothing affected".
        git merge-base "$base" HEAD >/dev/null 2>&1 || { echo "ui-affected: can't compare with '$base' (git fetch, or fix the name)" >&2; exit 1; }
        changed=$( { git diff --name-only "$base"...HEAD; git diff --name-only HEAD; git ls-files --others --exclude-standard; } | sort -u)
        selection=""
        for path in $changed; do
            for c in $(classes_for "$path"); do
                case $c in
                    -) ;;
                    "?") echo "ui-affected: warning: no mapping for $path, running the smoke set (add a row to MAP)" >&2
                         selection="$selection"$'\n'"$(smoke)" ;;
                    SMOKE) selection="$selection"$'\n'"$(smoke)" ;;
                    *) selection="$selection"$'\n'"$c" ;;
                esac
            done
        done
        selection=$(echo "$selection" | grep . | sort -u)
        if [ -z "$selection" ]; then
            [ $print_tests = 1 ] && exit 0
            echo "No UI tests affected by $base...HEAD. Run swift test (cd MarginCore && ../scripts/heavy.sh swift test -j 4)."
            exit 0
        fi
        # A whole class already covers its single tests.
        classes=$(echo "$selection" | grep -v /)
        selection=$(echo "$selection" | while read -r t; do
            case $t in (*/*) echo "$classes" | grep -qx "${t%%/*}" || echo "$t" ;; (*) echo "$t" ;; esac
        done)
        ;;
esac

# A name that matches no test would run nothing and still end in "All passed".
for s in $selection; do
    [ -n "$(tests_in "$s")" ] || { echo "ui-affected: no test matches $s" >&2; exit 1; }
done
tests=$(for s in $selection; do tests_in "$s"; done)
[ $print_tests = 1 ] && { echo "$tests" | awk '!seen[$0]++'; exit 0; }
echo "UI tests ($(echo "$tests" | grep -c .) tests):"
echo "$selection" | sed 's/^/  /'
[ $mode = list ] && exit 0

# Chunk by recorded duration so each xcodebuild run stays under ~10 minutes.
seconds() { local s; s=$(grep "^$1 " "$DURATIONS" 2>/dev/null | tail -1 | cut -d' ' -f2); echo "${s:-$DEFAULT_SECONDS}"; }
chunks=(); chunk=""; total=0
for t in $tests; do
    s=$(seconds "$t"); s=${s%.*}
    if [ -n "$chunk" ] && [ $((total + s)) -gt "$CHUNK_SECONDS" ]; then chunks+=("$chunk"); chunk=""; total=0; fi
    chunk="$chunk -only-testing:MarginUITests/$t"; total=$((total + s))
done
[ -n "$chunk" ] && chunks+=("$chunk")

udid=$(scripts/sim-udid.sh)
[ -n "$udid" ] || exit 1
echo "Simulator: $(xcrun simctl list devices available | grep -F "$udid" | sed 's/^ *//')"
# Under the lock: between our chunks another queued run may have started on the same simulator. Not through heavy.sh,
# which would also wait for memory that this very simulator is using.
shutdown_sim() {
    if scripts/heavy.sh --held; then xcrun simctl shutdown "$udid" 2>/dev/null
    else lockf -k -t 900 /private/tmp/margin-heavy.lock xcrun simctl shutdown "$udid" 2>/dev/null; fi
}
trap shutdown_sim EXIT

if [ $build = 1 ]; then
    xcodegen generate -q || exit 1
    scripts/heavy.sh xcodebuild -project Margin.xcodeproj -scheme Margin -destination "id=$udid" -derivedDataPath .build/dd \
        -jobs 4 CODE_SIGNING_ALLOWED=NO build-for-testing -quiet || exit 1
fi
xctestrun=$(ls -t .build/dd/Build/Products/*.xctestrun 2>/dev/null | head -1)
[ -n "$xctestrun" ] || { echo "ui-affected: no build in .build/dd; drop --no-build" >&2; exit 1; }

# Taps and drags go wrong on a flooded Mac. Waits up to 10 minutes while less than 20 % of the CPU is idle. Not the load
# average: for minutes after a simulator starts it says 80, with an idle CPU.
calm() {
    local idle i
    for i in $(seq 40); do
        idle=$(top -l 2 -s 2 -n 0 | sed -n 's/.* \([0-9]*\)[0-9.]*% idle.*/\1/p' | tail -1)
        [ "${idle:-100}" -lt 20 ] || return 0
        [ "$i" = 1 ] && echo "   waiting: CPU only $idle% idle"
        sleep 13
    done
}

mkdir -p .build/ui-logs; failed=""; start=$(date +%s)
for i in "${!chunks[@]}"; do
    log=.build/ui-logs/chunk$i.log; bundle=.build/ui-logs/chunk$i.xcresult; rm -rf "$bundle"
    echo "== chunk $((i + 1))/${#chunks[@]}: $(echo "${chunks[$i]}" | wc -w | tr -d ' ') tests"
    calm
    # A test that hangs fails after 5 minutes instead of holding up the rest (the slowest one takes about 1).
    # shellcheck disable=SC2086
    scripts/heavy.sh xcodebuild test-without-building -xctestrun "$xctestrun" -destination "id=$udid" \
        -parallel-testing-enabled NO -test-timeouts-enabled YES -default-test-execution-time-allowance 300 \
        -maximum-test-execution-time-allowance 300 -collect-test-diagnostics never -resultBundlePath "$bundle" ${chunks[$i]} > "$log" 2>&1
    status=$?
    rm -rf "$bundle"
    sed -n "s/^Test Case '-\[MarginUITests\.\([A-Za-z0-9_]*\) \([A-Za-z0-9_]*\)\]' \([a-z]*\) (\([0-9.]*\) seconds).*/\1\/\2 \4 \3/p" "$log" |
        tee -a "$DURATIONS" | awk '{printf "   %-80s %6.1fs %s\n", $1, $2, $3}'
    bad=$(sed -n "s/^Test Case '-\[MarginUITests\.\([A-Za-z0-9_]*\) \([A-Za-z0-9_]*\)\]' failed.*/\1\/\2/p" "$log")
    failed="$failed $bad"
    # A crashed simulator or runner fails the run without a failed-test line.
    [ $status -eq 0 ] || [ -n "$bad" ] || { echo "   xcodebuild exited with $status and no failed test, see $log"; failed="$failed (chunk$i)"; }
    grep -q "Test Suite 'Selected tests' \(passed\|failed\)\|\*\* TEST EXECUTE" "$log" || { echo "   xcodebuild did not finish, see $log"; failed="$failed (chunk$i)"; }
done
echo "UI tests done in $(( ($(date +%s) - start) / 60 )) min."
failed=$(echo $failed)
if [ -n "$failed" ]; then
    echo "FAILED: $failed"
    echo "Re-run one: scripts/heavy.sh xcodebuild test-without-building -xctestrun $xctestrun -destination id=$udid -only-testing:MarginUITests/<Class/test>"
    exit 1
fi
echo "All passed."
