import Foundation
import SwiftUI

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
        let hooks = AgentLoop.Hooks(
            emit: { [weak self] event in
                self?.consume(event, convId: convId, log: log, sender: profile.name)
            },
            approve: { [weak self] req in
                guard let self else { return .deny("界面已关闭") }
                return await self.awaitApproval(req)
            })

        let loop = AgentLoop(profile: profile,
                             project: project,
                             policy: policy,
                             history: history,
                             conversationId: convId,
                             workbench: { [weak self] call in
                                 guard let self else {
                                     return AgentToolResult(callId: call.id, name: call.name,
                                                            ok: false, output: "界面已关闭",
                                                            display: "失败")
                                 }
                                 return await self.runWorkbenchTool(call)
                             },
                             hooks: hooks)
        agentLoops[convId] = loop
        await loop.run(userText: text)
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
