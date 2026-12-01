import Foundation

// MARK: - AI 会话日志（append-only）
//
// 借鉴 dsh 的会话模型，但只取对我们有用的那部分：
//
//   1. **日志是唯一事实源**：任何写入都走 `append(...)`，消息列表由 `deriveMessages()` 投影出来，
//      不再「直接改 messages[] 再整体序列化」。这样状态不可能和日志分叉，出问题能按事件回放。
//   2. **可重建**：只要日志在，就能重建出聊天里看到的每一条消息（`deriveMessages` 是纯函数）。
//   3. **request/header 快照**：每次发请求前把模型、地址、系统提示词长度、maxTokens 落一条，
//      以后「同样的问题为什么答得不一样」有据可查。
//   4. **未投影的事件不入消息**：流式增量（chunk）只存在内存里，日志只收最终消息；
//      将来要上 trace/重放，加事件类型即可，不动 UI。
//
// v0.6.16 加了执行助手的事件（tool/call → tool/result → …）。这一层是「会话恢复」的地基：
// 重启后不靠内存里的 messages，而是从日志重放出等价的 LLMMessage 序列，接着往下跑。
//
// 落盘是 JSONL（一行一个事件），追加写 + `synchronize()` 作为持久化屏障。
// 不删除旧事件：会话量级很小（每人几十到几百条），保留历史比省几 KB 更有价值。

enum AISessionEventType: String {
    case sessionCreated = "session.created"
    case requestHeader = "request/header"
    case userMessage = "user/message"
    case assistantMessage = "assistant/message"
    case imageGenerated = "image/generated"
    case errorOccurred = "error/occurred"

    // 执行助手
    case turnStarted = "turn/started"
    case turnFinished = "turn/finished"
    /// 模型这一步要调用的工具（整批，JSON 数组存在 text 里）。
    case assistantToolCalls = "assistant/tool_calls"
    case toolResult = "tool/result"
    case approvalAsked = "approval/asked"
    case approvalReplied = "approval/replied"
    case planUpdated = "plan/updated"
    case contextCompacted = "context/compacted"
}

struct AISessionEvent: Codable, Identifiable {
    var id: Int { seq }
    /// 严格连续，从 0 开始。
    var seq: Int
    var type: String
    /// Unix 秒。
    var at: Double
    var role: String?
    var sender: String?
    var text: String?
    var messageId: String?
    var model: String?
    var requestId: String?
    var meta: [String: String]?

    var kind: AISessionEventType? { AISessionEventType(rawValue: type) }
}

enum AISessionLogError: LocalizedError {
    case sequenceBroken(expected: Int, got: Int)
    case payloadTooLarge(Int)
    case invalidTimestamp

    var errorDescription: String? {
        switch self {
        case .sequenceBroken(let e, let g): return "事件序号不连续（期望 \(e)，收到 \(g)）"
        case .payloadTooLarge(let n): return "单条事件过大（\(n) 字节）"
        case .invalidTimestamp: return "事件时间戳非法"
        }
    }
}

final class AISessionLog {
    /// 单条事件上限：一张图 base64 大概几百 KB，留 4 MB 余量。
    static let maxPayloadBytes = 4_000_000

    private(set) var profileId: String
    private(set) var events: [AISessionEvent] = []
    private var handle: FileHandle?

    init(profileId: String) {
        self.profileId = profileId
        load()
    }

    // MARK: 位置

    static func directory() -> URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        return base.appendingPathComponent("cn.workbench.swift/ai-sessions", isDirectory: true)
    }

    static func fileURL(profileId: String) -> URL {
        directory().appendingPathComponent("\(profileId).jsonl")
    }

    static func delete(profileId: String) {
        try? FileManager.default.removeItem(at: fileURL(profileId: profileId))
    }

    var isEmpty: Bool { events.isEmpty }
    var count: Int { events.count }
    var nextSeq: Int { (events.last?.seq ?? -1) + 1 }

    /// 最近一次请求头快照（调试、复现用）。
    var lastRequestHeader: AISessionEvent? {
        events.last { $0.kind == .requestHeader }
    }

    // MARK: 读取

    private func load() {
        let url = Self.fileURL(profileId: profileId)
        guard let data = try? Data(contentsOf: url), !data.isEmpty else { return }
        let decoder = JSONDecoder()
        var parsed: [AISessionEvent] = []
        var seen = Set<Int>()
        for line in data.split(separator: 0x0A) where !line.isEmpty {
            guard let event = try? decoder.decode(AISessionEvent.self, from: Data(line)) else { continue }
            guard !seen.contains(event.seq) else { continue }
            seen.insert(event.seq)
            parsed.append(event)
        }
        parsed.sort { $0.seq < $1.seq }
        events = parsed
    }

    // MARK: 写入

    /// `at` 仅在迁移历史消息时传入（保留原始时间），正常写入一律用当前时间。
    @discardableResult
    func append(_ type: AISessionEventType,
                role: String? = nil,
                sender: String? = nil,
                text: String? = nil,
                messageId: String? = nil,
                model: String? = nil,
                requestId: String? = nil,
                meta: [String: String]? = nil,
                at timestamp: Double? = nil) -> AISessionEvent? {
        let event = AISessionEvent(seq: nextSeq,
                                   type: type.rawValue,
                                   at: timestamp ?? Date().timeIntervalSince1970,
                                   role: role,
                                   sender: sender,
                                   text: text,
                                   messageId: messageId,
                                   model: model,
                                   requestId: requestId,
                                   meta: meta)
        do {
            try validate(event)
        } catch {
            NSLog("WORKBENCH_AI_LOG_INVALID \(error.localizedDescription)")
            return nil
        }
        events.append(event)
        persist(event)
        return event
    }

    /// 不变式：序号连续、类型非空、时间戳有限、载荷不超限。
    private func validate(_ event: AISessionEvent) throws {
        guard event.seq == nextSeq else {
            throw AISessionLogError.sequenceBroken(expected: nextSeq, got: event.seq)
        }
        guard !event.type.isEmpty else { throw AISessionLogError.sequenceBroken(expected: nextSeq, got: event.seq) }
        guard event.at.isFinite, event.at > 0 else { throw AISessionLogError.invalidTimestamp }
        let size = (event.text?.utf8.count ?? 0) + (event.meta?.reduce(0) { $0 + $1.key.utf8.count + $1.value.utf8.count } ?? 0)
        guard size <= Self.maxPayloadBytes else { throw AISessionLogError.payloadTooLarge(size) }
    }

    private func persist(_ event: AISessionEvent) {
        do {
            try FileManager.default.createDirectory(at: Self.directory(), withIntermediateDirectories: true)
            if handle == nil {
                let url = Self.fileURL(profileId: profileId)
                if !FileManager.default.fileExists(atPath: url.path) {
                    FileManager.default.createFile(atPath: url.path, contents: nil)
                }
                handle = try FileHandle(forWritingTo: url)
                try handle?.seekToEnd()
            }
            guard let data = try? JSONEncoder().encode(event) else { return }
            var line = data
            line.append(0x0A)
            try handle?.write(contentsOf: line)
        } catch {
            NSLog("WORKBENCH_AI_LOG_WRITE_FAIL \(error.localizedDescription)")
        }
    }

    /// 持久化屏障：把缓冲刷到磁盘（写入路径之外唯一需要显式调用的地方）。
    func flush() {
        try? handle?.synchronize()
    }

    // MARK: 投影（→ 界面气泡）

    /// 日志 → 气泡。文本类事件变成普通消息；工具调用与结果配成一张卡片；
    /// 计划、审批、压缩各有一种 kind，由 DetailView 分别渲染。
    func deriveMessages(convId: String, clientId: String, deviceId: String?) -> [ChatMessage] {
        // 先把结果按 callId 收拢，卡片才能显示「成功/失败」而不是永远 running。
        var results: [String: AISessionEvent] = [:]
        var decisions: [String: String] = [:]
        for e in events {
            if e.kind == .toolResult, let id = e.meta?["callId"] { results[id] = e }
            if e.kind == .approvalReplied, let id = e.meta?["approvalId"] { decisions[id] = e.meta?["decision"] }
        }

        var out: [ChatMessage] = []
        for event in events {
            switch event.kind {
            case .userMessage:
                guard let text = event.text, !text.isEmpty else { continue }
                out.append(makeMessage(event, body: text, convId: convId, clientId: clientId,
                                       fromDevice: deviceId, sender: event.sender ?? "我"))

            case .assistantMessage, .imageGenerated:
                guard let text = event.text, !text.isEmpty else { continue }
                out.append(makeMessage(event, body: text, convId: convId, clientId: clientId,
                                       fromDevice: nil, sender: event.sender ?? "AI 助手"))

            case .assistantToolCalls:
                for (i, call) in parseCalls(event.text).enumerated() {
                    let result = results[call.id]
                    var meta = event.meta ?? [:]
                    meta["callId"] = call.id
                    meta["name"] = call.name
                    meta["arguments"] = call.arguments
                    meta["ok"] = result?.meta?["ok"] ?? ""
                    meta["display"] = result?.meta?["display"] ?? "运行中"
                    meta["risk"] = result?.meta?["risk"] ?? event.meta?["risk"] ?? ""
                    if let d = result?.text { meta["output"] = d }
                    if let diff = result?.meta?["diff"], !diff.isEmpty { meta["diff"] = diff }
                    meta["order"] = "\(i)"
                    out.append(ChatMessage(id: "ai-tool-\(event.seq)-\(i)",
                                           clientId: clientId,
                                           sender: event.sender ?? "AI 助手",
                                           body: call.name,
                                           createdAt: iso(event.at),
                                           conversationId: convId,
                                           toDevice: nil,
                                           fromDevice: nil,
                                           kind: "tool",
                                           meta: meta))
                }

            case .planUpdated:
                guard let text = event.text, !text.isEmpty else { continue }
                out.append(ChatMessage(id: "ai-plan-\(event.seq)",
                                       clientId: clientId,
                                       sender: "计划",
                                       body: text,
                                       createdAt: iso(event.at),
                                       conversationId: convId,
                                       toDevice: nil,
                                       fromDevice: nil,
                                       kind: "plan",
                                       meta: event.meta))

            case .approvalAsked:
                // 不单独出卡片：确认过程由弹窗承担，结果已经体现在紧随其后的工具卡片上
                // （成功/已拒绝）。再画一张只会在时间线里重复同一句话。
                continue

            case .contextCompacted:
                out.append(ChatMessage(id: "ai-note-\(event.seq)",
                                       clientId: clientId,
                                       sender: "上下文",
                                       body: "早前对话已压缩为摘要（省下 \(event.meta?["dropped"] ?? "?") 条消息）",
                                       createdAt: iso(event.at),
                                       conversationId: convId,
                                       toDevice: nil,
                                       fromDevice: nil,
                                       kind: "note",
                                       meta: event.meta))

            default:
                continue
            }
        }
        return out
    }

    // MARK: 投影（→ 模型消息，用于会话恢复）

    /// 日志 → LLMMessage 序列。重启后接着跑靠它，不靠内存状态。
    /// 压缩事件会把此前所有消息替换成一条摘要，保证上下文长度可控。
    func deriveAgentHistory() -> [LLMMessage] {
        var out: [LLMMessage] = []
        for event in events {
            switch event.kind {
            case .userMessage:
                guard let t = event.text, !t.isEmpty else { continue }
                out.append(LLMMessage(role: .user, content: t))
            case .assistantToolCalls:
                let calls = parseCalls(event.text)
                guard !calls.isEmpty else { continue }
                out.append(LLMMessage(role: .assistant,
                                      content: "",
                                      toolCalls: calls.map {
                                          LLMToolCall(id: $0.id, name: $0.name, arguments: $0.arguments)
                                      }))
            case .toolResult:
                guard let id = event.meta?["callId"], let text = event.text else { continue }
                let ok = event.meta?["ok"] == "1"
                out.append(LLMMessage(role: .tool,
                                      content: ok ? text : "ERROR: " + text,
                                      toolCallId: id))
            case .assistantMessage:
                guard let t = event.text, !t.isEmpty else { continue }
                out.append(LLMMessage(role: .assistant, content: t))
            case .contextCompacted:
                // 摘要替代此前全部历史
                let summary = event.text ?? ""
                out = [LLMMessage(role: .user,
                                  content: "（以下是更早对话的摘要）\n\n" + summary)]
            default:
                continue
            }
        }
        return out
    }

    /// 最近一次计划。重启后状态条上的「已完成/总数」靠它恢复——
    /// 否则界面会停在上一进程写下的旧数字，和计划卡片对不上。
    func lastPlan() -> [AgentTodo]? {
        guard let event = events.last(where: { $0.kind == .planUpdated }),
              let text = event.text else { return nil }
        var out: [AgentTodo] = []
        for line in text.components(separatedBy: "\n") {
            let s = line.trimmingCharacters(in: .whitespaces)
            let table: [(String, AgentTodo.Status)] = [
                ("- [x] ", .done), ("- [>] ", .active), ("- [ ] ", .pending), ("- [!] ", .blocked)
            ]
            for (prefix, status) in table where s.hasPrefix(prefix) {
                out.append(AgentTodo(content: String(s.dropFirst(prefix.count)), status: status))
                break
            }
        }
        return out.isEmpty ? nil : out
    }

    private func parseCalls(_ text: String?) -> [AgentToolCall] {
        guard let text, let data = text.data(using: .utf8),
              let arr = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] else { return [] }
        return arr.compactMap { obj in
            guard let id = obj["id"] as? String, let name = obj["name"] as? String else { return nil }
            return AgentToolCall(id: id, name: name, arguments: (obj["arguments"] as? String) ?? "{}")
        }
    }

    private func iso(_ at: Double) -> String {
        ISO8601DateFormatter().string(from: Date(timeIntervalSince1970: at))
    }

    private func makeMessage(_ event: AISessionEvent,
                             body: String,
                             convId: String,
                             clientId: String,
                             fromDevice: String?,
                             sender: String) -> ChatMessage {
        ChatMessage(id: event.messageId ?? "ai-ev-\(event.seq)",
                    clientId: clientId,
                    sender: sender,
                    body: body,
                    createdAt: iso(event.at),
                    conversationId: convId,
                    toDevice: nil,
                    fromDevice: fromDevice,
                    kind: nil,
                    meta: event.meta)
    }

    // MARK: 迁移

    /// 老版本把整段聊天记录存在 UserDefaults（`ai.transcript.<id>`）。
    /// 首次运行新版本时把这批消息转成事件，历史不丢；转换完就由日志接管。
    func migrateLegacy(_ messages: [ChatMessage], convId: String, deviceId: String?) {
        guard events.isEmpty, !messages.isEmpty else { return }
        append(.sessionCreated, meta: ["source": "legacy-transcript", "count": "\(messages.count)"])
        let parser = ISO8601DateFormatter()
        for msg in messages {
            // 早期版本存档没有 fromDevice 字段，只能靠发送者名判断「我」；
            // 两者都兼容，避免把用户自己说的话迁成 AI 发言（气泡会跑到左边）。
            let mine = (deviceId != nil && msg.fromDevice == deviceId) || msg.sender == "我"
            let at = parser.date(from: msg.createdAt)?.timeIntervalSince1970
            append(mine ? .userMessage : .assistantMessage,
                   role: mine ? "user" : "assistant",
                   sender: msg.sender,
                   text: msg.body,
                   messageId: msg.id,
                   at: at)
        }
        flush()
    }
}
