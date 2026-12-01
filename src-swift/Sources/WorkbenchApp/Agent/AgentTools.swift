import Foundation

// MARK: - 工具集
//
// 工具描述（给模型看的 JSON Schema）与实现放在一起，避免「说明和实际行为漂移」。
// 工具名刻意用英文、描述用中文：模型对 name 的稳定性敏感，对描述的语言不敏感。
//
// 每个执行器只做一件事，**不做权限判断**——权限在 AgentPolicy 里，执行到这里时
// 已经确认过「可以执行」。这样安全策略只有一个入口，不会散落在各工具里。

/// 一次循环里工具需要的全部上下文。
final class AgentContext {
    let project: AgentPathGuard
    var profile: AIProfile
    /// 当前工程的待办（todo_write 维护）。
    var todos: [AgentTodo] = []
    /// 子 Agent 入口，由 AgentLoop 注入（避免工具层依赖循环本身）。
    var runSubagent: ((_ description: String, _ prompt: String, _ allowTask: Bool) async -> AgentToolResult)?
    /// 工作台工具入口（改主题 / 待办 / 便签 / 发消息…），由 AgentBridge 注入。
    /// 工具层不认识 `Store`，只认识这个闭包——所以开关与实现在 App 层收口。
    var workbench: ((AgentToolCall) async -> AgentToolResult)?
    /// 单次工具输出上限（字符）。超出就掐头留尾，避免把上下文一次撑爆。
    var outputLimit = 24_000

    init(project: AgentPathGuard, profile: AIProfile) {
        self.project = project
        self.profile = profile
    }
}

enum AgentToolbox {

    // MARK: 描述

    static func specs(allowSubagent: Bool) -> [LLMToolSpec] {
        var list: [LLMToolSpec] = [
            LLMToolSpec(name: "list_dir",
                        description: "列出目录内容（目录带 / 后缀）。用于先摸清项目结构，比逐个猜文件名可靠。",
                        parameters: obj([
                            "path": str("相对项目根目录的路径，默认 ."),
                            "depth": int("递归层数，默认 2，最大 4")
                        ], required: [])),
            LLMToolSpec(name: "read_file",
                        description: "按行读取文本文件，返回带行号的内容。改文件前必须先读，不要凭记忆写补丁。",
                        parameters: obj([
                            "path": str("相对项目根目录的文件路径"),
                            "start_line": int("起始行，从 1 开始，默认 1"),
                            "end_line": int("结束行（含）。0 表示从 start_line 起最多 400 行")
                        ], required: ["path"])),
            LLMToolSpec(name: "grep",
                        description: "在项目里按正则搜索内容，返回 文件:行号:内容。定位实现比全文浏览快得多。",
                        parameters: obj([
                            "pattern": str("正则表达式（ERE 语法）"),
                            "path": str("限定搜索的子目录或文件，默认整个项目"),
                            "include": str("只搜匹配的文件名，例如 *.swift"),
                            "max_results": int("最多返回多少条，默认 60")
                        ], required: ["pattern"])),
            LLMToolSpec(name: "glob",
                        description: "按路径通配符找文件，支持 **。例如 **/*.swift、src/**/Test*.ts。",
                        parameters: obj([
                            "pattern": str("通配符，支持 * ? **"),
                            "path": str("限定起始目录，默认项目根")
                        ], required: ["pattern"])),
            LLMToolSpec(name: "apply_patch",
                        description: """
                        用补丁修改文件，这是改代码的**首选**方式。格式严格照下面写（不要包在 ``` 里也可以）：

                        *** Begin Patch
                        *** Add File: 新文件路径
                        +第一行内容
                        +第二行内容
                        *** Update File: 已有文件路径
                        @@ 可选说明
                         上下文行（前面一个空格）
                        -要删除的行
                        +要新增的行
                        *** Delete File: 要删除的文件
                        *** End Patch

                        规则：上下文行必须与文件现有内容逐字一致（行尾空白忽略）；同一文件多处修改用多个 @@ 段；
                        不要一次改太多，改完就跑测试。
                        """,
                        parameters: obj([
                            "patch": str("完整补丁文本，从 *** Begin Patch 开始到 *** End Patch 结束")
                        ], required: ["patch"])),
            LLMToolSpec(name: "write_file",
                        description: "整篇写入文件。只用于新建文件；改已有文件请用 apply_patch，避免覆盖掉无关内容。",
                        parameters: obj([
                            "path": str("相对项目根目录的路径"),
                            "content": str("完整文件内容")
                        ], required: ["path", "content"])),
            LLMToolSpec(name: "bash",
                        description: "在项目根目录执行命令（zsh）。用于编译、跑测试、git 查看、安装依赖。只读命令直接跑，破坏性命令会先问用户。",
                        parameters: obj([
                            "command": str("要执行的命令"),
                            "timeout_ms": int("超时毫秒，默认 120000，最大 600000")
                        ], required: ["command"])),
            LLMToolSpec(name: "todo_write",
                        description: "维护这次任务的计划清单。开始干活前先列 2-6 条，做完一条立刻更新状态。用它可以让我和你都看清进度。",
                        parameters: obj([
                            "items": arr(obj([
                                "content": str("一条待办，动词开头，一句话说清"),
                                "status": enumStr(["pending", "active", "done", "blocked"], "pending 未开始 / active 进行中 / done 已完成 / blocked 卡住了")
                            ], required: ["content"]), "待办列表，按执行顺序排列")
                        ], required: ["items"]))
        ]
        // 工作台工具：开关关掉时**连描述都不下发**，模型不会去编不存在的工具。
        if WorkbenchTools.enabled {
            list.append(contentsOf: WorkbenchTools.specs())
        }
        if allowSubagent {
            list.append(LLMToolSpec(name: "task",
                                    description: "派一个子助手去独立完成一件可以隔离的事（例如「通读这个模块并总结接口」），它会自己读文件、返回结论。适合大范围调研，不适合需要连续改同一批文件的工作。",
                                    parameters: obj([
                                        "description": str("3-5 个字的任务标题"),
                                        "prompt": str("给子助手的完整指令：要查什么、看哪些目录、输出什么格式")
                                    ], required: ["description", "prompt"])))
        }
        return list
    }

    // MARK: 执行

    static func execute(_ call: AgentToolCall, ctx: AgentContext) async -> AgentToolResult {
        do {
            switch call.name {
            case "list_dir":   return try listDir(call, ctx)
            case "read_file":  return try readFile(call, ctx)
            case "grep":       return try await grep(call, ctx)
            case "glob":       return try glob(call, ctx)
            case "apply_patch":return try applyPatch(call, ctx)
            case "write_file": return try writeFile(call, ctx)
            case "bash":       return try await bash(call, ctx)
            case "todo_write": return try todoWrite(call, ctx)
            case let name where WorkbenchTools.names.contains(name):
                guard let run = ctx.workbench else {
                    return fail(call, "工作台工具不可用（当前没有注入入口）")
                }
                return await run(call)
            case "task":
                guard let run = ctx.runSubagent else {
                    return fail(call, "子助手不可用（当前层级不允许再派发）")
                }
                return await run(call.string("description", default: "子任务"), call.string("prompt"), false)
            default:
                return fail(call, AgentError.toolNotFound(call.name).localizedDescription)
            }
        } catch {
            let msg = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
            return fail(call, msg)
        }
    }

    private static func fail(_ call: AgentToolCall, _ msg: String) -> AgentToolResult {
        AgentToolResult(callId: call.id, name: call.name, ok: false,
                        output: msg, display: "失败")
    }

    // MARK: list_dir

    private static func listDir(_ call: AgentToolCall, _ ctx: AgentContext) throws -> AgentToolResult {
        let url = try ctx.project.resolve(call.string("path", default: "."))
        let depth = min(max(call.int("depth", default: 2), 1), 4)
        var lines: [String] = []
        var count = 0
        func walk(_ dir: URL, _ prefix: String, _ level: Int) {
            guard level <= depth, count < 400 else { return }
            let items = (try? FileManager.default.contentsOfDirectory(
                at: dir,
                includingPropertiesForKeys: [.isDirectoryKey],
                options: [.skipsHiddenFiles])) ?? []
            for item in items.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) {
                guard count < 400 else { return }
                let name = item.lastPathComponent
                if AgentFS.prunedDirs.contains(name) { continue }
                let isDir = (try? item.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory ?? false
                lines.append("\(prefix)\(name)\(isDir ? "/" : "")")
                count += 1
                if isDir, level < depth { walk(item, prefix + "  ", level + 1) }
            }
        }
        walk(url, "", 1)
        let rel = ctx.project.relative(url)
        let body = lines.isEmpty ? "（空目录）" : lines.joined(separator: "\n")
        return AgentToolResult(callId: call.id, name: call.name, ok: true,
                               output: "\(rel):\n\(body)",
                               display: "\(count) 项")
    }

    // MARK: read_file

    private static func readFile(_ call: AgentToolCall, _ ctx: AgentContext) throws -> AgentToolResult {
        let url = try ctx.project.resolve(call.string("path"))
        guard FileManager.default.fileExists(atPath: url.path) else {
            throw PatchError.fileMissing(ctx.project.relative(url))
        }
        let attrs = try? FileManager.default.attributesOfItem(atPath: url.path)
        let size = (attrs?[.size] as? Int) ?? 0
        if size > 2_000_000 {
            return fail(call, "文件太大（\(size / 1024) KB），请用 grep 定位或 read_file 指定行范围")
        }
        guard let text = try? String(contentsOf: url, encoding: .utf8) else {
            return fail(call, "不是 UTF-8 文本文件（可能是二进制），无法按行读取")
        }
        var rows = text.components(separatedBy: "\n")
        if rows.last == "" { rows.removeLast() }
        let start = max(call.int("start_line", default: 1), 1)
        var end = call.int("end_line", default: 0)
        if end <= 0 { end = start + 399 }
        let lo = min(start - 1, max(rows.count - 1, 0))
        let hi = min(end, rows.count)
        guard lo < hi else {
            return AgentToolResult(callId: call.id, name: call.name, ok: true,
                                   output: "（文件共 \(rows.count) 行，请求的行范围为空）",
                                   display: "空范围")
        }
        let slice = rows[lo..<hi]
        let numbered = slice.enumerated().map { "\(lo + $0.offset + 1)\t\($0.element)" }
        var out = numbered.joined(separator: "\n")
        if hi < rows.count {
            out += "\n…（共 \(rows.count) 行，还有 \(rows.count - hi) 行未显示）"
        }
        return AgentToolResult(callId: call.id, name: call.name, ok: true,
                               output: out,
                               display: "第 \(lo + 1)–\(hi) 行 / 共 \(rows.count) 行")
    }

    // MARK: grep

    private static func grep(_ call: AgentToolCall, _ ctx: AgentContext) async throws -> AgentToolResult {
        let pattern = call.string("pattern")
        guard !pattern.isEmpty else { throw AgentError.badArguments("pattern 为空") }
        let sub = call.string("path")
        let target = sub.isEmpty ? ctx.project.root.path : try ctx.project.resolve(sub).path
        let include = call.string("include")
        let maxResults = min(max(call.int("max_results", default: 60), 1), 300)

        var args = ["-rIn", "--binary-files=without-match"]
        for d in AgentFS.prunedDirs { args += ["--exclude-dir", d] }
        if !include.isEmpty { args += ["--include", include] }
        args += ["-e", pattern, target]

        let r = try await AgentShell.run("/usr/bin/grep", args,
                                        cwd: ctx.project.root,
                                        timeout: 60,
                                        env: ["LC_ALL": "en_US.UTF-8"])
        var lines = r.output.components(separatedBy: "\n").filter { !$0.isEmpty }
        // grep 的「无匹配」退出码是 1，不算错误
        if r.code == 1 && lines.isEmpty {
            return AgentToolResult(callId: call.id, name: call.name, ok: true,
                                   output: "没有匹配「\(pattern)」的内容",
                                   display: "0 处")
        }
        if r.code != 0 && lines.isEmpty {
            return fail(call, "grep 失败（退出码 \(r.code)）：\(r.output.prefix(400))")
        }
        let total = lines.count
        if lines.count > maxResults { lines = Array(lines.prefix(maxResults)) }
        // 绝对路径换成相对路径，模型更容易拿去拼下一步
        let rootPath = ctx.project.root.path
        lines = lines.map { $0.replacingOccurrences(of: rootPath + "/", with: "") }
        var out = lines.joined(separator: "\n")
        if total > maxResults { out += "\n…（共 \(total) 处，只显示前 \(maxResults) 处）" }
        return AgentToolResult(callId: call.id, name: call.name, ok: true,
                               output: out, display: "\(total) 处")
    }

    // MARK: glob

    private static func glob(_ call: AgentToolCall, _ ctx: AgentContext) throws -> AgentToolResult {
        let pattern = call.string("pattern")
        guard !pattern.isEmpty else { throw AgentError.badArguments("pattern 为空") }
        let base = try ctx.project.resolve(call.string("path", default: "."))
        let regex = try AgentGlob.regex(pattern)
        var hits: [String] = []
        let e = FileManager.default.enumerator(at: base,
                                               includingPropertiesForKeys: [.isDirectoryKey],
                                               options: [.skipsHiddenFiles])
        var guardCount = 0
        while let item = e?.nextObject() as? URL {
            guardCount += 1
            if guardCount > 200_000 { break }
            let name = item.lastPathComponent
            let isDir = (try? item.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory ?? false
            if isDir {
                if AgentFS.prunedDirs.contains(name) { e?.skipDescendants() }
                continue
            }
            let rel = ctx.project.relative(item)
            if regex.firstMatch(in: rel, range: NSRange(rel.startIndex..., in: rel)) != nil {
                hits.append(rel)
                if hits.count >= 300 { break }
            }
        }
        let sorted = hits.sorted()
        return AgentToolResult(callId: call.id, name: call.name, ok: true,
                               output: sorted.isEmpty ? "没有匹配 \(pattern) 的文件" : sorted.joined(separator: "\n"),
                               display: "\(sorted.count) 个文件")
    }

    // MARK: write_file

    private static func writeFile(_ call: AgentToolCall, _ ctx: AgentContext) throws -> AgentToolResult {
        let url = try ctx.project.resolve(call.string("path"))
        let content = call.string("content")
        let existed = FileManager.default.fileExists(atPath: url.path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(),
                                                withIntermediateDirectories: true)
        try content.write(to: url, atomically: true, encoding: .utf8)
        let rel = ctx.project.relative(url)
        let rows = content.components(separatedBy: "\n").count
        return AgentToolResult(callId: call.id, name: call.name, ok: true,
                               output: "\(existed ? "已覆盖" : "已创建") \(rel)（\(rows) 行）",
                               display: existed ? "覆盖" : "新建")
    }

    // MARK: apply_patch

    private static func applyPatch(_ call: AgentToolCall, _ ctx: AgentContext) throws -> AgentToolResult {
        var text = call.string("patch")
        if text.isEmpty { text = call.string("input") }
        guard !text.isEmpty else { throw AgentError.badArguments("patch 为空") }
        let ops = try PatchParser.parse(text)
        let applied = try PatchApplier.apply(ops, guard: ctx.project)
        let summary = "补丁已应用：\(applied.files.joined(separator: "、"))（+\(applied.added) / -\(applied.removed) 行）"
        return AgentToolResult(callId: call.id, name: call.name, ok: true,
                               output: summary + "\n" + applied.diff,
                               display: "+\(applied.added) / -\(applied.removed)",
                               meta: ["files": applied.files.joined(separator: ", "),
                                      "added": "\(applied.added)",
                                      "removed": "\(applied.removed)"],
                               diff: applied.diff)
    }

    // MARK: bash

    private static func bash(_ call: AgentToolCall, _ ctx: AgentContext) async throws -> AgentToolResult {
        let command = call.string("command")
        let timeoutMs = min(max(call.int("timeout_ms", default: 120_000), 1_000), 600_000)
        let r = try await AgentShell.run("/bin/zsh", ["-lc", command],
                                        cwd: ctx.project.root,
                                        timeout: Double(timeoutMs) / 1000.0,
                                        env: AgentShell.baseEnv)
        var out = r.output
        if out.count > ctx.outputLimit {
            let head = out.prefix(ctx.outputLimit / 3)
            let tail = out.suffix(ctx.outputLimit / 2)
            out = "\(head)\n…（输出过长，中间省略 \(out.count - head.count - tail.count) 字符）\n\(tail)"
        }
        if out.isEmpty { out = "（无输出）" }
        let ok = r.code == 0
        let header = ok ? "退出码 0 · \(String(format: "%.1fs", r.seconds))"
                        : "退出码 \(r.code) · \(String(format: "%.1fs", r.seconds))"
        return AgentToolResult(callId: call.id, name: call.name, ok: ok,
                               output: "\(header)\n\(out)",
                               display: ok ? "成功 · \(String(format: "%.1fs", r.seconds))"
                                           : "失败 · 退出码 \(r.code)",
                               meta: ["exit": "\(r.code)",
                                      "seconds": String(format: "%.1f", r.seconds)])
    }

    // MARK: todo_write

    private static func todoWrite(_ call: AgentToolCall, _ ctx: AgentContext) throws -> AgentToolResult {
        guard let raw = call.json["items"] as? [[String: Any]] else {
            throw AgentError.badArguments("items 必须是数组")
        }
        var list: [AgentTodo] = []
        for item in raw {
            guard let content = item["content"] as? String, !content.isEmpty else { continue }
            let status = AgentTodo.Status(rawValue: (item["status"] as? String) ?? "pending") ?? .pending
            list.append(AgentTodo(content: content, status: status))
        }
        guard !list.isEmpty else { throw AgentError.badArguments("items 为空") }
        ctx.todos = list
        let done = list.filter { $0.status == .done }.count
        let text = list.map { t -> String in
            let mark: String
            switch t.status {
            case .done: mark = "[x]"
            case .active: mark = "[>]"
            case .pending: mark = "[ ]"
            case .blocked: mark = "[!]"
            }
            return "\(mark) \(t.content)"
        }.joined(separator: "\n")
        return AgentToolResult(callId: call.id, name: call.name, ok: true,
                               output: "计划已更新（\(done)/\(list.count) 完成）\n\(text)",
                               display: "\(done)/\(list.count)")
    }

    // MARK: schema 小工具

    private static func str(_ desc: String) -> [String: Any] { ["type": "string", "description": desc] }
    private static func int(_ desc: String) -> [String: Any] { ["type": "integer", "description": desc] }
    private static func obj(_ props: [String: Any], required: [String]) -> [String: Any] {
        ["type": "object", "properties": props, "required": required, "additionalProperties": false]
    }
    private static func arr(_ items: [String: Any], _ desc: String) -> [String: Any] {
        ["type": "array", "description": desc, "items": items]
    }
    private static func enumStr(_ values: [String], _ desc: String) -> [String: Any] {
        ["type": "string", "description": desc, "enum": values]
    }
}

// MARK: - 文件系统小工具

enum AgentFS {
    /// 遍历时跳过的目录：它们的体积对理解代码没有帮助，只会淹没上下文。
    static let prunedDirs: Set<String> = [
        ".git", ".build", "build", "node_modules", "dist", "target", "Pods",
        "DerivedData", ".venv", "venv", "__pycache__", ".idea", ".vscode",
        ".next", ".turbo", "vendor", "coverage", ".gradle"
    ]
}

enum AgentGlob {
    /// `**` 跨目录、`*` 单层、`?` 单字符。整体锚定。
    static func regex(_ pattern: String) throws -> NSRegularExpression {
        var out = "^"
        var i = pattern.startIndex
        while i < pattern.endIndex {
            let c = pattern[i]
            if c == "*" {
                let next = pattern.index(after: i)
                if next < pattern.endIndex, pattern[next] == "*" {
                    out += ".*"
                    i = pattern.index(after: next)
                    // 吃掉紧跟的 /
                    if i < pattern.endIndex, pattern[i] == "/" { i = pattern.index(after: i) }
                    continue
                }
                out += "[^/]*"
            } else if c == "?" {
                out += "[^/]"
            } else if ".+()[]{}^$|\\".contains(c) {
                out += "\\\(c)"
            } else {
                out += String(c)
            }
            i = pattern.index(after: i)
        }
        out += "$"
        return try NSRegularExpression(pattern: out)
    }
}
