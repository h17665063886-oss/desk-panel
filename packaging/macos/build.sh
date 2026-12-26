#!/bin/bash
# 构建 macOS arm64 安装包：自带 arm64 Node 运行时、服务端、iOS 重签提醒和 LaunchAgent。
# 用法：NODE_BIN=/path/to/arm64/node bash packaging/macos/build.sh
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
VERSION="${VERSION:-2.1.1}"
ARCH="arm64"
OUT_DIR="${OUT_DIR:-$ROOT/dist}"
NODE_BIN="${NODE_BIN:-$(command -v node || true)}"
APP_DEST="/Applications/AXIOM DeskPanel"
PKG_NAME="AXIOM-DeskPanel-macOS-${ARCH}-${VERSION}.pkg"

if [ -z "$NODE_BIN" ] || [ ! -x "$NODE_BIN" ]; then
  echo "✗ 找不到 Node 可执行文件；请用 NODE_BIN=/path/to/node 指定 Node 22+（arm64）。" >&2
  exit 1
fi
if ! /usr/bin/file "$NODE_BIN" | /usr/bin/grep -q 'arm64'; then
  echo "✗ $NODE_BIN 不是 arm64 可执行文件。" >&2
  exit 1
fi
NODE_VERSION="$("$NODE_BIN" --version)"

WORK="$(mktemp -d "${TMPDIR:-/tmp}/axiom-macos-pkg.XXXXXX")"
trap 'rm -rf "$WORK"' EXIT
APP_STAGE="$WORK/root$APP_DEST"
SCRIPTS_STAGE="$WORK/scripts"
mkdir -p "$APP_STAGE/tools" "$APP_STAGE/lyrics" "$APP_STAGE/licenses" "$SCRIPTS_STAGE" "$OUT_DIR"

install -m 755 "$NODE_BIN" "$APP_STAGE/node"
install -m 644 "$ROOT/server.mjs" "$APP_STAGE/server.mjs"
for file in usb-sync.mjs usbmux.mjs; do
  install -m 644 "$ROOT/tools/$file" "$APP_STAGE/tools/$file"
done
for bin in nowplaying brightness procinfo; do
  install -m 755 "$ROOT/tools/$bin" "$APP_STAGE/tools/$bin"
done
if [ -x "$ROOT/tools/mediactl" ]; then
  install -m 755 "$ROOT/tools/mediactl" "$APP_STAGE/tools/mediactl"
fi
if [ -d "$ROOT/tools/mediaremote-adapter" ]; then
  /usr/bin/ditto "$ROOT/tools/mediaremote-adapter" "$APP_STAGE/tools/mediaremote-adapter"
  if [ -f "$ROOT/tools/mediaremote-adapter/LICENSE" ]; then
    install -m 644 "$ROOT/tools/mediaremote-adapter/LICENSE" "$APP_STAGE/licenses/MediaRemoteAdapter-LICENSE.txt"
  fi
fi
install -m 755 "$ROOT/tools/resign-reminder.sh" "$APP_STAGE/tools/resign-reminder.sh"
/usr/bin/ditto "$ROOT/lyrics" "$APP_STAGE/lyrics"
install -m 644 "$ROOT/README.md" "$APP_STAGE/README.md"

# Node.js 以 MIT 许可再分发；运行时目录带 LICENSE 时一并放进安装包。
NODE_PREFIX="$(cd "$(dirname "$NODE_BIN")/.." 2>/dev/null && pwd -P || true)"
if [ -f "$NODE_PREFIX/LICENSE" ]; then
  install -m 644 "$NODE_PREFIX/LICENSE" "$APP_STAGE/licenses/Node.js-LICENSE.txt"
fi

# 源文件在仓库里可能是 600（ditto 会保留）；安装到 /Applications 后由普通用户运行，必须全局可读。
/bin/chmod -R u+rwX,go+rX "$WORK/root"

install -m 755 "$ROOT/packaging/macos/postinstall" "$SCRIPTS_STAGE/postinstall"

echo "→ 打包 AXIOM DeskPanel ${VERSION}（Node ${NODE_VERSION}，${ARCH}）"
/usr/bin/pkgbuild \
  --root "$WORK/root" \
  --scripts "$SCRIPTS_STAGE" \
  --identifier "com.juzhi.deskpanel.installer" \
  --version "$VERSION" \
  --install-location "/" \
  --ownership recommended \
  "$OUT_DIR/$PKG_NAME"

echo "✓ $OUT_DIR/$PKG_NAME"
