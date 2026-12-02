import SwiftUI
import AppKit
import AVKit

// MARK: - 一起看（房间同步）
//
// 服务端（本机或用户填的服务器地址）只做两件事：
//   1. POST /api/watch/create 发一个 6 位房间码；
//   2. WS /api/watch/ws?room=CODE 广播「视频地址 / 播放 / 暂停 / 拖进度」。
// 视频流不过服务端 —— 各端自己拉同一个地址，所以局域网里只有控制信令。
//
// 时间对齐：服务端给每个事件打两个时间戳（事件发生 at、发送 now，都是服务端时钟）。
// 客户端用 now - 本地接收时间 估出时钟偏移，再用 at 换算「现在应该播到第几秒」，
// 这样几台机器系统时间差几秒也不会各播各的。

struct WatchChat: Decodable, Identifiable {
    var id: String { "\(from ?? "")-\(at ?? 0)-\(text ?? "")" }
    let from: String?
    let text: String?
    let at: Double?
}

private struct WatchFrame: Decodable {
    let type: String
    let code: String?
    let video: String?
    let title: String?
    let playing: Bool?
    let position: Double?
    let speed: Double?
    let at: Double?
    let now: Double?
    let users: [String]?
    let chat: [WatchChat]?
    let from: String?
    let fromId: String?
    let text: String?
    let message: String?
}

private struct WatchEnvelope<T: Decodable>: Decodable {
    let ok: Bool
    let data: T?
    let error: WatchError?
}

private struct WatchError: Decodable {
    let code: String?
    let message: String?
}

private struct WatchCreateData: Decodable {
    let code: String
}

@MainActor
final class WatchSession: ObservableObject {
    static let shared = WatchSession()

    enum Mode: String, CaseIterable, Identifiable {
        case lan, server
        var id: String { rawValue }
        var label: String {
            switch self {
            case .lan: return "局域网"
            case .server: return "服务器"
            }
        }
    }

    @Published var mode: Mode = .lan
    /// 服务器模式下手填的地址（`192.168.1.9:8787` 或 `http://host:port`）。
    @Published var serverAddress = UserDefaults.standard.string(forKey: "watch.server") ?? ""
    @Published var codeInput = ""
    @Published var joining = false
    @Published var errorText = ""
    @Published private(set) var roomCode = ""
    @Published private(set) var connected = false
    @Published private(set) var users: [String] = []
    @Published private(set) var videoURL = ""
    @Published private(set) var videoTitle = ""
    @Published private(set) var playing = false
    @Published private(set) var position: Double = 0
    /// 房间倍速（1 = 常速）。倍速必须全房间一致，否则各端进度会越拉越远。
    @Published private(set) var speed: Double = 1
    @Published private(set) var chat: [WatchChat] = []
    /// 每次收到同步事件自增，播放器据此重新对齐（同一个事件不会重复应用）。
    @Published private(set) var syncTick = 0
    @Published private(set) var lastEventFrom = ""

    /// 房间服务状态：房间码与信令都要它，没有它「一起看」只能本地看文件。
    enum ServiceState: Equatable {
        case unknown            // 还没探测
        case off                // 没有服务在跑
        case starting           // 正在拉起
        case on(version: String)
        case failed(String)
    }

    @Published private(set) var service: ServiceState = .unknown

    var serviceOn: Bool { if case .on = service { return true }; return false }

    /// 本机服务端口与局域网地址，由页面在出现时注入。
    var localPort = 8787
    var lanIP = ""

    private var socket: URLSessionWebSocketTask?
    private var receiveTask: Task<Void, Never>?
    private var baseURL: URL?
    /// 服务端时钟 - 本地时钟（秒）。
    private var clockOffset: Double = 0
    private var myName: String {
        let raw = UserDefaults.standard.string(forKey: "device.name") as String? ?? ""
        let name = raw.isEmpty ? "我的 Mac" : raw
        return name
    }

    private init() {}

    // MARK: 地址

    func configure(port: Int, lanIP: String) {
        localPort = port == 0 ? 8787 : port
        self.lanIP = lanIP
        if serverAddress.isEmpty, !lanIP.isEmpty {
            serverAddress = "\(lanIP):\(localPort)"
        }
    }

    // MARK: 房间服务

    /// 探测本机 `:port/health`，成功即视为服务可用。
    func probeService() async {
        guard let url = URL(string: "http://127.0.0.1:\(localPort)/health") else { return }
        var req = URLRequest(url: url)
        req.timeoutInterval = 1.6
        do {
            let (data, resp) = try await URLSession.shared.data(for: req)
            guard (resp as? HTTPURLResponse)?.statusCode == 200 else { throw URLError(.badServerResponse) }
            // /health 有两种形态：{ok,data:{version}} 与平铺的 {version}
            let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
            let nested = obj?["data"] as? [String: Any]
            service = .on(version: (nested?["version"] as? String) ?? (obj?["version"] as? String) ?? "")
        } catch {
            service = .off
        }
    }

    /// 导出部署包这类失败，复用页面上的提示位（不弹窗、不打断）。
    func reportServiceNote(_ text: String) { errorText = text }

    /// 「开启服务」：让 Store 把内嵌的 workbench-server 拉起来，起来后再探一次。
    func startService(using store: Store) {
        guard service != .starting else { return }
        service = .starting
        store.ensureBackend(force: true) { [weak self] ok in
            guard let self else { return }
            Task { @MainActor in
                guard ok else {
                    self.service = .failed("没能启动本地服务，确认 App 完整安装后再试。")
                    return
                }
                await self.probeService()
                if !self.serviceOn {
                    self.service = .failed("端口 \(self.localPort) 没有响应，可能被别的程序占了。")
                }
            }
        }
    }

    /// 可复制给别人用的地址（局域网模式）。
    var shareAddress: String {
        lanIP.isEmpty ? "127.0.0.1:\(localPort)" : "\(lanIP):\(localPort)"
    }

    private func resolvedBase() -> URL? {
        switch mode {
        case .lan:
            return URL(string: "http://127.0.0.1:\(localPort)")
        case .server:
            var text = serverAddress.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { return nil }
            if !text.contains("://") { text = "http://" + text }
            if text.hasSuffix("/") { text.removeLast() }
            return URL(string: text)
        }
    }

    // MARK: 创建 / 加入 / 离开

    func createRoom() async {
        guard let base = resolvedBase() else {
            errorText = "先填服务器地址，例如 192.168.1.9:8787"
            return
        }
        joining = true; errorText = ""
        defer { joining = false }
        do {
            var req = URLRequest(url: base.appendingPathComponent("api/watch/create"))
            req.httpMethod = "POST"
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            req.timeoutInterval = 8
            req.httpBody = try JSONEncoder().encode(["name": myName])
            let (data, resp) = try await URLSession.shared.data(for: req)
            guard (resp as? HTTPURLResponse).map({ (200..<300).contains($0.statusCode) }) ?? false else {
                throw URLError(.badServerResponse)
            }
            let env = try JSONDecoder().decode(WatchEnvelope<WatchCreateData>.self, from: data)
            guard env.ok, let created = env.data else {
                throw NSError(domain: "watch", code: 1,
                              userInfo: [NSLocalizedDescriptionKey: env.error?.message ?? "创建房间失败"])
            }
            roomCode = created.code
            baseURL = base
            await openSocket(base: base, code: created.code)
            UserDefaults.standard.set(serverAddress, forKey: "watch.server")
        } catch {
            errorText = "连不上服务：\(error.localizedDescription)"
        }
    }

    func joinRoom() async {
        let code = codeInput.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        guard code.count >= 4 else {
            errorText = "输入房间码（6 位，创建者那边能看到）"
            return
        }
        guard let base = resolvedBase() else {
            errorText = "先填服务器地址，例如 192.168.1.9:8787"
            return
        }
        joining = true; errorText = ""
        defer { joining = false }
        // 先探一下房间在不在，省得连上去才发现码错了。
        do {
            let url = base.appendingPathComponent("api/watch/room/\(code)")
            var req = URLRequest(url: url)
            req.timeoutInterval = 6
            let (_, resp) = try await URLSession.shared.data(for: req)
            if let http = resp as? HTTPURLResponse, http.statusCode == 404 {
                errorText = "房间 \(code) 不存在：确认房间码，或让创建者先开好房间"
                return
            }
        } catch {
            errorText = "连不上服务：\(error.localizedDescription)"
            return
        }
        roomCode = code
        baseURL = base
        await openSocket(base: base, code: code)
        UserDefaults.standard.set(serverAddress, forKey: "watch.server")
    }

    private func openSocket(base: URL, code: String) async {
        closeSocket()
        guard var comps = URLComponents(url: base, resolvingAgainstBaseURL: false) else { return }
        comps.scheme = (base.scheme == "https") ? "wss" : "ws"
        comps.path = "/api/watch/ws"
        comps.queryItems = [URLQueryItem(name: "room", value: code),
                            URLQueryItem(name: "name", value: myName)]
        guard let url = comps.url else { return }
        let task = URLSession.shared.webSocketTask(with: url)
        socket = task
        task.resume()
        receiveTask = Task { [weak self] in
            await self?.receiveLoop(task)
        }
        // 首帧可能是 hello/state，等它到了再算连上。
        try? await Task.sleep(nanoseconds: 400_000_000)
        if socket === task, socket?.state == .running { connected = true }
    }

    private func receiveLoop(_ task: URLSessionWebSocketTask) async {
        while !Task.isCancelled {
            do {
                let msg = try await task.receive()
                guard task === socket else { return }
                switch msg {
                case .string(let text):
                    handle(text)
                case .data(let data):
                    if let text = String(data: data, encoding: .utf8) { handle(text) }
                @unknown default:
                    break
                }
            } catch {
                guard task === socket else { return }
                connected = false
                return
            }
        }
    }

    private func handle(_ text: String) {
        guard let data = text.data(using: .utf8),
              let frame = try? JSONDecoder().decode(WatchFrame.self, from: data) else { return }
        // 时钟偏移：服务端发送时刻 - 本地收到时刻。
        if let now = frame.now, now > 0 {
            clockOffset = now / 1000 - Date().timeIntervalSince1970
        }
        switch frame.type {
        case "state", "sync":
            if let v = frame.video { videoURL = v }
            if let t = frame.title { videoTitle = t }
            if let p = frame.playing { playing = p }
            if let pos = frame.position { position = pos }
            if let sp = frame.speed, sp.isFinite, sp > 0 { speed = sp }
            if let at = frame.at, at > 0 { lastEventAt = at / 1000 }
            if let u = frame.users { users = u }
            if let c = frame.chat { chat = c }
            if let from = frame.from { lastEventFrom = from }
            // 自己发的事件也会回环一次，但位置是我们本地的，重放一格不会跳。
            syncTick += 1
        case "users":
            if let u = frame.users { users = u }
        case "chat":
            if let from = frame.from, let text = frame.text {
                chat.append(WatchChat(from: from, text: text, at: frame.at))
                if chat.count > 60 { chat.removeFirst(chat.count - 60) }
            }
        case "error":
            errorText = frame.message ?? "房间出错了"
        default:
            break
        }
    }

    /// 目标位置：服务端说「at 那一刻在 position，且正在播」→ 现在应该是 position + 经过时间。
    func targetPosition() -> Double {
        guard playing else { return position }
        let now = Date().timeIntervalSince1970 + clockOffset
        let elapsed = max(0, now - lastEventAt)
        // 上限 12 秒：刚进房间或断线重连时，别一下跳太远。
        return position + min(elapsed, 12) * max(speed, 0.1)
    }

    /// 最近一次事件的服务端时间（秒），用来算「现在该播到哪」。
    private var lastEventAt: Double = 0

    // MARK: 发送

    func setVideo(_ url: String, title: String) {
        let trimmed = url.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        videoURL = trimmed
        videoTitle = title
        send(["type": "video", "url": trimmed, "title": title])
    }

    func report(playing: Bool, time: Double) {
        self.playing = playing
        position = time
        send(["type": playing ? "play" : "pause", "t": time])
    }

    func reportSeek(_ time: Double) {
        position = time
        send(["type": "seek", "t": time])
    }

    /// 改倍速：带上当前位置，服务端据此重算「现在该播到哪」。
    func setSpeed(_ v: Double, at time: Double) {
        let clamped = min(max(v, 0.5), 2.0)
        speed = clamped
        position = time
        send(["type": "speed", "speed": clamped, "t": time])
    }

    func sendChat(_ text: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        send(["type": "chat", "text": trimmed])
    }

    private func send(_ payload: [String: Any]) {
        guard let socket, let data = try? JSONSerialization.data(withJSONObject: payload),
              let text = String(data: data, encoding: .utf8) else { return }
        socket.send(.string(text)) { _ in }
    }

    // MARK: 离开

    func leave() {
        closeSocket()
        roomCode = ""
        connected = false
        users = []
        videoURL = ""
        videoTitle = ""
        playing = false
        position = 0
        speed = 1
        chat = []
        errorText = ""
    }

    private func closeSocket() {
        receiveTask?.cancel()
        receiveTask = nil
        socket?.cancel(with: .goingAway, reason: nil)
        socket = nil
    }
}

// MARK: - 页面

struct WatchPage: View {
    @ObservedObject private var session = WatchSession.shared
    @EnvironmentObject private var store: Store
    @StateObject private var playback = WatchPlayer()

    @State private var urlDraft = ""
    @State private var chatDraft = ""
    /// 本机正在拖进度：拖动期间不跟随房间事件，免得手一松就被拉回去。
    @State private var scrubbing = false
    @State private var showingDeploy = false

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            PageTitle(text: "一起看", caption: pageCaption)

            if session.connected {
                roomBody
            } else {
                entryBody
            }
        }
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .onAppear {
            session.configure(port: store.device.port, lanIP: store.device.lanIP)
            if urlDraft.isEmpty { urlDraft = session.videoURL }
            Task { await session.probeService() }
        }
        .sheet(isPresented: $showingDeploy) { WatchDeploySheet() }
        // 启动瞬间 LAN IP 还是空的：等探测/peer 信息回来再补上，避免把 127.0.0.1 发给别人。
        .onChange(of: store.device.lanIP) { ip in
            session.configure(port: store.device.port, lanIP: ip)
        }
        .onChange(of: session.videoURL) { v in
            urlDraft = v
            if !v.isEmpty { playback.load(v) }
        }
        .onChange(of: session.syncTick) { _ in
            guard !scrubbing, !session.videoURL.isEmpty else { return }
            playback.load(session.videoURL)
            playback.follow(playing: session.playing,
                            target: session.targetPosition(),
                            rate: WatchRate.nearest(session.speed))
        }
        // 别人改了倍速：本机跟上，但不回发（否则会来回震荡）。
        .onChange(of: session.speed) { v in
            playback.setRate(WatchRate.nearest(v))
        }
        // 本机播完：把「暂停」同步出去，否则房间里其他人会一直停在结尾。
        .onChange(of: playback.endedTick) { _ in
            session.report(playing: false, time: playback.duration)
        }
        .onDisappear {
            playback.stop()
        }
    }

    // MARK: 房间服务卡

    /// 服务状态 + 一键开启 + 部署包。没有服务就没有房间码，所以放在最前面。
    private var serviceCard: some View {
        VStack(alignment: .leading, spacing: Space.m) {
            HStack(spacing: Space.m) {
                ZStack {
                    Circle().fill(serviceColor.opacity(0.14)).frame(width: 26, height: 26)
                    Circle().fill(serviceColor).frame(width: 7, height: 7)
                }
                VStack(alignment: .leading, spacing: 1) {
                    Text(serviceTitle).font(Type.subheading)
                    Text(serviceDetail)
                        .font(Type.caption)
                        .foregroundStyle(.tertiary)
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: Space.m)

                switch session.service {
                case .starting:
                    HStack(spacing: 6) {
                        ProgressView().controlSize(.small)
                        Text("启动中…").font(Type.caption).foregroundStyle(.secondary)
                    }
                case .on:
                    Button("重新检测") { Task { await session.probeService() } }
                        .buttonStyle(.borderless)
                        .font(Type.caption)
                default:
                    Button {
                        session.startService(using: store)
                    } label: {
                        Text("开启服务").font(Type.caption)
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                }
            }

            HStack(spacing: Space.l) {
                Button {
                    do {
                        let url = try WatchDeploy.export()
                        WatchDeploy.reveal(url)
                    } catch {
                        session.reportServiceNote(error.localizedDescription)
                    }
                } label: {
                    HStack(spacing: 4) {
                        Icon.transfer.body(size: 9)
                        Text("导出部署包")
                    }
                    .font(Type.caption)
                    .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)

                Button {
                    showingDeploy = true
                } label: {
                    HStack(spacing: 4) {
                        Icon.book.body(size: 9)
                        Text("部署说明")
                    }
                    .font(Type.caption)
                    .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)

                Spacer(minLength: Space.m)
                Text("服务只发房间码与播放信令，不中转视频")
                    .font(Type.micro)
                    .foregroundStyle(.tertiary)
            }
        }
        .padding(Space.l)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: Radius.tile, style: .continuous)
            .fill(Color.primary.opacity(0.035)))
        .overlay(RoundedRectangle(cornerRadius: Radius.tile, style: .continuous)
            .strokeBorder(Palette.cardStroke, lineWidth: 1))
    }

    private var serviceColor: Color {
        switch session.service {
        case .on: return Palette.online
        case .starting: return Palette.warn
        case .failed: return Palette.danger
        case .off: return Color.secondary.opacity(0.5)
        case .unknown: return Color.secondary.opacity(0.5)
        }
    }

    private var serviceTitle: String {
        switch session.service {
        case .on: return "房间服务 · 已开启"
        case .starting: return "正在启动房间服务…"
        case .failed: return "房间服务启动失败"
        case .off: return "房间服务未开启"
        case .unknown: return "正在检测房间服务…"
        }
    }

    private var serviceDetail: String {
        switch session.service {
        case .on(let version):
            let v = version.isEmpty ? "" : " · v\(version)"
            return "\(session.shareAddress)\(v)"
        case .failed(let why):
            return why
        case .starting:
            return "正在拉起本机服务，通常一秒内就好。"
        case .off:
            return "点「开启服务」，本机和同一 Wi-Fi 的设备就能开房了。"
        case .unknown:
            return "稍等一下。"
        }
    }

    private var pageCaption: String {
        if session.connected {
            let title = session.videoTitle.isEmpty ? "还没选片" : session.videoTitle
            return "房间 \(session.roomCode) · \(session.users.count) 人在线 · \(title)"
        }
        return "开一个房间，把地址和房间码给同看的人；视频流各端直连，不过服务端"
    }

    // MARK: 入场

    private var entryBody: some View {
        VStack(alignment: .leading, spacing: 14) {
            serviceCard

            Picker("", selection: $session.mode) {
                ForEach(WatchSession.Mode.allCases) { m in
                    Text(m.label).tag(m)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .frame(width: 220)

            VStack(alignment: .leading, spacing: 10) {
                if session.mode == .lan {
                    HStack(spacing: 8) {
                        Text("本机地址").font(Typography.caption).foregroundStyle(.secondary)
                        Text(session.shareAddress)
                            .font(.system(size: 11.5, design: .monospaced))
                            .textSelection(.enabled)
                        Button("复制") {
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString(session.shareAddress, forType: .string)
                        }
                        .buttonStyle(.borderless)
                        .font(Typography.caption)
                        Spacer()
                    }
                    Text("同一 Wi-Fi 下的设备用「服务器」模式填这个地址；本机自己看可以直接加入。")
                        .font(Typography.micro)
                        .foregroundStyle(.tertiary)
                } else {
                    HStack(spacing: 8) {
                        Text("服务器地址").font(Typography.caption).foregroundStyle(.secondary)
                        TextField("192.168.1.9:8787", text: $session.serverAddress)
                            .textFieldStyle(.roundedBorder)
                            .frame(width: 240)
                        if !store.peers.isEmpty {
                            Menu("局域网设备") {
                                ForEach(store.peers.filter { !$0.isSelf && !$0.ip.isEmpty }) { p in
                                    Button("\(p.name) · \(p.ip):\(p.port)") {
                                        session.serverAddress = "\(p.ip):\(p.port)"
                                    }
                                }
                            }
                            .menuStyle(.borderlessButton)
                            .frame(width: 110)
                        }
                        Spacer()
                    }
                    Text("填创建房间那台设备显示的地址；也可以直接选同一局域网里在线的设备。")
                        .font(Typography.micro)
                        .foregroundStyle(.tertiary)
                }

                HStack(spacing: 8) {
                    Text("房间码").font(Typography.caption).foregroundStyle(.secondary)
                    TextField("6 位房间码", text: $session.codeInput)
                        .textFieldStyle(.roundedBorder)
                        .frame(width: 150)
                        .font(.system(size: 13, design: .monospaced))
                    Button {
                        Task { await session.joinRoom() }
                    } label: {
                        Text(session.joining ? "连接中…" : "加入房间").font(Typography.caption)
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                    .disabled(session.joining)

                    Button {
                        Task { await session.createRoom() }
                    } label: {
                        Text("新建房间").font(Typography.caption)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .disabled(session.joining)

                    Spacer()
                }

                if !session.errorText.isEmpty {
                    HStack(spacing: 6) {
                        Image(systemName: "exclamationmark.triangle").font(.system(size: 10))
                        Text(session.errorText).font(Typography.caption)
                    }
                    .foregroundStyle(Palette.warn)
                }
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .card(padding: 0)

            Text("房间是临时的，最后一个人离开就关闭；服务端只转发播放/暂停/进度/倍速与聊天，不转发视频。")
                .font(Typography.micro)
                .foregroundStyle(.tertiary)
        }
    }

    // MARK: 房间里

    private var roomBody: some View {
        VStack(alignment: .leading, spacing: 12) {
            roomHeader

            videoBlock

            controlBlock

            HStack(alignment: .top, spacing: 12) {
                sourceRow
                chatCard
            }
        }
    }

    private var roomHeader: some View {
        HStack(spacing: 10) {
            HStack(spacing: 6) {
                Text(session.roomCode)
                    .font(.system(size: 14, weight: .semibold, design: .monospaced))
                    .tracking(1.5)
                Button {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(session.roomCode, forType: .string)
                } label: {
                    Image(systemName: "doc.on.doc").font(.system(size: 9.5))
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .help("复制房间码")
            }
            .padding(.horizontal, 9).padding(.vertical, 3)
            .background(Capsule().fill(Color.primary.opacity(0.06)))

            Text(session.mode == .lan ? session.shareAddress : session.serverAddress)
                .font(.system(size: 10, design: .monospaced))
                .foregroundStyle(.tertiary)
                .textSelection(.enabled)

            Spacer(minLength: 4)

            HStack(spacing: 4) {
                ForEach(session.users.prefix(6), id: \.self) { name in
                    Text(name)
                        .font(.system(size: 9.5))
                        .padding(.horizontal, 6).padding(.vertical, 2)
                        .background(Capsule().fill(Color.primary.opacity(0.06)))
                }
                if session.users.count > 6 {
                    Text("+\(session.users.count - 6)").font(.system(size: 9.5)).foregroundStyle(.tertiary)
                }
            }

            Button("离开") { session.leave() }
                .buttonStyle(.bordered)
                .controlSize(.small)
        }
    }

    private var videoBlock: some View {
        ZStack {
            RoundedRectangle(cornerRadius: Metric.rCard, style: .continuous).fill(Color.black)

            if session.videoURL.isEmpty {
                VStack(spacing: 8) {
                    Image(systemName: "play.rectangle").font(.system(size: 26))
                        .foregroundStyle(.white.opacity(0.4))
                    Text("把视频地址粘到下面，房间里所有人会一起切过去")
                        .font(Typography.caption)
                        .foregroundStyle(.white.opacity(0.5))
                }
            } else {
                WatchVideoSurface(player: playback.player)
                    .clipShape(RoundedRectangle(cornerRadius: Metric.rCard, style: .continuous))
                    .onTapGesture(count: 2) { togglePlayback() }

                if playback.loading {
                    VStack(spacing: 6) {
                        ProgressView().controlSize(.small).tint(.white)
                        Text("缓冲中…").font(Typography.micro).foregroundStyle(.white.opacity(0.6))
                    }
                    .padding(10)
                    .background(RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .fill(Color.black.opacity(0.45)))
                }

                if !playback.failed.isEmpty {
                    VStack(spacing: 6) {
                        Text(playback.failed)
                            .font(Typography.caption)
                            .foregroundStyle(.white.opacity(0.9))
                            .multilineTextAlignment(.center)
                        Text("检查地址是否可直连（mp4 / m3u8），或换一条线路。")
                            .font(Typography.micro)
                            .foregroundStyle(.white.opacity(0.5))
                    }
                    .padding(14)
                    .background(RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(Color.black.opacity(0.55)))
                }

                if !session.videoTitle.isEmpty {
                    VStack {
                        Spacer()
                        HStack {
                            Spacer()
                            Text(session.videoTitle)
                                .font(Typography.micro)
                                .foregroundStyle(.white.opacity(0.65))
                                .lineLimit(1)
                        }
                    }
                    .padding(10)
                    .allowsHitTesting(false)
                }
            }
        }
        .aspectRatio(16.0 / 9.0, contentMode: .fit)
        .frame(maxHeight: 360)
        .focusable()
        .onKeyPress(.space) {
            // 空格播放/暂停：mac 上所有播放器都这样，不用先找按钮。
            guard session.connected else { return .ignored }
            togglePlayback()
            return .handled
        }
        .onKeyPress(.leftArrow) {
            guard session.connected, !session.videoURL.isEmpty else { return .ignored }
            playback.seek(by: -5)
            session.reportSeek(playback.currentTime)
            return .handled
        }
        .onKeyPress(.rightArrow) {
            guard session.connected, !session.videoURL.isEmpty else { return .ignored }
            playback.seek(by: 5)
            session.reportSeek(playback.currentTime)
            return .handled
        }
        .help("双击画面或按空格播放/暂停 · ←/→ 快退快进 5 秒")
    }

    private var controlBlock: some View {
        VStack(alignment: .leading, spacing: 5) {
            WatchControlBar(playback: playback,
                            scrubbing: $scrubbing,
                            onSeek: { t in
                                playback.seek(to: t)
                                session.reportSeek(t)
                            },
                            onRate: { r in
                                session.setSpeed(r.rawValue, at: playback.currentTime)
                            })

            HStack(spacing: 6) {
                Text(syncHint)
                    .font(Typography.micro)
                    .foregroundStyle(.tertiary)
                    .lineLimit(1)
                Spacer(minLength: 0)
                if playback.supportsQuality {
                    Text("画质只影响本机")
                        .font(Typography.micro)
                        .foregroundStyle(.tertiary)
                }
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .background(RoundedRectangle(cornerRadius: Metric.rCard, style: .continuous)
            .fill(Color.primary.opacity(0.035)))
        .overlay(
            RoundedRectangle(cornerRadius: Metric.rCard, style: .continuous)
                .strokeBorder(Palette.cardStroke, lineWidth: 1)
        )
    }

    private var syncHint: String {
        if session.lastEventFrom.isEmpty {
            return "播放、暂停、拖进度、倍速都会同步给房间里所有人"
        }
        return "最近操作：\(session.lastEventFrom) · 播放/暂停/进度/倍速会同步给所有人"
    }

    private var sourceRow: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("视频地址").font(Typography.section).foregroundStyle(.secondary)
            HStack(spacing: 6) {
                TextField("https://…/movie.mp4 或 .m3u8", text: $urlDraft)
                    .textFieldStyle(.roundedBorder)
                    .font(Typography.body)
                    .onSubmit(switchVideo)
                Button("切过去", action: switchVideo)
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                    .disabled(urlDraft.trimmingCharacters(in: .whitespaces).isEmpty)
            }
            Text("地址要每个设备都能访问：局域网 NAS、公网直链或支持直链的网盘。m3u8 还能切画质。")
                .font(Typography.micro)
                .foregroundStyle(.tertiary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .card(padding: 12)
    }

    private var chatCard: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("房间消息").font(Typography.section).foregroundStyle(.secondary)
            ScrollView {
                VStack(alignment: .leading, spacing: 4) {
                    if session.chat.isEmpty {
                        Text("还没有消息").font(Typography.micro).foregroundStyle(.tertiary)
                    }
                    ForEach(session.chat) { line in
                        HStack(alignment: .firstTextBaseline, spacing: 4) {
                            Text(line.from ?? "?").font(.system(size: 10, weight: .medium))
                                .foregroundStyle(.secondary)
                            Text(line.text ?? "").font(.system(size: 10.5))
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .scrollIndicators(.hidden)
            .frame(height: 74)
            HStack(spacing: 6) {
                TextField("说一句…", text: $chatDraft)
                    .textFieldStyle(.roundedBorder)
                    .font(Typography.caption)
                    .onSubmit(sendChat)
                Button(action: sendChat) {
                    Image(systemName: "arrow.up.circle.fill").font(.system(size: 15))
                        .foregroundStyle(Palette.accent)
                }
                .buttonStyle(.plain)
            }
        }
        .frame(width: 280, alignment: .leading)
        .card(padding: 12)
    }

    // MARK: 动作

    private func togglePlayback() {
        guard session.connected else { return }
        let next = playback.toggle()
        session.report(playing: next, time: playback.currentTime)
    }

    private func switchVideo() {
        let url = urlDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !url.isEmpty else { return }
        session.setVideo(url, title: URL(string: url)?.lastPathComponent ?? "")
    }

    private func sendChat() {
        session.sendChat(chatDraft)
        chatDraft = ""
    }
}
