import SwiftUI
import UIKit

// MARK: - 第 1 页：数据看板

struct DashboardPage: View {
    @ObservedObject var store: PanelStore
    @ObservedObject private var theme = ThemeManager.shared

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
                    .font(.system(size: compact ? 64 : 78, weight: .light, design: .rounded))
                    .monospacedDigit()
                    .foregroundStyle(T.text)
                    .minimumScaleFactor(0.5)
                    .lineLimit(1)
                Text(c.1)
                    .font(.system(size: 22, weight: .light, design: .rounded))
                    .monospacedDigit()
                    .foregroundStyle(T.faint)
                    .padding(.top, 12)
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

    private func cardView(_ i: Int) -> AnyView {
        let cpu = store.stats?.cpu ?? 0
        let memPct = store.stats?.mem?.pct ?? 0
        let diskPct = store.stats?.disk?.pct ?? 0
        let rx = store.stats?.net?.rx ?? 0
        let tx = store.stats?.net?.tx ?? 0
        let batt = store.stats?.battery
        switch i {
        case 0:
            return AnyView(StatCard(title: "CPU", value: String(format: "%.0f", cpu), unit: "%", accent: T.blue, progress: cpu / 100) {
                Sparkline(values: store.stats?.cpuHist ?? [], color: T.blue)
            })
        case 1:
            return AnyView(StatCard(title: "内存", value: String(format: "%.0f", memPct), unit: "%", accent: T.mauve, progress: memPct / 100) {
                Text(String(format: "%.1f / %.0f GB",
                            (store.stats?.mem?.used ?? 0) / 1_073_741_824,
                            (store.stats?.mem?.total ?? 0) / 1_073_741_824))
                    .font(.system(size: 12)).foregroundStyle(T.dim)
            })
        case 2:
            return AnyView(StatCard(title: "硬盘", value: String(format: "%.0f", (store.stats?.disk?.total ?? 0) / 1_000_000_000), unit: "GB", accent: T.peach, progress: diskPct / 100) {
                Text(String(format: "已用 %.0f · 剩 %.1f GB",
                            (store.stats?.disk?.used ?? 0) / 1_000_000_000,
                            (store.stats?.disk?.avail ?? 0) / 1_000_000_000))
                    .font(.system(size: 12)).foregroundStyle(T.dim)
            })
        case 3:
            let rp = rateParts(rx + tx)
            return AnyView(StatCard(title: "网络", value: rp.0, unit: rp.1, accent: T.green, progress: nil) {
                VStack(alignment: .leading, spacing: 0) {
                    Spacer(minLength: 0)
                    Sparkline(values: store.stats?.netHist ?? [], color: T.green, logScale: true)
                        .frame(height: 14)
                    Spacer(minLength: 0)
                }
            })
        case 4:
            return AnyView(StatCard(title: "电池", value: "\(Int(batt?.pct ?? 0))", unit: "%", accent: T.pink, progress: (batt?.pct ?? 0) / 100) {
                Text(batt.map { ($0.ac ?? false) ? "已充满 · 外接电源" : ($0.status ?? "") } ?? "—")
                    .font(.system(size: 12)).foregroundStyle(T.dim)
            })
        default:
            return AnyView(StatCard(title: "芯片", value: shortChip, unit: "", accent: T.sky, progress: nil) {
                Text("macOS \(store.stats?.osver ?? "—") · \(Int(((store.stats?.mem?.total ?? 0) / 1_073_741_824).rounded())) GB")
                    .font(.system(size: 12)).foregroundStyle(T.dim)
            })
        }
    }

    /// 把字节速率拆成「数字 + 单位」，让六张卡的数字与单位都落在同一列
    private func rateParts(_ b: Double) -> (String, String) {
        if b >= 1_048_576 { return (String(format: "%.1f", b / 1_048_576), "MB/s") }
        if b >= 1024 { return (String(format: "%.0f", b / 1024), "KB/s") }
        return (String(format: "%.0f", b), "B/s")
    }

    private var shortChip: String {
        let c = store.stats?.chip ?? "—"
        if let r = c.range(of: "Apple ") { return String(c[r.upperBound...]) }
        return c.replacingOccurrences(of: "Apple", with: "")
    }

    @ViewBuilder
    private func grid(landscape: Bool, rowH: CGFloat?, width: CGFloat) -> some View {
        let h = rowH ?? (landscape ? 92 : 120)
        let cardW = max(60, (width - 10) / 2)
        VStack(spacing: landscape ? 10 : 12) {
            ForEach(0..<3, id: \.self) { r in
                HStack(spacing: 10) {
                    cardView(r * 2).frame(width: cardW, height: h)
                    cardView(r * 2 + 1).frame(width: cardW, height: h)
                }
            }
        }
    }

    private func fmtRate(_ v: Double) -> String {
        if v >= 1_048_576 { return String(format: "%.1f MB", v / 1_048_576) }
        if v >= 1024 { return String(format: "%.0f KB", v / 1024) }
        return String(format: "%.0f B", v)
    }
}
