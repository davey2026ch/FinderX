#!/bin/bash
# 构建 FinderX.app
set -euo pipefail
cd "$(dirname "$0")/.."

APP_NAME="FinderX"
BUNDLE_ID="com.finderx.app"
VERSION="1.0.0"
SDK=${SDK_OVERRIDE:-$(xcrun --sdk macosx --show-sdk-path)}
TARGET="arm64-apple-macos14.0"

BUILD_DIR="build"
APP="$BUILD_DIR/$APP_NAME.app"
# 先编到暂存目录，签好名再整体换上去。
#
# 🔴 为什么不能直接 `rm -rf $APP` 然后往里编译：编译要几十秒，这期间
# build/FinderX.app 是"半成品"（没有 Info.plist / 没有可执行文件）。
# 如果程序坞/访达里正好点了一下，系统会报「应用程序可能已损坏或不完整」——
# 用户真遇到过。改成原子替换后，那个路径下要么是旧的完整包，要么是新的完整包。
STAGE="$BUILD_DIR/.staging"
STAGED_APP="$STAGE/$APP_NAME.app"

# ---------- 编译 ----------
echo "==> 收集源文件"
SOURCES=$(find Sources Tests -name "*.swift" | sort | tr "\n" " ")

echo "==> 编译"
rm -rf "$STAGE"
mkdir -p "$STAGED_APP/Contents/MacOS" "$STAGED_APP/Contents/Resources"
# shellcheck disable=SC2086
xcrun swiftc \
  -sdk "$SDK" \
  -target "$TARGET" \
  -O \
  -swift-version 5 \
  -module-name FinderX \
  -framework AppKit -framework SwiftUI -framework QuickLookUI -framework Quartz \
  -framework AVKit -framework AVFoundation -framework PDFKit -framework UniformTypeIdentifiers \
  -framework CoreServices -framework QuickLookThumbnailing \
  $SOURCES \
  -o "$STAGED_APP/Contents/MacOS/$APP_NAME"

echo "==> 拷贝资源"
cp Resources/Info.plist "$STAGED_APP/Contents/Info.plist"
if [ -f Resources/AppIcon.icns ]; then cp Resources/AppIcon.icns "$STAGED_APP/Contents/Resources/"; fi
# 内置 7-Zip（加密压缩 / 解压 7z、加密 zip 用）
if [ -f Resources/7zz ]; then
    cp Resources/7zz "$STAGED_APP/Contents/Resources/7zz"
    chmod +x "$STAGED_APP/Contents/Resources/7zz"
fi
if [ -f Resources/7z-License.txt ]; then cp Resources/7z-License.txt "$STAGED_APP/Contents/Resources/"; fi

# ---------- 签名 ----------
# 使用固定的本地自签证书签名。
#
# 为什么不用临时签名（--sign -）：
#   临时签名的 CDHash 每次编译都会变，macOS 会把它当成"另一个新应用"，
#   于是每次重新编译后第一次访问桌面/文稿/下载都会重新弹权限框。
#   用固定证书签名后 CDHash 稳定，系统只问一次。
#
# 证书准备（只需做一次，见 scripts/setup-signing-cert.sh）：
#   钥匙串里名为 "FinderX Local Code Signing" 的代码签名证书。
SIGN_ID="FinderX Local Code Signing"
if security find-identity -v -p codesigning 2>/dev/null | grep -q "$SIGN_ID"; then
    echo "==> 使用固定证书签名: $SIGN_ID"
    # 先签内置的 7zz 可执行文件，再签整个 App
    if [ -f "$STAGED_APP/Contents/Resources/7zz" ]; then
        codesign --force --sign "$SIGN_ID" "$STAGED_APP/Contents/Resources/7zz" 2>/dev/null || true
    fi
    codesign --force --deep --options runtime --sign "$SIGN_ID" "$STAGED_APP" 2>/dev/null \
      || codesign --force --deep --sign "$SIGN_ID" "$STAGED_APP"
else
    echo "==> 未找到签名证书，退回临时签名（重编译后权限框会再弹一次）"
    echo "    如需永久解决：./scripts/setup-signing-cert.sh"
    codesign --force --deep --sign - "$STAGED_APP"
fi

# ---------- 换上去（原子，避免出现"半成品"应用） ----------
echo "==> 安装到 $APP"
rm -rf "$APP"
if ! mv "$STAGED_APP" "$APP"; then
    echo "!! 替换失败，尝试重试（程序坞/访达可能正占用）"
    sleep 1
    rm -rf "$APP"
    mv "$STAGED_APP" "$APP"
fi
rm -rf "$STAGE"

echo "==> 完成: $APP"
du -sh "$APP"
