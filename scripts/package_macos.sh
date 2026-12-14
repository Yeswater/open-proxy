#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
ROOT="$PWD"

ARCH="${1:-arm64}"
case "$ARCH" in
  arm64|x86_64) ;;
  *) echo "usage: $0 [arm64|x86_64]" >&2; exit 1 ;;
esac

PYTHON="${PYTHON:-python3}"
DIST="${DIST_DIR:-$ROOT/dist}"
WORK="$DIST/.work-$ARCH"
APP_NAME="顺路.app"
STAGE_NAME="open-proxy-macos-$ARCH"
STAGE="$WORK/$STAGE_NAME"
APP="$WORK/$APP_NAME"
ARCHIVE="$DIST/$STAGE_NAME.zip"

rm -rf "$WORK" "$ARCHIVE"
mkdir -p "$WORK" "$DIST"

"$PYTHON" scripts/fetch_release_assets.py --target "macos-$ARCH" --out "$WORK/resources"
cp resources/config.yaml resources/install-helper.sh "$WORK/resources/"

MACOS_ARCH="$ARCH" RELEASE_BUILD=1 RESOURCE_DIR="$WORK/resources" APP_DEST="$APP" ./build.sh

# The archive must contain exactly the expected architecture and no personal data.
BUILT_ARCHES="$(/usr/bin/lipo -archs "$APP/Contents/MacOS/Shunlu")"
case " $BUILT_ARCHES " in
  *" $ARCH "*) ;;
  *) echo "unexpected Swift binary architecture: $BUILT_ARCHES (wanted $ARCH)" >&2; exit 1 ;;
esac
MIHOMO_ARCHES="$(/usr/bin/lipo -archs "$APP/Contents/Resources/mihomo")"
case " $MIHOMO_ARCHES " in
  *" $ARCH "*) ;;
  *) echo "unexpected mihomo architecture: $MIHOMO_ARCHES (wanted $ARCH)" >&2; exit 1 ;;
esac
for required in config.yaml install-helper.sh mihomo geosite.dat geoip.dat Country.mmdb \
                AppIcon.icns; do
  test -s "$APP/Contents/Resources/$required" || {
    echo "missing bundled resource: $required" >&2
    exit 1
  }
done
for forbidden in subscription.txt meta.json providers/yiyuan.yaml providers/mojie.yaml; do
  if [ -e "$APP/Contents/Resources/$forbidden" ]; then
    echo "private file leaked into release app: $forbidden" >&2
    exit 1
  fi
done
/usr/bin/codesign --verify --deep --strict "$APP"
/usr/bin/plutil -lint "$APP/Contents/Info.plist" >/dev/null

# A native smoke check is possible only when the build host matches the target.
if [ "$(uname -m)" = "$ARCH" ]; then
  "$APP/Contents/Resources/mihomo" -v >/dev/null
fi

mkdir -p "$STAGE"
cp -R "$APP" "$STAGE/$APP_NAME"
cp packaging/macos/INSTALL.txt "$STAGE/INSTALL-macOS.txt"
cp LICENSE NOTICE.md README.md "$STAGE/"
/usr/bin/xattr -cr "$STAGE" 2>/dev/null || true
/usr/bin/ditto -c -k --keepParent --sequesterRsrc "$STAGE" "$ARCHIVE"

rm -rf "$WORK"
shasum -a 256 "$ARCHIVE"
echo "packaged $ARCHIVE"
