#!/usr/bin/env bash
# Puts the cask of a release in a checkout of the Homebrew tap, unless that has a
# newer version already (when the workflow of an older release is run again).
#
# Usage: scripts/update-cask.sh dist/altspaces.rb dist/AltSpaces-1.0.0.dmg path/to/homebrew-tap
#
# The checksum is the disk image's given here, which has to be the published one:
# building the same version again makes a different file.
set -euo pipefail

CASK="$1" DMG="$2" TARGET="$3/Casks/altspaces.rb"
version() { sed -n 's/^ *version "\([0-9.]*\)".*/\1/p' "$1" | head -1; }

NEW="$(version "$CASK")"
[ -n "$NEW" ] || { echo "No version in $CASK" >&2; exit 1; }
if [ -f "$TARGET" ]; then
    OLD="$(version "$TARGET")"
    [ -n "$OLD" ] || { echo "No version in $TARGET" >&2; exit 1; }
    NEWEST="$(printf '%s\n' "$OLD" "$NEW" | sort -t. -k1,1n -k2,2n -k3,3n | tail -1)"
    if [ "$NEWEST" != "$NEW" ]; then
        echo "The tap has $OLD, which is newer than $NEW. Leaving it."
        exit
    fi
fi

SHA="$(shasum -a 256 "$DMG" | cut -d' ' -f1)"
mkdir -p "$(dirname "$TARGET")"
sed "s/^\( *sha256 \)\"[^\"]*\"/\1\"$SHA\"/" "$CASK" > "$TARGET"
echo "The tap's cask is $NEW."
