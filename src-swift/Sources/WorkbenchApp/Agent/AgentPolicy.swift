import Foundation

// MARK: - 项目边界
//
// codex 用 Seatbelt（macOS sandbox-exec）在内核层限制可写路径，我们没有那层，
// 所以把「项目目录内」做成**解析期硬拒绝**：任何路径先解析成绝对路径（含 ../ 折叠、
// 符号链接展开），再判断是否在根目录下，不在就直接 reject——连确认的机会都不给。
//
// 这不是等价替代：bash 里的命令仍然能写项目外的文件（我们只能按命令字符串做启发式识别，
// 见 `CommandRisk`）。真正的隔离需要 sandbox-exec，留作后续。

struct AgentPathGuard {
    /// 已标准化 + 展开符号链接的项目根。
    let root: URL

    init?(root raw: String) {
        var s = raw.trimmingCharacters(in: .whitespaces)
        if s.isEmpty { return nil }
        if s.hasPrefix("~") {
            s = (s as NSString).expandingTildeInPath
        }
        let url = URL(fileURLWithPath: s, isDirectory: true)
            .standardizedFileURL
            .resolvingSymlinksInPath()
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        self.root = url
    }

    /// 相对路径按根目录解析；绝对路径原样，但必须仍在根内。
    func resolve(_ raw: String) throws -> URL {
        let trimmed = raw.trimmingCharacters(in: .whitespaces)
        let candidate: URL
        if trimmed.hasPrefix("~") {
            candidate = URL(fileURLWithPath: (trimmed as NSString).expandingTildeInPath)
        } else if trimmed.hasPrefix("/") {
            candidate = URL(fileURLWithPath: trimmed)
        } else {
            candidate = root.appendingPathComponent(trimmed)
        }
        // 对不存在的文件，resolvingSymlinksInPath 会解析已存在的前缀，够用。
        let resolved = candidate.standardizedFileURL.resolvingSymlinksInPath()
        guard isInside(resolved) else { throw AgentError.outsideProject(raw) }
        return resolved
    }

    func isInside(_ url: URL) -> Bool {
        let rootPath = root.path.hasSuffix("/") ? root.path : root.path + "/"
        let p = url.path
        return p == root.path || p.hasPrefix(rootPath)
    }

    /// 给模型看/给界面显示的短路径。根目录本身显示为 `.`。
    func relative(_ url: URL) -> String {
        let base = root.path.hasSuffix("/") ? root.path : root.path + "/"
        guard url.path.hasPrefix(base) else { return url.path }
        let r = String(url.path.dropFirst(base.count))
        return r.isEmpty ? "." : r
    }

    func relative(_ raw: String) -> String {
        (try? resolve(raw)).map { relative($0) } ?? raw
    }
}

// MARK: - 权限规则
//
// 照抄 opencode 的 `Rule { action, resource, effect }` 模型（packages/core/src/permission/policy.ts）：
// 通配符匹配、**后匹配者优先**、没有规则命中时默认 ask。
// 比它少的只有两样：没有多 agent 分层，没有存盘的 saved rules（我们存在内存，重启即失效）。

enum AgentEffect: String {
    case allow, ask, deny
}

struct AgentRule {
    let action: String
    let resource: String
    let effect: AgentEffect

    static func allow(_ action: String, _ resource: String = "*") -> AgentRule {
        AgentRule(action: action, resource: resource, effect: .allow)
    }
    static func ask(_ action: String, _ resource: String = "*") -> AgentRule {
        AgentRule(action: action, resource: resource, effect: .ask)
    }
    static func deny(_ action: String, _ resource: String = "*") -> AgentRule {
        AgentRule(action: action, resource: resource, effect: .deny)
    }
}

/// 确认强度。默认「项目内自动执行，破坏性操作确认」。
enum AgentApprovalMode: String, CaseIterable {
    /// 每一步改动都问。
    case suggest
    /// 项目内读写/构建自动，破坏性操作问。
    case autoEdit
    /// 除破坏性操作外全自动。
    case fullAuto

    var label: String {
        switch self {
        case .suggest: return "每步确认"
        case .autoEdit: return "项目内自动"
        case .fullAuto: return "全自动"
        }
    }

    var hint: String {
        switch self {
        case .suggest: return "读文件也要确认，最安全但打断最多"
        case .autoEdit: return "项目目录内读写与跑测试不问，删除/覆盖/git 推送前确认"
        case .fullAuto: return "只拦真正的破坏性命令（rm -rf、git push --force 等）"
        }
    }
}

/// 命令风险分级：决定要不要打断。
///
/// 这里全部是**字符串启发式**，不是沙箱。目的是「别在用户不知情时删东西」，
/// 不是「保证绝对安全」。真隔离要靠 sandbox-exec，见文件头注释。
enum CommandRisk {
    /// 明确只读：看一眼就行。
    static let readOnlyHeads: Set<String> = [
        "ls", "cat", "head", "tail", "wc", "grep", "rg", "find", "fd", "pwd", "echo",
        "which", "whoami", "date", "file", "stat", "du", "df", "tree", "sort", "uniq",
        "diff", "cmp", "xxd", "md5", "shasum", "swift", "xcodebuild", "node", "npm",
        "python3", "pip3", "cargo", "go", "git", "jq", "sed", "awk", "tr", "cut", "basename", "dirname"
    ]

    /// 明确破坏性：即便全自动也要问。
    static let destructivePatterns: [String] = [
        "rm -rf", "rm -fr", "rm -r", "rm -f", "rmdir", "shred", "truncate",
        "git reset --hard", "git clean -", "git push", "git checkout --", "git restore",
        "git rebase", "git branch -D", "git filter-branch",
        "sudo", "dd if=", "mkfs", "chmod -R", "chown -R", "kill -9", "pkill",
        ":>", "> /dev/sd", "mv "
    ]

    /// 只读子命令（`git status` 是只读，`git push` 不是）。
    static func isReadOnly(_ command: String) -> Bool {
        let c = command.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !c.isEmpty else { return false }
        // 有重定向/管道到文件、有命令替换，一律不算只读。
        if c.contains(">") || c.contains(">>") { 
            // `2>&1` 这种只是合并流，不影响只读性
            let stripped = c.replacingOccurrences(of: "2>&1", with: "")
            if stripped.contains(">") { return false }
        }
        if c.contains("$(") || c.contains("`") { return false }
        if c.contains("&&") || c.contains(";") || c.contains("||") {
            // 复合命令：每一段都得只读
            return c.split(whereSeparator: { $0 == "&" || $0 == ";" || $0 == "|" })
                .allSatisfy { isReadOnly(String($0)) }
        }
        let parts = c.split(separator: " ").map(String.init)
        guard let head = parts.first else { return false }
        guard readOnlyHeads.contains(head) else { return false }
        // git 只有部分子命令是只读
        if head == "git" {
            guard parts.count > 1 else { return false }
            let sub = parts[1]
            let readOnlyGit: Set<String> = ["status", "diff", "log", "show", "branch", "remote",
                                            "rev-parse", "describe", "blame", "ls-files", "config"]
            if sub == "branch", parts.contains(where: { $0 == "-D" || $0 == "-d" }) { return false }
            if sub == "config", parts.contains("--global") { return false }
            return readOnlyGit.contains(sub)
        }
        // npm/cargo/swift 只有查询类只读
        if head == "npm" { return parts.count > 1 && ["ls", "list", "view", "outdated"].contains(parts[1]) }
        if head == "cargo" { return parts.count > 1 && ["tree", "metadata"].contains(parts[1]) }
        if head == "swift" { return parts.count > 1 && ["--version", "-version", "package"].contains(parts[1]) }
        if head == "xcodebuild" { return parts.contains("-showBuildSettings") || parts.contains("-list") }
        if head == "sed" || head == "awk" {
            // sed -i 会写文件
            return !parts.contains(where: { $0.hasPrefix("-i") })
        }
        return true
    }

    static func isDestructive(_ command: String) -> Bool {
        let c = command.lowercased()
        return destructivePatterns.contains { c.contains($0) }
    }

    /// 命令里是否出现项目目录之外的绝对路径（写出去就出界了）。粗糙但有用。
    static func touchesOutside(_ command: String, root: URL) -> String? {
        let tokens = command.split(whereSeparator: { " \t\n\"'`;|&()<>".contains($0) })
        for t in tokens {
            let s = String(t)
            guard s.hasPrefix("/") || s.hasPrefix("~/") || s.hasPrefix("$HOME") else { continue }
            let expanded = s.hasPrefix("~") ? (s as NSString).expandingTildeInPath : s
            guard expanded.hasPrefix("/") else { continue }
            let url = URL(fileURLWithPath: expanded).standardizedFileURL
            let rootPath = root.path.hasSuffix("/") ? root.path : root.path + "/"
            if url.path != root.path && !url.path.hasPrefix(rootPath) {
                // /dev/null、/tmp 是常规输出目标，放行
                if url.path.hasPrefix("/dev/") || url.path == "/tmp" || url.path.hasPrefix("/tmp/") { continue }
                return expanded
            }
        }
        return nil
    }
}

// MARK: - 策略
//
// 输入一次调用，输出「自动 / 问 / 拒」。所有判断集中在这里，
// 工具实现里不再出现任何权限逻辑——改安全策略只改一个文件。

final class AgentPolicy {
    let guardPaths: AgentPathGuard
    var mode: AgentApprovalMode
    /// 用户在「以后都允许」时学到的规则；只活在内存，重启失效（避免悄悄放宽）。
    var learned: [AgentRule] = []

    init(project: AgentPathGuard, mode: AgentApprovalMode) {
        self.guardPaths = project
        self.mode = mode
    }

    // MARK: 动作 / 资源

    /// 把一次调用翻译成 (action, resource)。resource 一律是项目内相对路径或命令首词。
    func actionResource(_ call: AgentToolCall) -> (String, String) {
        switch call.name {
        case "read_file", "list_dir", "grep", "glob":
            return ("read", normalizedPath(call))
        case "write_file":
            return ("write", normalizedPath(call))
        case "apply_patch":
            return ("edit", patchTargets(call).first ?? ".")
        case "bash":
            let cmd = call.string("command")
            return ("bash", cmd.split(separator: " ").first.map(String.init) ?? cmd)
        case "todo_write", "task":
            return (call.name, "*")
        case let name where WorkbenchTools.names.contains(name):
            return ("workbench", name)
        default:
            return (call.name, "*")
        }
    }

    private func normalizedPath(_ call: AgentToolCall) -> String {
        let raw = call.string("path")
        if raw.isEmpty { return "." }
        return guardPaths.relative(raw)
    }

    /// 补丁里出现的所有文件（用于「是否越界」与「是否删除」的判定）。
    func patchTargets(_ call: AgentToolCall) -> [String] {
        let text = call.string("patch") + call.string("input")
        guard !text.isEmpty else { return [] }
        var out: [String] = []
        for line in text.split(separator: "\n") {
            let s = line.trimmingCharacters(in: .whitespaces)
            for prefix in ["*** Add File: ", "*** Update File: ", "*** Delete File: ", "*** Move to: "] {
                if s.hasPrefix(prefix) {
                    let p = String(s.dropFirst(prefix.count)).trimmingCharacters(in: .whitespaces)
                    if !p.isEmpty { out.append(p) }
                }
            }
        }
        return out
    }

    // MARK: 判定

    func classify(_ call: AgentToolCall) -> AgentVerdict {
        switch call.name {
        case "todo_write":
            return .auto

        // 工作台工具：改本机状态，不碰项目文件，默认自动执行。
        // 唯一会「被别人看见」的是发消息，必须先问一句。
        case "send_message":
            return .ask(reason: "给「\(call.string("to"))」发消息：\(call.string("text"))", risk: .high)

        case let name where WorkbenchTools.names.contains(name):
            return .auto

        case "read_file", "list_dir", "grep", "glob":
            if let v = explicitVerdict("read", normalizedPath(call)) { return v }
            // 越界直接拒
            if let v = outsideCheck(call) { return v }
            return mode == .suggest ? .ask(reason: "读取 \(normalizedPath(call))", risk: .low) : .auto

        case "write_file":
            return classifyWrite(call)

        case "apply_patch":
            return classifyPatch(call)

        case "bash":
            return classifyBash(call)

        case "task":
            return .auto

        default:
            return .ask(reason: "未知工具 \(call.name)", risk: .high)
        }
    }

    /// 学到的规则优先（后加的覆盖先加的）。
    private func explicitVerdict(_ action: String, _ resource: String) -> AgentVerdict? {
        for rule in learned.reversed() {
            guard AgentWildcard.match(action, rule.action),
                  AgentWildcard.match(resource, rule.resource, ignoreCase: true) else { continue }
            switch rule.effect {
            case .allow: return .auto
            case .deny: return .reject(reason: "规则禁止 \(action) \(resource)")
            case .ask: return .ask(reason: "\(action) \(resource)", risk: .medium)
            }
        }
        return nil
    }

    private func outsideCheck(_ call: AgentToolCall) -> AgentVerdict? {
        let raw = call.string("path")
        guard !raw.isEmpty else { return nil }
        do {
            _ = try guardPaths.resolve(raw)
            return nil
        } catch {
            return .reject(reason: (error as? LocalizedError)?.errorDescription ?? "路径越界")
        }
    }

    private func classifyWrite(_ call: AgentToolCall) -> AgentVerdict {
        let rel = normalizedPath(call)
        if let v = explicitVerdict("write", rel) { return v }
        if let v = outsideCheck(call) { return v }
        let exists = (try? guardPaths.resolve(call.string("path")))
            .map { FileManager.default.fileExists(atPath: $0.path) } ?? false
        // 覆盖已有文件是不可逆的：即使全自动也问。
        if exists {
            return .ask(reason: "覆盖已有文件 \(rel)（原内容会被替换）", risk: .high)
        }
        switch mode {
        case .suggest: return .ask(reason: "新建文件 \(rel)", risk: .medium)
        case .autoEdit, .fullAuto: return .auto
        }
    }

    private func classifyPatch(_ call: AgentToolCall) -> AgentVerdict {
        let targets = patchTargets(call)
        guard !targets.isEmpty else {
            return .reject(reason: "补丁里没有可识别的文件标记（需要 *** Add File: / *** Update File: / *** Delete File:）")
        }
        // 任何一个目标越界 → 整份拒绝
        for t in targets {
            do { _ = try guardPaths.resolve(t) }
            catch { return .reject(reason: "补丁改到项目外：\(t)") }
        }
        // 用户说过「以后都允许这类改动」就照办——但删除/移动仍然每次问。
        let text = call.string("patch") + call.string("input")
        let deletes = text.contains("*** Delete File: ")
        let moves = text.contains("*** Move to: ")
        if !deletes && !moves, let v = explicitVerdict("edit", targets.first ?? ".") {
            return v
        }
        if deletes || moves {
            return .ask(reason: "补丁包含删除/移动文件：\(targets.joined(separator: "、"))", risk: .high)
        }
        switch mode {
        case .suggest: return .ask(reason: "修改 \(targets.count) 个文件", risk: .medium)
        case .autoEdit, .fullAuto: return .auto
        }
    }

    private func classifyBash(_ call: AgentToolCall) -> AgentVerdict {
        let cmd = call.string("command")
        guard !cmd.trimmingCharacters(in: .whitespaces).isEmpty else {
            return .reject(reason: "命令为空")
        }
        // 破坏性命令优先：即便用户之前放行过同类命令，这里也必须重新问。
        if CommandRisk.isDestructive(cmd) {
            return .ask(reason: "破坏性命令：\(cmd)", risk: .high)
        }
        if let out = CommandRisk.touchesOutside(cmd, root: guardPaths.root) {
            return .ask(reason: "命令涉及项目目录外的路径：\(out)", risk: .high)
        }
        let head = cmd.split(separator: " ").first.map(String.init) ?? cmd
        if let v = explicitVerdict("bash", head) { return v }
        if CommandRisk.isReadOnly(cmd) {
            return mode == .suggest ? .ask(reason: "执行 \(cmd)", risk: .low) : .auto
        }
        switch mode {
        case .suggest: return .ask(reason: "执行 \(cmd)", risk: .medium)
        case .autoEdit: return .ask(reason: "执行构建/测试之外的命令：\(cmd)", risk: .medium)
        case .fullAuto: return .auto
        }
    }

    /// 每次「以后都允许」把结论写回策略。
    func learn(_ action: String, _ resource: String) {
        learned.append(.allow(action, resource))
    }
}

// MARK: - 通配符
//
// 只要 `*` 与 `?` 两种；用 DP 匹配，避免把用户路径里的 `.` `(` 塞进正则。

enum AgentWildcard {
    static func match(_ text: String, _ pattern: String, ignoreCase: Bool = false) -> Bool {
        if pattern == "*" || pattern.isEmpty { return true }
        let s = Array(ignoreCase ? text.lowercased() : text)
        let p = Array(ignoreCase ? pattern.lowercased() : pattern)
        var dp = Array(repeating: Array(repeating: false, count: p.count + 1), count: s.count + 1)
        dp[0][0] = true
        for j in 1...max(p.count, 1) where j <= p.count {
            if p[j - 1] == "*" { dp[0][j] = dp[0][j - 1] }
        }
        guard !s.isEmpty, !p.isEmpty else { return dp[s.count][p.count] }
        for i in 1...s.count {
            for j in 1...p.count {
                if p[j - 1] == "*" {
                    dp[i][j] = dp[i - 1][j] || dp[i][j - 1]
                } else if p[j - 1] == "?" || p[j - 1] == s[i - 1] {
                    dp[i][j] = dp[i - 1][j - 1]
                }
            }
        }
        return dp[s.count][p.count]
    }
}
