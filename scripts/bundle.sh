#!/usr/bin/env bash
# Builds AltSpaces with SwiftPM and wraps it in a runnable .app bundle.
# Usage: scripts/bundle.sh [debug|release]   (default: release)
# UNIVERSAL=1 builds for both Apple silicon and Intel (scripts/release.sh does).
# NO_SIGN=1 leaves signing to the caller (scripts/release.sh signs with a Developer ID).
set -euo pipefail
cd "$(dirname "$0")/.."

CONFIG="${1:-release}"
ARCH_FLAGS=()
[ "${UNIVERSAL:-0}" = 1 ] && ARCH_FLAGS=(--arch arm64 --arch x86_64)
swift build -c "$CONFIG" ${ARCH_FLAGS[@]+"${ARCH_FLAGS[@]}"}
BIN_DIR="$(swift build -c "$CONFIG" ${ARCH_FLAGS[@]+"${ARCH_FLAGS[@]}"} --show-bin-path)"
BIN="$BIN_DIR/AltSpaces"

APP="build/AltSpaces.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN" "$APP/Contents/MacOS/AltSpaces"
cp Resources/Info.plist "$APP/Contents/Info.plist"

# Sparkle, the updater. SwiftPM leaves the framework next to the binary.
mkdir -p "$APP/Contents/Frameworks"
ditto "$BIN_DIR/Sparkle.framework" "$APP/Contents/Frameworks/Sparkle.framework"
cp Resources/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"

if [ "${NO_SIGN:-0}" = 1 ]; then
    echo "Built $APP (unsigned)"
    exit 0
fi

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
