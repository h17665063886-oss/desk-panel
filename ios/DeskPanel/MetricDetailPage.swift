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
    @State private var processWaitTimedOut = false
    @AppStorage("metricHistoryRange") private var rangeRaw = HistoryRange.day.rawValue

    private var range: HistoryRange {
        get { HistoryRange(rawValue: rangeRaw) ?? .day }
        nonmutating set { rangeRaw = newValue.rawValue }
    }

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
                            let rightW = max(180, inner.size.width - leftW - 14)
                            let gap: CGFloat = 12
                            let columnH = max(inner.size.height, 0)
                            let summaryH = min(max(126, columnH * 0.38), max(104, columnH - 130 - gap))
                            let waveH = max(90, columnH - summaryH - gap)
                            HStack(alignment: .top, spacing: 14) {
                                VStack(spacing: gap) {
                                    summaryCard
                                        .frame(width: leftW, height: summaryH, alignment: .topLeading)
                                    waveCard
                                        .frame(width: leftW, height: waveH, alignment: .topLeading)
                                }
                                .frame(width: leftW, height: columnH, alignment: .top)
                                processCard
                                    .frame(width: rightW, height: columnH, alignment: .topLeading)
                            }
                            .frame(width: inner.size.width, height: columnH, alignment: .topLeading)
                        }
                        .frame(maxHeight: .infinity)
                    } else {
                        ScrollView {
                            VStack(spacing: 12) {
                                summaryCard.frame(height: 132)
                                waveCard.frame(height: 210)
                                processCard.frame(height: 300)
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
        .onAppear {
            for a in ProcessInfo.processInfo.arguments where a.hasPrefix("--range=") {
                if let r = HistoryRange(rawValue: String(a.dropFirst(8))) { range = r }
            }
        }
        .task(id: store.processes == nil) {
            processWaitTimedOut = false
            guard store.processes == nil else { return }
            try? await Task.sleep(nanoseconds: 8_000_000_000)
            guard !Task.isCancelled, store.processes == nil else { return }
            processWaitTimedOut = true
        }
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

            Label("本地历史 · \(range.label)", systemImage: "clock.arrow.circlepath")
                .font(.system(size: 10.5))
                .foregroundStyle(T.faint)
                .lineLimit(1)
        }
    }

    // MARK: 当前值 / 基本信息

    private var summaryCard: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Label(kind.title, systemImage: kind.systemImage)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(kind.accentColor)
                Spacer(minLength: 4)
                Text(summaryUnit)
                    .font(.system(size: 9.5, weight: .medium))
                    .foregroundStyle(T.faint)
            }
            Text(currentValueText)
                .font(.system(size: 34, weight: .semibold, design: .rounded))
                .monospacedDigit()
                .foregroundStyle(T.text)
                .minimumScaleFactor(0.45)
                .lineLimit(1)
            VStack(alignment: .leading, spacing: 1) {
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
        .padding(12)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .glassPanel(20)
    }

    private var currentValueText: String {
        switch kind {
        case .cpu:
            return stats?.cpu.map { String(format: "%.0f", $0) } ?? "—"
        case .memory:
            return stats?.mem?.pct.map { String(format: "%.0f", $0) } ?? "—"
        case .disk:
            return stats?.disk?.total.map { String(format: "%.0f", $0 / 1_000_000_000) } ?? "—"
        case .network:
            guard let n = stats?.net else { return "—" }
            return MetricFormat.rateParts((n.rx ?? 0) + (n.tx ?? 0)).value
        case .battery:
            return stats?.battery?.pct.map { "\(Int($0))" } ?? "—"
        case .chip:
            return shortChip
        }
    }

    private var hasMetricValue: Bool {
        switch kind {
        case .cpu: return stats?.cpu != nil
        case .memory: return stats?.mem?.pct != nil
        case .disk: return (stats?.disk?.total ?? 0) > 0
        case .network: return stats?.net != nil
        case .battery: return stats?.battery?.pct != nil
        case .chip: return shortChip != "—"
        }
    }

    private var summaryUnit: String {
        guard hasMetricValue else { return "—" }
        switch kind {
        case .cpu, .memory, .battery: return "%"
        case .disk: return "GB"
        case .network:
            let n = stats?.net
            return MetricFormat.rateParts((n?.rx ?? 0) + (n?.tx ?? 0)).unit
        case .chip: return "型号"
        }
    }

    private var shortChip: String {
        let c = (stats?.chip ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !c.isEmpty, c != "—" else { return "—" }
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
            guard let m = stats?.mem, let used = m.used, let total = m.total else {
                return [("已用", "—"), ("总量", "—")]
            }
            return [
                ("已用", String(format: "%.1f GB", used / 1_073_741_824)),
                ("总量", String(format: "%.1f GB", total / 1_073_741_824)),
            ]
        case .disk:
            guard let d = stats?.disk, let used = d.used, let avail = d.avail, let total = d.total, total > 0 else {
                return [("已用", "—"), ("剩余", "—"), ("总容量", "—")]
            }
            return [
                ("已用", String(format: "%.0f GB · %.0f%%", used / 1_000_000_000, (d.pct ?? (used / total * 100)))),
                ("剩余", String(format: "%.1f GB", avail / 1_000_000_000)),
                ("总容量", String(format: "%.0f GB", total / 1_000_000_000)),
            ]
        case .network:
            guard let n = stats?.net else { return [("下行", "—"), ("上行", "—")] }
            return [
                ("下行", MetricFormat.rateText(n.rx ?? 0)),
                ("上行", MetricFormat.rateText(n.tx ?? 0)),
            ]
        case .battery:
            guard let b = stats?.battery else { return [("状态", "—"), ("电源", "—")] }
            return [
                ("状态", b.status ?? "—"),
                ("电源", b.ac == nil ? "—" : ((b.ac ?? false) ? "已接通电源" : "电池供电")),
            ]
        case .chip:
            let memGB = stats?.mem?.total.map { String(format: "%.0f GB", $0 / 1_073_741_824) } ?? "—"
            let os = (stats?.osver ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            return [
                ("系统", os.isEmpty ? "—" : "macOS \(os)"),
                ("内存", memGB),
                ("负载 1/5/15 分", "\(load1) / \(load5) / \(load15)"),
            ]
        }
    }

    // MARK: 24 小时波形

    private var waveCard: some View {
        let now = Date()
        let points = store.history.series(for: kind, range: range, now: now)
        let upper = yUpper(points)
        return VStack(alignment: .leading, spacing: 5) {
            HStack(alignment: .firstTextBaseline) {
                Text(kind.legend)
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(T.text)
                    .lineLimit(1)
                Spacer(minLength: 4)
                Menu {
                    ForEach(HistoryRange.allCases) { item in
                        Button {
                            range = item
                        } label: {
                            if item == range {
                                Label(item.title, systemImage: "checkmark")
                            } else {
                                Text(item.title)
                            }
                        }
                    }
                } label: {
                    HStack(spacing: 3) {
                        Text(range.title)
                        Image(systemName: "chevron.up.chevron.down")
                    }
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(kind.accentColor)
                    .frame(height: 22)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("historyRangePicker")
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
                .chartXScale(domain: now.addingTimeInterval(-range.seconds)...now)
                .chartYScale(domain: 0...upper)
                .chartXAxis {
                    AxisMarks(values: .stride(by: range.axisStride.component, count: range.axisStride.count)) { value in
                        AxisGridLine(stroke: StrokeStyle(lineWidth: 0.5))
                            .foregroundStyle(T.overlay1.opacity(0.55))
                        AxisValueLabel {
                            if let d = value.as(Date.self) {
                                Text(xAxisLabel(d))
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
                    Text("\(range.title)内\(points.isEmpty ? "暂无历史数据" : "只有 \(points.count) 个采样点")。每 5 秒记录一次，1 小时/24 小时使用分钟均值；仅记录收到电脑数据的时间段。")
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
                Text("手机本地压缩：\(storageText)")
                Spacer(minLength: 2)
                Text(range.bucketDescription)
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
        if kind == .network { return MetricFormat.rateText(v) }
        return String(format: "%.0f%%", v)
    }

    private func xAxisLabel(_ date: Date) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "zh_CN")
        f.dateFormat = range.timeFormat
        return f.string(from: date)
    }

    private var storageText: String {
        if store.history.latestError != nil { return "存储异常" }
        let bytes = store.history.storedBytes
        if bytes <= 0 { return "无历史" }
        if bytes < 1024 { return "\(bytes) B" }
        return String(format: "%.1f KB", Double(bytes) / 1024)
    }

    // MARK: 占用程序

    private var processInfo: ProcessKindData? {
        store.processes?.kinds?[kind.rawValue]
    }

    private var defaultProcessTitle: String {
        switch kind {
        case .cpu: return "占用 CPU 的程序"
        case .memory: return "占用内存的程序"
        case .disk: return "占用磁盘 I/O 的程序"
        case .network: return "占用网络的程序"
        case .battery: return "影响电池续航的程序（实时能耗）"
        case .chip: return "芯片负载占用（按 CPU 使用率）"
        }
    }

    private var processIsFresh: Bool {
        guard store.connected, let at = store.processes?.at, at > 0 else { return false }
        return Date().timeIntervalSince1970 * 1000 - at < 15000
    }

    private var processCard: some View {
        let info = processInfo
        let items = info?.items ?? []
        let sourceUnit = info?.unit ?? ""
        let unit = processDisplayUnit(sourceUnit, items: items)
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
                    if store.connected {
                        if processWaitTimedOut {
                            processEmpty("暂时无法获取占用程序", "Mac 服务未返回活动监视器数据，请稍后重试")
                        } else {
                            processLoading("正在读取占用程序…")
                        }
                    } else {
                        processEmpty("未连接 Mac", "连接恢复后会自动刷新活动监视器数据")
                    }
                } else if !store.connected {
                    processEmpty("未连接 Mac", "实时占用数据已暂停，连接恢复后自动刷新")
                } else if !processIsFresh {
                    processEmpty("实时数据已暂停", "超过 15 秒没有收到新的活动监视器采样，请稍候")
                } else if info == nil {
                    processEmpty("暂无该数据的占用信息", "Mac 服务暂未提供或接口不可用")
                } else if info?.available == false && items.isEmpty {
                    if let reason = info?.reason, reason.contains("正在采集") {
                        processLoading(reason)
                    } else {
                        processEmpty("暂时无法获取占用程序", info?.reason ?? "数据源暂时不可用")
                    }
                } else if items.isEmpty {
                    processEmpty("当前没有占用记录", info?.reason ?? "没有程序占用该数据项")
                } else {
                    ScrollView {
                        LazyVStack(spacing: 8) {
                            ForEach(items) { item in
                                processRow(item, maxValue: items.map(\.value).max() ?? 1,
                                           sourceUnit: sourceUnit, displayUnit: unit)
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

    private func processLoading(_ text: String) -> some View {
        VStack(spacing: 6) {
            ProgressView().controlSize(.small)
            Text(text)
                .font(.system(size: 11))
                .foregroundStyle(T.dim)
                .multilineTextAlignment(.center)
        }
        .padding(.horizontal, 8)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func processDisplayUnit(_ sourceUnit: String, items: [ProcessItem]) -> String {
        let maxValue = items.map(\.value).max() ?? 0
        switch sourceUnit {
        case "KB/s": return maxValue >= 1024 ? "MB/s" : "KB/s"
        case "mW": return maxValue >= 1000 ? "W" : "mW"
        case "MB": return maxValue >= 1024 ? "GB" : "MB"
        default: return sourceUnit
        }
    }

    private func processRow(_ item: ProcessItem, maxValue: Double,
                            sourceUnit: String, displayUnit: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 8) {
                Text(item.name)
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(T.text)
                    .lineLimit(1)
                Spacer(minLength: 4)
                Text(processValueText(item.value, sourceUnit: sourceUnit, displayUnit: displayUnit))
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
        .accessibilityLabel("\(item.name) \(processValueText(item.value, sourceUnit: sourceUnit, displayUnit: displayUnit))")
    }

    private func processValueText(_ v: Double, sourceUnit: String, displayUnit: String) -> String {
        switch displayUnit {
        case "%": return String(format: "%.1f%%", v)
        case "KB/s": return String(format: "%.1f KB/s", v)
        case "MB/s": return String(format: "%.1f MB/s", v / 1024)
        case "mW": return String(format: "%.1f mW", v)
        case "W": return String(format: "%.2f W", v / 1000)
        case "MB": return String(format: "%.0f MB", v)
        case "GB": return String(format: "%.2f GB", v / 1024)
        default: return String(format: "%.1f %@", v, displayUnit.isEmpty ? sourceUnit : displayUnit)
        }
    }

    private func timeString(_ ms: Double) -> String {
        let f = DateFormatter()
        f.dateFormat = "HH:mm:ss"
        return f.string(from: Date(timeIntervalSince1970: ms / 1000))
    }
}
