#!/bin/zsh
# Buduje whxx_screenshot.app w ./build
# Użycie: ./build.sh            – tylko build
#         ./build.sh --install  – build + kopiuje do ~/Applications i uruchamia
set -euo pipefail
cd "$(dirname "$0")"

NAME=whxx_screenshot
swift build -c release
APP="build/$NAME.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp ".build/release/$NAME" "$APP/Contents/MacOS/$NAME"

cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleName</key><string>$NAME</string>
    <key>CFBundleDisplayName</key><string>$NAME</string>
    <key>CFBundleIdentifier</key><string>com.whoyoux.whxx-screenshot</string>
    <key>CFBundleExecutable</key><string>$NAME</string>
    <key>CFBundlePackageType</key><string>APPL</string>
    <key>CFBundleShortVersionString</key><string>0.1.0</string>
    <key>CFBundleVersion</key><string>1</string>
    <key>LSMinimumSystemVersion</key><string>15.0</string>
    <key>LSUIElement</key><true/>
    <key>NSHighResolutionCapable</key><true/>
    <key>NSMicrophoneUsageDescription</key><string>Nagrywanie dźwięku z mikrofonu razem z nagraniem ekranu.</string>
</dict>
</plist>
PLIST

codesign --force --deep --sign - "$APP"
echo "Zbudowano: $PWD/$APP"

if [[ "${1:-}" == "--install" ]]; then
    mkdir -p ~/Applications
    pkill -x "$NAME" 2>/dev/null || true
    rm -rf ~/Applications/"$NAME.app"
    cp -R "$APP" ~/Applications/
    echo "Zainstalowano: ~/Applications/$NAME.app"
    open ~/Applications/"$NAME.app"
fi
