#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
MACOS_ARCH="${MACOS_ARCH:-arm64}"
RESOURCE_DIR="${RESOURCE_DIR:-resources}"
case "$MACOS_ARCH" in
  arm64|x86_64) ;;
  *) echo "MACOS_ARCH must be arm64 or x86_64" >&2; exit 1 ;;
esac
DEFAULT_APP="/Applications/顺路.app"
if [ ! -w /Applications ]; then DEFAULT_APP="$HOME/Applications/顺路.app"; fi
APP="${APP_DEST:-$DEFAULT_APP}"
for f in mihomo geosite.dat geoip.dat Country.mmdb config.yaml install-helper.sh; do
  f="$RESOURCE_DIR/$f"
  if [ ! -f "$f" ]; then
    echo "missing $f — see README.md 的「构建」一节" >&2
    exit 1
  fi
done
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
xcrun swiftc -parse-as-library -swift-version 5 -target "$MACOS_ARCH-apple-macos13.0" \
  -framework SwiftUI -framework AppKit \
  OpenProxy.swift SubscriptionCore.swift SubscriptionInstaller.swift \
  -o "$APP/Contents/MacOS/Shunlu"
cp Info.plist "$APP/Contents/Info.plist"
if [ "${RELEASE_BUILD:-0}" = "1" ]; then
  # Never put private subscription/provider/meta files into a release bundle,
  # even if the maintainer's working tree happens to contain them.
  /usr/bin/rsync -a --checksum \
    "$RESOURCE_DIR/config.yaml" "$RESOURCE_DIR/install-helper.sh" "$RESOURCE_DIR/mihomo" \
    "$RESOURCE_DIR/geosite.dat" "$RESOURCE_DIR/geoip.dat" "$RESOURCE_DIR/Country.mmdb" \
    "$APP/Contents/Resources/"
  for forbidden in subscription.txt meta.json providers/yiyuan.yaml providers/mojie.yaml; do
    if [ -e "$APP/Contents/Resources/$forbidden" ]; then
      echo "refusing to package private file $forbidden" >&2
      exit 1
    fi
  done
else
  if [ -d "$RESOURCE_DIR" ]; then /usr/bin/rsync -a --checksum "$RESOURCE_DIR/" "$APP/Contents/Resources/"; fi
fi
chmod +x "$APP/Contents/Resources/mihomo"
if [ -f AppIcon.icns ]; then cp AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"; fi
/usr/bin/codesign --force --deep --sign - "$APP" >/dev/null 2>&1 || true
echo "built $APP ($MACOS_ARCH)"
