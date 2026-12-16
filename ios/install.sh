#!/bin/bash
# 一键：签名编译 → 装进 iPhone → 启动
set -uo pipefail
DIR="$(cd "$(dirname "$0")" && pwd)"
UDID="${UDID:-$(cat "$DIR/../.udid" 2>/dev/null | tr -d '[:space:]')}"
if [ -z "$UDID" ]; then
  echo "✗ 未配置 iPhone UDID：把设备 UDID 写入项目根目录的 .udid（一行），或先 export UDID=<设备UDID>。"
  echo "  查看已连接设备：xcrun devicectl list devices"
  exit 1
fi
BUNDLE="${BUNDLE:-com.juzhi.deskpanel}"
cd "$DIR"

TEAM=$(security find-identity -v -p codesigning 2>/dev/null | grep -o '([A-Z0-9]\{10\})' | head -1 | tr -d '()')
if [ -z "$TEAM" ]; then
  echo "✗ 还没找到开发证书。先在 Xcode → Settings… → Accounts 登录 Apple ID，"
  echo "  然后回到这里重跑：bash ios/install.sh"
  exit 1
fi
echo "✓ 开发团队：$TEAM"

echo "→ 编译并签名（首次会自动申请证书和描述文件，可能要几十秒）"
xcodebuild -project DeskPanel.xcodeproj -scheme DeskPanel -configuration Debug \
  -destination "platform=iOS,id=$UDID" \
  -derivedDataPath /tmp/dpdd \
  -allowProvisioningUpdates \
  DEVELOPMENT_TEAM="$TEAM" \
  build 2>&1 | grep -E "error:|BUILD (SUCCEEDED|FAILED)" | tail -5

APP=/tmp/dpdd/Build/Products/Debug-iphoneos/DeskPanel.app
if [ ! -d "$APP" ]; then echo "✗ 没产出 App"; exit 1; fi

echo "→ 安装到手机"
xcrun devicectl device install app --device "$UDID" "$APP" 2>&1 | tail -3

echo "→ 启动"
xcrun devicectl device process launch --device "$UDID" "$BUNDLE" 2>&1 | tail -2
