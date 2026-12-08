#!/bin/zsh
# Notarizes build/whxx_screenshot.app and produces dist/whxx_screenshot-<version>.{dmg,zip}
# Run ./build.sh first (signed with a Developer ID certificate).
#
# Notary credentials – one of:
#   NOTARY_PROFILE=<name>   keychain profile created with `xcrun notarytool store-credentials`
#   APPLE_ID + APPLE_TEAM_ID + APPLE_APP_PASSWORD   (app-specific password, used in CI)
set -euo pipefail
cd "$(dirname "$0")/.."

NAME=whxx_screenshot
APP="build/$NAME.app"
VERSION=$(/usr/libexec/PlistBuddy -c "Print :CFBundleShortVersionString" "$APP/Contents/Info.plist")
IDENTITY=$(codesign -dvv "$APP" 2>&1 | sed -n 's/^Authority=\(Developer ID Application.*\)$/\1/p' | head -1)
[[ -n "$IDENTITY" ]] || { echo "error: $APP is not signed with a Developer ID certificate" >&2; exit 1; }

if [[ -n "${NOTARY_PROFILE:-}" ]]; then
    NOTARY_ARGS=(--keychain-profile "$NOTARY_PROFILE")
elif [[ -n "${APPLE_ID:-}" && -n "${APPLE_TEAM_ID:-}" && -n "${APPLE_APP_PASSWORD:-}" ]]; then
    NOTARY_ARGS=(--apple-id "$APPLE_ID" --team-id "$APPLE_TEAM_ID" --password "$APPLE_APP_PASSWORD")
else
    echo "error: set NOTARY_PROFILE or APPLE_ID/APPLE_TEAM_ID/APPLE_APP_PASSWORD" >&2
    exit 1
fi

notarize() {
    echo "==> Notarizing $1"
    xcrun notarytool submit "$1" "${NOTARY_ARGS[@]}" --wait --timeout 30m
}

rm -rf dist && mkdir -p dist
WORK=$(mktemp -d)

# 1) notarize + staple the app
ditto -c -k --keepParent "$APP" "$WORK/$NAME.zip"
notarize "$WORK/$NAME.zip"
xcrun stapler staple "$APP"

# 2) zip of the stapled app
ditto -c -k --keepParent "$APP" "dist/$NAME-$VERSION.zip"

# 3) DMG with an /Applications shortcut, signed + notarized + stapled
STAGE="$WORK/dmg"
mkdir -p "$STAGE"
cp -R "$APP" "$STAGE/"
ln -s /Applications "$STAGE/Applications"
hdiutil create -volname "$NAME $VERSION" -srcfolder "$STAGE" -ov -format UDZO "dist/$NAME-$VERSION.dmg"
codesign --force --timestamp --sign "$IDENTITY" "dist/$NAME-$VERSION.dmg"
notarize "dist/$NAME-$VERSION.dmg"
xcrun stapler staple "dist/$NAME-$VERSION.dmg"

rm -rf "$WORK"
spctl -a -t exec -vv "$APP" || true
echo "==> Done:"
ls -lh dist
