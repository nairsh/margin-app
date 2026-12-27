#!/bin/bash
# Splits the iPad UI tests of one CI run into shards (see .github/workflows/ci.yml, job ui-plan).
#   UI_TEST_CLASSES  affected (against BASE_REF), smoke, full, or class names / Class/test, space-separated
#   SHARD_TESTS      tests per shard (default 25: roughly 20 minutes on a hosted runner, an estimate until CI has run)
# Writes shards=[{"shard":1,"tests":"A/testX A/testY"},...] and count=<tests> to $GITHUB_OUTPUT.
set -euo pipefail
cd "$(dirname "$0")/.."
case "$UI_TEST_CLASSES" in
    affected) tests=$(scripts/ui-affected.sh --list "origin/$BASE_REF") ;;
    smoke) tests=$(scripts/ui-affected.sh --list --smoke) ;;
    full) tests=$(scripts/ui-affected.sh --list --full) ;;
    *) tests=$(scripts/ui-affected.sh --list --only "$(echo $UI_TEST_CLASSES | tr ' ' ',')") ;;
esac
# The names come from the checked-out code: only plain Class/test lines go on.
if [ -n "$tests" ] && echo "$tests" | grep -qvE '^[A-Za-z0-9_]+/[A-Za-z0-9_]+$'; then
    echo "::error::Unexpected UI test name"; exit 1
fi
count=$(echo "$tests" | grep -c . || true)
shards=$(echo "$tests" | grep . | jq -Rnc --argjson n "${SHARD_TESTS:-25}" \
    '[inputs] as $t | [range(0; $t | length; $n) as $i | {shard: ($i / $n + 1), tests: ($t[$i:$i + $n] | join(" "))}]' || true)
{ echo "count=$count"; echo "shards=${shards:-[]}"; } >> "$GITHUB_OUTPUT"
echo "$count UI tests in $(echo "${shards:-[]}" | jq length) shards"
echo "$tests"
