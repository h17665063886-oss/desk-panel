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
    /// 常用应用（最多 6 个）存 bundle id，用「|」拼接
    @AppStorage("quickBids") private var quickRaw = ""

    var body: some View {
        GeometryReader { geo in
            let landscape = geo.size.width > geo.size.height
            let pad: CGFloat = landscape ? 22 : 20

            VStack(alignment: .leading, spacing: landscape ? 12 : 14) {
                header(landscape: landscape)

                if landscape {
                    // 标题下方直接铺开五个内容块，占满剩余高度；
                    // 底边由 pagePadding 的底部内边距决定，与第一页保持一致。
                    GeometryReader { inner in
                        let gap: CGFloat = 12
                        let row2H = min(max(146, inner.size.height * 0.5),
                                        max(120, inner.size.height - gap - 84))
                        let row1H = max(84, inner.size.height - row2H - gap)

                        VStack(spacing: gap) {
                            HStack(alignment: .top, spacing: 14) {
                                slider(title: "音量", value: $volume, icon: "speaker.wave.2.fill", fill: true) { v in
                                    store.send(["t": "ctl", "id": "volume", "v": Int(v)])
                                }
                                .frame(maxWidth: .infinity)

                                slider(title: "屏幕亮度", value: $brightness, icon: "sun.max.fill", fill: true) { v in
                                    store.send(["t": "ctl", "id": "brightness", "v": Int(v / 100 * 100)])
                                }
                                .frame(maxWidth: .infinity)

                                muteCard(fill: true).frame(width: 150)
                            }
                            .frame(height: row1H)

                            HStack(alignment: .top, spacing: 14) {
                                quickApps(landscape: true, fill: true)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                miniStats(fill: true)
                                    .frame(width: 300)
                            }
                            .frame(height: row2H)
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

    // MARK: 常用应用（最多 6 个，自定义）

    private var quickBids: [String] {
        quickRaw.split(separator: "|").map(String.init).filter { !$0.isEmpty }
    }

    /// 已保存的按保存顺序展示；还没保存过就默认取应用列表前 6 个。
    private var quickAppsList: [AppItem] {
        let map = Dictionary(uniqueKeysWithValues: store.apps.map { ($0.bid, $0) })
        let picked = quickBids.compactMap { map[$0] }
        return Array((picked.isEmpty ? Array(store.apps.prefix(6)) : picked).prefix(6))
    }

    private func quickApps(landscape: Bool, fill: Bool = false) -> some View {
        let cols = landscape ? 6 : 3
        let list = quickAppsList
        return VStack(alignment: .leading, spacing: 10) {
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
                // 六格等分整行：每格 maxWidth 无限，左右留白自然一致
                HStack(spacing: 0) {
                    ForEach(0..<6, id: \.self) { i in
                        Group {
                            if i < list.count { quickSlot(list[i], landscape: true) }
                            else { addSlot(true) }
                        }
                        .frame(maxWidth: .infinity)
                    }
                }
                .frame(maxWidth: .infinity)
                .frame(height: 78)
            } else {
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: cols), spacing: 10) {
                    ForEach(0..<6, id: \.self) { i in
                        if i < list.count { quickSlot(list[i], landscape: false) }
                        else { addSlot(false) }
                    }
                }
            }
        }
        .padding(14)
        .frame(maxHeight: fill ? .infinity : nil)
        .glassPanel(20)
    }

    private func addSlot(_ landscape: Bool) -> some View {
        Button { showPicker = true } label: {
            VStack(spacing: 5) {
                RoundedRectangle(cornerRadius: 11, style: .continuous)
                    .strokeBorder(style: StrokeStyle(lineWidth: 1, dash: [4, 3]))
                    .foregroundStyle(T.overlay1)
                    .frame(width: landscape ? 48 : 52, height: landscape ? 48 : 52)
                    .overlay(Image(systemName: "plus")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(T.faint))
                Text("添加").font(.system(size: 9)).foregroundStyle(T.faint)
            }
        }
        .buttonStyle(.plain)
    }

    private func quickSlot(_ app: AppItem, landscape: Bool) -> some View {
        Button {
            store.send(["t": "app", "bid": app.bid])
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
        } label: {
            VStack(spacing: 5) {
                Group {
                    if let img = store.icons[app.bid] {
                        Image(uiImage: img).resizable().scaledToFit()
                    } else {
                        RoundedRectangle(cornerRadius: 10).fill(T.surface0.opacity(0.75))
                            .overlay(Image(systemName: "app.dashed").font(.system(size: 12)).foregroundStyle(T.faint))
                    }
                }
                .frame(width: landscape ? 48 : 52, height: landscape ? 48 : 52)
                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))

                Text(app.name)
                    .font(.system(size: landscape ? 8.5 : 9.5))
                    .foregroundStyle(T.text.opacity(0.9))
                    .multilineTextAlignment(.center)
                    .lineLimit(landscape ? 2 : 1)
                    .frame(height: landscape ? 22 : 12, alignment: .top)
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
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 8) {
                    LinkChip(store: store)
                    SettingsButton(store: store)
                }
                Text("系统控制").font(.system(size: landscape ? 24 : 26, weight: .semibold)).foregroundStyle(T.text)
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
        VStack(spacing: 8) {
            miniRow("CPU", "\(Int(store.stats?.cpu ?? 0))%", (store.stats?.cpu ?? 0) / 100, T.blue)
            miniRow("内存", "\(Int(store.stats?.mem?.pct ?? 0))%", (store.stats?.mem?.pct ?? 0) / 100, T.mauve)
            miniRow("网络", MetricFormat.rateText(netBytes), min(netBytes / 5_000_000, 1), T.green)
        }
        .padding(14)
        .frame(maxWidth: .infinity, maxHeight: fill ? .infinity : nil)
        .glassPanel(20)
    }

    private func miniRow(_ label: String, _ value: String, _ pct: Double, _ color: Color) -> some View {
        HStack(spacing: 8) {
            Text(label).font(.system(size: 11.5)).foregroundStyle(T.dim).frame(width: 34, alignment: .leading)
            ProgressView(value: min(max(pct, 0), 1))
                .progressViewStyle(.linear)
                .tint(color)
                .frame(height: 4)
            Text(value)
                .font(.system(size: 11.5))
                .monospacedDigit()
                .foregroundStyle(T.text)
                .lineLimit(1)
                .minimumScaleFactor(0.75)
                .frame(width: 70, alignment: .trailing)
        }
    }
}
