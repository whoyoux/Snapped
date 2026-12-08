#!/bin/zsh
# Builds build/Snapped.app (universal: arm64 + x86_64).
#
# Usage: ./build.sh            – build + sign
#        ./build.sh --install  – also copy to ~/Applications and launch
#
# Env:
#   VERSION        marketing version (default: latest git tag without "v", or 0.1.0)
#   BUILD_NUMBER   build number (default: git commit count)
#   SIGN_IDENTITY  codesign identity (default: first "Developer ID Application" in the keychain, else ad-hoc "-")
set -euo pipefail
cd "$(dirname "$0")"

NAME=Snapped
# Kept from the app's original name: changing it would reset Screen Recording permission, settings and login item.
BUNDLE_ID=com.whoyoux.whxx-screenshot

VERSION="${VERSION:-$(git describe --tags --abbrev=0 2>/dev/null | sed 's/^v//' || true)}"
VERSION="${VERSION:-0.1.0}"
BUILD_NUMBER="${BUILD_NUMBER:-$(git rev-list --count HEAD 2>/dev/null || echo 1)}"
if [[ -z "${SIGN_IDENTITY:-}" ]]; then
    SIGN_IDENTITY=$(security find-identity -v -p codesigning 2>/dev/null \
        | grep -o '"Developer ID Application: [^"]*"' | head -1 | tr -d '"' || true)
    SIGN_IDENTITY="${SIGN_IDENTITY:--}"
fi

echo "==> Building $NAME $VERSION ($BUILD_NUMBER)"
swift build -c release --arch arm64 --arch x86_64
BIN_DIR=$(swift build -c release --arch arm64 --arch x86_64 --show-bin-path)

APP="build/$NAME.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN_DIR/$NAME" "$APP/Contents/MacOS/$NAME"
cp Resources/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"

cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleName</key><string>$NAME</string>
    <key>CFBundleDisplayName</key><string>$NAME</string>
    <key>CFBundleIdentifier</key><string>$BUNDLE_ID</string>
    <key>CFBundleExecutable</key><string>$NAME</string>
    <key>CFBundleIconFile</key><string>AppIcon</string>
    <key>CFBundlePackageType</key><string>APPL</string>
    <key>CFBundleShortVersionString</key><string>$VERSION</string>
    <key>CFBundleVersion</key><string>$BUILD_NUMBER</string>
    <key>CFBundleDevelopmentRegion</key><string>en</string>
    <key>CFBundleLocalizations</key><array><string>en</string></array>
    <key>LSApplicationCategoryType</key><string>public.app-category.productivity</string>
    <key>LSMinimumSystemVersion</key><string>15.0</string>
    <key>LSUIElement</key><true/>
    <key>NSHighResolutionCapable</key><true/>
    <key>NSHumanReadableCopyright</key><string>© $(date +%Y) whoyoux</string>
    <key>NSMicrophoneUsageDescription</key><string>Records microphone audio together with your screen recording.</string>
</dict>
</plist>
PLIST

if [[ "$SIGN_IDENTITY" == "-" ]]; then
    echo "==> Signing ad-hoc (no Developer ID certificate found)"
    codesign --force --sign - --entitlements Snapped.entitlements "$APP"
else
    echo "==> Signing with: $SIGN_IDENTITY"
    codesign --force --options runtime --timestamp \
        --entitlements Snapped.entitlements --sign "$SIGN_IDENTITY" "$APP"
fi
codesign --verify --strict --verbose=1 "$APP"
echo "Built: $PWD/$APP"

if [[ "${1:-}" == "--install" ]]; then
    mkdir -p ~/Applications
    pkill -x "$NAME" 2>/dev/null || true
    rm -rf ~/Applications/"$NAME.app"
    cp -R "$APP" ~/Applications/
    echo "Installed: ~/Applications/$NAME.app"
    open ~/Applications/"$NAME.app"
fi
