# AXIOM 桌搭监控台 · macOS 桌面应用（主窗口 + 菜单栏）

`AXIOM 桌搭监控台.app` 是 AXIOM 桌搭小屏项目的 Mac 桌面入口：启动后直接打开主窗口首页，展示本机实时状态（CPU / 内存 / 硬盘 / 电池、已登记 iPhone、局域网开关、自启动与工具入口），同时在菜单栏提供轻量控制（探测本机服务 `http://127.0.0.1:8787/healthz`、启停本机服务、管理自启动 LaunchAgent），并可选开启同一网络连接。仓库不再提供网页版控制台；它本身不采样、不监听端口，真正的服务仍然由仓库根目录的 `server.mjs`（Node）提供。

- 应用版本占位：`2.1.0`
- Bundle ID：`com.juzhi.deskpanel.mac`
- 最低系统：macOS 13.0（MenuBarExtra），仅 Apple Silicon（arm64）
- 形态：前台桌面 App（Dock 图标、Cmd+Tab 条目、Stage Manager 独立舞台与焦点）+ 菜单栏常驻 + 主窗口首页；关闭主窗口后菜单栏继续运行，菜单栏图标为 SF Symbol `bolt.horizontal.circle.fill`

## 目录结构

打包后的应用：

```
AXIOM 桌搭监控台.app/
├── Contents/
│   ├── Info.plist
│   ├── MacOS/AXIOM DeskPanel              # 桌面应用主程序（主窗口 + 菜单栏，SwiftUI，arm64）
│   └── Resources/
│       ├── AppIcon.icns                   # 由 iOS 应用图标 AppIcon.png 生成
│       └── service/                       # 应用内置服务副本（App 自管时使用）
│           ├── node                       # arm64 Node.js 运行时（构建时的 NODE_BIN）
│           ├── server.mjs
│           ├── tools/  lyrics/
│           ├── README.md                  # 本说明
│           └── licenses/Node.js-NOTICE.txt（以及可用时的 Node.js-LICENSE.txt）
```

源码：

- `macos/AxiomHomeView.swift` — 主窗口首页 SwiftUI 视图（实时状态、服务控制、同网连接与工具入口）
- `macos/AxiomMenu.swift` — SwiftUI `@main` + `MenuBarExtra`（`.menuBarExtraStyle(.menu)`）应用，并负责主窗口入口与菜单控制
- `macos/Info.plist` — 应用 Info.plist 源文件（打包时由 PlistBuddy 写入 `VERSION`）
- `packaging/macos/build-dmg.sh` — 生成可拖拽安装的 `.dmg`

## 菜单功能与行为

菜单头部每 2 秒探测一次 `GET http://127.0.0.1:8787/healthz`：

- 通过（HTTP 200）显示 **“服务运行中 · 8787”**；否则显示 **“服务未运行”**。
- 同时显示管理状态：**“由 LaunchAgent 管理”** / “由 App 管理（子进程）” / “由外部进程运行（不受本 App 控制）” / “未启动”。

### 主窗口首页

- 启动 App 即打开 `AXIOM 桌搭监控台` 主窗口（初始 1040×760，最小 900×620，自动记忆窗口位置）；同时作为普通前台 App 出现在 Dock、Cmd+Tab 和 Stage Manager 的独立舞台；关闭窗口不退出 App。
- 首页每 2 秒读取 `http://127.0.0.1:8787/api/stats`（已开启同一网络连接并设置令牌时自动附带令牌），展示 CPU / 内存 / 硬盘 / 电池、本机型号与系统、已登记 iPhone 信息。
- 首页的「刷新数据」按钮会立即请求一次 `/api/stats`；页面本身每 2 秒自动刷新。
- 首页右上角调色板按钮打开「设置」主题面板，可在 6 套预设与自定义 8 项颜色之间切换；选择立即生效并持久化到 `~/Library/Preferences`。主界面 Logo 方块与主要操作按钮使用当前主题主色纯色（不再使用渐变），Logo 颜色随主题切换。
- 首页提供本地服务状态与「刷新数据 / 启动 / 重启」、同一网络开关与地址/令牌复制、自启动开关、服务日志 / GitHub / 退出应用等入口。
- 菜单栏的 **“显示主页面”** 或点击 Dock 图标可重新打开主窗口；App 在后台被再次打开（Finder / Spotlight / Dock 重新打开事件）时也会显示主窗口。

### 启动 / 停止 / 重启

- **启动服务**：若 healthz 已正常，只提示“服务已在运行”；否则：
  1. 若 `~/Library/LaunchAgents/com.juzhi.deskpanel.server.plist` 或 `/Library/LaunchAgents/com.juzhi.deskpanel.server.plist` 存在 → 执行 `launchctl kickstart -k gui/<uid>/com.juzhi.deskpanel.server`，服务由系统 LaunchAgent 管理。
  2. 都不存在 → 由 App 启动内置子进程：`Contents/Resources/service/node Contents/Resources/service/server.mjs`，工作目录为 `service/`，环境变量 `PANEL_PORT=8787`、`HOME=<用户主目录>`、`PATH=/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin`、`AUTO_REBOOT=0`、`INTERVAL=1000`（若已开启“允许同一网络连接”，另加 `PANEL_BIND=0.0.0.0` 与 `PANEL_TOKEN=<令牌>`），stdout / stderr 分别追加到 `/tmp/deskpanel-app-server.log`、`/tmp/deskpanel-app-server.err.log`。
- **停止服务**：**仅当当前进程是 App 自己启动的子进程时可用**（先 `terminate()`，3 秒内未退出再 `SIGKILL`）。由 LaunchAgent 管理、或由其它进程提供时，该菜单项禁用并在菜单里说明原因——App 从不 kill 外部进程。
- **重启服务**：LaunchAgent 管理 → `launchctl kickstart -k`；App 自管 → 终止自管子进程并等它退出后重新拉起；两者都没有 → 提示先“启动服务”。外部未知进程运行中时不会强行重启，会给出说明。
- **打开服务日志**：优先打开 `/tmp/deskpanel-server.log`（LaunchAgent / 既有安装的日志）；它不存在时打开 `/tmp/deskpanel-app-server.log`。日志不存在时在菜单里给出提示。

### 自启动区（LaunchAgent）

检测顺序：`~/Library/LaunchAgents/com.juzhi.deskpanel.server.plist`（用户级）→ `/Library/LaunchAgents/com.juzhi.deskpanel.server.plist`（系统级）。

- **任一存在** → 显示“自启动已启用”。
  - 如果 plist 内容不引用本 App 的 bundle 路径（`Bundle.main.bundlePath` 或 `/Applications/AXIOM 桌搭监控台.app`），额外显示 **“由其它安装管理（不会覆盖）”**，并且“移除自启动”按钮禁用。App 不会改写、覆盖或删除这类 plist（例如本机用户手工创建的、指向工作区源码目录的 LaunchAgent，或旧 `.pkg` 安装写入的 `/Applications/AXIOM DeskPanel/...`）。
  - 只有所有已存在的 plist 都引用本 App 路径时，才允许“移除自启动”：`launchctl bootout gui/<uid>/com.juzhi.deskpanel.server` 后删除 plist。系统级 plist 通常需要管理员权限，普通权限删除失败时在菜单里反馈。
- **都不存在** → 显示“启用自启动”按钮（从只读 DMG 挂载卷直接运行时会被拒绝并提示先拖入“应用程序”）。
  - 写入 `~/Library/LaunchAgents/com.juzhi.deskpanel.server.plist`：`ProgramArguments = [/usr/bin/caffeinate, -s, <bundle>/Contents/Resources/service/node, <bundle>/Contents/Resources/service/server.mjs]`，`EnvironmentVariables` 含 `AUTO_REBOOT=0`、`INTERVAL=1000`、`PANEL_PORT=8787`、`PATH`、`HOME`（若已开启“允许同一网络连接”，另加 `PANEL_BIND=0.0.0.0` 与 `PANEL_TOKEN=<令牌>`），`WorkingDirectory = <bundle>/Contents/Resources/service`，`RunAtLoad=true`、`KeepAlive=true`，`StandardOutPath=/tmp/deskpanel-server.log`、`StandardErrorPath=/tmp/deskpanel-server.err.log`。
  - 然后依次 `launchctl bootstrap gui/<uid> <plist>`、`launchctl enable gui/<uid>/com.juzhi.deskpanel.server`、`launchctl kickstart -k gui/<uid>/com.juzhi.deskpanel.server`。
  - 如果此前的服务是 App 自己拉起的子进程，会先 `terminate()` 并等它退出（最多约 3 秒），再交给 LaunchAgent 接管，避免 8787 端口冲突。
  - 任何 `launchctl` 错误都会在菜单顶部以简短文字反馈（`提示：…`）。

### 同一网络连接（iPhone 直连，默认关闭）

- 菜单里的开关 **“允许同一网络连接（iPhone 直连）”** 默认关闭：关闭时服务只监听 `127.0.0.1`，局域网内其它设备无法连接。
- 打开开关时自动生成 16 位十六进制访问令牌并保存（UserDefaults），菜单里显示“复制访问令牌”和手机要填的 Mac 地址（如 `192.168.1.10:8787`）。
- **App 自管服务**（或尚未启动服务时）：立即按新环境变量（`PANEL_BIND=0.0.0.0`、`PANEL_TOKEN=<令牌>`）重启/启动服务，无需手动操作。
- **LaunchAgent 管理的服务**（含旧 `.pkg` 或手工创建的 plist）：本 App 不会改写现有启动项，只在菜单提示需要在 plist 的 `EnvironmentVariables` 里加入 `PANEL_BIND=0.0.0.0` 与 `PANEL_TOKEN=<令牌>`，然后执行 `launchctl kickstart -k gui/$(id -u)/com.juzhi.deskpanel.server`。
- 开启后，在同一 Wi-Fi 下给 iPhone App 的「设置」填 Mac IP（端口固定 8787）和上面的令牌，并把连接方式切到“同一网络”。令牌同时保护 API 和 `/cmd`；`/healthz` 仍无需令牌用于状态探测。

### 关于区与退出

- 显示“版本 x.y.z”，读取自应用 `Info.plist` 的 `CFBundleShortVersionString`。
- “打开 GitHub 仓库”用默认浏览器打开 <https://github.com/h17665063886-oss/desk-panel>。
- “服务地址”是纯信息展示：`http://127.0.0.1:8787` 仅用于 iPhone 同一网络模式连接本机 API；默认只监听本机回环地址，iPhone 也可经数据线连接。仓库不再提供浏览器版控制台。
- “退出 AXIOM 桌搭监控台”或 Cmd+Q：若存在 App 自管子进程，先 `terminate()` 并等待退出（最多约 3 秒，再兜底 `SIGKILL`）后退出；LaunchAgent 管理的服务不受影响。
- 单实例保护：启动完成时用 `NSRunningApplication` 查找同 bundle id 的其它运行实例，存在则本实例安静退出。

> 注意：App 自管的 node 子进程只受本 App 生命周期管理。App 被“强制退出”（SIGKILL）或崩溃时，该子进程可能遗留并继续占用 8787；再次打开 App 后它会被视为“外部进程”，停止按钮不可用（符合“不杀外部进程”的原则），可在“活动监视器”里手动结束，或改用“启用自启动”并重启。正常的“退出”不会遗留子进程。

## `--selftest`（只读自检）

```bash
"/Applications/AXIOM 桌搭监控台.app/Contents/MacOS/AXIOM DeskPanel" --selftest
```

- 不显示任何 UI（在 `App.init` 中先于 SwiftUI 场景创建执行），向 stdout 打印一行 JSON 后 `exit(0)`。
- **只读**：不写 plist、不调用 launchctl 启停、不拉起子进程、不访问网络除了一次 healthz GET。
- UI 模式下不会输出这些内容。

输出字段（按字母序）：

| 字段 | 说明 |
| --- | --- |
| `app_version` | `CFBundleShortVersionString`（当前占位 `2.1.0`） |
| `bundle_path` | `Bundle.main.bundlePath` |
| `bundle_executable` | 主可执行文件绝对路径 |
| `uid` | 当前用户 uid |
| `healthz` | `true` / `false`（`GET /healthz` 是否返回 HTTP 200，超时约 1.5 秒） |
| `server_agent_plist` | 主 LaunchAgent 路径：已存在的用户级 plist 优先，其次系统级；都不存在时为用户级默认路径 |
| `server_agent_present` | 任一用户级/系统级 plist 是否存在 |
| `server_agent_owner` | `"app"`（已存在且全部引用本 App）/ `"external"`（存在但不引用本 App）/ `"none"`（不存在） |
| `node_path` | 内置 node 路径 `<bundle>/Contents/Resources/service/node` |
| `node_version` | 执行内置 `node --version` 的结果（如 `v24.21.0`；失败为 `unavailable`） |

## 构建 DMG

要求：macOS + Xcode 命令行工具（`xcrun swiftc`、`sips`、`iconutil`、`codesign`、`hdiutil`、`PlistBuddy`），以及一个 **arm64** 的 Node.js 可执行文件（建议 Node 22+）。

```bash
cd <repo>
NODE_BIN=/path/to/arm64/node OUT_DIR=/tmp/axiom-dmg-test bash packaging/macos/build-dmg.sh
```

环境变量：

| 变量 | 默认值 | 说明 |
| --- | --- | --- |
| `VERSION` | `2.1.0` | 写入 `CFBundleShortVersionString` 与 DMG 文件名 |
| `NODE_BIN` | `command -v node` | 必须是 arm64；脚本校验 `process.arch` |
| `OUT_DIR` | `<repo>/dist` | DMG 输出目录（不存在会创建） |
| `ARCH` | `arm64` | 目前只支持 arm64（其它值会直接报错） |

脚本流程（`set -euo pipefail`，自行定位仓库根目录，`mktemp -d` + `trap` 清理临时构建目录，可重复运行）：

1. 校验 `NODE_BIN` 可执行且 `process.arch == arm64`，校验 `macos/AxiomHomeView.swift`、`macos/AxiomMenu.swift`、`macos/Info.plist`、iOS AppIcon 源图、`server.mjs`、`tools/`、`lyrics/` 存在。
2. 用 `xcrun --sdk macosx swiftc -O -parse-as-library -target arm64-apple-macos13.0 macos/AxiomHomeView.swift macos/AxiomMenu.swift` 编译 `Contents/MacOS/AXIOM DeskPanel`。
3. 基于 `macos/Info.plist` 用 `PlistBuddy` 写 `CFBundleShortVersionString`（`VERSION`）与 `CFBundleVersion=1`，`plutil -lint` 校验。
4. 从 1024×1024 的 `ios/DeskPanel/Assets.xcassets/AppIcon.appiconset/AppIcon.png` 用 `sips` 生成 16/32/128/256/512 及 @2x 的 `AppIcon.iconset`，`iconutil -c icns` 得到 `Contents/Resources/AppIcon.icns`。
5. 组装 `Contents/Resources/service/`：`node`（复制 `NODE_BIN`）、`server.mjs`、整个 `tools/`（跳过 `node_modules`）、`lyrics/`、本说明 `README.md`、`licenses/Node.js-NOTICE.txt`（写明 Node 版本、MIT、第三方组件说明与上游 LICENSE 链接；若 Node 发行目录带 `LICENSE` 则另存 `Node.js-LICENSE.txt`）。
6. `chmod -R u+rwX,go+rX` 整个 app，确保主程序与 `node` 为 `+x`；`xattr -cr`；`codesign --force --deep --sign -` ad-hoc 签名；`codesign --verify --deep --strict` 自检。
7. `ditto` 复制 app 到 staging，`ln -s /Applications staging/Applications`，`hdiutil create -volname "AXIOM DeskPanel" -srcfolder staging -ov -format UDZO "$OUT_DIR/AXIOM-DeskPanel-macOS-arm64-$VERSION.dmg"`。
   - 在某些受限沙箱（seatbelt 禁止 `hdiutil` 对新建设备执行 `newfs_apfs`，报 `Operation not permitted`）里，`hdiutil create -srcfolder` 会失败。脚本检测到失败后**自动回退**：`hdiutil makehybrid -hfs -hfs-volume-name "AXIOM DeskPanel"` 从 staging 生成 HFS 卷 → 挂到临时目录内的可写挂载点并用 `xattr -cr` 清掉 makehybrid 附带的 `com.apple.FinderInfo`（否则从卷上运行 `codesign --verify --deep --strict` 会报 detritus）→ `hdiutil detach` → `hdiutil convert -format UDZO` 压缩为最终 DMG。正常桌面环境不会走回退路径；两条路径产出的都是卷名为 `AXIOM DeskPanel`、包含 .app 与 Applications 链接的 UDZO 镜像。
8. 末尾打印 DMG 路径、字节数与 `shasum -a 256`。

> 本脚本只写 `OUT_DIR`（默认 `dist/`）与临时构建目录，不会写仓库其它位置、不会碰 `/Applications` 或任何 LaunchAgent，也不会启停服务。

## 安装与 Gatekeeper

1. 双击打开 `AXIOM-DeskPanel-macOS-arm64-2.1.0.dmg`，把 **AXIOM 桌搭监控台.app** 拖到 **Applications**。
2. 本应用是 **ad-hoc 签名、未做 Apple Developer ID 签名与公证**。首次打开若被 Gatekeeper 拦住：
   - 在“应用程序”里右键点 App → **打开** → 再点“打开”；或
   - 终端执行：

     ```bash
     xattr -dr com.apple.quarantine "/Applications/AXIOM 桌搭监控台.app"
     ```

3. 启动后直接打开主窗口首页，同时以普通前台 App 出现在 Dock 与 Cmd+Tab，图标也出现在菜单栏。

> 若把 App 放到 `/Applications` 以外、之后再移动它：之前写入的 LaunchAgent 仍引用旧路径，会被判定为“由其它安装管理（不会覆盖）”。此时请手工 `launchctl bootout gui/$(id -u)/com.juzhi.deskpanel.server` 并删除 `~/Library/LaunchAgents/com.juzhi.deskpanel.server.plist`，再从新位置重新“启用自启动”。

## 已知限制

- ad-hoc 签名、不经 Apple 公证；需要右键打开或移除 quarantine 属性。
- 同一网络连接默认关闭；开启后请保持访问令牌开启（本 App 自动生成），不要把 8787 端口暴露到公网。
- 与既有 `.pkg` 安装 / 手工 LaunchAgent 共存时，本 App **不会覆盖**对方：只有状态展示与 `launchctl kickstart -k` 启停、重启；不能停止对方管理的服务，也不能“移除自启动”。
- `/Library/LaunchAgents` 下的系统级 plist 只读检测；移除它需要管理员权限，App 不主动提权。
- App 自管子进程在 App 被强杀或崩溃后可能遗留（见上文说明）。
- 没有登录时启动、自动更新或通知中心提醒；这些不在本版本范围内。
- 版本号为占位 `2.1.0`。
