import SwiftUI
import UIKit
import Combine
import Foundation

private struct BridgeHead: Decodable { var t: String? }
private struct BridgeFrame<T: Decodable>: Decodable { var t: String?; var d: T? }

// MARK: - Store：USB 模式每 0.5 秒读 App 容器 JSON；LAN 模式每秒 HTTP 轮询 Mac

@MainActor
final class PanelStore: ObservableObject {
    @Published var stats: Stats?
    @Published var processes: ProcessPayload?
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
    /// 手机本地历史曲线：24 小时窗口、1 分钟桶、zlib 压缩存储。
    let history = MetricHistoryStore()

    private var timer: Timer?
    private var lastHistoryAt: TimeInterval = 0
    private var lastArtKey = ""
    private var lastCoversRev = -1
    private var mediaFileStamp: Date?
    private var lastMediaArt = ""
    private var usbAppsRev = -1
    private var usbIconsRev = -1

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

    /// Mac 型号说明行（只显示可读型号名，不再拼接 Mac14,2 这类硬件标识）
    var macModelLine: String? {
        if let name = stats?.macModelName, !name.isEmpty { return name }
        if let id = stats?.macModel, !id.isEmpty { return id }
        return nil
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
                recordHistory(s)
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
        case "processes":
            if let f = try? dec.decode(BridgeFrame<ProcessPayload>.self, from: data), let p = f.d {
                if (p.rev ?? -1) != (processes?.rev ?? -1) || processes == nil { processes = p }
            }
        case "apps":
            if let f = try? dec.decode(BridgeFrame<AppsFile>.self, from: data), let a = f.d?.apps {
                apps = a
                usbAppsRev = f.d?.rev ?? usbAppsRev
            }
        case "icons":
            if let f = try? dec.decode(BridgeFrame<IconsFile>.self, from: data), let map = f.d?.icons {
                var out: [String: UIImage] = [:]
                for (k, v) in map { if let img = Self.decodeImage(v) { out[k] = img } }
                icons = out
                usbIconsRev = f.d?.rev ?? usbIconsRev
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
            recordHistory(s)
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

        if let f: AppsFile = read("apps.json", as: AppsFile.self), let list = f.apps {
            let rev = f.rev ?? -1
            if rev != usbAppsRev || apps.count != list.count {
                usbAppsRev = rev
                apps = list
            }
        }
        if let f: IconsFile = read("icons.json", as: IconsFile.self), let map = f.icons {
            let rev = f.rev ?? -1
            if rev != usbIconsRev || icons.count != map.count {
                usbIconsRev = rev
                var out: [String: UIImage] = [:]
                for (k, v) in map { if let img = Self.decodeImage(v) { out[k] = img } }
                icons = out
            }
        }
        if let p: Playlist = read("playlist.json", as: Playlist.self) { playlist = p }
        if let p: ProcessPayload = read("processes.json", as: ProcessPayload.self) {
            if (p.rev ?? -1) != (processes?.rev ?? -1) || processes == nil { processes = p }
        }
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
            recordHistory(s)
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
            if let d = await fetchLAN("/api/processes"), let p = try? decoder.decode(ProcessPayload.self, from: d) {
                guard connMode == .lan, lanGen == gen else { return false }
                if (p.rev ?? -1) != (processes?.rev ?? -1) || processes == nil { processes = p }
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

    /// 最多每 5 秒喂给本地历史一次；同一分钟内的样本会在 MetricHistoryStore 里平均。
    private func recordHistory(_ s: Stats) {
        let now = Date().timeIntervalSince1970
        guard now - lastHistoryAt >= 5 else { return }
        lastHistoryAt = now
        var values: [MetricKind: Double] = [:]
        if let cpu = s.cpu {
            values[.cpu] = cpu
            values[.chip] = cpu
        }
        if let pct = s.mem?.pct { values[.memory] = pct }
        if let pct = s.disk?.pct { values[.disk] = pct }
        if let net = s.net { values[.network] = (net.rx ?? 0) + (net.tx ?? 0) }
        if let pct = s.battery?.pct { values[.battery] = pct }
        guard !values.isEmpty else { return }
        history.ingest(values: values)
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
