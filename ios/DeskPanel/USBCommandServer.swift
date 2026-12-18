import Foundation
import Network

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
