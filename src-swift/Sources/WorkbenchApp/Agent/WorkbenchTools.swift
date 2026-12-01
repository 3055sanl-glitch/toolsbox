import Foundation
import SwiftUI

// MARK: - 工作台工具（AI 能直接动这个 App 自己的能力）
//
// 执行助手的工具分两层：
//   1. **项目工具**（`AgentToolbox`）：list_dir / read_file / apply_patch / bash……
//      只在一个项目目录里动文件，边界清楚。
//   2. **工作台工具**（这里）：改主题、加待办、写便签、看系统负载、发消息、查订阅、
//      切栏目。它们动的是 App 自己的状态，所以要一道显式开关
//      （设置 → AI 助手 → 允许 AI 操作工作台），关掉后这些工具**连描述都不下发**，
//      模型不会看到、也不会去编。
//
// 为什么不放进 AgentToolbox：项目工具不依赖 UI 状态，工作台工具全依赖 `Store`
// 与主线程；放一起会让 `AgentLoop` 反向依赖 App 层。

enum WorkbenchTools {

    /// 是否允许 AI 操作工作台。默认开：用户装了「执行助手」就是要它干活。
    static let switchKey = "ai.control"

    static var enabled: Bool {
        if UserDefaults.standard.object(forKey: switchKey) == nil { return true }
        return UserDefaults.standard.bool(forKey: switchKey)
    }

    static let names: Set<String> = [
        "todo_list", "todo_add", "todo_done",
        "memo_list", "memo_write",
        "system_stats", "send_message",
        "feeds_latest", "set_theme", "open_section"
    ]

    // MARK: 描述

    static func specs() -> [LLMToolSpec] {
        [
            LLMToolSpec(name: "todo_list",
                        description: "列出待办清单。默认只给未完成的；要连归档一起看就传 all=true。",
                        parameters: schema([:], required: [])),
            LLMToolSpec(name: "todo_add",
                        description: "新增一条待办。due 是截止时间，格式 2026-12-01T18:00，省略表示没有截止时间。",
                        parameters: schema([
                            "title": str("待办内容，一句话"),
                            "due": str("截止时间，ISO 本地时间如 2026-12-01T18:00；不填则无")
                        ], required: ["title"])),
            LLMToolSpec(name: "todo_done",
                        description: "把一条待办标记为完成。用标题里的关键词匹配，匹配到多条会报错让你说清楚。",
                        parameters: schema([
                            "title": str("待办标题或其中几个字")
                        ], required: ["title"])),
            LLMToolSpec(name: "memo_list",
                        description: "列出便签（按更新时间倒序），返回每条的前 80 个字。",
                        parameters: schema([:], required: [])),
            LLMToolSpec(name: "memo_write",
                        description: "写一条新便签。用户说「记一下 / 备忘 / 写个便签」时用它。",
                        parameters: schema([
                            "text": str("便签正文，可以多行"),
                            "pinned": str("true 表示置顶，默认 false")
                        ], required: ["text"])),
            LLMToolSpec(name: "system_stats",
                        description: "读本机实时资源：CPU、内存、磁盘、网络速率、温度、风扇、电量、占用最高的进程。回答「电脑卡不卡」这类问题前先调它。",
                        parameters: schema([:], required: [])),
            LLMToolSpec(name: "send_message",
                        description: "在局域网会话里发一条消息。to 传联系人或群名（可只写一部分），会话不存在会报错并列出可用会话。这条会先让用户确认。",
                        parameters: schema([
                            "to": str("联系人 / 群名称，支持部分匹配"),
                            "text": str("消息正文")
                        ], required: ["to", "text"])),
            LLMToolSpec(name: "feeds_latest",
                        description: "看订阅的博主最近发了什么（标题、作者、平台、时间）。回答「谁更新了」先调它。",
                        parameters: schema([
                            "limit": str("返回条数，默认 10，最多 30")
                        ], required: [])),
            LLMToolSpec(name: "set_theme",
                        description: "切换整个 App 的主题：system（跟随系统）/ light（白天）/ dark（黑夜）。切换立即生效。",
                        parameters: schema([
                            "mode": str("system / light / dark")
                        ], required: ["mode"])),
            LLMToolSpec(name: "open_section",
                        description: "把界面切到某个栏目，方便用户直接看到结果。section 取 home / collaborate / entertainment / tools / settings；tools 可再带 page=todo|memo|transfer|monitor；entertainment 可再带 seg=feeds|watch。",
                        parameters: schema([
                            "section": str("home / collaborate / entertainment / tools / settings"),
                            "page": str("tools 下的页面：todo / memo / transfer / monitor"),
                            "seg": str("entertainment 下的分段：feeds / watch")
                        ], required: ["section"]))
        ]
    }

    // MARK: schema 小工具

    private static func str(_ desc: String) -> [String: Any] { ["type": "string", "description": desc] }

    private static func schema(_ props: [String: Any], required: [String]) -> [String: Any] {
        ["type": "object", "properties": props, "required": required, "additionalProperties": false]
    }
}

// MARK: - 执行

extension Store {

    /// 跑一个工作台工具。所有分支都在主线程（Store 是 @MainActor），
    /// 因为它们要读写 `@Published` 状态或直接改界面。
    func runWorkbenchTool(_ call: AgentToolCall) async -> AgentToolResult {
        func ok(_ text: String, _ display: String) -> AgentToolResult {
            AgentToolResult(callId: call.id, name: call.name, ok: true, output: text, display: display)
        }
        func bad(_ text: String) -> AgentToolResult {
            AgentToolResult(callId: call.id, name: call.name, ok: false, output: text, display: "失败")
        }

        guard WorkbenchTools.enabled else {
            return bad("用户关闭了「允许 AI 操作工作台」，这个能力现在不可用。可以提示用户去设置里打开。")
        }

        switch call.name {

        // MARK: 待办

        case "todo_list":
            let all = (call.string("all") == "true")
            await TodoCache.warm(store: self)
            let list = TodoCache.items.filter { all || !$0.done }
            guard !list.isEmpty else {
                return ok(all ? "待办是空的。" : "没有未完成的待办。", "0 条")
            }
            let lines = list.prefix(40).map { t -> String in
                let due = (t.due?.isEmpty == false) ? " · 截止 \(shortTime(t.due!))" : ""
                return "- \(t.done ? "[已完成]" : "[ ]") \(t.title)\(due)"
            }
            return ok("共 \(list.count) 条：\n" + lines.joined(separator: "\n"), "\(list.count) 条")

        case "todo_add":
            let title = call.string("title").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !title.isEmpty else { return bad("title 不能为空") }
            let rawDue = call.string("due").trimmingCharacters(in: .whitespacesAndNewlines)
            let due = rawDue.isEmpty ? nil : rawDue
            do {
                let _: TodoItem = try await apiCall("/api/todos", method: "POST",
                                                    json: TodoCreateReq(title: title, due: due,
                                                                        sort: Date().timeIntervalSince1970))
                await refreshTodos()
                return ok("已加待办：\(title)\(due.map { "，截止 \($0)" } ?? "")", "已加 1 条")
            } catch {
                return bad("加待办失败：\(msg(error))")
            }

        case "todo_done":
            let key = call.string("title").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !key.isEmpty else { return bad("title 不能为空") }
            await TodoCache.warm(store: self)
            let hits = TodoCache.items.filter { !$0.done && $0.title.contains(key) }
            if hits.isEmpty {
                return bad("没有标题包含「\(key)」的未完成待办。先用 todo_list 看看有哪些。")
            }
            if hits.count > 1 {
                let names = hits.prefix(6).map(\.title).joined(separator: " / ")
                return bad("匹配到 \(hits.count) 条：\(names)。说清楚是哪一条。")
            }
            let target = hits[0]
            do {
                // updated_at 是乐观锁的版本号：必须回传「刚才读到的那一版」，
                // 传当前时间会被后端判成 stale 直接拒绝（自检里就栽在这）。
                var req = TodoPatchReq(updatedAt: target.updatedAt)
                req.done = true
                let _: TodoItem = try await apiCall("/api/todos/\(target.id)", method: "PATCH", json: req)
                await refreshTodos()
                return ok("已勾掉：\(target.title)", "已完成")
            } catch {
                return bad("勾选失败：\(msg(error))")
            }

        // MARK: 便签

        case "memo_list":
            let list = MemoStore.shared.memos
            guard !list.isEmpty else { return ok("还没有便签。", "0 条") }
            let lines = list.prefix(30).map { m -> String in
                let head = m.text.replacingOccurrences(of: "\n", with: " ")
                return "- \(m.pinned ? "[置顶] " : "")\(head.prefix(80))"
            }
            return ok("共 \(list.count) 条便签：\n" + lines.joined(separator: "\n"), "\(list.count) 条")

        case "memo_write":
            let text = call.string("text").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { return bad("text 不能为空") }
            var memo = Memo()
            memo.text = text
            memo.pinned = call.string("pinned") == "true"
            MemoStore.shared.add(memo)
            return ok("已写便签：\(text.prefix(40))\(text.count > 40 ? "…" : "")", "已写 1 条")

        // MARK: 系统

        case "system_stats":
            let m = SystemMonitor.shared
            var parts: [String] = []
            parts.append("CPU \(pct(m.cpu))（\(m.cores) 核，用户 \(pct(m.userCPU)) / 系统 \(pct(m.sysCPU))）")
            if m.memoryTotal > 0 {
                parts.append("内存 \(bytes(m.memoryUsed)) / \(bytes(m.memoryTotal))（\(pct(Double(m.memoryUsed) / Double(m.memoryTotal)))）")
            }
            if m.diskTotal > 0 {
                parts.append("磁盘 \(bytes(m.diskUsed)) / \(bytes(m.diskTotal))（\(pct(Double(m.diskUsed) / Double(m.diskTotal)))）")
            }
            if let g = m.gpu { parts.append("GPU \(pct(g))") }
            if let t = m.cpuTemp { parts.append("CPU 温度 \(String(format: "%.0f", t))°C") }
            if let b = m.battery { parts.append("电量 \(b.percent)%\(b.charging ? "（充电中）" : "")") }
            parts.append("网络 ↓\(rate(m.netInRate)) ↑\(rate(m.netOutRate))")
            if let la = m.loadAverage {
                parts.append(String(format: "负载 %.2f / %.2f / %.2f", la.one, la.five, la.fifteen))
            }
            if !m.topProcesses.isEmpty {
                let top = m.topProcesses.prefix(5)
                    .map { "\($0.name) \(String(format: "%.1f", $0.cpu))%" }
                    .joined(separator: "、")
                parts.append("占用最高：\(top)")
            }
            return ok(parts.joined(separator: "\n"), "已读")

        // MARK: 消息

        case "send_message":
            let to = call.string("to").trimmingCharacters(in: .whitespacesAndNewlines)
            let text = call.string("text").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !to.isEmpty, !text.isEmpty else { return bad("to 和 text 都不能为空") }
            let hits = conversations.filter { $0.title.contains(to) }
            if hits.isEmpty {
                let names = conversations.prefix(8).map(\.title).joined(separator: " / ")
                return bad("没有叫「\(to)」的会话。现有会话：\(names.isEmpty ? "（无）" : names)")
            }
            if hits.count > 1 {
                return bad("「\(to)」匹配到多个会话：\(hits.map(\.title).joined(separator: " / "))，说清楚发给哪个。")
            }
            await sendMessage(text, in: hits[0].id)
            return ok("已发到「\(hits[0].title)」：\(text)", "已发送")

        // MARK: 订阅

        case "feeds_latest":
            let limit = min(max(call.int("limit", default: 10), 1), 30)
            let feeds = FeedsStore.shared
            if feeds.items.isEmpty {
                return ok("订阅缓存是空的。可以在「娱乐 → 订阅」里添加博主主页。", "0 条")
            }
            let lines = feeds.items.prefix(limit).map { item -> String in
                "- [\(item.platform.label)] \(item.author)：\(item.title)（\(item.publishedAt.prefix(16))）"
            }
            return ok("最近 \(min(limit, feeds.items.count)) 条：\n" + lines.joined(separator: "\n"),
                      "\(min(limit, feeds.items.count)) 条")

        // MARK: 界面

        case "set_theme":
            let raw = call.string("mode").lowercased()
            guard let mode = AppearanceMode(rawValue: raw) else {
                return bad("mode 只能是 system / light / dark")
            }
            UserDefaults.standard.set(mode.rawValue, forKey: AppearanceMode.storageKey)
            mode.apply()
            return ok("主题已切到「\(mode.label)」", mode.label)

        case "open_section":
            let section = call.string("section").lowercased()
            guard let tab = RailTab.parse(section) else {
                return bad("section 只能是 home / collaborate / entertainment / tools / settings")
            }
            NotificationCenter.default.post(name: .switchTab, object: tab)
            var extra = ""
            if let page = MiniPage(rawValue: call.string("page")), tab == .tools {
                NotificationCenter.default.post(name: .openMiniPage, object: page)
                extra = " · \(page.label)"
            }
            return ok("已切到「\(tab.label)\(extra)」", tab.label)

        default:
            return bad("未知的工作台工具：\(call.name)")
        }
    }

    // MARK: 小工具

    private func refreshTodos() async {
        guard let list: [TodoItem] = try? await apiCall("/api/todos") else { return }
        TodoCache.items = list
        TodoCache.loaded = true
        TodoReminder.shared.reschedule(list)
    }

    private func msg(_ error: Error) -> String {
        (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
    }

    private func nowISO() -> String {
        ISO8601DateFormatter().string(from: Date())
    }

    private func shortTime(_ raw: String) -> String {
        // 后端给的是 RFC3339；界面上只要「12-01 18:00」。
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        var date = f.date(from: raw)
        if date == nil {
            f.formatOptions = [.withInternetDateTime]
            date = f.date(from: raw)
        }
        guard let date else { return raw }
        let out = DateFormatter()
        out.locale = Locale(identifier: "zh_CN")
        out.dateFormat = "M-d HH:mm"
        return out.string(from: date)
    }

    private func pct(_ v: Double) -> String {
        String(format: "%.0f%%", v * 100)
    }

    private func bytes(_ v: UInt64) -> String {
        let f = ByteCountFormatter()
        f.countStyle = .memory
        return f.string(fromByteCount: Int64(v))
    }

    private func rate(_ v: Double) -> String {
        let f = ByteCountFormatter()
        f.countStyle = .binary
        return f.string(fromByteCount: Int64(max(v, 0))) + "/s"
    }
}

// MARK: - 端到端自检（--wb-selftest）
//
// 工具「接上了」不等于「跑得通」：specs 里多一行谁都会，真正容易坏的是
// Store 侧的分支（键名、编码、主线程）。这里用真的 Store 跑一遍，
// 每个工具都断言「ok == true」且结果里能看到刚刚写进去的东西。

extension Store {

    func runWorkbenchSelfCheck() async {
        var pass = 0
        var fail = 0

        // 与 AgentSelfTest 保持同一种输出格式，方便 grep。
        func log(_ ok: Bool, _ name: String, _ detail: String = "") {
            if ok { pass += 1 } else { fail += 1 }
            print("\(ok ? "PASS" : "FAIL")  \(name)\(detail.isEmpty ? "" : "  — \(detail)")")
            fflush(stdout)
        }

        // 1) 系统资源
        var r = await runWorkbenchTool(AgentToolCall(id: "wb1", name: "system_stats", arguments: "{}"))
        log(r.ok && r.output.contains("CPU"), "system_stats 读到 CPU", r.output.prefix(60).description)

        // 2) 待办：加 → 列 → 勾
        let title = "自检待办 \(Int(Date().timeIntervalSince1970))"
        let addArgs = "{\"title\":\"\(title)\"}"
        r = await runWorkbenchTool(AgentToolCall(id: "wb2", name: "todo_add", arguments: addArgs))
        log(r.ok, "todo_add 新增成功", r.output)

        r = await runWorkbenchTool(AgentToolCall(id: "wb3", name: "todo_list", arguments: "{}"))
        log(r.ok && r.output.contains(title), "todo_list 能看到刚加的")

        r = await runWorkbenchTool(AgentToolCall(id: "wb4", name: "todo_done", arguments: addArgs))
        log(r.ok, "todo_done 勾掉成功", r.output)

        // 自检不能留垃圾：按**精确标题**删掉刚造的那一条（不要用包含匹配，
        // 曾因为一把扫「自检」二字把用户自己的便签一起清了）。
        var cleanedTodo = false
        if let list: [TodoItem] = try? await apiCall("/api/todos") {
            if let mine = list.first(where: { $0.title == title }) {
                let _: EmptyData? = try? await apiCall("/api/todos/\(mine.id)", method: "DELETE")
                cleanedTodo = true
            }
        }
        await refreshTodos()
        log(cleanedTodo, "自检待办已清理")

        // 3) 便签
        let memoText = "自检便签 \(Int(Date().timeIntervalSince1970))"
        r = await runWorkbenchTool(AgentToolCall(id: "wb5", name: "memo_write",
                                                 arguments: "{\"text\":\"\(memoText)\"}"))
        log(r.ok, "memo_write 写入成功", r.output)

        r = await runWorkbenchTool(AgentToolCall(id: "wb6", name: "memo_list", arguments: "{}"))
        log(r.ok && r.output.contains(memoText), "memo_list 能看到刚写的")

        // 同理：只删正文完全等于刚写的那一条。
        let mine = MemoStore.shared.memos.filter { $0.text == memoText }
        mine.forEach { MemoStore.shared.delete($0) }
        log(!mine.isEmpty, "自检便签已清理")

        // 4) 主题：切过去再切回来
        let before = UserDefaults.standard.string(forKey: AppearanceMode.storageKey) ?? "system"
        r = await runWorkbenchTool(AgentToolCall(id: "wb7", name: "set_theme",
                                                 arguments: "{\"mode\":\"light\"}"))
        let switched = r.ok && UserDefaults.standard.string(forKey: AppearanceMode.storageKey) == "light"
        UserDefaults.standard.set(before, forKey: AppearanceMode.storageKey)
        AppearanceMode(rawValue: before)?.apply()
        log(switched, "set_theme 真的改了主题")

        // 5) 订阅（可能空，但必须 ok）
        r = await runWorkbenchTool(AgentToolCall(id: "wb8", name: "feeds_latest",
                                                 arguments: "{\"limit\":\"3\"}"))
        log(r.ok, "feeds_latest 可读", r.output.prefix(40).description)

        // 6) 发消息：不存在的收件人必须优雅失败（不是崩溃、不是假装成功）
        r = await runWorkbenchTool(AgentToolCall(id: "wb9", name: "send_message",
                                                 arguments: "{\"to\":\"不存在的联系人\",\"text\":\"x\"}"))
        log(!r.ok, "send_message 对不存在的会话报错而不是瞎发", r.output.prefix(40).description)

        // 7) 栏目切换
        r = await runWorkbenchTool(AgentToolCall(id: "wb10", name: "open_section",
                                                 arguments: "{\"section\":\"entertainment\",\"seg\":\"watch\"}"))
        log(r.ok, "open_section 切到娱乐")

        // 8) 总闸关掉后必须拒绝
        UserDefaults.standard.set(false, forKey: WorkbenchTools.switchKey)
        r = await runWorkbenchTool(AgentToolCall(id: "wb11", name: "system_stats", arguments: "{}"))
        let blocked = !r.ok
        UserDefaults.standard.set(true, forKey: WorkbenchTools.switchKey)
        log(blocked, "总闸关闭时工具被拒绝")

        print("SELFTEST_WB  pass=\(pass) fail=\(fail)")
        fflush(stdout)
        exit(fail == 0 ? 0 : 1)
    }
}
