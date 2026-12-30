#!/usr/bin/env bash
# Builds a release of AltSpaces: a universal app signed with a Developer ID and
# notarized, as a DMG (for people downloading it) and a zip (for Sparkle
# updates), plus the Sparkle appcast and the Homebrew cask for that version.
#
# Usage: scripts/release.sh 0.2.0
#
# Needs (see docs/RELEASING.md):
#   DEVELOPER_ID   the signing identity, e.g. "Developer ID Application: Tam … (TEAMID)".
#                  Found in the keychain on its own when there is only one.
#   Notarization, one of:
#     NOTARY_PROFILE                              a profile saved with `xcrun notarytool store-credentials`
#     NOTARY_KEY_PATH, NOTARY_KEY_ID, NOTARY_ISSUER   an App Store Connect API key (used in CI)
#   SPARKLE_KEY_FILE   the Sparkle private key exported with `generate_keys -x`; without it,
#                      sign_update uses the key in the login keychain.
#   NOTES_FILE         the release notes for the update window, as Markdown
#                      (default: docs/releases/v<version>.md, if there is one).
#   SKIP_NOTARIZE=1    signs but doesn't notarize, to try the steps without Apple's service.
#
# Writes to dist/: AltSpaces-<version>.dmg, AltSpaces-<version>.zip, appcast.xml, altspaces.rb
set -euo pipefail
cd "$(dirname "$0")/.."

VERSION="${1:?Usage: scripts/release.sh <version>, e.g. 0.2.0}"
VERSION="${VERSION#v}"
REPO="${GITHUB_REPOSITORY:-TamDBe/AltSpaces}"
# Sparkle compares CFBundleVersion, so it has to go up with every release.
BUILD="${BUILD_NUMBER:-$(git rev-list --count HEAD)}"
MIN_MACOS="$(/usr/libexec/PlistBuddy -c 'Print :LSMinimumSystemVersion' Resources/Info.plist)"

APP="build/AltSpaces.app"
DIST="dist"
ZIP="$DIST/AltSpaces-$VERSION.zip"
DMG="$DIST/AltSpaces-$VERSION.dmg"
SPARKLE_BIN=".build/artifacts/sparkle/Sparkle/bin"

# --- Signing identity ---------------------------------------------------------
if [ -z "${DEVELOPER_ID:-}" ]; then
    DEVELOPER_ID="$(security find-identity -v -p codesigning | sed -n 's/.*"\(Developer ID Application: .*\)"$/\1/p' | head -1)"
fi
[ -n "$DEVELOPER_ID" ] || { echo "No \"Developer ID Application\" identity found. See docs/RELEASING.md." >&2; exit 1; }
echo "Signing as: $DEVELOPER_ID"

# --- Build --------------------------------------------------------------------
rm -rf "$DIST" && mkdir -p "$DIST"
UNIVERSAL=1 NO_SIGN=1 scripts/bundle.sh release

PLIST="$APP/Contents/Info.plist"
/usr/libexec/PlistBuddy -c "Set :CFBundleShortVersionString $VERSION" "$PLIST"
/usr/libexec/PlistBuddy -c "Set :CFBundleVersion $BUILD" "$PLIST"

# --- Sign, from the inside out (no --deep), with the hardened runtime ----------
sign() { codesign --force --timestamp --options runtime --sign "$DEVELOPER_ID" "$@"; }
SPARKLE="$APP/Contents/Frameworks/Sparkle.framework"
sign "$SPARKLE/Versions/B/XPCServices/Installer.xpc"
sign --preserve-metadata=entitlements "$SPARKLE/Versions/B/XPCServices/Downloader.xpc"
sign "$SPARKLE/Versions/B/Autoupdate"
sign "$SPARKLE/Versions/B/Updater.app"
sign "$SPARKLE"
sign "$APP"
codesign --verify --strict --deep --verbose=2 "$APP"

# --- Notarize -----------------------------------------------------------------
notarize() {
    [ "${SKIP_NOTARIZE:-0}" = 1 ] && { echo "Skipping notarization of $1"; return; }
    if [ -n "${NOTARY_PROFILE:-}" ]; then
        xcrun notarytool submit "$1" --keychain-profile "$NOTARY_PROFILE" --wait
    else
        xcrun notarytool submit "$1" --key "${NOTARY_KEY_PATH:?}" --key-id "${NOTARY_KEY_ID:?}" \
            --issuer "${NOTARY_ISSUER:?}" --wait
    fi
}

# The app goes to Apple in a zip, then gets its ticket stapled.
ditto -c -k --keepParent "$APP" "$DIST/notarize.zip"
notarize "$DIST/notarize.zip"
rm "$DIST/notarize.zip"
[ "${SKIP_NOTARIZE:-0}" = 1 ] || xcrun stapler staple "$APP"

# --- Zip for Sparkle ----------------------------------------------------------
ditto -c -k --sequesterRsrc --keepParent "$APP" "$ZIP"

# --- DMG for people downloading it -------------------------------------------
scripts/make-dmg.sh "$APP" "$DMG"
codesign --force --timestamp --sign "$DEVELOPER_ID" "$DMG"
notarize "$DMG"
[ "${SKIP_NOTARIZE:-0}" = 1 ] || xcrun stapler staple "$DMG"

# --- Sparkle appcast ----------------------------------------------------------
if [ -n "${SPARKLE_KEY_FILE:-}" ]; then
    SIGNATURE="$("$SPARKLE_BIN/sign_update" --ed-key-file "$SPARKLE_KEY_FILE" "$ZIP")"
else
    SIGNATURE="$("$SPARKLE_BIN/sign_update" "$ZIP")"
fi
# sign_update prints: sparkle:edSignature="…" length="…"
ZIP_URL="https://github.com/$REPO/releases/download/v$VERSION/$(basename "$ZIP")"
# The notes are in the feed itself: a link would show the whole web page.
NOTES_FILE="${NOTES_FILE:-docs/releases/v$VERSION.md}"
if [ -s "$NOTES_FILE" ]; then
    NOTES="$(sed 's/]]>/]]]]><![CDATA[>/g' "$NOTES_FILE")"
else
    NOTES="AltSpaces $VERSION"
fi
cat > "$DIST/appcast.xml" <<XML
<?xml version="1.0" encoding="utf-8"?>
<rss version="2.0" xmlns:sparkle="http://www.andymatuschak.org/xml-namespaces/sparkle">
  <channel>
    <title>AltSpaces</title>
    <link>https://github.com/$REPO</link>
    <item>
      <title>Version $VERSION</title>
      <pubDate>$(LC_ALL=C date -u "+%a, %d %b %Y %H:%M:%S +0000")</pubDate>
      <sparkle:version>$BUILD</sparkle:version>
      <sparkle:shortVersionString>$VERSION</sparkle:shortVersionString>
      <sparkle:minimumSystemVersion>$MIN_MACOS</sparkle:minimumSystemVersion>
      <description sparkle:format="markdown"><![CDATA[$NOTES]]></description>
      <enclosure url="$ZIP_URL" type="application/octet-stream" $SIGNATURE />
    </item>
  </channel>
</rss>
XML

# --- Homebrew cask ------------------------------------------------------------
SHA="$(shasum -a 256 "$DMG" | cut -d' ' -f1)"
sed -e "s/@VERSION@/$VERSION/g" -e "s/@SHA256@/$SHA/g" -e "s|@REPO@|$REPO|g" \
    packaging/homebrew/altspaces.rb.in > "$DIST/altspaces.rb"

echo
echo "Release $VERSION (build $BUILD) is in $DIST/:"
ls -lh "$DIST"
