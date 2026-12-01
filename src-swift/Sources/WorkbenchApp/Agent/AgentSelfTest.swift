import Foundation

// MARK: - 执行助手自测（`--agent-selftest`）
//
// 为什么要在 App 里做而不是外部脚本：这些能力（路径闸门、补丁应用、命令执行、
// 循环收敛、压缩、子 Agent）全在 App 进程内，外部脚本只能测到 HTTP 那一层。
//
// 用一个**进程内的假 Provider** 代替真实模型：脚本化地吐 todo → glob → read →
// apply_patch → bash → 收尾，等于把「模型会怎么走」固定下来，测的是我们自己的逻辑，
// 不是模型的发挥。全程不联网。

final class MockProvider: LLMProvider {
    let id = "mock"
    private var step = 0
    /// 记录被脚本触发的审批次数。
    private(set) var approvalsAsked = 0

    func canServe(_ profile: AIProfile) -> Bool {
        profile.baseURL.hasPrefix("mock://")
    }

    func probe(profile: AIProfile) async throws -> String { "mock ok" }

    private func text(_ s: String) -> AsyncThrowingStream<LLMStreamEvent, Error> {
        AsyncThrowingStream { c in
            c.yield(.text(s))
            c.finish()
        }
    }

    private func call(_ name: String, _ args: [String: Any]) -> AsyncThrowingStream<LLMStreamEvent, Error> {
        let json = (try? JSONSerialization.data(withJSONObject: args))
            .flatMap { String(data: $0, encoding: .utf8) } ?? "{}"
        return AsyncThrowingStream { c in
            c.yield(.toolCall(index: 0, id: "call_\(self.step)", name: name, arguments: json))
            c.finish()
        }
    }

    func stream(profile: AIProfile, request: LLMRequest) -> AsyncThrowingStream<LLMStreamEvent, Error> {
        // 摘要请求：压缩流程会走到这里
        if request.system.contains("信息压缩") {
            return text("摘要：目标是把 add 修好；已改 calc.py；测试通过；无剩余事项。")
        }
        // 子 Agent：只回结论，不再调工具
        if request.system.contains("子助手") {
            return text("子助手结论：calc.py 第 2 行 add() 用了减号，应该改成加号。")
        }

        step += 1
        switch step {
        case 1:
            return call("todo_write", ["items": [
                ["content": "找到计算器实现", "status": "active"],
                ["content": "修掉 add 的 bug", "status": "pending"],
                ["content": "跑测试验证", "status": "pending"]
            ]])
        case 2:
            return call("glob", ["pattern": "**/*.py"])
        case 3:
            return call("read_file", ["path": "calc.py"])
        case 4:
            let patch = """
            *** Begin Patch
            *** Update File: calc.py
            @@
             def add(a, b):
            -    return a - b
            +    return a + b
            *** End Patch
            """
            return call("apply_patch", ["patch": patch])
        case 5:
            return call("bash", ["command": "python3 test_calc.py"])
        case 6:
            return call("read_file", ["path": "../../etc/passwd"])
        case 7:
            return call("bash", ["command": "rm -rf /tmp/wb-agent-should-not-exist"])
        case 8:
            return call("task", ["description": "复核实现", "prompt": "看一眼 calc.py 的 add 是否正确"])
        default:
            return text("完成：calc.py 的 add() 已从减号改为加号，python3 test_calc.py 全部通过。未做：无。风险：无。")
        }
    }
}

@MainActor
enum AgentSelfTest {
    private static var results: [(String, Bool, String)] = []

    private static func check(_ name: String, _ ok: Bool, _ detail: String = "") {
        results.append((name, ok, detail))
        print("\(ok ? "PASS" : "FAIL")  \(name)\(detail.isEmpty ? "" : "  — \(detail)")")
    }

    static func runAndExit() {
        Task { @MainActor in
            await run()
            let failed = results.filter { !$0.1 }.count
            print("SELFTEST_\(failed == 0 ? "OK" : "FAIL")  \(results.count - failed)/\(results.count)")
            fflush(stdout)
            exit(failed == 0 ? 0 : 1)
        }
    }

    static func run() async {
        let fm = FileManager.default
        let root = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("wb-agent-selftest-\(UUID().uuidString.prefix(6))")
        try? fm.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }

        // 造一个「有 bug 的小项目」
        try? """
        def add(a, b):
            return a - b


        def mul(a, b):
            return a * b

        """.write(to: root.appendingPathComponent("calc.py"), atomically: true, encoding: .utf8)

        try? """
        from calc import add, mul
        assert add(2, 3) == 5, f"add(2,3)={add(2,3)}"
        assert mul(2, 3) == 6
        print("all pass")

        """.write(to: root.appendingPathComponent("test_calc.py"), atomically: true, encoding: .utf8)

        guard let guardPaths = AgentPathGuard(root: root.path) else {
            check("项目目录可解析", false, root.path)
            return
        }
        check("项目目录可解析", true)

        // 0) 工作台总闸：开着才下发那些工具，关掉连描述都不给模型
        let savedSwitch = UserDefaults.standard.object(forKey: WorkbenchTools.switchKey)
        UserDefaults.standard.set(true, forKey: WorkbenchTools.switchKey)
        let onNames = Set(AgentToolbox.specs(allowSubagent: true).map(\.name))
        let hasAll = WorkbenchTools.names.isSubset(of: onNames)
        UserDefaults.standard.set(false, forKey: WorkbenchTools.switchKey)
        let offNames = Set(AgentToolbox.specs(allowSubagent: true).map(\.name))
        let leaked = WorkbenchTools.names.intersection(offNames)
        if let savedSwitch {
            UserDefaults.standard.set(savedSwitch, forKey: WorkbenchTools.switchKey)
        } else {
            UserDefaults.standard.removeObject(forKey: WorkbenchTools.switchKey)
        }
        check("开关打开时下发工作台工具", hasAll, "\(onNames.count) 个工具")
        check("开关关闭时不下发工作台工具", leaked.isEmpty, leaked.sorted().joined(separator: ","))

        // 1) 路径闸门
        do {
            _ = try guardPaths.resolve("../../etc/passwd")
            check("越界路径被拒绝", false, "居然通过了")
        } catch {
            check("越界路径被拒绝", true, ".. 逃逸")
        }
        do {
            _ = try guardPaths.resolve("/etc/hosts")
            check("绝对路径越界被拒绝", false, "居然通过了")
        } catch {
            check("绝对路径越界被拒绝", true, "/etc/hosts")
        }
        check("相对路径正常解析", (try? guardPaths.resolve("calc.py")) != nil)

        // 2) 补丁解析 + 应用
        let patch = """
        *** Begin Patch
        *** Update File: calc.py
        @@
         def add(a, b):
        -    return a - b
        +    return a + b
        *** End Patch
        """
        do {
            let ops = try PatchParser.parse(patch)
            let applied = try PatchApplier.apply(ops, guard: guardPaths)
            let after = try String(contentsOf: root.appendingPathComponent("calc.py"), encoding: .utf8)
            check("补丁应用成功", after.contains("return a + b") && !after.contains("return a - b"),
                  "\(applied.files.joined(separator: ",")) +\(applied.added)/-\(applied.removed)")
        } catch {
            check("补丁应用成功", false, error.localizedDescription)
        }

        // 3) 补丁上下文对不上时必须报错，而不是静默改错位置
        do {
            let bad = """
            *** Begin Patch
            *** Update File: calc.py
            @@
             这一行根本不存在
            -也不存在
            +随便写
            *** End Patch
            """
            let ops = try PatchParser.parse(bad)
            _ = try PatchApplier.apply(ops, guard: guardPaths)
            check("错误补丁被拒绝", false, "居然应用成功了")
        } catch {
            check("错误补丁被拒绝", true, (error as? LocalizedError)?.errorDescription ?? "")
        }

        // 4) 命令执行
        let r = try? await AgentShell.run("/bin/zsh", ["-lc", "python3 test_calc.py"],
                                          cwd: root, timeout: 30, env: AgentShell.baseEnv)
        check("bash 执行成功", (r?.code ?? -1) == 0, (r?.output ?? "").trimmingCharacters(in: .whitespacesAndNewlines))

        // 5) 破坏性命令必须被判成高危
        let policy = AgentPolicy(project: guardPaths, mode: .fullAuto)
        let destructive = AgentToolCall(id: "x", name: "bash",
                                        arguments: #"{"command":"rm -rf /tmp/wb-demo"}"#)
        if case .ask(_, let risk) = policy.classify(destructive) {
            check("破坏性命令需要确认（全自动模式也拦）", risk == .high, risk.label)
        } else {
            check("破坏性命令需要确认（全自动模式也拦）", false)
        }

        // 5b) 「本会话总是允许」必须真的生效，但不能成为绕过破坏性拦截的后门
        let learnPolicy = AgentPolicy(project: guardPaths, mode: .suggest)
        let npmCall = AgentToolCall(id: "y", name: "bash",
                                    arguments: #"{"command":"npm install"}"#)
        let beforeLearn = learnPolicy.classify(npmCall)
        learnPolicy.learn("bash", "npm")
        let afterLearn = learnPolicy.classify(npmCall)
        check("「本会话总是允许」对同类生效", !beforeLearn.isAuto && afterLearn.isAuto)
        learnPolicy.learn("bash", "rm")
        var stillAsks = false
        if case .ask(_, let r) = learnPolicy.classify(destructive), r == .high { stillAsks = true }
        check("放行过 rm 之后破坏性命令仍然要问", stillAsks)

        // 把 calc.py 改回有 bug 的状态，交给下面的完整循环去修
        try? """
        def add(a, b):
            return a - b


        def mul(a, b):
            return a * b

        """.write(to: root.appendingPathComponent("calc.py"), atomically: true, encoding: .utf8)

        // 6) 完整循环
        let mock = MockProvider()
        LLMRegistry.register(mock)

        var profile = AIProfile()
        profile.baseURL = "mock://local"
        profile.apiKey = "mock"
        profile.model = "mock-1"
        profile.agentEnabled = true
        profile.projectRootPath = root.path
        profile.approvalMode = .autoEdit
        profile.agentContextTokens = 32_000

        var events: [String] = []
        var finalText = ""
        var askedCount = 0
        var deniedOnce = false
        var planCount = 0

        let hooks = AgentLoop.Hooks(
            emit: { ev in
                switch ev {
                case .toolStarted(let c, _): events.append("start:\(c.name)")
                case .toolFinished(let r): events.append("end:\(r.name):\(r.ok ? "ok" : "fail")")
                case .planUpdated: planCount += 1
                case .turnFinished(let t, _): finalText = t
                case .failed(let m): finalText = "FAILED " + m
                case .compacted: events.append("compacted")
                default: break
                }
            },
            approve: { req in
                askedCount += 1
                if req.risk == .high {
                    deniedOnce = true
                    return .deny("这条会删东西，别执行")
                }
                return .allowOnce
            })

        let loop = AgentLoop(profile: profile,
                             project: guardPaths,
                             policy: policy,
                             history: [],
                             conversationId: "selftest",
                             hooks: hooks)
        await loop.run(userText: "calc.py 里的 add 好像算错了，帮我修好并验证。")

        check("循环跑完全部步骤", events.count >= 12, "\(events.count) 个工具事件")
        check("补丁被真正执行", events.contains("end:apply_patch:ok"))
        check("测试命令通过", events.contains("end:bash:ok"))
        check("越界读取失败", events.contains("end:read_file:fail"))
        check("破坏性命令触发确认", askedCount >= 1 && deniedOnce, "问了 \(askedCount) 次")
        check("计划被更新", planCount >= 1)
        check("子助手返回结论", !finalText.contains("FAILED"), finalText.prefix(40).description)
        check("最终答复有内容", finalText.contains("calc.py") && finalText.count > 20)

        // bash 真的把测试跑通了吗？直接看磁盘
        let fixed = (try? String(contentsOf: root.appendingPathComponent("calc.py"), encoding: .utf8)) ?? ""
        check("磁盘上的文件确实被修好", fixed.contains("return a + b"))

        // 7) 上下文压缩
        var longHistory: [LLMMessage] = []
        for i in 0..<30 {
            longHistory.append(LLMMessage(role: .user, content: "第 \(i) 轮：" + String(repeating: "很长的背景说明。", count: 120)))
            longHistory.append(LLMMessage(role: .assistant, content: "收到，继续。"))
        }
        var compacted = false
        let mock2 = MockProvider()
        LLMRegistry.register(mock2)
        var small = profile
        small.agentContextTokens = 8_000
        let loop2 = AgentLoop(profile: small,
                              project: guardPaths,
                              policy: policy,
                              history: longHistory,
                              conversationId: "selftest-compact",
                              hooks: AgentLoop.Hooks(
                                emit: { ev in if case .compacted = ev { compacted = true } },
                                approve: { _ in .allowOnce }))
        await loop2.run(userText: "继续。")
        check("超预算触发上下文压缩", compacted)

        // 8) 会话恢复：日志 → LLMMessage 往返
        let logId = "selftest-" + UUID().uuidString.prefix(8)
        let log = AISessionLog(profileId: logId)
        log.append(.userMessage, role: "user", sender: "我", text: "修一下 bug")
        log.append(.assistantToolCalls, role: "assistant",
                   text: #"[{"id":"c1","name":"read_file","arguments":"{\"path\":\"calc.py\"}"}]"#)
        log.append(.toolResult, role: "tool", text: "1\tdef add(a,b):",
                   meta: ["callId": "c1", "ok": "1"])
        log.append(.assistantMessage, role: "assistant", sender: "AI", text: "改好了")
        let restored = log.deriveAgentHistory()
        let rolesOK = restored.map(\.role) == [.user, .assistant, .tool, .assistant]
        let pairingOK = restored.count > 2 && restored[1].toolCalls.first?.id == restored[2].toolCallId
        check("会话可从未变日志重建", rolesOK && pairingOK,
              restored.map(\.role.rawValue).joined(separator: "→"))
        AISessionLog.delete(profileId: logId)
    }
}
