// AXIOM 桌搭监控台 · 主窗口首页
//
// 菜单栏负责轻量控制；这里打开一个可见的 SwiftUI 窗口，展示当前 Mac 的实时数据、
// 连接状态与常用操作。所有动作都委派给 ServiceModel，不修改服务端逻辑。

import SwiftUI
import Combine
import AppKit
import Foundation
import Darwin

// MARK: - 主题

enum HomeTheme {
    // 与 iOS 端共用的 Catppuccin Mocha 色板
    private static func rgb(_ r: Int, _ g: Int, _ b: Int) -> Color {
        Color(red: Double(r) / 255, green: Double(g) / 255, blue: Double(b) / 255)
    }

    static let crust = rgb(17, 17, 27)       // #11111B
    static let mantle = rgb(24, 24, 37)      // #181825
    static let base = rgb(30, 30, 46)        // #1E1E2E
    static let surface0 = rgb(49, 50, 68)    // #313244
    static let surface1 = rgb(69, 71, 90)    // #45475A
    static let surface2 = rgb(88, 91, 112)   // #585B70
    static let overlay0 = rgb(108, 112, 134)
    static let overlay1 = rgb(127, 132, 156)
    static let overlay2 = rgb(147, 153, 178)
    static let subtext0 = rgb(166, 173, 200)
    static let subtext1 = rgb(186, 194, 222)
    static let text = rgb(205, 214, 244)

    static let blue = rgb(137, 180, 250)
    static let mauve = rgb(203, 166, 247)
    static let green = rgb(166, 227, 161)
    static let peach = rgb(250, 179, 135)
    static let pink = rgb(245, 194, 231)
    static let sky = rgb(137, 220, 235)
    static let teal = rgb(148, 226, 213)
    static let yellow = rgb(249, 226, 175)
    static let red = rgb(243, 139, 168)

    // 语义别名
    static let bg = crust
    static let ink = text
    static let sub = subtext0
    static let faint = overlay2
    static let cyan = blue
    static let violet = mauve
    static let mint = green
    static let amber = peach
    static let radius: CGFloat = 24
}

// MARK: - /api/stats 的只读模型

struct HomeStats: Decodable {
    struct Memory: Decodable {
        let used: Double?
        let total: Double?
        let pct: Double?
    }
    struct Disk: Decodable {
        let total: Double?
        let used: Double?
        let avail: Double?
        let pct: Double?
    }
    struct Battery: Decodable {
        let pct: Double?
        let status: String?
        let ac: Bool?
    }
    struct Phone: Decodable {
        let model: String?
        let identifier: String?
        let name: String?
        let os: String?
        let at: Double?
    }

    let now: Double?
    let cpu: Double?
    let cpuHist: [Double]?
    let mem: Memory?
    let disk: Disk?
    let battery: Battery?
    let load: [Double]?
    let uptime: Double?
    let chip: String?
    let osver: String?
    let macModel: String?
    let macModelName: String?
    let lanIp: String?
    let phone: Phone?
}

// MARK: - 首页实时数据

@MainActor
final class HomeOverview: ObservableObject {
    @Published var stats: HomeStats?
    @Published var lastError: String?
    @Published var lastUpdated: Date?

    var tokenProvider: () -> String = { "" }

    private var timer: Timer?
    private var inFlight = false
    private let session: URLSession

    init() {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 1.4
        config.timeoutIntervalForResource = 2.0
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.httpMaximumConnectionsPerHost = 1
        config.waitsForConnectivity = false
        session = URLSession(configuration: config)
    }

    func start() {
        fetch()
        guard timer == nil else { return }
        let t = Timer(timeInterval: 2.0, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in self?.fetch() }
        }
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    func fetch() {
        guard !inFlight else { return }
        inFlight = true

        let token = tokenProvider()
        var components = URLComponents(string: Axiom.baseURL.appendingPathComponent("api/stats").absoluteString)!
        if !token.isEmpty {
            components.queryItems = [URLQueryItem(name: "token", value: token)]
        }
        guard let url = components.url else {
            inFlight = false
            return
        }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 1.5)
        if !token.isEmpty {
            request.setValue(token, forHTTPHeaderField: "x-axiom-token")
        }

        session.dataTask(with: request) { [weak self] data, response, error in
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            var decoded: HomeStats?
            if status == 200, let data = data {
                decoded = try? JSONDecoder().decode(HomeStats.self, from: data)
            }
            let failure: String? = {
                if let error = error { return error.localizedDescription }
                if status == 401 { return "访问令牌校验失败" }
                if status != 200 { return "HTTP \(status)" }
                if decoded == nil { return "实时数据解析失败" }
                return nil
            }()
            Task { @MainActor [weak self] in
                guard let self = self else { return }
                self.inFlight = false
                if let decoded = decoded {
                    self.stats = decoded
                    self.lastUpdated = Date()
                    self.lastError = nil
                } else {
                    self.lastError = failure ?? "无法读取实时数据"
                }
            }
        }.resume()
    }
}

// MARK: - 背景

struct HomeBackdrop: View {
    var body: some View {
        ZStack {
            HomeTheme.crust
            LinearGradient(
                colors: [HomeTheme.mantle, HomeTheme.base.opacity(0.9), HomeTheme.crust],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
            GeometryReader { geo in
                let span = max(geo.size.width, geo.size.height)
                ZStack {
                    RadialGradient(
                        colors: [HomeTheme.blue.opacity(0.22), .clear],
                        center: .topTrailing,
                        startRadius: 10,
                        endRadius: span * 0.72
                    )
                    RadialGradient(
                        colors: [HomeTheme.mauve.opacity(0.17), .clear],
                        center: .bottomLeading,
                        startRadius: 10,
                        endRadius: span * 0.62
                    )
                    RadialGradient(
                        colors: [HomeTheme.pink.opacity(0.06), .clear],
                        center: .bottomTrailing,
                        startRadius: 10,
                        endRadius: span * 0.45
                    )
                }
            }
            .blendMode(.screen)
        }
        .ignoresSafeArea()
        .allowsHitTesting(false)
    }
}

// MARK: - 首页

struct AxiomHomeView: View {
    @ObservedObject var model: ServiceModel
    @StateObject private var overview = HomeOverview()

    var body: some View {
        ZStack {
            HomeBackdrop()
            ScrollView(.vertical, showsIndicators: false) {
                VStack(alignment: .leading, spacing: 22) {
                    header
                    HStack(alignment: .top, spacing: 18) {
                        VStack(alignment: .leading, spacing: 18) {
                            serviceCard
                            metricsSection
                        }
                        .frame(maxWidth: .infinity, alignment: .topLeading)

                        VStack(alignment: .leading, spacing: 18) {
                            phoneCard
                            lanCard
                            toolsCard
                        }
                        .frame(width: 322)
                    }
                    footer
                }
                .padding(.horizontal, 28)
                .padding(.vertical, 24)
                .frame(maxWidth: 1180)
                .frame(maxWidth: .infinity)
            }
        }
        .frame(minWidth: 900, minHeight: 620)
        .background(HomeTheme.bg)
        .environment(\.locale, Locale(identifier: "zh_CN"))
        .environment(\.colorScheme, .dark)
        .onAppear {
            overview.tokenProvider = { model.lanToken }
            overview.start()
        }
    }

    // MARK: 顶部

    private var header: some View {
        HStack(alignment: .center, spacing: 14) {
            ZStack {
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .fill(LinearGradient(colors: [HomeTheme.cyan, HomeTheme.violet], startPoint: .topLeading, endPoint: .bottomTrailing))
                    .frame(width: 52, height: 52)
                    .shadow(color: HomeTheme.mauve.opacity(0.38), radius: 18, x: 0, y: 8)
                Image(systemName: "bolt.horizontal.fill")
                    .font(.system(size: 23, weight: .bold))
                    .foregroundStyle(HomeTheme.crust.opacity(0.9))
            }
            VStack(alignment: .leading, spacing: 3) {
                Text("AXIOM 桌搭监控台")
                    .font(.system(size: 22, weight: .semibold, design: .rounded))
                    .foregroundStyle(HomeTheme.ink)
                Text("让 Mac 与 iPhone 保持同一节奏")
                    .font(.system(size: 12))
                    .foregroundStyle(HomeTheme.sub)
            }
            Spacer(minLength: 16)
            HStack(spacing: 12) {
                statusPill
                TimelineView(.periodic(from: .now, by: 1)) { context in
                    VStack(alignment: .trailing, spacing: 2) {
                        Text(context.date, format: .dateTime.hour().minute().second())
                            .font(.system(size: 15, weight: .medium, design: .rounded))
                            .monospacedDigit()
                            .foregroundStyle(HomeTheme.ink)
                        Text(context.date, format: .dateTime.month().day().weekday(.wide))
                            .font(.system(size: 10.5))
                            .foregroundStyle(HomeTheme.faint)
                    }
                }
            }
        }
    }

    private var statusPill: some View {
        HStack(spacing: 7) {
            Circle()
                .fill(model.isRunning ? HomeTheme.green : HomeTheme.red)
                .frame(width: 7, height: 7)
                .shadow(color: (model.isRunning ? HomeTheme.green : HomeTheme.red).opacity(0.6), radius: 5)
            Text(model.isRunning ? "服务运行中" : "服务未启动")
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(HomeTheme.ink)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(Capsule().fill(HomeTheme.surface0.opacity(0.66)))
        .overlay(Capsule().stroke(HomeTheme.subtext1.opacity(0.18), lineWidth: 1))
    }

    // MARK: 本地服务

    private var serviceCard: some View {
        VStack(alignment: .leading, spacing: 17) {
            HStack(alignment: .top, spacing: 16) {
                VStack(alignment: .leading, spacing: 9) {
                    cardHeader("本地服务", icon: "dot.radiowaves.left.and.right")
                    HStack(alignment: .firstTextBaseline, spacing: 10) {
                        Text(model.isRunning ? "一切就绪" : "等待启动")
                            .font(.system(size: 29, weight: .semibold, design: .rounded))
                            .foregroundStyle(HomeTheme.ink)
                        Text(model.isRunning ? "本机 · \(String(Axiom.port))" : "离线")
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(model.isRunning ? HomeTheme.mint : HomeTheme.faint)
                    }
                    Text(model.modeText)
                        .font(.system(size: 12))
                        .foregroundStyle(HomeTheme.sub)
                    HStack(spacing: 7) {
                        Image(systemName: "link")
                            .font(.system(size: 10.5))
                            .foregroundStyle(HomeTheme.cyan)
                        Text(Axiom.baseURL.absoluteString)
                            .font(.system(size: 12, design: .monospaced))
                            .foregroundStyle(HomeTheme.sub)
                            .textSelection(.enabled)
                        Text("本机服务地址 · 仅供原生端连接")
                            .font(.system(size: 10.5))
                            .foregroundStyle(HomeTheme.faint)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                serviceRing
            }

            if !model.feedback.isEmpty {
                HStack(alignment: .top, spacing: 7) {
                    Image(systemName: "info.circle.fill")
                        .font(.system(size: 11))
                        .foregroundStyle(HomeTheme.cyan)
                        .padding(.top, 1)
                    Text(model.feedback)
                        .font(.system(size: 11.5))
                        .foregroundStyle(HomeTheme.sub)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(HomeTheme.surface0.opacity(0.55)))
                .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).stroke(HomeTheme.subtext1.opacity(0.12), lineWidth: 1))
            }

            HStack(spacing: 9) {
                actionButton("刷新数据", icon: "arrow.triangle.2.circlepath", kind: .primary, disabled: false) { overview.fetch() }
                actionButton("启动", icon: "play.fill", kind: .secondary, disabled: model.busy || model.isRunning) { model.startService() }
                actionButton("重启", icon: "arrow.clockwise", kind: .secondary, disabled: model.busy || !model.isRunning) { model.restartService() }
                if model.canStop {
                    actionButton("停止", icon: "stop.fill", kind: .secondary, disabled: model.busy) { model.stopService() }
                }
                Spacer(minLength: 0)
            }
        }
        .homeCard(padding: 22)
    }

    private var serviceRing: some View {
        let accent = model.isRunning ? HomeTheme.blue : HomeTheme.red
        let name = (overview.stats?.macModelName?.isEmpty == false) ? overview.stats!.macModelName! : "本地服务"
        let chip = overview.stats?.chip ?? ""
        return ZStack {
            Circle()
                .fill(RadialGradient(colors: [accent.opacity(0.22), .clear], center: .center, startRadius: 8, endRadius: 78))
                .frame(width: 148, height: 148)
            Circle()
                .stroke(HomeTheme.surface1.opacity(0.85), lineWidth: 1)
                .frame(width: 122, height: 122)
            Circle()
                .trim(from: 0.06, to: 0.94)
                .stroke(
                    AngularGradient(colors: [HomeTheme.blue, HomeTheme.mauve, HomeTheme.sky, HomeTheme.blue], center: .center),
                    style: StrokeStyle(lineWidth: 3, lineCap: .round)
                )
                .rotationEffect(.degrees(-100))
                .frame(width: 122, height: 122)
                .opacity(model.isRunning ? 1 : 0.25)
            VStack(spacing: 3) {
                Text(name)
                    .font(.system(size: 12.5, weight: .semibold, design: .rounded))
                    .foregroundStyle(HomeTheme.ink)
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)
                Text(chip.isEmpty ? (model.isRunning ? "运行中" : "未运行") : chip)
                    .font(.system(size: 10.5))
                    .foregroundStyle(HomeTheme.sub)
                    .lineLimit(1)
            }
            .padding(.horizontal, 16)
        }
        .frame(width: 150, height: 146)
    }

    // MARK: 实时指标

    private var metricsSection: some View {
        VStack(alignment: .leading, spacing: 11) {
            HStack(alignment: .firstTextBaseline) {
                Text("此刻的 Mac")
                    .font(.system(size: 15, weight: .semibold, design: .rounded))
                    .foregroundStyle(HomeTheme.ink)
                Text(macSubtitle)
                    .font(.system(size: 11.5))
                    .foregroundStyle(HomeTheme.faint)
                    .lineLimit(1)
                Spacer()
                if let updated = overview.lastUpdated {
                    HStack(spacing: 4) {
                        Text("更新于")
                        Text(updated, format: .dateTime.hour().minute().second())
                    }
                    .font(.system(size: 10.5))
                    .foregroundStyle(HomeTheme.faint)
                }
            }
            LazyVGrid(columns: [GridItem(.flexible(), spacing: 12), GridItem(.flexible(), spacing: 12)], spacing: 12) {
                cpuTile
                memoryTile
                diskTile
                batteryTile
            }
            if let error = overview.lastError {
                Text("实时状态暂不可用：\(error)")
                    .font(.system(size: 11))
                    .foregroundStyle(HomeTheme.red)
            }
        }
    }

    private var macSubtitle: String {
        guard let s = overview.stats else { return "等待实时数据" }
        var parts: [String] = []
        if let m = s.macModelName, !m.isEmpty { parts.append(m) }
        if let chip = s.chip, !chip.isEmpty, chip != "—" { parts.append(chip) }
        if let os = s.osver, !os.isEmpty { parts.append("macOS \(os)") }
        return parts.isEmpty ? "等待实时数据" : parts.joined(separator: " · ")
    }

    private var cpuTile: some View {
        let cpu = overview.stats?.cpu
        let load = overview.stats?.load?.first
        let detail: String
        if let load = load {
            detail = String(format: "1 分钟负载 %.2f", load)
        } else {
            detail = cpu == nil ? "等待数据" : "实时采样"
        }
        return HomeMetricTile(
            title: "CPU",
            icon: "cpu",
            value: percent(cpu),
            unit: "%",
            detail: detail,
            color: HomeTheme.blue,
            progress: clamp((cpu ?? 0) / 100),
            spark: overview.stats?.cpuHist
        )
    }

    private var memoryTile: some View {
        let mem = overview.stats?.mem
        let detail: String
        if let mem = mem, let total = mem.total, total > 0 {
            detail = "\(gb(mem.used)) / \(gb(mem.total)) GB"
        } else {
            detail = mem == nil ? "等待数据" : "实时采样"
        }
        return HomeMetricTile(
            title: "内存",
            icon: "memorychip",
            value: percent(mem?.pct),
            unit: "%",
            detail: detail,
            color: HomeTheme.mauve,
            progress: clamp((mem?.pct ?? 0) / 100),
            spark: nil
        )
    }

    private var diskTile: some View {
        let disk = overview.stats?.disk
        let detail: String
        if let disk = disk {
            detail = "已用 \(gb(disk.used)) · 剩余 \(gb(disk.avail)) GB"
        } else {
            detail = "等待数据"
        }
        return HomeMetricTile(
            title: "硬盘",
            icon: "internaldrive",
            value: percent(disk?.pct),
            unit: "%",
            detail: detail,
            color: HomeTheme.peach,
            progress: clamp((disk?.pct ?? 0) / 100),
            spark: nil
        )
    }

    private var batteryTile: some View {
        let battery = overview.stats?.battery
        let detail: String
        if let battery = battery {
            detail = (battery.ac ?? false) ? "外接电源" : "使用电池"
        } else {
            detail = "等待数据"
        }
        return HomeMetricTile(
            title: "电池",
            icon: "battery.75",
            value: percent(battery?.pct),
            unit: "%",
            detail: detail,
            color: HomeTheme.pink,
            progress: clamp((battery?.pct ?? 0) / 100),
            spark: nil
        )
    }

    // MARK: 手机 / 局域网 / 工具

    private var phoneCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            cardHeader("手机连接", icon: "iphone", trailing: overview.stats?.phone == nil ? "等待中" : "已登记")
            if let phone = overview.stats?.phone {
                HStack(spacing: 12) {
                    ZStack {
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .fill(LinearGradient(colors: [HomeTheme.mint.opacity(0.25), HomeTheme.cyan.opacity(0.12)], startPoint: .topLeading, endPoint: .bottomTrailing))
                            .frame(width: 42, height: 42)
                        Image(systemName: "iphone")
                            .font(.system(size: 18, weight: .medium))
                            .foregroundStyle(HomeTheme.green)
                    }
                    VStack(alignment: .leading, spacing: 3) {
                        Text(phone.model ?? "iPhone")
                            .font(.system(size: 15, weight: .semibold, design: .rounded))
                            .foregroundStyle(HomeTheme.ink)
                        Text(phoneDetail(phone))
                            .font(.system(size: 10.5))
                            .foregroundStyle(HomeTheme.sub)
                            .lineLimit(1)
                    }
                    Spacer(minLength: 0)
                }
                if let at = phone.at {
                    HStack(spacing: 5) {
                        Image(systemName: "clock").font(.system(size: 9.5))
                        Text("最近登记")
                        Text(Date(timeIntervalSince1970: at / 1000), format: .dateTime.hour().minute())
                    }
                    .font(.system(size: 10.5))
                    .foregroundStyle(HomeTheme.faint)
                }
                Text("数据线通过 usb-sync 读写手机 Documents；也可在手机端设置切到「同一网络」。")
                    .font(.system(size: 10.5))
                    .foregroundStyle(HomeTheme.sub)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                VStack(alignment: .leading, spacing: 5) {
                    Text("等待手机连接")
                        .font(.system(size: 15, weight: .semibold, design: .rounded))
                        .foregroundStyle(HomeTheme.ink)
                    Text("用数据线连接并解锁 iPhone，usb-sync 会自动登记设备；或在手机端设置切到「同一网络」。")
                        .font(.system(size: 10.5))
                        .foregroundStyle(HomeTheme.sub)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .homeCard(padding: 18)
    }

    private var lanCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 7) {
                Image(systemName: "wifi")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(HomeTheme.cyan)
                Text("同一网络连接")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(HomeTheme.ink)
                Spacer()
                Toggle("", isOn: Binding(
                    get: { model.allowLAN },
                    set: { model.setAllowLAN($0) }
                ))
                .labelsHidden()
                .toggleStyle(.switch)
                .controlSize(.mini)
                .disabled(model.busy)
            }
            if model.allowLAN {
                HStack(spacing: 8) {
                    Text("Mac 地址")
                        .font(.system(size: 10.5))
                        .foregroundStyle(HomeTheme.faint)
                    Text("\(lanAddress):\(String(Axiom.port))")
                        .font(.system(size: 12, weight: .medium, design: .monospaced))
                        .foregroundStyle(HomeTheme.ink)
                        .textSelection(.enabled)
                    Spacer(minLength: 0)
                    Button("复制") { copyText("\(lanAddress):\(Axiom.port)", feedback: "地址已复制。") }
                        .buttonStyle(AxiomButtonStyle(kind: .secondary, compact: true))
                }
                if !model.lanToken.isEmpty {
                    HStack(spacing: 8) {
                        Text("访问令牌")
                            .font(.system(size: 10.5))
                            .foregroundStyle(HomeTheme.faint)
                        Text(maskedToken(model.lanToken))
                            .font(.system(size: 11.5, design: .monospaced))
                            .foregroundStyle(HomeTheme.sub)
                        Spacer(minLength: 0)
                        Button("复制令牌") { model.copyLanToken() }
                            .buttonStyle(AxiomButtonStyle(kind: .secondary, compact: true))
                    }
                }
                if model.agent.present && !model.agent.owned {
                    Text("当前 LaunchAgent 由其它安装管理，需在其 plist 里手动加入 PANEL_BIND 与 PANEL_TOKEN。")
                        .font(.system(size: 10.5))
                        .foregroundStyle(HomeTheme.yellow)
                        .fixedSize(horizontal: false, vertical: true)
                } else {
                    Text("在 iPhone 的「连接设置」选择「同一网络」，填入上面地址与令牌。")
                        .font(.system(size: 10.5))
                        .foregroundStyle(HomeTheme.sub)
                        .fixedSize(horizontal: false, vertical: true)
                }
            } else {
                Text("默认只监听本机 127.0.0.1。打开后，同一 Wi-Fi 下的 iPhone 可以直连读取并控制。")
                    .font(.system(size: 10.5))
                    .foregroundStyle(HomeTheme.sub)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .homeCard(padding: 18)
    }

    private var toolsCard: some View {
        VStack(alignment: .leading, spacing: 13) {
            cardHeader("自启动与工具", icon: "switch.2")
            HStack(alignment: .center, spacing: 10) {
                VStack(alignment: .leading, spacing: 3) {
                    Text("开机自启动")
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundStyle(HomeTheme.ink)
                    Text(agentSummary)
                        .font(.system(size: 10.5))
                        .foregroundStyle(HomeTheme.faint)
                }
                Spacer(minLength: 0)
                if model.agent.present {
                    Button("移除") { model.removeAutostart() }
                        .buttonStyle(AxiomButtonStyle(kind: .secondary, compact: true))
                        .disabled(!model.agent.owned || model.busy)
                        .opacity((!model.agent.owned || model.busy) ? 0.42 : 1)
                } else {
                    Button("启用") { model.enableAutostart() }
                        .buttonStyle(AxiomButtonStyle(kind: .secondary, compact: true))
                        .disabled(model.busy)
                        .opacity(model.busy ? 0.42 : 1)
                }
            }
            Rectangle()
                .fill(HomeTheme.surface1.opacity(0.85))
                .frame(height: 1)
            LazyVGrid(columns: [GridItem(.flexible(), spacing: 8), GridItem(.flexible(), spacing: 8)], spacing: 8) {
                toolButton("服务日志", icon: "doc.text") { model.openLog() }
                toolButton("GitHub 仓库", icon: "chevron.left.forwardslash.chevron.right") { model.openRepository() }
                toolButton("刷新数据", icon: "arrow.triangle.2.circlepath") { overview.fetch() }
                toolButton("退出应用", icon: "power", kind: .danger) { model.quit() }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .homeCard(padding: 18)
    }

    private var footer: some View {
        HStack(spacing: 8) {
            Text("AXIOM 桌搭监控台 · v\(Axiom.appVersion)")
                .font(.system(size: 10.5, weight: .medium))
                .foregroundStyle(HomeTheme.faint)
            Spacer()
            Text("本地服务 127.0.0.1:\(String(Axiom.port)) · 数据只在你的设备间流动")
                .font(.system(size: 10.5))
                .foregroundStyle(HomeTheme.faint)
        }
        .padding(.top, 2)
    }

    // MARK: 小组件

    private func cardHeader(_ title: String, icon: String, trailing: String? = nil) -> some View {
        HStack(spacing: 7) {
            Image(systemName: icon)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(HomeTheme.cyan)
            Text(title)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(HomeTheme.ink)
            Spacer()
            if let trailing = trailing {
                Text(trailing)
                    .font(.system(size: 10.5))
                    .foregroundStyle(HomeTheme.faint)
            }
        }
    }

    private func actionButton(_ title: String, icon: String, kind: AxiomButtonStyle.Kind, disabled: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, systemImage: icon)
        }
        .buttonStyle(AxiomButtonStyle(kind: kind))
        .disabled(disabled)
        .opacity(disabled ? 0.42 : 1)
    }

    private func toolButton(_ title: String, icon: String, kind: AxiomButtonStyle.Kind = .secondary, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, systemImage: icon)
                .frame(maxWidth: .infinity)
        }
        .buttonStyle(AxiomButtonStyle(kind: kind, compact: true))
    }

    private var lanAddress: String {
        if let ip = overview.stats?.lanIp, !ip.isEmpty { return ip }
        return ServiceModel.localIPv4()
    }

    private var agentSummary: String {
        if model.agent.present {
            return model.agent.owned ? "已启用 · 由本 App 管理" : "已启用 · 由其它安装管理"
        }
        return "未启用"
    }

    private func phoneDetail(_ phone: HomeStats.Phone) -> String {
        var parts: [String] = []
        if let id = phone.identifier, !id.isEmpty { parts.append(id) }
        if let os = phone.os, !os.isEmpty { parts.append(os) }
        if parts.isEmpty, let name = phone.name, !name.isEmpty { parts.append(name) }
        return parts.joined(separator: " · ")
    }

    private func maskedToken(_ token: String) -> String {
        guard token.count > 8 else { return String(repeating: "•", count: token.count) }
        return "\(token.prefix(4))••••••\(token.suffix(4))"
    }

    private func copyText(_ text: String, feedback: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        model.feedback = feedback
    }

    private func percent(_ value: Double?) -> String {
        guard let value = value else { return "—" }
        return String(format: "%.0f", value)
    }

    private func gb(_ bytes: Double?) -> String {
        guard let bytes = bytes, bytes > 0 else { return "—" }
        return String(format: "%.1f", bytes / 1_073_741_824)
    }

    private func clamp(_ value: Double) -> Double {
        min(max(value, 0), 1)
    }
}

// MARK: - 玻璃卡片

private extension View {
    func homeCard(padding: CGFloat = 22, radius: CGFloat = HomeTheme.radius) -> some View {
        self
            .padding(padding)
            .background {
                ZStack {
                    RoundedRectangle(cornerRadius: radius, style: .continuous)
                        .fill(.ultraThinMaterial)
                    RoundedRectangle(cornerRadius: radius, style: .continuous)
                        .fill(LinearGradient(
                            colors: [HomeTheme.surface0.opacity(0.74), HomeTheme.base.opacity(0.62)],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        ))
                }
            }
            .overlay {
                RoundedRectangle(cornerRadius: radius, style: .continuous)
                    .strokeBorder(LinearGradient(
                        colors: [HomeTheme.subtext1.opacity(0.30), HomeTheme.surface1.opacity(0.38)],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    ), lineWidth: 1)
            }
            .shadow(color: Color.black.opacity(0.42), radius: 22, x: 0, y: 12)
    }
}

// MARK: - 指标卡片

struct HomeMetricTile: View {
    let title: String
    let icon: String
    let value: String
    let unit: String
    let detail: String
    let color: Color
    let progress: Double
    let spark: [Double]?

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack(alignment: .center, spacing: 6) {
                Image(systemName: icon)
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundStyle(color)
                Text(title)
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(HomeTheme.sub)
                Spacer(minLength: 6)
                if let spark = spark, spark.count > 1 {
                    HomeSparkline(values: Array(spark.suffix(28)), color: color)
                        .frame(width: 68, height: 22)
                }
            }
            HStack(alignment: .firstTextBaseline, spacing: 3) {
                Text(value)
                    .font(.system(size: 27, weight: .medium, design: .rounded))
                    .monospacedDigit()
                    .foregroundStyle(HomeTheme.ink)
                Text(unit)
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(HomeTheme.sub)
                Spacer(minLength: 0)
            }
            Text(detail)
                .font(.system(size: 10.5))
                .foregroundStyle(HomeTheme.faint)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule().fill(HomeTheme.surface1.opacity(0.85))
                    Capsule()
                        .fill(LinearGradient(colors: [color.opacity(0.72), color], startPoint: .leading, endPoint: .trailing))
                        .frame(width: max(4, geo.size.width * CGFloat(min(max(progress, 0), 1))))
                }
            }
            .frame(height: 4)
        }
        .padding(16)
        .frame(maxWidth: .infinity, minHeight: 122, alignment: .topLeading)
        .homeCard(padding: 0, radius: 20)
    }
}

struct HomeSparkline: View {
    let values: [Double]
    let color: Color

    var body: some View {
        GeometryReader { geo in
            let points = normalizedPoints(in: geo.size)
            ZStack {
                if points.count > 1 {
                    Path { path in
                        path.move(to: points[0])
                        for p in points.dropFirst() { path.addLine(to: p) }
                    }
                    .stroke(color.opacity(0.85), style: StrokeStyle(lineWidth: 1.6, lineCap: .round, lineJoin: .round))
                }
            }
        }
    }

    private func normalizedPoints(in size: CGSize) -> [CGPoint] {
        guard values.count > 1 else { return [] }
        let lo = values.min() ?? 0
        let hi = values.max() ?? 1
        let span = max(hi - lo, 0.001)
        return values.enumerated().map { idx, val in
            let x = size.width * CGFloat(idx) / CGFloat(values.count - 1)
            let y = size.height * (1 - CGFloat((val - lo) / span))
            return CGPoint(x: x, y: min(max(y, 0), size.height))
        }
    }
}

// MARK: - 按钮样式

struct AxiomButtonStyle: ButtonStyle {
    enum Kind { case primary, secondary, ghost, danger }

    var kind: Kind = .secondary
    var compact: Bool = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: compact ? 11 : 12.5, weight: .semibold))
            .foregroundStyle(foreground)
            .padding(.horizontal, compact ? 9 : 13)
            .padding(.vertical, compact ? 7 : 8)
            .frame(maxWidth: compact ? .infinity : nil, alignment: .center)
            .background { surface }
            .overlay { stroke }
            .opacity(configuration.isPressed ? 0.82 : 1)
            .scaleEffect(configuration.isPressed ? 0.975 : 1)
            .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
    }

    private var foreground: Color {
        switch kind {
        case .primary: return HomeTheme.crust
        case .secondary, .ghost: return HomeTheme.ink
        case .danger: return HomeTheme.red
        }
    }

    @ViewBuilder
    private var surface: some View {
        switch kind {
        case .primary:
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(LinearGradient(colors: [HomeTheme.blue, HomeTheme.mauve], startPoint: .leading, endPoint: .trailing))
                .shadow(color: HomeTheme.blue.opacity(0.28), radius: 10, x: 0, y: 5)
        case .secondary:
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(HomeTheme.surface0.opacity(0.72))
        case .ghost:
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(Color.clear)
        case .danger:
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(HomeTheme.red.opacity(0.12))
        }
    }

    @ViewBuilder
    private var stroke: some View {
        switch kind {
        case .primary, .ghost:
            EmptyView()
        case .secondary:
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .stroke(HomeTheme.subtext1.opacity(0.20), lineWidth: 1)
        case .danger:
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .stroke(HomeTheme.red.opacity(0.28), lineWidth: 1)
        }
    }
}
