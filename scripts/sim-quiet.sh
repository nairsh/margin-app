#!/bin/bash
# Turns off services a test simulator doesn't need: scripts/sim-quiet.sh <udid>, once per simulator (it stays that way).
# The wallpaper service alone starts ten processes of 100 MB each, keeps the CPU busy for minutes after a start and fills
# the disk with previews (73 GB in one simulator, 24 Dec 2026). Without these the smoke tests take half the time.
set -eu
export DEVELOPER_DIR=${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}
xcrun simctl bootstatus "$1" -b > /dev/null
for s in PosterBoard contacts.postersyncd photoanalysisd mediaanalysisd mediaanalysisd.service weatherd newsd suggestd \
    duetexpertd proactiveeventtrackerd fitnessintelligenced ScreenTimeAgent hybridsearchd spotlightknowledged \
    spotlightknowledged.updater siriinferenced siriknowledged siriactionsd siri.context.service intelligenceplatformd \
    intelligenceflowd intelligencetasksd intelligencecontextd; do
    xcrun simctl spawn "$1" launchctl disable "system/com.apple.$s"
done
xcrun simctl shutdown "$1"
