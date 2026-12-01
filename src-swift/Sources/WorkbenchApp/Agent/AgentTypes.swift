import Foundation

// MARK: - 本地执行助手：公共类型
//
// 这一层的目标是让「模型说要做什么」和「本机真的做了什么」变成同一件事：
//
//   ToolCall  →  Policy 判定（自动 / 需要确认 / 拒绝）  →  ToolResult
//
// 判定结果只有三种，和 codex 的 `SafetyCheck::{AutoApprove, AskUser, Reject}` 一一对应
// （codex-rs/core/src/safety.rs）。我们没有它的 Seatbelt 沙箱，所以「项目目录内」这条
// 用路径解析来代替：任何解析后不在根目录内的路径都直接拒绝，不给确认的机会。

/// 模型发起的一次工具调用。
struct AgentToolCall: Identifiable, Equatable {
    let id: String
    let name: String
    let arguments: String

    var json: [String: Any] {
        guard let d = arguments.data(using: .utf8),
              let o = try? JSONSerialization.jsonObject(with: d) as? [String: Any] else { return [:] }
        return o
    }

    func string(_ key: String, default def: String = "") -> String {
        (json[key] as? String) ?? def
    }

    func int(_ key: String, default def: Int) -> Int {
        if let i = json[key] as? Int { return i }
        if let d = json[key] as? Double { return Int(d) }
        if let s = json[key] as? String, let i = Int(s) { return i }
        return def
    }

    func bool(_ key: String, default def: Bool = false) -> Bool {
        (json[key] as? Bool) ?? def
    }

    /// 列表接口，兼容 `["a"]` 与 `[{"path":"a"}]` 两种写法。
    func strings(_ key: String) -> [String] {
        guard let arr = json[key] as? [Any] else { return [] }
        return arr.compactMap { item in
            if let s = item as? String { return s }
            if let o = item as? [String: Any] { return o["path"] as? String ?? o["content"] as? String }
            return nil
        }
    }
}

/// 一次工具执行的结果。`output` 是回灌给模型的文本（截断过），`display` 是界面上给人看的摘要。
struct AgentToolResult {
    var callId: String
    var name: String
    var ok: Bool
    var output: String
    /// 界面卡片上的副标题，例如 "12 行" / "3 处匹配" / "退出码 1"。
    var display: String
    /// 这次调用产生的结构化补充（补丁的增删行数、命令耗时等）。
    var meta: [String: String] = [:]
    /// 需要以 diff 形式展示的文本（apply_patch 用）。
    var diff: String? = nil

    var wire: String {
        // 回灌时带一个明确的前缀：模型对 "ERROR"/"exit" 这类标记比对我们内部字段更敏感。
        ok ? output : "ERROR: " + output
    }
}

/// 风险分级：决定要不要打断用户。
enum AgentRisk: String {
    /// 只读，项目目录内，随时可回退。
    case low
    /// 会改文件或跑构建，但都在项目目录内。
    case medium
    /// 删除、覆盖、改外部状态、动 git 历史。
    case high

    var label: String {
        switch self {
        case .low: return "只读"
        case .medium: return "写入"
        case .high: return "不可逆"
        }
    }
}

/// 判定结果。
enum AgentVerdict {
    case auto
    case ask(reason: String, risk: AgentRisk)
    case reject(reason: String)

    var isAuto: Bool { if case .auto = self { return true }; return false }
}

/// 需要用户拍板的一次请求。
struct AgentApproval: Identifiable, Equatable {
    let id: String
    let tool: String
    let title: String
    let detail: String
    let risk: AgentRisk
    /// 来自哪一轮（会话 id），用于把回复路由回正确的循环。
    let convId: String
}

/// 用户的选择。
enum AgentApprovalDecision: Equatable {
    case allowOnce
    /// 同类操作在本会话内不再询问（按 action+resource 生成规则持久化在内存，不写盘）。
    case allowAlways
    case deny(String)
}

/// 计划条目（todo_write 维护）。
struct AgentTodo: Identifiable, Equatable, Codable {
    enum Status: String, Codable { case pending, active, done, blocked }
    var id = UUID().uuidString
    var content: String
    var status: Status = .pending
}

// MARK: - 循环里对外播报的事件
//
// 循环本身不认识 UI，也不认识日志：它只吐这些事件，由 Store 决定「落日志 + 刷新界面」。
// 这和 codex 的 `EventMsg` 是同一个思路——把 loop 做成纯生产者，展示层可替换。

enum AgentEvent {
    case turnStarted
    case textDelta(String)
    case toolStarted(AgentToolCall, AgentRisk)
    case toolFinished(AgentToolResult)
    case approvalRequested(AgentApproval)
    case approvalResolved(id: String, decision: AgentApprovalDecision)
    case planUpdated([AgentTodo])
    case compacted(summary: String, dropped: Int)
    case turnFinished(text: String, steps: Int)
    case failed(String)
}

enum AgentError: LocalizedError {
    case noProject
    case outsideProject(String)
    case badArguments(String)
    case toolNotFound(String)
    case stepLimit(Int)
    case denied(String)
    case cancelled

    var errorDescription: String? {
        switch self {
        case .noProject: return "还没选择项目目录：在 AI 设置里选一个文件夹"
        case .outsideProject(let p): return "路径超出项目目录，已拒绝：\(p)"
        case .badArguments(let m): return "工具参数不合法：\(m)"
        case .toolNotFound(let n): return "没有这个工具：\(n)"
        case .stepLimit(let n): return "这一步超过 \(n) 次工具调用，先停下来汇报"
        case .denied(let r): return "已拒绝：\(r)"
        case .cancelled: return "已取消"
        }
    }
}
