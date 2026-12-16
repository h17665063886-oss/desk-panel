# AXIOM · 桌搭小屏（旧 iPhone ↔ Mac，全程数据线）

把 iPhone 12 变成桌面上的一块「时钟 + Mac 监控台 + 音乐控制面板」。
手机上是一个自签的 iOS App（AXIOM）。**监控数据与控制指令全程走数据线**；不使用任何局域网 / Wi-Fi 通道，Mac 侧服务只监听本机 `127.0.0.1`。

- 手机端：iOS App `com.juzhi.deskpanel`（自签，Personal Team，**每 7 天需重签一次**）
- Mac 端：本地采样服务 + 数据线同步桥，**同一个 node 进程**（LaunchAgent `com.juzhi.deskpanel.server`，`caffeinate -s` 包着 node），开机自动起来、崩溃自动重拉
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
| iPhone（iOS 17+） | `AXIOM-DeskPanel-iOS-1.0.0-unsigned.ipa` | 未签名 Release 包，约 710 KB；不含证书、描述文件或设备 UDID |

校验值在 `dist/SHA256SUMS.txt`；两个包都由 `packaging/` 下的脚本构建，可自行重打。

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

### 手机（iPhone）安装

上传的 IPA **未签名**，不能直接安装；它不包含任何 Apple ID、证书或设备 UDID，需要用自己的 Apple ID 重签：

- 在 Xcode 中打开 `ios/DeskPanel.xcodeproj`，选择自己的 Team，连接 iPhone 后按 ⌘R（会自动签名并安装）；或
- 用 Sideloadly / AltStore 等自签工具导入 `AXIOM-DeskPanel-iOS-1.0.0-unsigned.ipa`，用你的 Apple ID 签名安装。

免费 Personal Team 签出的 App 每 7 天过期，需要重签；这与 IPA 文件本身无关。安装后若提示「不受信任」，到手机 设置 → 通用 → VPN 与设备管理 中信任你的开发者证书。

## 数据是怎么走的

```
       数据和控制指令都只走数据线，不经过任何网络
Mac  server.mjs（单进程：采样 + 同步桥）
     │ 自己 curl 127.0.0.1:8787 取数据
     │  xcrun devicectl copy to/from
     │  数据线文件通道
     ▼
iPhone  App 容器 Documents/
  state.json     监控数据 + 实时媒体（1 秒一次；播放进度/状态以它为准）
  media.json     当前歌曲 + 封面 + 歌词（换歌/暂停/拖进度才写）
  playlist.json  当前播放列表缓存（曲名/艺人/时长，15 秒一轮，变了才写）
  covers.json    周边几首的封面预缓存（切歌时封面立即出现，不闪）
  controls.json  音量 / 亮度 / 静音（值变了才写）
  apps.json      可启动的 Mac 应用列表（10 分钟一轮）
  icons.json     应用图标（64px，只在列表变化时重传）
  cmd.json       控制指令（对象，带微秒序号；所有控制都只走这里）
```

- App 自己每 0.5 秒看一次 `Documents/` 里文件的修改时间，变了才重绘，所以界面刷新延迟约 1–1.5 秒。
- 控制通道：音量、亮度、静音、播放控制、启动 App **一律写成 `cmd.json`**，由数据线同步桥取走执行（约 0.3–0.5 秒/次）。App 不发任何 HTTP 请求，也不需要 iOS 本地网络权限；界面在手机上是本地立刻响应的。
- 没有任何局域网监听：`server.mjs` 只绑定 `127.0.0.1:8787`，同一 Wi-Fi 下的其他设备也连不进来。
- 不写日志、不上传、没有任何账号与云端请求。

## 目录

```
desk-panel/
├── server.mjs                   # 零依赖采样服务（8787）：CPU/内存/硬盘/网络/电池/媒体
├── web/index.html               # 同一套设计的浏览器版（Safari 备用）
├── ios/                         # iOS App 工程
│   ├── DeskPanel.xcodeproj
│   ├── DeskPanel/panel.html     # App 内页面（离线单文件）
│   ├── DeskPanel/PanelView.swift# 读 Documents/*.json 推给网页；按钮写 cmd.json
│   └── install.sh               # 一键构建+安装+启动
├── tools/nowplaying            # 读系统 Now Playing 的小工具（已编译，备用）
├── tools/nowplaying.swift      # 上面这个的源码
├── tools/brightness            # 读写 Mac 屏幕亮度（DisplayServices 私有 API，已编译）
├── tools/brightness.swift      # 上面这个的源码
├── tools/usb-sync.mjs           # 数据线同步桥（被 server.mjs 直接 import，同进程）
├── tools/shot.mjs               # 用 Edge headless 截图自检版面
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

**第 1 页 · 数据看板**

| 区域 | 内容 |
| --- | --- |
| 顶部 | 左「● 数据线」（同步断了会变红字「未连接」）、右中文日期 |
| 主时钟 | 大号时间 + 秒；下面开机时长、负载、主机名 |
| 卡片 | CPU（曲线）、内存、硬盘容量、网络速率（14pt 高的细曲线，只显示总速率、不占上下行副行，六卡外框与底边对齐）、电池、芯片与系统；六张卡等大、数字与单位按列对齐 |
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
| 左上 | 「● 数据线」状态灯、页面标题 |
| 右上 | 大号时间 + 中文日期（这一页不用回首页也能看时间） |
| 控件 | 音量滑杆、屏幕亮度滑杆、静音开关 —— **都是真的在调 Mac**，不是面板里的假效果；全部经数据线写 `cmd.json`；Mac 侧数值变化后约 1 秒内手机滑杆与百分比自动对齐 |
| 左下 | **常用应用**：6 个快捷启动位，点图标直接在 Mac 上启动对应 App；点「编辑 ›」可从全部应用里挑，最多 6 个，按点选顺序排列，存在手机本地（`@AppStorage`） |
| 右下 | CPU / 内存 / 网络迷你监控，压暗浮动在控件旁 |

滑杆拖动期间约每 50 毫秒把最新值写进 `cmd.json`；同步桥收到控制指令后会连续快轮询，一个来回约 0.3–0.5 秒。Mac 侧只用串行队列执行每个控件的**最新值**，不排队。松手后再写一次最终值，并每秒回读 Mac 实际值（所以滑杆最后停在哪，Mac 就是哪个值）。

应用列表来自 Mac 上 `/Applications` 与 `~/Applications` 里有 `CFBundleIdentifier` 的 App；系统 App 默认不扫（几十个图标会把数据线通道撑大），只把 `/System/Applications/Music.app` 作为例外加入，显示名写作 **Apple Music**。新装 App 最多 10 分钟后出现（当前 48 个，含 Apple Music）。图标由 Mac 侧压到 64px 再同步，48 个约 310KB，只在列表变化时重传。

亮度：面板亮度跟随 iOS 控制中心的屏幕亮度（第 3 页的亮度滑杆调的是 Mac 屏幕，不是手机）；
手机常亮由 App 关闭自动锁屏保证；画面每 90 秒轻移几像素，抵消 OLED 烧屏。

### 音乐支持范围

- **目前只支持 Apple Music（音乐 App）**：曲名 / 艺人 / 专辑 / 封面 / 播放进度 / 播放状态都能实时读到，也能控制上一首、播放暂停、下一首。
- **为什么不能用网易云 / QQ 音乐 / 酷狗**：macOS 27 把系统级 Now Playing（MediaRemote）对第三方进程关掉了，日志里明确报 `kMRMediaRemoteFrameworkErrorDomain Code=3 "Operation not permitted"`；而这三家都不支持 AppleScript 接口，所以读不到它们的曲目。要用音乐卡片，请用音乐 App 播放。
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

**手机顶部横幅「未连接」**
数据线松了 / 手机锁屏输密码后中断 / Mac 睡眠。iOS 解锁后会自动恢复；睡眠唤醒后等 2–3 秒。

**数据不动了**
`launchctl kickstart -k gui/$(id -u)/com.juzhi.deskpanel.server`（采样和同步是同一个进程，重启它等于两者一起重启）；还不行就 `xcrun devicectl list devices` 看手机是否 paired。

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

## 五、桌面浏览器预览（仅本机）

服务只监听 `127.0.0.1:8787`，手机和其他设备都连不进来。Mac 上想快速看同一套设计的网页版时：

1. 在 Mac 浏览器打开 `http://127.0.0.1:8787`。
2. 网页版只读、不支持手机端手势；正式使用仍以 App 为准。

这样可以把「本机调试」和「手机显示」彻底分开，不会产生任何局域网流量。

## 六、长期使用

- **供电**：iPhone 12 无「充电上限」。长期满电+发热会加速老化，建议 5W/12W 慢充，或智能插座每天断几小时让电量落到 50% 左右。
- **发热**：别贴着显示器出风口或阳光直射；去掉壳子更凉。
- **烧屏**：已内置夜间降亮 + 像素漂移 + 深色底，亮度 40%–60% 足够安全。
- **横竖屏**：竖屏适合窄支架（时钟最大）；横屏把监控卡片排到右侧，适合宽的显示器底座。
- **支架**：MagSafe 支架最省事（磁吸 + 可调角度）；不想用磁吸就买夹持式平板支架，注意线从背面走。
