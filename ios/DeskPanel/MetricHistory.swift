import Foundation
import Combine

// MARK: - 六个可下钻的数据指标

enum MetricKind: String, CaseIterable, Identifiable {
    case cpu, memory, disk, network, battery, chip

    var id: String { rawValue }

    var title: String {
        switch self {
        case .cpu: return "CPU"
        case .memory: return "内存"
        case .disk: return "硬盘"
        case .network: return "网络"
        case .battery: return "电池"
        case .chip: return "芯片"
        }
    }

    var detailTitle: String { title + " 详情" }

    /// 历史曲线纵轴使用的单位（网络用 KB/s，其余用百分比）。
    var historyUnit: String { self == .network ? "KB/s" : "%" }

    var legend: String {
        switch self {
        case .cpu: return "CPU 使用率"
        case .memory: return "内存占用率"
        case .disk: return "硬盘已用率"
        case .network: return "网络吞吐（收发合计）"
        case .battery: return "电池电量"
        case .chip: return "芯片负载（CPU 使用率）"
        }
    }
}

struct HistoryPoint: Identifiable, Equatable {
    let time: Date
    let value: Double
    var id: Double { time.timeIntervalSince1970 }
}

enum HistoryRange: String, CaseIterable, Identifiable {
    case minute, fiveMinutes, hour, day

    var id: String { rawValue }

    var label: String {
        switch self {
        case .minute: return "1 分钟"
        case .fiveMinutes: return "5 分钟"
        case .hour: return "1 小时"
        case .day: return "24 小时"
        }
    }

    var title: String { "过去 " + label }

    var seconds: TimeInterval {
        switch self {
        case .minute: return 60
        case .fiveMinutes: return 5 * 60
        case .hour: return 3600
        case .day: return 24 * 3600
        }
    }

    var bucketDescription: String {
        switch self {
        case .minute, .fiveMinutes: return "5 秒/点"
        case .hour, .day: return "1 分钟/点"
        }
    }

    var usesRecent: Bool { self == .minute || self == .fiveMinutes }

    var axisStride: (component: Calendar.Component, count: Int) {
        switch self {
        case .minute: return (.second, 15)
        case .fiveMinutes: return (.minute, 1)
        case .hour: return (.minute, 15)
        case .day: return (.hour, 6)
        }
    }

    var timeFormat: String {
        switch self {
        case .minute, .fiveMinutes: return "mm:ss"
        case .hour: return "HH:mm"
        case .day: return "HH时"
        }
    }
}

// MARK: - 手机端历史存储（固定 24 小时窗口 · 1 分钟桶 · UInt16 量化 · zlib 压缩）

/// 只保留最近 24 小时（1440 个分钟桶），每个点量化成 UInt16 后整体 zlib 压缩。
/// 文件大小有固定上限：未压缩约 17 KB，磁盘上只保存压缩后的数据。
final class MetricHistoryStore: ObservableObject {
    static let windowMinutes = 24 * 60
    static let bucketSeconds = 60
    static let sentinel: UInt16 = 65535
    static let headerBytes = 18
    static let rawBytes = headerBytes + windowMinutes * MetricKind.allCases.count * 2
    static let recentMaxSamples = 180
    static let recentMaxAge: TimeInterval = 15 * 60
    static let recentHeaderBytes = 10
    static let sampleBytes = 8 + MetricKind.allCases.count * 2

    @Published private(set) var revision = 0
    @Published private(set) var storedBytes = 0
    @Published private(set) var latestError: String?

    let fileURL: URL
    private let recentURL: URL
    private var startMinute: Int64 = 0
    /// [指标][分钟槽]，65535 表示该分钟没有采样。
    private var buckets: [[UInt16]]
    private var currentMinute: Int64 = 0
    private var sums = [Double](repeating: 0, count: MetricKind.allCases.count)
    private var counts = [Int](repeating: 0, count: MetricKind.allCases.count)
    private var hasSamples = false
    private var recentSamples: [[UInt8]] = []

    init(fileURL: URL? = nil) {
        if let fileURL {
            self.fileURL = fileURL
        } else {
            let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first!
            self.fileURL = docs.appendingPathComponent("metrics-history.zlib")
        }
        recentURL = self.fileURL.deletingLastPathComponent().appendingPathComponent("metrics-recent.zlib")
        let sentinel = Self.sentinel
        buckets = Array(
            repeating: Array(repeating: sentinel, count: Self.windowMinutes),
            count: MetricKind.allCases.count
        )
        let minute = Int64(Date().timeIntervalSince1970) / Int64(Self.bucketSeconds)
        startMinute = minute
        currentMinute = minute
        if !loadStored() {
            _ = saveStored()
        }
        if !loadRecentStored() { _ = saveRecentStored() }
        refreshStoredBytes()
    }

    /// 传入当前一轮的指标快照；缺失的指标不会写入 0。
    func ingest(values: [MetricKind: Double], at: Date = Date()) {
        let minute = Int64(at.timeIntervalSince1970) / Int64(Self.bucketSeconds)
        if currentMinute == 0 { currentMinute = minute }
        if startMinute == 0 { startMinute = minute }
        if !hasSamples, minute != currentMinute {
            // 空历史首次收到采样时，直接以这一拍所在分钟为窗口起点（兼容时间校准/首次启动）。
            startMinute = minute
            currentMinute = minute
        }
        if minute < currentMinute { return } // 系统时间被往回调时丢弃这一拍，避免破坏窗口
        if minute != currentMinute {
            finalizeCurrentBucket()
            currentMinute = minute
            advanceWindow(to: minute)
            _ = saveStored()
        }
        for (kind, raw) in values {
            let i = Self.index(of: kind)
            let v = kind == .network ? max(0, raw) : min(100, max(0, raw))
            sums[i] += v
            counts[i] += 1
            hasSamples = true
        }
        recordRecent(values, at: at)
    }

    /// 读取按时间升序排列的可用点（自动跳过没有采样的分钟）。
    func series(for kind: MetricKind, range: HistoryRange = .day, now: Date = Date()) -> [HistoryPoint] {
        let i = Self.index(of: kind)
        let start = now.timeIntervalSince1970 - range.seconds
        var points: [HistoryPoint] = []

        if range.usesRecent {
            for sample in recentSamples {
                guard sample.count == Self.sampleBytes else { continue }
                let time = sample.time
                guard time >= start, time <= now.timeIntervalSince1970 else { continue }
                let q = sample.quantized[i]
                guard q != Self.sentinel else { continue }
                points.append(HistoryPoint(
                    time: Date(timeIntervalSince1970: time),
                    value: Self.dequantize(index: i, quantized: q)
                ))
            }
            if let last = points.last {
                let age = now.timeIntervalSince1970 - last.time.timeIntervalSince1970
                if age > 0.2, age <= 12 {
                    points.append(HistoryPoint(time: now, value: last.value))
                }
            }
            return points
        }

        guard startMinute > 0 else { return points }
        let endMinute = Int64(now.timeIntervalSince1970) / Int64(Self.bucketSeconds)
        for slot in 0..<Self.windowMinutes {
            let minute = startMinute + Int64(slot)
            if minute > endMinute { break }
            if minute == currentMinute { continue }
            let time = TimeInterval(minute * Int64(Self.bucketSeconds))
            guard time >= start, time <= now.timeIntervalSince1970 else { continue }
            let q = buckets[i][slot]
            guard q != Self.sentinel else { continue }
            points.append(HistoryPoint(time: Date(timeIntervalSince1970: time),
                                       value: Self.dequantize(index: i, quantized: q)))
        }
        if counts[i] > 0 {
            points.append(HistoryPoint(time: now, value: sums[i] / Double(counts[i])))
        }
        return points
    }

    // MARK: 私有：分钟桶与持久化

    private static func index(of kind: MetricKind) -> Int {
        MetricKind.allCases.firstIndex(of: kind) ?? 0
    }

    private static func quantize(index: Int, value: Double) -> UInt16 {
        if index == 3 { // network: KB/s，量化范围 0...65534 KB/s
            return UInt16(min(65534, max(0, (value / 1024).rounded())))
        }
        return UInt16(min(65534, max(0, (min(100, max(0, value)) * 655).rounded())))
    }

    private static func dequantize(index: Int, quantized: UInt16) -> Double {
        if index == 3 { return Double(quantized) * 1024 }
        return Double(quantized) / 655
    }

    private func finalizeCurrentBucket() {
        let slot = Int(currentMinute - startMinute)
        if slot >= 0, slot < Self.windowMinutes {
            for i in 0..<MetricKind.allCases.count where counts[i] > 0 {
                buckets[i][slot] = Self.quantize(index: i, value: sums[i] / Double(counts[i]))
            }
        }
        sums = [Double](repeating: 0, count: sums.count)
        counts = [Int](repeating: 0, count: counts.count)
    }

    private func advanceWindow(to minute: Int64) {
        let end = startMinute + Int64(Self.windowMinutes) - 1
        guard minute > end else { return }
        let shift = Int(min(Int64(Self.windowMinutes), minute - end))
        if shift >= Self.windowMinutes {
            let s = Self.sentinel
            buckets = Array(repeating: Array(repeating: s, count: Self.windowMinutes), count: MetricKind.allCases.count)
            startMinute = minute - Int64(Self.windowMinutes) + 1
        } else {
            let s = Self.sentinel
            for i in buckets.indices {
                buckets[i].removeFirst(shift)
                buckets[i].append(contentsOf: Array(repeating: s, count: shift))
            }
            startMinute += Int64(shift)
        }
    }

    private func makeRawData() -> Data {
        var bytes: [UInt8] = [0x41, 0x58, 0x48, 0x31, 1, UInt8(MetricKind.allCases.count), 0, 0]
        appendLE(UInt64(bitPattern: startMinute), to: &bytes)
        appendLE(UInt16(Self.windowMinutes), to: &bytes)
        for column in buckets {
            for q in column { appendLE(q, to: &bytes) }
        }
        return Data(bytes)
    }

    private func loadStored() -> Bool {
        guard let compressed = try? Data(contentsOf: fileURL), !compressed.isEmpty,
              let rawNS = try? (compressed as NSData).decompressed(using: .zlib) as NSData else {
            return false
        }
        let bytes = [UInt8](rawNS as Data)
        guard bytes.count == Self.rawBytes,
              bytes[0] == 0x41, bytes[1] == 0x58, bytes[2] == 0x48, bytes[3] == 0x31,
              bytes[4] == 1, bytes[5] == UInt8(MetricKind.allCases.count) else {
            return false
        }
        var offset = 8
        guard let start = readLE(Int64.self, from: bytes, at: &offset) else { return false }
        guard let window = readLE(UInt16.self, from: bytes, at: &offset), window == UInt16(Self.windowMinutes) else { return false }
        var loaded = Array(
            repeating: Array(repeating: Self.sentinel, count: Self.windowMinutes),
            count: MetricKind.allCases.count
        )
        for i in 0..<MetricKind.allCases.count {
            for slot in 0..<Self.windowMinutes {
                guard let q = readLE(UInt16.self, from: bytes, at: &offset) else { return false }
                loaded[i][slot] = q
            }
        }
        startMinute = start
        buckets = loaded
        hasSamples = loaded.contains { column in column.contains { $0 != Self.sentinel } }
        let nowMinute = Int64(Date().timeIntervalSince1970) / Int64(Self.bucketSeconds)
        currentMinute = nowMinute
        if nowMinute > startMinute {
            advanceWindow(to: nowMinute - 1)
        }
        return true
    }

    @discardableResult
    private func saveStored() -> Bool {
        do {
            let raw = makeRawData()
            let compressed = try (raw as NSData).compressed(using: .zlib) as Data
            try compressed.write(to: fileURL, options: .atomic)
            latestError = nil
            revision += 1
            refreshStoredBytes()
            return true
        } catch {
            latestError = error.localizedDescription
            return false
        }
    }

    private func recordRecent(_ values: [MetricKind: Double], at: Date) {
        guard !values.isEmpty else { return }
        var q = [UInt16](repeating: Self.sentinel, count: MetricKind.allCases.count)
        for (kind, raw) in values {
            let i = Self.index(of: kind)
            let v = kind == .network ? max(0, raw) : min(100, max(0, raw))
            q[i] = Self.quantize(index: i, value: v)
        }
        var sample = [UInt8]()
        appendLE(at.timeIntervalSince1970.bitPattern, to: &sample)
        for value in q { appendLE(value, to: &sample) }
        recentSamples.append(sample)
        let cutoff = at.timeIntervalSince1970 - Self.recentMaxAge
        recentSamples.removeAll { $0.time < cutoff }
        if recentSamples.count > Self.recentMaxSamples {
            recentSamples.removeFirst(recentSamples.count - Self.recentMaxSamples)
        }
        _ = saveRecentStored()
    }

    private func makeRecentData() -> Data {
        var bytes: [UInt8] = [0x41, 0x58, 0x52, 0x31, 1, UInt8(MetricKind.allCases.count), 0, 0]
        appendLE(UInt16(recentSamples.count), to: &bytes)
        for sample in recentSamples { bytes.append(contentsOf: sample) }
        return Data(bytes)
    }

    private func loadRecentStored() -> Bool {
        guard let compressed = try? Data(contentsOf: recentURL), !compressed.isEmpty,
              let rawNS = try? (compressed as NSData).decompressed(using: .zlib) as NSData else {
            return false
        }
        let bytes = [UInt8](rawNS as Data)
        guard bytes.count >= Self.recentHeaderBytes,
              bytes[0] == 0x41, bytes[1] == 0x58, bytes[2] == 0x52, bytes[3] == 0x31,
              bytes[4] == 1, bytes[5] == UInt8(MetricKind.allCases.count) else { return false }
        var offset = 8
        guard let count = readLE(UInt16.self, from: bytes, at: &offset),
              count <= UInt16(Self.recentMaxSamples),
              bytes.count == Self.recentHeaderBytes + Int(count) * Self.sampleBytes else { return false }
        var loaded: [[UInt8]] = []
        for _ in 0..<Int(count) {
            guard let timeBits = readLE(UInt64.self, from: bytes, at: &offset) else { return false }
            let time = Double(bitPattern: timeBits)
            let cutoff = Date().timeIntervalSince1970 - Self.recentMaxAge
            guard time >= cutoff else {
                offset += MetricKind.allCases.count * 2
                continue
            }
            var sample = [UInt8]()
            appendLE(timeBits, to: &sample)
            for _ in 0..<MetricKind.allCases.count {
                guard let q = readLE(UInt16.self, from: bytes, at: &offset) else { return false }
                appendLE(q, to: &sample)
            }
            loaded.append(sample)
        }
        recentSamples = loaded
        return true
    }

    @discardableResult
    private func saveRecentStored() -> Bool {
        do {
            let compressed = try (makeRecentData() as NSData).compressed(using: .zlib) as Data
            try compressed.write(to: recentURL, options: .atomic)
            latestError = nil
            refreshStoredBytes()
            return true
        } catch {
            latestError = error.localizedDescription
            return false
        }
    }

    private func refreshStoredBytes() {
        var total = 0
        for url in [fileURL, recentURL] {
            if let attrs = try? FileManager.default.attributesOfItem(atPath: url.path),
               let size = attrs[.size] as? NSNumber { total += size.intValue }
        }
        storedBytes = total
    }
}

private extension Array where Element == UInt8 {
    var time: TimeInterval {
        guard count >= 8 else { return 0 }
        var t: UInt64 = 0
        for i in 0..<8 { t |= UInt64(self[i]) << UInt64(i * 8) }
        return Double(bitPattern: t)
    }

    var quantized: [UInt16] {
        guard count >= 8 else { return [] }
        var out: [UInt16] = []
        let n = (count - 8) / 2
        for i in 0..<n {
            let o = 8 + i * 2
            out.append(UInt16(self[o]) | UInt16(self[o + 1]) << 8)
        }
        return out
    }
}

private func appendLE<T: FixedWidthInteger>(_ value: T, to bytes: inout [UInt8]) {
    var v = value.littleEndian
    withUnsafeBytes(of: &v) { bytes.append(contentsOf: $0) }
}

private func readLE<T: FixedWidthInteger>(_: T.Type, from bytes: [UInt8], at offset: inout Int) -> T? {
    let size = MemoryLayout<T>.size
    guard offset + size <= bytes.count else { return nil }
    var value: T = 0
    for i in 0..<size {
        value |= T(truncatingIfNeeded: bytes[offset + i]) << T(i * 8)
    }
    offset += size
    return value
}
