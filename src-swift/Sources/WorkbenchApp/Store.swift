import Foundation
import SwiftUI
import AppKit

/// 全局可观察状态：设备、peer、会话、消息、工具数据。
@MainActor
final class Store: ObservableObject {
    @Published var device = DeviceInfo()
    @Published var peers: [Peer] = []
    @Published var conversations: [Conversation] = []
    @Published var messagesByConv: [String: [ChatMessage]] = [:]
    @Published var unread: [String: Int] = [:]
    @Published var backendReady = false
    @Published var wsConnected = false
    @Published var statusText = "正在启动本地服务…"

    /// 群名可改（本地生效）。存 UserDefaults，重启保留。
    @Published var groupName: String =
        UserDefaults.standard.string(forKey: "group.name") ?? "局域网群"

    /// 当前天气（会话列表与聊天区左上角的天气胶囊用），冷启动先从缓存放值。
    @Published var weatherNow: WeatherNow?
    /// 局域网访问令牌（后端生成，落在 SQLite settings）。只在「设置 → 本机身份」展示，
    /// 供其他设备用 curl / 调试时带上；本机 App 走回环不需要它。
    @Published var lanToken: String = ""

    /// 兼容旧调用：把天气压成「城市 12°」一行文本。
    var weatherHint: String {
        guard let w = weatherNow else { return "" }
        return "\(w.place) \(w.tempText)"
    }

    /// 首页副标题：本次启动固定的一句古诗词。
    let poem: String = Poetry.line

    /// 聊天内发送附件时的进度文案（空表示空闲）。
    @Published var sendingAttachment: String = ""

    /// 应用内消息浮条（App 在前台、但不是当前会话时提示）。
    @Published var toast: ToastItem?

    /// 内置查看器请求（图片/文本），非空即弹窗。
    @Published var viewer: ViewerRequest?

    /// 订阅作品阅读器：非空即在主窗口内浮起阅读器（不用 sheet，尺寸自己控，控件不会被裁）。
    @Published var feedReader: FeedItem?

    /// 通讯录里的 AI 助手列表（每个都是一条独立会话）。
    @Published var aiProfiles: [AIProfile] = AIProfile.loadAll()
    /// 正在流式回复的 AI 会话 id（按会话区分，多个 AI 互不干扰）。
    @Published var aiStreamingConvs: Set<String> = []
    /// AI 会话的事件日志：日志是唯一事实源，`messagesByConv` 只是它的投影缓存。
    var aiLogs: [String: AISessionLog] = [:]
    /// 正在流式输出、还没落日志的临时气泡（会话 id → 消息）。结束后并入日志。
    var aiDrafts: [String: ChatMessage] = [:]
    /// 正在编辑的 AI（非 nil 时在通讯录右栏展示配置面板）。
    /// 「新建」场景这是一份**草稿**：没点保存绝不写入 aiProfiles / 通讯录。
    @Published var aiEditing: AIProfile?
    /// 当前的 aiEditing 是否是未入库的新 AI（决定保存行为与「取消」语义）。
    @Published var aiEditingIsNew = false

    // MARK: - 执行助手（v0.6.16）

    /// 当前等着用户拍板的操作。非 nil 时弹确认面板。
    @Published var pendingApproval: AgentApproval?
    /// 每个会话的计划清单（todo_write 维护）。
    @Published var agentTodos: [String: [AgentTodo]] = [:]
    /// 每个会话正在跑的循环；用户点「停」时取消。
    var agentLoops: [String: HarnessTurn] = [:]
    /// 每个会话学会的权限规则（内存态，重启失效）。
    var agentPolicies: [String: AgentPolicy] = [:]
    /// 确认请求的挂起点。
    let approvalHub = AgentApprovalHub()

    /// 其他界面想让主窗口切到某个标签页（例如天气胶囊「去设置」）。
    @Published var requestedTab: RailTab?

    let clientId: String
    private let api: APIClient
    private let backend = BackendService()
    private var ws: WebSocketClient?

    init() {
        let saved = UserDefaults.standard.string(forKey: "wb-client-id")
        let cid = saved ?? ("mac-" + UUID().uuidString.prefix(8))
        UserDefaults.standard.set(cid, forKey: "wb-client-id")
        self.clientId = cid
        self.api = APIClient()
        // 备份模块要读聊天内存数据，把实例弱引用挂过去（备份里其他数据都走静态单例）。
        BackupCenter.shared.store = self
    }

    // MARK: - 启动

    func bootstrap() {
        NotifyService.shared.prepare()
        loadCachedWeatherHint()
        // 验收钩子：只在这里注入，才写进界面真正用的那个 Store。
        if LaunchConfig.flag("agent-demo") {
            AgentDemo.install(into: self)
        }
        loadAITranscripts()
        // 备份恢复写入 AI transcript 后，把会话内存快照重新载入一遍。
        NotificationCenter.default.addObserver(forName: .aiTranscriptRestored,
                                               object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.loadAITranscripts() }
        }

        backend.start { [weak self] info in
            guard let self = self else { return }
            Task { @MainActor in
                self.device = info
                self.backendReady = true
                let port = info.port
                self.apiBaseChanged(port)
                await self.refreshPeers()
                await self.refreshConversations()
                await self.loadLanToken()
                let group = self.conversations.first(where: { $0.isGroup })
                self.selectedConversation = group?.id ?? "group:lan"
                await self.loadMessages(self.selectedConversation)
                self.connectWS()
                self.startPeerTimer()
                self.startWeatherTimer()
                self.statusText = ""
                if LaunchConfig.flag("agent-demo") {
                    self.selectedConversation = "ai:" + AgentDemo.profileId
                    self.rebuildAIMessages(self.selectedConversation)
                }
                // 开发/验收钩子：延迟发一条消息，用来验证加密与附件链路。
                if let probe = LaunchConfig.value("sentest") {
                    Task { @MainActor in
                        try? await Task.sleep(nanoseconds: 3_000_000_000)
                        await self.sendMessage(probe, in: "group:lan")
                        NSLog("WORKBENCH_SENTEST_DONE")
                    }
                }
            }
        }
    }

    /// 读局域网令牌：只读下发，写请求会被后端白名单拒绝。
    func loadLanToken() async {
        struct TokenOnly: Decodable { let lan_token: String? }
        if let r: TokenOnly = try? await apiCall("/api/settings") {
            lanToken = r.lan_token ?? ""
        }
    }

    private func apiBaseChanged(_ port: Int) {
        // APIClient.base 固定 8787，与端口一致，无需重建。
        _ = port
    }

    @Published var selectedConversation: String = "group:lan"

    // MARK: - 设备 / peer

    func refreshPeers() async {
        guard let data = try? await api.call("/api/peers") as PeersData else { return }
        peers = data.peers
        device.deviceId = data.selfDeviceId
        if let selfPeer = data.peers.first(where: { $0.isSelf }) {
            device.name = selfPeer.name
            device.lanIP = selfPeer.ip
            device.port = selfPeer.port
        }
        let n = data.peers.filter { !$0.isSelf }.count
        if statusText.isEmpty {
            statusText = n > 0 ? "局域网已连接 · \(n) 台设备" : ""
        }
    }

    func peerName(_ deviceId: String) -> String {
        peers.first { $0.deviceId == deviceId }?.name ?? String(deviceId.prefix(8))
    }

    func isPeerOnline(_ deviceId: String) -> Bool {
        guard let p = peers.first(where: { $0.deviceId == deviceId }) else { return false }
        return !p.isSelf
    }

    var otherPeers: [Peer] { peers.filter { !$0.isSelf } }

    private func startPeerTimer() {
        Task { @MainActor in
            while true {
                try? await Task.sleep(nanoseconds: 20_000_000_000) // 20s
                await refreshPeers()
            }
        }
    }

    // MARK: - 群名

    func renameGroup(_ name: String) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let next = trimmed.isEmpty ? "局域网群" : trimmed
        groupName = next
        UserDefaults.standard.set(next, forKey: "group.name")
    }

    /// 会话显示名（群聊走本地可改的群名）。
    func title(of conv: Conversation) -> String {
        conv.isGroup ? groupName : conv.title
    }

    // MARK: - 天气（会话列表 / 聊天区左上角）

    private static let weatherCacheKey = "weather-now-v1"

    /// 冷启动立即用缓存填上，避免头部先空一下。
    private func loadCachedWeatherHint() {
        if let hit = DiskCache.shared.load(Self.weatherCacheKey, as: WeatherNow.self) {
            weatherNow = hit.value
        }
    }

    func refreshWeatherNow() async {
        guard let data: WeatherData = try? await api.call("/api/weather"),
              let cur = data.payload?.current,
              let temp = cur.temperature2m else { return }
        let full = data.place ?? "本地"
        let now = WeatherNow(temp: temp,
                             place: Self.shortPlace(full),
                             placeFull: full,
                             humidity: cur.relativeHumidity2m,
                             wind: cur.windSpeed10m,
                             stale: data.stale,
                             at: Date())
        if weatherNow != now {
            weatherNow = now
        }
        DiskCache.shared.save(Self.weatherCacheKey, now)
    }

    /// 「江西省 · 上饶市 · 婺源县」→「婺源县」；只有省市时取市。
    static func shortPlace(_ full: String) -> String {
        let parts = full.components(separatedBy: " · ").map { $0.trimmingCharacters(in: .whitespaces) }
        return parts.last(where: { !$0.isEmpty }) ?? full
    }

    private func startWeatherTimer() {
        Task { @MainActor in
            await refreshWeatherNow()
            while true {
                try? await Task.sleep(nanoseconds: 600_000_000_000) // 10min
                await refreshWeatherNow()
            }
        }
    }

    // MARK: - 会话 / 消息

    func refreshConversations() async {
        guard let data = try? await api.call("/api/conversations") as ConversationsData else { return }
        conversations = data.conversations
    }

    /// 拉取某个会话的消息。
    ///
    /// 存储策略（与服务端 `messages(conversation_id, seq)` 联合索引配套）：
    /// - **增量拉取**：已加载过就只问 `after_seq = 本地最大 seq`，不再每次整段 300 条重传；
    /// - **按 id 去重**：转发/重连可能重复投递，同 id 只保留一条；
    /// - **内存有界**：每个会话最多留最近 400 条，会话数超过 12 个时淘汰最久没动的，
    ///   避免长时间挂着把几百 MB 的聊天记录全堆在内存里。
    func loadMessages(_ convId: String) async {
        let existing = messagesByConv[convId] ?? []
        let after = existing.last?.seq ?? 0
        let esc = convId.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? convId
        guard let data = try? await api.call(
            "/api/messages?conversation_id=\(esc)&after_seq=\(after)&limit=200"
        ) as MessagesData else { return }

        var merged = existing
        if !data.messages.isEmpty {
            var index = Dictionary(uniqueKeysWithValues: merged.map { ($0.id, $0) })
            for m in data.messages { index[m.id] = m }
            merged = index.values.sorted { $0.seq < $1.seq }
        }
        if merged.count > 400 { merged.removeFirst(merged.count - 400) }
        messagesByConv[convId] = merged
        trimMessageCache(keeping: convId)
    }

    /// 会话内存缓存淘汰：只留最近活跃的 12 个会话。
    private func trimMessageCache(keeping convId: String) {
        guard messagesByConv.count > 12 else { return }
        let victims = messagesByConv
            .filter { $0.key != convId }
            .map { ($0.key, $0.value.last?.createdAt ?? "") }
            .sorted { $0.1 < $1.1 }
            .prefix(messagesByConv.count - 12)
        for (key, _) in victims { messagesByConv[key] = nil }
    }

    func messages(for convId: String) -> [ChatMessage] {
        messagesByConv[convId] ?? []
    }

    // MARK: - 加密口令

    /// 加密开关。
    var encryptionEnabled: Bool {
        UserDefaults.standard.bool(forKey: "chat.encrypt")
    }

    /// 当前口令；未开启或口令为空时返回 nil。
    var passphrase: String? {
        guard encryptionEnabled else { return nil }
        let p = UserDefaults.standard.string(forKey: "chat.pass") ?? ""
        return p.isEmpty ? nil : p
    }

    /// 把原始 body 渲染成可读内容。
    func render(_ raw: String) -> MessageCodec.Rendered {
        MessageCodec.render(raw, passphrase: passphrase)
    }

    /// 会话列表摘要（自动解密）。
    func preview(of conv: Conversation) -> String {
        MessageCodec.preview(conv.lastBody, passphrase: passphrase)
    }

    // MARK: - 发送

    func sendMessage(_ body: String, in convId: String) async {
        let trimmed = body.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        await dispatch(MessageCodec.encode(.text(trimmed)), in: convId)
    }

    /// 发送图片：先在后台压成 JPEG，再走普通消息通道。
    func sendImage(url: URL, in convId: String) async {
        sendingAttachment = "正在压缩图片…"
        let data = await Task.detached(priority: .userInitiated) {
            Attachments.compressImage(url: url)
        }.value
        guard let data = data else {
            sendingAttachment = ""
            Attachments.presentError("无法读取图片", "这个文件不是支持的图片格式。")
            return
        }
        sendingAttachment = "正在发送图片…"
        await dispatch(MessageCodec.encode(.image(data)), in: convId)
        sendingAttachment = ""
    }

    /// 发送文件（≤10 MB）。更大的文件引导去「工具 → 文件快传」。
    func sendFile(url: URL, in convId: String) async {
        sendingAttachment = "正在读取文件…"
        do {
            let data = try await Task.detached(priority: .userInitiated) {
                try Attachments.readInlineFile(url)
            }.value
            sendingAttachment = "正在发送 \(url.lastPathComponent)…"
            await dispatch(MessageCodec.encode(.file(name: url.lastPathComponent, data: data)), in: convId)
        } catch {
            Attachments.presentError("发送失败", error.localizedDescription)
        }
        sendingAttachment = ""
    }

    /// 统一投递：加密（可选）→ 乐观上屏 → POST → 刷新会话列表。
    private func dispatch(_ payload: String, in convId: String) async {
        // 加密在后台线程做，几 MB 的附件也不卡界面。
        var body = payload
        if let pass = passphrase {
            let sealedBody = await Task.detached(priority: .userInitiated) {
                MessageCodec.seal(payload, passphrase: pass)
            }.value
            if let sealedBody = sealedBody {
                body = sealedBody
            }
        }

        let isGroup = convId == "group:lan"
        let toDevice = isGroup ? nil : String(convId.dropFirst(2)) // "d:<id>"
        let msg = ChatMessage(
            id: "m-" + UUID().uuidString,
            clientId: clientId,
            sender: "我",
            body: body,
            createdAt: ISO8601DateFormatter().string(from: Date()),
            conversationId: convId,
            toDevice: toDevice,
            fromDevice: device.deviceId
        )
        // 乐观插入。
        messagesByConv[convId, default: []].append(msg)

        let req = MessageSendReq(
            id: msg.id, clientId: clientId, sender: "我", body: body,
            createdAt: msg.createdAt, conversationId: convId,
            toDevice: toDevice, fromDevice: device.deviceId
        )
        do {
            let _: MessagePostData = try await api.call("/api/messages", method: "POST", json: req)
            await refreshConversations()
        } catch {
            // 失败时移除乐观消息，并提示用户（附件发送失败不能静默）。
            messagesByConv[convId]?.removeAll { $0.id == msg.id }
            Attachments.presentError("消息发送失败", error.localizedDescription)
        }
    }

    // MARK: 会话置顶 / 删除

    /// 置顶的会话 id（本机偏好，UserDefaults 持久化；AI 会话同样可置顶）。
    @Published var pinnedConvs: Set<String> = Set(UserDefaults.standard.stringArray(forKey: "chat.pinnedConvs") ?? [])

    func isPinned(_ convId: String) -> Bool { pinnedConvs.contains(convId) }

    func togglePinned(_ convId: String) {
        if pinnedConvs.contains(convId) {
            pinnedConvs.remove(convId)
        } else {
            pinnedConvs.insert(convId)
        }
        UserDefaults.standard.set(Array(pinnedConvs), forKey: "chat.pinnedConvs")
    }

    /// 删除会话（右键菜单，二次确认后调用）：
    /// 清本机消息缓存 / 未读 / 会话条目；AI 会话顺带清掉它的本地记录文件。
    /// 群聊/私聊的会话条目来自后端，这里做展示层移除，设备再广播时会自然回来。
    func deleteConversation(_ convId: String) {
        messagesByConv[convId] = nil
        unread[convId] = nil
        pinnedConvs.remove(convId)
        UserDefaults.standard.set(Array(pinnedConvs), forKey: "chat.pinnedConvs")
        conversations.removeAll { $0.id == convId }
        if let p = aiProfile(convId: convId) {
            UserDefaults.standard.removeObject(forKey: p.transcriptKey)
            // 日志是事实源：只删快照不删日志，下次打开历史会复活。
            AISessionLog.delete(profileId: p.id)
            aiLogs[convId] = nil
            aiDrafts[convId] = nil
        }
        if selectedConversation == convId {
            selectedConversation = "group:lan"
        }
    }

    func openConversation(_ convId: String) {
        selectedConversation = convId
        unread[convId] = 0
        toast = nil
        updateBadge()
        // AI 会话是本地会话（不走后端），transcript 在启动时已载入，不需要也不允许拉取。
        if convId.hasPrefix("ai:") {
            if messagesByConv[convId] == nil { messagesByConv[convId] = [] }
            return
        }
        // 打开就增量拉一次最新（after_seq 增量，代价极小）：
        // 以前只在没有任何缓存时才拉，WS 漏掉的消息会一直躺在服务端，
        // 看起来就是「设备聊天不同步最新记录」。
        Task { @MainActor in await loadMessages(convId) }
    }

    // MARK: - WebSocket

    private func connectWS() {
        ws = WebSocketClient(port: device.port, clientId: clientId)
        ws?.onFrame = { [weak self] frame in
            guard let self = self else { return }
            Task { @MainActor in
                switch frame {
                case .message(let m):
                    self.onRemoteMessage(m)
                case .peerOnline, .peerOffline, .peersSnapshot:
                    await self.refreshPeers()
                    await self.refreshConversations()
                case .todoChanged:
                    // 待办在别的设备改过，通知当前页面重新拉取。
                    NotificationCenter.default.post(name: .todoChangedRemote, object: nil)
                case .fileReceived:
                    NotificationCenter.default.post(name: .fileReceivedRemote, object: nil)
                case .backupProgress:
                    break
                case .hello, .error, .other:
                    break
                }
            }
        }
        let maxSeq = messagesByConv.values.flatMap { $0 }.map(\.seq).max() ?? 0
        ws?.connect(afterSeq: maxSeq)
        wsConnected = true
    }

    private func onRemoteMessage(_ m: ChatMessage) {
        let conv = m.conversationId
        var list = messagesByConv[conv] ?? []
        if list.contains(where: { $0.id == m.id }) { return }
        // 近似去重乐观消息（body + from_device 相同）。
        list.removeAll { $0.seq < 0 && $0.body == m.body && $0.fromDevice == m.fromDevice }
        list.append(m)
        messagesByConv[conv] = list

        let activeHere = conv == selectedConversation && NSApp.isActive
        if !activeHere {
            unread[conv] = (unread[conv] ?? 0) + 1
            updateBadge()
            if NSApp.isActive {
                showToast(for: m, in: conv)
            } else {
                postNotification(for: m, in: conv)
            }
        }
        Task { @MainActor in await refreshConversations() }
    }

    /// 收到消息时弹系统通知（内容和聊天里看到的一致，含解密后的摘要）。
    private func postNotification(for m: ChatMessage, in conv: String) {
        let title: String
        if conv == "group:lan" {
            title = "\(groupName) · \(m.sender)"
        } else {
            title = m.sender.isEmpty ? peerName(String(conv.dropFirst(2))) : m.sender
        }
        let body = MessageCodec.preview(m.body, passphrase: passphrase)
        NotifyService.shared.notify(title: title, body: body, conversationId: conv)
    }

    // MARK: - 应用内浮条与 Dock 角标

    private func showToast(for m: ChatMessage, in conv: String) {
        let title = conv == "group:lan" ? "\(groupName) · \(m.sender)" : m.sender
        let body = MessageCodec.preview(m.body, passphrase: passphrase)
        let item = ToastItem(title: title, body: body, conversationId: conv)
        NSLog("WORKBENCH_TOAST shown conv=\(conv) active=\(NSApp.isActive)")
        toast = item
        // 4.5 秒后自动消失；期间又来了新消息就顺延。
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 4_500_000_000)
            if toast?.id == item.id { toast = nil }
        }
    }

    /// Dock 角标显示未读总数。
    func updateBadge() {
        let total = unread.values.reduce(0, +)
        NSApp.dockTile.badgeLabel = total > 0 ? "\(total)" : nil
    }

    func stop() {
        ws?.close()
        backend.stop()
    }

    /// 确保内嵌服务在跑（「一起看 → 开启服务」）。
    /// - Parameter force: 为 true 时即使认为已就绪也重新确认一次 ——
    ///   服务进程可能已经意外退出，而 `backendReady` 还停在 true。
    func ensureBackend(force: Bool = false, _ done: @escaping (Bool) -> Void) {
        if backendReady && !force {
            done(true)
            return
        }
        backend.ensure { [weak self] ok in
            if ok { self?.backendReady = true }
            done(ok)
        }
    }

    // MARK: - API 透传（供工具页调用）

    /// 用内置阅读器打开文本。
    func openText(_ url: URL) {
        viewer = .text(url: url)
    }

    /// 用内置看图器打开图片（可带同目录的一组）。
    func openImage(urls: [URL], start: Int = 0) {
        guard !urls.isEmpty else { return }
        viewer = .image(urls: urls, start: min(max(start, 0), urls.count - 1))
    }

    /// 按文件类型分流：图片走看图器、文本走阅读器、其余交给系统默认应用。
    /// 聊天气泡和文件快传收件箱共用这一处，保证「点文件就是在应用内打开」。
    func openFile(_ url: URL) {
        if FileRead.isImage(url) {
            let siblings = FileRead.images(in: url.deletingLastPathComponent())
            let urls = siblings.isEmpty ? [url] : siblings
            openImage(urls: urls, start: urls.firstIndex(of: url) ?? 0)
        } else if FileRead.isText(url) || !url.lastPathComponent.contains(".") {
            openText(url)
        } else {
            SafeOpen.open(url)
        }
    }

    /// 聊天里收到的附件只有内存数据，先落盘到临时目录再交给阅读器。
    func openAttachment(name: String, data: Data) {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("workbench-open", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let url = dir.appendingPathComponent(name.isEmpty ? "附件" : name)
        try? data.write(to: url)
        openFile(url)
    }

    func apiCall<T: Decodable>(_ path: String, method: String = "GET", json: Encodable? = nil) async throws -> T {
        try await api.call(path, method: method, json: json)
    }

    func upload(fileURL: URL, progress: @escaping (Double, String) -> Void) async throws {
        try await api.upload(fileURL: fileURL, progress: progress)
    }

    func downloadTemp(fileId: String, filename: String) async throws -> URL {
        try await api.downloadToTemp(fileId: fileId, filename: filename)
    }

    /// 删除收件箱文件（磁盘 + 数据库一起删）。
    func deleteFile(id: String) async throws {
        let _: EmptyData = try await api.call("/api/files/\(id)", method: "DELETE")
    }
}


// MARK: - 应用内浮条

/// App 在前台但不在该会话时，从右上角滑入的提示条。
struct ToastItem: Identifiable, Equatable {
    let id = UUID()
    let title: String
    let body: String
    let conversationId: String
}
