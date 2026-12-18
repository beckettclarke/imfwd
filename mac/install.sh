#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"

./build.sh

LABEL="ca.beckettclarke.imforward"
TARGET="/Applications/IMForward.app"
PLIST="$HOME/Library/LaunchAgents/$LABEL.plist"
OUTPUT="${IMFORWARD_OUTPUT:-$HOME/.imforward}"
INTERVAL="${IMFORWARD_INTERVAL:-30}"

rm -rf "$TARGET"
cp -R build/IMForward.app "$TARGET"

mkdir -p "$(dirname "$PLIST")"
cat > "$PLIST" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>Label</key>
  <string>$LABEL</string>
  <key>ProgramArguments</key>
  <array>
    <string>$TARGET/Contents/MacOS/imforward</string>
    <string>run</string>
    <string>--output</string>
    <string>$OUTPUT</string>
    <string>--interval</string>
    <string>$INTERVAL</string>
  </array>
  <key>RunAtLoad</key>
  <true/>
  <key>KeepAlive</key>
  <true/>
  <key>ProcessType</key>
  <string>Background</string>
  <key>LowPriorityIO</key>
  <true/>
  <key>Nice</key>
  <integer>5</integer>
</dict>
</plist>
EOF

launchctl bootout "gui/$(id -u)/$LABEL" 2>/dev/null || true
launchctl bootstrap "gui/$(id -u)" "$PLIST"

cat <<EOF

installed.
  app      $TARGET
  data     $OUTPUT
  log      ~/Library/Logs/IMForward/log.txt
  agent    $PLIST

next:
  1. System Settings > Privacy & Security > Full Disk Access
     add /Applications/IMForward.app and enable it
  2. launchctl kickstart -k gui/$(id -u)/$LABEL
  3. ls $OUTPUT          (index.json should appear within a minute)
EOF

if [ ! -f "$HOME/.imforward/config.json" ]; then
  cat <<EOF

  4. open IMForward.app and paste a Cloudflare API token
     (until then the app stays local-only)
EOF
fi
