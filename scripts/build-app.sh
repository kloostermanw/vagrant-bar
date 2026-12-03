#!/bin/bash
# Build VagrantBar with SwiftPM and wrap the binary into VagrantBar.app
# (menu-bar only). The version comes from the VERSION file.
# Usage: scripts/build-app.sh [debug|release]   (defaults to release)
#
# Signing: macOS ties the permissions a user grants (Automation, administering the
# computer, ...) to the signature. An ad hoc signature changes with every build, so
# every build asks again; a Developer ID signature keeps them.
#   VAGRANTBAR_SIGN_IDENTITY unset  the first "Developer ID Application" identity in
#                                   the keychain, else ad hoc
#   VAGRANTBAR_SIGN_IDENTITY=-      ad hoc
#   VAGRANTBAR_SIGN_IDENTITY=<id>   that identity (name or SHA-1)
set -euo pipefail

cd "$(dirname "$0")/.."

APP_NAME="VagrantBar"
CONFIGURATION="${1:-release}"
APP="$APP_NAME.app"
VERSION="$(tr -d '[:space:]' < VERSION)"
BUILD_NUMBER="$(git rev-list --count HEAD 2>/dev/null || echo 1)"

echo "==> Building $APP_NAME $VERSION ($CONFIGURATION)"
swift build -c "$CONFIGURATION"
BIN_PATH="$(swift build -c "$CONFIGURATION" --show-bin-path)"

echo "==> Assembling $APP"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN_PATH/$APP_NAME" "$APP/Contents/MacOS/$APP_NAME"

echo "==> Rendering app icon"
ICONSET="$(mktemp -d)/AppIcon.iconset"
swift scripts/render-icon.swift Resources/hashicorp-vagrant.svg "$ICONSET"
iconutil -c icns "$ICONSET" -o "$APP/Contents/Resources/AppIcon.icns"
rm -rf "$(dirname "$ICONSET")"
cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleName</key><string>$APP_NAME</string>
    <key>CFBundleIdentifier</key><string>dev.local.vagrantbar</string>
    <key>CFBundleExecutable</key><string>$APP_NAME</string>
    <key>CFBundlePackageType</key><string>APPL</string>
    <key>CFBundleIconFile</key><string>AppIcon</string>
    <key>CFBundleShortVersionString</key><string>$VERSION</string>
    <key>CFBundleVersion</key><string>$BUILD_NUMBER</string>
    <key>LSMinimumSystemVersion</key><string>13.0</string>
    <key>LSUIElement</key><true/>
    <key>NSAppleEventsUsageDescription</key><string>VagrantBar opens Terminal to run vagrant ssh.</string>
</dict>
</plist>
PLIST

IDENTITY="${VAGRANTBAR_SIGN_IDENTITY:-}"
if [ -z "$IDENTITY" ]; then
  IDENTITY="$(security find-identity -v -p codesigning \
    | sed -n 's/.*"\(Developer ID Application: [^"]*\)".*/\1/p' | head -n 1)"
  if [ -z "$IDENTITY" ]; then
    IDENTITY="-"
    echo "warning: no Developer ID Application identity found, signing ad hoc:" >&2
    echo "         macOS will ask for the app's permissions again after every build" >&2
  fi
fi

if [ "$IDENTITY" = "-" ]; then
  echo "==> Signing (ad hoc)"
  codesign --force -s - "$APP"
else
  echo "==> Signing ($IDENTITY)"
  # Notarization needs the hardened runtime and a secure timestamp; the timestamp
  # needs the network, so debug builds skip it.
  TIMESTAMP="--timestamp"
  [ "$CONFIGURATION" = "release" ] || TIMESTAMP="--timestamp=none"
  codesign --force --options runtime "$TIMESTAMP" \
    --entitlements Resources/VagrantBar.entitlements \
    -s "$IDENTITY" "$APP"
fi
echo "==> Done: $(pwd)/$APP"
