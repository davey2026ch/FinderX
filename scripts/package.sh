#!/bin/bash
# 打包 FinderX.app 为 dmg（无需第三方工具）
set -euo pipefail
cd "$(dirname "$0")/.."

VERSION=$(/usr/libexec/PlistBuddy -c "Print :CFBundleShortVersionString" build/FinderX.app/Contents/Info.plist 2>/dev/null || echo "1.0.0")
DMG="build/FinderX-${VERSION}.dmg"
STAGE="build/dmg-stage"

if [ ! -d build/FinderX.app ]; then echo "请先运行 ./scripts/build.sh"; exit 1; fi

rm -rf "$STAGE" "$DMG"
mkdir -p "$STAGE"
cp -R build/FinderX.app "$STAGE/"
ln -s /Applications "$STAGE/Applications"

hdiutil create -volname "FinderX" -srcfolder "$STAGE" -ov -format UDZO "$DMG" >/dev/null
rm -rf "$STAGE"
echo "==> 已生成: $DMG"
du -sh "$DMG"
