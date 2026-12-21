import SwiftUI
import Charts
import UIKit

extension MetricKind {
    var accentColor: Color {
        switch self {
        case .cpu: return T.blue
        case .memory: return T.mauve
        case .disk: return T.peach
        case .network: return T.green
        case .battery: return T.pink
        case .chip: return T.sky
        }
    }

    var systemImage: String {
        switch self {
        case .cpu: return "cpu"
        case .memory: return "memorychip"
        case .disk: return "internaldrive"
        case .network: return "wifi"
        case .battery: return "battery.75percent"
        case .chip: return "square.stack.3d.up"
        }
    }
}

struct MetricDetailPage: View {
    @ObservedObject var store: PanelStore
    @ObservedObject private var theme = ThemeManager.shared
    let kind: MetricKind
    let onClose: () -> Void

    private var stats: Stats? { store.stats }

    var body: some View {
        GeometryReader { geo in
            let landscape = geo.size.width > geo.size.height
            let pad: CGFloat = landscape ? 22 : 18

            ZStack {
                Backdrop(art: nil)
                VStack(alignment: .leading, spacing: landscape ? 10 : 12) {
                    header(landscape: landscape)
                    if landscape {
                        GeometryReader { inner in
                            let leftW = max(250, inner.size.width * 0.43)
                            HStack(alignment: .top, spacing: 14) {
                                VStack(spacing: 12) {
                                    summaryCard
                                        .frame(height: max(88, inner.size.height * 0.34))
                                    waveCard
                                }
                                .frame(width: leftW)
                                processCard
                            }
                            .frame(width: inner.size.width, height: inner.size.height, alignment: .top)
                        }
                        .frame(maxHeight: .infinity)
                    } else {
                        ScrollView {
                            VStack(spacing: 12) {
                                summaryCard
                                waveCard.frame(height: 210)
                                processCard
                            }
                        }
                        .scrollIndicators(.hidden)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .pagePadding(pad)
            }
            .ignoresSafeArea()
        }
        .preferredColorScheme(.dark)
        .accessibilityIdentifier("metricDetail-\(kind.rawValue)")
    }

    // MARK: 顶栏

    private func header(landscape: Bool) -> some View {
        HStack(spacing: 10) {
            Button {
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                onClose()
            } label: {
                Label("返回", systemImage: "chevron.left")
                    .font(.system(size: 12, weight: .semibold))
                    .padding(.horizontal, 10)
                    .frame(height: 34)
            }
            .nativeGlassButtonStyle()
            .buttonBorderShape(.capsule)
            .controlSize(.small)
            .tint(T.text)
            .accessibilityIdentifier("detailBackButton")

            Text(kind.detailTitle)
                .font(.system(size: landscape ? 20 : 22, weight: .semibold))
                .foregroundStyle(T.text)

            Spacer(minLength: 6)

            Label("本地历史 · 24 小时", systemImage: "clock.arrow.circlepath")
                .font(.system(size: 10.5))
                .foregroundStyle(T.faint)
                .lineLimit(1)
        }
    }

    // MARK: 当前值 / 基本信息

    private var summaryCard: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Label(kind.title, systemImage: kind.systemImage)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(kind.accentColor)
                Spacer(minLength: 4)
                Text(kind.historyUnit)
                    .font(.system(size: 9.5, weight: .medium))
                    .foregroundStyle(T.faint)
            }
            Text(currentValueText)
                .font(.system(size: 34, weight: .semibold, design: .rounded))
                .monospacedDigit()
                .foregroundStyle(T.text)
                .minimumScaleFactor(0.45)
                .lineLimit(1)
            VStack(alignment: .leading, spacing: 2) {
                ForEach(Array(infoRows.enumerated()), id: \.offset) { _, row in
                    HStack(spacing: 8) {
                        Text(row.0).font(.system(size: 10)).foregroundStyle(T.dim)
                        Spacer(minLength: 4)
                        Text(row.1).font(.system(size: 10, weight: .medium))
                            .monospacedDigit().foregroundStyle(T.text)
                            .lineLimit(1).minimumScaleFactor(0.7)
                    }
                }
            }
            Spacer(minLength: 0)
        }
        .padding(14)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .glassPanel(20)
    }

    private var currentValueText: String {
        switch kind {
        case .cpu:
            return String(format: "%.0f%%", stats?.cpu ?? 0)
        case .memory:
            return String(format: "%.0f%%", stats?.mem?.pct ?? 0)
        case .disk:
            return String(format: "%.0f%%", stats?.disk?.pct ?? 0)
        case .network:
            let n = stats?.net
            return MetricFormat.rateText((n?.rx ?? 0) + (n?.tx ?? 0))
        case .battery:
            return "\(Int(stats?.battery?.pct ?? 0))%"
        case .chip:
            return shortChip
        }
    }

    private var shortChip: String {
        let c = stats?.chip ?? "—"
        if let r = c.range(of: "Apple ") { return String(c[r.upperBound...]) }
        return c.replacingOccurrences(of: "Apple", with: "")
    }

    private var infoRows: [(String, String)] {
        let load = stats?.load ?? []
        let load1 = load.count > 0 ? String(format: "%.2f", load[0]) : "—"
        let load5 = load.count > 1 ? String(format: "%.2f", load[1]) : "—"
        let load15 = load.count > 2 ? String(format: "%.2f", load[2]) : "—"
        switch kind {
        case .cpu:
            return [("1 分钟负载", load1), ("5 / 15 分钟负载", "\(load5) / \(load15)")]
        case .memory:
            let m = stats?.mem
            let used = (m?.used ?? 0) / 1_073_741_824
            let total = (m?.total ?? 0) / 1_073_741_824
            return [("已用", String(format: "%.1f GB", used)), ("总量", String(format: "%.1f GB", total))]
        case .disk:
            let d = stats?.disk
            return [
                ("已用", String(format: "%.0f GB", (d?.used ?? 0) / 1_000_000_000)),
                ("剩余", String(format: "%.1f GB", (d?.avail ?? 0) / 1_000_000_000)),
                ("总容量", String(format: "%.0f GB", (d?.total ?? 0) / 1_000_000_000)),
            ]
        case .network:
            let n = stats?.net
            return [
                ("下行", MetricFormat.rateText(n?.rx ?? 0)),
                ("上行", MetricFormat.rateText(n?.tx ?? 0)),
            ]
        case .battery:
            let b = stats?.battery
            return [
                ("状态", b?.status ?? "—"),
                ("电源", (b?.ac ?? false) ? "已接通电源" : "电池供电"),
            ]
        case .chip:
            let memGB = (stats?.mem?.total ?? 0) / 1_073_741_824
            return [
                ("系统", "macOS \(stats?.osver ?? "—")"),
                ("内存", String(format: "%.0f GB", memGB)),
                ("负载 1/5/15 分", "\(load1) / \(load5) / \(load15)"),
            ]
        }
    }

    // MARK: 24 小时波形

    private var waveCard: some View {
        let points = store.history.series(for: kind)
        let upper = yUpper(points)
        return VStack(alignment: .leading, spacing: 5) {
            HStack(alignment: .firstTextBaseline) {
                Text(kind.legend)
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(T.text)
                    .lineLimit(1)
                Spacer(minLength: 4)
                Text("24 小时 · 1 分钟/点")
                    .font(.system(size: 9))
                    .foregroundStyle(T.faint)
                    .lineLimit(1)
            }

            if points.count >= 2 {
                Chart(points) { p in
                    AreaMark(
                        x: .value("时间", p.time),
                        y: .value(kind.legend, p.value)
                    )
                    .interpolationMethod(.catmullRom)
                    .foregroundStyle(
                        LinearGradient(
                            colors: [kind.accentColor.opacity(0.30), kind.accentColor.opacity(0.02)],
                            startPoint: .top, endPoint: .bottom
                        )
                    )
                    LineMark(
                        x: .value("时间", p.time),
                        y: .value(kind.legend, p.value)
                    )
                    .interpolationMethod(.catmullRom)
                    .foregroundStyle(kind.accentColor)
                    .lineStyle(StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round))
                }
                .chartLegend(.hidden)
                .chartYScale(domain: 0...upper)
                .chartXAxis {
                    AxisMarks(values: .stride(by: .hour, count: 6)) { value in
                        AxisGridLine(stroke: StrokeStyle(lineWidth: 0.5))
                            .foregroundStyle(T.overlay1.opacity(0.55))
                        AxisValueLabel {
                            if let d = value.as(Date.self) {
                                Text(d, format: .dateTime.hour())
                                    .font(.system(size: 8))
                                    .foregroundStyle(T.faint)
                            }
                        }
                    }
                }
                .chartYAxis {
                    AxisMarks(position: .leading, values: .automatic(desiredCount: 3)) { value in
                        AxisGridLine(stroke: StrokeStyle(lineWidth: 0.5))
                            .foregroundStyle(T.overlay1.opacity(0.45))
                        AxisValueLabel {
                            if let v = value.as(Double.self) {
                                Text(yAxisLabel(v))
                                    .font(.system(size: 8))
                                    .foregroundStyle(T.faint)
                            }
                        }
                    }
                }
                .chartPlotStyle { plot in plot.clipped() }
                .frame(maxWidth: .infinity, maxHeight: .infinity)

                HStack(spacing: 8) {
                    Text("峰值 \(historyText(points.map(\.value).max() ?? 0))")
                    Text("当前 \(historyText(points.last?.value ?? 0))")
                    Spacer()
                    Text("\(points.count) 点")
                }
                .font(.system(size: 9))
                .monospacedDigit()
                .foregroundStyle(T.dim)
            } else {
                VStack(spacing: 5) {
                    Image(systemName: "chart.xyaxis.line")
                        .font(.system(size: 22))
                        .foregroundStyle(T.faint)
                    Text(points.isEmpty ? "正在积累历史数据" : "历史数据不足")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(T.dim)
                    Text("手机每分钟记录 1 个采样点，最多保留 24 小时；仅记录收到电脑数据时的时间段。")
                        .font(.system(size: 9))
                        .foregroundStyle(T.faint)
                        .multilineTextAlignment(.center)
                        .lineSpacing(1)
                }
                .padding(.horizontal, 8)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }

            HStack(spacing: 4) {
                Image(systemName: "internaldrive").font(.system(size: 8.5))
                Text("手机本地压缩存储 \(max(1, store.history.storedBytes / 1024)) KB")
                Spacer(minLength: 2)
                Text("约 17 KB 原始/24h")
            }
            .font(.system(size: 8.5))
            .foregroundStyle(T.faint)
            .lineLimit(1)
            .minimumScaleFactor(0.75)
        }
        .padding(12)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .glassPanel(20)
    }

    private func yUpper(_ points: [HistoryPoint]) -> Double {
        if kind == .network {
            let maxValue = points.map(\.value).max() ?? 0
            return max(1024, maxValue * 1.2)
        }
        return 100
    }

    private func historyText(_ v: Double) -> String {
        if kind == .network { return MetricFormat.rateText(v) }
        return String(format: "%.1f%%", v)
    }

    private func yAxisLabel(_ v: Double) -> String {
        if kind == .network {
            if v >= 1_048_576 { return String(format: "%.1fM", v / 1_048_576) }
            if v >= 1024 { return String(format: "%.0fK", v / 1024) }
            return String(format: "%.0f", v)
        }
        return String(format: "%.0f%%", v)
    }

    // MARK: 占用程序

    private var processInfo: ProcessKindData? {
        store.processes?.kinds?[kind.rawValue]
    }

    private var defaultProcessTitle: String {
        switch kind {
        case .cpu: return "占用 CPU 的程序"
        case .memory: return "占用内存的程序"
        case .disk: return "占用硬盘的应用"
        case .network: return "占用网络的程序"
        case .battery: return "影响电池续航的程序"
        case .chip: return "芯片负载占用（按 CPU 使用率）"
        }
    }

    private var processCard: some View {
        let info = processInfo
        let items = info?.items ?? []
        let unit = info?.unit ?? ""
        return VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(info?.title ?? defaultProcessTitle)
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(T.text)
                    .lineLimit(2)
                Spacer(minLength: 4)
                if !unit.isEmpty {
                    Text(unit).font(.system(size: 9.5)).foregroundStyle(T.faint)
                }
            }
            if let note = info?.note, !note.isEmpty {
                Text(note)
                    .font(.system(size: 9))
                    .foregroundStyle(T.faint)
                    .lineLimit(2)
            }

            Group {
                if store.processes == nil {
                    VStack(spacing: 6) {
                        ProgressView().controlSize(.small)
                        Text("正在读取占用程序…")
                            .font(.system(size: 11))
                            .foregroundStyle(T.dim)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if info == nil {
                    processEmpty("暂无该数据的占用信息", "Mac 服务暂未提供或接口不可用")
                } else if info?.available == false && items.isEmpty {
                    processEmpty("暂时无法获取占用程序", info?.reason ?? "数据源暂时不可用")
                } else if items.isEmpty {
                    processEmpty("当前没有占用记录", info?.reason ?? "没有程序占用该数据项")
                } else {
                    ScrollView {
                        LazyVStack(spacing: 8) {
                            ForEach(items) { item in
                                processRow(item, maxValue: items.map(\.value).max() ?? 1, unit: unit)
                            }
                        }
                        .padding(.vertical, 2)
                    }
                    .scrollIndicators(.hidden)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)

            if let updated = info?.updatedAt, updated > 0 {
                Text("更新于 " + timeString(updated))
                    .font(.system(size: 8.5))
                    .foregroundStyle(T.faint)
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .glassPanel(20)
    }

    private func processEmpty(_ title: String, _ detail: String) -> some View {
        VStack(spacing: 5) {
            Image(systemName: "tray")
                .font(.system(size: 20))
                .foregroundStyle(T.faint)
            Text(title)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(T.dim)
            Text(detail)
                .font(.system(size: 9.5))
                .foregroundStyle(T.faint)
                .multilineTextAlignment(.center)
                .lineLimit(3)
        }
        .padding(.horizontal, 8)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func processRow(_ item: ProcessItem, maxValue: Double, unit: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 8) {
                Text(item.name)
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(T.text)
                    .lineLimit(1)
                Spacer(minLength: 4)
                Text(processValueText(item.value, unit: unit))
                    .font(.system(size: 11, weight: .semibold, design: .rounded))
                    .monospacedDigit()
                    .foregroundStyle(T.text)
            }
            ProgressView(value: min(max(item.value / max(maxValue, 0.0001), 0), 1))
                .progressViewStyle(.linear)
                .tint(kind.accentColor)
                .frame(height: 3)
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(item.name) \(processValueText(item.value, unit: unit))")
    }

    private func processValueText(_ v: Double, unit: String) -> String {
        switch unit {
        case "%": return String(format: "%.1f%%", v)
        case "MB":
            if v >= 1024 { return String(format: "%.2f GB", v / 1024) }
            return String(format: "%.0f MB", v)
        case "项": return String(format: "%.0f 项", v)
        default: return String(format: "%.1f %@", v, unit)
        }
    }

    private func timeString(_ ms: Double) -> String {
        let f = DateFormatter()
        f.dateFormat = "HH:mm:ss"
        return f.string(from: Date(timeIntervalSince1970: ms / 1000))
    }
}
