#!/bin/bash
# CI settings for one run (see .github/workflows/ci.yml): defaults on pull requests and nightly runs, the inputs of a manual run
# (IN_<KEY>), or .github/ci-request.env on a pushed ci-run/* branch. Writes them to $GITHUB_OUTPUT.
set -euo pipefail
export LC_ALL=C
keys="test_filter sync_seeds sync_streams run_core build_app xcode ui_test_classes ipad mac_ui_tests"
trim() { local x=$1; x=${x#"${x%%[![:space:]]*}"}; printf '%s' "${x%"${x##*[![:space:]]}"}"; }
lower() { printf '%s' "$1" | tr '[:upper:]' '[:lower:]'; }
upper() { printf '%s' "$1" | tr '[:lower:]' '[:upper:]'; }
set_key() { printf -v "S_$1" '%s' "$2"; }
get_key() { local v="S_$1"; printf '%s' "${!v}"; }

for k in $keys; do set_key "$k" ""; done
set_key run_core true; set_key build_app true; set_key mac_ui_tests false

case "$EVENT" in
    pull_request) set_key ui_test_classes affected ;;
    schedule) set_key ui_test_classes full ;;
esac

if [ "$EVENT" = workflow_dispatch ]; then
    for k in $keys; do v="IN_$(upper "$k")"; [ -n "${!v+x}" ] && set_key "$k" "${!v}"; done
elif [ "$EVENT" = push ] && [ -f .github/ci-request.env ]; then
    while IFS= read -r line || [ -n "$line" ]; do
        line=$(trim "$line")
        case "$line" in ""|"#"*) continue;; *=*) ;; *) continue;; esac
        k=$(trim "${line%%=*}"); key=$(lower "$k")
        case " $keys " in *" $key "*) [[ $key =~ ^[a-z_]+$ ]] ;; *) false;; esac ||
            { echo "Unknown key in .github/ci-request.env: '$k' (known: $(upper "$keys" | sed 's/ /, /g'))" >&2; exit 1; }
        set_key "$key" "$(trim "${line#*=}")"
    done < .github/ci-request.env
fi

# Only plain values reach the jobs (they are passed through env, never pasted into scripts). `*` only in the Xcode
# glob: elsewhere the shell would expand it to file names.
for k in run_core build_app mac_ui_tests; do
    set_key "$k" "$(lower "$(trim "$(get_key "$k")")")"
    case "$(get_key "$k")" in true|false) ;; *) echo "$(upper "$k") must be true or false, not '$(get_key "$k")'" >&2; exit 1;; esac
done
plain='^[A-Za-z0-9_ ./|:()-]*$'; glob='^[A-Za-z0-9_ .*/-]*$'
for k in $keys; do
    re=$plain; [ "$k" = xcode ] && re=$glob
    [[ $(get_key "$k") =~ $re ]] || { echo "$k has characters CI doesn't accept: '$(get_key "$k")'" >&2; exit 1; }
done
xcode=$(get_key xcode)
{
    for k in $keys; do [ "$k" = xcode ] || echo "$k=$(get_key "$k")"; done
    echo "xcode_glob=/Applications/${xcode:-Xcode_27*.app}"
} | tee -a "$GITHUB_OUTPUT"
