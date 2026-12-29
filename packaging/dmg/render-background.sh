#!/usr/bin/env bash
# Renders background.svg to background.png and background@2x.png, which
# scripts/release.sh puts in the DMG. Needs Google Chrome.
set -euo pipefail
cd "$(dirname "$0")"
CHROME="${CHROME:-/Applications/Google Chrome.app/Contents/MacOS/Google Chrome}"
for SCALE in 1 2; do
    OUT="background.png"
    [ "$SCALE" = 2 ] && OUT="background@2x.png"
    "$CHROME" --headless --hide-scrollbars --window-size=660,440 \
        --force-device-scale-factor="$SCALE" --screenshot="$PWD/$OUT" "file://$PWD/background.svg"
done
