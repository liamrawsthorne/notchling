#!/usr/bin/env bash
# Builds Notchling.app so the pet can run without Terminal (and at login).
set -euo pipefail
cd "$(dirname "$0")"

# BUILD_NUMBER comes from GitHub Actions (0 = a local development build).
# UPDATE_REPO is where the app looks for new releases.
BUILD_NUMBER="${BUILD_NUMBER:-0}"
UPDATE_REPO="${UPDATE_REPO:-${GITHUB_REPOSITORY:-liamrawsthorne/notchling}}"

swift build -c release
BIN="$(swift build -c release --show-bin-path)/Notchling"

APP="Notchling.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS"
cp "$BIN" "$APP/Contents/MacOS/Notchling"

cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleName</key><string>Notchling</string>
    <key>CFBundleDisplayName</key><string>Notchling</string>
    <key>CFBundleIdentifier</key><string>dev.notchling.app</string>
    <key>CFBundleExecutable</key><string>Notchling</string>
    <key>CFBundlePackageType</key><string>APPL</string>
    <key>CFBundleShortVersionString</key><string>1.0.${BUILD_NUMBER}</string>
    <key>CFBundleVersion</key><string>${BUILD_NUMBER}</string>
    <key>NotchlingUpdateRepo</key><string>${UPDATE_REPO}</string>
    <key>LSMinimumSystemVersion</key><string>13.0</string>
    <key>LSUIElement</key><true/>
    <key>NSHighResolutionCapable</key><true/>
    <key>NSAppleEventsUsageDescription</key><string>Notchling uses this to show what Spotify is playing and to play, pause and skip from the notch.</string>
</dict>
</plist>
PLIST

# Ad-hoc signature: macOS needs one to run the app, and the updater checks it.
codesign --force --sign - "$APP"

echo "Built $APP (build $BUILD_NUMBER)"
echo "Run it:            open $APP"
echo "Start at login:    System Settings → General → Login Items → +"
