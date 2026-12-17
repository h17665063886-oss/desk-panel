#!/bin/bash
# 构建未签名的 iOS Release IPA（不包含任何证书、描述文件或设备 UDID）。
# 用户需用自己的 Apple ID 通过 Sideloadly / AltStore / Xcode 重签后安装。
# 用法：bash packaging/ios/build-ipa.sh
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
VERSION="${VERSION:-1.0.0}"
OUT_DIR="${OUT_DIR:-$ROOT/dist}"
IPA_NAME="AXIOM-DeskPanel-iOS-${VERSION}-unsigned.ipa"
export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"

WORK="$(mktemp -d "${TMPDIR:-/tmp}/axiom-ios-ipa.XXXXXX")"
trap 'rm -rf "$WORK"' EXIT
mkdir -p "$OUT_DIR" "$WORK/Payload"

echo "→ 编译 iOS Release（未签名）"
xcodebuild -project "$ROOT/ios/DeskPanel.xcodeproj" \
  -scheme DeskPanel \
  -configuration Release \
  -sdk iphoneos \
  -destination 'generic/platform=iOS' \
  -derivedDataPath "$WORK/DerivedData" \
  CODE_SIGNING_ALLOWED=NO \
  CODE_SIGNING_REQUIRED=NO \
  CODE_SIGN_IDENTITY="" \
  DEVELOPMENT_TEAM="" \
  build > "$WORK/build.log" 2>&1 || {
    echo "✗ 编译失败，最后 40 行日志：" >&2
    tail -40 "$WORK/build.log" >&2
    exit 1
  }

APP="$WORK/DerivedData/Build/Products/Release-iphoneos/DeskPanel.app"
if [ ! -d "$APP" ]; then
  echo "✗ 没有找到构建产物：$APP" >&2
  exit 1
fi
if [ -e "$APP/embedded.mobileprovision" ]; then
  echo "✗ 产物意外包含描述文件，拒绝打包。" >&2
  exit 1
fi

/usr/bin/ditto "$APP" "$WORK/Payload/DeskPanel.app"
rm -f "$OUT_DIR/$IPA_NAME"
(cd "$WORK" && /usr/bin/zip -qry "$OUT_DIR/$IPA_NAME" Payload)

echo "✓ $OUT_DIR/$IPA_NAME"
