import Foundation
import SwiftHarnessAgent

// MARK: - SwiftHarnessAgent ↔ 个人工作台 桥接运行时
//
// v0.6.32 起执行助手的「大脑」整体换成 SwiftHarnessAgent（vendored 本地包）：
//
//   vendored 提供                          本 App 适配
//   ─────────────────────────────         ─────────────────────────────
//   AgentLoop（多步循环/流式/压缩）   ←—   AISessionLog 回放出的历史（initialHistory 种入）
//   LLMClient 多后端客户端层          ←—   LLMRegistry（OpenAI 兼容 + mock）
//   AgentTool 协议 + 工具注册表        ←—   AgentToolbox / WorkbenchTools（业务工具）
//   ToolExecutionPolicy 沙箱策略      ←—   AgentPolicy / 审批卡片（pendingApproval UI）
//   CompactionConfig 上下文压缩       ←—   profile.agentContextTokens 预算
//
// App 自有类型与 SDK 同名的（LLMMessage / LLMRequest / LLMStreamEvent / AgentEvent）
// 在本文件里用模块限定名消歧：不带前缀的是 **App 的**，H 前缀是 **SDK 的**。

typealias HMessage = SwiftAISDK.LLMMessage
typealias HRequest = SwiftAISDK.LLMRequest
typealias HResponse = SwiftAISDK.LLMResponse
typealias HStreamEvent = SwiftAISDK.LLMStreamEvent
typealias HToolSpec = SwiftAISDK.LLMToolSpec
typealias HToolUse = SwiftAISDK.LLMToolUse
typealias HToolResult = SwiftAISDK.LLMToolResult
typealias HContentBlock = SwiftAISDK.LLMContentBlock
typealias HStopReason = SwiftAISDK.LLMStopReason
typealias HUsage = SwiftAISDK.LLMUsage

// MARK: - 消息转换

/// App 的扁平消息（content + toolCalls 数组）↔ SDK 的内容块消息（text/toolUse/toolResult）。
/// 转换是有损回放的对偶：日志是事实源，这里只负责把它摆成 SDK 认识的形状。
enum AgentMessageConverter {

    /// App 历史 → SDK 历史（种进 AgentLoop 的 initialHistory）。
    /// tool 结果消息需要 toolName，SDK 的 toolResult 块要求带上 —— 从对应的 assistant 调用反查。
    static func toHarness(_ app: [LLMMessage]) -> [HMessage] {
        // 先收集 callId → toolName（来自 assistant 消息的 toolCalls）。
        var names: [String: String] = [:]
        for m in app {
            for c in m.toolCalls { names[c.id] = c.name }
        }

        var out: [HMessage] = []
        for m in app {
            switch m.role {
            case .system:
                out.append(HMessage.system(m.content))
            case .user:
                out.append(HMessage.user(m.content))
            case .assistant:
                var blocks: [HContentBlock] = []
                if !m.content.isEmpty { blocks.append(.text(m.content)) }
                for c in m.toolCalls {
                    blocks.append(.toolUse(HToolUse(id: c.id, name: c.name, argumentsJSON: c.arguments)))
                }
                out.append(HMessage(role: .assistant, content: blocks.isEmpty ? [.text("")] : blocks))
            case .tool:
                let name = m.toolCallId.flatMap { names[$0] } ?? "tool"
                let result = HToolResult(toolUseID: m.toolCallId ?? UUID().uuidString,
                                         toolName: name,
                                         content: m.content)
                out.append(HMessage(role: .tool, content: [.toolResult(result)]))
            }
        }
        return out
    }

    /// SDK 请求消息 → App 请求（system 拼接、tool 块拆回扁平消息）。
    /// `injectedSystem` 是壳层注入的系统提示词，永远排在最前。
    static func toApp(request: HRequest, injectedSystem: String = "") -> LLMRequest {
        var system = injectedSystem
        var rest: [LLMMessage] = []
        for m in request.messages {
            switch m.role {
            case .system:
                system += (system.isEmpty ? "" : "\n\n") + m.text
            default:
                rest.append(contentsOf: flatten(m))
            }
        }
        let tools = request.tools.map {
            LLMToolSpec(name: $0.name, description: $0.description,
                        parameters: (try? JSONSerialization.jsonObject(
                            with: Data($0.argumentSchemaJSON.utf8))) as? [String: Any] ?? [:])
        }
        return LLMRequest(model: request.model,
                          system: system,
                          messages: rest,
                          maxTokens: request.maxOutputTokens ?? 4096,
                          temperature: request.temperature ?? 0.2,
                          tools: tools,
                          parallelToolCalls: false)
    }

    /// SDK 一条消息 → App 一到多条扁平消息（tool 块逐条拆）。
    static func flatten(_ m: HMessage) -> [LLMMessage] {
        switch m.role {
        case .system:
            return [LLMMessage(role: .system, content: m.text)]
        case .user:
            return [LLMMessage(role: .user, content: m.text)]
        case .assistant:
            let text = m.text
            let calls = m.toolUses.map {
                LLMToolCall(id: $0.id, name: $0.name, arguments: $0.argumentsJSON)
            }
            return [LLMMessage(role: .assistant, content: text, toolCalls: calls)]
        case .tool:
            return m.toolResults.map {
                LLMMessage(role: .tool, content: $0.content, toolCallId: $0.toolUseID)
            }
        }
    }
}

// MARK: - LLM 客户端适配

/// 把 App 的 LLMRegistry（OpenAI 兼容流式）包成 SDK 的 LLMClient。
/// MockProvider 这类测试实现也走这条缝 —— 自测全程不联网就是这么来的。
struct ProfileLLMClient: LLMClient {
    let profile: AIProfile
    /// 系统提示词由客户端注入：SDK 循环没有独立的 system 参数，
    /// 而种进 messages 的 system 会随压缩被摘掉。
    var systemPrompt: String = ""

    func complete(_ request: HRequest) async throws -> HResponse {
        let app = AgentMessageConverter.toApp(request: request, injectedSystem: systemPrompt)
        var text = ""
        var calls: [Int: (id: String, name: String, args: String)] = [:]
        for try await event in LLMRegistry.provider(for: profile).stream(profile: profile, request: app) {
            switch event {
            case .text(let delta):
                text += delta
            case .toolCall(let index, let id, let name, let args):
                var cur = calls[index] ?? ("", "", "")
                if let id, !id.isEmpty { cur.id = id }
                if let name, !name.isEmpty, cur.name.isEmpty { cur.name = name }
                cur.args += args
                calls[index] = cur
            }
        }
        var blocks: [HContentBlock] = []
        if !text.isEmpty { blocks.append(.text(text)) }
        let ordered = calls.keys.sorted().compactMap { calls[$0] }
        for c in ordered {
            blocks.append(.toolUse(HToolUse(id: c.id.isEmpty ? "call-\(UUID().uuidString.prefix(6))" : c.id,
                                            name: c.name,
                                            argumentsJSON: c.args.isEmpty ? "{}" : c.args)))
        }
        let message = HMessage(role: .assistant, content: blocks.isEmpty ? [.text("")] : blocks)
        return HResponse(message: message,
                         stopReason: ordered.isEmpty ? HStopReason.endTurn : HStopReason.toolUse,
                         usage: nil,
                         providerResponseID: nil)
    }

    func stream(_ request: HRequest) -> AsyncThrowingStream<HStreamEvent, Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    let app = AgentMessageConverter.toApp(request: request, injectedSystem: systemPrompt)
                    // 内容块编址：文本块 0（若出现），工具块按出现顺序往后排。
                    var nextIndex = 0
                    var textIndex: Int? = nil
                    var toolIndex: [Int: (block: Int, id: String, name: String)] = [:]
                    var toolArgs: [Int: String] = [:]
                    var text = ""
                    var emittedStart = false

                    func ensureStart() {
                        if !emittedStart {
                            emittedStart = true
                            continuation.yield(.messageStart(.init(providerResponseID: nil)))
                        }
                    }

                    for try await event in LLMRegistry.provider(for: profile).stream(profile: profile, request: app) {
                        switch event {
                        case .text(let delta):
                            ensureStart()
                            if textIndex == nil {
                                textIndex = nextIndex
                                nextIndex += 1
                                continuation.yield(.blockStart(.init(blockIndex: textIndex!, kind: .text)))
                            }
                            text += delta
                            continuation.yield(.textDelta(delta))

                        case .toolCall(let index, let id, let name, let args):
                            ensureStart()
                            if toolIndex[index] == nil {
                                let block = nextIndex
                                nextIndex += 1
                                toolIndex[index] = (block, id ?? "", name ?? "")
                                continuation.yield(.blockStart(.init(
                                    blockIndex: block,
                                    kind: .toolUse(id: id ?? "", name: name ?? ""))))
                            }
                            if let id, !id.isEmpty { toolIndex[index]?.id = id }
                            if let name, !name.isEmpty, toolIndex[index]!.name.isEmpty {
                                toolIndex[index]?.name = name
                            }
                            if !args.isEmpty {
                                toolArgs[index, default: ""] += args
                                continuation.yield(.toolArgumentsDelta(.init(
                                    blockIndex: toolIndex[index]!.block,
                                    delta: args)))
                            }
                        }
                    }

                    if let ti = textIndex {
                        continuation.yield(.blockStop(.init(blockIndex: ti)))
                    }
                    var content: [HContentBlock] = []
                    if !text.isEmpty { content.append(.text(text)) }
                    let orderedKeys = toolIndex.keys.sorted()
                    for k in orderedKeys {
                        let t = toolIndex[k]!
                        continuation.yield(.blockStop(.init(blockIndex: t.block)))
                        content.append(.toolUse(HToolUse(
                            id: t.id.isEmpty ? "call-\(UUID().uuidString.prefix(6))" : t.id,
                            name: t.name,
                            argumentsJSON: (toolArgs[k]?.isEmpty == false) ? toolArgs[k]! : "{}")))
                    }
                    continuation.yield(.messageStop(HResponse(
                        message: HMessage(role: .assistant,
                                          content: content.isEmpty ? [.text("")] : content),
                        stopReason: orderedKeys.isEmpty ? HStopReason.endTurn : HStopReason.toolUse,
                        usage: nil,
                        providerResponseID: nil)))
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }
}

// MARK: - 工具结果暂存

/// 工具执行结果暂存：适配器把带 UI 元数据（display/meta/diff）的 App 结果推进来，
/// 桥在 SDK 的 toolFinished 事件里按序取走。串行执行（parallelToolCalls=false）保证 FIFO 对齐。
actor ToolResultBox {
    private var queue: [AgentToolResult] = []

    func push(_ result: AgentToolResult) {
        queue.append(result)
    }

    func pop() -> AgentToolResult? {
        queue.isEmpty ? nil : queue.removeFirst()
    }
}

// MARK: - 工具适配器

/// 把 App 工具包成 SDK 的 AgentTool：审批走 App 策略与确认卡片，执行走 AgentToolbox。
struct AppToolAdapter: AgentTool {
    let name: String
    let description: String
    let argumentSchemaJSON: String
    let convId: String
    let box: ToolResultBox

    // Swift 5 语言模式下捕获非 Sendable 的 App 上下文只产生告警；
    // 实际执行被 SDK 的串行调度约束，不会并发触碰同一份上下文。
    nonisolated(unsafe) let ctx: AgentContext
    nonisolated(unsafe) let policy: AgentPolicy
    nonisolated(unsafe) let emit: @MainActor (AgentEvent) -> Void
    nonisolated(unsafe) let approve: @MainActor (AgentApproval) async -> AgentApprovalDecision

    var concurrency: ToolConcurrency {
        switch name {
        case "bash", "apply_patch", "write_file", "todo_write": return .exclusive
        default: return .shared
        }
    }

    func run(argumentsJSON: String, context: SwiftHarnessAgent.ToolExecutionContext) async throws -> String {
        let call = AgentToolCall(id: "call-" + UUID().uuidString.prefix(8),
                                 name: name,
                                 arguments: argumentsJSON.isEmpty ? "{}" : argumentsJSON)

        // —— 审批：与旧循环完全同一套判定（策略 + 破坏性命令强制确认）——
        let (action, resource) = policy.actionResource(call)
        var verdict = policy.classify(call)
        if case .auto = verdict, name == "bash",
           CommandRisk.isDestructive(call.string("command")) {
            verdict = .ask(reason: "破坏性命令：\(call.string("command"))", risk: .high)
        }
        switch verdict {
        case .reject(let reason):
            return "ERROR: " + reason

        case .ask(let reason, let risk):
            let approval = AgentApproval(id: UUID().uuidString,
                                         tool: name,
                                         title: title(for: call),
                                         detail: detail(for: call, reason: reason),
                                         risk: risk,
                                         convId: convId)
            await emit(.approvalRequested(approval))
            let decision = await approve(approval)
            await emit(.approvalResolved(id: approval.id, decision: decision))
            switch decision {
            case .allowOnce:
                break
            case .allowAlways:
                policy.learn(action, resource)
            case .deny(let feedback):
                let note = feedback.isEmpty ? "用户拒绝了这个操作" : "用户拒绝：\(feedback)"
                return "ERROR: " + note + "。换个做法，或者说明为什么必须这么做。"
            }

        case .auto:
            break
        }

        // —— 执行 ——
        let result = await AgentToolbox.execute(call, ctx: ctx)
        await box.push(result)
        if name == "todo_write", !ctx.todos.isEmpty {
            await emit(.planUpdated(ctx.todos))
        }
        return result.wire
    }

    private func title(for call: AgentToolCall) -> String {
        switch call.name {
        case "bash": return call.string("command")
        case "apply_patch":
            let targets = policy.patchTargets(call)
            return targets.isEmpty ? "应用补丁" : "改 \(targets.prefix(3).joined(separator: "、"))"
        case "read_file", "write_file": return call.string("path")
        case "grep": return "搜索 \(call.string("pattern"))"
        case "glob": return "搜索 \(call.string("pattern"))"
        case "list_dir": return "看目录 \(call.string("path", default: "."))"
        case "task": return "派子助手：\(call.string("description"))"
        case "todo_write": return "更新计划"
        default: return call.name
        }
    }

    private func detail(for call: AgentToolCall, reason: String) -> String {
        switch call.name {
        case "bash": return call.string("command")
        case "apply_patch":
            let lines = call.string("patch").components(separatedBy: "\n")
            return lines.prefix(40).joined(separator: "\n")
        case "write_file":
            return "\(call.string("path"))\n\n" + String(call.string("content").prefix(600))
        default: return reason
        }
    }
}

// MARK: - 会话句柄

/// 一次执行任务的句柄：消费 SDK 事件流的 Task 存在这里，stopAgent 靠它取消。
@MainActor
final class HarnessTurn {
    let task: Task<Void, Never>

    init(task: Task<Void, Never>) {
        self.task = task
    }

    func cancel() {
        task.cancel()
    }
}

// MARK: - 风险与展示（桥映射用）

/// SDK toolFinished → App 工具卡片的副标题。来自适配器推入的 App 结果；兜底按名字猜。
func synthesizeDisplay(name: String, content: String, from box: ToolResultBox) async -> AgentToolResult {
    if let saved = await box.pop() {
        return AgentToolResult(callId: "", name: name, ok: saved.ok,
                               output: content, display: saved.display,
                               meta: saved.meta, diff: saved.diff)
    }
    let firstLine = content.components(separatedBy: "\n").first.map { String($0) } ?? ""
    let display = firstLine.count > 40 ? String(firstLine.prefix(40)) + "…" : firstLine
    return AgentToolResult(callId: "", name: name, ok: !content.hasPrefix("ERROR:"),
                           output: content, display: display.isEmpty ? name : display)
}

// MARK: - 系统提示词

/// 系统提示词单独抽出来：`request/header` 快照要记它的真实长度，
/// 两处各拼一遍就会出现「日志写 300 字、实际发出去 2000 字」的假账。
enum AgentPrompts {
    static func system(profile: AIProfile, root: String, depth: Int,
                       workbench: Bool = false) -> String {
        let base = profile.systemPrompt.trimmingCharacters(in: .whitespacesAndNewlines)
        if depth > 0 {
            return """
            你是一个子助手，负责完成主助手派给你的一件具体的事。你只能读文件、搜索、执行只读命令。
            项目根目录：\(root)
            查完就用一段话给出结论：查到了什么、关键文件与行号、结论。不要写客套话。
            """
        }
        return """
        \(base.isEmpty ? "你是一个运行在 macOS「个人工作台」里的编码助手。" : base)

        # 你现在的工作方式
        你不是聊天机器人，你是**能在这台机器上真的改代码的执行者**。用户给你一个任务，
        你的目标是把它做完，而不是给建议。

        # 项目
        根目录：\(root)
        所有相对路径都相对它。不要访问它之外的任何文件。

        # 必须遵守的流程
        1. **先看再改**：用 glob / grep 定位，用 read_file 读具体行。不要凭记忆写代码，也不要猜文件内容。
        2. **先列计划**：任务超过两步时，第一件事是 todo_write 列 2–6 条；每完成一条立刻更新。
        3. **小步修改**：改代码用 apply_patch，一次改一处。不要用 write_file 覆盖已有文件。
        4. **改完必须验证**：跑编译或测试（bash）。失败就读完整报错，定位到行，再改。
           同一个错误连续修两次还不过，停下来汇报，不要乱试第三次。
        5. **汇报**：最后一轮不要再调工具，用一段话说明：
           改了哪些文件（路径 + 一句话作用）、验证命令与结果、没做完的事、风险。

        # 除了代码，你还能直接操作这个工作台
        \(workbench ? WorkbenchPrompt.section : "（用户关掉了「允许 AI 操作工作台」，只能改代码。）")

        # 边界
        - 删除文件、覆盖已有文件、git push / reset --hard 这类操作会由系统向用户确认；
          被拒绝就换个做法，不要换个写法绕过去。
        - 不要执行 `sudo`、不要改项目外的路径、不要 curl 上传本地文件。
        - 不要为了「看起来完成」而写空实现或 TODO 占位。
        """
    }
}

/// 工作台能力说明。开关关掉时这段不会进提示词——模型不该知道它有这只手。
enum WorkbenchPrompt {
    static let section = """
    用户装的是「个人工作台」App，你同时能用下面这些工具动它本身（不是改代码，是直接生效）：
    - todo_add / todo_list / todo_done：待办清单。用户说「记个待办 / 提醒我 / 我有哪些事」时用。
    - memo_write / memo_list：便签。用户说「记一下 / 备忘 / 写下来」时用便签，不要用待办。
    - system_stats：CPU / 内存 / 磁盘 / 温度 / 电量 / 最占资源的进程。问「电脑卡不卡」先读它再回答。
    - feeds_latest：订阅博主最近发了什么。问「谁更新了 / 最近有什么新视频」先读它。
    - send_message：往局域网会话发消息。**发之前先跟用户确认收件人与内容**，这是唯一会对别人可见的动作。
    - set_theme：切主题（system / light / dark）。
    - open_section：把界面切到某个栏目，让用户立刻看到结果。做完一件事顺手切过去，比让用户自己找好。

    什么时候用：用户要的是「结果」而不是「代码」时，别去 read_file 乱翻，直接调对应工具做完，再用一句话回结果。
    做完用 open_section 把界面带到能看见结果的地方。
    """
}

// MARK: - 压缩提示词（中文，自测与模型都认「信息压缩」这个标记）

/// 让压缩请求走 App 的中文交接摘要格式；MockProvider 在自测里按 system 里的
/// 「信息压缩」字样识别它。
enum AgentCompactionPrompt {
    static func build(_ input: CompactionPromptInput) -> String {
        let previous = input.previousSummary.map { "已有摘要：\n\($0)\n\n" } ?? ""
        return """
        把下面这段编码任务的对话压缩成一份交接摘要（信息压缩）。要求：
        1. 保留用户的目标与约束（逐条列）；
        2. 列出已修改/新建的文件及其作用；
        3. 列出已经验证通过的结论，以及失败或未验证的部分；
        4. 列出还没做完的事和下一步；
        5. 不要写客套话，不要重复原文，控制在 400 字以内。

        \(previous)对话：
        \(input.serializedConversation)
        """
    }
}
