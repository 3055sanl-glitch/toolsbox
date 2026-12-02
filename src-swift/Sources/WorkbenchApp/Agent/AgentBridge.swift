import Foundation
import SwiftUI
import SwiftHarnessAgent

// MARK: - 循环 ↔ 应用 的桥
//
// AgentLoop 只吐事件、不碰日志与界面；这里把事件翻译成两件事：
//   1. 落进 AISessionLog（会话恢复与审计的事实源）
//   2. 刷新 messagesByConv（界面）
//
// 这样做的直接好处：**杀掉 App 再打开，从日志重放出来的消息序列能让任务接着跑**，
// 不依赖任何内存态。

@MainActor
final class AgentApprovalHub {
    private var continuations: [String: CheckedContinuation<AgentApprovalDecision, Never>] = [:]

    func wait(id: String) async -> AgentApprovalDecision {
        await withCheckedContinuation { cont in
            continuations[id] = cont
        }
    }

    func resolve(id: String, _ decision: AgentApprovalDecision) {
        guard let cont = continuations.removeValue(forKey: id) else { return }
        cont.resume(returning: decision)
    }

    /// App 退出/取消时把所有挂起的确认放掉，避免循环永远悬着。
    func cancelAll() {
        let all = continuations
        continuations.removeAll()
        for (_, c) in all { c.resume(returning: .deny("已取消")) }
    }
}

extension Store {

    // MARK: 入口

    func agentPolicy(convId: String, project: AgentPathGuard, mode: AgentApprovalMode) -> AgentPolicy {
        if let p = agentPolicies[convId] {
            p.mode = mode
            return p
        }
        let p = AgentPolicy(project: project, mode: mode)
        agentPolicies[convId] = p
        return p
    }

    func stopAgent(_ convId: String) {
        agentLoops[convId]?.cancel()
        approvalHub.cancelAll()
        pendingApproval = nil
    }

    func resolveApproval(_ decision: AgentApprovalDecision) {
        guard let req = pendingApproval else { return }
        pendingApproval = nil
        approvalHub.resolve(id: req.id, decision)
    }

    // MARK: 一轮任务

    /// 一轮任务 = SwiftHarnessAgent 的多步循环（vendored 运行时）驱动：
    /// 流式文本 → 工具调用（审批走 App 卡片）→ 结果回灌 → … → 最终答复。
    /// 历史从日志回放种入（initialHistory），压缩/步数上限/取消都由 SDK 循环负责。
    func runAgentTurn(_ raw: String, in convId: String, profile: AIProfile) async {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        let log = ensureAILog(convId)

        func say(_ msg: String) {
            log.append(.assistantMessage, role: "assistant", sender: profile.name, text: msg)
            rebuildAIMessages(convId)
            saveAITranscript(convId)
        }

        guard profile.ready else {
            say("还没配置好：单击通讯录里的「\(profile.name)」填上 API 地址、Key 和模型名。")
            return
        }
        guard let project = AgentPathGuard(root: profile.projectRootPath) else {
            say("""
            还没指定项目目录，执行助手没法动手。
            打开「设置 → AI 助手 → \(profile.name)」，把「项目目录」指到一个存在的文件夹即可。
            """)
            return
        }
        if isAIStreaming(convId) {
            say("还在跑上一个任务，等它结束或者点「停」。")
            return
        }

        // 历史必须在写入本次用户消息**之前**取：否则 run() 里会再 append 一次，问两遍。
        let history = log.deriveAgentHistory()

        let requestId = "req-" + UUID().uuidString.prefix(8)
        log.append(.requestHeader, role: "system", model: profile.model, requestId: requestId,
                   meta: ["baseURL": profile.baseURL,
                          "provider": LLMRegistry.provider(for: profile).id,
                          "systemPromptChars": "\(AgentPrompts.system(profile: profile, root: project.root.path, depth: 0, workbench: WorkbenchTools.enabled).count)",
                          "maxTokens": "4096",
                          "project": project.root.path,
                          "approval": profile.approvalMode.rawValue])
        log.append(.userMessage, role: "user", sender: "我", text: text,
                   messageId: "ai-" + UUID().uuidString, meta: ["from": device.deviceId])
        log.append(.turnStarted, role: "system", sender: profile.name,
                   meta: ["project": project.root.path])
        rebuildAIMessages(convId)
        saveAITranscript(convId)

        aiStreamingConvs.insert(convId)
        defer {
            aiStreamingConvs.remove(convId)
            aiDrafts[convId] = nil
            agentLoops[convId] = nil
            rebuildAIMessages(convId)
            saveAITranscript(convId)
        }

        let policy = agentPolicy(convId: convId, project: project, mode: profile.approvalMode)

        // 工具上下文：工作台工具从 Store 注入，子代理入口也在这里接。
        let ctx = AgentContext(project: project, profile: profile)
        ctx.workbench = { [weak self] call in
            guard let self else {
                return AgentToolResult(callId: call.id, name: call.name,
                                       ok: false, output: "界面已关闭",
                                       display: "失败")
            }
            return await self.runWorkbenchTool(call)
        }

        let emit: @MainActor (AgentEvent) -> Void = { [weak self] event in
            self?.consume(event, convId: convId, log: log, sender: profile.name)
        }
        let approve: @MainActor (AgentApproval) async -> AgentApprovalDecision = { [weak self] req in
            guard let self else { return .deny("界面已关闭") }
            return await self.awaitApproval(req)
        }

        let box = ToolResultBox()
        let specs = AgentToolbox.specs(allowSubagent: true)
        let adapters: [any AgentTool] = specs.map { spec in
            let schema = ((try? JSONSerialization.data(withJSONObject: spec.parameters))
                .flatMap { String(data: $0, encoding: .utf8) }) ?? "{}"
            return AppToolAdapter(name: spec.name,
                                  description: spec.description,
                                  argumentSchemaJSON: schema,
                                  convId: convId,
                                  box: box,
                                  ctx: ctx,
                                  policy: policy,
                                  emit: emit,
                                  approve: approve)
        }

        // 子助手：vendored AgentLoop 起一个只读的子循环（能力收窄，不碰工作台）。
        ctx.runSubagent = { desc, prompt, _ in
            let readTools = adapters.filter {
                ["list_dir", "read_file", "grep", "glob"].contains($0.name)
            }
            let child = AgentLoop(client: ProfileLLMClient(
                                      profile: profile,
                                      systemPrompt: AgentPrompts.system(
                                          profile: profile,
                                          root: project.root.path,
                                          depth: 1)),
                                  modelName: profile.model,
                                  tools: readTools,
                                  initialHistory: [],
                                  anchorFirstUserMessage: false,
                                  config: AgentLoopConfig(maxSteps: 16,
                                                          workingDirectory: project.root,
                                                          allowedRoots: [project.root]))
            do {
                let result = try await child.run(userInput: "子任务：\(desc)\n\n\(prompt)")
                return AgentToolResult(callId: "", name: "task", ok: true,
                                       output: result.finalText.isEmpty ? "子助手没有返回内容" : result.finalText,
                                       display: desc)
            } catch is CancellationError {
                return AgentToolResult(callId: "", name: "task", ok: false,
                                       output: "已取消", display: "取消")
            } catch {
                return AgentToolResult(callId: "", name: "task", ok: false,
                                       output: (error as? LocalizedError)?.errorDescription
                                           ?? error.localizedDescription,
                                       display: "失败")
            }
        }

        // ask 工具：AI 的澄清提问走同一张确认卡片；拒绝 = 跳过（空 selections）。
        let askHandler: AskHandler = { questions in
            let detail = questions.map { q in
                let opts = q.options.enumerated().map { "\($0 + 1). \($1)" }.joined(separator: "\n")
                return q.question + (opts.isEmpty ? "" : "\n" + opts)
            }.joined(separator: "\n\n")
            let req = AgentApproval(id: UUID().uuidString,
                                    tool: "ask",
                                    title: "AI 想先确认几件事",
                                    detail: detail.isEmpty ? "（无内容）" : detail,
                                    risk: .low,
                                    convId: convId)
            await emit(.approvalRequested(req))
            let decision = await approve(req)
            await emit(.approvalResolved(id: req.id, decision: decision))
            switch decision {
            case .allowOnce, .allowAlways:
                return questions.map { q in
                    let pick = q.recommended.flatMap { q.options.indices.contains($0) ? [q.options[$0]] : nil }
                        ?? (q.options.first.map { [$0] } ?? [])
                    return AskAnswer(id: q.id, selections: pick)
                }
            case .deny:
                return questions.map { AskAnswer(id: $0.id, selections: []) }
            }
        }

        // 压缩：预算沿用 profile 设置；提示词保持中文交接摘要格式。
        var compaction = CompactionConfig()
        let budget = max(profile.agentContextTokens, 8_000)
        compaction.modelContextWindow = budget
        compaction.reserveTokens = min(max(budget / 5, 2_000), 16_384)
        compaction.keepRecentTokens = min(max(budget / 4, 2_000), 20_000)
        compaction.promptBuilder = { AgentCompactionPrompt.build($0) }

        // 历史种入（纯对话，可压缩）；系统提示词由客户端注入，不随压缩丢失。
        let seeded: [HMessage] = AgentMessageConverter.toHarness(history)

        let agent = AgentSDK(client: ProfileLLMClient(
                                 profile: profile,
                                 systemPrompt: AgentPrompts.system(
                                     profile: profile,
                                     root: project.root.path,
                                     depth: 0,
                                     workbench: WorkbenchTools.enabled)),
                             modelName: profile.model.trimmingCharacters(in: .whitespaces),
                             tools: adapters,
                             workingDirectory: project.root,
                             allowedRoots: [project.root],
                             executionPolicy: ToolExecutionPolicy(allowedRoots: [project.root]),
                             maxSteps: 40,
                             compaction: compaction,
                             askHandler: askHandler,
                             initialHistory: seeded,
                             anchorFirstUserMessage: false)

        // 消费事件流：文本节流刷新气泡，工具卡片按 SDK 事件映射，取消映射成「已取消」。
        let consumption = Task {
            var lastFlush = Date.distantPast
            var compactedAnnounced = false
            do {
                var stream = agent.runStream(prompt: text)
                for try await event in stream {
                    switch event {
                    case .stepStarted:
                        break

                    case .textDelta(let delta):
                        // 节流：每个 token 都 rebuild 会刷爆主线程，打字卡死就是这么来的。
                        let id = aiDrafts[convId]?.id ?? ("ai-draft-" + UUID().uuidString)
                        let body = (aiDrafts[convId]?.body ?? "") + delta
                        aiDrafts[convId] = ChatMessage(id: id,
                                                       clientId: clientId,
                                                       sender: profile.name,
                                                       body: body,
                                                       createdAt: ISO8601DateFormatter().string(from: Date()),
                                                       conversationId: convId,
                                                       toDevice: nil,
                                                       fromDevice: nil)
                        if Date().timeIntervalSince(lastFlush) >= 0.12 {
                            lastFlush = Date()
                            rebuildAIMessages(convId)
                        }

                    case .reasoningDelta:
                        break   // 思考增量暂不上屏，最终回答里不混入

                    case .assistantTurn(let stepText, _):
                        // 一步文本收口：把节流攒下的气泡刷成完整步文本。
                        if !stepText.isEmpty {
                            let id = aiDrafts[convId]?.id ?? ("ai-draft-" + UUID().uuidString)
                            aiDrafts[convId] = ChatMessage(id: id,
                                                           clientId: clientId,
                                                           sender: profile.name,
                                                           body: stepText,
                                                           createdAt: ISO8601DateFormatter().string(from: Date()),
                                                           conversationId: convId,
                                                           toDevice: nil,
                                                           fromDevice: nil)
                        }
                        rebuildAIMessages(convId)

                    case .toolStarted(let use):
                        aiDrafts[convId] = nil
                        let call = AgentToolCall(id: use.id, name: use.name, arguments: use.argumentsJSON)
                        emit(.toolStarted(call, riskOf(call)))
                        rebuildAIMessages(convId)

                    case .toolFinished(let result):
                        let saved = await synthesizeDisplay(name: result.toolName,
                                                            content: result.content,
                                                            from: box)
                        let appResult = AgentToolResult(
                            callId: result.toolUseID,
                            name: result.toolName,
                            ok: result.isError ? false : saved.ok,
                            output: result.content,
                            display: result.isError ? "失败" : saved.display,
                            meta: saved.meta,
                            diff: saved.diff)
                        emit(.toolFinished(appResult))
                        rebuildAIMessages(convId)

                    case .completed(let runResult):
                        if let summary = runResult.compactionSummary?.trimmingCharacters(in: .whitespacesAndNewlines),
                           !summary.isEmpty, !compactedAnnounced {
                            compactedAnnounced = true
                            emit(.compacted(summary: summary, dropped: 0))
                        }
                        emit(.turnFinished(text: runResult.finalText, steps: runResult.steps))
                    }
                }
            } catch is CancellationError {
                emit(.failed("已取消"))
            } catch {
                let message = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
                emit(.failed(message))
            }
        }

        let turn = HarnessTurn(task: consumption)
        agentLoops[convId] = turn
        await turn.task.value
    }

    /// 与旧循环一致的风险分级（工具卡片徽标用）。
    private func riskOf(_ call: AgentToolCall) -> AgentRisk {
        if CommandRisk.isDestructive(call.string("command")) { return .high }
        switch call.name {
        case "read_file", "list_dir", "grep", "glob", "todo_write", "task", "ask": return .low
        case "apply_patch", "write_file", "bash": return .medium
        default: return .medium
        }
    }

    private func awaitApproval(_ req: AgentApproval) async -> AgentApprovalDecision {
        pendingApproval = req
        return await approvalHub.wait(id: req.id)
    }

    // MARK: 事件 → 日志 + 界面

    private func consume(_ event: AgentEvent, convId: String, log: AISessionLog, sender: String) {
        switch event {
        case .turnStarted:
            break   // 已经在 runAgentTurn 里落过

        case .textDelta(let delta):
            let id = aiDrafts[convId]?.id ?? ("ai-draft-" + UUID().uuidString)
            let body = (aiDrafts[convId]?.body ?? "") + delta
            aiDrafts[convId] = ChatMessage(id: id,
                                           clientId: clientId,
                                           sender: sender,
                                           body: body,
                                           createdAt: ISO8601DateFormatter().string(from: Date()),
                                           conversationId: convId,
                                           toDevice: nil,
                                           fromDevice: nil)
            rebuildAIMessages(convId)

        case .toolStarted(let call, let risk):
            // 开始调工具时把流式气泡收掉：后面是卡片，不是正文。
            aiDrafts[convId] = nil
            let payload: [[String: Any]] = [["id": call.id, "name": call.name, "arguments": call.arguments]]
            let json = (try? JSONSerialization.data(withJSONObject: payload))
                .flatMap { String(data: $0, encoding: .utf8) } ?? "[]"
            log.append(.assistantToolCalls, role: "assistant", sender: sender,
                       text: json, meta: ["risk": risk.rawValue])
            rebuildAIMessages(convId)

        case .toolFinished(let r):
            var meta: [String: String] = [
                "callId": r.callId,
                "ok": r.ok ? "1" : "0",
                "display": r.display
            ]
            if let diff = r.diff, !diff.isEmpty { meta["diff"] = diff }
            for (k, v) in r.meta { meta[k] = v }
            log.append(.toolResult, role: "tool", text: r.output, meta: meta)
            rebuildAIMessages(convId)

        case .planUpdated(let todos):
            agentTodos[convId] = todos
            let text = todos.map { t -> String in
                let mark: String
                switch t.status {
                case .done: mark = "- [x]"
                case .active: mark = "- [>]"
                case .pending: mark = "- [ ]"
                case .blocked: mark = "- [!]"
                }
                return "\(mark) \(t.content)"
            }.joined(separator: "\n")
            log.append(.planUpdated, role: "system", sender: sender, text: text,
                       meta: ["done": "\(todos.filter { $0.status == .done }.count)",
                              "total": "\(todos.count)"])
            rebuildAIMessages(convId)

        case .approvalRequested(let req):
            log.append(.approvalAsked, role: "system", sender: sender, text: req.detail,
                       meta: ["approvalId": req.id,
                              "tool": req.tool,
                              "title": req.title,
                              "risk": req.risk.rawValue])
            rebuildAIMessages(convId)

        case .approvalResolved(let id, let decision):
            let value: String
            switch decision {
            case .allowOnce: value = "once"
            case .allowAlways: value = "always"
            case .deny: value = "denied"
            }
            log.append(.approvalReplied, role: "system", sender: sender, text: value,
                       meta: ["approvalId": id, "decision": value])
            rebuildAIMessages(convId)

        case .compacted(let summary, let dropped):
            log.append(.contextCompacted, role: "system", sender: sender, text: summary,
                       meta: ["dropped": "\(dropped)"])
            rebuildAIMessages(convId)

        case .turnFinished(let text, let steps):
            aiDrafts[convId] = nil
            if !text.isEmpty {
                log.append(.assistantMessage, role: "assistant", sender: sender, text: text,
                           meta: ["steps": "\(steps)"])
            }
            log.append(.turnFinished, role: "system", sender: sender,
                       meta: ["steps": "\(steps)"])
            log.flush()
            rebuildAIMessages(convId)

        case .failed(let message):
            aiDrafts[convId] = nil
            log.append(.errorOccurred, role: "assistant", text: message)
            log.append(.assistantMessage, role: "assistant", sender: sender,
                       text: "⚠️ \(message)")
            log.flush()
            rebuildAIMessages(convId)
        }
    }
}
