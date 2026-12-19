import SwiftUI
import UIKit
import Combine

// MARK: - 第 3 页：系统控制

struct ControlPage: View {
    @ObservedObject var store: PanelStore
    @ObservedObject private var theme = ThemeManager.shared
    @State private var volume: Double = 38
    @State private var brightness: Double = 50
    @State private var muted: Bool = false
    @State private var dragging = false
    @State private var lastLiveAt: Double = 0
    @State private var showPicker = false
    /// 常用应用（最多 12 个）存 bundle id，用「|」拼接
    @AppStorage("quickBids") private var quickRaw = ""

    var body: some View {
        GeometryReader { geo in
            let landscape = geo.size.width > geo.size.height
            let pad: CGFloat = landscape ? 22 : 20

            VStack(alignment: .leading, spacing: landscape ? 12 : 14) {
                header(landscape: landscape)

                if landscape {
                    // 第一行保持控件原本的自然高度；
                    // 第二行吃满剩余高度，底边仍由 pagePadding 与第一页对齐。
                    GeometryReader { inner in
                        let gap: CGFloat = 12

                        VStack(spacing: gap) {
                            HStack(alignment: .top, spacing: 14) {
                                slider(title: "音量", value: $volume, icon: "speaker.wave.2.fill") { v in
                                    store.send(["t": "ctl", "id": "volume", "v": Int(v)])
                                }
                                .frame(maxWidth: .infinity)

                                slider(title: "屏幕亮度", value: $brightness, icon: "sun.max.fill") { v in
                                    store.send(["t": "ctl", "id": "brightness", "v": Int(v / 100 * 100)])
                                }
                                .frame(maxWidth: .infinity)

                                muteCard().frame(width: 150)
                            }

                            HStack(alignment: .top, spacing: 14) {
                                quickApps(landscape: true, fill: true)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                miniStats(fill: true)
                                    .frame(width: 300)
                            }
                            .frame(maxHeight: .infinity, alignment: .top)
                        }
                        .frame(width: inner.size.width, height: inner.size.height, alignment: .top)
                    }
                    .frame(maxHeight: .infinity)
                } else {
                    slider(title: "音量", value: $volume, icon: "speaker.wave.2.fill") { v in
                        store.send(["t": "ctl", "id": "volume", "v": Int(v)])
                    }

                    slider(title: "屏幕亮度", value: $brightness, icon: "sun.max.fill") { v in
                        store.send(["t": "ctl", "id": "brightness", "v": Int(v / 100 * 100)])
                    }

                    muteCard()
                    quickApps(landscape: false)
                    miniStats()
                    Spacer(minLength: 0)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .pagePadding(pad)
        }
        .onAppear {
            sync()
            if ProcessInfo.processInfo.arguments.contains("--picker") { showPicker = true }
        }
        .onChange(of: store.controls?.volume) { _, _ in sync() }
        .onChange(of: store.controls?.brightness) { _, _ in sync() }
        .onChange(of: store.controls?.muted) { _, _ in sync() }
        .onChange(of: volume) { _, v in if dragging { liveCtl("volume", v) } }
        .onChange(of: brightness) { _, v in if dragging { liveCtl("brightness", v) } }
        .sheet(isPresented: $showPicker) {
            QuickAppPicker(store: store, selected: quickBids) { ids in
                quickRaw = ids.joined(separator: "|")
            }
            .preferredColorScheme(.dark)
        }
    }

    // MARK: 常用应用（最多 12 个，自定义）

    private var quickBids: [String] {
        quickRaw.split(separator: "|").map(String.init).filter { !$0.isEmpty }
    }

    /// 已保存的按保存顺序展示；还没保存过就默认取应用列表前 12 个。
    private var quickAppsList: [AppItem] {
        let map = Dictionary(uniqueKeysWithValues: store.apps.map { ($0.bid, $0) })
        let picked = quickBids.compactMap { map[$0] }
        return Array((picked.isEmpty ? Array(store.apps.prefix(12)) : picked).prefix(12))
    }

    private func quickApps(landscape: Bool, fill: Bool = false) -> some View {
        let cols = landscape ? 6 : 3
        let list = quickAppsList
        return VStack(alignment: .leading, spacing: landscape ? 6 : 10) {
            HStack(spacing: 6) {
                Label("常用应用", systemImage: "square.grid.2x2.fill")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(T.dim)
                Spacer(minLength: 6)
                Button {
                    showPicker = true
                } label: {
                    HStack(spacing: 3) {
                        Text("编辑").font(.system(size: 11, weight: .medium))
                        Image(systemName: "chevron.right").font(.system(size: 8, weight: .bold))
                    }
                    .foregroundStyle(T.text)
                }
                .nativeGlassButtonStyle()
                .controlSize(.mini)
                .tint(T.text)
            }

            if landscape {
                // 横屏 12 个栏位：6 列 × 2 行，每格等宽居中。
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 2), count: cols),
                          spacing: 6) {
                    ForEach(0..<12, id: \.self) { i in
                        if i < list.count { quickSlot(list[i], landscape: true) }
                        else { addSlot(true) }
                    }
                }
                .frame(maxWidth: .infinity)
            } else {
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: cols), spacing: 10) {
                    ForEach(0..<12, id: \.self) { i in
                        if i < list.count { quickSlot(list[i], landscape: false) }
                        else { addSlot(false) }
                    }
                }
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, landscape ? 12 : 14)
        .frame(maxHeight: fill ? .infinity : nil, alignment: .top)
        .glassPanel(20)
    }

    private func addSlot(_ landscape: Bool) -> some View {
        Button { showPicker = true } label: {
            VStack(spacing: landscape ? 2 : 5) {
                RoundedRectangle(cornerRadius: 11, style: .continuous)
                    .strokeBorder(style: StrokeStyle(lineWidth: 1, dash: [4, 3]))
                    .foregroundStyle(T.overlay1)
                    .frame(width: landscape ? 36 : 52, height: landscape ? 36 : 52)
                    .overlay(Image(systemName: "plus")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(T.faint))
                Text("添加").font(.system(size: landscape ? 8 : 9)).foregroundStyle(T.faint)
            }
        }
        .buttonStyle(.plain)
    }

    private func quickSlot(_ app: AppItem, landscape: Bool) -> some View {
        Button {
            store.send(["t": "app", "bid": app.bid])
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
        } label: {
            VStack(spacing: landscape ? 2 : 5) {
                Group {
                    if let img = store.icons[app.bid] {
                        Image(uiImage: img).resizable().scaledToFit()
                    } else {
                        RoundedRectangle(cornerRadius: 10).fill(T.surface0.opacity(0.75))
                            .overlay(Image(systemName: "app.dashed").font(.system(size: 12)).foregroundStyle(T.faint))
                    }
                }
                .frame(width: landscape ? 36 : 52, height: landscape ? 36 : 52)
                .clipShape(RoundedRectangle(cornerRadius: landscape ? 10 : 12, style: .continuous))

                Text(app.name)
                    .font(.system(size: landscape ? 8 : 9.5))
                    .foregroundStyle(T.text.opacity(0.9))
                    .multilineTextAlignment(.center)
                    .lineLimit(landscape ? 2 : 1)
                    .frame(height: landscape ? 18 : 12, alignment: .top)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .buttonStyle(.plain)
    }

    /// 拖动过程中就连续发给 Mac（约 8 次/秒），而不是等松手才发一次。
    private func liveCtl(_ id: String, _ v: Double) {
        let now = CFAbsoluteTimeGetCurrent()
        guard now - lastLiveAt > 0.05 else { return }
        lastLiveAt = now
        store.send(["t": "ctl", "id": id, "v": Int(v)])
    }

    private func header(landscape: Bool) -> some View {
        HStack(alignment: .top) {
            HStack(spacing: 8) {
                LinkChip(store: store)
                SettingsButton(store: store)
            }
            Spacer()
            VStack(alignment: .trailing, spacing: 1) {
                Text(Date(), format: .dateTime.hour().minute())
                    .font(.system(size: landscape ? 34 : 40, weight: .light, design: .rounded))
                    .monospacedDigit()
                    .foregroundStyle(T.text)
                Text(Date(), format: .dateTime.month().day().weekday(.wide))
                    .font(.system(size: 12)).foregroundStyle(T.dim)
            }
        }
    }

    private func muteCard(fill: Bool = false) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Label("静音", systemImage: muted ? "speaker.slash.fill" : "speaker.wave.2.fill")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(T.dim)
                Spacer()
                Text(muted ? "开" : "关")
                    .font(.system(size: 16, weight: .semibold, design: .rounded))
                    .monospacedDigit()
                    .foregroundStyle(T.text)
            }
            // 用自定义 Binding：只有用户拨动开关才下发命令；
            // sync() 从 Mac 同步状态时只改本地 muted，不会把旧值回传给 Mac。
            Toggle("", isOn: Binding(
                get: { muted },
                set: { v in
                    muted = v
                    store.send(["t": "ctl", "id": "mute", "v": v ? 1 : 0])
                }
            ))
                .labelsHidden()
                .tint(T.blue)
        }
        .padding(16)
        .frame(maxHeight: fill ? .infinity : nil, alignment: .center)
        .glassPanel(20)
    }

    private func sync() {
        guard !dragging, let c = store.controls else { return }
        if let v = c.volume { volume = v }
        if let b = c.brightness { brightness = Double(b) }
        if let m = c.muted { muted = m }
    }

    private func slider(title: String, value: Binding<Double>, icon: String, fill: Bool = false, onCommit: @escaping (Double) -> Void) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label(title, systemImage: icon).font(.system(size: 13, weight: .medium)).foregroundStyle(T.dim)
                Spacer()
                Text("\(Int(value.wrappedValue))%")
                    .font(.system(size: 16, weight: .semibold, design: .rounded))
                    .monospacedDigit()
                    .foregroundStyle(T.text)
            }
            Slider(value: value, in: 0...100, step: 1) { editing in
                dragging = editing
                if !editing { onCommit(value.wrappedValue) }
            }
            .tint(T.blue)
        }
        .padding(16)
        .frame(maxHeight: fill ? .infinity : nil, alignment: .center)
        .glassPanel(20)
    }

    @ViewBuilder
    private func miniStats(fill: Bool = false) -> some View {
        let netBytes = (store.stats?.net?.rx ?? 0) + (store.stats?.net?.tx ?? 0)
        let cpu = store.stats?.cpu ?? 0
        let mem = store.stats?.mem?.pct ?? 0
        let batt = store.stats?.battery?.pct ?? 0
        let rate = MetricFormat.rateParts(netBytes)
        let netCeiling = netRingCeiling(history: store.stats?.netHist ?? [], current: netBytes)

        LazyVGrid(
            columns: [
                GridItem(.flexible(), spacing: 8),
                GridItem(.flexible())
            ],
            spacing: 6
        ) {
                MetricRing(title: "CPU", value: "\(Int(cpu))%", progress: cpu / 100, color: T.blue)
                MetricRing(title: "内存", value: "\(Int(mem))%", progress: mem / 100, color: T.mauve)
                MetricRing(title: "网络", value: rate.value, unit: rate.unit,
                           progress: netBytes / netCeiling, color: T.green)
                MetricRing(title: "电量", value: "\(Int(batt))%", progress: batt / 100, color: T.pink)
        }
        .padding(8)
        .frame(maxWidth: .infinity, maxHeight: fill ? .infinity : nil, alignment: .center)
        .glassPanel(20)
    }

    /// 网络圆环动态封顶：取当前值与历史峰的 1.15 倍，再向上取整到易读档位。
    private static let netCeilingsMB: [Double] = [1, 2, 5, 10, 20, 50, 100, 200, 500, 1000]

    private func netRingCeiling(history: [Double], current: Double) -> Double {
        let peak = max(current, history.max() ?? 0)
        let needed = max(peak * 1.15, 1_048_576)
        let mb = Self.netCeilingsMB.first { $0 * 1_048_576 >= needed }
            ?? Self.netCeilingsMB[Self.netCeilingsMB.count - 1]
        return mb * 1_048_576
    }
}

// MARK: - 圆环指标

/// 噪点轨道 + 点阵圆环：激活点从 12 点方向起逆时针铺开，
/// 两端带短刻度线；中心显示数据名称与放大的数值（速率拆成数值 + 小单位）。
private struct MetricRing: View {
    let title: String
    let value: String
    var unit: String? = nil
    let progress: Double
    let color: Color

    private let size: CGFloat = 70
    private let dotCount = 36
    private let dotSize: CGFloat = 2.9

    private var clampedProgress: Double {
        min(max(progress, 0), 1)
    }

    var body: some View {
        ZStack {
            RingNoise(size: size)

            ForEach(0..<dotCount, id: \.self) { i in
                let active = Double(i) / Double(dotCount) < clampedProgress
                Circle()
                    .fill(active ? color : T.overlay1.opacity(0.65))
                    .frame(width: dotSize, height: dotSize)
                    .offset(y: -(size - dotSize) / 2)
                    // 负角度 = 从 12 点方向起逆时针排列。
                    .rotationEffect(.degrees(-Double(i) / Double(dotCount) * 360))
            }

            // 弧两端（12 点起点 + 当前进度终点）的短刻度线。
            ForEach(0..<2, id: \.self) { i in
                Capsule()
                    .fill(T.text.opacity(0.85))
                    .frame(width: 1.6, height: 8)
                    .offset(y: -(size / 2 - 4))
                    .rotationEffect(.degrees(i == 0 ? 0 : -clampedProgress * 360))
            }

            VStack(spacing: 0) {
                Text(title)
                    .font(.system(size: 9, weight: .medium))
                    .foregroundStyle(T.dim)
                    .lineLimit(1)
                if let unit {
                    HStack(alignment: .firstTextBaseline, spacing: 1.5) {
                        Text(value)
                            .font(.system(size: 18, weight: .semibold, design: .rounded))
                            .monospacedDigit()
                            .foregroundStyle(T.text)
                        Text(unit)
                            .font(.system(size: 8.5, weight: .medium))
                            .foregroundStyle(T.dim)
                    }
                    .lineLimit(1)
                    .minimumScaleFactor(0.65)
                } else {
                    Text(value)
                        .font(.system(size: 18, weight: .semibold, design: .rounded))
                        .monospacedDigit()
                        .foregroundStyle(T.text)
                        .lineLimit(1)
                        .minimumScaleFactor(0.65)
                }
            }
            .frame(maxWidth: size - 16)
        }
        .frame(width: size, height: size)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(title)
        .accessibilityValue(unit.map { "\(value) \($0)" } ?? value)
    }
}

/// 圆环底部的细颗粒噪点轨道。全部使用当前主题的 T.text / T.overlay1，
/// 固定伪随机种子保证每帧纹理稳定，不引入额外配色。
private struct RingNoise: View {
    let size: CGFloat

    var body: some View {
        Canvas { context, _ in
            let center = CGPoint(x: size / 2, y: size / 2)
            let inner = size / 2 - 8.6
            let outer = size / 2 - 2.0
            let bandRadius = (inner + outer) / 2
            let bandWidth = outer - inner

            let bandRect = CGRect(x: center.x - bandRadius, y: center.y - bandRadius,
                                  width: bandRadius * 2, height: bandRadius * 2)
            context.stroke(Path(ellipseIn: bandRect),
                           with: .color(T.overlay1.opacity(0.24)),
                           lineWidth: bandWidth)

            var seed: UInt64 = 0x9E3779B97F4A7C15
            for _ in 0..<260 {
                seed = seed &* 6364136223846793005 &+ 1442695040888963407
                let angle = Double(seed >> 32) / 4_294_967_296.0 * Double.pi * 2
                seed = seed &* 6364136223846793005 &+ 1442695040888963407
                let radial = Double(seed >> 32) / 4_294_967_296.0
                seed = seed &* 6364136223846793005 &+ 1442695040888963407
                let grain = Double(seed >> 32) / 4_294_967_296.0
                seed = seed &* 6364136223846793005 &+ 1442695040888963407
                let tone = Double(seed >> 32) / 4_294_967_296.0

                let radius = inner + (outer - inner) * radial
                let dot = 0.5 + grain * 0.85
                let point = CGPoint(x: center.x + cos(angle) * radius,
                                    y: center.y + sin(angle) * radius)
                let rect = CGRect(x: point.x - dot / 2, y: point.y - dot / 2,
                                  width: dot, height: dot)
                let base = tone > 0.5 ? T.text : T.overlay1
                context.fill(Path(ellipseIn: rect),
                             with: .color(base.opacity(0.07 + grain * 0.18)))
            }
        }
        .frame(width: size, height: size)
        .allowsHitTesting(false)
    }
}
