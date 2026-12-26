# AXIOM 桌搭监控台

把一台旧 iPhone 变成桌面上的「时钟 + Mac 监控台 + 音乐/系统控制面板」。数据默认走数据线；也可以在同一 Wi-Fi 下直连 Mac。

iPhone 端是原生 SwiftUI App；Mac 端包含本地服务、数据线同步桥，以及一个可独立运行的桌面 App（主窗口 + 菜单栏）。仓库不再提供网页版控制台。

| 数据看板 | 系统控制 | 播放页 |
| --- | --- | --- |
| ![数据看板](preview/landscape.png) | ![系统控制](preview/control-landscape.png) | ![播放页](preview/play-landscape.png) |

## 功能亮点

- **数据看板**：大号时钟、Mac 型号、CPU 曲线、内存、硬盘、网络速率、电池、芯片与系统；六张液态玻璃数据卡展示实时状态，系统控制页四枚噪点圆环同步展示 CPU、内存、网络、电量。
- **数据卡详情**：六张数据卡均可点按进入详情页，查看当前值与基本信息、占用该数据项的程序列表，以及可选“过去 1 分钟 / 5 分钟 / 1 小时 / 24 小时”的使用量波形，终点始终为当前时间并记住上次选择。历史数据只保存在 iPhone 本地：24 小时分钟桶（`metrics-history.zlib`）加最近 15 分钟 5 秒粒度缓存（`metrics-recent.zlib`），均使用 UInt16 量化 + zlib 压缩，固定容量、旧数据自动滚出，长期运行不会无限增长。
- **横屏显示**：iPhone 端固定为横屏（支持左右横屏旋转），不会进入竖屏模式。
- **全局翻页与侧边导航**：数据看板、播放页与系统控制三页支持在屏幕任意位置上下滑动切换，使用分页吸附与控制中心式缩放、淡入淡出过渡；右侧固定玻璃导航栏（看板 / 播放 / 控制）可点按直达任意页，翻页时导航栏保持固定。
- **播放页**：当前曲目、艺人、封面、进度与播放控制；读取 macOS 系统 Now Playing 信息，兼容会向系统上报媒体信息的任意播放器；Apple Music 可同步完整播放列表，其它播放器显示本次会话已播放过的曲目记录。不显示歌词。
- **系统控制**：真实调节 Mac 的音量、屏幕亮度和静音；数据线直连时控制往返约十余毫秒（偶发几十毫秒），Mac 端变化约百毫秒内同步回手机；同一网络模式约 2 秒内同步；支持最多 12 个常用应用快捷启动（横屏 6×2、竖屏 3 列）。
- **连接方式**：默认走数据线 TCP 直连（usbmuxd → App 内 127.0.0.1:8788），直连不可用时自动回退到 Documents JSON 文件通道；断开超过约 12 秒自动显示「未连接」；也可切换「同一网络」HTTP 直连。
- **独立桌面 App**：启动即打开实时概览窗口，同时保留菜单栏入口；作为普通前台 App 出现在 Dock、Cmd+Tab 与前台调度（Stage Manager）中，拥有自己的舞台与焦点。
- **配色主题**：iPhone 设置页与 Mac 主界面右上角的调色板入口都内置 6 套深色预设（月夜 Catppuccin Mocha、北境 Nord、绯雾 Rosé Pine、森屿 Everforest、暖阳 Gruvbox、夜航 Tokyo Night），并支持自定义背景、卡片、文字、主色、副色、成功、警告、危险 8 项颜色；选择立即生效，重启后保留。主界面 Logo 与主要操作按钮使用当前主题主色纯色，跟随主题切换。
- **本地优先**：默认只监听 `127.0.0.1:8787`；不连接云端服务。开启同一网络访问后，除 `/healthz` 外全部接口都需要访问令牌。

## 安装包（已在仓库代码中）

安装包已放在本仓库的 [`dist/`](dist/) 目录，也可以从 [GitHub Release v2.1.1](https://github.com/h17665063886-oss/desk-panel/releases/tag/v2.1.1) 下载：

| 平台 | 文件 | 大小 | 说明 |
| --- | --- | --- | --- |
| macOS（Apple Silicon） | [`AXIOM-DeskPanel-macOS-arm64-2.1.1.pkg`](dist/AXIOM-DeskPanel-macOS-arm64-2.1.1.pkg) | 约 38 MB | 自带 Node v24.21.0，安装 Mac 服务、同步桥、LaunchAgent 与重签提醒 |
| macOS（Apple Silicon） | [`AXIOM-DeskPanel-macOS-arm64-2.1.1.dmg`](dist/AXIOM-DeskPanel-macOS-arm64-2.1.1.dmg) | 约 42 MB | 桌面 App（主窗口 + 菜单栏，内含服务副本），拖入 Applications 安装 |
| iPhone（iOS 17+） | [`AXIOM-DeskPanel-iOS-2.1.1-unsigned.ipa`](dist/AXIOM-DeskPanel-iOS-2.1.1-unsigned.ipa) | 约 1.1 MB | **未签名** Release 包，不含证书、描述文件或设备 UDID |

三个安装包的 SHA-256 校验值见 [`dist/SHA256SUMS.txt`](dist/SHA256SUMS.txt)：

```bash
cd dist
shasum -a 256 -c SHA256SUMS.txt
```

> macOS 安装包为 ad-hoc 签名，未做 Developer ID 签名与公证；iPhone IPA 未签名，需要用自己的 Apple ID 重签。

## 快速开始

### 1. 准备 iPhone 与 Mac

- Apple Silicon Mac，建议 macOS 13 或更新版本。
- iPhone 需 iOS 17 或更新版本。
- 数据线模式需要通过 Xcode 的 `xcrun devicectl` 通信；请先安装 Xcode（仅安装 Command Line Tools 不够）。
- 封面模糊、内嵌封面抽取使用 `ffmpeg`，属于可选依赖；缺少时只影响相关封面效果。

### 2. 安装 Mac 端

两选一即可；`.pkg` 与 `.dmg` 共用 8787 端口和同一组 LaunchAgent，不要同时启动两套服务。

**方式 A：`.pkg`（只装服务）**

```bash
sudo installer -pkg AXIOM-DeskPanel-macOS-arm64-2.1.1.pkg -target /
```

文件安装到 `/Applications/AXIOM DeskPanel/`，并写入用户级 LaunchAgent：`com.juzhi.deskpanel.server` 与 `com.juzhi.deskpanel.resign`。服务随登录启动并监听 `127.0.0.1:8787`，仅供 iPhone 数据线同步与同一网络直连使用。

若系统提示未验证开发者，请右键 pkg →「打开」，或在「系统设置 → 隐私与安全性」中允许打开。

**方式 B：`.dmg`（桌面 App，推荐）**

1. 打开 DMG，把 **AXIOM 桌搭监控台.app** 拖进 **Applications**。
2. 首次打开若被 Gatekeeper 拦截：右键 App →「打开」→ 再点「打开」，或执行：

   ```bash
   xattr -dr com.apple.quarantine "/Applications/AXIOM 桌搭监控台.app"
   ```

3. 启动后出现主窗口首页，同时出现在 Dock、Cmd+Tab 与菜单栏。关闭窗口不会退出 App；点击菜单栏的「显示主页面」或 Dock 图标可重新打开。
4. 若已有手工或旧 `.pkg` 写入的 LaunchAgent，App 会识别为外部管理，不会覆盖，只能通过 `launchctl kickstart` 启停；没有既有服务时，可用 App 的「开机自启动」写入指向 App 内部服务的 LaunchAgent。

两种方式安装完成后，都要配置当前 iPhone 的 UDID（UDID 不会提交到仓库）：

```bash
mkdir -p "$HOME/Library/Application Support/deskpanel"
printf '%s\n' '<改成你的 iPhone UDID>' > "$HOME/Library/Application Support/deskpanel/.udid"
launchctl kickstart -k gui/$(id -u)/com.juzhi.deskpanel.server
```

`xcrun devicectl list devices` 可以查看已连接设备的 UDID。直接用源码运行时，读取的是项目根目录的 `.udid`；也可以用 `UDID=...` 环境变量覆盖。

### 3. 安装 iPhone 端

`AXIOM-DeskPanel-iOS-2.1.1-unsigned.ipa` 不能直接安装，需要用自己的 Apple ID 重签：

- 用 Xcode 打开 `ios/DeskPanel.xcodeproj`，选择自己的 Team，连接 iPhone 后按 ⌘R；或
- 用 Sideloadly / AltStore 等工具导入 IPA，并登录自己的 Apple ID 签名安装。

安装后若提示「未受信任的开发者」，到 iPhone「设置 → 通用 → VPN 与设备管理」中信任对应证书。

免费 Personal Team 的签名通常 7 天过期，到期后需要重新签名安装；`.pkg` 自带的重签提醒 LaunchAgent 会在每天 12:00 检查并提醒。也可以双击 `ios/一键重签.command`，在 Xcode 中按 ⌘R 重装。

### 4. 开始使用

1. 用数据线连接 iPhone 与 Mac，解锁 iPhone。
2. 打开 iPhone 上的 **AXIOM**。
3. 左上角状态胶囊显示绿色圆点 +「数据线」即表示数据通道正常；断开时变为红色「未连接」。
4. 点击旁边的齿轮按钮打开「设置」，可切换配色主题或逐项自定义颜色，也可查看本机型号、系统与切换连接方式。点击颜色圆点打开系统调色盘；修改即时保存并生效，「载入预设」可把某套预设复制到自定义后微调。

## 连接方式

### 数据线（默认）

- iPhone App 内置只监听 `127.0.0.1:8788` 的 TCP 服务；Mac 通过 `tools/usbmux.mjs` 连接手机端口（无需 WiFi，数据线不用开网络共享）。
- `tools/usb-sync.mjs` 用行分隔 JSON 直接互推状态与控制指令：控制命令经 `POST /cmd`（带 `wait:1`）等待执行完毕后立即回推最新 `ctl`，Mac 上的控制助手 `tools/mediactl` 常驻执行 CoreAudio 音量/静音与 DisplayServices 亮度，单次控制往返约 12–40ms（偶发约 50ms）。
- 手机每 0.5 秒读取一次 `Documents/` 中的 JSON 仍作为自动回退：`tools/usb-sync.mjs` 通过 `devicectl copy` 读写文件，并把手机写入的 `cmd.json` 转为 Mac 控制指令。
- 如果超过约 12 秒收不到 Mac 新数据，手机自动切为「未连接」。

### 同一网络（可选，默认关闭）

1. 在 Mac 桌面 App 菜单中打开「允许同一网络连接（iPhone 直连）」，App 会生成访问令牌并重启服务。
2. 在 iPhone「设置」中选择「同一网络」，填写 Mac 的局域网 IP 与访问令牌，保存并应用。
3. 若 Mac 端由既有 LaunchAgent 管理，需要手动在该 plist 的 `EnvironmentVariables` 中添加：

   ```xml
   <key>PANEL_BIND</key><string>0.0.0.0</string>
   <key>PANEL_TOKEN</key><string>你的访问令牌</string>
   ```

   然后执行 `launchctl kickstart -k gui/$(id -u)/com.juzhi.deskpanel.server`。

同一网络模式下，iPhone 使用 URLSession 轮询 `/api/*` 并直接 `POST /cmd`，不会同时写 `cmd.json`。Mac 端默认只监听 `127.0.0.1:8787`；设置 `PANEL_TOKEN` 后，除 `/healthz` 外，API 与 `/cmd` 都需要带 `?token=<令牌>` 或请求头 `x-axiom-token: <令牌>`。不要把这个端口暴露到公网。

## 数据流

```
数据线模式（默认）
usb-sync ──usbmuxd TCP 127.0.0.1:8788──▶ iPhone SwiftUI 界面（stats / ctl / media / 列表 / 封面）
usb-sync ◀──同一连接上的行分隔 JSON──── iPhone 控制指令（ctl / app / media / 切歌）
回退通道：Mac 服务 /api/* ──devicectl copy──▶ Documents/*.json ──▶ SwiftUI
         Mac 服务 /cmd ◀──读取 cmd.json──── Documents/cmd.json ◀── iPhone 用户操作

同一网络模式（可选）
iPhone URLSession ── HTTP GET /api/*, POST /cmd ──▶ Mac 服务（PANEL_BIND / PANEL_TOKEN）
```

iPhone 端主要文件：`state.json`（监控/媒体）、`controls.json`（音量/亮度/静音）、`playlist.json`、`covers.json`、`apps.json`、`icons.json`、`device.json`（USB 模式上报手机型号）；USB 模式的控制指令写入 `cmd.json`。
这些 Documents JSON 同时是直连失败时的回退通道，不是直连模式下的主链路。

Mac 服务会回读系统的真实音量、亮度和静音状态，并至少每 2 秒把控件状态推送一次；同步过来的状态只更新手机界面，不会被当成用户操作再发回 Mac。

## 目录结构

```
.
├── README.md
├── server.mjs                  # 零依赖 Mac 采样服务（默认 127.0.0.1:8787）
├── tools/
│   ├── usb-sync.mjs            # 数据线同步桥（被 server.mjs 加载）
│   ├── usbmux.mjs
│   ├── mediactl                # 常驻原生控制助手（CoreAudio 音量/静音 + DisplayServices 亮度）
│   ├── mediactl.swift
│   ├── brightness              # Mac 屏幕亮度读写工具（含 .swift 源码）
│   ├── procinfo                # 活动监视器同源进程实时数据（libproc / proc_pid_rusage，含 .c 源码）
│   ├── nowplaying              # 旧版 MediaRemote 读取工具（含 .swift 源码，兼容回退）
│   └── mediaremote-adapter/    # 通用 MediaRemote 适配器（perl + framework）
├── ios/                        # SwiftUI iPhone App 工程、安装/重签脚本
├── macos/                      # 桌面 App 源码、Info.plist 与说明
├── packaging/                  # pkg / DMG / IPA 打包脚本
├── dist/                       # 已构建安装包与 SHA256SUMS.txt
├── preview/                    # 界面预览截图
├── lyrics/                     # 自定义 LRC 歌词
└── archive/                    # 历史文件
```

## 从源码构建

需要 Node.js、Xcode（含 SDK）与 macOS 打包工具。安装包内置的 Node 运行时版本为 v24.21.0。

```bash
# 语法检查
node --check server.mjs
node --check tools/usb-sync.mjs

# 构建 macOS pkg（第一行 NODE_BIN 换成你的 arm64 Node 路径）
NODE_BIN=/path/to/arm64/node bash packaging/macos/build.sh

# 构建 macOS 桌面 App 的 DMG
NODE_BIN=/path/to/arm64/node bash packaging/macos/build-dmg.sh

# 构建未签名 iOS IPA
bash packaging/ios/build-ipa.sh

# 生成校验值
(cd dist && shasum -a 256 AXIOM-DeskPanel-macOS-arm64-2.1.1.pkg \
  AXIOM-DeskPanel-macOS-arm64-2.1.1.dmg \
  AXIOM-DeskPanel-iOS-2.1.1-unsigned.ipa > SHA256SUMS.txt)
```

直接运行 Mac 服务：

```bash
node server.mjs
# 跳过真实数据线同步（只做本地调试）
PANEL_NO_SYNC=1 node server.mjs
# 开放同一网络访问时务必同时设置令牌
PANEL_BIND=0.0.0.0 PANEL_TOKEN='换成随机令牌' node server.mjs
```

桌面 App 还支持自检：

```bash
"/Applications/AXIOM 桌搭监控台.app/Contents/MacOS/AXIOM DeskPanel" --selftest
```

更详细的桌面 App 行为与构建说明见 [`macos/README.md`](macos/README.md)。

## 日常使用与排查

```bash
# 查看服务状态
launchctl list | grep deskpanel
curl http://127.0.0.1:8787/healthz

# 重启服务（采样与同步桥一起重启）
launchctl kickstart -k gui/$(id -u)/com.juzhi.deskpanel.server

# 查看运行日志
tail -f /tmp/deskpanel-server.log
```

- **手机显示「未连接」**：先确认数据线插稳、iPhone 已解锁；执行 `xcrun devicectl list devices` 检查设备是否 `connected`。同一网络模式则检查 Mac IP、令牌和 Mac 服务是否运行。
- **Mac 服务没有启动**：检查 `~/Library/LaunchAgents/com.juzhi.deskpanel.server.plist` 是否存在、Node 路径和日志 `/tmp/deskpanel-server.err.log`。
- **控制没有反应**：确认目标 App（例如 Apple Music）正在运行，并查看 `/tmp/deskpanel-server.log` 中是否出现指令记录。
- **换手机**：更新 `~/Library/Application Support/deskpanel/.udid`（源码运行时更新项目根目录 `.udid`），然后重启服务。

### 卸载 Mac 端

```bash
launchctl bootout gui/$(id -u)/com.juzhi.deskpanel.server 2>/dev/null
launchctl bootout gui/$(id -u)/com.juzhi.deskpanel.resign 2>/dev/null
rm -f ~/Library/LaunchAgents/com.juzhi.deskpanel.server.plist \
      ~/Library/LaunchAgents/com.juzhi.deskpanel.resign.plist
sudo rm -rf "/Applications/AXIOM DeskPanel"
rm -rf "/Applications/AXIOM 桌搭监控台.app"
```

`~/Library/Application Support/deskpanel/` 保存 UDID 等本地配置，可按需保留或删除。

## 媒体播放信息

桌面端通过 `tools/mediaremote-adapter/` 内的适配器读取 macOS 系统 Now Playing 信息（由 `/usr/bin/perl` 加载 `MediaRemoteAdapter.framework`），因此不限定播放器：只要播放器向系统上报曲名/艺人/封面/播放状态，就会显示并同步到手机，控制按钮也通过同一通道发送。Apple Music 仍保留 AppleScript 回退，并可读取完整播放列表；其它播放器不提供队列时，面板显示本次会话按顺序观察到的播放记录（最多 100 首、同一播放器内去重），仅作为降级列表。完全不上报 Now Playing 的播放器无法读取曲目信息，面板显示「未在播放」，播放列表为空。

不读取或展示歌词。媒体适配器为 BSD-3-Clause 许可，许可文本位于 `tools/mediaremote-adapter/LICENSE`（打包后的 App 内为 `licenses/MediaRemoteAdapter-LICENSE.txt`）。

## 详情页数据来源

- `/api/processes` 由 Mac 服务端按需实时采集（缓存 1.5 秒），与 macOS 活动监视器同源：`tools/procinfo` 通过 `proc_pid_rusage` 读取 CPU 时间（换算为 `%CPU`）、`phys_footprint` 物理内存、磁盘读写字节、`ri_energy_nj` 能耗；网络用 `nettop` 的进程累计收发字节做差分。CPU、内存、磁盘 I/O、网络、能耗均按相邻两次采样时间差换算为实时速率（单位分别为 `%`、`MB`、`KB/s`、`KB/s`、`mW`）。首次采样用于建立基线，此时对应列表显示「正在采集活动监视器实时数据…」，下一次采样（约 2 秒后）即可显示实时值；数据线桥每 2 秒、文件桥每 3 秒同步一次，同一网络模式每秒轮询。
- 六个入口的对应关系：CPU → 进程 `%CPU`；内存 → 进程 `phys_footprint`；硬盘 → 进程磁盘读写速率（读 + 写）；网络 → 进程收发速率（收 + 发）；电池 → 进程实时能耗 `mW`；芯片 → 芯片型号与系统负载，其详情中的负载曲线和占用列表使用处理器的 CPU 使用率，并在标题与说明中标注「按 CPU 使用率」。
- iPhone 端历史曲线仅记录收到 Mac 数据时的时间段：1 小时/24 小时使用每分钟一个点的压缩桶，1 分钟/5 分钟使用每 5 秒一个点的近期缓存；网络历史单位为 KB/s，其余百分比指标为 0–100%。缺失的区间留空，不会被补成 0；当前采样点会实时延伸到图表右端，避免出现断线和突然补点。

## 长期使用建议

- 长期插电时建议使用低功率充电器；避免阳光直射与靠近显示器出风口，减少发热。
- App 已关闭自动锁屏并做深色低亮与轻微像素漂移，以降低 OLED 烧屏风险。
- 横屏适合较宽的显示器底座；MagSafe 磁吸支架最方便走线。
