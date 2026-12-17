#!/usr/bin/env bash
# Builds AltSpaces with SwiftPM and wraps it in a runnable .app bundle.
# Usage: scripts/bundle.sh [debug|release]   (default: release)
set -euo pipefail
cd "$(dirname "$0")/.."

CONFIG="${1:-release}"
swift build -c "$CONFIG"
BIN="$(swift build -c "$CONFIG" --show-bin-path)/AltSpaces"

APP="build/AltSpaces.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN" "$APP/Contents/MacOS/AltSpaces"
cp Resources/Info.plist "$APP/Contents/Info.plist"

# Sign with the local self-signed identity (scripts/make-signing-identity.sh): one
# that stays the same keeps macOS's permissions (Accessibility) across rebuilds.
# Without that script's own, any other "… Local Signing" identity will do.
# Ad-hoc ("-") signing changes every build, so permissions break.
IDENTITIES="$(security find-identity -v -p codesigning 2>/dev/null | sed -n 's/.*"\(.* Local Signing\)"$/\1/p')"
IDENTITY="$(printf '%s\n' "$IDENTITIES" | grep -x "AltSpaces Local Signing" | head -1 || true)"
[ -n "$IDENTITY" ] || IDENTITY="$(printf '%s\n' "$IDENTITIES" | head -1)"
if [ -n "$IDENTITY" ]; then
    codesign --force --deep --sign "$IDENTITY" "$APP"
    echo "Signed with \"$IDENTITY\""
else
    codesign --force --deep --sign - "$APP"
    echo "Signed ad-hoc (run scripts/make-signing-identity.sh to keep permissions across rebuilds)"
fi

echo "Built $APP"
echo "Run with: open $APP"
