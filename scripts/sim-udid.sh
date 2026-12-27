#!/bin/bash
# Prints the id of the simulator to test on: 'Margin Main iPad 13', or the newest 13-inch iPad Pro on a Mac without it.
# MARGIN_SIM=<udid> picks another. Used by ui-affected.sh and bench.sh. It never creates a simulator.
[ -z "${MARGIN_SIM:-}" ] || { echo "$MARGIN_SIM"; exit 0; }
devices=$(xcrun simctl list devices available)
udid=$(echo "$devices" | grep -F "Margin Main iPad 13 (" | grep -o '[0-9A-F-]\{36\}' | head -1)
# simctl lists runtimes oldest first.
[ -n "$udid" ] || udid=$(echo "$devices" | grep -F "iPad Pro 13-inch" | grep -o '[0-9A-F-]\{36\}' | tail -1)
[ -n "$udid" ] || { echo "sim-udid: no 'Margin Main iPad 13' or 13-inch iPad Pro simulator (don't create one; ask the lead)" >&2; exit 1; }
echo "$udid"
