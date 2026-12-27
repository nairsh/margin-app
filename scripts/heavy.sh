#!/bin/bash
# Run a heavy job (build, test, simulator run) under the machine-wide lock, so only one runs at a time
# across the lead, Sol and workflow agents. Waits for the lock and for enough free memory and disk first.
#
#   scripts/heavy.sh xcodebuild ... test        # heavy: waits for the lock
#   scripts/heavy.sh --light swift test -j 2    # light: may run beside a heavy job, only with >= 60% memory free
#   scripts/heavy.sh --held                     # succeeds when run from inside a job that holds the heavy lock
#
# A job run by heavy.sh may call heavy.sh again (build.sh, ui-shot.sh): that step runs at once, under the lock the job
# already holds. Such nested steps must run one after another: nothing keeps two apart, so never start them with `&`.
#
# Limits are in AGENTS.md "Machine limits".
set -u
LOCK=/private/tmp/margin-heavy.lock

# Succeeds when one of the processes above this one is a lockf holding one of the given locks. lockf starts its command
# only once it has the lock and keeps it until the command ends. This asks the process tree, not a variable: a variable
# would also reach a detached child, or what is left of a job whose lockf was killed, after the lock is gone.
under_lock() {
    local pid=$PPID name line l
    while [ "${pid:-0}" -gt 1 ]; do
        name=$(ps -o comm= -p "$pid")
        if [ "${name##*/}" = lockf ]; then
            line=$(ps -ww -o command= -p "$pid")
            for l in "$@"; do case $line in *" -k $l "*) return 0 ;; esac; done
        fi
        pid=$(ps -o ppid= -p "$pid" | tr -d ' ')
    done
    return 1
}
ps -o ppid= -p $$ >/dev/null 2>&1 || { echo "heavy.sh: ps does not work here, so a nested step could wait for itself; not starting" >&2; exit 1; }
[ "${1:-}" = "--held" ] && { under_lock "$LOCK"; exit; }
light=0; [ "${1:-}" = "--light" ] && { light=1; shift; }
[ $# -gt 0 ] || { echo "usage: $0 [--light] command ..." >&2; exit 2; }
export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer

# Build output goes to the external SSD when it is mounted (the MacBook Air: an APFS image on the SSD, see
# AGENTS.md "Machines"), so the Mac's own disk doesn't grow. A checkout without a .build gets .build and
# MarginCore/.build as links into it, and temp files go there too. An existing local .build is never deleted
# here (a job may be using it): remove it yourself to move that checkout to the SSD.
# Without the SSD everything stays local, and links left dangling by an unmounted SSD are removed.
SSD=${MARGIN_SSD:-/Volumes/MarginDev}
root=$(git rev-parse --show-toplevel 2>/dev/null) || root=
if [ -n "$root" ] && [ -d "$SSD" ] && [ -w "$SSD" ]; then
    key=$(basename "$root")-$(printf %s "$root" | shasum | cut -c1-8)
    mkdir -p "$SSD/build/$key"; printf %s "$root" > "$SSD/build/$key/.root"
    for sub in .build MarginCore/.build; do
        target="$SSD/build/$key/${sub//\//-}"
        mkdir -p "$target"
        # -h: replace a link (a concurrent first run made the same one) instead of following it.
        [ -e "$root/$sub" ] || ln -sfh "$target" "$root/$sub"
        [ -d "$root/$sub" ] && [ ! -L "$root/$sub" ] && echo "heavy.sh: $root/$sub is local; delete it to build on $SSD" >&2
    done
    # Caches of worktrees that no longer exist.
    for dir in "$SSD"/build/*/; do
        r=$(cat "$dir.root" 2>/dev/null) && [ ! -d "$r" ] && rm -rf "$dir"
    done
    export TMPDIR="$SSD/tmp/"; mkdir -p "$TMPDIR"
else
    [ -n "$root" ] && for sub in .build MarginCore/.build; do
        [ -L "$root/$sub" ] && [ ! -e "$root/$sub" ] && rm "$root/$sub"
    done
    SSD=/
fi

# A light job may share the machine with one heavy job, but never with another light job.
if [ $light -eq 1 ]; then lock="$LOCK.light"; need=60; else lock="$LOCK"; need=40; fi

# Already inside a job that holds this lock (or the heavy one): run now. Waiting would be waiting for ourselves, forever.
under_lock "$lock" "$LOCK" && exec "$@"

# First come, first served: lockf alone lets any waiting job in, so with many agents one could wait all night. Each job
# leaves a ticket (start time, then process id; exec keeps the id) and asks for the lock once no older ticket is alive.
queue="$lock.queue"; mkdir -p "$queue"
ticket="$queue/$(perl -MTime::HiRes=time -e 'printf "%.3f", time').$$"; : > "$ticket"
echo "heavy.sh: waiting for $lock" >&2
while :; do
    first=
    for t in "$queue"/*; do
        kill -0 "${t##*.}" 2>/dev/null && { first=$t; break; }
        rm -f "$t"                      # its job was ended while it waited
    done
    [ "$first" = "$ticket" ] && break
    [ -e "$ticket" ] || : > "$ticket"
    sleep 2
done
exec lockf -k "$lock" /bin/bash -c '
    need=$1; ssd=$2; rm -f "$3"; shift 3
    m() { memory_pressure -Q | tail -1 | grep -o "[0-9]*" | tail -1; }
    d() { df -g "$1" | tail -1 | awk "{print \$4}"; }
    while [ "$(m)" -lt "$need" ] || [ "$(d /)" -lt 10 ] || [ "$(d "$ssd")" -lt 10 ]; do
        echo "heavy.sh: waiting: memory $(m)% free (need $need), disk $(d /) GB free, build disk $(d "$ssd") GB free (need 10 each)" >&2; sleep 15
    done
    echo "heavy.sh: running, memory $(m)% free, disk $(d /) GB free, build disk $ssd" >&2
    exec "$@"' heavy "$need" "$SSD" "$ticket" "$@"
