#!/bin/bash
# Builds a universal, notarized, stapled release zip.
#
# Notarization needs credentials, supplied either way:
#   xcrun notarytool store-credentials imforward   # once, then:
#   KEYCHAIN_PROFILE=imforward ./release.sh
# or
#   APPLE_ID=... APPLE_TEAM_ID=... APPLE_APP_PASSWORD=... ./release.sh
set -euo pipefail
cd "$(dirname "$0")"

IDENTITY="${CODESIGN_IDENTITY:-$(security find-identity -v -p codesigning 2>/dev/null \
  | grep -oE '"Developer ID Application[^"]+"' | head -1 | tr -d '"')}"
if [ -z "${IDENTITY:-}" ]; then
  echo "no Developer ID Application identity in the keychain — notarization needs one" >&2
  exit 1
fi

echo "==> building universal binary"
swift build -c release --arch arm64 --arch x86_64

BINARY="$(find .build -path '*Release/imforward' -type f | head -1)"
if [ -z "${BINARY}" ]; then
  echo "could not find the built binary" >&2
  exit 1
fi

APP="build/IMForward.app"
rm -rf "$APP" build/IMForward.zip
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources/web"
cp "$BINARY" "$APP/Contents/MacOS/imforward"
cp Resources/Info.plist "$APP/Contents/Info.plist"
cp ../docs/* "$APP/Contents/Resources/web/"
cp ../worker/index.js "$APP/Contents/Resources/worker.js"

echo "==> signing with hardened runtime"
codesign --force --options runtime --timestamp --sign "$IDENTITY" "$APP"

echo "==> notarizing"
# zip, not ditto: ditto stores extended attributes as AppleDouble "._" entries,
# which unzip then materialises as real files inside the bundle and breaks the
# code seal. zip writes a plain archive that every extractor handles.
(cd build && rm -f IMForward.zip && zip -r -y -q IMForward.zip IMForward.app)
if [ -n "${KEYCHAIN_PROFILE:-}" ]; then
  xcrun notarytool submit build/IMForward.zip --keychain-profile "$KEYCHAIN_PROFILE" --wait
else
  xcrun notarytool submit build/IMForward.zip --wait \
    --apple-id "${APPLE_ID:?set APPLE_ID}" \
    --team-id "${APPLE_TEAM_ID:?set APPLE_TEAM_ID}" \
    --password "${APPLE_APP_PASSWORD:?set APPLE_APP_PASSWORD}"
fi

echo "==> stapling"
xcrun stapler staple "$APP"

echo
echo "built $APP and build/IMForward.zip"
