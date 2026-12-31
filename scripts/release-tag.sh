#!/usr/bin/env bash
# Sees to it that a version's tag on GitHub is the checked-out commit's.
#
# Usage: scripts/release-tag.sh check v1.0.0   fails if the tag is another commit's
#        scripts/release-tag.sh push v1.0.0    also makes the tag if there is none
#
# Asks GitHub, not the checkout: a later release may have taken the version since
# this run selected it.
set -euo pipefail

ACTION="$1" VERSION="$2"
COMMIT="$(git rev-parse HEAD)"
# The commit itself for a plain tag; an annotated one has a second line, ending in ^{}.
TAGGED="$(git ls-remote origin "refs/tags/$VERSION" "refs/tags/$VERSION^{}" | sort -k2 | tail -1 | cut -f1)"
if [ -n "$TAGGED" ]; then
    [ "$TAGGED" = "$COMMIT" ] && exit
    echo "::error::$VERSION belongs to $TAGGED, not to this build's commit $COMMIT." >&2
    exit 1
fi
# Not forced, so it fails if someone else made the tag just now.
if [ "$ACTION" = push ]; then git push origin "$COMMIT:refs/tags/$VERSION"; fi
