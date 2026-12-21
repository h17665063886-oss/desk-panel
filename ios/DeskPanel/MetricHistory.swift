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
        case .disk: return "硬盘占用率"
        case .network: return "网络吞吐（收发合计）"
        case .battery: return "电池电量"
        case .chip: return "芯片负载（CPU 使用率估算）"
        }
    }
}

struct HistoryPoint: Identifiable, Equatable {
    let time: Date
    let value: Double
    var id: Int { Int(time.timeIntervalSince1970 / 60) }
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

    @Published private(set) var revision = 0
    @Published private(set) var storedBytes = 0
    @Published private(set) var latestError: String?

    let fileURL: URL
    private var startMinute: Int64 = 0
    /// [指标][分钟槽]，65535 表示该分钟没有采样。
    private var buckets: [[UInt16]]
    private var currentMinute: Int64 = 0
    private var sums = [Double](repeating: 0, count: MetricKind.allCases.count)
    private var counts = [Int](repeating: 0, count: MetricKind.allCases.count)
    private var hasSamples = false

    init(fileURL: URL? = nil) {
        if let fileURL {
            self.fileURL = fileURL
        } else {
            let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first!
            self.fileURL = docs.appendingPathComponent("metrics-history.zlib")
        }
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
        } else {
            if let attrs = try? FileManager.default.attributesOfItem(atPath: self.fileURL.path),
               let size = attrs[.size] as? NSNumber {
                storedBytes = size.intValue
            }
        }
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
    }

    /// 读取按时间升序排列的可用点（自动跳过没有采样的分钟）。
    func series(for kind: MetricKind, now: Date = Date()) -> [HistoryPoint] {
        let i = Self.index(of: kind)
        let nowMinute = Int64(now.timeIntervalSince1970) / Int64(Self.bucketSeconds)
        var points: [HistoryPoint] = []
        guard startMinute > 0 else { return points }
        for slot in 0..<Self.windowMinutes {
            let minute = startMinute + Int64(slot)
            if minute > nowMinute { break }
            var q = buckets[i][slot]
            if minute == currentMinute, counts[i] > 0 {
                q = Self.quantize(index: i, value: sums[i] / Double(counts[i]))
            }
            guard q != Self.sentinel else { continue }
            let value = Self.dequantize(index: i, quantized: q)
            points.append(HistoryPoint(
                time: Date(timeIntervalSince1970: TimeInterval(minute * Int64(Self.bucketSeconds))),
                value: value
            ))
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
            storedBytes = compressed.count
            latestError = nil
            revision += 1
            return true
        } catch {
            latestError = error.localizedDescription
            return false
        }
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
