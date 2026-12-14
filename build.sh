#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
APP="/Applications/顺路.app"
if [ ! -w /Applications ]; then APP="$HOME/Applications/顺路.app"; fi
for f in resources/mihomo resources/geosite.dat resources/geoip.dat resources/Country.mmdb \
         resources/config.yaml resources/install-helper.sh resources/subscription.txt \
         resources/meta.json resources/providers/yiyuan.yaml resources/providers/mojie.yaml; do
  if [ ! -f "$f" ]; then
    echo "missing $f — see README.md 的「构建」一节" >&2
    exit 1
  fi
done
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
xcrun swiftc -parse-as-library -swift-version 5 -target arm64-apple-macos13.0 \
  -framework SwiftUI -framework AppKit \
  OpenProxy.swift -o "$APP/Contents/MacOS/Shunlu"
cp Info.plist "$APP/Contents/Info.plist"
if [ -d resources ]; then /usr/bin/rsync -a --checksum resources/ "$APP/Contents/Resources/"; chmod +x "$APP/Contents/Resources/mihomo"; fi
if [ -f AppIcon.icns ]; then cp AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"; fi
/usr/bin/codesign --force --deep --sign - "$APP" >/dev/null 2>&1 || true
echo "built $APP"
