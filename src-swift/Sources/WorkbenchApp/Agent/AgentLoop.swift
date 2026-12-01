import Foundation

// MARK: - 执行循环
//
// 一次「任务」= 若干轮「模型说话 → 工具执行 → 结果回灌」，直到模型不再要工具为止。
//
// 对照 codex 的 `run_task` / opencode 的 `Session.prompt()`，我们保留三条不变式：
//
//   1. **每轮只允许一批工具调用**：拿到 tool_calls 就执行完再发下一轮，
//      不边收边执行——流还没结束时改文件，等于在模型看不到结果的情况下动手。
//   2. **工具结果必须回灌**：包括失败。模型靠错误文本自纠，吞掉报错就会反复犯同一个错。
//   3. **有硬步数上限**：40 步还没收敛就停，汇报现场（改了什么、卡在哪），
//      不无限烧 token。
//
// 循环本身不认识 UI/日志：只通过 `Hooks` 往外吐事件、要确认。

@MainActor
final class AgentLoop {
    struct Hooks {
        var emit: (AgentEvent) -> Void
        /// 需要用户拍板时调用；实现方负责挂起直到用户选择。
        var approve: (AgentApproval) async -> AgentApprovalDecision
    }

    private let profile: AIProfile
    private let project: AgentPathGuard
    private let policy: AgentPolicy
    private let hooks: Hooks
    private let depth: Int
    private let maxSteps: Int
    private let conversationId: String

    private var messages: [LLMMessage]
    private var ctx: AgentContext
    private var cancelled = false

    /// 上下文预算（token）。压缩阈值 = 预算 × 0.8。
    private let budget: Int

    init(profile: AIProfile,
         project: AgentPathGuard,
         policy: AgentPolicy,
         history: [LLMMessage],
         conversationId: String,
         depth: Int = 0,
         maxSteps: Int = 40,
         workbench: ((AgentToolCall) async -> AgentToolResult)? = nil,
         hooks: Hooks) {
        self.profile = profile
        self.project = project
        self.policy = policy
        self.messages = history
        self.conversationId = conversationId
        self.depth = depth
        self.maxSteps = maxSteps
        self.hooks = hooks
        let ctx = AgentContext(project: project, profile: profile)
        // 子 Agent 不碰工作台：它能读代码就够了，不该顺手改用户的主题或发消息。
        if depth == 0 { ctx.workbench = workbench }
        self.ctx = ctx
        self.budget = max(profile.agentContextTokens, 8_000)
        // 子 Agent：能力收窄（不能无限套娃），其余一致。
        if depth == 0 {
            ctx.runSubagent = { [weak self] desc, prompt, allowTask in
                guard let self else {
                    return AgentToolResult(callId: "", name: "task", ok: false,
                                           output: "主循环已结束", display: "失败")
                }
                return await self.spawnSubagent(description: desc, prompt: prompt, allowTask: allowTask)
            }
        }
    }

    func cancel() { cancelled = true }

    // MARK: 主流程

    func run(userText: String) async {
        messages.append(LLMMessage(role: .user, content: userText))
        hooks.emit(.turnStarted)

        for step in 1...maxSteps {
            if cancelled {
                hooks.emit(.failed("已取消"))
                return
            }

            var text = ""
            var calls: [Int: (id: String, name: String, args: String)] = [:]

            do {
                let request = LLMRequest(model: profile.model.trimmingCharacters(in: .whitespaces),
                                         system: buildSystemPrompt(),
                                         messages: messages,
                                         maxTokens: 4096,
                                         temperature: 0.2,
                                         tools: AgentToolbox.specs(allowSubagent: depth == 0),
                                         parallelToolCalls: false)
                let stream = LLMRegistry.provider(for: profile).stream(profile: profile, request: request)
                for try await event in stream {
                    if cancelled { break }
                    switch event {
                    case .text(let delta):
                        text += delta
                        hooks.emit(.textDelta(delta))
                    case .toolCall(let index, let id, let name, let args):
                        var cur = calls[index] ?? ("", "", "")
                        if let id, !id.isEmpty { cur.id = id }
                        if let name, !name.isEmpty {
                            // 多数实现只在第一片给 name；个别每片都给，用前缀判断避免拼重。
                            if cur.name.isEmpty { cur.name = name }
                            else if name != cur.name, name.hasPrefix(cur.name) { cur.name = name }
                        }
                        cur.args += args
                        calls[index] = cur
                    }
                }
            } catch {
                let msg = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
                hooks.emit(.failed(msg))
                return
            }

            let ordered = calls.keys.sorted().compactMap { key -> AgentToolCall? in
                guard let c = calls[key], !c.name.isEmpty else { return nil }
                return AgentToolCall(id: c.id.isEmpty ? "call-\(key)-\(UUID().uuidString.prefix(6))" : c.id,
                                     name: c.name,
                                     arguments: c.args.isEmpty ? "{}" : c.args)
            }

            // 没有工具调用 = 这一轮是最终答复
            if ordered.isEmpty {
                let final = text.trimmingCharacters(in: .whitespacesAndNewlines)
                hooks.emit(.turnFinished(text: final, steps: step))
                return
            }

            messages.append(LLMMessage(role: .assistant,
                                       content: text,
                                       toolCalls: ordered.map {
                                           LLMToolCall(id: $0.id, name: $0.name, arguments: $0.arguments)
                                       }))

            for call in ordered {
                if cancelled { break }
                let result = await handle(call)
                messages.append(LLMMessage(role: .tool, content: result.wire, toolCallId: call.id))
            }

            // 上下文增长到阈值就压缩，压完继续（不打断任务）
            if estimatedTokens() > Int(Double(budget) * 0.8) {
                await compact()
            }
        }

        hooks.emit(.failed(AgentError.stepLimit(maxSteps).localizedDescription))
    }

    /// 单次调用：判定 → 必要时确认 → 执行 → 播报。
    private func handle(_ call: AgentToolCall) async -> AgentToolResult {
        let (action, resource) = policy.actionResource(call)
        var verdict = policy.classify(call)

        // 高危操作如果策略说「自动」，也降级成询问：
        // 用户选的是「项目内自动」，不是「删库也自动」。
        if case .auto = verdict, action == "bash", CommandRisk.isDestructive(call.string("command")) {
            verdict = .ask(reason: "破坏性命令：\(call.string("command"))", risk: .high)
        }

        switch verdict {
        case .reject(let reason):
            let r = AgentToolResult(callId: call.id, name: call.name, ok: false,
                                    output: reason, display: "已拒绝")
            hooks.emit(.toolFinished(r))
            return r

        case .ask(let reason, let risk):
            let approval = AgentApproval(id: UUID().uuidString,
                                         tool: call.name,
                                         title: title(for: call),
                                         detail: detail(for: call, reason: reason),
                                         risk: risk,
                                         convId: conversationId)
            hooks.emit(.approvalRequested(approval))
            let decision = await hooks.approve(approval)
            hooks.emit(.approvalResolved(id: approval.id, decision: decision))
            switch decision {
            case .allowOnce:
                break
            case .allowAlways:
                policy.learn(action, resource)
            case .deny(let feedback):
                let note = feedback.isEmpty ? "用户拒绝了这个操作" : "用户拒绝：\(feedback)"
                let r = AgentToolResult(callId: call.id, name: call.name, ok: false,
                                        output: note + "。换个做法，或者说明为什么必须这么做。",
                                        display: "已拒绝")
                hooks.emit(.toolFinished(r))
                return r
            }

        case .auto:
            break
        }

        hooks.emit(.toolStarted(call, riskOf(call)))
        let result = await AgentToolbox.execute(call, ctx: ctx)
        if call.name == "todo_write", !ctx.todos.isEmpty {
            hooks.emit(.planUpdated(ctx.todos))
        }
        hooks.emit(.toolFinished(result))
        return result
    }

    private func riskOf(_ call: AgentToolCall) -> AgentRisk {
        if CommandRisk.isDestructive(call.string("command")) { return .high }
        switch call.name {
        case "read_file", "list_dir", "grep", "glob", "todo_write", "task": return .low
        case "apply_patch", "write_file", "bash": return .medium
        default: return .medium
        }
    }

    private func title(for call: AgentToolCall) -> String {
        switch call.name {
        case "bash": return call.string("command")
        case "apply_patch":
            let targets = policy.patchTargets(call)
            return targets.isEmpty ? "应用补丁" : "改 \(targets.prefix(3).joined(separator: "、"))"
        case "read_file", "write_file": return call.string("path")
        case "grep": return "搜索 \(call.string("pattern"))"
        case "glob": return call.string("pattern")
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
            let text = call.string("patch")
            let lines = text.components(separatedBy: "\n")
            return lines.prefix(40).joined(separator: "\n")
        case "write_file":
            return "\(call.string("path"))\n\n" + String(call.string("content").prefix(600))
        default: return reason
        }
    }

    // MARK: 压缩

    private func estimatedTokens() -> Int {
        // 粗算：CJK 一字一 token，其余约 4 字符一 token。比 tiktoken 差，但用于阈值判断够了，
        // 而且不需要为每种模型带一份 BPE 表。
        var cjk = 0
        var other = 0
        for m in messages {
            for ch in m.content.unicodeScalars {
                if ch.value >= 0x4E00 && ch.value <= 0x9FFF { cjk += 1 } else { other += 1 }
            }
            // 工具调用的参数也算进去
            for c in m.toolCalls { other += c.arguments.utf8.count }
        }
        return cjk + other / 4
    }

    private func compact() async {
        // 切点必须落在一条 user 消息之前：否则 tool 结果会失去对应的 tool_calls，
        // 下一轮请求会被服务端判成 400。
        var cut = 0
        for i in stride(from: messages.count - 1, through: 0, by: -1) {
            if messages[i].role == .user, messages.count - i >= 4 {
                cut = i
                break
            }
        }
        guard cut > 0 else { return }
        let old = Array(messages[0..<cut])
        let kept = Array(messages[cut...])
        let summary = await summarize(old)
        guard !summary.isEmpty else { return }
        messages = [LLMMessage(role: .user,
                               content: "（以下是这次任务此前对话的摘要，原文已省略）\n\n" + summary)] + kept
        hooks.emit(.compacted(summary: summary, dropped: old.count))
    }

    private func summarize(_ old: [LLMMessage]) async -> String {
        var transcript = ""
        for m in old {
            switch m.role {
            case .user: transcript += "\n[用户] " + m.content
            case .assistant:
                if !m.content.isEmpty { transcript += "\n[助手] " + m.content }
                for c in m.toolCalls { transcript += "\n[调用] \(c.name) \(c.arguments.prefix(400))" }
            case .tool: transcript += "\n[结果] " + m.content.prefix(600)
            case .system: continue
            }
        }
        if transcript.count > 60_000 { transcript = String(transcript.suffix(60_000)) }

        let prompt = """
        把下面这段编码任务的对话压缩成一份交接摘要。要求：
        1. 保留用户的目标与约束（逐条列）；
        2. 列出已修改/新建的文件及其作用；
        3. 列出已经验证通过的结论，以及失败或未验证的部分；
        4. 列出还没做完的事和下一步；
        5. 不要写客套话，不要重复原文，控制在 400 字以内。

        对话：
        \(transcript)
        """
        var out = ""
        do {
            let request = LLMRequest(model: profile.model.trimmingCharacters(in: .whitespaces),
                                     system: "你是一个只做信息压缩的助手，输出中文要点。",
                                     messages: [LLMMessage(role: .user, content: prompt)],
                                     maxTokens: 900,
                                     temperature: 0)
            for try await ev in LLMRegistry.provider(for: profile).stream(profile: profile, request: request) {
                if case .text(let t) = ev { out += t }
            }
        } catch {
            // 压缩失败不能拖垮主任务：退化成机械摘要
            return "（自动摘要失败，保留结构化信息）\n" + mechanicalSummary(old)
        }
        let trimmed = out.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? mechanicalSummary(old) : trimmed
    }

    /// 兜底摘要：不调模型，只把「动过哪些文件」捞出来。压缩失败时至少不丢关键事实。
    private func mechanicalSummary(_ old: [LLMMessage]) -> String {
        var files = Set<String>()
        for m in old {
            for c in m.toolCalls where c.name == "apply_patch" || c.name == "write_file" {
                if let p = LLMToolCall.object(c.arguments)["path"] as? String { files.insert(p) }
                if let patch = LLMToolCall.object(c.arguments)["patch"] as? String {
                    for line in patch.components(separatedBy: "\n") {
                        for prefix in ["*** Add File: ", "*** Update File: ", "*** Delete File: "] {
                            if line.hasPrefix(prefix) { files.insert(String(line.dropFirst(prefix.count))) }
                        }
                    }
                }
            }
        }
        return "已涉及文件：\n" + (files.isEmpty ? "（无）" : files.sorted().map { "- " + $0 }.joined(separator: "\n"))
    }

    // MARK: 子 Agent

    private func spawnSubagent(description: String, prompt: String, allowTask: Bool) async -> AgentToolResult {
        var collected = ""
        // 子 Agent 的最终文本由 turnFinished 带回；工具细节不再往主时间线塞。
        let childHooks = Hooks(emit: { ev in
            if case .turnFinished(let t, _) = ev { collected = t }
        }, approve: hooks.approve)
        let runner = AgentLoop(profile: profile,
                               project: project,
                               policy: policy,
                               history: [LLMMessage(role: .user,
                                                    content: "子任务：\(description)\n\n\(prompt)")],
                               conversationId: conversationId,
                               depth: depth + 1,
                               maxSteps: 16,
                               hooks: childHooks)
        await runner.run(userText: "开始。完成后用一段话说明你查到了什么、结论是什么。")
        return AgentToolResult(callId: "", name: "task", ok: true,
                               output: collected.isEmpty ? "子助手没有返回内容" : collected,
                               display: description)
    }

    // MARK: 系统提示词

    private func buildSystemPrompt() -> String {
        AgentPrompts.system(profile: profile, root: project.root.path,
                            depth: depth, workbench: WorkbenchTools.enabled)
    }
}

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
