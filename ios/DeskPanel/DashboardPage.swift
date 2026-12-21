import SwiftUI
import UIKit

// MARK: - 第 1 页：数据看板

struct DashboardPage: View {
    @ObservedObject var store: PanelStore
    @ObservedObject private var theme = ThemeManager.shared
    var onSelect: (MetricKind) -> Void = { _ in }

    private var clock: (String, String) {
        let f = DateFormatter()
        f.dateFormat = "HH:mm"
        let g = DateFormatter()
        g.dateFormat = "ss"
        let d = Date()
        return (f.string(from: d), g.string(from: d))
    }

    private var dateText: String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "zh_CN")
        f.dateFormat = "M月d日 EEEE"
        return f.string(from: Date())
    }

    var body: some View {
        GeometryReader { geo in
            let landscape = geo.size.width > geo.size.height
            let pad: CGFloat = landscape ? 22 : 18
            let c = clock

            VStack(alignment: .leading, spacing: 14) {
                HStack(spacing: 8) {
                    LinkChip(store: store)
                    SettingsButton(store: store)
                    Spacer()
                }

                if landscape {
                    // 用 GeometryReader 拿到「标题行以下的确定高度」，
                    // 左右各占一半，六张卡按同一宽度 / 同一行高硬算，保证完全等大。
                    GeometryReader { inner in
                        let half = (inner.size.width - 22) / 2
                        let rh = max(64, (inner.size.height - 20) / 3)
                        HStack(alignment: .center, spacing: 22) {
                            clockBlock(c, compact: true).frame(width: half, alignment: .leading)
                            grid(landscape: true, rowH: rh, width: half)
                                .frame(width: half, height: inner.size.height)
                        }
                    }
                    .frame(maxHeight: .infinity)
                } else {
                    clockBlock(c)
                    grid(landscape: false,
                         rowH: max(120, (geo.size.height - 336 - 24) / 3),
                         width: geo.size.width - pad * 2)
                }
            }
            .pagePadding(pad)
        }
    }

    private func clockBlock(_ c: (String, String), compact: Bool = false) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(alignment: .top, spacing: 4) {
                Text(c.0)
                    .font(.system(size: compact ? 100 : 86, weight: .light, design: .rounded))
                    .monospacedDigit()
                    .foregroundStyle(T.text)
                    .minimumScaleFactor(0.5)
                    .lineLimit(1)
                Text(c.1)
                    .font(.system(size: compact ? 28 : 24, weight: .light, design: .rounded))
                    .monospacedDigit()
                    .foregroundStyle(T.faint)
                    .padding(.top, compact ? 18 : 14)
            }
            Text(dateText)
                .font(.system(size: compact ? 11 : 12, weight: .medium))
                .foregroundStyle(T.dim)

            if let mac = store.macModelLine {
                HStack(spacing: 4) {
                    Image(systemName: "laptopcomputer").font(.system(size: 9.5))
                    Text("Mac · \(mac)").lineLimit(1)
                }
                .font(.system(size: 11))
                .foregroundStyle(T.dim)
            }

            if let r = store.stats?.resign, let d = r.daysLeft, d <= 2 {
                Text(d <= 0 ? "描述文件已过期，App 打不开了" : "描述文件还剩 \(d) 天 · 双击 一键重签.command 后按 ⌘R")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(d <= 0 ? T.red : T.yellow)
                    .padding(.top, 2)
            }

            if let m = (store.stats?.media?.title?.isEmpty == false ? store.stats?.media : store.media), (m.title ?? "").isEmpty == false {
                miniPlayer(m)
                    .padding(.top, 10)
                    .frame(maxWidth: 360, alignment: .leading)
            }
        }
    }

    private func miniPlayer(_ m: MediaInfo) -> some View {
        HStack(spacing: 10) {
            Group {
                if let a = store.artwork {
                    Image(uiImage: a).resizable().scaledToFill()
                } else {
                    RoundedRectangle(cornerRadius: 8).fill(T.surface0.opacity(0.75))
                }
            }
            .frame(width: 38, height: 38)
            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))

            VStack(alignment: .leading, spacing: 2) {
                Text(m.title ?? "—").font(.system(size: 12.5, weight: .medium)).foregroundStyle(T.text).lineLimit(1)
                Text(m.artist ?? "").font(.system(size: 11)).foregroundStyle(T.dim).lineLimit(1)
            }
            Spacer(minLength: 4)
            Button {
                store.send(["cmd": (m.playing ?? false) ? "pause" : "play"])
            } label: {
                Label(
                    (m.playing ?? false) ? "暂停" : "播放",
                    systemImage: (m.playing ?? false) ? "pause.fill" : "play.fill"
                )
                .labelStyle(.iconOnly)
                    .font(.system(size: 13, weight: .semibold))
                    .frame(width: 34, height: 34)
            }
            .nativeGlassButtonStyle()
            .buttonBorderShape(.circle)
            .controlSize(.small)
            .tint(T.text)
        }
        .padding(8)
        .glassPanel(16)
    }

    @ViewBuilder
    private func cardView(_ i: Int) -> some View {
        switch i {
        case 0:
            // CPU 卡片只用折线图表达趋势，底部不再放百分比条。
            let cpu = store.stats?.cpu
            StatCard(title: "CPU", value: cpu.map { String(format: "%.0f", $0) } ?? "—",
                     unit: cpu == nil ? "" : "%", accent: T.blue) {
                Sparkline(values: store.stats?.cpuHist ?? [], color: T.blue)
            }
        case 1:
            let mem = store.stats?.mem
            let memPct = mem?.pct
            StatCard(title: "内存", value: memPct.map { String(format: "%.0f", $0) } ?? "—",
                     unit: memPct == nil ? "" : "%", accent: T.mauve,
                     progress: memPct.map { $0 / 100 }) {
                Text(mem.map {
                    String(format: "%.1f / %.0f GB", ($0.used ?? 0) / 1_073_741_824, ($0.total ?? 0) / 1_073_741_824)
                } ?? "—")
                    .font(.system(size: 12)).foregroundStyle(T.dim)
            }
        case 2:
            let disk = store.stats?.disk
            let total = disk?.total
            StatCard(title: "硬盘", value: total.map { String(format: "%.0f", $0 / 1_000_000_000) } ?? "—",
                     unit: total == nil ? "" : "GB", accent: T.peach,
                     progress: disk?.pct.map { $0 / 100 }) {
                Text(disk.map {
                    String(format: "已用 %.0f · 剩 %.1f GB",
                           ($0.used ?? 0) / 1_000_000_000, ($0.avail ?? 0) / 1_000_000_000)
                } ?? "—")
                    .font(.system(size: 12)).foregroundStyle(T.dim)
            }
        case 3:
            let net = store.stats?.net
            let rate = MetricFormat.rateParts((net?.rx ?? 0) + (net?.tx ?? 0))
            // 网络与 CPU 一致：只保留折线趋势，不显示底部进度条。
            StatCard(title: "网络", value: net == nil ? "—" : rate.value,
                     unit: net == nil ? "" : rate.unit, accent: T.green) {
                Sparkline(values: store.stats?.netHist ?? [], color: T.green)
            }
        case 4:
            let batt = store.stats?.battery
            let pct = batt?.pct
            StatCard(title: "电池", value: pct.map { "\(Int($0))" } ?? "—",
                     unit: pct == nil ? "" : "%", accent: T.pink,
                     progress: pct.map { $0 / 100 }) {
                Text(batt.map { ($0.ac ?? false) ? "已充满 · 外接电源" : ($0.status ?? "—") } ?? "—")
                    .font(.system(size: 12)).foregroundStyle(T.dim)
            }
        default:
            // 芯片卡片不再渲染 ProgressView（StatCard 在 progress == nil 时不显示进度条）。
            StatCard(title: "芯片", value: shortChip, unit: "", accent: T.sky) {
                Text(store.stats.map {
                    "macOS \($0.osver ?? "—") · \(Int((($0.mem?.total ?? 0) / 1_073_741_824).rounded())) GB"
                } ?? "—")
                    .font(.system(size: 12)).foregroundStyle(T.dim)
            }
        }
    }

    private var shortChip: String {
        let c = (store.stats?.chip ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !c.isEmpty, c != "—" else { return "—" }
        if let r = c.range(of: "Apple ") { return String(c[r.upperBound...]) }
        return c.replacingOccurrences(of: "Apple", with: "")
    }

    @ViewBuilder
    private func grid(landscape: Bool, rowH: CGFloat?, width: CGFloat) -> some View {
        let h = rowH ?? (landscape ? 92 : 120)
        let cardW = max(60, (width - 10) / 2)
        Grid(horizontalSpacing: 10, verticalSpacing: landscape ? 10 : 12) {
            GridRow {
                cardButton(0).frame(width: cardW, height: h)
                cardButton(1).frame(width: cardW, height: h)
            }
            GridRow {
                cardButton(2).frame(width: cardW, height: h)
                cardButton(3).frame(width: cardW, height: h)
            }
            GridRow {
                cardButton(4).frame(width: cardW, height: h)
                cardButton(5).frame(width: cardW, height: h)
            }
        }
        .frame(width: width, alignment: .leading)
    }

    private func cardButton(_ index: Int) -> some View {
        let kind = MetricKind.allCases[index]
        return Button {
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            onSelect(kind)
        } label: {
            cardView(index)
        }
        .buttonStyle(.plain)
        .contentShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
        .accessibilityHint("查看\(kind.title)详情与占用程序")
        .accessibilityIdentifier("metricCard-\(kind.rawValue)")
    }
}
