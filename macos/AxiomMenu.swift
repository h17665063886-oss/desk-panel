// AXIOM 桌搭监控台 · macOS 菜单栏应用
//
// SwiftUI App（MenuBarExtra + 主窗口首页）+ 少量 AppKit 辅助：
//   - 每 2 秒探测 http://127.0.0.1:8787/healthz
//   - 打开控制面板 / 启动 / 停止 / 重启本地服务
//   - 启动后显示主窗口首页（AxiomHomeView），菜单栏保留轻量控制
//   - 管理自启动 LaunchAgent（绝不覆盖或移除其它安装写入的 plist）
//   - `--selftest`：不启动 UI，打印一行 JSON 后退出（不启动、不停止任何服务）
//
// 构建：xcrun --sdk macosx swiftc -O -parse-as-library -target arm64-apple-macos13.0 macos/AxiomHomeView.swift macos/AxiomMenu.swift -o ...
// 最低系统：macOS 13.0（MenuBarExtra 所需）

import SwiftUI
import Combine
import AppKit
import Foundation
import Darwin

// MARK: - 常量

enum Axiom {
    static let bundleID = "com.juzhi.deskpanel.mac"
    static let label = "com.juzhi.deskpanel.server"
    static let port = 8787
    static let panelURL = URL(string: "http://127.0.0.1:8787")!
    static let healthURL = URL(string: "http://127.0.0.1:8787/healthz")!
    static let repositoryURL = URL(string: "https://github.com/h17665063886-oss/desk-panel")!

    static let servicePATH = "/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin"
    static let installedAppPath = "/Applications/AXIOM 桌搭监控台.app"
    static let userAgentPlist = NSHomeDirectory() + "/Library/LaunchAgents/\(label).plist"
    static let systemAgentPlist = "/Library/LaunchAgents/\(label).plist"
    static let serverLog = "/tmp/deskpanel-server.log"
    static let serverErrLog = "/tmp/deskpanel-server.err.log"
    static let appLog = "/tmp/deskpanel-app-server.log"
    static let appErrLog = "/tmp/deskpanel-app-server.err.log"

    /// 应用自带的 `Contents/Resources/service` 目录。
    static var serviceDir: String {
        if let url = Bundle.main.resourceURL {
            return url.appendingPathComponent("service", isDirectory: true).path
        }
        // 极少数非标准启动方式下 Bundle.main 解析不到资源目录时的兜底。
        let exec = URL(fileURLWithPath: CommandLine.arguments.first ?? "")
            .resolvingSymlinksInPath()
        let contents = exec.deletingLastPathComponent().deletingLastPathComponent()
        return contents.appendingPathComponent("Resources/service", isDirectory: true).path
    }

    static var nodePath: String { serviceDir + "/node" }
    static var serverPath: String { serviceDir + "/server.mjs" }

    static var appVersion: String {
        (Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String) ?? "1.0.0"
    }
}

// MARK: - LaunchAgent 检测

struct AgentInfo: Equatable {
    /// 任一用户级 / 系统级 plist 是否存在。
    let present: Bool
    /// 用于展示与 selftest 的主路径：已存在的用户级优先，其次系统级；都不存在时给用户级默认路径。
    let path: String
    /// 所有已存在的 plist 都引用了本 App 的 bundle 路径（才允许移除、才视为本 App 自启动）。
    let owned: Bool
    /// 已存在且引用本 App 的 plist 路径。
    let ownedPaths: [String]
    /// 是否存在“不引用本 App”的 plist（由其它安装管理）。
    let hasExternal: Bool
}

enum LaunchAgentInspector {
    private static func collectStrings(_ value: Any, into out: inout [String]) {
        if let s = value as? String {
            out.append(s)
        } else if let arr = value as? [Any] {
            for item in arr { collectStrings(item, into: &out) }
        } else if let dict = value as? [String: Any] {
            for (_, v) in dict { collectStrings(v, into: &out) }
        }
    }

    /// plist 内容是否引用本 App：`Bundle.main.bundlePath` 或 `/Applications/AXIOM 桌搭监控台.app`。
    static func referencesThisApp(_ plistPath: String) -> Bool {
        guard let data = FileManager.default.contents(atPath: plistPath) else { return false }
        let markers = [Bundle.main.bundlePath, Axiom.installedAppPath].filter { !$0.isEmpty }
        var haystacks: [String] = []
        if let raw = String(data: data, encoding: .utf8) { haystacks.append(raw) }
        if let obj = try? PropertyListSerialization.propertyList(from: data, options: [], format: nil) {
            collectStrings(obj, into: &haystacks)
        }
        for text in haystacks {
            for marker in markers where text.contains(marker) { return true }
        }
        return false
    }

    static func inspect() -> AgentInfo {
        let candidates = [Axiom.userAgentPlist, Axiom.systemAgentPlist]
        let existing = candidates.filter { FileManager.default.fileExists(atPath: $0) }
        let ownership: [(path: String, owned: Bool)] = existing.map { ($0, referencesThisApp($0)) }
        let present = !existing.isEmpty
        let ownedPaths = ownership.filter { $0.owned }.map { $0.path }
        let hasExternal = ownership.contains { !$0.owned }
        return AgentInfo(
            present: present,
            path: existing.first ?? Axiom.userAgentPlist,
            owned: present && !hasExternal,
            ownedPaths: ownedPaths,
            hasExternal: hasExternal
        )
    }
}

// MARK: - launchctl

struct LaunchctlResult {
    let ok: Bool
    let message: String
}

enum Launchctl {
    /// 同步执行 launchctl 并合并 stdout/stderr；调用方负责保证在主线程调用时操作足够快。
    static func run(_ arguments: [String]) -> LaunchctlResult {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/launchctl")
        process.arguments = arguments
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe
        process.standardInput = FileHandle.nullDevice
        do {
            try process.run()
        } catch {
            return LaunchctlResult(ok: false, message: "无法执行 launchctl：\(error.localizedDescription)")
        }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        let output = String(data: data, encoding: .utf8)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if process.terminationStatus == 0 {
            return LaunchctlResult(ok: true, message: output)
        }
        let message = output.isEmpty ? "退出码 \(process.terminationStatus)" : output
        return LaunchctlResult(ok: false, message: message)
    }
}

// MARK: - 健康检查工具

/// 供同步 selftest 使用的线程安全小盒子，避免跨线程直接读写捕获变量。
final class LockedBox<T>: @unchecked Sendable {
    private let lock = NSLock()
    private var value: T
    init(_ value: T) { self.value = value }
    func withLock<R>(_ body: (inout T) -> R) -> R {
        lock.lock()
        defer { lock.unlock() }
        return body(&value)
    }
}

func healthzIsOK(timeout: TimeInterval = 1.5) -> Bool {
    let semaphore = DispatchSemaphore(value: 0)
    let result = LockedBox(false)
    let config = URLSessionConfiguration.ephemeral
    config.timeoutIntervalForRequest = timeout
    config.timeoutIntervalForResource = timeout + 0.5
    config.waitsForConnectivity = false
    config.requestCachePolicy = .reloadIgnoringLocalCacheData
    let session = URLSession(configuration: config)
    var request = URLRequest(url: Axiom.healthURL, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: timeout)
    request.httpMethod = "GET"
    let task = session.dataTask(with: request) { _, response, _ in
        if let http = response as? HTTPURLResponse, http.statusCode == 200 {
            result.withLock { $0 = true }
        }
        semaphore.signal()
    }
    task.resume()
    _ = semaphore.wait(timeout: .now() + timeout + 1.0)
    session.finishTasksAndInvalidate()
    return result.withLock { $0 }
}

enum SelfTest {
    static func nodeVersion(at path: String) -> String {
        guard FileManager.default.isExecutableFile(atPath: path) else { return "unavailable" }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: path)
        process.arguments = ["--version"]
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = Pipe()
        process.standardInput = FileHandle.nullDevice
        do {
            try process.run()
        } catch {
            return "unavailable"
        }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        let output = String(data: data, encoding: .utf8)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return output.isEmpty ? "unavailable" : output
    }

    /// 只读诊断：不做任何 UI、不启动/停止任何服务、不写文件。
    static func jsonLine() -> String {
        let agent = LaunchAgentInspector.inspect()
        let owner: String
        if !agent.present {
            owner = "none"
        } else if agent.owned {
            owner = "app"
        } else {
            owner = "external"
        }
        let payload: [String: Any] = [
            "app_version": Axiom.appVersion,
            "bundle_path": Bundle.main.bundlePath,
            "bundle_executable": Bundle.main.executablePath ?? CommandLine.arguments.first ?? "",
            "uid": Int(getuid()),
            "healthz": healthzIsOK(),
            "server_agent_plist": agent.path,
            "server_agent_present": agent.present,
            "server_agent_owner": owner,
            "node_path": Axiom.nodePath,
            "node_version": nodeVersion(at: Axiom.nodePath)
        ]
        let data = (try? JSONSerialization.data(withJSONObject: payload, options: [.sortedKeys]))
            ?? Data("{}".utf8)
        return String(data: data, encoding: .utf8) ?? "{}"
    }
}

// MARK: - 服务状态模型

@MainActor
final class ServiceModel: ObservableObject {
    enum PendingAfterExit { case none, stop, restart }

    @Published private(set) var isRunning = false
    @Published private(set) var agent = AgentInfo(
        present: false, path: Axiom.userAgentPlist, owned: false, ownedPaths: [], hasExternal: false
    )
    @Published private(set) var ownedPID: Int32?
    @Published private(set) var busy = false
    @Published var feedback: String = ""
    /// 是否允许同一网络（局域网）直连；默认关闭，只监听本机。
    @Published var allowLAN = false
    @Published private(set) var lanToken = ""

    private var ownedProcess: Process?
    private var pendingAfterExit: PendingAfterExit = .none
    private var healthSession: URLSession
    private var healthInFlight = false
    private var timer: Timer?
    private let allowLANKey = "allowLAN"
    private let lanTokenKey = "lanToken"

    init() {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 1.2
        config.timeoutIntervalForResource = 2.0
        config.waitsForConnectivity = false
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.httpMaximumConnectionsPerHost = 1
        healthSession = URLSession(configuration: config)

        let defaults = UserDefaults.standard
        allowLAN = defaults.bool(forKey: allowLANKey)
        lanToken = defaults.string(forKey: lanTokenKey) ?? ""

        refreshAgent()
        refreshHealth()

        let timer = Timer(timeInterval: 2.0, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.refreshAgent()
                self?.refreshHealth()
            }
        }
        self.timer = timer
        RunLoop.main.add(timer, forMode: .common)
    }

    // MARK: 计算属性

    var statusText: String { isRunning ? "服务运行中 · 8787" : "服务未运行" }

    var modeText: String {
        if agent.present { return "由 LaunchAgent 管理" }
        if ownedProcess?.isRunning == true { return "由 App 管理（子进程）" }
        if isRunning { return "由外部进程运行（不受本 App 控制）" }
        return "未启动"
    }

    var canStop: Bool { ownedProcess?.isRunning == true }

    /// 停止按钮禁用时的简短说明。
    var stopHint: String? {
        if agent.present && ownedProcess == nil {
            return "停止不可用：服务由 LaunchAgent 管理，本 App 不会结束外部进程。"
        }
        if isRunning && ownedProcess == nil {
            return "停止不可用：当前服务不是由本 App 启动的。"
        }
        return nil
    }

    var serviceTarget: String { "gui/\(getuid())/\(Axiom.label)" }

    // MARK: 状态刷新

    func refreshAgent() {
        let info = LaunchAgentInspector.inspect()
        if info != agent { agent = info }
    }

    func refreshHealth() {
        if healthInFlight { return }
        healthInFlight = true
        var request = URLRequest(url: Axiom.healthURL, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 1.2)
        request.httpMethod = "GET"
        healthSession.dataTask(with: request) { [weak self] _, response, _ in
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.healthInFlight = false
                let running = (status == 200)
                if self.isRunning != running { self.isRunning = running }
            }
        }.resume()
    }

    private func refreshHealthSoon(after delay: Double) {
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
            Task { @MainActor [weak self] in self?.refreshHealth() }
        }
    }

    private func scheduleHealthRefreshes() {
        refreshHealth()
        refreshHealthSoon(after: 0.8)
        refreshHealthSoon(after: 1.8)
    }

    // MARK: 启动 / 停止 / 重启

    func startService() {
        guard !busy else { return }
        feedback = ""
        if isRunning {
            feedback = "服务已在运行。"
            refreshHealth()
            return
        }
        if let p = ownedProcess, p.isRunning {
            feedback = "内置服务进程已在运行，正在等待健康检查通过。"
            refreshHealth()
            return
        }
        refreshAgent()
        if agent.present {
            let result = Launchctl.run(["kickstart", "-k", serviceTarget])
            if result.ok {
                feedback = "已请求 LaunchAgent 启动服务。"
            } else {
                feedback = "launchctl kickstart 失败：\(brief(result.message))"
            }
            scheduleHealthRefreshes()
            return
        }
        startOwnedServer()
    }

    func stopService() {
        guard !busy else { return }
        refreshAgent()
        guard let process = ownedProcess, process.isRunning else {
            if agent.present {
                feedback = "停止不可用：服务由 LaunchAgent 管理，本 App 不会结束外部进程。"
            } else if isRunning {
                feedback = "停止不可用：当前服务不是由本 App 启动的。"
            } else {
                feedback = "服务未运行。"
            }
            return
        }
        pendingAfterExit = .stop
        busy = true
        feedback = "正在停止服务…"
        process.terminate()
        scheduleForceKill(pid: process.processIdentifier)
    }

    func restartService() {
        guard !busy else { return }
        refreshAgent()
        if agent.present {
            let result = Launchctl.run(["kickstart", "-k", serviceTarget])
            if result.ok {
                feedback = "已请求 LaunchAgent 重启服务。"
            } else {
                feedback = "launchctl kickstart 失败：\(brief(result.message))"
            }
            scheduleHealthRefreshes()
            return
        }
        if let process = ownedProcess, process.isRunning {
            pendingAfterExit = .restart
            busy = true
            feedback = "正在重启服务…"
            process.terminate()
            scheduleForceKill(pid: process.processIdentifier)
            return
        }
        if isRunning {
            feedback = "当前服务不是由本 App 或 LaunchAgent 启动的，无法重启。"
            return
        }
        feedback = "服务尚未启动，请先点击「启动服务」。"
    }

    private func startOwnedServer() {
        let nodePath = Axiom.nodePath
        let serverPath = Axiom.serverPath
        let serviceDir = Axiom.serviceDir
        let fm = FileManager.default
        guard fm.isExecutableFile(atPath: nodePath), fm.fileExists(atPath: serverPath) else {
            busy = false
            feedback = "找不到内置服务文件（\(serviceDir)）。"
            return
        }
        do {
            let outHandle = try makeLogHandle(Axiom.appLog)
            let errHandle = try makeLogHandle(Axiom.appErrLog)
            let process = Process()
            process.executableURL = URL(fileURLWithPath: nodePath)
            process.arguments = [serverPath]
            process.currentDirectoryURL = URL(fileURLWithPath: serviceDir, isDirectory: true)
            var environment = ProcessInfo.processInfo.environment
            environment["PANEL_PORT"] = "8787"
            environment["PATH"] = Axiom.servicePATH
            environment["HOME"] = NSHomeDirectory()
            environment["AUTO_REBOOT"] = "0"
            environment["INTERVAL"] = "1000"
            if allowLAN {
                environment["PANEL_BIND"] = "0.0.0.0"
                if !lanToken.isEmpty { environment["PANEL_TOKEN"] = lanToken }
            }
            process.environment = environment
            process.standardInput = FileHandle.nullDevice
            process.standardOutput = outHandle
            process.standardError = errHandle
            process.terminationHandler = { [weak self] finished in
                let pid = finished.processIdentifier
                Task { @MainActor [weak self] in
                    self?.processDidExit(pid: pid)
                }
            }
            try process.run()
            try? outHandle.close()
            try? errHandle.close()
            ownedProcess = process
            ownedPID = process.processIdentifier
            busy = false
            feedback = "已启动内置服务。"
            scheduleHealthRefreshes()
        } catch {
            busy = false
            feedback = "启动内置服务失败：\(brief(error.localizedDescription))"
        }
    }

    private func makeLogHandle(_ path: String) throws -> FileHandle {
        let fm = FileManager.default
        if !fm.fileExists(atPath: path) {
            let created = fm.createFile(
                atPath: path, contents: nil, attributes: [.posixPermissions: 0o644]
            )
            guard created else {
                throw NSError(domain: "AXIOM", code: 1, userInfo: [
                    NSLocalizedDescriptionKey: "无法创建日志文件 \(path)"
                ])
            }
        }
        guard let handle = FileHandle(forWritingAtPath: path) else {
            throw NSError(domain: "AXIOM", code: 2, userInfo: [
                NSLocalizedDescriptionKey: "无法写入日志文件 \(path)"
            ])
        }
        handle.seekToEndOfFile()
        return handle
    }

    private func scheduleForceKill(pid: Int32) {
        DispatchQueue.main.asyncAfter(deadline: .now() + 3.0) { [weak self] in
            Task { @MainActor [weak self] in
                guard let self,
                      let current = self.ownedProcess,
                      current.processIdentifier == pid,
                      current.isRunning else { return }
                kill(pid, SIGKILL)
            }
        }
    }

    private func processDidExit(pid: Int32) {
        guard let current = ownedProcess, current.processIdentifier == pid else {
            refreshHealth()
            return
        }
        ownedProcess = nil
        ownedPID = nil
        let action = pendingAfterExit
        pendingAfterExit = .none
        busy = false
        switch action {
        case .stop:
            feedback = "服务已停止。"
            refreshHealth()
        case .restart:
            feedback = "正在重启服务…"
            startOwnedServer()
            return
        case .none:
            feedback = "内置服务进程已退出。"
            refreshHealth()
        }
        refreshAgent()
        scheduleHealthRefreshes()
    }

    private func waitForExit(_ process: Process, timeout: TimeInterval) {
        let deadline = Date().addingTimeInterval(timeout)
        while process.isRunning && Date() < deadline {
            usleep(50_000)
        }
        if process.isRunning {
            kill(process.processIdentifier, SIGKILL)
            let killDeadline = Date().addingTimeInterval(1.0)
            while process.isRunning && Date() < killDeadline {
                usleep(50_000)
            }
        }
    }

    // MARK: 自启动

    func enableAutostart() {
        guard !busy else { return }
        refreshAgent()
        if agent.present {
            feedback = agent.owned ? "自启动已启用。" : "已存在其它安装的启动项（不会覆盖）。"
            return
        }
        if Bundle.main.bundlePath.hasPrefix("/Volumes/") {
            feedback = "请先将 App 拖入「应用程序」文件夹，再启用自启动。"
            return
        }
        let nodePath = Axiom.nodePath
        let serverPath = Axiom.serverPath
        let serviceDir = Axiom.serviceDir
        let fm = FileManager.default
        guard fm.isExecutableFile(atPath: nodePath), fm.fileExists(atPath: serverPath) else {
            feedback = "找不到内置服务文件，无法启用自启动。"
            return
        }
        busy = true
        defer { busy = false }

        // 若 App 自拉起的子进程正占用 8787，先停掉，让 LaunchAgent 接管。
        if let p = ownedProcess, p.isRunning {
            pendingAfterExit = .none
            p.terminate()
            waitForExit(p, timeout: 3.0)
            if ownedProcess?.processIdentifier == p.processIdentifier {
                ownedProcess = nil
                ownedPID = nil
            }
        }

        var environment: [String: Any] = [
            "AUTO_REBOOT": "0",
            "INTERVAL": "1000",
            "PANEL_PORT": "8787",
            "PATH": Axiom.servicePATH,
            "HOME": NSHomeDirectory()
        ]
        if allowLAN {
            environment["PANEL_BIND"] = "0.0.0.0"
            if !lanToken.isEmpty { environment["PANEL_TOKEN"] = lanToken }
        }
        let plist: [String: Any] = [
            "Label": Axiom.label,
            "ProgramArguments": ["/usr/bin/caffeinate", "-s", nodePath, serverPath],
            "EnvironmentVariables": environment,
            "WorkingDirectory": serviceDir,
            "RunAtLoad": true,
            "KeepAlive": true,
            "StandardOutPath": Axiom.serverLog,
            "StandardErrorPath": Axiom.serverErrLog
        ]
        let plistURL = URL(fileURLWithPath: Axiom.userAgentPlist)
        do {
            try fm.createDirectory(at: plistURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            let data = try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
            try data.write(to: plistURL, options: .atomic)
            try? fm.setAttributes([.posixPermissions: 0o644], ofItemAtPath: Axiom.userAgentPlist)
        } catch {
            feedback = "写入 LaunchAgent 失败：\(brief(error.localizedDescription))"
            refreshAgent()
            return
        }
        refreshAgent()

        let uid = getuid()
        let bootstrap = Launchctl.run(["bootstrap", "gui/\(uid)", Axiom.userAgentPlist])
        if !bootstrap.ok {
            feedback = "已写入启动项，但 launchctl bootstrap 失败：\(brief(bootstrap.message))"
            scheduleHealthRefreshes()
            return
        }
        var errors: [String] = []
        let enable = Launchctl.run(["enable", "gui/\(uid)/\(Axiom.label)"])
        if !enable.ok { errors.append("enable 失败：\(brief(enable.message))") }
        let kickstart = Launchctl.run(["kickstart", "-k", "gui/\(uid)/\(Axiom.label)"])
        if !kickstart.ok { errors.append("kickstart 失败：\(brief(kickstart.message))") }
        if errors.isEmpty {
            feedback = "已启用自启动，服务将随登录启动。"
        } else {
            feedback = "已写入启动项；" + errors.joined(separator: "；")
        }
        scheduleHealthRefreshes()
    }

    func removeAutostart() {
        guard !busy else { return }
        refreshAgent()
        guard agent.present else {
            feedback = "没有可移除的自启动项。"
            return
        }
        guard agent.owned else {
            feedback = "该启动项由其它安装管理，本 App 不会修改或移除。"
            return
        }
        busy = true
        defer { busy = false }

        let uid = getuid()
        let fm = FileManager.default
        var notes: [String] = []
        let result = Launchctl.run(["bootout", "gui/\(uid)/\(Axiom.label)"])
        if !result.ok { notes.append("bootout：\(brief(result.message))") }

        var removedAny = false
        for path in agent.ownedPaths where fm.fileExists(atPath: path) {
            do {
                try fm.removeItem(atPath: path)
                removedAny = true
            } catch {
                notes.append("删除 plist 失败：\(brief(error.localizedDescription))")
            }
        }
        refreshAgent()
        if removedAny && notes.isEmpty {
            feedback = "已移除自启动。"
        } else if removedAny {
            feedback = "已移除 plist（\(notes.joined(separator: "；"))）"
        } else {
            feedback = "移除自启动失败：\(notes.joined(separator: "；"))"
        }
        scheduleHealthRefreshes()
    }

    // MARK: 打开 / 退出

    // MARK: 同一网络连接（局域网）

    /// 生成 16 位十六进制访问令牌（首次开启时自动创建并保存）。
    static func makeToken() -> String {
        String(format: "%016llx", UInt64.random(in: 0...UInt64.max))
    }

    /// 本机 Wi-Fi / 有线网卡的 IPv4 地址，供手机端填写。
    static func localIPv4() -> String {
        var addrs: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&addrs) == 0, let first = addrs else { return "—" }
        defer { freeifaddrs(addrs) }
        var ptr: UnsafeMutablePointer<ifaddrs>? = first
        var fallback = ""
        while let cur = ptr {
            let ifa = cur.pointee
            if let sa = ifa.ifa_addr, sa.pointee.sa_family == UInt8(AF_INET) {
                let name = String(cString: ifa.ifa_name)
                var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
                if getnameinfo(sa, socklen_t(sa.pointee.sa_len), &host, socklen_t(host.count), nil, 0, NI_NUMERICHOST) == 0 {
                    let ip = String(cString: host)
                    if name == "en0" || name == "en1" { return ip }
                    if fallback.isEmpty && !ip.hasPrefix("127.") && !ip.hasPrefix("169.254.") { fallback = ip }
                }
            }
            ptr = ifa.ifa_next
        }
        return fallback.isEmpty ? "—" : fallback
    }

    /// 开关“允许同一网络连接”。App 自管的服务会立即按新设置重启；外部/LaunchAgent 管理的服务只保存设置并给出提示。
    func setAllowLAN(_ on: Bool) {
        guard !busy else { return }
        let defaults = UserDefaults.standard
        allowLAN = on
        defaults.set(on, forKey: allowLANKey)
        if on && lanToken.isEmpty {
            lanToken = Self.makeToken()
            defaults.set(lanToken, forKey: lanTokenKey)
        }
        let ipText = Self.localIPv4()
        if let process = ownedProcess, process.isRunning {
            pendingAfterExit = .restart
            busy = true
            feedback = on ? "正在按新设置重启服务…" : "正在关闭局域网监听并重启服务…"
            process.terminate()
            scheduleForceKill(pid: process.processIdentifier)
            return
        }
        if agent.present {
            guard agent.owned, agent.ownedPaths.contains(Axiom.userAgentPlist) else {
                feedback = on
                    ? "已保存。服务由外部 LaunchAgent 管理：请在其 plist 中加入 PANEL_BIND=0.0.0.0 与 PANEL_TOKEN=\(lanToken)，再重启服务（本 App 不会改动外部启动项）。"
                    : "已保存。服务由外部 LaunchAgent 管理，需从其 plist 移除 PANEL_BIND 后重启才生效。"
                return
            }
            let plistURL = URL(fileURLWithPath: Axiom.userAgentPlist)
            let fm = FileManager.default
            guard let data = try? Data(contentsOf: plistURL),
                  var plist = (try? PropertyListSerialization.propertyList(from: data, format: nil)) as? [String: Any] else {
                feedback = "无法读取本 App 写入的 LaunchAgent，设置已保存但未生效。"
                return
            }
            var environment = plist["EnvironmentVariables"] as? [String: Any] ?? [:]
            if on {
                environment["PANEL_BIND"] = "0.0.0.0"
                if !lanToken.isEmpty { environment["PANEL_TOKEN"] = lanToken }
            } else {
                environment.removeValue(forKey: "PANEL_BIND")
                environment.removeValue(forKey: "PANEL_TOKEN")
            }
            plist["EnvironmentVariables"] = environment
            busy = true
            defer { busy = false }
            do {
                let updated = try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
                try updated.write(to: plistURL, options: .atomic)
                try? fm.setAttributes([.posixPermissions: 0o644], ofItemAtPath: Axiom.userAgentPlist)
            } catch {
                feedback = "更新本 App 的 LaunchAgent 失败：\(brief(error.localizedDescription))"
                return
            }
            let result = Launchctl.run(["kickstart", "-k", "gui/\(getuid())/\(Axiom.label)"])
            refreshAgent()
            scheduleHealthRefreshes()
            if result.ok {
                feedback = on
                    ? "已按新设置重启服务：iPhone 填 \(ipText):8787，令牌用「复制访问令牌」。"
                    : "已关闭同一网络监听并重启服务。"
            } else {
                feedback = "已更新启动项，但重启服务失败：\(brief(result.message))"
            }
            return
        } else if isRunning {
            feedback = on
                ? "已保存。当前服务为外部进程，需手动以 PANEL_BIND=0.0.0.0 与 PANEL_TOKEN=\(lanToken) 重启。"
                : "已保存。当前服务为外部进程，重启后才生效。"
        } else if on {
            feedback = "已开启同一网络连接：iPhone 填 \(ipText):8787，令牌用「复制访问令牌」。"
        } else {
            feedback = "已关闭同一网络连接。"
        }
    }

    func copyLanToken() {
        guard !lanToken.isEmpty else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(lanToken, forType: .string)
        feedback = "访问令牌已复制到剪贴板。"
    }

    func openPanel() {
        NSWorkspace.shared.open(Axiom.panelURL)
    }

    func openRepository() {
        NSWorkspace.shared.open(Axiom.repositoryURL)
    }

    func openLog() {
        let fm = FileManager.default
        let path = fm.fileExists(atPath: Axiom.serverLog) ? Axiom.serverLog : Axiom.appLog
        if fm.fileExists(atPath: path) {
            NSWorkspace.shared.open(URL(fileURLWithPath: path))
        } else {
            feedback = "日志文件尚不存在：\(path)"
        }
    }

    func quit() {
        NSApp.terminate(nil)
    }

    /// 退出（含 Cmd+Q）时终止 App 自管子进程并等待退出；LaunchAgent 管理的服务不会被动到。
    func shutdownOwnedForExit() {
        pendingAfterExit = .none
        guard let process = ownedProcess, process.isRunning else { return }
        process.terminate()
        waitForExit(process, timeout: 3.0)
        ownedProcess = nil
        ownedPID = nil
    }

    private func brief(_ text: String, limit: Int = 140) -> String {
        let oneLine = text
            .replacingOccurrences(of: "\n", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if oneLine.count > limit {
            return String(oneLine.prefix(limit)) + "…"
        }
        return oneLine
    }
}

// MARK: - AppDelegate（单实例、退出时清理自管子进程）

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    static weak var sharedModel: ServiceModel?
    static weak var shared: AppDelegate?
    private var homeWindow: NSWindow?

    func applicationDidFinishLaunching(_ notification: Notification) {
        Self.shared = self
        // 作为独立的前台 App 运行：有自己的 Dock 图标、Cmd+Tab 条目和 Stage Manager 舞台，
        // 不再以 accessory（纯菜单栏代理）身份挂在其他 App 的舞台上。
        NSApp.setActivationPolicy(.regular)
        let myPID = ProcessInfo.processInfo.processIdentifier
        let bundleID = Bundle.main.bundleIdentifier ?? Axiom.bundleID
        let others = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID)
            .filter { $0.processIdentifier != myPID && !$0.isTerminated }
        if !others.isEmpty {
            // 单实例保护：已有同 bundle id 的实例在运行，本实例安静退出。
            NSApp.terminate(nil)
            return
        }
        // 打开 App 时直接显示主页面；之后关闭窗口仍可从菜单栏「显示主页面」重新打开。
        showHomeWindow()
    }

    func showHomeWindow() {
        guard let model = AppDelegate.sharedModel else { return }
        if homeWindow == nil {
            let window = NSWindow(
                contentRect: NSRect(x: 0, y: 0, width: 1040, height: 760),
                styleMask: [.titled, .closable, .miniaturizable, .resizable],
                backing: .buffered,
                defer: false
            )
            window.title = "AXIOM 桌搭监控台"
            window.minSize = NSSize(width: 900, height: 620)
            window.isReleasedWhenClosed = false
            window.backgroundColor = NSColor(red: 0.016, green: 0.020, blue: 0.040, alpha: 1)
            window.appearance = NSAppearance(named: .darkAqua)
            if !window.setFrameUsingName("AxiomHomeWindow") {
                window.center()
            }
            window.setFrameAutosaveName("AxiomHomeWindow")
            window.contentView = NSHostingView(rootView: AxiomHomeView(model: model))
            homeWindow = window
        }
        homeWindow?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    @MainActor
    static func showHome() {
        if let delegate = shared {
            delegate.showHomeWindow()
        } else if let delegate = NSApp.delegate as? AppDelegate {
            delegate.showHomeWindow()
        }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        showHomeWindow()
        return true
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    func applicationWillTerminate(_ notification: Notification) {
        AppDelegate.sharedModel?.shutdownOwnedForExit()
    }
}

// MARK: - 菜单内容

struct MenuContent: View {
    @ObservedObject var model: ServiceModel

    var body: some View {
        Group {
            Button("显示主页面") { AppDelegate.showHome() }
            Divider()
            Text(model.statusText)
            Text("管理状态：\(model.modeText)")
            if !model.feedback.isEmpty {
                Text("提示：\(model.feedback)")
            }
            Divider()
            Button("打开控制面板") { model.openPanel() }
            Divider()
            Button("启动服务") { model.startService() }
                .disabled(model.busy)
            Button("停止服务") { model.stopService() }
                .disabled(!model.canStop || model.busy)
            if let hint = model.stopHint {
                Text(hint)
            }
            Button("重启服务") { model.restartService() }
                .disabled(model.busy)
        }

        Divider()

        Group {
            Toggle("允许同一网络连接（iPhone 直连）", isOn: Binding(
                get: { model.allowLAN },
                set: { model.setAllowLAN($0) }
            ))
            .disabled(model.busy)
            if model.allowLAN {
                Button("复制访问令牌") { model.copyLanToken() }
                Text("手机填 \(ServiceModel.localIPv4()):8787")
                if model.agent.present && !model.agent.owned {
                    Text("LaunchAgent 管理的服务需在 plist 里加 PANEL_BIND 与 PANEL_TOKEN 后重启")
                }
            } else {
                Text("同一网络连接默认关闭，服务只监听 127.0.0.1")
            }
        }

        Divider()

        Group {
            Text("自启动")
            if model.agent.present {
                Text("自启动已启用")
                if !model.agent.owned {
                    Text("由其它安装管理（不会覆盖）")
                }
                Button("移除自启动") { model.removeAutostart() }
                    .disabled(!model.agent.owned || model.busy)
            } else {
                Button("启用自启动") { model.enableAutostart() }
                    .disabled(model.busy)
            }
            Divider()
            Button("打开服务日志") { model.openLog() }
            Text("访问方式：本机浏览器打开 http://127.0.0.1:8787")
            Text("默认只监听本机 127.0.0.1；iPhone 可经数据线或同一网络连接。")
            Divider()
            Text("AXIOM 桌搭监控台")
            Text("版本 \(Axiom.appVersion)")
        }

        Divider()

        Button("打开 GitHub 仓库") { model.openRepository() }

        Divider()

        Button("退出 AXIOM 桌搭监控台") { model.quit() }
    }
}

// MARK: - App 入口

@main
struct AxiomMenuApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @StateObject private var model: ServiceModel

    init() {
        // --selftest：不进入 SwiftUI / AppKit 运行循环，不显示任何 UI，只打印一行 JSON。
        if CommandLine.arguments.contains("--selftest") {
            let line = SelfTest.jsonLine()
            if let data = (line + "\n").data(using: .utf8) {
                FileHandle.standardOutput.write(data)
            }
            exit(0)
        }
        let serviceModel = ServiceModel()
        _model = StateObject(wrappedValue: serviceModel)
        AppDelegate.sharedModel = serviceModel
    }

    var body: some Scene {
        MenuBarExtra {
            MenuContent(model: model)
        } label: {
            Image(systemName: "bolt.horizontal.circle.fill")
                .accessibilityLabel("AXIOM 桌搭监控台")
        }
        .menuBarExtraStyle(.menu)
    }
}
