#!/bin/bash
# Build a release VagrantBar.app and package it into a drag-to-Applications .dmg.
# The app is signed with a Developer ID and the disk image is notarized, so
# Gatekeeper opens it without a warning. Notarization uses a notarytool keychain
# profile; create it once with:
#   xcrun notarytool store-credentials vagrantbar-notary --apple-id <id> --team-id <team>
# Set VAGRANTBAR_NOTARY_PROFILE to use another profile name, or
# VAGRANTBAR_SIGN_IDENTITY=- to package an ad hoc signed, un-notarized image.
# Usage: scripts/make-dmg.sh
set -euo pipefail

cd "$(dirname "$0")/.."

APP_NAME="VagrantBar"
APP_PATH="$APP_NAME.app"
DMG_OUT="$APP_NAME.dmg"

echo "==> Running tests"
swift test >/dev/null

scripts/build-app.sh release >/dev/null
[ -d "$APP_PATH" ] || { echo "build failed: $APP_PATH missing" >&2; exit 1; }

echo "==> Checking the signature"
codesign --verify --deep --strict "$APP_PATH" \
  || { echo "refusing to package an unsigned app: check scripts/build-app.sh" >&2; exit 1; }

# An ad hoc signed app loses its permissions on every update and is blocked by
# Gatekeeper, so only ship one when that was asked for explicitly.
NOTARIZE=1
# Read the signature once: piping codesign into `grep -q` trips pipefail.
SIGN_IDENTITY="$(codesign -dvv "$APP_PATH" 2>&1 | sed -n 's/^Authority=\(Developer ID Application.*\)/\1/p')"
if [ -n "$SIGN_IDENTITY" ]; then
  :
elif [ "${VAGRANTBAR_SIGN_IDENTITY:-}" = "-" ]; then
  NOTARIZE=0
  echo "warning: packaging an ad hoc signed app; the image will not be notarized" >&2
else
  echo "refusing to package an app without a Developer ID signature:" >&2
  echo "install a Developer ID Application certificate, or set VAGRANTBAR_SIGN_IDENTITY=-" >&2
  exit 1
fi

echo "==> Staging disk-image contents"
STAGING="$(mktemp -d)"
trap 'rm -rf "$STAGING"' EXIT
cp -R "$APP_PATH" "$STAGING/"
ln -s /Applications "$STAGING/Applications"   # drag-target for the user

echo "==> Creating $DMG_OUT"
rm -f "$DMG_OUT"
# `hdiutil create -volname -format` is deprecated in favour of `diskutil image`,
# which only exists on recent macOS; fall back to hdiutil on older systems.
if diskutil image create from --help >/dev/null 2>&1; then
  # diskutil writes progress to stderr; only show its output if it fails.
  out="$(diskutil image create from \
    --format UDZO \
    --volumeName "$APP_NAME" \
    "$STAGING" \
    "$DMG_OUT" 2>&1)" || { echo "$out" >&2; exit 1; }
else
  hdiutil create \
    -volname "$APP_NAME" \
    -srcfolder "$STAGING" \
    -fs HFS+ \
    -format UDZO \
    -ov \
    "$DMG_OUT" >/dev/null
fi

if [ "$NOTARIZE" = 1 ]; then
  PROFILE="${VAGRANTBAR_NOTARY_PROFILE:-vagrantbar-notary}"

  echo "==> Signing $DMG_OUT"
  codesign --force --timestamp -s "$SIGN_IDENTITY" "$DMG_OUT"

  echo "==> Notarizing (this takes a few minutes)"
  # notarytool exits 0 even when Apple rejects the upload, so read the status.
  result="$(xcrun notarytool submit "$DMG_OUT" --keychain-profile "$PROFILE" --wait 2>&1)" \
    || { echo "$result" >&2; exit 1; }
  if ! echo "$result" | grep -q 'status: Accepted'; then
    echo "$result" >&2
    id="$(echo "$result" | sed -n 's/^ *id: //p' | head -n 1)"
    echo "notarization failed; details: xcrun notarytool log $id --keychain-profile $PROFILE" >&2
    exit 1
  fi

  echo "==> Stapling the notarization ticket"
  xcrun stapler staple "$DMG_OUT" >/dev/null
fi

echo "==> Done: $(pwd)/$DMG_OUT"
