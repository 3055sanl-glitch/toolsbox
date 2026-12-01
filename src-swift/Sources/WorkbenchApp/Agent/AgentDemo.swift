import Foundation

// MARK: - 演示会话（`--agent-demo`）
//
// 只用于验收截图：在内存里挂一个「执行助手」档案，并往它的日志里写一段真实的
// 工具事件序列（读 → 改 → 跑测试 → 被拒绝的删除 → 结论）。
//
// **不写 UserDefaults**：通讯录里不会多出一个假 AI，退出即消失。
// 日志文件会落盘（`ai-sessions/demo-agent.jsonl`），换个 profileId 就是一份新的。

@MainActor
enum AgentDemo {
    static let profileId = "demo-agent"

    static func install(into store: Store) {
        let root = makeDemoProject()

        var p = AIProfile()
        p.id = profileId
        p.name = "代码助手"
        p.baseURL = "https://api.deepseek.com"
        p.apiKey = "demo"
        p.model = "deepseek-chat"
        p.agentEnabled = true
        p.projectRootPath = root
        p.approvalMode = .autoEdit
        p.agentContextTokens = 32_000

        // 每次都重写，避免旧演示数据叠加
        AISessionLog.delete(profileId: profileId)
        let log = AISessionLog(profileId: profileId)

        log.append(.sessionCreated, meta: ["source": "demo"])
        log.append(.requestHeader, role: "system", model: p.model, requestId: "req-demo",
                   meta: ["provider": "openai-compat", "project": root, "approval": "autoEdit"])
        log.append(.userMessage, role: "user", sender: "我",
                   text: "calc.py 里的 add 好像算错了，帮我修好并用测试验证一下。",
                   messageId: "demo-u1", meta: ["from": store.device.deviceId])
        log.append(.turnStarted, role: "system", sender: p.name, meta: ["project": root])

        log.append(.planUpdated, role: "system", sender: p.name,
                   text: """
                   - [x] 找到计算器的实现
                   - [x] 修掉 add 的 bug
                   - [>] 跑测试验证
                   - [ ] 汇报改动
                   """,
                   meta: ["done": "2", "total": "4"])

        log.append(.assistantToolCalls, role: "assistant", sender: p.name,
                   text: #"[{"id":"c1","name":"glob","arguments":"{\"pattern\":\"**/*.py\"}"}]"#,
                   meta: ["risk": "low"])
        log.append(.toolResult, role: "tool", text: "calc.py\ntest_calc.py",
                   meta: ["callId": "c1", "ok": "1", "display": "2 个文件"])

        log.append(.assistantToolCalls, role: "assistant", sender: p.name,
                   text: #"[{"id":"c2","name":"read_file","arguments":"{\"path\":\"calc.py\"}"}]"#,
                   meta: ["risk": "low"])
        log.append(.toolResult, role: "tool",
                   text: """
                   1\tdef add(a, b):
                   2\t    return a - b
                   3\t
                   4\t
                   5\tdef mul(a, b):
                   6\t    return a * b
                   """,
                   meta: ["callId": "c2", "ok": "1", "display": "第 1–6 行 / 共 6 行"])

        log.append(.assistantToolCalls, role: "assistant", sender: p.name,
                   text: #"[{"id":"c3","name":"apply_patch","arguments":"{\"patch\":\"*** Begin Patch\\n*** Update File: calc.py\\n@@\\n def add(a, b):\\n-    return a - b\\n+    return a + b\\n*** End Patch\"}"}]"#,
                   meta: ["risk": "medium"])
        log.append(.toolResult, role: "tool",
                   text: "补丁已应用：calc.py（+2 / -2 行）\n~~~ 修改 calc.py（+2 / -2）",
                   meta: ["callId": "c3", "ok": "1", "display": "+2 / -2",
                          "files": "calc.py", "added": "2", "removed": "2",
                          "diff": "~~~ 修改 calc.py（+2 / -2）"])

        log.append(.assistantToolCalls, role: "assistant", sender: p.name,
                   text: #"[{"id":"c4","name":"bash","arguments":"{\"command\":\"python3 test_calc.py\"}"}]"#,
                   meta: ["risk": "medium"])
        log.append(.toolResult, role: "tool",
                   text: "退出码 0 · 0.3s\nall pass",
                   meta: ["callId": "c4", "ok": "1", "display": "成功 · 0.3s", "exit": "0"])

        // 一次被拒绝的破坏性操作：展示「不可逆」卡片
        log.append(.assistantToolCalls, role: "assistant", sender: p.name,
                   text: #"[{"id":"c5","name":"bash","arguments":"{\"command\":\"rm -rf .build && rm -rf dist\"}"}]"#,
                   meta: ["risk": "high"])
        log.append(.approvalAsked, role: "system", sender: p.name,
                   text: "rm -rf .build && rm -rf dist",
                   meta: ["approvalId": "ap1", "tool": "bash", "risk": "high",
                          "title": "rm -rf .build && rm -rf dist"])
        log.append(.approvalReplied, role: "system", sender: p.name, text: "denied",
                   meta: ["approvalId": "ap1", "decision": "denied"])
        log.append(.toolResult, role: "tool",
                   text: "用户拒绝：清目录不在这次任务范围内。换个做法，或者说明为什么必须这么做。",
                   meta: ["callId": "c5", "ok": "0", "display": "已拒绝"])

        log.append(.planUpdated, role: "system", sender: p.name,
                   text: """
                   - [x] 找到计算器的实现
                   - [x] 修掉 add 的 bug
                   - [x] 跑测试验证
                   - [x] 汇报改动
                   """,
                   meta: ["done": "4", "total": "4"])

        log.append(.assistantMessage, role: "assistant", sender: p.name,
                   text: """
                   修好了。`calc.py` 第 2 行 `add()` 原本写成了 `a - b`，改成 `a + b`。

                   **验证**：`python3 test_calc.py` → `all pass`（两处断言都过）。
                   **改动文件**：`calc.py`（+2 / -2，仅这一行）。
                   **未做**：`sub()` 还没有测试覆盖，需要的话我可以补。
                   **风险**：无 —— 只改了一行算术，没有触碰其它调用方。

                   顺带说明：你拒绝清理 `.build` 是对的，那个目录这次不需要动。
                   """,
                   meta: ["steps": "6"])
        log.append(.turnFinished, role: "system", sender: p.name, meta: ["steps": "6"])
        log.flush()

        store.aiProfiles = [p] + store.aiProfiles.filter { $0.id != profileId }
        store.aiLogs[p.convId] = log
        store.agentTodos[p.convId] = [
            AgentTodo(content: "找到计算器的实现", status: .done),
            AgentTodo(content: "修掉 add 的 bug", status: .done),
            AgentTodo(content: "跑测试验证", status: .done),
            AgentTodo(content: "汇报改动", status: .active)
        ]
        store.rebuildAIMessages(p.convId)

        // 验收用：单独看确认面板 / 配置面板
        if LaunchConfig.flag("agent-approve") {
            store.pendingApproval = AgentApproval(
                id: "demo-ap",
                tool: "bash",
                title: "rm -rf .build && rm -rf dist",
                detail: "rm -rf .build && rm -rf dist",
                risk: .high,
                convId: p.convId)
        }
        if LaunchConfig.flag("agent-settings") {
            store.beginAIEdit(profileId)
        }
    }

    /// 造一个最小可指的演示项目，只为让状态条上的路径是真的。
    private static func makeDemoProject() -> String {
        let root = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("wb-agent-demo")
        try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let calc = root.appendingPathComponent("calc.py")
        if !FileManager.default.fileExists(atPath: calc.path) {
            try? """
            def add(a, b):
                return a + b


            def mul(a, b):
                return a * b

            """.write(to: calc, atomically: true, encoding: .utf8)
        }
        return root.path
    }
}
