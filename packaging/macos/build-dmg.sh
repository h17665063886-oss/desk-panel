#!/bin/bash
# AXIOM 桌搭监控台 · 构建 macOS 菜单栏 .app 并打包成可拖拽安装的 .dmg（仅 arm64）。
#
# 用法：
#   NODE_BIN=/path/to/arm64/node bash packaging/macos/build-dmg.sh
#
# 环境变量：
#   VERSION  版本号，默认 2.1.1（写入 CFBundleShortVersionString 与 DMG 文件名）
#   NODE_BIN 打包进 App 的 arm64 Node 可执行文件，默认 command -v node
#   OUT_DIR  产物目录，默认 <repo>/dist
#   ARCH     仅支持 arm64
#
# 只写 OUT_DIR 与 mktemp 创建的临时构建目录；不改动仓库其它文件、系统目录、LaunchAgent，也不启停服务。
# 注意：受限沙箱里 hdiutil create -srcfolder 可能因无法对 /dev/rdisk* 执行 newfs 而失败，
# 此时脚本自动回退到 hdiutil makehybrid -hfs +（临时挂载、清理 FinderInfo 扩展属性）+ hdiutil convert UDZO。
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
REPO_DIR="$(cd "$SCRIPT_DIR/../.." && pwd -P)"

VERSION="${VERSION:-2.1.1}"
ARCH="${ARCH:-arm64}"
OUT_DIR="${OUT_DIR:-$REPO_DIR/dist}"
NODE_BIN="${NODE_BIN:-$(command -v node || true)}"

APP_NAME="AXIOM 桌搭监控台.app"
EXEC_NAME="AXIOM DeskPanel"
VOL_NAME="AXIOM DeskPanel"

SWIFT_SRC="$REPO_DIR/macos/AxiomMenu.swift"
SWIFT_HOME_SRC="$REPO_DIR/macos/AxiomHomeView.swift"
INFO_SRC="$REPO_DIR/macos/Info.plist"
README_SRC="$REPO_DIR/macos/README.md"
ICON_SRC="$REPO_DIR/ios/DeskPanel/Assets.xcassets/AppIcon.appiconset/AppIcon.png"

fail() {
  echo "✗ $*" >&2
  exit 1
}

step() {
  echo "→ $*"
}

ok() {
  echo "✓ $*"
}

# ---------- 参数与输入校验 ----------

if [[ "$ARCH" != "arm64" ]]; then
  fail "仅支持 ARCH=arm64（当前：${ARCH}）。"
fi
if [[ ! "$VERSION" =~ ^[0-9A-Za-z._-]+$ ]]; then
  fail "VERSION 含非法字符：$VERSION"
fi

if [[ -z "$NODE_BIN" || ! -f "$NODE_BIN" || ! -x "$NODE_BIN" ]]; then
  fail "找不到 Node 可执行文件；请用 NODE_BIN=/path/to/arm64/node 指定 Node 22+（arm64）。"
fi
NODE_BIN="$(cd "$(dirname "$NODE_BIN")" && pwd -P)/$(basename "$NODE_BIN")"
if [[ ! -x "$NODE_BIN" ]]; then
  fail "NODE_BIN 不可执行：$NODE_BIN"
fi
NODE_ARCH="$("$NODE_BIN" -p 'process.arch' 2>/dev/null || true)"
if [[ "$NODE_ARCH" != "arm64" ]]; then
  fail "NODE_BIN 不是 arm64（process.arch=${NODE_ARCH:-unknown}）：$NODE_BIN"
fi
NODE_VERSION="$("$NODE_BIN" --version 2>/dev/null || echo unknown)"

[[ -f "$SWIFT_SRC" ]] || fail "缺少 $SWIFT_SRC"
[[ -f "$SWIFT_HOME_SRC" ]] || fail "缺少 $SWIFT_HOME_SRC"
[[ -f "$INFO_SRC" ]] || fail "缺少 $INFO_SRC"
[[ -f "$README_SRC" ]] || fail "缺少 $README_SRC"
[[ -f "$ICON_SRC" ]] || fail "缺少应用图标源 $ICON_SRC"
[[ -f "$REPO_DIR/server.mjs" ]] || fail "缺少 $REPO_DIR/server.mjs"
for dir in tools lyrics; do
  [[ -d "$REPO_DIR/$dir" ]] || fail "缺少目录 $REPO_DIR/$dir"
done

for tool in xcrun sips iconutil codesign ditto hdiutil plutil shasum rsync install stat awk; do
  command -v "$tool" >/dev/null 2>&1 || fail "缺少命令：$tool"
done
[[ -x /usr/libexec/PlistBuddy ]] || fail "缺少 /usr/libexec/PlistBuddy"
[[ -x /usr/bin/caffeinate ]] || fail "缺少 /usr/bin/caffeinate"

# ---------- 临时构建目录（trap 清理） ----------

BUILD_DIR="$(mktemp -d "${TMPDIR:-/tmp}/axiom-dmg-build.XXXXXX")"
MOUNT_POINT=""
cleanup() {
  if [[ -n "${MOUNT_POINT:-}" && -d "$MOUNT_POINT" ]]; then
    hdiutil detach "$MOUNT_POINT" >/dev/null 2>&1 || hdiutil detach "$MOUNT_POINT" -force >/dev/null 2>&1 || true
  fi
  if [[ -n "${BUILD_DIR:-}" && -d "$BUILD_DIR" ]]; then
    rm -rf "$BUILD_DIR"
  fi
}
trap cleanup EXIT

APP="$BUILD_DIR/$APP_NAME"
CONTENTS="$APP/Contents"
MACOS_DIR="$CONTENTS/MacOS"
RES_DIR="$CONTENTS/Resources"
SVC_DIR="$RES_DIR/service"

mkdir -p "$MACOS_DIR" "$RES_DIR" "$SVC_DIR/tools" "$SVC_DIR/lyrics" "$SVC_DIR/licenses"

echo "AXIOM 桌搭监控台 ${VERSION}（Node ${NODE_VERSION}，${ARCH}）"
echo "  仓库：$REPO_DIR"
echo "  临时构建目录：$BUILD_DIR"

# ---------- 1. 编译菜单栏主程序 ----------

step "编译 macos/AxiomHomeView.swift + macos/AxiomMenu.swift（arm64-apple-macos13.0）"
# 把 Clang/Swift 的模块缓存放进临时构建目录，避免受限环境下全局缓存不可写。
mkdir -p "$BUILD_DIR/ModuleCache"
export CLANG_MODULE_CACHE_PATH="$BUILD_DIR/ModuleCache"
xcrun --sdk macosx swiftc \
  -O -parse-as-library -target arm64-apple-macos13.0 \
  "$SWIFT_HOME_SRC" "$SWIFT_SRC" -o "$MACOS_DIR/$EXEC_NAME"

# ---------- 2. Info.plist（写入版本） ----------

step "写入 Info.plist（CFBundleShortVersionString=${VERSION}，CFBundleVersion=1）"
cp "$INFO_SRC" "$CONTENTS/Info.plist"
PLIST_BUDDY=/usr/libexec/PlistBuddy
"$PLIST_BUDDY" -c "Set :CFBundleShortVersionString $VERSION" "$CONTENTS/Info.plist"
"$PLIST_BUDDY" -c "Set :CFBundleVersion 1" "$CONTENTS/Info.plist"
plutil -lint "$CONTENTS/Info.plist" >/dev/null

# ---------- 3. AppIcon.icns ----------

step "从 AppIcon.png 生成 AppIcon.icns（16/32/128/256/512 及 @2x）"
ICONSET="$BUILD_DIR/AppIcon.iconset"
mkdir -p "$ICONSET"
make_icon() {
  local pixels="$1"
  local name="$2"
  sips -z "$pixels" "$pixels" "$ICON_SRC" --out "$ICONSET/$name" >/dev/null
}
make_icon 16   "icon_16x16.png"
make_icon 32   "icon_16x16@2x.png"
make_icon 32   "icon_32x32.png"
make_icon 64   "icon_32x32@2x.png"
make_icon 128  "icon_128x128.png"
make_icon 256  "icon_128x128@2x.png"
make_icon 256  "icon_256x256.png"
make_icon 512  "icon_256x256@2x.png"
make_icon 512  "icon_512x512.png"
make_icon 1024 "icon_512x512@2x.png"
iconutil -c icns "$ICONSET" -o "$RES_DIR/AppIcon.icns"

# ---------- 4. 内置服务 ----------

step "组装 Contents/Resources/service（node、server.mjs、tools、lyrics、licenses）"
install -m 755 "$NODE_BIN" "$SVC_DIR/node"
install -m 644 "$REPO_DIR/server.mjs" "$SVC_DIR/server.mjs"
rsync -a --exclude 'node_modules' --exclude '.DS_Store' "$REPO_DIR/tools/" "$SVC_DIR/tools/"
rsync -a --exclude '.DS_Store' "$REPO_DIR/lyrics/" "$SVC_DIR/lyrics/"
if [[ -f "$REPO_DIR/tools/mediaremote-adapter/LICENSE" ]]; then
  install -m 644 "$REPO_DIR/tools/mediaremote-adapter/LICENSE" "$SVC_DIR/licenses/MediaRemoteAdapter-LICENSE.txt"
fi
install -m 644 "$README_SRC" "$SVC_DIR/README.md"

cat > "$SVC_DIR/licenses/Node.js-NOTICE.txt" <<EOF
Node.js 运行时许可说明
======================

随本应用分发的 Node.js 版本：${NODE_VERSION}

Node.js 由 Node.js contributors 开发，以 MIT License 授权。
许可证全文：https://github.com/nodejs/node/blob/main/LICENSE

Node.js 二进制中还包含多个内置第三方组件（例如 V8、OpenSSL、zlib、ICU、npm 等），
它们各自遵循自己的许可证；完整清单与条款见上面的 Node.js LICENSE 链接。
同目录下的 Node.js-LICENSE.txt（如果存在）是随 Node.js 分发的 LICENSE 原始副本。
EOF

NODE_PREFIX="$(cd "$(dirname "$NODE_BIN")/.." 2>/dev/null && pwd -P || true)"
if [[ -n "$NODE_PREFIX" && -f "$NODE_PREFIX/LICENSE" ]]; then
  install -m 644 "$NODE_PREFIX/LICENSE" "$SVC_DIR/licenses/Node.js-LICENSE.txt"
fi

# ---------- 5. 权限、清理扩展属性、ad-hoc 签名与自检 ----------

step "设置权限并清理扩展属性"
chmod -R u+rwX,go+rX "$APP"
chmod 755 "$MACOS_DIR/$EXEC_NAME" "$SVC_DIR/node"
xattr -cr "$APP"

step "ad-hoc 签名"
codesign --force --deep --sign - "$APP"
codesign --verify --deep --strict --verbose=2 "$APP"

# ---------- 6. staging 与 DMG ----------

step "准备 DMG staging（App + /Applications 链接）"
STAGE="$BUILD_DIR/dmg-staging"
mkdir -p "$STAGE"
ditto "$APP" "$STAGE/$APP_NAME"
chmod 755 "$STAGE"
chmod -R u+rwX,go+rX "$STAGE"
# 先 chmod 再建符号链接，避免 chmod -R 跟随链接。
ln -s /Applications "$STAGE/Applications"
if [[ ! -L "$STAGE/Applications" ]]; then
  fail "无法创建 staging/Applications 符号链接。"
fi

mkdir -p "$OUT_DIR"
OUT_DIR="$(cd "$OUT_DIR" && pwd -P)"
DMG="$OUT_DIR/AXIOM-DeskPanel-macOS-${ARCH}-${VERSION}.dmg"

step "hdiutil create（UDZO）"
if hdiutil create \
  -volname "$VOL_NAME" \
  -srcfolder "$STAGE" \
  -ov \
  -format UDZO \
  "$DMG" 2> "$BUILD_DIR/hdiutil-create.err"; then
  :
else
  # 某些受限环境（seatbelt 沙箱）不允许 hdiutil 对新设备执行 newfs_apfs，会报
  # “Operation not permitted”。此时回退为同样由 hdiutil 生成、可挂载的 UDZO 镜像：
  # 先用 makehybrid 直接从 staging 造 HFS 镜像（不挂载），再 convert 成 UDZO。
  echo "⚠ hdiutil create 失败，回退到 hdiutil makehybrid + hdiutil convert -format UDZO" >&2
  if [[ -s "$BUILD_DIR/hdiutil-create.err" ]]; then
    sed 's/^/    /' "$BUILD_DIR/hdiutil-create.err" >&2 || true
  fi
  rm -f "$DMG"
  HYBRID_IMAGE="$BUILD_DIR/AXIOM-DeskPanel-staging.hfs.dmg"
  hdiutil makehybrid -hfs -hfs-volume-name "$VOL_NAME" -o "$HYBRID_IMAGE" "$STAGE"
  # makehybrid 生成的 HFS+ 卷会给每个文件附带 com.apple.FinderInfo，从 DMG 挂载后
  # 运行 codesign --verify --deep --strict 会报 “resource fork, Finder information,
  # or similar detritus not allowed”。把卷挂到可写的临时挂载点，清掉这些扩展属性
  # （不改变文件内容与签名），卸载后再压缩成 UDZO。
  MNT="$BUILD_DIR/mnt"
  mkdir -p "$MNT"
  hdiutil attach -nobrowse -readwrite -mountpoint "$MNT" "$HYBRID_IMAGE" >/dev/null
  MOUNT_POINT="$MNT"
  xattr -cr "$MNT"
  hdiutil detach "$MNT" >/dev/null
  MOUNT_POINT=""
  hdiutil convert "$HYBRID_IMAGE" -format UDZO -ov -o "$DMG"
fi

SIZE="$(stat -f '%z' "$DMG")"
SHA="$(shasum -a 256 "$DMG" | awk '{print $1}')"

echo ""
ok "DMG 已生成"
echo "  产物：$DMG"
echo "  大小：$SIZE 字节"
echo "  SHA-256：$SHA"
