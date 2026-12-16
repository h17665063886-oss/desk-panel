# AXIOM · 桌搭小屏（旧 iPhone ↔ Mac，数据线 / 同一网络）

把 iPhone 12 变成桌面上的一块「时钟 + Mac 监控台 + 音乐控制面板」。
手机上是一个自签的 iOS App（AXIOM）。**监控数据与控制指令默认走数据线**；也可在 App 的「连接设置」切到**同一网络**（同一 Wi-Fi 下直连 Mac，需在 Mac 端显式开启，见下文）。Mac 侧服务默认只监听本机 `127.0.0.1`。

- 手机端：iOS App `com.juzhi.deskpanel`（自签，Personal Team，**每 7 天需重签一次**）
- Mac 端：本地采样服务 + 可选数据线同步桥，**同一个 node 进程**（LaunchAgent `com.juzhi.deskpanel.server`，`caffeinate -s` 包着 node），开机自动起来、崩溃自动重拉；另有可选的桌面 App（主窗口 + 菜单栏，DMG 安装）
- 实测：iPhone 12 / iOS 27.2；MacBook Air M2 / macOS 27.3

## 界面预览

| 横屏 | 竖屏 | 控制页 |
| --- | --- | --- |
| ![横屏](preview/landscape.png) | ![竖屏](preview/portrait.png) | ![控制页](preview/control-portrait.png) |

## 安装包（v1.0.0）

可在 [GitHub Releases](https://github.com/h17665063886-oss/desk-panel/releases/latest) 或仓库 `dist/` 下载：

| 平台 | 文件 | 说明 |
| --- | --- | --- |
| macOS（Apple Silicon / arm64） | `AXIOM-DeskPanel-macOS-arm64-1.0.0.pkg` | 自带 Node v24.21.0、Mac 服务端、同步桥、重签提醒与 LaunchAgent，约 38 MB |
| macOS（Apple Silicon / arm64） | `AXIOM-DeskPanel-macOS-arm64-1.0.0.dmg` | 桌面 App（主窗口 + 菜单栏，含服务副本，可打开控制面板、启停服务、管理自启动与同一网络连接），可拖拽安装，约 44 MB |
| iPhone（iOS 17+） | `AXIOM-DeskPanel-iOS-1.0.0-unsigned.ipa` | 未签名 Release 包，约 800 KB；不含证书、描述文件或设备 UDID |

校验值在 `dist/SHA256SUMS.txt`；三个包都由 `packaging/` 下的脚本构建（`build.sh` / `build-dmg.sh` / `build-ipa.sh`），可自行重打。

### 电脑（Mac）安装

1. 下载 `.pkg` 并双击安装。安装包未做 Developer ID 公证，若被 Gatekeeper 拦住，请右键 →「打开」，或在终端执行：

   ```bash
   sudo installer -pkg AXIOM-DeskPanel-macOS-arm64-1.0.0.pkg -target /
   ```

2. 文件会装到 `/Applications/AXIOM DeskPanel/`；两个 LaunchAgent 写入当前登录用户的 `~/Library/LaunchAgents/`，服务随登录自动启动，面板在 `http://127.0.0.1:8787`。
3. 安装包版本从 `~/Library/Application Support/deskpanel/.udid` 读取 iPhone UDID（见下一节）。
4. 电脑要求：Apple Silicon Mac，并安装 Xcode（`xcrun devicectl` 用于数据线通信）。封面模糊与内嵌封面抽取需要 `ffmpeg`（`/opt/homebrew/bin/ffmpeg`、`/usr/local/bin/ffmpeg` 或 PATH 中），缺失时只影响这部分。
5. 若机器上已有指向源码目录的手动 LaunchAgent，安装包会保留旧服务、不覆盖它。要切换到安装包版本，请先移除旧的 LaunchAgent，再重新运行安装包。
6. 卸载：

   ```bash
   launchctl bootout gui/$(id -u)/com.juzhi.deskpanel.server 2>/dev/null
   launchctl bootout gui/$(id -u)/com.juzhi.deskpanel.resign 2>/dev/null
   rm -f ~/Library/LaunchAgents/com.juzhi.deskpanel.server.plist ~/Library/LaunchAgents/com.juzhi.deskpanel.resign.plist
   sudo rm -rf "/Applications/AXIOM DeskPanel"
   ```

   `~/Library/Application Support/deskpanel` 里是你的 UDID 配置，可按需保留或删除。

### 电脑（Mac）桌面 App（DMG）

1. 双击打开 `AXIOM-DeskPanel-macOS-arm64-1.0.0.dmg`，把 **AXIOM 桌搭监控台.app** 拖进 **Applications**。
2. App 为 **ad-hoc 签名、未做 Apple Developer ID 签名与公证**，首次打开若被 Gatekeeper 拦住：在“应用程序”里右键点 App →「打开」→ 再点「打开」，或执行：

   ```bash
   xattr -dr com.apple.quarantine "/Applications/AXIOM 桌搭监控台.app"
   ```

3. 启动后直接打开主窗口首页，同时出现在 Dock、Cmd+Tab 与菜单栏；开启前台调度（Stage Manager）时是独立 App，拥有自己的舞台与焦点。菜单栏可“打开控制面板”、启动/停止/重启服务、启用自启动、查看日志。
4. 它**不会覆盖已有 LaunchAgent**：若机器上已有手工安装或旧 `.pkg` 写入的 `com.juzhi.deskpanel.server.plist`，App 只显示“由其它安装管理（不会覆盖）”，只能通过 `launchctl kickstart` 启动/重启，不能停止或移除。没有 LaunchAgent 时，App 可用内置 Node 自己拉起服务，并可“启用自启动”写入指向 App 内部服务的用户级 LaunchAgent。
5. 菜单里的 **“允许同一网络连接（iPhone 直连）”** 默认关闭；打开后 App 自动生成访问令牌，并由 App 自管的服务自动带上 `PANEL_BIND=0.0.0.0` 与 `PANEL_TOKEN=<令牌>` 重启。若服务由既有 LaunchAgent 管理，需手动在该 plist 的 `EnvironmentVariables` 中加入这两个变量后执行 `launchctl kickstart -k gui/$(id -u)/com.juzhi.deskpanel.server`。
6. 详细行为、`--selftest` 自检与构建方式见 [`macos/README.md`](macos/README.md)。

> 该 DMG 与 `.pkg` 二选一即可；`/Applications/AXIOM DeskPanel/`（pkg 安装的服务目录）和 `AXIOM 桌搭监控台.app`（桌面 App）可以同时存在，但都靠同一个 8787 端口和同一组 LaunchAgent 名称，请不要重复启动两个服务。

### 手机（iPhone）安装

上传的 IPA **未签名**，不能直接安装；它不包含任何 Apple ID、证书或设备 UDID，需要用自己的 Apple ID 重签：

- 在 Xcode 中打开 `ios/DeskPanel.xcodeproj`，选择自己的 Team，连接 iPhone 后按 ⌘R（会自动签名并安装）；或
- 用 Sideloadly / AltStore 等自签工具导入 `AXIOM-DeskPanel-iOS-1.0.0-unsigned.ipa`，用你的 Apple ID 签名安装。

免费 Personal Team 签出的 App 每 7 天过期，需要重签；这与 IPA 文件本身无关。安装后若提示「不受信任」，到手机 设置 → 通用 → VPN 与设备管理 中信任你的开发者证书。

## 数据是怎么走的

```
          模式 A（默认）：数据线文件通道                 模式 B（可选，需在 Mac 显式开启）：同一网络
Mac  server.mjs（单进程：采样 + LAN API；可选同进程 usb-sync 同步桥）
     │ GET 127.0.0.1:8787/api/* → devicectl copy           │ iPhone 直接请求 http://<MacIP>:8787/api/*
     │   写入 iPhone Documents/*.json                       │   （带令牌 ?token= 或 x-axiom-token）
     │ usb-sync 取 Documents/cmd.json → POST /cmd           │ iPhone POST /cmd（带令牌，不写 cmd.json）
     ▼                                                     ▼
iPhone App 容器 Documents/                          iPhone 原生界面（SwiftUI）
  state.json     监控数据 + 实时媒体 + 主机/手机型号
  media.json     当前歌曲 + 封面 + 歌词
  playlist.json  当前播放列表缓存
  covers.json    周边几首的封面预缓存（data URL）
  controls.json  音量 / 亮度 / 静音
  apps.json      可启动的 Mac 应用列表
  icons.json     应用图标（64px，data URL）
  device.json    本机型号/名称/系统（USB 模式下启动及变化时写，供 Mac 显示手机型号）
  cmd.json       控制指令（仅 USB 模式写入；LAN 模式直接 POST /cmd）
```

- **USB（数据线）模式**：App 每 0.5 秒读一次 `Documents/` 里的 `state.json`；超过 12 秒没收到 Mac 的新数据（按文件修改时间或 `state.now`）就把状态胶囊切为红点 +「未连接」。控制指令写成 `cmd.json`，由数据线同步桥取走执行（约 0.3–0.5 秒/次）。
- **同一网络模式**：在 App 点左上角状态胶囊（如“数据线”）打开「连接设置」，选 **同一网络**，填 Mac 的 IP（端口固定 8787）和访问令牌，保存即切换。App 每秒用 URLSession 轮询 `/api/stats`、`/api/controls`、`/api/media`、`/api/cover` 等接口直接更新原生界面；控制指令 POST `/cmd`，**不会同时写 `cmd.json`**，避免两条通道重复执行。LAN 模式下不会再写 `device.json`，而是 POST `/api/device` 登记手机型号。
- **Mac 端默认不开放局域网**：`server.mjs` 默认只绑定 `127.0.0.1:8787`；只有显式设 `PANEL_BIND=0.0.0.0` 才监听局域网。设置了 `PANEL_TOKEN` 后，除 `/healthz` 外所有页面、API 和 `/cmd` 都必须带 `?token=xxx` 或请求头 `x-axiom-token: xxx`，否则返回 401。
- 型号互报：Mac 在 `/api/stats` 里提供 `macModel`/`macModelName`/`lanIp`/`phone`；手机通过 `device.json`（USB）或 `POST /api/device`（LAN）上报型号。iPhone 型号由 `sysctl hw.machine` + 型号映射得到（未知标识回退原始标识）；Mac 型号由 `system_profiler SPHardwareDataType`（回退 `hw.model`）缓存得到。
- 不写日志、不上传、没有任何账号与云端请求（同一网络模式为局域网直连，数据不离开你的 Wi-Fi）。

## 目录

```
desk-panel/
├── server.mjs                   # 零依赖采样服务（8787）：CPU/内存/硬盘/网络/电池/媒体
├── web/index.html               # 同一套设计的浏览器版（Safari 备用）
├── macos/                       # macOS 桌面 App（主窗口 + 菜单栏）源码、Info.plist、说明（DMG 用）
├── packaging/                   # macOS .pkg / DMG 与 iOS .ipa 的可复现打包脚本
├── ios/                         # iOS App 工程
│   ├── DeskPanel.xcodeproj
│   ├── DeskPanel/panel.html     # 早期网页版页面（当前 App 不加载；浏览器版由 web/index.html 提供）
│   ├── DeskPanel/PanelView.swift# 原生 SwiftUI 界面与 PanelStore（USB 文件通道 + 可选 LAN 轮询）
│   └── install.sh               # 一键构建+安装+启动
├── tools/nowplaying            # 读系统 Now Playing 的小工具（已编译，备用）
├── tools/nowplaying.swift      # 上面这个的源码
├── tools/brightness            # 读写 Mac 屏幕亮度（DisplayServices 私有 API，已编译）
├── tools/brightness.swift      # 上面这个的源码
├── tools/usb-sync.mjs           # 数据线同步桥（被 server.mjs 直接 import，同进程）
├── tools/shot.mjs               # 用 Edge headless 截图自检版面
├── lyrics/                      # 自己的 LRC 歌词
├── preview/portrait.png / landscape.png
└── archive/                        # 历史遗留 plist（已不用，装的是下面这份）

```

## 〇、首次克隆后：配置设备 UDID

设备 UDID 不写进仓库。源码运行时把当前 iPhone 的 UDID 写进项目根目录的 `.udid`（一行，已被 `.gitignore` 忽略）；安装包版本则写到 `~/Library/Application Support/deskpanel/.udid`：

```bash
xcrun devicectl list devices          # 找到你的 iPhone，抄下 Identifier
printf '%s\n' '<UDID>' > .udid
```

安装包版本配置后重启服务生效：

```bash
mkdir -p "$HOME/Library/Application Support/deskpanel"
printf '%s\n' '<UDID>' > "$HOME/Library/Application Support/deskpanel/.udid"
launchctl kickstart -k gui/$(id -u)/com.juzhi.deskpanel.server
```

也可以用环境变量 `UDID=...` 覆盖（同步桥、`install.sh`、`resign.sh` 都支持）。

## 一、日常：什么都不用做

一个 LaunchAgent 常驻（`caffeinate -s` 包着 node，插电时不让 Mac 自己睡），登录即启动、挂了自动重拉：

```bash
launchctl list | grep deskpanel                                  # 看是否在跑
tail -f /tmp/deskpanel-server.log                                # 采样 + 数据线同步日志都在这
launchctl kickstart -k gui/$(id -u)/com.juzhi.deskpanel.server   # 强制重启（含同步桥）
```

手机上打开 AXIOM，插着线就行。**数据和控制都不需要 Wi-Fi，也不访问局域网。**

## 二、7 天后证书过期 → 重装一次（有自动提醒）

免费 Personal Team 的描述文件 7 天到期，届点开 App 会闪退（或提示无法验证）。

**提醒已经自动化**：LaunchAgent `com.juzhi.deskpanel.resign` 每天 12:00 检查一次描述文件有效期，
剩余 ≤2 天弹系统通知，过期当天再提醒一次。状态写在 `/tmp/deskpanel-resign-status.json`，日志在
`/tmp/deskpanel-resign-reminder.log`。

> 为什么不能全自动重签：免费账号的证书签发必须走 Apple ID 认证，Xcode 把登录态存在只对 Xcode 本体开放的钥匙串项里，
> 命令行 `xcodebuild -allowProvisioningUpdates` 取不到（实测报 `No Accounts`），所以最后一步要在 Xcode 里按一次 ⌘R。

最省事的重装方式：双击 `ios/一键重签.command`（检查设备 → 打开工程），然后在 Xcode 里按 ⌘R。

命令行方式（已登录过 Xcode 时可用）：

```bash
cd desk-panel/ios
bash install.sh
```

如果提示「不受信任」：手机 设置 → 通用 → VPN 与设备管理 → `你的 Apple ID 显示名` → 信任。
装完若打不开，等 10 秒再点一次图标（iOS 有时要几秒才刷新信任状态）。

## 三、面板上有什么

共三页：**上下滑动翻页**（玻璃小圆点指示当前页，**整体贴边 10 点、垂直居中**；横屏时哪边有摄像头就自动挪到另一边，不被刘海压住）。在播放页**左右滑动切歌**（滑动超过屏宽 12%、且至少 52 点才真正切，滑动中会浮出「下一首 → / ← 上一首」预览，超过 3 秒时左侧提示变为「↺ 重播当前」，内容跟手位移后回弹）。

界面是原生 SwiftUI 写的（iOS 26 Liquid Glass 材质），不是网页套壳；翻页用系统 `ScrollView` 分页吸附，所以上下滑的惯性、回弹和系统相册一致。

左上角的状态胶囊（“数据线”/“同一网络”/“未连接”）只负责显示状态；旁边的齿轮按钮打开「连接设置」：切换 数据线 / 同一网络、填写 Mac IP 与访问令牌，并查看本机型号、系统与名称；设置保存在手机本地（UserDefaults）。

**第 1 页 · 数据看板**

| 区域 | 内容 |
| --- | --- |
| 顶部 | 左「● 数据线 / 同一网络」（断开时变红字「未连接」）与单独的齿轮设置按钮、右中文日期 |
| 主时钟 | 大号时间 + 秒；若 Mac 上报了型号，下面显示一行「Mac · 型号」（不再显示开机时长、负载、主机名小字） |
| 卡片 | CPU（曲线）、内存、硬盘容量、网络速率（14pt 高的细曲线，只显示总速率、不占上下行副行，六卡外框与底边对齐）、电池、芯片与系统；六张卡等大、数字与单位按列对齐。六张液态玻璃卡片支持控制中心式拖拽：按下高亮抬升、横向跟手、松手弹簧回弹，纵向手势仍交给翻页 |
| 迷你播放条 | 封面、曲名、艺人、播放暂停键；**点条进入播放页** |

**第 2 页 · 播放页**

| 区域 | 内容 |
| --- | --- |
| 背景 | 当前封面模糊放大 + 压暗，最底下还有一层缓慢流动的彩色光场 |
| 主区 | 大封面 + 右侧信息作为一个整体**上下居中**（页头以下、底部安全区以上等距），并保持左右留白相等；曲名、艺人、「正在播放 / 已暂停」、三行歌词（当前行高亮并随进度滚动）、进度与时间；进度秒数由手机内置计时器推进，每首只在 5% / 30% / 55% / 80% 与 Mac 对齐 4 次 |
| 歌词 | 有 LRC 或 Apple Music 歌词时显示三行（当前行高亮）；没有歌词时自动收起，不留空档 |
| 控制 | 上一首 / 播放暂停 / 下一首；**上一首与 Apple Music 一致**：播放超过 3 秒先回到本曲开头（进度归零，不换歌），3 秒内才切上一首；播放列表首尾不硬夹，交给 Apple Music 自己决定是停住、循环还是换队列。暂停时封面变灰缩小、背景变暗，一眼能看出状态 |
| 手势 | 在页面上左右滑动切歌；滑动中显示目标曲目，松手未过阈值就回弹 |
| 播放来源 | 曲名下面一行显示「播放列表 · <Apple Music 当前列表> · 第 N/M 首」（例如「喜爱歌曲」79 首，不是固定的「音乐」153 首） |
| 返回 | 向上滑回第 1 页（没有返回按钮，三页靠上下滑循环） |

**第 3 页 · 系统控制**

| 区域 | 内容 |
| --- | --- |
| 左上 | 「● 数据线 / 同一网络」状态灯、单独的齿轮设置按钮、页面标题 |
| 右上 | 大号时间 + 中文日期（这一页不用回首页也能看时间） |
| 控件 | 音量滑杆、屏幕亮度滑杆、静音开关 —— **都是真的在调 Mac**，不是面板里的假效果；全部经数据线写 `cmd.json`；Mac 侧数值变化后约 2 秒内手机滑杆与百分比自动对齐 |
| 左下 | **常用应用**：6 个快捷启动位，点图标直接在 Mac 上启动对应 App；点「编辑 ›」可从全部应用里挑，最多 6 个，按点选顺序排列，存在手机本地（`@AppStorage`） |
| 右下 | CPU / 内存 / 网络迷你监控，压暗浮动在控件旁 |

滑杆拖动期间约每 50 毫秒把最新值写进 `cmd.json`；同步桥收到控制指令后会连续快轮询，一个来回约 0.3–0.5 秒。Mac 侧只用串行队列执行每个控件的**最新值**，不排队。松手后再写一次最终值；服务每秒回读 Mac 实际值，同步桥至少每 2 秒把最新控件状态推给手机（rev 变化时立即推），手机只本地同步滑杆/开关状态，不会把同步值再回传给 Mac（所以滑杆最后停在哪，Mac 就是哪个值）。

应用列表来自 Mac 上 `/Applications` 与 `~/Applications` 里有 `CFBundleIdentifier` 的 App；系统 App 默认不扫（几十个图标会把数据线通道撑大），只把 `/System/Applications/Music.app` 作为例外加入，显示名写作 **Apple Music**。新装 App 最多 10 分钟后出现（当前 48 个，含 Apple Music）。图标由 Mac 侧压到 64px 再同步，48 个约 310KB，只在列表变化时重传。

亮度：面板亮度跟随 iOS 控制中心的屏幕亮度（第 3 页的亮度滑杆调的是 Mac 屏幕，不是手机）；
手机常亮由 App 关闭自动锁屏保证；画面每 90 秒轻移几像素，抵消 OLED 烧屏。

### 音乐支持范围

- **目前以 Apple Music（音乐 App）为主**：曲名 / 艺人 / 专辑 / 封面 / 播放进度 / 播放状态都能实时读到，也能控制上一首、播放暂停、下一首；其它播放器仅在系统 MediaRemote（Now Playing）可读时作为兜底。
- **不再读取酷狗**：服务不会再启动酷狗后台控制进程，也不会读取酷狗的本地配置或封面数据库；酷狗 / 其它播放器的歌曲同步方案后续再补充。
- **歌词**：两种来源，按顺序匹配 ——
  1. 你自己放在 `desk-panel/lyrics/` 里的 `.lrc`（时间轴精确，任何曲目都有效）；
  2. 没有 LRC 时，读音乐 App 里该曲目自带的歌词（纯文本、无时间轴，按字数比例铺时间轴，属于近似同步）。流媒体曲目多数没有内嵌歌词，此时歌词区自动隐藏，不会留空档。
- **封面**：本地曲目从音频文件里抽内嵌封面；流媒体曲目则让音乐 App 直接把 artwork 数据写到临时文件再压图 —— 换歌时「曲名 + 封面 + 歌词」在同一次推送里一起到达。
- **播放列表缓存**：Mac 侧按 Apple Music 的**当前播放列表**缓存（例如「喜爱歌曲」79 首，而非固定的「音乐」153 首），并缓存当前曲前后各两首的封面。左右滑切歌时，标题、艺人、时长、封面立刻换成本地缓存里的下一首；等 Apple Music 真正切过去（约 1–2 秒）再自动对齐进度与状态，8 秒没对上就退回真实数据 —— 所以滑动手感是即时的，不会出现「滑了没反应」。

### 自己加歌词（LRC）

把 `.lrc` 文件丢进 `desk-panel/lyrics/`，文件名用曲名即可（也支持「曲名 - 艺人」），丢完不用重启：服务端每 5 秒扫一次目录。

```
desk-panel/lyrics/夜空中最亮的星.lrc
desk-panel/lyrics/夜空中最亮的星 - 逃跑计划.lrc   ← 同名两首时用这种写法区分
```

文件内容就是标准 LRC：

```
[00:12.50]能否听清
[00:24.00]那仰望的人
[00:36.00]心底的孤独和叹息
```

匹配时忽略大小写、空格和标点，所以 `夜空中最亮的星.lrc` 对「夜空中最亮的星 (Live)」也有效。

## 四、常见问题

**手机状态胶囊显示「未连接」**
数据线模式：数据线松了 / 手机锁屏输密码后中断 / Mac 睡眠 —— `state.json` 超过 12 秒没有更新就会自动变为红点 +「未连接」，恢复连接后自动变回「数据线」；iOS 解锁后会自动恢复，睡眠唤醒后等 2–3 秒。同一网络模式：检查手机与 Mac 是否在同一个 Wi-Fi、Mac IP/令牌是否填对、Mac 服务是否已用 `PANEL_BIND=0.0.0.0` 重启；连续请求失败后同样显示「未连接」。

**同一网络模式连不上（或设置里没有反应）**
1. Mac 端默认只监听 `127.0.0.1`。用桌面 App 自管服务时，打开“允许同一网络连接（iPhone 直连）”会自动按 `PANEL_BIND=0.0.0.0` 和 `PANEL_TOKEN=<令牌>` 重启；若服务由 LaunchAgent 管理（含手工 plist / 旧 pkg），需手动在这份 plist 的 `EnvironmentVariables` 加入：

   ```xml
   <key>PANEL_BIND</key><string>0.0.0.0</string>
   <key>PANEL_TOKEN</key><string>你的令牌</string>
   ```

   然后 `launchctl kickstart -k gui/$(id -u)/com.juzhi.deskpanel.server`。
2. 在 Mac 上查局域网 IP：系统设置 → Wi-Fi → 详情，或 `ipconfig getifaddr en0`；手机与 Mac 必须同一个 Wi-Fi 网段（访客网络/AP 隔离会挡住互访）。
3. 手机 App 点左上角状态胶囊 → 连接设置 → 选“同一网络” → 填 IP（例如 `192.168.1.10`，端口固定 8787）和访问令牌 → 保存并应用。成功后状态胶囊显示“同一网络”。
4. 若 Mac 设置了 `PANEL_TOKEN`，Mac 浏览器打开面板要带令牌：`http://127.0.0.1:8787/?token=<令牌>`；`/healthz` 除外，其余 API 与 `/cmd` 没带令牌会返回 401。

**数据不动了**
数据线模式：`launchctl kickstart -k gui/$(id -u)/com.juzhi.deskpanel.server`（采样和同步是同一个进程，重启它等于两者一起重启）；还不行就 `xcrun devicectl list devices` 看手机是否 paired。同一网络模式：在 Mac 上 `curl http://127.0.0.1:8787/healthz` 确认服务在跑，再检查手机网络/令牌。

**日志里出现「手机未连接（数据线松了 / 屏幕没解锁？）」**
这是真的没连上：`ioreg -p IOUSB -w0 -l | grep "USB Product Name"` 里应该能看到 iPhone，看不到就换线 / 换口 / 解锁屏幕。同步桥此时每 2 秒试一次，插回去会自动接着推，不用重启任何东西。

**数据线通道「假死」（日志里大量 `Command timeout`）**
症状：任何 `xcrun devicectl device copy` 都卡满超时（App 容器和 `--domain-type temporary` 都一样），但 `device info details/apps/processes` 仍然 1 秒内返回 —— 说明设备连接没断，是**通道被一个卡住的 devicectl 进程占着**（实测单个 copy 卡过 583 秒）。

根因在 Mac 侧，不在手机：卡住的 `devicectl device copy` 进程持有端点不退出，后续 copy 全部排队超时；而 `devicectl` 自己的 `--timeout` 在极端情况下不生效，所以必须有外部看门狗。

处置顺序（从轻到重）：
0. **先确认没有两个同步进程**：`ps -A -o pid=,command= | grep usb-sync` 应该什么都没有（同步已经并进 server.mjs）。历史遗留的独立 `usb-sync.mjs` 会和主进程抢同一个设备端点，症状是「绿灯两秒又红、每轮 copy 都超时」。同步桥现在启动时会自动清掉这类残留。
1. 什么都不用做：同步桥每轮都会扫描传输进程，**超过 25 秒的 copy 直接 SIGKILL**，失败后立刻清僵尸再重试，1–3 秒就恢复（实测 17:17:51 超时 → 17:18:15 已恢复）。
2. 手动救急：`pkill -9 -f 'devicectl device copy'`，然后 `launchctl kickstart -k gui/$(id -u)/com.juzhi.deskpanel.server`（启动时自带 25 秒预热 copy）。
3. 拔插一次数据线（手机保持解锁）。**不要**手工并发跑多个 `devicectl copy`，那是最容易把通道堵死的操作。
4. 重启手机（`xcrun devicectl device reboot --device <UDID>`）只在设备端文件服务真的坏了时才需要；日常卡死用第 1–2 步即可，不必重启。

**过夜后整条通道失效（2026-12-06 实况）**
症状：早上发现横幅一直是红的，日志里 `已恢复（之前失败 3784 次）`，手动 copy 卡满 10–25 秒，`device info details` 却 0.9 秒就回。
根因：Mac 夜里没插电、进入睡眠时正好有一次 copy 在飞，进程被冻住后设备端文件服务一起卡死；这种卡死 Mac 侧杀进程救不回来，只有重启手机能解。
现在的两道保险：
- 同步桥用 `caffeinate -s` 包着跑：**插电时 Mac 不会自己睡**，面板可以一直亮着（用电池时不阻止睡眠）。
- 停顿检测 + 自动恢复：循环超过 15 秒没转（说明系统刚睡醒或进程被冻）就先 `pkill` 所有 copy 再继续；如果连续 90 秒一次都没推成功，**自动重启手机并重新拉起 App**（10 分钟内最多一次）。重启前先用 `device info details` 确认手机真的在（`list devices` 在文件服务卡死时会误报 unavailable）。不想要这个行为就在 plist 里加环境变量 `AUTO_REBOOT=0`。
- **超时链对齐（2026-12-06 二次调整）**：`devicectl --timeout 10` < 看门狗 14000ms < 扫荡阈值 25 秒。之前是 devicectl 7 秒 > 看门狗 5 秒（反过来），每次慢拷贝都先被我们强杀，留下悬挂会话，几小时后整条通道就卡死一次。现在让 devicectl 自己干净退出，SIGKILL 只作兜底。手机端「未连接」判定也从 6 秒放宽到 12 秒，单次 10 秒的慢拷贝不会再闪红。

手动顺序（自动重启没起效时）：`xcrun devicectl device reboot --device <UDID>` → 等 60–90 秒 `list devices` 变 `connected` → `xcrun devicectl device process launch --device <UDID> com.juzhi.deskpanel` → `launchctl kickstart -k gui/$(id -u)/com.juzhi.deskpanel.server`。实测重启后第一次 copy 0.30 秒即通。

通道正常时的基线：单次 copy 0.3–0.7 秒；点击 → Mac 执行（`pickup+post`）0.5–2.3 秒。明显超出这个量级就是开始退化了。

**自检探针**
```bash
node -e "require('fs').writeFileSync('/tmp/c.json',JSON.stringify({seq:Date.now(),cmd:'ping'}))"
xcrun devicectl device copy to --device <UDID> --domain-type appDataContainer \
  --domain-identifier com.juzhi.deskpanel --source /tmp/c.json --destination Documents/cmd.json
tail -2 /tmp/deskpanel-sync.log   # 出现「指令 ping 已执行」即反向通道正常（ping 不碰播放）
```

**按了按钮没反应**
`cat /tmp/deskpanel-sync.log` 看有没有「指令 xx 已执行」。播放器没开时按钮不会有效果。

**换手机 / 换 UDID**
更新项目根目录的 `.udid`（或 `export UDID=<新设备UDID>`）；`tools/usb-sync.mjs`、`tools/usbmux.mjs`、`ios/install.sh`、`ios/resign.sh`、`ios/一键重签.command` 都会自动读取。

## 五、同一网络连接（可选，默认关闭）

**手机端**：App 左上角状态胶囊 → 连接设置 → “同一网络” → 填 Mac IP 与访问令牌 → 保存并应用。整个 App 只用同一时间选中的那一种方式：数据线模式继续读写 `Documents/*.json`；同一网络模式只走 HTTP（不写 `cmd.json`），断线后自动重试，状态胶囊变回“未连接”。两种模式都可在同一页面切换回来。

**Mac 端**（任选其一）：

- 用桌面 App（DMG）自管服务：打开菜单里的 **允许同一网络连接（iPhone 直连）**，App 自动生成令牌并重启内置服务；菜单里可“复制访问令牌”。
- 手工/LaunchAgent 方式：在对应 plist 的 `EnvironmentVariables` 加入 `PANEL_BIND=0.0.0.0` 与 `PANEL_TOKEN=<你的令牌>`（建议必填，否则同一 Wi-Fi 下任何设备都能读取数据并调音量/亮度/启动 App），然后 `launchctl kickstart -k gui/$(id -u)/com.juzhi.deskpanel.server`。源码直接运行时也可 `PANEL_BIND=0.0.0.0 PANEL_TOKEN=xxx node server.mjs`。

**设备型号**：
- Mac 型号（`system_profiler SPHardwareDataType` / `sysctl hw.model`）在 `/api/stats` 的 `macModel`/`macModelName`，显示在手机第 1 页主机名下方。
- iPhone 型号（`sysctl hw.machine` + 映射表，未知回退原始标识）通过数据线的 `Documents/device.json` 或同一网络的 `POST /api/device` 上报，Mac 浏览器版页脚会显示已登记的手机型号；手机「连接设置」里显示本机型号与系统。
- `PANEL_TOKEN` 同时保护页面、`/api/*`、`POST /cmd`、`POST /api/device`；`GET /healthz` 保持开放以便探活。不要把端口映射到公网。

## 六、桌面浏览器预览（仅本机）

服务默认只监听 `127.0.0.1:8787`，手机和其他设备都连不进来。Mac 上想快速看同一套设计的网页版时（若设置了 `PANEL_TOKEN`，用 `http://127.0.0.1:8787/?token=<令牌>` 打开）：

1. 在 Mac 浏览器打开 `http://127.0.0.1:8787`。
2. 网页版只读、不支持手机端手势；正式使用仍以 App 为准。

这样可以把「本机调试」和「手机显示」彻底分开。开启同一网络连接后，Mac 浏览器版也可以用 `http://<MacIP>:8787/?token=<令牌>` 从同一 Wi-Fi 的设备打开。

## 七、长期使用

- **供电**：iPhone 12 无「充电上限」。长期满电+发热会加速老化，建议 5W/12W 慢充，或智能插座每天断几小时让电量落到 50% 左右。
- **发热**：别贴着显示器出风口或阳光直射；去掉壳子更凉。
- **烧屏**：已内置夜间降亮 + 像素漂移 + 深色底，亮度 40%–60% 足够安全。
- **横竖屏**：竖屏适合窄支架（时钟最大）；横屏把监控卡片排到右侧，适合宽的显示器底座。
- **支架**：MagSafe 支架最省事（磁吸 + 可调角度）；不想用磁吸就买夹持式平板支架，注意线从背面走。
