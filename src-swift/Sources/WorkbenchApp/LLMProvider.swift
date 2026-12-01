import Foundation

// MARK: - LLM 能力缝（Definition / Provider / Consumer）
//
// 借鉴 dsh 的「能力缝」三角色，落到这个 App 的规模上只有三样东西：
//
//   Definition —— `LLMProvider` 协议：只说「能流式对话、能探活」，不含任何实现细节。
//   Provider   —— 具体实现，按名字注册；当前只有 OpenAI 兼容（覆盖 DeepSeek / Moonshot /
//                 Ollama / vLLM / LM Studio，它们都讲同一套 /v1/chat/completions）。
//   Consumer   —— `Store.sendToAI` / `AgentLoop` 只依赖协议，不 import 任何具体实现。
//
// v0.6.16 起流里除了文本还能吐 **tool_calls 增量**：本地执行助手要靠它把「模型想做什么」
// 变成「本机真的做了什么」。协议本身不变，只是事件类型多了一种。

/// 一条工具调用（模型产出）。`arguments` 保留原始 JSON 字符串——
/// 增量流里它是一段段拼起来的，过早解析会拿到半截 JSON。
struct LLMToolCall: Codable, Equatable, Identifiable {
    var id: String
    var name: String
    var arguments: String

    var parsed: [String: Any] { Self.object(arguments) }

    static func object(_ raw: String) -> [String: Any] {
        guard let d = raw.data(using: .utf8),
              let o = try? JSONSerialization.jsonObject(with: d) as? [String: Any] else { return [:] }
        return o
    }
}

/// 给模型看的工具说明。`parameters` 是 JSON Schema。
struct LLMToolSpec {
    let name: String
    let description: String
    let parameters: [String: Any]
}

/// 一条对话消息（与传输格式解耦，Provider 各自映射）。
struct LLMMessage {
    enum Role: String { case system, user, assistant, tool }
    var role: Role
    var content: String
    /// 仅 assistant 角色可能带：这一步模型要调用的工具。
    var toolCalls: [LLMToolCall]
    /// 仅 tool 角色必有：对应哪个调用。
    var toolCallId: String?

    init(role: Role, content: String, toolCalls: [LLMToolCall] = [], toolCallId: String? = nil) {
        self.role = role
        self.content = content
        self.toolCalls = toolCalls
        self.toolCallId = toolCallId
    }
}

/// 一次请求的完整参数。`system` 单独拿出来，是因为多数兼容实现都把它放第一条。
struct LLMRequest {
    var model: String
    var system: String
    var messages: [LLMMessage]
    var maxTokens: Int
    var temperature: Double?
    /// 空数组 = 纯对话（老行为）。
    var tools: [LLMToolSpec] = []
    /// 默认串行调用：文件改动有先后依赖，并发写同一目录容易互相踩。
    var parallelToolCalls: Bool = false
}

enum LLMStreamEvent {
    case text(String)
    /// 工具调用的一个片段。`index` 用来把同一次调用的多个片段归并。
    case toolCall(index: Int, id: String?, name: String?, arguments: String)
}

protocol LLMProvider: AnyObject {
    /// 注册名，用于日志与排错。
    var id: String { get }

    /// 这个 Provider 是否接管该配置（按地址/模型特征判断，不做网络探测）。
    func canServe(_ profile: AIProfile) -> Bool

    /// 流式对话：吐文本增量与工具调用增量；HTTP 错误、断流通过流的 error 传出去。
    func stream(profile: AIProfile, request: LLMRequest) -> AsyncThrowingStream<LLMStreamEvent, Error>

    /// 探活：不消耗对话 token 的一次轻量请求。
    func probe(profile: AIProfile) async throws -> String
}

/// Provider 注册表：后注册的优先。默认只有 OpenAI 兼容一个实现。
enum LLMRegistry {
    private static var providers: [LLMProvider] = [OpenAICompatProvider()]

    static func register(_ provider: LLMProvider) {
        providers.removeAll { $0.id == provider.id }
        providers.insert(provider, at: 0)
    }

    static func provider(for profile: AIProfile) -> LLMProvider {
        providers.first { $0.canServe(profile) } ?? providers[0]
    }

    static var ids: [String] { providers.map(\.id) }
}

// MARK: - OpenAI 兼容实现

final class OpenAICompatProvider: LLMProvider {
    let id = "openai-compat"

    /// 只要地址能被规整成 http(s) 就认领；目前没有需要抢的其它 Provider。
    func canServe(_ profile: AIProfile) -> Bool {
        AIWire.normalizeBase(profile.baseURL) != nil
    }

    func stream(profile: AIProfile, request: LLMRequest) -> AsyncThrowingStream<LLMStreamEvent, Error> {
        AsyncThrowingStream { continuation in
            guard let base = AIWire.normalizeBase(profile.baseURL),
                  let url = URL(string: base + "/chat/completions") else {
                continuation.finish(throwing: AIChatError.badURL)
                return
            }
            var req = URLRequest(url: url)
            req.httpMethod = "POST"
            // 带工具的一轮可能要跑很久（模型边想边调），超时按场景放宽。
            req.timeoutInterval = request.tools.isEmpty ? 180 : 600
            req.setValue("Bearer \(profile.apiKey.trimmingCharacters(in: .whitespaces))",
                         forHTTPHeaderField: "Authorization")
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")

            var wire: [[String: Any]] = []
            if !request.system.isEmpty {
                wire.append(["role": "system", "content": request.system])
            }
            wire.append(contentsOf: request.messages.map(Self.encode))

            var body: [String: Any] = [
                "model": request.model,
                "messages": wire,
                "stream": true,
                "max_tokens": request.maxTokens
            ]
            if let t = request.temperature { body["temperature"] = t }
            if !request.tools.isEmpty {
                body["tools"] = request.tools.map { spec -> [String: Any] in
                    ["type": "function",
                     "function": ["name": spec.name,
                                  "description": spec.description,
                                  "parameters": spec.parameters]]
                }
                body["parallel_tool_calls"] = request.parallelToolCalls
            }
            guard let payload = try? JSONSerialization.data(withJSONObject: body) else {
                continuation.finish(throwing: AIChatError.badURL)
                return
            }
            req.httpBody = payload

            let task = Task {
                do {
                    let (bytes, response) = try await URLSession.shared.bytes(for: req)
                    if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
                        var text = ""
                        for try await b in bytes { text += String(decoding: [b], as: UTF8.self) }
                        throw AIChatError.http(http.statusCode, text)
                    }
                    var sawAnything = false
                    for try await line in bytes.lines {
                        guard line.hasPrefix("data:") else { continue }
                        let payload = line.dropFirst(5).trimmingCharacters(in: .whitespaces)
                        if payload == "[DONE]" { break }
                        guard let data = payload.data(using: .utf8),
                              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                              let choices = obj["choices"] as? [[String: Any]],
                              let choice = choices.first else { continue }

                        // 主流兼容实现走 delta；少数不认 stream 的实现会把整条 message 塞回来，一并兼容。
                        let piece = (choice["delta"] as? [String: Any]) ?? (choice["message"] as? [String: Any]) ?? [:]

                        if let content = piece["content"] as? String, !content.isEmpty {
                            sawAnything = true
                            continuation.yield(.text(content))
                        }
                        if let calls = piece["tool_calls"] as? [[String: Any]] {
                            for (offset, call) in calls.enumerated() {
                                sawAnything = true
                                let idx = (call["index"] as? Int) ?? offset
                                let fn = call["function"] as? [String: Any] ?? [:]
                                continuation.yield(.toolCall(index: idx,
                                                             id: call["id"] as? String,
                                                             name: fn["name"] as? String,
                                                             arguments: fn["arguments"] as? String ?? ""))
                            }
                        }
                    }
                    _ = sawAnything
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    /// 消息 → 线上格式。工具调用与工具结果有各自的字段，不能只发 role+content。
    private static func encode(_ m: LLMMessage) -> [String: Any] {
        switch m.role {
        case .tool:
            return ["role": "tool",
                    "tool_call_id": m.toolCallId ?? "",
                    "content": m.content]
        case .assistant where !m.toolCalls.isEmpty:
            return ["role": "assistant",
                    "content": m.content.isEmpty ? NSNull() : m.content,
                    "tool_calls": m.toolCalls.map { c in
                        ["id": c.id, "type": "function",
                         "function": ["name": c.name, "arguments": c.arguments]]
                    }]
        default:
            return ["role": m.role.rawValue, "content": m.content]
        }
    }

    func probe(profile: AIProfile) async throws -> String {
        guard let base = AIWire.normalizeBase(profile.baseURL),
              let url = URL(string: base + "/models") else {
            throw AIChatError.badURL
        }
        var req = URLRequest(url: url)
        req.timeoutInterval = 20
        req.setValue("Bearer \(profile.apiKey.trimmingCharacters(in: .whitespaces))",
                     forHTTPHeaderField: "Authorization")
        let (data, response) = try await URLSession.shared.data(for: req)
        if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            throw AIChatError.http(http.statusCode, String(decoding: data.prefix(220), as: UTF8.self))
        }
        let obj = (try? JSONSerialization.jsonObject(with: data) as? [String: Any]) ?? [:]
        let list = (obj["data"] as? [[String: Any]]) ?? []
        return "连接成功 · 服务端列出 \(list.count) 个模型"
    }
}

// MARK: - 地址规整（Provider 与绘图共用）

enum AIWire {
    /// 补协议、去尾斜杠、补 /v1（DeepSeek 与 OpenAI 都认 /v1/chat/completions）。
    static func normalizeBase(_ raw: String) -> String? {
        var b = raw.trimmingCharacters(in: .whitespaces)
        if b.isEmpty { return nil }
        if !b.hasPrefix("http") { b = "https://" + b }
        while b.hasSuffix("/") { b.removeLast() }
        if !b.hasSuffix("/v1") { b += "/v1" }
        return b
    }
}
