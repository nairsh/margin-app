#!/bin/bash
# Sends the committed state of this checkout to the public CI repository, where GitHub's Mac runners are free.
#   scripts/ci-copy.sh ci-run/<name> [KEY=value ...]   run CI on HEAD; keys as in .github/workflows/ci.yml
#   scripts/ci-copy.sh --dry-run ci-run/<name> ...     show what would go, send nothing
#   scripts/ci-copy.sh dev                             after a merge: make the copy's dev match origin/dev
# E.g. scripts/ci-copy.sh ci-run/toolbar BUILD_APP=true UI_TEST_CLASSES=affected
#
# The public repository gets the files only, as one new commit on its own dev, never this repository's commits: the
# history holds private documents. NEVER push or fetch a branch of this repository there with git itself.
# Only the paths listed below go. A new document or top-level folder stays private until someone adds it here.
set -euo pipefail
cd "$(git -C "$(dirname "$0")" rev-parse --show-toplevel)"
copy=${MARGIN_CI_REPO:-https://github.com/nairsh/margin-app}
public=(
    .github .gitignore AGENTS.md App CLAUDE.md LICENSE MarginCore MarginMacUITests MarginUITests README.md THIRD_PARTY_NOTICES.md
    assets project.yml scripts
    docs/UI/figma-tokens.json docs/architecture.png docs/benchmarks.md docs/commands.md docs/design-system.md
    docs/format.md docs/history.md docs/ink-engine.md docs/localisation.md docs/organisation.md docs/pdf-rendering.md
    docs/search.md docs/sync.md
)
fail() { echo "ci-copy: $*" >&2; exit 1; }

dry=""; [ "${1:-}" = --dry-run ] && { dry=1; shift; }
branch=${1:-}; [ $# -gt 0 ] && shift
case "$branch" in
    dev) git fetch -q origin dev; source=$(git rev-parse FETCH_HEAD); [ $# = 0 ] || fail "dev takes no keys" ;;
    ci-run/?*) source=$(git rev-parse HEAD)
        [ -z "$(git status --porcelain)" ] || echo "ci-copy: uncommitted changes are not sent" >&2 ;;
    *) fail "the first argument is ci-run/<name> or dev" ;;
esac
git check-ref-format "refs/heads/$branch" || fail "not a branch name: $branch"

git fetch -q "$copy" "+refs/heads/dev:refs/ci-copy/dev"
base=$(git rev-parse refs/ci-copy/dev)
tmp=$(mktemp -d); trap 'rm -rf "$tmp"' EXIT
export GIT_INDEX_FILE=$tmp/index
git read-tree --empty
git ls-tree -r "$source" -- "${public[@]}" | git update-index --index-info
if [ $# -gt 0 ]; then
    for pair in "$@"; do [[ $pair == *=* ]] || fail "not KEY=value: $pair"; printf '%s\n' "$pair"; done > "$tmp/request"
    git update-index --add --cacheinfo "100644,$(git hash-object -w "$tmp/request"),.github/ci-request.env"
fi
tree=$(git write-tree)
unset GIT_INDEX_FILE

left=$(comm -23 <(git ls-tree -r --name-only "$source" | sort) <(git ls-tree -r --name-only "$tree" | sort))
echo "Stays private: $(echo "$left" | grep -c . || true) files"
echo "$left" | sed -E 's|^(docs/[^/]+/[^/]+)/.*|\1/|' | sort -u | sed 's/^/  /'

# Things that must not be in public: in the lines this commit adds (binary files too), the file names, the CI keys and
# the branch name. Compressed content, such as text inside a picture or a zip, can't be read here. The machine's own
# list, ~/.margin-tools/private-words.txt, has one regex per line: people's names, schools, host names.
pattern='figma\.com/(design|file|proto|board)/[A-Za-z0-9]{12,}|/(Users|home)/[a-z][a-z0-9._-]+/|(gh[pousr]_|github_pat_|sk-ant-|AKIA|xox[baprs]-)[A-Za-z0-9_-]{12,}|BEGIN [A-Z ]*PRIVATE KEY|\b(100\.(6[4-9]|[7-9][0-9]|1[01][0-9]|12[0-7])|192\.168|10\.[0-9]+)\.[0-9]+\.[0-9]+\b|[A-Za-z0-9-]+\.ts\.net\b'
email='[A-Za-z0-9._%+-]{2,}@[A-Za-z0-9-]{2,}(\.[A-Za-z0-9-]+)*\.[A-Za-z]{2,}'
notPrivate=':(noreply@anthropic\.com|git@github\.com|[^@]+@([a-z0-9-]+\.)*example\.(com|org|net)|[^@]+@[1-3]x(~[a-z]+)?\.(png|jpe?g|heic|pdf))$'
own=$HOME/.margin-tools/private-words.txt
{
    echo "$branch"
    git diff --no-renames --name-only --diff-filter=d -z "$base" "$tree" | tr '\0' '\n'
    # Between a "diff" line and the first "@@" are git's own headers; after it, "+" marks an added line.
    git diff --no-ext-diff --no-textconv --no-renames --text -U0 "$base" "$tree" | LC_ALL=C tr '\0' ' ' |
        LC_ALL=C awk '/^diff --git /{body=0} /^@@ /{body=1; next} body && /^\+/{print substr($0, 2)}'
} > "$tmp/added"
# grep ends with 1 when it finds nothing; anything above that means the check itself didn't work.
find_in_added() { LC_ALL=C grep -anoE "$@" "$tmp/added" || [ $? = 1 ] || fail "the privacy check failed; nothing was sent"; }
hits=$(find_in_added "$pattern")
emails=$(find_in_added "$email")
hits+=$'\n'$(echo "$emails" | LC_ALL=C grep -avE "$notPrivate" || true)
if [ -s "$own" ]; then
    grep -v '^[[:space:]]*$' "$own" > "$tmp/words" || true
    hits+=$'\n'$(find_in_added -i -f "$tmp/words")
else
    echo "ci-copy: WARNING: no $own, so people's names and other private words are not checked" >&2
fi
hits=$(echo "$hits" | grep -a . || true)
[ -z "$hits" ] || { echo "$hits" | cut -c1-200 | head -20 >&2; fail "this looks private; nothing was sent"; }

git diff --shortstat "$base" "$tree"
if [ "$branch" = dev ] && [ "$tree" = "$(git rev-parse "$base^{tree}")" ]; then echo "The copy's dev already matches."; exit 0; fi
export GIT_AUTHOR_NAME=Claude GIT_AUTHOR_EMAIL=noreply@anthropic.com GIT_COMMITTER_NAME=Claude GIT_COMMITTER_EMAIL=noreply@anthropic.com
commit=$(git commit-tree "$tree" -p "$base" -m "CI copy of ${source:0:12}")
[ -z "$dry" ] || { echo "Dry run: $commit for $branch, not sent."; exit 0; }
force=""; [ "$branch" = dev ] || force=+
git push -q "$copy" "$force$commit:refs/heads/$branch"
echo "Sent. Runs: https://github.com/nairsh/margin-app/actions?query=branch%3A${branch//\//%2F}"
