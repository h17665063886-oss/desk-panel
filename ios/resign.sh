#!/bin/bash
# 自动重签：设备在线 + 距上次成功签署 >= 5 天 才干活；否则静默退出
set -uo pipefail
DIR="$(cd "$(dirname "$0")" && pwd)"
UDID="${UDID:-$(cat "$DIR/../.udid" 2>/dev/null | tr -d '[:space:]')}"
BUNDLE="${BUNDLE:-com.juzhi.deskpanel}"
LOG=/tmp/deskpanel-resign.log
STAMP=/tmp/deskpanel-resign.stamp
MAX_AGE=$((5*86400))
export PATH=/opt/homebrew/bin:/usr/bin:/bin:/usr/sbin:/sbin

say(){ echo "[$(date '+%F %T')] $*" >>"$LOG"; }
notify(){ /usr/bin/osascript -e "display notification \"$1\" with title \"AXIOM 重签\"" >/dev/null 2>&1 || true; }
if [ -z "$UDID" ]; then
  say "skip：未配置 UDID（写入 .udid 或 export UDID=… 后再试）"; exit 0
fi

# 1. 到点了吗
if [ -f "$STAMP" ]; then
  age=$(( $(date +%s) - $(stat -f %m "$STAMP") ))
  if [ "$age" -lt "$MAX_AGE" ]; then exit 0; fi
fi

# 2. 手机在不在
if ! /usr/bin/xcrun devicectl list devices 2>/dev/null | grep -q "$UDID.*connected"; then
  say "skip：手机未连接"; exit 0
fi

# 3. 证书在不在
TEAM=$(security find-identity -v -p codesigning 2>/dev/null | grep -o '([A-Z0-9]\{10\})' | head -1 | tr -d '()')
if [ -z "$TEAM" ]; then say "fail：找不到开发证书"; notify "找不到开发证书，需要登录 Xcode 账号"; exit 1; fi

say "开始重签 team=$TEAM"
cd "$DIR"
/usr/bin/xcodebuild -project DeskPanel.xcodeproj -scheme DeskPanel -configuration Debug \
  -destination "platform=iOS,id=$UDID" -derivedDataPath /tmp/dpdd \
  -allowProvisioningUpdates -allowProvisioningDeviceRegistration \
  DEVELOPMENT_TEAM="$TEAM" build >/tmp/deskpanel-resign-build.log 2>&1
BUILD_RC=$?
APP=/tmp/dpdd/Build/Products/Debug-iphoneos/DeskPanel.app
if [ $BUILD_RC -ne 0 ] || [ ! -d "$APP" ]; then
  say "fail：编译失败（详见 /tmp/deskpanel-resign-build.log）"
  notify "编译失败，App 可能 7 天后过期"; exit 1
fi

/usr/bin/xcrun devicectl device install app --device "$UDID" "$APP" >>"$LOG" 2>&1
/usr/bin/xcrun devicectl device process launch --device "$UDID" "$BUNDLE" >>"$LOG" 2>&1
touch "$STAMP"
say "完成：已安装并启动"
