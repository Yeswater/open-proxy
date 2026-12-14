#!/bin/bash
set -euo pipefail
USER_NAME="${1:-$(stat -f %Su /dev/console)}"
USER_HOME=$(dscl . -read "/Users/$USER_NAME" NFSHomeDirectory | awk '{print $2}')
APP="/Applications/顺路.app"
SUPPORT="$USER_HOME/Library/Application Support/Shunlu"
MIHOMO="$APP/Contents/Resources/mihomo"
PLIST="/Library/LaunchDaemons/app.shunlu.engine.plist"
LABEL="app.shunlu.engine"
if [ "$(id -u)" -ne 0 ]; then echo "need root"; exit 1; fi
[ -x "$MIHOMO" ] || { echo "mihomo not found: $MIHOMO"; exit 1; }
[ -f "$SUPPORT/config.yaml" ] || { echo "config missing: $SUPPORT/config.yaml"; exit 1; }
launchctl bootout "system/$LABEL" 2>/dev/null || true
cat > "$PLIST" <<PLIST_EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>Label</key><string>app.shunlu.engine</string>
    <key>ProgramArguments</key>
    <array>
        <string>$MIHOMO</string>
        <string>-d</string><string>$SUPPORT</string>
        <string>-f</string><string>$SUPPORT/config.yaml</string>
    </array>
    <key>WorkingDirectory</key><string>$SUPPORT</string>
    <key>RunAtLoad</key><true/>
    <key>KeepAlive</key><true/>
    <key>ThrottleInterval</key><integer>5</integer>
    <key>StandardOutPath</key><string>$SUPPORT/engine-root.log</string>
    <key>StandardErrorPath</key><string>$SUPPORT/engine-root.log</string>
</dict>
</plist>
PLIST_EOF
chown root:wheel "$PLIST"
chmod 644 "$PLIST"
launchctl enable "system/$LABEL" 2>/dev/null || true
launchctl bootstrap system "$PLIST"
sleep 1
launchctl print "system/$LABEL" >/dev/null
echo "installed $LABEL"
