import SwiftUI
import Foundation

// MARK: - AI 助手配置

/// 通讯录里的一条 AI。每个 AI 有独立的名字、接入参数、人设和会话记录，
/// 可以同时接 DeepSeek、OpenAI、Moonshot、本地 vLLM……互不干扰。
/// 全部存 UserDefaults（本机明文，与登录会话同一安全边界）。
struct AIProfile: Codable, Identifiable, Equatable {
    var id: String = UUID().uuidString
    var name: String = "AI 助手"
    var baseURL: String = "https://api.deepseek.com"
    var apiKey: String = ""
    var model: String = "deepseek-flash"
    var systemPrompt: String = "你是一个运行在 macOS 个人工作台里的 AI 助手，用简体中文简洁、直接地回答。"
    /// 绘图模型（OpenAI 兼容 /v1/images/generations）。nil/空 = 不启用绘图工具。
    /// 可选字段：老版本存档没有这个键，解码为 nil，不影响存量配置。
    var imageModel: String?
    var createdAt: String = ISO8601DateFormatter().string(from: Date())

    // MARK: 执行助手（v0.6.16）
    //
    // 四个字段全部是 **Optional**：老存档没有这些键，非可选会让整份配置解码失败、
    // 通讯录直接消失。所以存 Optional，对外暴露带默认值的计算属性。

    /// 是否把这个 AI 当成「能改代码的执行助手」。关掉就是原来的纯聊天。
    var agent: Bool?
    /// 项目根目录（绝对路径）。
    var projectRoot: String?
    /// 确认强度：suggest / autoEdit / fullAuto。
    var approval: String?
    /// 上下文预算（token），用于触发压缩。默认 32000。
    var contextTokens: Int?

    var agentEnabled: Bool {
        get { agent ?? false }
        set { agent = newValue }
    }

    var projectRootPath: String {
        get { projectRoot ?? "" }
        set { projectRoot = newValue }
    }

    var approvalMode: AgentApprovalMode {
        get { AgentApprovalMode(rawValue: approval ?? "") ?? .autoEdit }
        set { approval = newValue.rawValue }
    }

    var agentContextTokens: Int {
        get { contextTokens ?? 32_000 }
        set { contextTokens = newValue }
    }

    /// 通讯录列表的持久化键。
    static let storeKey = "ai.profiles"
    /// 老版本只支持一个 AI，配置存在这里；首次启动会迁移成一条 AIProfile。
    static let legacyKey = "ai.config"

    /// 这个 AI 的会话 id（聊天列表、消息索引都用它）。
    var convId: String { "ai:" + id }

    /// 绘图是否可用：填了绘图模型即视为启用。
    var drawingReady: Bool {
        !(imageModel ?? "").trimmingCharacters(in: .whitespaces).isEmpty
    }

    /// 规整后的绘图模型名。
    var drawModel: String {
        (imageModel ?? "").trimmingCharacters(in: .whitespaces)
    }

    var ready: Bool {
        !apiKey.trimmingCharacters(in: .whitespaces).isEmpty
            && !baseURL.trimmingCharacters(in: .whitespaces).isEmpty
            && !model.trimmingCharacters(in: .whitespaces).isEmpty
    }

    /// 会话记录单独存一份，按 AI 隔离。
    var transcriptKey: String { "ai.transcript." + id }

    /// 通讯录/列表上的副标题：接好了显示模型名，没接好直说差什么。
    var statusText: String {
        if ready { return model }
        if apiKey.trimmingCharacters(in: .whitespaces).isEmpty { return "未填 API Key" }
        return "未配置完整"
    }

    var initial: String {
        let trimmed = name.trimmingCharacters(in: .whitespaces)
        guard let first = trimmed.first else { return "AI" }
        return String(first)
    }

    // MARK: 持久化

    static func loadAll() -> [AIProfile] {
        if let raw = UserDefaults.standard.string(forKey: storeKey),
           let data = raw.data(using: .utf8),
           let list = try? JSONDecoder().decode([AIProfile].self, from: data),
           !list.isEmpty {
            return list
        }
        return migrateLegacy()
    }

    static func saveAll(_ list: [AIProfile]) {
        guard let data = try? JSONEncoder().encode(list),
              let raw = String(data: data, encoding: .utf8) else { return }
        UserDefaults.standard.set(raw, forKey: storeKey)
    }

    /// 旧版单条 `ai.config` → 一个名为「AI 助手」的 AI；迁移后删掉旧键，避免重复导入。
    private static func migrateLegacy() -> [AIProfile] {
        guard let raw = UserDefaults.standard.string(forKey: legacyKey),
              let data = raw.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return []
        }
        var p = AIProfile()
        p.name = "AI 助手"
        if let v = obj["baseURL"] as? String, !v.isEmpty { p.baseURL = v }
        if let v = obj["apiKey"] as? String { p.apiKey = v }
        if let v = obj["model"] as? String, !v.isEmpty { p.model = v }
        if let v = obj["systemPrompt"] as? String, !v.isEmpty { p.systemPrompt = v }
        // 老的会话记录也搬过来。
        if let t = UserDefaults.standard.data(forKey: "ai.transcript"), !t.isEmpty {
            UserDefaults.standard.set(t, forKey: p.transcriptKey)
        }
        UserDefaults.standard.removeObject(forKey: legacyKey)
        UserDefaults.standard.removeObject(forKey: "ai.transcript")
        let list = [p]
        saveAll(list)
        return list
    }
}

enum AIChatError: LocalizedError {
    case badURL
    case notConfigured
    case http(Int, String)

    var errorDescription: String? {
        switch self {
        case .badURL: return "API 地址不合法，检查是否写成了 https://开头"
        case .notConfigured: return "还没有配置 AI 服务"
        case .http(let code, let body): return "服务返回 HTTP \(code)：\(body.prefix(220))"
        }
    }
}

// MARK: - 对话客户端（兼容层）

/// 这里只保留入口签名，真正的传输实现搬到了 `LLMProvider`（能力缝）。
/// Store 与配置面板继续调这几个方法，将来换 Provider 不需要动它们。
enum AIChatAPI {
    struct WireMessage {
        let role: String
        let content: String
    }

    static func normalizeBase(_ raw: String) -> String? { AIWire.normalizeBase(raw) }

    /// 流式对话：吐增量文本，服务断流 / 出错时抛错（已收到的增量由上层保留）。
    static func stream(profile: AIProfile,
                       messages: [WireMessage],
                       maxTokens: Int = 1024) async throws -> AsyncThrowingStream<String, Error> {
        guard AIWire.normalizeBase(profile.baseURL) != nil else { throw AIChatError.badURL }
        // 约定：system 单独传给 Provider，其余按 user/assistant 原样透传。
        let system = messages.first { $0.role == "system" }?.content ?? profile.systemPrompt
        let dialog = messages
            .filter { $0.role != "system" }
            .map { LLMMessage(role: LLMMessage.Role(rawValue: $0.role) ?? .user, content: $0.content) }
        let request = LLMRequest(model: profile.model.trimmingCharacters(in: .whitespaces),
                                 system: system,
                                 messages: dialog,
                                 maxTokens: maxTokens)
        let inner = LLMRegistry.provider(for: profile).stream(profile: profile, request: request)
        // 兼容层：老的调用方只认文本增量，这里把工具事件滤掉。
        return AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    for try await event in inner {
                        if case .text(let t) = event { continuation.yield(t) }
                    }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    /// 连接测试：GET /models，不消耗对话 tokens。
    static func test(profile: AIProfile) async throws -> String {
        try await LLMRegistry.provider(for: profile).probe(profile: profile)
    }
}

// MARK: - AI 绘图（OpenAI 兼容 images API）

enum AIImageError: LocalizedError {
    case notEnabled, badURL, emptyResponse, http(Int, String)

    var errorDescription: String? {
        switch self {
        case .notEnabled: return "这个 AI 还没启用绘图：在 AI 设置里填上「绘图模型」"
        case .badURL: return "API 地址不合法"
        case .emptyResponse: return "服务没有返回图片"
        case .http(let code, let body): return "绘图服务返回 HTTP \(code)：\(body.prefix(200))"
        }
    }
}

enum AIImageAPI {
    /// 生成一张图：POST {base}/v1/images/generations。
    /// 兼容两种返回：`data[0].url`（在线下载）与 `data[0].b64_json`（直接解码）。
    static func generate(profile: AIProfile, prompt: String, size: String = "1024x1024") async throws -> Data {
        guard profile.drawingReady else { throw AIImageError.notEnabled }
        guard let base = AIChatAPI.normalizeBase(profile.baseURL),
              let url = URL(string: base + "/images/generations") else {
            throw AIImageError.badURL
        }
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.timeoutInterval = 300   // 绘图比对话慢，放宽超时
        req.setValue("Bearer \(profile.apiKey.trimmingCharacters(in: .whitespaces))", forHTTPHeaderField: "Authorization")
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        let body: [String: Any] = [
            "model": profile.drawModel,
            "prompt": prompt,
            "n": 1,
            "size": size
        ]
        req.httpBody = try JSONSerialization.data(withJSONObject: body)

        let (data, response) = try await URLSession.shared.data(for: req)
        if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            throw AIImageError.http(http.statusCode, String(decoding: data.prefix(220), as: UTF8.self))
        }
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let list = obj["data"] as? [[String: Any]],
              let first = list.first else {
            throw AIImageError.emptyResponse
        }
        if let b64 = first["b64_json"] as? String, let img = Data(base64Encoded: b64), !img.isEmpty {
            return img
        }
        if let remote = first["url"] as? String, let u = URL(string: remote) {
            let (img, resp) = try await URLSession.shared.data(from: u)
            if let http = resp as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
                throw AIImageError.http(http.statusCode, "")
            }
            if !img.isEmpty { return img }
        }
        throw AIImageError.emptyResponse
    }
}

// MARK: - AI 会话（Store 扩展）

/// AI 会话是本地会话：不走局域网后端，记录落在 UserDefaults，按 AI 分开存，重启保留最近 200 条。
extension Store {
    /// 没有名字时的兜底发送者名。
    static let aiSenderFallback = "AI 助手"

    /// 会话里这条消息是否是「我」发的（AI 会话同样适用）。
    func isAIMessageMine(_ m: ChatMessage) -> Bool {
        m.fromDevice == device.deviceId
    }

    func aiProfile(id: String) -> AIProfile? {
        aiProfiles.first { $0.id == id }
    }

    /// 会话 id → AI（`ai:<id>`）。不是 AI 会话就返回 nil。
    func aiProfile(convId: String) -> AIProfile? {
        guard convId.hasPrefix("ai:") else { return nil }
        let id = String(convId.dropFirst(3))
        return aiProfiles.first { $0.id == id }
    }

    /// 通讯录右上角「+」：**只造一份草稿，不写库** —— 用户点「保存」才进通讯录；
    /// 「取消」直接丢弃，通讯录不会出现半成品条目。
    func beginAICreation() {
        var p = AIProfile()
        p.name = "AI 助手 \(aiProfiles.count + 1)"
        p.apiKey = ""
        p.baseURL = aiProfiles.first?.baseURL ?? p.baseURL
        p.model = aiProfiles.first?.model ?? p.model
        aiEditing = p
        aiEditingIsNew = true
    }

    /// 编辑通讯录里已有的某个 AI（右栏面板）。
    func beginAIEdit(_ id: String) {
        guard let p = aiProfile(id: id) else { return }
        aiEditing = p
        aiEditingIsNew = false
    }

    /// 保存编辑（新建 = 首次入库；已有 = 更新）。配置面板调用。
    func commitAIEditing() {
        guard let p = aiEditing else { return }
        if aiEditingIsNew {
            aiProfiles.append(p)
        } else if let idx = aiProfiles.firstIndex(where: { $0.id == p.id }) {
            aiProfiles[idx] = p
        }
        AIProfile.saveAll(aiProfiles)
        messagesByConv[p.convId] = messagesByConv[p.convId] ?? []
        aiEditing = nil
        aiEditingIsNew = false
    }

    /// 关闭配置面板不保存（新建草稿直接丢弃）。
    func cancelAIEditing() {
        aiEditing = nil
        aiEditingIsNew = false
    }

    /// 兼容旧调用（--ai-test 钩子）：立即入库一条新 AI。
    @discardableResult
    func addAIProfile() -> AIProfile {
        var p = AIProfile()
        p.name = "AI 助手 \(aiProfiles.count + 1)"
        p.apiKey = ""
        p.baseURL = aiProfiles.first?.baseURL ?? p.baseURL
        p.model = aiProfiles.first?.model ?? p.model
        aiProfiles.append(p)
        AIProfile.saveAll(aiProfiles)
        messagesByConv[p.convId] = messagesByConv[p.convId] ?? []
        return p
    }

    func updateAIProfile(_ p: AIProfile) {
        guard let idx = aiProfiles.firstIndex(where: { $0.id == p.id }) else { return }
        aiProfiles[idx] = p
        AIProfile.saveAll(aiProfiles)
    }

    func removeAIProfile(id: String) {
        guard let p = aiProfile(id: id) else { return }
        aiProfiles.removeAll { $0.id == id }
        AIProfile.saveAll(aiProfiles)
        messagesByConv[p.convId] = nil
        aiLogs[p.convId] = nil
        aiDrafts[p.convId] = nil
        AISessionLog.delete(profileId: p.id)
        UserDefaults.standard.removeObject(forKey: p.transcriptKey)
        if selectedConversation == p.convId { selectedConversation = "group:lan" }
    }

    // MARK: - 事件日志（唯一事实源）

    /// 取（或建）某个 AI 会话的日志。AI 被删掉后残留的会话也能落到一条孤立日志里，
    /// 不会因为「找不到档案」就把用户的话吞掉。
    func ensureAILog(_ convId: String) -> AISessionLog {
        if let log = aiLogs[convId] { return log }
        let pid = aiProfile(convId: convId)?.id
            ?? ("orphan-" + convId.replacingOccurrences(of: ":", with: "-"))
        let log = AISessionLog(profileId: pid)
        aiLogs[convId] = log
        return log
    }

    /// 日志 → 气泡列表（外加正在流式的那条临时气泡）。
    /// UI 只读 `messagesByConv`，而它每次都从日志重新投影，不存在「改了两边不一致」。
    func rebuildAIMessages(_ convId: String) {
        guard let log = aiLogs[convId] else { return }
        var list = log.deriveMessages(convId: convId, clientId: clientId, deviceId: device.deviceId)
        if let draft = aiDrafts[convId] { list.append(draft) }
        messagesByConv[convId] = list
        // 计划也来自日志：重启后状态条的进度才和最后一张计划卡一致。
        if let plan = log.lastPlan() {
            agentTodos[convId] = plan
        }
    }

    /// 启动时：老 transcript 迁成事件，再由日志投影出消息。
    func loadAITranscripts() {
        for p in aiProfiles {
            let log = AISessionLog(profileId: p.id)
            if log.isEmpty,
               let data = UserDefaults.standard.data(forKey: p.transcriptKey),
               let legacy = try? JSONDecoder().decode([ChatMessage].self, from: data),
               !legacy.isEmpty {
                log.migrateLegacy(legacy, convId: p.convId, deviceId: device.deviceId)
            }
            aiLogs[p.convId] = log
            rebuildAIMessages(p.convId)
            if messagesByConv[p.convId] == nil { messagesByConv[p.convId] = [] }
        }
    }

    /// 把投影结果写成 UserDefaults 快照：给旧版读取与坚果云备份用，**不是事实源**。
    func saveAITranscript(_ convId: String) {
        guard let p = aiProfile(convId: convId) else { return }
        aiLogs[convId]?.flush()
        let draftId = aiDrafts[convId]?.id
        let list = (messagesByConv[convId] ?? []).filter { $0.id != draftId }
        guard !list.isEmpty, let data = try? JSONEncoder().encode(Array(list.suffix(200))) else { return }
        UserDefaults.standard.set(data, forKey: p.transcriptKey)
    }

    func isAIStreaming(_ convId: String) -> Bool { aiStreamingConvs.contains(convId) }

    /// 发一句话给某个 AI：落两条事件（用户消息 + 请求头快照）→ 流式请求 → 落最终回复。
    func sendToAI(_ raw: String, in convId: String) async {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }

        // 执行助手模式：同一个入口，换成「能动手」的那条路径，调用点都不用改。
        if let p = aiProfile(convId: convId), p.agentEnabled {
            await runAgentTurn(text, in: convId, profile: p)
            return
        }

        guard let profile = aiProfile(convId: convId) else {
            let log = ensureAILog(convId)
            log.append(.assistantMessage, role: "assistant", sender: Self.aiSenderFallback,
                       text: "这个 AI 已经被删掉了，去「通讯录」右上角「+」重新添加一个。")
            rebuildAIMessages(convId)
            return
        }

        let log = ensureAILog(convId)

        guard profile.ready else {
            log.append(.assistantMessage, role: "assistant", sender: profile.name,
                       text: "还没配置好：单击通讯录里的「\(profile.name)」填上 API 地址、Key 和模型名。")
            rebuildAIMessages(convId)
            saveAITranscript(convId)
            return
        }

        // 1) 用户消息（fromDevice = 本机，气泡在右侧）
        log.append(.userMessage, role: "user", sender: "我", text: text,
                   messageId: "ai-" + UUID().uuidString, meta: ["from": device.deviceId])

        // 2) 请求头快照：模型/地址/人设长度/上限。事后复现「同样的问法为什么答得不一样」靠它。
        let requestId = "req-" + UUID().uuidString.prefix(8)
        let provider = LLMRegistry.provider(for: profile)
        log.append(.requestHeader, role: "system", model: profile.model, requestId: requestId,
                   meta: ["baseURL": profile.baseURL,
                          "provider": provider.id,
                          "systemPromptChars": "\(profile.systemPrompt.count)",
                          "maxTokens": "1024"])

        rebuildAIMessages(convId)
        saveAITranscript(convId)

        // 历史：从日志投影派生（不是从可变数组里捞），最近 20 条。
        let history = log.deriveMessages(convId: convId, clientId: clientId, deviceId: device.deviceId)
            .filter { !$0.body.isEmpty }
            .suffix(20)
        var wire = [AIChatAPI.WireMessage(role: "system", content: profile.systemPrompt)]
        wire.append(contentsOf: history.map { m in
            AIChatAPI.WireMessage(role: isAIMessageMine(m) ? "user" : "assistant", content: m.body)
        })

        aiStreamingConvs.insert(convId)
        defer {
            aiStreamingConvs.remove(convId)
            saveAITranscript(convId)
        }

        let replyId = "ai-" + UUID().uuidString
        let started = Date()
        var acc = ""
        // 流式节流：每个 token 都全量重投影会把主线程刷爆 —— 打字、滚动全都卡死。
        // 攒 120ms 刷一次气泡；流结束后无论如何再刷一次，保证最终内容完整。
        var lastFlush = Date.distantPast
        do {
            let stream = try await AIChatAPI.stream(profile: profile, messages: wire)
            for try await delta in stream {
                acc += delta
                // 流式内容只活在内存里（日志只收最终消息），这样日志不会被几千个碎片撑爆。
                if Date().timeIntervalSince(lastFlush) >= 0.12 {
                    lastFlush = Date()
                    aiDrafts[convId] = makeAIDraft(id: replyId, convId: convId, sender: profile.name, body: acc)
                    rebuildAIMessages(convId)
                }
            }
            let final = acc.isEmpty ? "服务返回了空回复，稍后再试或换个问题。" : acc
            log.append(.assistantMessage, role: "assistant", sender: profile.name, text: final,
                       messageId: replyId, model: profile.model, requestId: requestId,
                       meta: ["elapsed": String(format: "%.1f", Date().timeIntervalSince(started)),
                              "chars": "\(final.count)"])
            aiDrafts[convId] = nil
            rebuildAIMessages(convId)
        } catch {
            aiDrafts[convId] = nil
            log.append(.errorOccurred, role: "assistant", text: error.localizedDescription,
                       model: profile.model, requestId: requestId)
            let body = acc.isEmpty
                ? "⚠️ 请求失败：\n\(error.localizedDescription)"
                : acc + "\n\n（流中断：\(error.localizedDescription)）"
            log.append(.assistantMessage, role: "assistant", sender: profile.name, text: body,
                       messageId: replyId, model: profile.model, requestId: requestId,
                       meta: ["partial": acc.isEmpty ? "false" : "true"])
            rebuildAIMessages(convId)
        }
    }

    private func makeAIDraft(id: String, convId: String, sender: String, body: String) -> ChatMessage {
        ChatMessage(id: id,
                    clientId: clientId,
                    sender: sender,
                    body: body,
                    createdAt: ISO8601DateFormatter().string(from: Date()),
                    conversationId: convId,
                    toDevice: nil,
                    fromDevice: nil)
    }

    /// AI 绘图：请求事件 → 占位 → 生成事件（WBIMG1 编码，气泡直接当图渲染）。
    /// 成功的图同时落盘 `ai-images/`，保留一份可随时打开的原图。
    func generateAIImage(prompt raw: String, in convId: String) async {
        let prompt = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !prompt.isEmpty else { return }
        guard let profile = aiProfile(convId: convId) else { return }
        let log = ensureAILog(convId)
        guard profile.ready else {
            log.append(.assistantMessage, role: "assistant", sender: profile.name,
                       text: "还没配置好 API，先在 AI 设置里填地址、Key 和模型。")
            rebuildAIMessages(convId)
            return
        }

        log.append(.userMessage, role: "user", sender: "我", text: "🎨 绘图：\(prompt)",
                   messageId: "ai-" + UUID().uuidString, meta: ["from": device.deviceId])
        rebuildAIMessages(convId)

        guard profile.drawingReady else {
            log.append(.assistantMessage, role: "assistant", sender: profile.name,
                       text: AIImageError.notEnabled.localizedDescription)
            rebuildAIMessages(convId)
            saveAITranscript(convId)
            return
        }

        let replyId = "ai-draw-" + UUID().uuidString
        aiStreamingConvs.insert(convId)
        aiDrafts[convId] = makeAIDraft(id: replyId, convId: convId, sender: profile.name,
                                       body: "正在用 \(profile.drawModel) 绘制…")
        rebuildAIMessages(convId)
        defer {
            aiStreamingConvs.remove(convId)
            aiDrafts[convId] = nil
            rebuildAIMessages(convId)
            saveAITranscript(convId)
        }

        do {
            let img = try await AIImageAPI.generate(profile: profile, prompt: prompt)
            // 原图落盘（Application Support/cn.workbench.swift/ai-images/）
            let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first?
                .appendingPathComponent("cn.workbench.swift/ai-images", isDirectory: true)
            if let dir {
                try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
                try? img.write(to: dir.appendingPathComponent("\(replyId).png"))
            }
            // WBIMG1 前缀，气泡自动按图片渲染。
            let encoded = MessageCodec.encode(.image(img))
            log.append(.imageGenerated, role: "assistant", sender: profile.name, text: encoded,
                       messageId: replyId, model: profile.drawModel,
                       meta: ["prompt": prompt, "bytes": "\(img.count)"])
            log.append(.assistantMessage, role: "assistant", sender: profile.name,
                       text: "✅ 已生成（\(profile.drawModel) · 原图存在 ai-images 目录）",
                       messageId: replyId + "-note", model: profile.drawModel)
            rebuildAIMessages(convId)
        } catch {
            log.append(.errorOccurred, role: "assistant", text: error.localizedDescription,
                       model: profile.drawModel)
            log.append(.assistantMessage, role: "assistant", sender: profile.name,
                       text: "⚠️ 绘图失败：\(error.localizedDescription)",
                       messageId: replyId, model: profile.drawModel)
            rebuildAIMessages(convId)
        }
    }

    /// 通讯录/AI 列表里这一条的一行摘要：最后一条消息，或者一句引导语。
    func aiPreview(_ p: AIProfile) -> String {
        if let last = messagesByConv[p.convId]?.last, !last.body.isEmpty {
            return MessageCodec.preview(last.body, passphrase: nil)
        }
        return p.ready ? "点两下开始对话 · \(p.model)" : "还没配置 · 单击填写 API Key"
    }
}

// MARK: - AI 头像与配置面板

extension Notification.Name {
    /// 验收钩子 `--ai-test=<问题>`：由 AppDelegate 发出，ContentView 里消费。
    static let aiTestRequested = Notification.Name("aiTestRequested")
    /// 从订阅页跳到设置的「内容与账号」二级页（登录入口在那边）。
    static let openSettingsFeeds = Notification.Name("openSettingsFeeds")
}

/// AI 头像：强调色底 + 名字首字。每个 AI 由 id 推导一个稳定色相，列表里一眼分得清。
struct AIAvatar: View {
    var name: String = "AI"
    var seed: String = "ai"
    var size: CGFloat = 30

    var body: some View {
        let tint = Self.tint(seed: seed)
        return ZStack {
            Circle().fill(tint.opacity(0.16))
            Circle().strokeBorder(tint.opacity(0.22), lineWidth: 1)
            if name.trimmingCharacters(in: .whitespaces).isEmpty {
                Icon.sparkles.body(size: size * 0.5).foregroundStyle(tint)
            } else {
                Text(String(name.prefix(1)))
                    .font(.system(size: size * 0.44, weight: .semibold, design: .rounded))
                    .foregroundStyle(tint)
            }
        }
        .frame(width: size, height: size)
    }

    init(profile: AIProfile, size: CGFloat = 30) {
        self.name = profile.name
        self.seed = profile.id
        self.size = size
    }

    init(name: String = "AI", seed: String = "ai", size: CGFloat = 30) {
        self.name = name
        self.seed = seed
        self.size = size
    }

    /// 用字符码求和而不是 hashValue：String.hashValue 每次进程启动都不一样，颜色会跳。
    static func tint(seed: String) -> Color {
        let palette: [Color] = [
            Palette.accent,
            Color(red: 0.20, green: 0.62, blue: 0.86),
            Color(red: 0.36, green: 0.72, blue: 0.48),
            Color(red: 0.94, green: 0.55, blue: 0.24),
            Color(red: 0.72, green: 0.42, blue: 0.86),
            Color(red: 0.90, green: 0.36, blue: 0.44)
        ]
        let sum = seed.unicodeScalars.reduce(0) { $0 &+ Int($1.value) }
        return palette[abs(sum) % palette.count]
    }
}

/// 单个 AI 的接入配置面板：名字 / 地址 / Key / 模型 / 人设提示词 + 连接测试 + 删除。
/// **不再用悬浮弹窗**：通讯录右栏（ContactsDetail）在 `store.aiEditing != nil` 时展示本面板。
/// 「新建」是草稿 —— 只有点「保存」（commitAIEditing）才写入通讯录，「取消」即丢弃。
struct AIConfigPanel: View {
    @EnvironmentObject var store: Store

    @State private var name: String = ""
    @State private var baseURL: String = ""
    @State private var apiKey: String = ""
    @State private var model: String = ""
    @State private var imageModel: String = ""
    @State private var systemPrompt: String = ""

    // 执行助手草稿（保存时才写回 profile）
    @State private var agentOn = false
    @State private var agentProject = ""
    @State private var agentMode: AgentApprovalMode = .autoEdit
    @State private var agentTokens = 32000

    @State private var testing = false
    @State private var testResult = ""
    @State private var testOK = false
    @State private var confirmDelete = false
    @State private var loaded = false

    private var isNew: Bool { store.aiEditingIsNew }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 10) {
                AIAvatar(name: name.isEmpty ? "AI" : name, seed: store.aiEditing?.id ?? "ai", size: 34)
                VStack(alignment: .leading, spacing: 2) {
                    Text(isNew ? "添加 AI" : "AI 设置")
                        .font(.system(size: 15, weight: .semibold))
                    Text(isNew
                         ? "填好保存后才会出现在左侧通讯录"
                         : "兼容 OpenAI 接口的服务（DeepSeek / OpenAI / Moonshot / 本地 vLLM）")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button {
                    store.cancelAIEditing()
                } label: {
                    Icon.close.body(size: 11)
                        .foregroundStyle(.secondary)
                        .frame(width: 24, height: 24)
                        .background(Circle().fill(Color.primary.opacity(0.06)))
                }
                .buttonStyle(.plain)
                .help("关闭（不保存）")
            }

            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    field("名称", text: $name, placeholder: "AI 助手")
                    field("API 地址", text: $baseURL, placeholder: "https://api.deepseek.com")
                    field("API Key", text: $apiKey, placeholder: "sk-…", secure: true)
                    field("模型", text: $model, placeholder: "deepseek-flash")
                    VStack(alignment: .leading, spacing: 5) {
                        field("绘图模型（可选）", text: $imageModel, placeholder: "如 dall-e-3 / Kolors / flux-schnell，留空禁用绘图")
                        Text("填上后聊天输入区会出现「AI 绘图」按钮，走 OpenAI 兼容 images 接口生成图片")
                            .font(.system(size: 9.5))
                            .foregroundStyle(.tertiary)
                    }
                    VStack(alignment: .leading, spacing: 5) {
                        Text("系统提示词").font(.system(size: 11, weight: .medium)).foregroundStyle(.secondary)
                        TextEditor(text: $systemPrompt)
                            .font(.system(size: 12))
                            .frame(height: 56)
                            .scrollContentBackground(.hidden)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 5)
                            .background(RoundedRectangle(cornerRadius: 9, style: .continuous)
                                .fill(Color.primary.opacity(0.05)))
                    }

                    AgentSettingsCard(enabled: $agentOn,
                                      projectRoot: $agentProject,
                                      mode: $agentMode,
                                      contextTokens: $agentTokens)

                    HStack(spacing: 8) {
                        Button {
                            testNow()
                        } label: {
                            HStack(spacing: 5) {
                                if testing { ProgressView().controlSize(.mini) }
                                Text("测试连接").font(.system(size: 11.5))
                            }
                        }
                        .buttonStyle(.bordered)
                        .disabled(testing || apiKey.isEmpty || baseURL.isEmpty)

                        if !testResult.isEmpty {
                            Text(testResult)
                                .font(.system(size: 10.5))
                                .foregroundStyle(testOK ? Palette.online : Palette.warn)
                                .lineLimit(2)
                        }
                        Spacer()
                    }
                }
            }.scrollIndicators(.hidden)

            HStack(spacing: 8) {
                if !isNew {
                    Button(role: .destructive) {
                        confirmDelete = true
                    } label: {
                        Text("删除这个 AI").font(.system(size: 11))
                    }
                    .buttonStyle(.borderless)
                    .foregroundStyle(Palette.danger)
                    .help("从通讯录移除，同时清掉它的聊天记录")
                }

                Text(isNew ? "未保存前不会写入通讯录" : "Key 只保存在本机")
                    .font(.system(size: 9.5))
                    .foregroundStyle(.tertiary)

                Spacer()

                Button("取消") { store.cancelAIEditing() }
                    .keyboardShortcut(.cancelAction)
                Button(isNew ? "保存并加入通讯录" : "保存") { save() }
                    .keyboardShortcut(.defaultAction)
                    .buttonStyle(.borderedProminent)
            }
        }
        .padding(20)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .onAppear(perform: fill)
        .onChange(of: store.aiEditing?.id) { _ in
            // 切换了编辑对象（比如点了另一个 AI）：重新填充字段。
            fill()
        }
        .confirmationDialog("删除「\(name)」？", isPresented: $confirmDelete, titleVisibility: .visible) {
            Button("删除", role: .destructive) {
                if let p = store.aiEditing { store.removeAIProfile(id: p.id) }
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("会从通讯录移除，并删除与它的聊天记录。")
        }
    }

    private func field(_ label: String, text: Binding<String>, placeholder: String, secure: Bool = false) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(label).font(.system(size: 11, weight: .medium)).foregroundStyle(.secondary)
            Group {
                if secure {
                    SecureField(placeholder, text: text)
                } else {
                    TextField(placeholder, text: text)
                }
            }
            .textFieldStyle(.plain)
            .font(.system(size: 12.5, design: .monospaced))
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .background(RoundedRectangle(cornerRadius: 9, style: .continuous)
                .fill(Color.primary.opacity(0.05)))
        }
    }

    private func fill() {
        guard let p = store.aiEditing else { return }
        name = p.name
        baseURL = p.baseURL
        apiKey = p.apiKey
        model = p.model
        imageModel = p.imageModel ?? ""
        systemPrompt = p.systemPrompt
        agentOn = p.agentEnabled
        agentProject = p.projectRootPath
        agentMode = p.approvalMode
        agentTokens = p.agentContextTokens
        testResult = ""
    }

    private func testNow() {
        testing = true
        testResult = ""
        var p = store.aiEditing ?? AIProfile()
        p.baseURL = baseURL
        p.apiKey = apiKey
        p.model = model.isEmpty ? "deepseek-chat" : model
        Task { @MainActor in
            defer { testing = false }
            do {
                testOK = true
                testResult = try await AIChatAPI.test(profile: p)
            } catch {
                testOK = false
                testResult = error.localizedDescription
            }
        }
    }

    /// 把面板字段写回草稿再入库：新建走 append，已有走替换 —— 只有这一刻才碰存储。
    private func save() {
        guard var p = store.aiEditing else { return }
        let trimmed = name.trimmingCharacters(in: .whitespaces)
        p.name = trimmed.isEmpty ? "AI 助手" : trimmed
        p.baseURL = baseURL.trimmingCharacters(in: .whitespaces)
        p.apiKey = apiKey.trimmingCharacters(in: .whitespaces)
        let m = model.trimmingCharacters(in: .whitespaces)
        p.model = m.isEmpty ? "deepseek-flash" : m
        let im = imageModel.trimmingCharacters(in: .whitespaces)
        p.imageModel = im.isEmpty ? nil : im
        p.systemPrompt = systemPrompt
        p.agentEnabled = agentOn
        p.projectRootPath = agentProject.trimmingCharacters(in: .whitespaces)
        p.approvalMode = agentMode
        p.agentContextTokens = max(agentTokens, 8000)
        store.aiEditing = p
        store.commitAIEditing()
    }
}
