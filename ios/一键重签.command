#!/bin/bash
# 双击运行：检查设备 → 打开 Xcode 工程，等你在 Xcode 里按 ⌘R
DIR="$(cd "$(dirname "$0")/.." && pwd)"
UDID="${UDID:-$(cat "$DIR/.udid" 2>/dev/null | tr -d '[:space:]')}"
if [ -z "$UDID" ]; then
  echo "✗ 未配置 iPhone UDID：把设备 UDID 写入项目根目录的 .udid（一行），或先 export UDID=<设备UDID>。"
  read -r -p "按回车关闭"; exit 1
fi
cd "$DIR" || exit 1
echo "→ 检查手机是否连接…"
if /usr/bin/xcrun devicectl list devices 2>/dev/null | grep -q "$UDID.*connected"; then
  echo "✓ iPhone 12 已连接"
else
  echo "✗ 没看到 iPhone 12，请插线后重试"; read -r -p "按回车关闭"; exit 1
fi
echo "→ 打开 Xcode 工程，稍后按 ⌘R 即可（会自动刷新证书并安装）"
open ios/DeskPanel.xcodeproj
echo
echo "步骤：1) Xcode 左上角选 iPhone 12   2) 按 ⌘R   3) 等手机弹出新图标"
read -r -p "完成后按回车关闭这个窗口"
