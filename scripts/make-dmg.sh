#!/usr/bin/env bash
# Puts an app in a DMG whose window shows it next to Applications, to drag it over.
# Usage: scripts/make-dmg.sh [app] [dmg]   (default: build/AltSpaces.app build/AltSpaces.dmg)
# scripts/release.sh runs it; on its own, it previews the window with a local build.
set -euo pipefail
cd "$(dirname "$0")/.."

APP="${1:-build/AltSpaces.app}"
DMG="${2:-build/AltSpaces.dmg}"
VENV=".build/dmgbuild"

[ -d "$APP" ] || { echo "No app at $APP. Run scripts/bundle.sh first." >&2; exit 1; }
[ -x "$VENV/bin/python" ] || python3 -m venv "$VENV"
"$VENV/bin/python" -m pip install --quiet --disable-pip-version-check \
    --require-hashes --only-binary :all: -r packaging/dmg/requirements.txt

rm -f "$DMG"
"$VENV/bin/python" -m dmgbuild -s packaging/dmg/settings.py -D app="$APP" "AltSpaces" "$DMG"
echo "Built $DMG"
