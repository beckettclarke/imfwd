#!/bin/bash
# Assembles an .app for local use. Not notarized — see release.sh for that.
set -euo pipefail
cd "$(dirname "$0")"

swift build -c release

APP="build/IMForward.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources/web"
cp .build/release/imforward "$APP/Contents/MacOS/imforward"
cp Resources/Info.plist "$APP/Contents/Info.plist"
cp ../docs/* "$APP/Contents/Resources/web/"
cp ../worker/index.js "$APP/Contents/Resources/worker.js"

# Full Disk Access is bound to the app's code-signing identity. An ad-hoc
# signature changes on every build, which silently drops the grant, so prefer
# any real signing certificate already in the keychain.
IDENTITY="${CODESIGN_IDENTITY:-$(security find-identity -v -p codesigning 2>/dev/null \
  | grep -oE '"(Apple Development|Developer ID Application)[^"]+"' \
  | head -1 | tr -d '"')}"

if [ -n "${IDENTITY:-}" ]; then
  codesign --force --sign "$IDENTITY" --timestamp=none "$APP"
  echo "signed with $IDENTITY"
else
  codesign --force --sign - "$APP"
  echo "ad-hoc signed — Full Disk Access must be re-granted after each rebuild"
fi

echo "built $APP"
