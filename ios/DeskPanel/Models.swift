import Foundation
import UIKit
import Darwin

// MARK: - 数据模型

struct MemInfo: Decodable { var used: Double?; var total: Double?; var pct: Double? }
struct DiskInfo: Decodable { var total: Double?; var used: Double?; var avail: Double?; var pct: Double? }
struct NetInfo: Decodable { var rx: Double?; var tx: Double? }
struct BattInfo: Decodable { var pct: Double?; var status: String?; var ac: Bool? }
struct CtlVals: Decodable { var volume: Double?; var muted: Bool?; var brightness: Double?; var ok: Bool? }
struct CtlInfo: Decodable {
    var rev: Int?
    var vals: CtlVals?
    private var flatVolume: Double?
    private var flatMuted: Bool?
    private var flatBrightness: Double?
    private var flatOK: Bool?
    var volume: Double? { vals?.volume ?? flatVolume }
    var muted: Bool? { vals?.muted ?? flatMuted }
    var brightness: Double? { vals?.brightness ?? flatBrightness }
    var ok: Bool? { vals?.ok ?? flatOK }

    enum CodingKeys: String, CodingKey { case rev, vals, volume, muted, brightness, ok }

    /// `/api/controls` 用嵌套的 vals；`/api/stats` 用扁平字段，两者都兼容。
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        rev = try c.decodeIfPresent(Int.self, forKey: .rev)
        vals = try c.decodeIfPresent(CtlVals.self, forKey: .vals)
        flatVolume = try c.decodeIfPresent(Double.self, forKey: .volume)
        flatMuted = try c.decodeIfPresent(Bool.self, forKey: .muted)
        flatBrightness = try c.decodeIfPresent(Double.self, forKey: .brightness)
        flatOK = try c.decodeIfPresent(Bool.self, forKey: .ok)
    }
}

// MARK: - 指标显示格式

enum MetricFormat {
    /// 字节速率拆分为数值 + 单位。达到 1 MB/s 后自动改用 MB/s，避免长数字挤压卡片。
    static func rateParts(_ bytesPerSecond: Double) -> (value: String, unit: String) {
        let bytes = max(0, bytesPerSecond)
        if bytes >= 1_048_576 {
            return (String(format: "%.1f", bytes / 1_048_576), "MB/s")
        }
        if bytes >= 1024 {
            return (String(format: "%.0f", bytes / 1024), "KB/s")
        }
        return (String(format: "%.0f", bytes), "B/s")
    }

    static func rateText(_ bytesPerSecond: Double) -> String {
        let parts = rateParts(bytesPerSecond)
        return "\(parts.value) \(parts.unit)"
    }
}

enum UI {
    /// 屏幕真实横竖屏（避免在 TabView 里被错误的 proposal 误导）
    static var forcedLandscape: Bool {
        ProcessInfo.processInfo.arguments.contains("--force-landscape")
    }
    static var landscape: Bool {
        if forcedLandscape { return true }
        if let sc = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).first {
            let b = sc.screen.bounds
            if b.width > 1, b.height > 1 { return b.width > b.height }
        }
        let b = UIScreen.main.bounds
        return b.width > b.height
    }
    static var size: CGSize {
        if let w = UIApplication.shared.connectedScenes
            .compactMap({ $0 as? UIWindowScene }).first?.windows.first {
            let b = w.bounds.size
            if b.width > 1, b.height > 1 { return b }
        }
        return UIScreen.main.bounds.size
    }
    /// 刘海 / 圆角安全区。根视图 ignoresSafeArea 后 SwiftUI 的 insets 会归零，
    /// 这里直接读窗口的真实安全区；拿不到时按 iPhone 横屏兜底。
    static var insets: UIEdgeInsets {
        if let w = UIApplication.shared.connectedScenes
            .compactMap({ $0 as? UIWindowScene }).first?.windows.first {
            let i = w.safeAreaInsets
            if i.left + i.right + i.top + i.bottom > 1 { return i }
        }
        return landscape ? UIEdgeInsets(top: 0, left: 47, bottom: 21, right: 47) : .zero
    }
}

struct MediaInfo: Decodable {
    var playing: Bool? = false
    var title: String? = nil
    var artist: String? = nil
    var album: String? = nil
    var dur: Double? = 0
    var pos: Double? = 0
    var art: String? = nil
    var lyrics: String? = nil
    /// music / kugou / mediaremote；旧版 state.json 没有这个字段
    var src: String? = nil
    var pname: String? = nil
}

struct Stats: Decodable {
    var cpu: Double? = nil
    var cpuHist: [Double]? = nil
    var mem: MemInfo? = nil
    var disk: DiskInfo? = nil
    var net: NetInfo? = nil
    var netHist: [Double]? = nil
    var battery: BattInfo? = nil
    var media: MediaInfo? = nil
    var ctl: CtlInfo? = nil
    var chip: String? = nil
    var osver: String? = nil
    var uptime: Double? = nil
    var load: [Double]? = nil
    var host: String? = nil
    var ip: String? = nil
    var port: Int? = nil
    /// 服务端生成快照的毫秒时间戳，用于判断数据线 state.json 是否还在更新
    var now: Double? = nil
    var resign: ResignInfo? = nil
    // 以下为新增字段（旧版 Mac 服务没有这些键时全部nil，页面自动隐藏）
    var macModel: String? = nil
    var macModelName: String? = nil
    var lanIp: String? = nil
    var phone: PhoneInfo? = nil
}

struct ResignInfo: Decodable { var ok: Bool?; var daysLeft: Int? }

struct PhoneInfo: Decodable {
    var model: String? = nil
    var identifier: String? = nil
    var name: String? = nil
    var os: String? = nil
    var at: Double? = nil
}

struct AppItem: Decodable, Identifiable {
    var bid: String
    var name: String
    var id: String { bid }
}

struct AppsFile: Decodable { var rev: Int?; var apps: [AppItem]? }

struct IconsFile: Decodable { var rev: Int?; var icons: [String: String]? }

struct Track: Decodable, Identifiable {
    var pid: String
    var name: String
    var artist: String? = nil
    var album: String? = nil
    var dur: Double? = nil
    var id: String { pid }
}

struct PlaylistCur: Decodable { var pid: String? = nil; var index: Int? = nil }

struct Playlist: Decodable {
    var rev: Int? = nil
    var name: String? = nil
    /// 服务端 /api/playlist 用的字段名是 list（对应 Apple Music 当前列表名）
    var list: String? = nil
    var at: Double? = nil
    var cur: PlaylistCur? = nil
    var shuffle: Bool? = nil
    var repeatMode: String? = nil
    var tracks: [Track]? = nil

    enum CodingKeys: String, CodingKey {
        case rev, name, list, at, cur, shuffle, tracks
        case repeatMode = "repeat"
    }
}

struct CoversFile: Decodable {
    var rev: Int? = nil
    var covers: [String: String]? = nil
}

// MARK: - 详情页：分项占用程序

struct ProcessItem: Decodable, Identifiable, Equatable {
    var name: String
    var value: Double
    var id: String { name }
}

struct ProcessKindData: Decodable {
    var title: String? = nil
    var unit: String? = nil
    var note: String? = nil
    var items: [ProcessItem]? = nil
    var available: Bool? = nil
    var reason: String? = nil
    var updatedAt: Double? = nil
}

struct ProcessPayload: Decodable {
    var rev: Int? = nil
    var at: Double? = nil
    var kinds: [String: ProcessKindData]? = nil
}

// MARK: - 连接方式 / 本机型号

enum ConnMode: String {
    case usb
    case lan

    var title: String { self == .lan ? "同一网络" : "数据线" }
}

struct DeviceSnapshot {
    let model: String
    let identifier: String
    let name: String
    let os: String

    var key: String { model + "|" + identifier + "|" + name + "|" + os }

    func payload(ts: Int = Int(Date().timeIntervalSince1970)) -> [String: Any] {
        ["model": model, "identifier": identifier, "name": name, "os": os, "ts": ts]
    }
}

/// 手机型号识别：优先 sysctl hw.machine，回退 utsname.machine；查本地映射表，未知型号回退原始标识。
enum DeviceIdentity {
    static let modelMap: [String: String] = [
        // iPhone SE
        "iPhone8,4": "iPhone SE (第 1 代)",
        "iPhone12,8": "iPhone SE (第 2 代)",
        "iPhone14,6": "iPhone SE (第 3 代)",
        // iPhone X / XS / XR / 11
        "iPhone10,3": "iPhone X", "iPhone10,6": "iPhone X",
        "iPhone11,2": "iPhone XS", "iPhone11,4": "iPhone XS Max", "iPhone11,6": "iPhone XS Max",
        "iPhone11,8": "iPhone XR",
        "iPhone12,1": "iPhone 11", "iPhone12,3": "iPhone 11 Pro", "iPhone12,5": "iPhone 11 Pro Max",
        // iPhone 8 / 8 Plus
        "iPhone10,1": "iPhone 8", "iPhone10,4": "iPhone 8",
        "iPhone10,2": "iPhone 8 Plus", "iPhone10,5": "iPhone 8 Plus",
        // iPhone 12
        "iPhone13,1": "iPhone 12 mini", "iPhone13,2": "iPhone 12",
        "iPhone13,3": "iPhone 12 Pro", "iPhone13,4": "iPhone 12 Pro Max",
        // iPhone 13
        "iPhone14,2": "iPhone 13 Pro", "iPhone14,3": "iPhone 13 Pro Max",
        "iPhone14,4": "iPhone 13 mini", "iPhone14,5": "iPhone 13",
        // iPhone 14
        "iPhone14,7": "iPhone 14", "iPhone14,8": "iPhone 14 Plus",
        "iPhone15,2": "iPhone 14 Pro", "iPhone15,3": "iPhone 14 Pro Max",
        // iPhone 15
        "iPhone15,4": "iPhone 15", "iPhone15,5": "iPhone 15 Plus",
        "iPhone16,1": "iPhone 15 Pro", "iPhone16,2": "iPhone 15 Pro Max",
        // iPhone 16
        "iPhone17,1": "iPhone 16 Pro", "iPhone17,2": "iPhone 16 Pro Max",
        "iPhone17,3": "iPhone 16", "iPhone17,4": "iPhone 16 Plus",
        "iPhone17,5": "iPhone 16e",
        // iPhone 17 / Air / 17e
        "iPhone18,1": "iPhone 17 Pro", "iPhone18,2": "iPhone 17 Pro Max",
        "iPhone18,3": "iPhone 17", "iPhone18,4": "iPhone Air", "iPhone18,5": "iPhone 17e",
    ]

    static func sysctlString(_ name: String) -> String? {
        var size = 0
        guard sysctlbyname(name, nil, &size, nil, 0) == 0, size > 0 else { return nil }
        var buf = [CChar](repeating: 0, count: size)
        guard sysctlbyname(name, &buf, &size, nil, 0) == 0 else { return nil }
        let s = String(cString: buf)
        return s.isEmpty ? nil : s
    }

    static func utsnameMachine() -> String? {
        var info = utsname()
        guard uname(&info) == 0 else { return nil }
        let bytes = Mirror(reflecting: info.machine).children.compactMap { $0.value as? Int8 }
        let raw = bytes.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }
        guard !raw.isEmpty else { return nil }
        return String(bytes: raw, encoding: .utf8)
    }

    static func machine() -> String {
        if let m = sysctlString("hw.machine"), !m.isEmpty { return m }
        if let m = utsnameMachine(), !m.isEmpty { return m }
        return "iPhone"
    }

    static func modelName(for identifier: String) -> String {
        modelMap[identifier] ?? identifier
    }

    static func snapshot() -> DeviceSnapshot {
        let identifier = machine()
        return DeviceSnapshot(
            model: modelName(for: identifier),
            identifier: identifier,
            name: UIDevice.current.name,
            os: "iOS " + UIDevice.current.systemVersion
        )
    }
}
