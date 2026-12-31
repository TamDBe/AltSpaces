#!/usr/bin/env bash
# Prints the notes for a release, as Markdown. They show in the update window and
# on the GitHub release.
#
# Usage: scripts/release-notes.sh v0.2.0
#
# The first of these that there is:
#   1. docs/releases/<version>.md
#   2. the "## Release notes" section of the merged pull request's description
#   3. the pull request's title
#
# Needs gh, signed in, and GITHUB_REPOSITORY for the last two.
set -euo pipefail
cd "$(dirname "$0")/.."

VERSION="v${1#v}"
FILE="docs/releases/$VERSION.md"
if [ -s "$FILE" ]; then
    cat "$FILE"
    exit
fi

COMMIT="$(git rev-parse HEAD)"
PULL="$(gh api "repos/${GITHUB_REPOSITORY:?}/commits/$COMMIT/pulls" |
    jq --arg commit "$COMMIT" 'map(select(.merged_at != null and .merge_commit_sha == $commit)) | first // empty')"
if [ -z "$PULL" ]; then
    echo "AltSpaces ${VERSION#v}"
    exit
fi

# Up to the next heading, without HTML comments and blank lines around it.
NOTES="$(jq -r '
    (.body // "") | gsub("\r"; "") | gsub("<!--(.|\n)*?-->"; "")
    | split("\n")
    | (map(test("^##[ \t]+release notes[ \t]*$"; "i")) | index(true)) as $start
    | if $start == null then "" else
        .[$start + 1:]
        | (map(test("^##?[ \t]")) | index(true)) as $end
        | .[:$end // length] | join("\n") | sub("^\\s+"; "") | sub("\\s+$"; "")
      end' <<< "$PULL")"
[ -n "$NOTES" ] || NOTES="- $(jq -r .title <<< "$PULL")"
printf '%s\n' "$NOTES"
