#!/bin/bash
# Runs a build or test of your checkout in the one shared checkout on the Mac's own disk (~/margin-fast), when it exists.
#
#   scripts/fast.sh scripts/build.sh core --filter X
#   scripts/fast.sh scripts/ui-affected.sh --run
#   scripts/fast.sh --setup | --remove          make or delete ~/margin-fast (about 5 GB)
#
# Why: the external SSD of the MacBook Air makes 39 small files a second, the internal disk 15,000. A clean build takes
# 38 s here and more than 7 minutes there. One shared checkout means one build folder (not one per branch), and going
# from one branch to the next compiles only what differs.
#
# It takes your files as they are when you call it, uncommitted ones too, waits its turn (heavy.sh, first come first
# served) and holds the lock until the command ends. .build/ui-logs and .build/ui-shots are copied back to your checkout.
# Without ~/margin-fast the command just runs where you are.
#
# ~/margin-fast holds `checkout` (a worktree with real .build folders), `sim` and `sim-udid` (its own simulator, linked
# from CoreSimulator's folder, which is on the SSD).
set -eu
FAST=${MARGIN_FAST:-$HOME/margin-fast}
MIN_FREE_GB=15    # the Mac crashes when its disk is full: end the job when less is free

case ${1:-} in
--setup)
    [ ! -e "$FAST" ] || { echo "fast.sh: $FAST is already there"; exit 1; }
    [ "$(df -g / | awk 'END { print $4 }')" -ge $((MIN_FREE_GB + 10)) ] || { echo "fast.sh: needs $((MIN_FREE_GB + 10)) GB free" >&2; exit 1; }
    export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
    mkdir -p "$FAST/sim"; git worktree add -q --detach "$FAST/checkout" HEAD
    # The same model and system as the other test iPad.
    set -- $(xcrun simctl list devices available -j | python3 -I -c '
import json, sys
for runtime, devices in json.load(sys.stdin)["devices"].items():
    for d in devices:
        if d["udid"] == sys.argv[1]: print(d["deviceTypeIdentifier"], runtime)' "$(scripts/sim-udid.sh)")
    udid=$(xcrun simctl create "Margin Fast iPad 13" "$1" "$2"); sims=~/Library/Developer/CoreSimulator/Devices
    mv "$sims/$udid" "$FAST/sim/"; ln -s "$FAST/sim/$udid" "$sims/$udid"
    echo "$udid" > "$FAST/sim-udid"; scripts/sim-quiet.sh "$udid"; exit ;;
--remove)
    export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
    udid=$(cat "$FAST/sim-udid"); xcrun simctl shutdown "$udid" 2>/dev/null || true; xcrun simctl delete "$udid"
    rm -f ~/Library/Developer/CoreSimulator/Devices/"$udid"
    git worktree remove --force "$FAST/checkout"; rm -rf "$FAST"; exit ;;
esac

if [ "${1:-}" != --inner ]; then
    [ $# -gt 0 ] || { sed -n '2,7p' "$0"; exit 2; }
    cd "$(git rev-parse --show-toplevel)"
    [ -d "$FAST/checkout" ] || exec "$@"
    # A commit of the files as they are now, made in a copy of the index: your branch and staging stay untouched.
    index=$(mktemp); trap 'rm -f "$index"' EXIT
    cp "$(git rev-parse --git-path index)" "$index"
    GIT_INDEX_FILE=$index git add -A
    commit=$(git commit-tree "$(GIT_INDEX_FILE=$index git write-tree)" -p HEAD -m "fast.sh snapshot")
    MARGIN_SSD=/none MARGIN_SIM=$(cat "$FAST/sim-udid") scripts/heavy.sh "$PWD/scripts/fast.sh" --inner "$commit" "$PWD" "$@"
    exit
fi

scripts/heavy.sh --held || { echo "fast.sh: --inner is only for fast.sh itself" >&2; exit 2; }
commit=$2; from=$3; shift 3
cd "$FAST/checkout"
git checkout -qf --detach "$commit"
git clean -fdq                        # not -x: the build folders are ignored files and stay
mkdir -p .build MarginCore/.build
rm -rf .build/ui-logs .build/ui-shots

free_gb() { df -g / | awk 'END { print $4 }'; }
set -m                                # the job gets its own process group, so all of it can be ended
"$@" & job=$!
trap 'kill -TERM -- -$job 2>/dev/null' INT TERM
code=0
while kill -0 $job 2>/dev/null; do
    if [ "$(free_gb)" -lt "$MIN_FREE_GB" ]; then
        echo "fast.sh: ENDED, only $(free_gb) GB free (limit $MIN_FREE_GB). Free space before you try again." >&2
        kill -TERM -- -$job; wait $job || true; exit 75
    fi
    sleep 1
done
wait $job || code=$?

for out in ui-logs ui-shots; do
    [ -d ".build/$out" ] || continue
    mkdir -p "$from/.build"; rm -rf "$from/.build/$out"; cp -R ".build/$out" "$from/.build/"
done
exit $code
