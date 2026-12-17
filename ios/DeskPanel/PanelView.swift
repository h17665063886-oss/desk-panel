import SwiftUI
import UIKit
import Combine
import Darwin
import Network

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

private struct BridgeHead: Decodable { var t: String? }
private struct BridgeFrame<T: Decodable>: Decodable { var t: String?; var d: T? }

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

// MARK: - Store：USB 模式每 0.5 秒读 App 容器 JSON；LAN 模式每秒 HTTP 轮询 Mac

@MainActor
final class PanelStore: ObservableObject {
    @Published var stats: Stats?
    @Published var media: MediaInfo?
    @Published var apps: [AppItem] = []
    @Published var icons: [String: UIImage] = [:]
    @Published var controls: CtlInfo?
    @Published var playlist: Playlist?
    @Published var covers: [String: UIImage] = [:]
    @Published var connected: Bool = false
    @Published var artwork: UIImage?
    @Published var connMode: ConnMode = .usb
    @Published var lanIP: String = ""
    @Published var lanToken: String = ""
    @Published var showConnSheet: Bool = false

    private var timer: Timer?
    private var lastArtKey = ""
    private var lastCoversRev = -1
    private var mediaFileStamp: Date?
    private var lastMediaArt = ""

    // LAN 通道
    private var lanTask: Task<Void, Never>?
    private var lanGen = 0
    private var lanFails = 0
    private var lanCoversRev = -1
    private var lanAppsRev = -1
    private var lanIconsRev = -1
    private var lanPlaylistRev = -1
    private let lanSession: URLSession = {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.timeoutIntervalForRequest = 2.5
        cfg.timeoutIntervalForResource = 4
        cfg.waitsForConnectivity = false
        cfg.requestCachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        return URLSession(configuration: cfg)
    }()

    // 设备登记 / 命令序号
    private var started = false
    private var lastDeviceKey = ""
    private var lastPostedDeviceKey = ""
    private var lastDevicePostAt: Double = 0
    private var lastSeq: Int = 0
    private var deviceCache: DeviceSnapshot?
    private var deviceCacheAt: TimeInterval = 0

    // USB 常驻 TCP 桥：Mac usb-sync 通过 usbmuxd 连到 App 内 127.0.0.1:8788
    private var bridge: USBCommandServer?
    private var bridgeConnected = false
    private var bridgeLastFrameAt: Double = 0
    private let bridgePort: UInt16 = 8788

    private let modeKey = "connMode"
    private let ipKey = "lanIP"
    private let tokenKey = "lanToken"

    private var docs: URL { FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0] }

    init() {
        let d = UserDefaults.standard
        if let raw = d.string(forKey: "connMode"), let m = ConnMode(rawValue: raw) { connMode = m }
        lanIP = d.string(forKey: "lanIP") ?? ""
        lanToken = d.string(forKey: "lanToken") ?? ""
    }

    /// 左上角状态标签文案：未连接 / 数据线 / 同一网络
    var linkLabel: String { connected ? connMode.title : "未连接" }

    /// Mac 型号说明行（主机信息附近用）
    var macModelLine: String? {
        guard let id = stats?.macModel, !id.isEmpty else { return nil }
        if let name = stats?.macModelName, !name.isEmpty { return "\(name) · \(id)" }
        return id
    }

    func start() {
        guard !started else { return }
        started = true
        startChannel()
    }

    /// 切换通道：先停旧定时器 / 旧轮询，再启动新模式。
    private func startChannel() {
        timer?.invalidate()
        timer = nil
        lanTask?.cancel()
        lanTask = nil
        lanGen += 1
        lanFails = 0
        if connMode == .usb {
            startUSBBridge()
            let t = Timer(timeInterval: 0.5, repeats: true) { [weak self] _ in
                Task { @MainActor in self?.tick() }
            }
            RunLoop.main.add(t, forMode: .common)
            timer = t
            writeDeviceIfNeeded(force: true)
            tick()
        } else {
            stopUSBBridge()
            startLanLoop()
        }
    }

    /// 保存连接方式并立即切换（UserDefaults 持久化）。
    func applyConnection(mode: ConnMode, ip: String, token: String) {
        let cleanIp = ip.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanToken = token.trimmingCharacters(in: .whitespacesAndNewlines)
        let d = UserDefaults.standard
        d.set(mode.rawValue, forKey: modeKey)
        d.set(cleanIp, forKey: ipKey)
        d.set(cleanToken, forKey: tokenKey)
        connMode = mode
        lanIP = cleanIp
        lanToken = cleanToken
        connected = false
        lanCoversRev = -1
        lanAppsRev = -1
        lanIconsRev = -1
        lanPlaylistRev = -1
        bridgeConnected = false
        bridgeLastFrameAt = 0
        lastDevicePostAt = 0
        startChannel()
    }

    private func read<T: Decodable>(_ name: String, as _: T.Type) -> T? {
        let url = docs.appendingPathComponent(name)
        guard let d = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(T.self, from: d)
    }

    // MARK: USB（文件）通道 —— 保持原有逻辑

    // MARK: USB（TCP 桥）通道

    private var bridgeUsable: Bool {
        bridgeConnected && (Date().timeIntervalSince1970 * 1000 - bridgeLastFrameAt) < 5000
    }

    private func startUSBBridge() {
        if bridge == nil {
            let b = USBCommandServer(port: bridgePort)
            b.onConnect = { [weak self] in self?.bridgeDidConnect() }
            b.onDisconnect = { [weak self] in self?.bridgeDidDisconnect() }
            b.onFrame = { [weak self] data in self?.handleBridgeFrame(data) }
            bridge = b
        }
        bridge?.start()
    }

    private func stopUSBBridge() {
        bridge?.stop()
        bridgeConnected = false
        bridgeLastFrameAt = 0
    }

    private func bridgeDidConnect() {
        bridgeConnected = true
        bridgeLastFrameAt = Date().timeIntervalSince1970 * 1000
        let snap = deviceSnapshot()
        let hello: [String: Any] = [
            "t": "hello", "v": 1,
            "at": Int(Date().timeIntervalSince1970 * 1000),
            "device": snap.payload(),
        ]
        if bridge?.sendJSON(hello) != true { bridgeConnected = false }
    }

    private func bridgeDidDisconnect() {
        bridgeConnected = false
        bridgeLastFrameAt = 0
        DispatchQueue.main.async { [weak self] in self?.tick() }
    }

    private func handleBridgeFrame(_ data: Data) {
        guard connMode == .usb else { return }
        bridgeConnected = true
        bridgeLastFrameAt = Date().timeIntervalSince1970 * 1000
        connected = true
        guard let head = try? JSONDecoder().decode(BridgeHead.self, from: data), let t = head.t else { return }
        let dec = JSONDecoder()
        switch t {
        case "stats":
            if let f = try? dec.decode(BridgeFrame<Stats>.self, from: data), let s = f.d {
                stats = s
                if let m = s.media { applyMedia(m) }
                if let c = s.ctl, (c.rev ?? 0) >= (controls?.rev ?? -1) { controls = c }
                if let a = s.media?.art, !a.isEmpty, a != lastMediaArt {
                    lastMediaArt = a
                    artwork = Self.decodeImage(a)
                }
            }
        case "ctl":
            if let f = try? dec.decode(BridgeFrame<CtlInfo>.self, from: data), let c = f.d,
               (c.rev ?? 0) >= (controls?.rev ?? -1) {
                controls = c
            }
        case "media":
            if let f = try? dec.decode(BridgeFrame<MediaInfo>.self, from: data), let m = f.d { applyMedia(m) }
        case "playlist":
            if let f = try? dec.decode(BridgeFrame<Playlist>.self, from: data), let p = f.d { playlist = p }
        case "apps":
            if let f = try? dec.decode(BridgeFrame<AppsFile>.self, from: data), let a = f.d?.apps { apps = a }
        case "icons":
            if let f = try? dec.decode(BridgeFrame<IconsFile>.self, from: data), let map = f.d?.icons {
                var out: [String: UIImage] = [:]
                for (k, v) in map { if let img = Self.decodeImage(v) { out[k] = img } }
                icons = out
            }
        case "covers":
            if let f = try? dec.decode(BridgeFrame<CoversFile>.self, from: data), let map = f.d?.covers {
                var next: [String: UIImage] = [:]
                for (pid, uri) in map {
                    if let old = covers[pid] { next[pid] = old }
                    else if let img = Self.decodeImage(uri) { next[pid] = img }
                }
                covers = next
            }
        case "ping":
            guard var obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return }
            obj["t"] = "pong"
            obj["phoneAt"] = Int(Date().timeIntervalSince1970 * 1000)
            _ = bridge?.sendJSON(obj)
        default:
            break
        }
    }

    private func tick() {
        guard connMode == .usb else { return }
        writeDeviceIfNeeded()
        if bridgeUsable {
            connected = true
            return
        }

        if let s: Stats = read("state.json", as: Stats.self), usbStateIsFresh(s) {
            stats = s
            connected = true
            if let m = s.media { applyMedia(m) }
            if let c = s.ctl { controls = c }
            if let a = s.media?.art, !a.isEmpty, a != lastMediaArt {
                lastMediaArt = a
                artwork = Self.decodeImage(a)
            }
        } else {
            if let m: MediaInfo = read("media.json", as: MediaInfo.self) { applyMedia(m) }
            let stateURL = docs.appendingPathComponent("state.json")
            let exists = FileManager.default.fileExists(atPath: stateURL.path)
            // 文件在、但刚好被重写导致这一拍解析失败时，保留上一拍状态，避免 0.5 秒闪红。
            if !exists || !usbStateIsFresh(nil) { connected = false }
        }

        let mediaURL = docs.appendingPathComponent("media.json")
        if let attrs = try? FileManager.default.attributesOfItem(atPath: mediaURL.path),
           let md = attrs[.modificationDate] as? Date,
           mediaFileStamp != md {
            mediaFileStamp = md
            if let m: MediaInfo = read("media.json", as: MediaInfo.self) { applyMedia(m) }
        }

        if let f: AppsFile = read("apps.json", as: AppsFile.self), let list = f.apps, apps.count != list.count {
            apps = list
        }
        if let f: IconsFile = read("icons.json", as: IconsFile.self), let map = f.icons, icons.count != map.count {
            var out: [String: UIImage] = [:]
            for (k, v) in map { if let img = Self.decodeImage(v) { out[k] = img } }
            icons = out
        }
        if let p: Playlist = read("playlist.json", as: Playlist.self) { playlist = p }
        if let c: CtlInfo = read("controls.json", as: CtlInfo.self) {
            // state.json 的 ctl 更新(rev 更大)时，不让旧的 controls.json 把它盖回去。
            if (c.rev ?? 0) >= (controls?.rev ?? -1) { controls = c }
        }
        if let cv: CoversFile = read("covers.json", as: CoversFile.self),
           let map = cv.covers, (cv.rev ?? 0) != lastCoversRev {
            lastCoversRev = cv.rev ?? 0
            var next: [String: UIImage] = [:]
            for (pid, uri) in map {
                if let old = covers[pid] { next[pid] = old }
                else if let img = Self.decodeImage(uri) { next[pid] = img }
            }
            covers = next
        }

    }

    /// 数据线模式的心跳：state.json 超过 12 秒没有更新就视为未连接电脑。
    /// 优先看手机端文件修改时间，旧版服务端没有 now 字段时也能工作；再看服务端时间戳兜底。
    private func usbStateIsFresh(_ s: Stats?, now: Date = Date()) -> Bool {
        let stateURL = docs.appendingPathComponent("state.json")
        if let attrs = try? FileManager.default.attributesOfItem(atPath: stateURL.path),
           let modified = attrs[.modificationDate] as? Date,
           abs(now.timeIntervalSince(modified)) <= 12 {
            return true
        }
        if let ms = s?.now, ms > 0 {
            return abs(now.timeIntervalSince1970 - ms / 1000) <= 12
        }
        return false
    }

    /// 缓存本机快照 5 秒：USB tick 每 0.5 秒跑一次，不需要每次都 sysctl + 读设备名。
    private func deviceSnapshot(force: Bool = false) -> DeviceSnapshot {
        let now = Date().timeIntervalSince1970
        if !force, let c = deviceCache, now - deviceCacheAt < 5 { return c }
        let s = DeviceIdentity.snapshot()
        deviceCache = s
        deviceCacheAt = now
        return s
    }

    /// 仅 USB 模式写 Documents/device.json：启动 / 切回 USB 时强制写一次，值变化时也写。
    private func writeDeviceIfNeeded(force: Bool = false) {
        guard connMode == .usb else { return }
        let snap = deviceSnapshot(force: force)
        if !force && snap.key == lastDeviceKey { return }
        guard let data = try? JSONSerialization.data(withJSONObject: snap.payload(), options: [.sortedKeys]) else { return }
        do {
            try data.write(to: docs.appendingPathComponent("device.json"), options: .atomic)
            lastDeviceKey = snap.key
        } catch { /* 写盘失败下次再试 */ }
    }

    // MARK: LAN（HTTP）通道

    static func lanBaseURL(_ raw: String) -> URL? {
        var s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !s.isEmpty else { return nil }
        if !s.lowercased().hasPrefix("http://") && !s.lowercased().hasPrefix("https://") { s = "http://" + s }
        guard var c = URLComponents(string: s), let host = c.host, !host.isEmpty else { return nil }
        if c.port == nil { c.port = 8787 }
        c.path = ""
        c.query = nil
        c.fragment = nil
        c.user = nil
        c.password = nil
        return c.url
    }

    private func lanRequest(path: String, method: String = "GET", body: Data? = nil) -> URLRequest? {
        guard let base = Self.lanBaseURL(lanIP),
              let url = URL(string: base.absoluteString + path) else { return nil }
        var req = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalAndRemoteCacheData, timeoutInterval: 2.5)
        req.httpMethod = method
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        if !lanToken.isEmpty { req.setValue(lanToken, forHTTPHeaderField: "x-axiom-token") }
        if let body = body {
            req.httpBody = body
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        return req
    }

    private func fetchLAN(_ path: String) async -> Data? {
        guard let req = lanRequest(path: path) else { return nil }
        guard let (data, resp) = try? await lanSession.data(for: req),
              (resp as? HTTPURLResponse)?.statusCode == 200 else { return nil }
        return data
    }

    private func startLanLoop() {
        lanTask?.cancel()
        lanGen += 1
        let gen = lanGen
        lanFails = 0
        lanTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                guard let self = self else { return }
                if self.connMode != .lan || self.lanGen != gen { return }
                _ = await self.lanCycle(gen: gen)
                if Task.isCancelled { return }
                try? await Task.sleep(nanoseconds: 1_000_000_000)
            }
        }
    }

    /// 一轮 LAN 轮询：/api/stats 是心跳；成功后并发地（顺序 await，同一轮内）刷新其余 6 个接口。
    private func lanCycle(gen: Int) async -> Bool {
        guard connMode == .lan, lanGen == gen, let statsReq = lanRequest(path: "/api/stats") else { return false }
        do {
            let (data, resp) = try await lanSession.data(for: statsReq)
            guard let http = resp as? HTTPURLResponse, http.statusCode == 200 else { throw URLError(.badServerResponse) }
            let s = try JSONDecoder().decode(Stats.self, from: data)
            guard connMode == .lan, lanGen == gen else { return false }

            lanFails = 0
            connected = true
            stats = s
            if let m = s.media { applyMedia(m) }

            let decoder = JSONDecoder()
            if let d = await fetchLAN("/api/controls"), let c = try? decoder.decode(CtlInfo.self, from: d) {
                guard connMode == .lan, lanGen == gen else { return false }
                controls = c
            }
            if let d = await fetchLAN("/api/media"), let m = try? decoder.decode(MediaInfo.self, from: d) {
                guard connMode == .lan, lanGen == gen else { return false }
                applyMedia(m)
            }
            if let d = await fetchLAN("/api/playlist"), let p = try? decoder.decode(Playlist.self, from: d) {
                guard connMode == .lan, lanGen == gen else { return false }
                let rev = p.rev ?? 0
                if rev != lanPlaylistRev || playlist == nil {
                    lanPlaylistRev = rev
                    playlist = p
                }
            }
            if let d = await fetchLAN("/api/covers"), let cv = try? decoder.decode(CoversFile.self, from: d) {
                guard connMode == .lan, lanGen == gen else { return false }
                applyLanCovers(cv)
            }
            if let d = await fetchLAN("/api/apps"), let a = try? decoder.decode(AppsFile.self, from: d), let list = a.apps {
                guard connMode == .lan, lanGen == gen else { return false }
                let rev = a.rev ?? -1
                if rev != lanAppsRev || apps.count != list.count {
                    lanAppsRev = rev
                    apps = list
                }
            }
            if let d = await fetchLAN("/api/icons"), let ic = try? decoder.decode(IconsFile.self, from: d), let map = ic.icons {
                guard connMode == .lan, lanGen == gen else { return false }
                let rev = ic.rev ?? -1
                if rev != lanIconsRev || icons.count != map.count {
                    lanIconsRev = rev
                    var out: [String: UIImage] = [:]
                    for (k, v) in map { if let img = Self.decodeImage(v) { out[k] = img } }
                    icons = out
                }
            }
            await postDeviceIfNeeded()
            return true
        } catch {
            guard connMode == .lan, lanGen == gen else { return false }
            lanFails += 1
            if lanFails >= 2 { connected = false }
            return false
        }
    }

    private func applyLanCovers(_ cv: CoversFile) {
        guard let map = cv.covers else { return }
        let rev = cv.rev ?? 0
        guard rev != lanCoversRev else { return }
        lanCoversRev = rev
        var next: [String: UIImage] = [:]
        for (pid, uri) in map {
            if let old = covers[pid] { next[pid] = old }
            else if let img = Self.decodeImage(uri) { next[pid] = img }
        }
        covers = next
    }

    /// LAN 模式把本机型号 POST 给 Mac（/api/device）；值变化或每 30 秒登记一次。
    private func postDeviceIfNeeded() async {
        guard connMode == .lan else { return }
        let snap = deviceSnapshot()
        let now = Date().timeIntervalSince1970
        if snap.key == lastPostedDeviceKey, now - lastDevicePostAt < 30 { return }
        guard let body = try? JSONSerialization.data(withJSONObject: snap.payload()),
              let req = lanRequest(path: "/api/device", method: "POST", body: body) else { return }
        if let (_, resp) = try? await lanSession.data(for: req),
           (resp as? HTTPURLResponse)?.statusCode == 200 {
            lastPostedDeviceKey = snap.key
            lastDevicePostAt = now
        }
    }

    // MARK: 共用

    private func applyMedia(_ m: MediaInfo) {
        media = m
        if let a = m.art, !a.isEmpty, a != lastArtKey {
            lastArtKey = a
            artwork = Self.decodeImage(a)
        }
    }

    nonisolated static func decodeImage(_ s: String) -> UIImage? {
        guard let comma = s.firstIndex(of: ",") else { return nil }
        let b64 = String(s[s.index(after: comma)...])
        guard let data = Data(base64Encoded: b64, options: .ignoreUnknownCharacters) else { return nil }
        return UIImage(data: data)
    }

    /// USB 模式：控制指令写回 App 容器，Mac 端 usb-sync 经数据线取走执行。
    private func writeCmdFile(_ payload: [String: Any]) {
        let url = docs.appendingPathComponent("cmd.json")
        if let d = try? JSONSerialization.data(withJSONObject: payload) {
            try? d.write(to: url, options: .atomic)
        }
    }

    /// LAN 模式：POST http://<ip>:8787/cmd（带令牌），不写 cmd.json，避免 USB 桥重复执行。
    private func postLanCmd(_ payload: [String: Any]) {
        guard let data = try? JSONSerialization.data(withJSONObject: payload),
              let req = lanRequest(path: "/cmd", method: "POST", body: data) else { return }
        lanSession.dataTask(with: req) { _, _, _ in }.resume()
    }

    func send(_ obj: [String: Any]) {
        var payload = obj
        lastSeq = max(Int(Date().timeIntervalSince1970 * 1_000_000), lastSeq + 1)
        payload["seq"] = lastSeq
        switch connMode {
        case .usb:
            if bridgeUsable, bridge?.sendJSON(payload) == true { return }
            writeCmdFile(payload)
        case .lan:
            postLanCmd(payload)
        }
    }
}

// MARK: - 主题模型与持久化

/// 用户可自定义的 8 个主题角色。其余颜色由这 8 项按固定规则派生，保证整套界面一起变化。
enum ThemeColorRole: String, CaseIterable, Identifiable {
    case background, surface, text, accent, secondary, success, warning, danger

    var id: String { rawValue }

    var title: String {
        switch self {
        case .background: return "背景色"
        case .surface: return "卡片色"
        case .text: return "文字色"
        case .accent: return "主色"
        case .secondary: return "副色"
        case .success: return "成功色"
        case .warning: return "警告色"
        case .danger: return "危险色"
        }
    }

    var keyPath: WritableKeyPath<ThemePalette, String> {
        switch self {
        case .background: return \.background
        case .surface: return \.surface
        case .text: return \.text
        case .accent: return \.accent
        case .secondary: return \.secondary
        case .success: return \.success
        case .warning: return \.warning
        case .danger: return \.danger
        }
    }
}

struct ThemePalette: Codable, Equatable {
    var background: String
    var surface: String
    var text: String
    var accent: String
    var secondary: String
    var success: String
    var warning: String
    var danger: String

    static let mocha = ThemePalette(
        background: "#11111B", surface: "#1E1E2E", text: "#CDD6F4",
        accent: "#89B4FA", secondary: "#CBA6F7", success: "#A6E3A1",
        warning: "#FAB387", danger: "#F38BA8"
    )
    static let nord = ThemePalette(
        background: "#2E3440", surface: "#3B4252", text: "#ECEFF4",
        accent: "#88C0D0", secondary: "#B48EAD", success: "#A3BE8C",
        warning: "#EBCB8B", danger: "#BF616A"
    )
    static let rose = ThemePalette(
        background: "#191724", surface: "#1F1D2E", text: "#E0DEF4",
        accent: "#EBBCBA", secondary: "#C4A7E7", success: "#9CCFD8",
        warning: "#F6C177", danger: "#EB6F92"
    )
    static let forest = ThemePalette(
        background: "#2D353B", surface: "#343F44", text: "#D3C6AA",
        accent: "#7FBBB3", secondary: "#D699B6", success: "#A7C080",
        warning: "#DBBC7F", danger: "#E67E80"
    )
    static let gruvbox = ThemePalette(
        background: "#282828", surface: "#3C3836", text: "#EBDBB2",
        accent: "#83A598", secondary: "#D3869B", success: "#B8BB26",
        warning: "#FABD2F", danger: "#FB4934"
    )
    static let tokyo = ThemePalette(
        background: "#1A1B26", surface: "#24283B", text: "#C0CAF5",
        accent: "#7AA2F7", secondary: "#BB9AF7", success: "#9ECE6A",
        warning: "#E0AF68", danger: "#F7768E"
    )

    var isValid: Bool {
        [background, surface, text, accent, secondary, success, warning, danger]
            .allSatisfy { ThemeRGB(hex: $0) != nil }
    }
}

struct ThemePreset: Identifiable {
    let id: String
    let name: String
    let subtitle: String
    let palette: ThemePalette
}

struct ThemeRGB {
    var r: Double
    var g: Double
    var b: Double

    init(r: Double, g: Double, b: Double) {
        self.r = r
        self.g = g
        self.b = b
    }

    init?(hex: String) {
        var s = hex.trimmingCharacters(in: .whitespacesAndNewlines)
        if s.hasPrefix("#") { s.removeFirst() }
        guard s.count == 6, let v = UInt32(s, radix: 16) else { return nil }
        r = Double((v >> 16) & 0xFF) / 255
        g = Double((v >> 8) & 0xFF) / 255
        b = Double(v & 0xFF) / 255
    }

    var color: Color { Color(red: r, green: g, blue: b) }

    var hex: String {
        let rr = Int((min(max(r, 0), 1) * 255).rounded())
        let gg = Int((min(max(g, 0), 1) * 255).rounded())
        let bb = Int((min(max(b, 0), 1) * 255).rounded())
        return String(format: "#%02X%02X%02X", rr, gg, bb)
    }

    func mixed(with other: ThemeRGB, amount: Double) -> ThemeRGB {
        let t = min(max(amount, 0), 1)
        return ThemeRGB(
            r: r + (other.r - r) * t,
            g: g + (other.g - g) * t,
            b: b + (other.b - b) * t
        )
    }
}

extension Color {
    init(themeHex hex: String) {
        self = ThemeRGB(hex: hex)?.color ?? .gray
    }

    /// SwiftUI ColorPicker -> sRGB Hex（仅保存颜色值，不保存透明度）。
    static func themeHex(from color: Color) -> String? {
        let ui = UIColor(color)
        var r: CGFloat = 0
        var g: CGFloat = 0
        var b: CGFloat = 0
        var a: CGFloat = 0
        if ui.getRed(&r, green: &g, blue: &b, alpha: &a) {
            return ThemeRGB(r: Double(r), g: Double(g), b: Double(b)).hex
        }
        let srgb = CGColorSpace(name: CGColorSpace.sRGB)!
        let cg = ui.cgColor.converted(to: srgb, intent: .defaultIntent, options: nil) ?? ui.cgColor
        guard let comps = cg.components else { return nil }
        if comps.count >= 3 {
            return ThemeRGB(r: Double(comps[0]), g: Double(comps[1]), b: Double(comps[2])).hex
        }
        if comps.count == 2 {
            return ThemeRGB(r: Double(comps[0]), g: Double(comps[0]), b: Double(comps[0])).hex
        }
        return nil
    }
}

/// 主题单例：预设与自定义色板写入 UserDefaults，重启后自动恢复。
final class ThemeManager: ObservableObject {
    static let shared = ThemeManager()
    static let customID = "custom"

    @Published private(set) var presetID: String = "mocha"
    @Published private(set) var customPalette: ThemePalette = .mocha
    /// 每次颜色变化递增；根视图用它刷新所有使用 T.* 的页面。
    @Published private(set) var revision: Int = 0

    let presets: [ThemePreset] = [
        ThemePreset(id: "mocha", name: "月夜", subtitle: "Catppuccin Mocha", palette: .mocha),
        ThemePreset(id: "nord", name: "北境", subtitle: "Nord", palette: .nord),
        ThemePreset(id: "rose", name: "绯雾", subtitle: "Rosé Pine", palette: .rose),
        ThemePreset(id: "forest", name: "森屿", subtitle: "Everforest", palette: .forest),
        ThemePreset(id: "gruvbox", name: "暖阳", subtitle: "Gruvbox", palette: .gruvbox),
        ThemePreset(id: "tokyo", name: "夜航", subtitle: "Tokyo Night", palette: .tokyo)
    ]

    private let presetKey = "axiom.theme.preset"
    private let customKey = "axiom.theme.custom"

    var activePalette: ThemePalette {
        if presetID == Self.customID { return customPalette }
        return presets.first { $0.id == presetID }?.palette ?? .mocha
    }

    var activeName: String {
        if presetID == Self.customID { return "自定义" }
        return presets.first { $0.id == presetID }?.name ?? "月夜"
    }

    private init() {
        let d = UserDefaults.standard
        if let id = d.string(forKey: presetKey),
           id == Self.customID || presets.contains(where: { $0.id == id }) {
            presetID = id
        }
        if let data = d.data(forKey: customKey),
           let saved = try? JSONDecoder().decode(ThemePalette.self, from: data),
           saved.isValid {
            customPalette = saved
        }
    }

    func selectPreset(_ id: String) {
        guard id == Self.customID || presets.contains(where: { $0.id == id }) else { return }
        guard id != presetID else { return }
        presetID = id
        persist()
        revision += 1
    }

    func setCustomColor(_ role: ThemeColorRole, hex: String) {
        let normalized = hex.uppercased()
        guard ThemeRGB(hex: normalized) != nil else { return }
        customPalette[keyPath: role.keyPath] = normalized
        if presetID != Self.customID { presetID = Self.customID }
        persist()
        revision += 1
    }

    /// 在自定义编辑区载入某个预设的颜色作为起点。
    func loadPresetIntoCustom(_ preset: ThemePreset) {
        customPalette = preset.palette
        presetID = Self.customID
        persist()
        revision += 1
    }

    private func persist() {
        let d = UserDefaults.standard
        d.set(presetID, forKey: presetKey)
        if let data = try? JSONEncoder().encode(customPalette) {
            d.set(data, forKey: customKey)
        }
    }
}

// MARK: - 主题色

enum T {
    private static var p: ThemePalette { ThemeManager.shared.activePalette }

    private static func mix(_ a: String, _ b: String, _ t: Double) -> Color {
        guard let ca = ThemeRGB(hex: a), let cb = ThemeRGB(hex: b) else { return .gray }
        return ca.mixed(with: cb, amount: t).color
    }

    // 基础表面
    static var crust: Color { Color(themeHex: p.background) }
    static var mantle: Color { mix(p.background, p.surface, 0.54) }
    static var base: Color { Color(themeHex: p.surface) }
    static var surface0: Color { mix(p.surface, p.text, 0.11) }
    static var surface1: Color { mix(p.surface, p.text, 0.23) }
    static var surface2: Color { mix(p.surface, p.text, 0.34) }
    static var overlay0: Color { mix(p.text, p.background, 0.52) }
    static var overlay1: Color { mix(p.text, p.background, 0.43) }
    static var overlay2: Color { mix(p.text, p.background, 0.31) }
    static var subtext0: Color { mix(p.text, p.background, 0.21) }
    static var subtext1: Color { mix(p.text, p.background, 0.10) }
    static var text: Color { Color(themeHex: p.text) }

    // 强调色
    static var blue: Color { Color(themeHex: p.accent) }
    static var mauve: Color { Color(themeHex: p.secondary) }
    static var green: Color { Color(themeHex: p.success) }
    static var peach: Color { Color(themeHex: p.warning) }
    static var pink: Color { mix(p.danger, p.secondary, 0.55) }
    static var sky: Color { Color(themeHex: p.accent) }
    static var teal: Color { Color(themeHex: p.success) }
    static var yellow: Color { Color(themeHex: p.warning) }
    static var red: Color { Color(themeHex: p.danger) }

    // 语义别名：沿用旧调用点的名称
    static var bg: Color { crust }
    static var card: Color { base }
    static var line: Color { surface1 }
    static var dim: Color { subtext0 }
    static var faint: Color { overlay2 }
    static var cyan: Color { blue }
    static var violet: Color { mauve }
    static var mint: Color { green }
    static var amber: Color { peach }

    /// 原生 Liquid Glass（iOS 26+）；旧系统退回当前主题的暗色玻璃
    @ViewBuilder
    static func glass<S: Shape>(_ shape: S) -> some View {
        Glassify(shape: shape)
    }
}

/// 把「原生玻璃 / 材质兜底」收敛成一个 View
struct Glassify<S: Shape>: View {
    let shape: S
    var body: some View {
        Color.clear
            .modifier(GlassBackdrop(shape: shape))
    }
}

struct GlassBackdrop<S: Shape>: ViewModifier {
    let shape: S
    @ViewBuilder
    func body(content: Content) -> some View {
        if #available(iOS 26.0, *) {
            content.glassEffect(.regular, in: shape)
                .overlay(shape.stroke(T.subtext1.opacity(0.16), lineWidth: 0.8))
        } else {
            content.background(
                shape.fill(LinearGradient(
                    colors: [T.surface0.opacity(0.72), T.base.opacity(0.64)],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                ))
            )
            .overlay(shape.stroke(T.subtext1.opacity(0.14), lineWidth: 0.8))
        }
    }
}

extension View {
    @ViewBuilder
    func glassPanel(_ radius: CGFloat = 22) -> some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        if #available(iOS 26.0, *) {
            self.glassEffect(.regular, in: shape)
                .overlay(shape.stroke(T.subtext1.opacity(0.18), lineWidth: 0.8))
        } else {
            self.background(
                shape.fill(LinearGradient(
                    colors: [T.surface0.opacity(0.74), T.base.opacity(0.66)],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                ))
            )
            .overlay(shape.stroke(T.subtext1.opacity(0.14), lineWidth: 0.8))
        }
    }

    @ViewBuilder
    func glassPill() -> some View {
        let shape = Capsule()
        if #available(iOS 26.0, *) {
            self.glassEffect(.regular, in: shape)
                .overlay(shape.stroke(T.subtext1.opacity(0.14), lineWidth: 0.8))
        } else {
            self.background(
                shape.fill(LinearGradient(
                    colors: [T.surface0.opacity(0.76), T.base.opacity(0.68)],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                ))
            )
            .overlay(shape.stroke(T.subtext1.opacity(0.12), lineWidth: 0.8))
        }
    }
}

// MARK: - 小部件

struct Sparkline: View {
    var values: [Double]
    var color: Color
    var logScale: Bool = false

    var body: some View {
        GeometryReader { geo in
            let pts = normalized(points: values, size: geo.size)
            ZStack {
                if pts.count > 1 {
                    Path { p in
                        p.move(to: pts[0])
                        for q in pts.dropFirst() { p.addLine(to: q) }
                    }
                    .stroke(color.opacity(0.95), style: StrokeStyle(lineWidth: 1.8, lineCap: .round, lineJoin: .round))
                    .shadow(color: color.opacity(0.55), radius: 3)

                    Path { p in
                        p.move(to: CGPoint(x: pts[0].x, y: geo.size.height))
                        for q in pts { p.addLine(to: q) }
                        p.addLine(to: CGPoint(x: pts.last!.x, y: geo.size.height))
                        p.closeSubpath()
                    }
                    .fill(LinearGradient(colors: [color.opacity(0.28), color.opacity(0.02)],
                                         startPoint: .top, endPoint: .bottom))
                }
            }
        }
    }

    private func normalized(points: [Double], size: CGSize) -> [CGPoint] {
        let v = points.suffix(40).map { $0.isFinite ? $0 : 0 }
        guard let mx = v.max(), mx > 0, v.count > 1 else {
            return (0..<max(v.count, 2)).map { i in
                CGPoint(x: size.width * CGFloat(i) / CGFloat(max(v.count - 1, 1)), y: size.height * 0.8)
            }
        }
        let step = size.width / CGFloat(v.count - 1)
        if logScale {
            let lv = v.map { log1p(max(0, $0)) }
            // 用 90 分位当上限：一次 5MB/s 的尖峰不该把后面几十秒压成一条线
            let sorted = lv.sorted()
            // 75 分位当上限：偶发的大流量只顶到天花板，不会把常态波动压成直线
            let idx = min(sorted.count - 1, Int(Double(max(0, sorted.count - 1)) * 0.75))
            let hi = max(sorted[idx], log1p(8192))
            let lo = 0.0
            let span = max(hi - lo, 0.0001)
            return lv.enumerated().map { i, val in
                let y = size.height - CGFloat((min(val, hi) - lo) / span) * (size.height - 3) - 1.5
                return CGPoint(x: CGFloat(i) * step, y: y)
            }
        }
        return v.enumerated().map { i, raw in
            let y = size.height - CGFloat(raw / mx) * (size.height - 3) - 1.5
            return CGPoint(x: CGFloat(i) * step, y: y)
        }
    }
}

struct StatCard<Content: View>: View {
    var title: String
    var value: String
    var unit: String = ""
    var accent: Color
    var progress: Double? = nil
    @ViewBuilder var extra: () -> Content

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline, spacing: 3) {
                Text(title)
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(T.dim)
                    .lineLimit(1)
                Spacer(minLength: 2)
                Text(value)
                    .font(.system(size: 28, weight: .semibold, design: .rounded))
                    .monospacedDigit()
                    .foregroundStyle(T.text)
                    .lineLimit(1)
                    .minimumScaleFactor(0.45)
                    .frame(width: 48, alignment: .trailing)
                Text(unit)
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundStyle(T.dim)
                    .lineLimit(1)
                    .frame(width: 28, alignment: .leading)
            }
            extra()
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule().fill(T.surface1.opacity(progress == nil ? 0.55 : 0.9))
                    if let p = progress {
                        Capsule().fill(accent).frame(width: max(3, geo.size.width * CGFloat(min(max(p, 0), 1))))
                    }
                }
            }
            .frame(height: 4)
        }
        .padding(14)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .glassPanel(22)
    }
}

struct MiniBar: View {
    var pct: Double
    var color: Color
    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                Capsule().fill(T.surface1.opacity(0.85))
                Capsule().fill(color).frame(width: max(3, geo.size.width * CGFloat(min(max(pct, 0), 1))))
            }
        }
        .frame(height: 4)
    }
}

// MARK: - 根视图（竖向翻页 + 玻璃指示点）

struct ContentView: View {
    @StateObject private var store = PanelStore()
    // 配色变化时由 ThemeManager 驱动刷新；页面状态（currentPage 等）保持不动。
    @ObservedObject private var theme = ThemeManager.shared
    @State private var currentPage: Int = 0
    @State private var pageDragOffset: CGFloat = 0
    @State private var pageDragAxis: PageDragAxis?
    @State private var dotsOnRight = true

    private var page: Int { currentPage }

    private enum PageDragAxis {
        case vertical
        case horizontal
    }

    /// 指示点整体贴边；横屏时摄像头（刘海）在哪一侧，就把点挪到另一侧。
    private func refreshDotSide() {
        let iface = UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }.first?.interfaceOrientation
        // UIInterfaceOrientation.landscapeLeft 时刘海在屏幕右侧，点换到左边
        dotsOnRight = (iface != .landscapeLeft)
    }

    var body: some View {
        Group {
            if ProcessInfo.processInfo.arguments.contains("--render") {
                DebugRender()
            } else {
                mainBody
            }
        }
        .sheet(isPresented: $store.showConnSheet) {
            ConnectionSettingsView(store: store)
                .preferredColorScheme(.dark)
        }
        .tint(T.blue)
        .foregroundStyle(T.text)
    }

    @ViewBuilder
    private func pageView(_ i: Int) -> some View {
        switch i {
        case 0: DashboardPage(store: store)
        case 1: PlayerPage(store: store)
        default: ControlPage(store: store)
        }
    }

    @ViewBuilder
    private var mainBody: some View {
        ZStack {
            Backdrop(art: store.artwork)
                .id(theme.revision)

            GeometryReader { geo in
                let w = geo.size.width
                let h = geo.size.height
                ZStack {
                    ForEach(0..<3, id: \.self) { i in
                        // 自定义竖向分页：不使用 ScrollView + scrollPosition。
                        // 后者在 LazyVStack 内与 scrollTransition 叠加时，真机滑到末页
                        // 会被系统吸回上一页，同时 pageID 也没能可靠写回（指示点不跟随）。
                        // 这里由 currentPage + 手指位移直接决定每页位置，松手按预测速度吸附
                        // 或弹簧回弹，指示点读取同一个 currentPage，二者不会失同步。
                        let progress = (CGFloat(i - currentPage) * h + pageDragOffset) / max(h, 1)
                        let amount = min(abs(progress), 1)
                        pageView(i)
                            .id(theme.revision)
                            .frame(width: w, height: h)
                            .scaleEffect(1 - 0.055 * amount)
                            .opacity(1 - 0.45 * amount)
                            .blur(radius: 2.0 * amount)
                            .offset(y: progress * h)
                            .allowsHitTesting(i == currentPage)
                    }
                }
                .frame(width: w, height: h)
                .contentShape(Rectangle())
                .clipped()
                .simultaneousGesture(pageSwipeGesture(height: h))
            }

            // 侧边居中玻璃指示点：贴边，摄像头在右时自动换到左边
            VStack(spacing: 7) {
                ForEach(0..<3, id: \.self) { i in
                    Circle()
                        .fill(page == i ? T.text : T.overlay1)
                        .frame(width: page == i ? 6 : 4, height: page == i ? 6 : 4)
                        .animation(.spring(response: 0.34, dampingFraction: 0.72), value: page)
                }
            }
            .padding(.vertical, 9)
            .padding(.horizontal, 7)
            .glassPill()
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("页码指示")
            .accessibilityValue("\(page)")
            .accessibilityIdentifier("pageIndicator")
            .frame(maxWidth: .infinity, maxHeight: .infinity,
                   alignment: dotsOnRight ? .trailing : .leading)
            .padding(.horizontal, 10)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .ignoresSafeArea()
        .clipped()
        .preferredColorScheme(.dark)
        .environment(\.locale, Locale(identifier: "zh_CN"))
        .onAppear {
            store.start()
            UIDevice.current.beginGeneratingDeviceOrientationNotifications()
            refreshDotSide()
            for a in ProcessInfo.processInfo.arguments where a.hasPrefix("--page=") {
                if let v = Int(a.dropFirst(7)) {
                    let target = min(2, max(0, v))
                    currentPage = target
                }
            }
            if ProcessInfo.processInfo.arguments.contains("--settings") {
                store.showConnSheet = true
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: UIDevice.orientationDidChangeNotification)) { _ in
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { refreshDotSide() }
        }
        .background(GeometryReader { g in
            Color.clear
                .onAppear { DebugProbe.write(g.size) }
                .onChange(of: g.size) { _, s in DebugProbe.write(s) }
        })
    }

    private func pageSwipeGesture(height: CGFloat) -> some Gesture {
        DragGesture(minimumDistance: 14)
            .onChanged { v in
                if pageDragAxis == nil {
                    let dx = abs(v.translation.width)
                    let dy = abs(v.translation.height)
                    guard max(dx, dy) > 5 else { return }
                    // 横向拖动优先交给播放页切歌、滑块等子控件；只有明确竖向拖动才翻页。
                    pageDragAxis = dy >= dx * 1.15 ? .vertical : .horizontal
                }
                guard pageDragAxis == .vertical else { return }
                var offset = v.translation.height
                // 第一页 / 最后一页越界时加阻尼，模拟系统橡皮筋回弹。
                if (currentPage == 0 && offset > 0) || (currentPage == 2 && offset < 0) {
                    offset *= 0.28
                }
                pageDragOffset = offset
            }
            .onEnded { v in
                defer { pageDragAxis = nil }
                guard pageDragAxis == .vertical else {
                    pageDragOffset = 0
                    return
                }
                let translation = v.translation.height
                let projected = v.predictedEndTranslation.height
                let threshold = height * 0.22
                var target = currentPage
                if translation < -threshold || projected < -height * 0.35 {
                    target += 1
                } else if translation > threshold || projected > height * 0.35 {
                    target -= 1
                }
                target = min(2, max(0, target))
                withAnimation(.spring(response: 0.44, dampingFraction: 0.86)) {
                    currentPage = target
                    pageDragOffset = 0
                }
            }
    }
}

enum DebugProbe {
    static func write(_ geo: CGSize) {
        var lines: [String] = []
        lines.append("geo=\(Int(geo.width))x\(Int(geo.height))")
        lines.append("ui=\(Int(UI.size.width))x\(Int(UI.size.height)) landscape=\(UI.landscape)")
        lines.append("screen=\(Int(UIScreen.main.bounds.width))x\(Int(UIScreen.main.bounds.height))")
        if let sc = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).first {
            lines.append("scene=\(Int(sc.coordinateSpace.bounds.width))x\(Int(sc.coordinateSpace.bounds.height)) iface=\(sc.interfaceOrientation.rawValue)")
            lines.append("windows=" + sc.windows.map { String(describing: $0.frame) }.joined(separator: " | "))
        }
        let i = UI.insets
        lines.append(String(format: "insets=%.0f,%.0f,%.0f,%.0f", i.left, i.top, i.right, i.bottom))
        if let w = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).first?.windows.first {
            lines.append("win=\(w.bounds) safe=\(w.safeAreaInsets)")
        }
        let url = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent("debug.txt")
        try? lines.joined(separator: "\n").write(to: url, atomically: true, encoding: .utf8)
    }
}

struct DebugRender: View {
    @StateObject private var store = PanelStore()
    @State private var shot = false

    var body: some View {
        T.crust.ignoresSafeArea()
            .onAppear { store.start() }
            .task {
                try? await Task.sleep(nanoseconds: 2_500_000_000)
                guard !shot else { return }
                shot = true
                guard let dir = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first else { return }
                let size = CGSize(width: 844, height: 390)
                let pages: [AnyView] = [
                    AnyView(DashboardPage(store: store)),
                    AnyView(PlayerPage(store: store)),
                    AnyView(ControlPage(store: store))
                ]
                for (i, page) in pages.enumerated() {
                    let content = ZStack {
                        Backdrop(art: store.artwork)
                        page
                    }
                    .frame(width: size.width, height: size.height)
                    .environment(\.colorScheme, .dark)
                    let renderer = ImageRenderer(content: content)
                    renderer.proposedSize = ProposedViewSize(width: size.width, height: size.height)
                    renderer.scale = 2
                    if let ui = renderer.uiImage, let data = ui.pngData() {
                        try? data.write(to: dir.appendingPathComponent("render_\(i).png"))
                    }
                }
                try? "ok".write(to: dir.appendingPathComponent("render_done.txt"), atomically: true, encoding: .utf8)
            }
    }
}

struct Backdrop: View {
    var art: UIImage?
    var body: some View {
        ZStack {
            T.crust
            if let a = art {
                Color.clear
                    .overlay(
                        Image(uiImage: a)
                            .resizable()
                            .scaledToFill()
                            .blur(radius: 70)
                    )
                    .clipped()
                    .opacity(0.32)
                    .overlay(T.crust.opacity(0.52))
            }
            RadialGradient(colors: [T.blue.opacity(0.18), .clear],
                           center: .topTrailing, startRadius: 20, endRadius: 620)
            RadialGradient(colors: [T.mauve.opacity(0.14), .clear],
                           center: .bottomLeading, startRadius: 20, endRadius: 560)
            RadialGradient(colors: [T.pink.opacity(0.06), .clear],
                           center: .bottomTrailing, startRadius: 20, endRadius: 520)
        }
        .ignoresSafeArea()
    }
}

// MARK: - 第 1 页：数据看板

struct DashboardPage: View {
    @ObservedObject var store: PanelStore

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
                    Text(dateText)
                        .font(.system(size: 12))
                        .foregroundStyle(T.dim)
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
                Image(systemName: (m.playing ?? false) ? "pause.fill" : "play.fill")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(T.text)
                    .frame(width: 34, height: 34)
            }
            .buttonStyle(.plain)
            .glassPill()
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

struct LinkChip: View {
    @ObservedObject var store: PanelStore
    private var on: Bool { store.connected }

    var body: some View {
        HStack(spacing: 6) {
            Circle().fill(on ? T.green : T.red).frame(width: 6, height: 6)
                .shadow(color: (on ? T.green : T.red).opacity(0.8), radius: 4)
            Text(store.linkLabel)
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(T.text)
        }
        .padding(.horizontal, 12)
        // 与右侧 32×32 的 SettingsButton 保持等高，顶部栏两个控件才能中心对齐。
        .frame(height: 32)
        .glassPill()
        .accessibilityElement(children: .combine)
        .accessibilityLabel("连接状态：\(store.linkLabel)")
    }
}

struct SettingsButton: View {
    @ObservedObject var store: PanelStore

    var body: some View {
        Button {
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            store.showConnSheet = true
        } label: {
            Image(systemName: "gearshape.fill")
                .font(.system(size: 13.5, weight: .semibold))
                .foregroundStyle(T.text)
                .frame(width: 32, height: 32)
                .glassPill()
        }
        .buttonStyle(.plain)
        .accessibilityLabel("打开设置")
    }
}

// MARK: - 连接设置（原生 Sheet）

struct ConnectionSettingsView: View {
    @ObservedObject var store: PanelStore
    @ObservedObject private var theme = ThemeManager.shared
    @Environment(\.dismiss) private var dismiss
    @State private var draftMode: ConnMode = .usb
    @State private var draftIP: String = ""
    @State private var draftToken: String = ""
    @State private var errorText: String = ""
    @State private var loaded = false
    @State private var deviceInfo: DeviceSnapshot?

    var body: some View {
        ZStack {
            T.crust.ignoresSafeArea()
            GeometryReader { geo in
                let landscape = geo.size.width > geo.size.height
                ScrollView {
                    VStack(alignment: .leading, spacing: landscape ? 12 : 16) {
                        header(landscape: landscape)
                        appearanceCard(landscape: landscape)

                        if landscape {
                            // 横屏使用双列布局，充分利用宽度并保留滚动兜底，避免内容被裁切。
                            HStack(alignment: .top, spacing: 16) {
                                VStack(alignment: .leading, spacing: 12) {
                                    statusCard
                                    methodCard
                                }
                                .frame(maxWidth: .infinity, alignment: .topLeading)

                                VStack(alignment: .leading, spacing: 12) {
                                    if !errorText.isEmpty { errorLabel }
                                    saveButton
                                    deviceCard
                                }
                                .frame(maxWidth: .infinity, alignment: .topLeading)
                            }
                        } else {
                            statusCard
                            methodCard
                            if !errorText.isEmpty { errorLabel }
                            saveButton
                            deviceCard
                        }
                    }
                    .padding(.horizontal, landscape ? 28 : 20)
                    .padding(.vertical, landscape ? 14 : 20)
                    .frame(maxWidth: 960, alignment: .topLeading)
                    .frame(maxWidth: .infinity, alignment: .center)
                }
                .scrollDismissesKeyboard(.interactively)
            }
        }
        .foregroundStyle(T.text)
        .onAppear {
            if !loaded {
                draftMode = store.connMode
                draftIP = store.lanIP
                draftToken = store.lanToken
                deviceInfo = DeviceIdentity.snapshot()
                loaded = true
            }
        }
    }

    private func header(landscape: Bool) -> some View {
        // 「完成」与标题首行顶部对齐，不再相对两行标题整体居中而显得下坠。
        HStack(alignment: .top, spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Text("设置")
                    .font(.system(size: landscape ? 21 : 24, weight: .semibold))
                    .foregroundStyle(T.text)
                Text("配色主题与手机连接方式")
                    .font(.system(size: 12))
                    .foregroundStyle(T.dim)
            }
            Spacer(minLength: 8)
            Button("完成") { dismiss() }
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(T.blue)
                .buttonStyle(.plain)
                .padding(.horizontal, 12).padding(.vertical, 7)
                .glassPill()
                .padding(.top, 1)
        }
    }

    // 配色预设 + 自定义配色
    private func appearanceCard(landscape: Bool) -> some View {
        VStack(alignment: .leading, spacing: 11) {
            HStack(spacing: 8) {
                Image(systemName: "paintpalette.fill")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(T.blue)
                Text("配色主题")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(T.dim)
                Spacer(minLength: 8)
                Text(theme.activeName)
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(T.text)
            }

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    ForEach(theme.presets) { preset in
                        presetTile(preset)
                    }
                    presetTile(ThemePreset(
                        id: ThemeManager.customID,
                        name: "自定义",
                        subtitle: "自选 8 色",
                        palette: theme.customPalette
                    ))
                }
                .padding(.vertical, 1)
            }

            if theme.presetID == ThemeManager.customID {
                customThemeEditor(landscape: landscape)
            } else {
                Text("点选配色立即生效；选择「自定义」可逐项指定颜色。")
                    .font(.system(size: 11))
                    .foregroundStyle(T.faint)
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .glassPanel(20)
    }

    private func presetTile(_ preset: ThemePreset) -> some View {
        let selected = theme.presetID == preset.id
        let palette = preset.palette
        return Button {
            theme.selectPreset(preset.id)
        } label: {
            VStack(alignment: .leading, spacing: 7) {
                HStack(spacing: 4) {
                    Circle()
                        .fill(Color(themeHex: palette.background))
                        .frame(width: 24, height: 24)
                        .overlay(Circle().stroke(T.text.opacity(0.22), lineWidth: 1))
                    Circle()
                        .fill(Color(themeHex: palette.accent))
                        .frame(width: 15, height: 15)
                    Circle()
                        .fill(Color(themeHex: palette.secondary))
                        .frame(width: 15, height: 15)
                }
                HStack(spacing: 4) {
                    Text(preset.name)
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(T.text)
                    if selected {
                        Image(systemName: "checkmark.circle.fill")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(T.blue)
                    }
                }
                Text(preset.subtitle)
                    .font(.system(size: 8.5))
                    .foregroundStyle(T.faint)
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 9)
            .frame(width: 88, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 13, style: .continuous)
                    .fill(selected ? T.surface0.opacity(0.9) : T.surface0.opacity(0.45))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 13, style: .continuous)
                    .stroke(selected ? T.blue.opacity(0.9) : T.surface1.opacity(0.7),
                            lineWidth: selected ? 1.3 : 0.8)
            )
        }
        .buttonStyle(.plain)
        .accessibilityLabel("配色预设：\(preset.name)")
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private func customThemeEditor(landscape: Bool) -> some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack(spacing: 8) {
                Text("逐项调色")
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(T.text)
                Text("修改后立即保存并生效")
                    .font(.system(size: 10.5))
                    .foregroundStyle(T.faint)
                Spacer(minLength: 8)
                Menu {
                    ForEach(theme.presets) { preset in
                        Button("载入「\(preset.name)」为起点") {
                            theme.loadPresetIntoCustom(preset)
                        }
                    }
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "square.and.arrow.down")
                        Text("载入预设")
                    }
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(T.blue)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .background(Capsule().fill(T.surface0.opacity(0.6)))
                    .overlay(Capsule().stroke(T.surface1.opacity(0.8), lineWidth: 0.8))
                }
            }

            LazyVGrid(
                columns: Array(
                    repeating: GridItem(.flexible(), spacing: 8),
                    count: landscape ? 4 : 2
                ),
                spacing: 8
            ) {
                ForEach(ThemeColorRole.allCases) { role in
                    colorRoleRow(role)
                }
            }
        }
        .padding(.top, 2)
    }

    private func colorRoleRow(_ role: ThemeColorRole) -> some View {
        let hex = theme.customPalette[keyPath: role.keyPath]
        return HStack(spacing: 4) {
            VStack(alignment: .leading, spacing: 1) {
                Text(role.title)
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(T.text)
                Text(hex)
                    .font(.system(size: 9, design: .monospaced))
                    .foregroundStyle(T.faint)
            }
            Spacer(minLength: 2)
            ColorPicker("", selection: colorBinding(role), supportsOpacity: false)
                .labelsHidden()
                .scaleEffect(0.86)
                .frame(width: 32, height: 30)
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 7)
        .background(
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .fill(T.surface0.opacity(0.5))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .stroke(T.surface1.opacity(0.7), lineWidth: 0.8)
        )
    }

    private func colorBinding(_ role: ThemeColorRole) -> Binding<Color> {
        Binding(
            get: { Color(themeHex: theme.customPalette[keyPath: role.keyPath]) },
            set: { newColor in
                if let hex = Color.themeHex(from: newColor) {
                    theme.setCustomColor(role, hex: hex)
                }
            }
        )
    }

    // 当前模式 / 连接状态
    private var statusCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Circle().fill(store.connected ? T.green : T.red)
                    .frame(width: 8, height: 8)
                    .shadow(color: (store.connected ? T.green : T.red).opacity(0.8), radius: 4)
                Text("当前：\(store.connMode.title) · \(store.connected ? "在线" : "未连接")")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(T.text)
                Spacer(minLength: 4)
            }
            Text(store.connMode == .lan
                 ? (store.lanIP.isEmpty ? "尚未填写 Mac IP" : "Mac \(store.lanIP):8787")
                 : "通过数据线同步文件（Documents/）")
                .font(.system(size: 12))
                .foregroundStyle(T.dim)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .glassPanel(20)
    }

    // 选择连接方式
    private var methodCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("连接方式").font(.system(size: 12, weight: .medium)).foregroundStyle(T.dim)
            Picker("连接方式", selection: $draftMode) {
                Text("数据线").tag(ConnMode.usb)
                Text("同一网络").tag(ConnMode.lan)
            }
            .pickerStyle(.segmented)
            .onChange(of: draftMode) { _, _ in errorText = "" }

            if draftMode == .lan {
                VStack(alignment: .leading, spacing: 10) {
                    Text("Mac IP 地址").font(.system(size: 11.5, weight: .medium)).foregroundStyle(T.dim)
                    TextField("例如 192.168.1.10", text: $draftIP)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .keyboardType(.numbersAndPunctuation)
                        .font(.system(size: 16, design: .rounded))
                        .foregroundStyle(T.text)
                        .padding(.horizontal, 12).padding(.vertical, 11)
                        .background(T.surface0.opacity(0.65), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).stroke(T.surface1, lineWidth: 0.8))

                    Text("访问令牌（可选）").font(.system(size: 11.5, weight: .medium)).foregroundStyle(T.dim)
                    TextField("Mac 设置了 PANEL_TOKEN 时填写", text: $draftToken)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .font(.system(size: 15, design: .rounded))
                        .foregroundStyle(T.text)
                        .padding(.horizontal, 12).padding(.vertical, 11)
                        .background(T.surface0.opacity(0.65), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).stroke(T.surface1, lineWidth: 0.8))

                    if let lan = store.stats?.lanIp, !lan.isEmpty {
                        HStack(spacing: 8) {
                            Text("Mac 报告的局域网 IP：\(lan)")
                                .font(.system(size: 11.5))
                                .foregroundStyle(T.dim)
                            Spacer(minLength: 6)
                            Button("填入") { draftIP = lan }
                                .font(.system(size: 11.5, weight: .medium))
                                .foregroundStyle(T.blue)
                                .buttonStyle(.plain)
                        }
                    }

                    Text("Mac 端需以 PANEL_BIND=0.0.0.0 启动；若设置了 PANEL_TOKEN，请把同一个令牌填在上面。手机与 Mac 要连同一个 Wi-Fi。")
                        .font(.system(size: 11))
                        .foregroundStyle(T.faint)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(.top, 2)
            } else {
                Text("保持原有文件通道：Mac 的 usb-sync 通过数据线读写 App 的 Documents/ 目录。")
                    .font(.system(size: 11.5))
                    .foregroundStyle(T.faint)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .glassPanel(20)
    }

    private var errorLabel: some View {
        Text(errorText)
            .font(.system(size: 12, weight: .medium))
            .foregroundStyle(T.red)
            .fixedSize(horizontal: false, vertical: true)
    }

    private var saveButton: some View {
        Button {
            apply()
        } label: {
            HStack(spacing: 6) {
                Image(systemName: "checkmark.circle.fill")
                Text("保存并应用").font(.system(size: 14, weight: .semibold))
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 13)
            .background(
                T.blue,
                in: RoundedRectangle(cornerRadius: 16, style: .continuous)
            )
            .foregroundStyle(T.crust)
        }
        .buttonStyle(.plain)
    }

    // 本机信息
    private var deviceCard: some View {
        VStack(alignment: .leading, spacing: 9) {
            Text("本机").font(.system(size: 12, weight: .medium)).foregroundStyle(T.dim)
            if let d = deviceInfo {
                infoRow("型号", "iphone", "\(d.model) · \(d.identifier)")
                infoRow("系统", "gearshape.2", d.os)
                infoRow("名称", "tag", d.name)
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .glassPanel(20)
    }

    private func infoRow(_ title: String, _ icon: String, _ value: String) -> some View {
        HStack(spacing: 8) {
            Label(title, systemImage: icon).font(.system(size: 12)).foregroundStyle(T.dim)
            Spacer(minLength: 8)
            Text(value)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(T.text)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
        }
    }

    private func apply() {
        let ip = draftIP.trimmingCharacters(in: .whitespacesAndNewlines)
        if draftMode == .lan {
            if ip.isEmpty { errorText = "请填写 Mac 的 IP 地址"; return }
            if PanelStore.lanBaseURL(ip) == nil { errorText = "IP 地址格式不正确"; return }
        }
        errorText = ""
        store.applyConnection(mode: draftMode, ip: ip, token: draftToken)
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        dismiss()
    }
}

// MARK: - 第 2 页：播放

struct PlayerPage: View {
    @ObservedObject var store: PanelStore
    @State private var offsetX: CGFloat = 0
    @State private var hint: Int = 0
    /// 预缓存播放列表后，切歌时先用本地曲目信息顶上（模拟），真实数据回来再对齐
    @State private var simPID: String? = nil
    @State private var simAt: Date? = nil
    /// 本地读秒：进度条只按内置计时器走，Mac 数据只做 4 次校准
    @State private var playPos: Double = 0
    @State private var playAt: Date = Date()
    @State private var playKey: String = ""
    @State private var playPlaying: Bool = false
    @State private var syncMarks: Set<Int> = []
    private let ticker = Timer.publish(every: 0.25, on: .main, in: .common).autoconnect()
    /// 与 Apple Music 一致：播放超过 3 秒时，「上一首」先回到本曲开头
    private let prevRestartAfter: Double = 3.0

    // 优先用 /api/stats 里的实时媒体（1 秒刷新，含 playing/pos/dur）；
    // media.json 只在换歌时更新一次，拿它当主数据会让进度条定在 0:00。
    private var m: MediaInfo? {
        if let s = store.stats?.media, !(s.title ?? "").isEmpty { return s }
        return store.media
    }

    private var simTrack: Track? {
        guard let pid = simPID else { return nil }
        return store.playlist?.tracks?.first { $0.pid == pid }
    }

    /// 随机播放/单曲循环时，下一首不是列表里的下一条，禁用本地模拟
    private var canSim: Bool {
        guard let pl = store.playlist else { return true }
        return !(pl.shuffle ?? false) && (pl.repeatMode ?? "off") == "off"
    }

    /// 模拟态只在真实曲目还没换过来时生效
    private var simOn: Bool {
        guard canSim, let t = simTrack else { return false }
        return (m?.title ?? "") != t.name
    }

    private var shownTitle: String { simOn ? (simTrack?.name ?? "未在播放") : (m?.title ?? "未在播放") }
    private var shownArtist: String { simOn ? (simTrack?.artist ?? "") : (m?.artist ?? "") }
    private var shownDur: Double { simOn ? (simTrack?.dur ?? 0) : (m?.dur ?? 0) }
    private var shownPos: Double { simOn ? 0 : playPos }
    private var shownPlaying: Bool { simOn ? true : (m?.playing ?? false) }

    private var currentPosition: Double { simOn ? 0 : (m?.pos ?? playPos) }
    private var willRestartCurrent: Bool { currentPosition > prevRestartAfter }

    private var shownArt: UIImage? {
        if simOn {
            guard let pid = simTrack?.pid else { return nil }
            return store.covers[pid]
        }
        return store.artwork
    }

    private var lyrics: [String] {
        if simOn { return [] }
        let raw = (store.media?.lyrics?.isEmpty == false ? store.media?.lyrics : m?.lyrics) ?? ""
        guard !raw.isEmpty else { return [] }
        return raw.split(separator: "\n").map(String.init)
    }

    var body: some View {
        GeometryReader { geo in
            let landscape = geo.size.width > geo.size.height
            let pad: CGFloat = landscape ? 22 : 20

            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 8) {
                    LinkChip(store: store)
                    SettingsButton(store: store)
                    Spacer()
                    Text("NOW PLAYING")
                        .font(.system(size: 10, weight: .semibold))
                        .tracking(2.4)
                        .foregroundStyle(T.faint)
                }

                if landscape {
                    Spacer(minLength: 0)
                    let coverSize = min(geo.size.height - 130, 260)
                    // 封面 + 信息整体作为一个块居中：限制块宽，左右留白相等
                    let side = max(UI.insets.left, UI.insets.right)
                    let availW = geo.size.width - 2 * (pad + side)
                    let groupW = min(availW, 660)
                    let rightW = max(240, groupW - coverSize - 26)
                    HStack(alignment: .top, spacing: 26) {
                        cover(size: coverSize)
                        VStack(alignment: .leading, spacing: 10) {
                            info
                            Spacer(minLength: 8)
                            progress
                            transport(spacing: 22)
                        }
                        // 右侧信息列与封面等高：曲名顶边贴封面顶边，控制按钮底边贴封面底边
                        .frame(width: rightW, height: coverSize, alignment: .topLeading)
                    }
                    .frame(maxWidth: .infinity, alignment: .center)
                    Spacer(minLength: 0)
                } else {
                    Spacer(minLength: 0)
                    cover(size: min(geo.size.width - 60, 260))
                        .frame(maxWidth: .infinity)
                    info
                    progress
                    transport(spacing: 24)
                    Spacer(minLength: 0)
                }
            }
            .pagePadding(pad)
            .offset(x: offsetX)
            .overlay(alignment: .top) {
                if hint != 0 {
                    Text(hint > 0 ? "下一首 →" : (willRestartCurrent ? "↺ 重播当前" : "← 上一首"))
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(T.text)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .glassPill()
                        .padding(.top, 44)
                }
            }
            .simultaneousGesture(
                DragGesture(minimumDistance: 18)
                    .onChanged { v in
                        let dx = v.translation.width
                        let dy = v.translation.height
                        guard abs(dx) > abs(dy) * 1.4 else { return }
                        offsetX = max(-90, min(90, dx * 0.32))
                        hint = dx < -24 ? 1 : (dx > 24 ? -1 : 0)
                    }
                    .onEnded { v in
                        let dx = v.translation.width
                        let dy = v.translation.height
                        let th = max(52, geo.size.width * 0.12)
                        if abs(dx) > abs(dy) * 1.4, abs(dx) > th {
                            skip(dx < 0 ? 1 : -1)
                        }
                        withAnimation(.spring(response: 0.32, dampingFraction: 0.82)) {
                            offsetX = 0
                            hint = 0
                        }
                    }
            )
            .onReceive(ticker) { _ in
                tickProgress()
                if let t = simAt, Date().timeIntervalSince(t) > 8 {
                    simPID = nil
                    simAt = nil
                }
            }
            .onChange(of: m?.title) { _, t in
                guard let t, let s = simTrack else { return }
                if t == s.name { simPID = nil; simAt = nil }
            }
        }
    }

    /// 每 0.25 秒本地累加；每首歌只在 5% / 30% / 55% / 80% 四个点与 Mac 对齐，
    /// 避免每秒被远端 pos 拽一下，读秒看起来一跳一跳。
    private func tickProgress() {
        guard !simOn, let m else { return }
        let dur = max(m.dur ?? 0, 1)
        let live = m.pos ?? 0
        let playing = m.playing ?? false
        let key = "\(m.title ?? "")|\(m.artist ?? "")"
        let now = Date()
        let targets = [0.05, 0.30, 0.55, 0.80]

        // 中途打开/换歌时，把已经过去的校准点标掉，避免连补好几次造成跳动
        func marks(upTo p: Double) -> Set<Int> {
            Set(targets.enumerated().filter { p >= dur * $0.element }.map { $0.offset })
        }

        if key != playKey {
            playKey = key
            playPos = live
            playAt = now
            playPlaying = playing
            syncMarks = marks(upTo: live)
            return
        }

        let dt = now.timeIntervalSince(playAt)
        if dt > 3 {
            // 从后台回来 / 定时器停过：直接跟 Mac 一次
            playPos = live
            syncMarks = marks(upTo: live)
        } else if playPlaying {
            playPos += dt
        }
        playAt = now

        // 用户拖了 Mac 侧进度条：差值过大就重置校准点
        if abs(live - playPos) > 8 {
            playPos = live
            syncMarks = marks(upTo: live)
        } else if playing {
            for (i, t) in targets.enumerated() where !syncMarks.contains(i) && playPos >= dur * t {
                playPos = live
                syncMarks.insert(i)
            }
        }
        if !playing && playPlaying {
            playPos = live
        }
        playPlaying = playing
        playPos = min(max(playPos, 0), dur)
    }

    private func cover(size: CGFloat) -> some View {
        Group {
            if let a = shownArt {
                Image(uiImage: a).resizable().scaledToFill()
            } else {
                RoundedRectangle(cornerRadius: 24).fill(T.surface0.opacity(0.7))
                    .overlay(Image(systemName: "music.note").font(.system(size: 40)).foregroundStyle(T.faint))
            }
        }
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: 24, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 24, style: .continuous).stroke(T.surface1, lineWidth: 1))
        .shadow(color: .black.opacity(0.5), radius: 24, y: 12)
    }

    private var info: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(shownTitle)
                .font(.system(size: 22, weight: .semibold))
                .lineLimit(2)
                .foregroundStyle(T.text)
            Text(shownArtist)
                .font(.system(size: 13))
                .foregroundStyle(T.dim)
            Text((shownPlaying ? "播放中" : "已暂停") + subtitle)
                .font(.system(size: 11.5))
                .foregroundStyle(T.faint)
            if !lyrics.isEmpty {
                threeLineLyrics
                    .padding(.top, 8)
            }
        }
    }

    private var subtitle: String {
        // 酷狗没有把播放列表同步过来，不能复用 Apple Music 的「播放列表 · 第 x / y 首」
        if m?.src == "kugou" {
            return " · " + (m?.pname ?? "酷狗音乐")
        }
        guard let p = store.playlist, let tracks = p.tracks, tracks.count > 0 else { return "" }
        let idx = currentIndex(in: tracks) + 1
        let name = p.name ?? p.list ?? "播放列表"
        return " · \(name) · 第 \(idx) / \(tracks.count) 首"
    }

    private func currentIndex(in tracks: [Track]) -> Int {
        let title = simOn ? (simTrack?.name ?? "") : (m?.title ?? "")
        let artist = simOn ? (simTrack?.artist ?? "") : (m?.artist ?? "")
        if let i = tracks.firstIndex(where: { $0.name == title && ($0.artist ?? "") == artist }) { return i }
        if let i = store.playlist?.cur?.index, i >= 0, i < tracks.count { return i }
        return 0
    }

    private func skip(_ dir: Int) {
        UIImpactFeedbackGenerator(style: .light).impactOccurred()

        // Apple Music 的「上一首」：播放超过 3 秒先重播当前曲，3 秒内才切上一首。
        // 发送独立 restart 指令，避免把「重播」误当成「切上一首」。
        if dir < 0, willRestartCurrent {
            store.send(["cmd": "restart"])
            return
        }

        guard let tracks = store.playlist?.tracks, !tracks.isEmpty else {
            store.send(["cmd": dir > 0 ? "next" : "prev"])
            return
        }
        if canSim {
            let base = currentIndex(in: tracks)
            let n = base + dir
            // 列表首/尾不硬夹：让 Apple Music 自己决定是停住、循环还是换队列
            if n >= 0, n < tracks.count {
                simPID = tracks[n].pid
                simAt = Date()
            }
        }
        store.send(["cmd": dir > 0 ? "next" : "prev"])
    }

    private var threeLineLyrics: some View {
        VStack(alignment: .leading, spacing: 3) {
            ForEach(Array(lyrics.prefix(3).enumerated()), id: \.offset) { i, line in
                Text(line)
                    .font(.system(size: i == 0 ? 13 : 12, weight: i == 0 ? .medium : .regular))
                    .foregroundStyle(i == 0 ? T.text : T.faint)
                    .lineLimit(1)
            }
        }
    }

    private var progress: some View {
        let dur = max(shownDur, 1)
        let pos = min(shownPos, dur)
        return VStack(spacing: 4) {
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule().fill(T.surface1.opacity(0.9))
                    Capsule()
                        .fill(LinearGradient(colors: [T.blue, T.mauve], startPoint: .leading, endPoint: .trailing))
                        .frame(width: max(4, geo.size.width * CGFloat(pos / dur)))
                }
            }
            .frame(height: 5)
            HStack {
                Text(timeText(pos))
                Spacer()
                Text(timeText(dur))
            }
            .font(.system(size: 11))
            .monospacedDigit()
            .foregroundStyle(T.dim)
        }
        .padding(.top, 4)
    }

    private func transport(spacing: CGFloat) -> some View {
        HStack(spacing: spacing) {
            Button { skip(-1) } label: {
                Image(systemName: "backward.fill").font(.system(size: 17))
                    .frame(width: 52, height: 52)
            }
            .buttonStyle(.plain).glassPill()

            Button { store.send(["cmd": "toggle"]) } label: {
                Image(systemName: shownPlaying ? "pause.fill" : "play.fill")
                    .font(.system(size: 24, weight: .semibold))
                    .frame(width: 74, height: 74)
            }
            .buttonStyle(.plain)
            .glassPill()
            .overlay(Circle().stroke(T.blue.opacity(0.5), lineWidth: 1))

            Button { skip(1) } label: {
                Image(systemName: "forward.fill").font(.system(size: 17))
                    .frame(width: 52, height: 52)
            }
            .buttonStyle(.plain).glassPill()
        }
        .foregroundStyle(T.text)
    }

    private func timeText(_ s: Double) -> String {
        let t = Int(s.rounded())
        return String(format: "%d:%02d", t / 60, t % 60)
    }
}

// MARK: - 第 3 页：系统控制

struct ControlPage: View {
    @ObservedObject var store: PanelStore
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
                    Spacer(minLength: 0)
                    HStack(alignment: .top, spacing: 14) {
                        slider(title: "音量", value: $volume, icon: "speaker.wave.2.fill") { v in
                            store.send(["t": "ctl", "id": "volume", "v": Int(v)])
                        }
                        .frame(maxWidth: .infinity)

                        slider(title: "屏幕亮度", value: $brightness, icon: "sun.max.fill") { v in
                            store.send(["t": "ctl", "id": "brightness", "v": Int(v / 100 * 100)])
                        }
                        .frame(maxWidth: .infinity)

                        muteCard.frame(width: 150)
                    }
                    HStack(alignment: .top, spacing: 14) {
                        quickApps(landscape: true, fill: true)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .frame(height: 146)
                        miniStats(fill: true)
                            .frame(width: 300)
                            .frame(height: 146)
                    }
                } else {
                    slider(title: "音量", value: $volume, icon: "speaker.wave.2.fill") { v in
                        store.send(["t": "ctl", "id": "volume", "v": Int(v)])
                    }

                    slider(title: "屏幕亮度", value: $brightness, icon: "sun.max.fill") { v in
                        store.send(["t": "ctl", "id": "brightness", "v": Int(v / 100 * 100)])
                    }

                    muteCard
                    quickApps(landscape: false)
                    miniStats()
                    Spacer(minLength: 0)
                }
            }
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
                    .padding(.horizontal, 8).padding(.vertical, 4)
                    .glassPill()
                }
                .buttonStyle(.plain)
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
                Text("音量 · 亮度 · 静音").font(.system(size: 12)).foregroundStyle(T.dim)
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

    private var muteCard: some View {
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
        .glassPanel(20)
    }

    private func sync() {
        guard !dragging, let c = store.controls else { return }
        if let v = c.volume { volume = v }
        if let b = c.brightness { brightness = Double(b) }
        if let m = c.muted { muted = m }
    }

    private func slider(title: String, value: Binding<Double>, icon: String, onCommit: @escaping (Double) -> Void) -> some View {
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
        .glassPanel(20)
    }

    private func miniStats(fill: Bool = false) -> some View {
        VStack(spacing: 8) {
            miniRow("CPU", "\(Int(store.stats?.cpu ?? 0))%", (store.stats?.cpu ?? 0) / 100, T.blue)
            miniRow("内存", "\(Int(store.stats?.mem?.pct ?? 0))%", (store.stats?.mem?.pct ?? 0) / 100, T.mauve)
            miniRow("网络", "\(Int(((store.stats?.net?.rx ?? 0) + (store.stats?.net?.tx ?? 0)) / 1024)) KB/s",
                    min(((store.stats?.net?.rx ?? 0) + (store.stats?.net?.tx ?? 0)) / 5_000_000, 1), T.green)
        }
        .padding(14)
        .frame(maxWidth: .infinity, maxHeight: fill ? .infinity : nil)
        .glassPanel(20)
    }

    private func miniRow(_ label: String, _ value: String, _ pct: Double, _ color: Color) -> some View {
        HStack(spacing: 8) {
            Text(label).font(.system(size: 11.5)).foregroundStyle(T.dim).frame(width: 34, alignment: .leading)
            MiniBar(pct: pct, color: color)
            Text(value).font(.system(size: 11.5)).monospacedDigit().foregroundStyle(T.text).frame(width: 62, alignment: .trailing)
        }
    }
}

// MARK: - 第 4 页：应用

struct AppsPage: View {
    @ObservedObject var store: PanelStore

    var body: some View {
        GeometryReader { geo in
            let landscape = geo.size.width > geo.size.height
            let pad: CGFloat = landscape ? 22 : 20
            VStack(alignment: .leading, spacing: 12) {
                HStack(alignment: .top) {
                    VStack(alignment: .leading, spacing: 3) {
                        HStack(spacing: 8) {
                            LinkChip(store: store)
                            SettingsButton(store: store)
                        }
                        Text("应用").font(.system(size: 26, weight: .semibold)).foregroundStyle(T.text)
                        Text("点按启动").font(.system(size: 12)).foregroundStyle(T.dim)
                    }
                    Spacer()
                }

                ScrollView(.horizontal, showsIndicators: false) {
                    LazyHGrid(rows: Array(repeating: GridItem(.fixed(landscape ? 76 : 86), spacing: 12),
                                          count: landscape ? 2 : 4),
                              spacing: 14) {
                        ForEach(store.apps) { app in
                            Button {
                                store.send(["t": "app", "bid": app.bid])
                                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                            } label: {
                                VStack(spacing: 6) {
                                    Group {
                                        if let img = store.icons[app.bid] {
                                            Image(uiImage: img).resizable().scaledToFit()
                                        } else {
                                            RoundedRectangle(cornerRadius: 12).fill(T.surface0.opacity(0.75))
                                                .overlay(Image(systemName: "app.dashed").foregroundStyle(T.faint))
                                        }
                                    }
                                    .frame(width: landscape ? 48 : 54, height: landscape ? 48 : 54)
                                    .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))

                                    Text(app.name)
                                        .font(.system(size: 10))
                                        .foregroundStyle(T.text.opacity(0.9))
                                        .lineLimit(1)
                                }
                                .frame(width: landscape ? 74 : 80, alignment: .top)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.horizontal, 2)
                    .padding(.vertical, 2)
                }
                .frame(maxHeight: .infinity, alignment: .top)

                Text("左右滑动看更多应用 · 上下滑动翻页 · 点按启动")
                    .font(.system(size: 10.5))
                    .foregroundStyle(T.faint)
                    .frame(maxWidth: .infinity)
            }
            .pagePadding(pad)
        }
    }
}

// MARK: - 常用应用选择器（最多 6 个）

struct QuickAppPicker: View {
    @ObservedObject var store: PanelStore
    var selected: [String]
    var onDone: ([String]) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var picked: [String] = []

    private let maxCount = 6

    var body: some View {
        NavigationStack {
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 12), count: 5), spacing: 16) {
                        ForEach(store.apps) { app in
                            let on = picked.firstIndex(of: app.bid)
                            Button {
                                toggle(app.bid)
                            } label: {
                                VStack(spacing: 6) {
                                    ZStack(alignment: .topTrailing) {
                                        Group {
                                            if let img = store.icons[app.bid] {
                                                Image(uiImage: img).resizable().scaledToFit()
                                            } else {
                                                RoundedRectangle(cornerRadius: 12).fill(T.surface0.opacity(0.75))
                                                    .overlay(Image(systemName: "app.dashed").foregroundStyle(T.faint))
                                            }
                                        }
                                        .frame(width: 50, height: 50)
                                        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))

                                        if let idx = on {
                                            Text("\(idx + 1)")
                                                .font(.system(size: 10, weight: .bold))
                                                .foregroundStyle(T.crust)
                                                .frame(width: 17, height: 17)
                                                .background(Circle().fill(T.blue))
                                                .offset(x: 4, y: -4)
                                        } else if picked.count >= maxCount {
                                            RoundedRectangle(cornerRadius: 12)
                                                .fill(T.crust.opacity(0.6))
                                                .frame(width: 50, height: 50)
                                        }
                                    }
                                    Text(app.name)
                                        .font(.system(size: 9.5))
                                        .foregroundStyle(T.subtext1)
                                        .lineLimit(1)
                                }
                            }
                            .buttonStyle(.plain)
                            .id(app.bid)
                        }
                    }
                    .padding(.horizontal, 18)
                    .padding(.top, 8)
                    .padding(.bottom, 24)
                }
                .safeAreaInset(edge: .top, spacing: 0) {
                    Text("已选 \(picked.count)/\(maxCount) · 按点选顺序排在控制页")
                        .font(.system(size: 11.5))
                        .foregroundStyle(T.faint)
                        .frame(maxWidth: .infinity)
                        .padding(.top, 2)
                        .padding(.bottom, 8)
                        .background(T.mantle.opacity(0.96))
                }
                .onAppear {
                    picked = selected
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) {
                        if let first = store.apps.first { proxy.scrollTo(first.bid, anchor: .top) }
                    }
                }
            }
            .background(T.crust.ignoresSafeArea())
            .navigationTitle("常用应用")
            .navigationBarTitleDisplayMode(.inline)
            .toolbarBackground(T.mantle, for: .navigationBar)
            .toolbarBackground(.visible, for: .navigationBar)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                        .foregroundStyle(T.dim)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") {
                        onDone(picked)
                        dismiss()
                    }
                    .foregroundStyle(T.blue)
                }
            }
            .foregroundStyle(T.text)
        }
    }

    private func toggle(_ bid: String) {
        var next = picked
        if let i = next.firstIndex(of: bid) {
            next.remove(at: i)
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
        } else if next.count < maxCount {
            next.append(bid)
            UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        } else {
            UINotificationFeedbackGenerator().notificationOccurred(.warning)
            return
        }
        picked = next
    }
}

extension View {
    /// 页面外边距：左右把刘海/圆角安全区算进去，避免横屏被摄像头挡住。
    func pagePadding(_ pad: CGFloat) -> some View {
        self.padding(.leading, pad + UI.insets.left)
            .padding(.trailing, pad + UI.insets.right)
            .padding(.top, pad + UI.insets.top)
            .padding(.bottom, pad)
    }
}

/// Mac 端 usb-sync 经 usbmuxd 连到 App 内 127.0.0.1:8788 的长连接。
/// 行协议：每行一个 JSON。命令走这条连接回传，省掉 devicectl 与落盘轮询。
final class USBCommandServer {
    private let port: UInt16
    private var listener: NWListener?
    private var connection: NWConnection?
    private var ready = false
    private var stopped = true
    private var retryScheduled = false
    private var buffer = Data()

    var onConnect: (() -> Void)?
    var onDisconnect: (() -> Void)?
    var onFrame: ((Data) -> Void)?

    init(port: UInt16) { self.port = port }

    deinit {
        listener?.stateUpdateHandler = nil
        listener?.newConnectionHandler = nil
        listener?.cancel()
        connection?.stateUpdateHandler = nil
        connection?.cancel()
    }

    func start() {
        stopped = false
        if listener == nil { startListener() }
    }

    func stop() {
        stopped = true
        listener?.stateUpdateHandler = nil
        listener?.newConnectionHandler = nil
        listener?.cancel()
        listener = nil
        connection?.stateUpdateHandler = nil
        connection?.cancel()
        connection = nil
        ready = false
        buffer.removeAll(keepingCapacity: true)
    }

    @discardableResult
    func sendJSON(_ obj: [String: Any]) -> Bool {
        guard ready, let c = connection, JSONSerialization.isValidJSONObject(obj),
              var data = try? JSONSerialization.data(withJSONObject: obj) else { return false }
        data.append(0x0A)
        c.send(content: data, completion: .contentProcessed { _ in })
        return true
    }

    private func startListener() {
        guard !stopped, listener == nil, let nwPort = NWEndpoint.Port(rawValue: port) else { return }
        let params = NWParameters.tcp
        params.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: nwPort)
        do {
            let l = try NWListener(using: params)
            l.newConnectionHandler = { [weak self] c in self?.accept(c) }
            l.stateUpdateHandler = { [weak self, weak l] state in
                guard let self = self, let l = l, self.listener === l else { return }
                switch state {
                case .failed(_), .cancelled:
                    self.listener = nil
                    self.retryListener()
                default:
                    break
                }
            }
            listener = l
            l.start(queue: .main)
        } catch {
            listener = nil
            retryListener()
        }
    }

    private func retryListener() {
        guard !stopped, !retryScheduled else { return }
        retryScheduled = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in
            guard let self = self else { return }
            self.retryScheduled = false
            if !self.stopped && self.listener == nil { self.startListener() }
        }
    }

    private func accept(_ c: NWConnection) {
        guard !stopped else { c.cancel(); return }
        if let old = connection {
            old.stateUpdateHandler = nil
            old.cancel()
        }
        connection = c
        ready = false
        buffer.removeAll(keepingCapacity: true)
        c.stateUpdateHandler = { [weak self, weak c] state in
            guard let self = self, let c = c, self.connection === c else { return }
            switch state {
            case .ready:
                self.ready = true
                self.buffer.removeAll(keepingCapacity: true)
                self.onConnect?()
                self.receive(c)
            case .failed(_), .cancelled:
                self.drop(c)
            default:
                break
            }
        }
        c.start(queue: .main)
    }

    private func receive(_ c: NWConnection) {
        c.receive(minimumIncompleteLength: 1, maximumLength: 256 * 1024) { [weak self, weak c] data, _, isComplete, error in
            guard let self = self, let c = c, self.connection === c else { return }
            if let data = data, !data.isEmpty {
                self.buffer.append(data)
                if self.buffer.count > 32 * 1024 * 1024 {
                    self.drop(c)
                    return
                }
                self.drain()
            }
            if isComplete || error != nil {
                self.drop(c)
                return
            }
            self.receive(c)
        }
    }

    private func drain() {
        while let nl = buffer.firstIndex(of: 0x0A) {
            let line = buffer.subdata(in: buffer.startIndex..<nl)
            buffer.removeSubrange(buffer.startIndex...nl)
            if !line.isEmpty { onFrame?(line) }
        }
    }

    private func drop(_ c: NWConnection) {
        guard connection === c else { return }
        connection?.stateUpdateHandler = nil
        connection?.cancel()
        connection = nil
        ready = false
        buffer.removeAll(keepingCapacity: true)
        onDisconnect?()
    }
}
