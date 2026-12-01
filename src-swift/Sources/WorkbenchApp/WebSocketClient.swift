import Foundation

/// WS 帧（服务端推送）。用 JSONSerialization 按 type 分发，v 必须为 1。
enum ServerFrame {
    case hello(deviceId: String, lastSeq: Int)
    case message(ChatMessage)
    case peerOnline
    case peerOffline
    case peersSnapshot
    case todoChanged
    case fileReceived
    case backupProgress(stage: String, pct: Int)
    case error(code: String, message: String)
    case other(String)

    init?(dict: [String: Any]) {
        guard let v = dict["v"] as? Int, v == 1 else { return nil }
        let type = dict["type"] as? String ?? ""
        switch type {
        case "hello":
            self = .hello(deviceId: dict["device_id"] as? String ?? "",
                          lastSeq: dict["last_seq"] as? Int ?? 0)
        case "message.new":
            if let data = try? JSONSerialization.data(withJSONObject: dict),
               let msg = try? JSONDecoder().decode(ChatMessage.self, from: data) {
                self = .message(msg)
            } else { return nil }
        case "peer.online": self = .peerOnline
        case "peer.offline": self = .peerOffline
        case "peers.snapshot": self = .peersSnapshot
        case "todo.changed": self = .todoChanged
        case "file.received": self = .fileReceived
        case "backup.progress":
            self = .backupProgress(stage: dict["stage"] as? String ?? "",
                                   pct: dict["pct"] as? Int ?? 0)
        case "error":
            self = .error(code: dict["code"] as? String ?? "",
                          message: dict["message"] as? String ?? "")
        default: self = .other(type)
        }
    }
}

/// 轻量 WebSocket 客户端：URLSessionWebSocketTask，断线 3s 自动重连，
/// 重连语义靠 lastSeq 补漏（由 Store 负责）。
final class WebSocketClient: NSObject, URLSessionWebSocketDelegate {
    private let port: Int
    private let clientId: String
    private var task: URLSessionWebSocketTask?
    private var session: URLSession!
    private var reconnectWork: DispatchWorkItem?
    private var closed = false
    var onFrame: ((ServerFrame) -> Void)?

    init(port: Int, clientId: String) {
        self.port = port
        self.clientId = clientId
        super.init()
        self.session = URLSession(configuration: .default, delegate: self, delegateQueue: nil)
    }

    func connect(afterSeq: Int = 0) {
        closed = false
        let s = "ws://127.0.0.1:\(port)/ws?client_id=\(clientId)&after_seq=\(afterSeq)"
            .addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? ""
        guard let url = URL(string: s) else { return }
        let t = session.webSocketTask(with: url)
        self.task = t
        t.resume()
        receiveLoop()
        startPing()
    }

    func close() {
        closed = true
        reconnectWork?.cancel()
        task?.cancel(with: .goingAway, reason: nil)
        task = nil
    }

    private func receiveLoop() {
        task?.receive { [weak self] result in
            guard let self = self, !self.closed else { return }
            switch result {
            case .success(let message):
                if case .string(let text) = message,
                   let data = text.data(using: .utf8),
                   let dict = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
                   let frame = ServerFrame(dict: dict) {
                    DispatchQueue.main.async { self.onFrame?(frame) }
                }
                self.receiveLoop()
            case .failure:
                self.scheduleReconnect()
            }
        }
    }

    private func startPing() {
        DispatchQueue.global().asyncAfter(deadline: .now() + 30) { [weak self] in
            guard let self = self, !self.closed else { return }
            self.task?.send(.string("{\"v\":1,\"type\":\"ping\",\"ts\":\"\"}")) { _ in }
            self.startPing()
        }
    }

    private func scheduleReconnect() {
        guard !closed else { return }
        let work = DispatchWorkItem { [weak self] in
            guard let self = self, !self.closed else { return }
            self.connect()
        }
        reconnectWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 3, execute: work)
    }
}
