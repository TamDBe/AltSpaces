#!/usr/bin/env bash
# Publishes the files in dist/ as a GitHub release. Its tag has to be there already.
#
# Usage: scripts/publish-release.sh v1.0.0 path/to/notes.md
#
# Run again, it picks up where the last run stopped:
#   - A complete public release stays as it is. dist/ gets its disk image, whose
#     checksum the Homebrew cask needs, in place of this build's.
#   - A draft gets all of this build's files, and is published once it has them.
#   - Anything else is for a person to sort out, so it fails.
#
# Needs gh, signed in, jq, and GITHUB_REPOSITORY.
set -euo pipefail

VERSION="$1" NOTES="$2"
SCRIPTS="$(cd "$(dirname "$0")" && pwd)"
DMG="AltSpaces-${VERSION#v}.dmg"
FILES=("$DMG" "AltSpaces-${VERSION#v}.zip" appcast.xml)
fail() { echo "::error::$*" >&2; exit 1; }

for file in "${FILES[@]}"; do [ -s "dist/$file" ] || fail "dist/$file is missing."; done

"$SCRIPTS/release-tag.sh" check "$VERSION"

# Drafts included. This version's release, or nothing.
releases() { gh api --paginate "repos/${GITHUB_REPOSITORY:?}/releases?per_page=100" | jq -s 'add // []'; }
ours() { jq --arg tag "$VERSION" 'map(select(.tag_name == $tag))' <<< "$1"; }
# Whether it has exactly the files of a release, all uploaded.
is_complete() {
    jq -e '(.[0].assets | map(select(.state == "uploaded" and .size > 0) | .name) | sort) == ($ARGS.positional | sort)
        and (.[0].assets | length) == ($ARGS.positional | length)' --args "${FILES[@]}" <<< "$1" > /dev/null
}

ALL="$(releases)"
RELEASE="$(ours "$ALL")"
COUNT="$(jq length <<< "$RELEASE")"
[ "$COUNT" -le 1 ] || fail "There are $COUNT releases for $VERSION. Delete the wrong ones and run this again."

if [ "$COUNT" = 1 ] && [ "$(jq '.[0].draft' <<< "$RELEASE")" = false ]; then
    [ "$(jq '.[0].prerelease' <<< "$RELEASE")" = false ] || fail "$VERSION is out as a prerelease."
    is_complete "$RELEASE" || fail "$VERSION is out, but not with exactly these files: ${FILES[*]}."
    gh release download "$VERSION" --pattern "$DMG" --dir dist --clobber
    echo "$VERSION is out already."
    exit
fi

# Updates come from the latest release, so an older one mustn't become that. Only
# what is out counts: a tag may have been left without its release.
NEWEST="$(jq -r --arg tag "$VERSION" '
    [.[] | select((.draft or .prerelease) | not) | .tag_name] + [$tag]
    | map(select(test("^v(0|[1-9][0-9]*)\\.(0|[1-9][0-9]*)\\.(0|[1-9][0-9]*)$")))
    | max_by(ltrimstr("v") | split(".") | map(tonumber))' <<< "$ALL")"
LATEST=false
if [ "$NEWEST" = "$VERSION" ]; then LATEST=true; fi

TITLE="AltSpaces ${VERSION#v}"
if [ "$COUNT" = 0 ]; then
    # A draft until all the files are there.
    gh release create "$VERSION" --verify-tag --latest="$LATEST" --title "$TITLE" --notes-file "$NOTES" "${FILES[@]/#/dist/}"
else
    echo "Finishing the draft of $VERSION."
    gh release upload "$VERSION" --clobber "${FILES[@]/#/dist/}"
    is_complete "$(ours "$(releases)")" || fail "The draft of $VERSION doesn't have exactly these files: ${FILES[*]}."
    "$SCRIPTS/release-tag.sh" check "$VERSION" # uploading takes a while
    gh release edit "$VERSION" --verify-tag --draft=false --prerelease=false --latest="$LATEST" --title "$TITLE" --notes-file "$NOTES"
fi
