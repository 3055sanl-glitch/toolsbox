import SwiftUI
import AppKit

// MARK: - 执行助手的界面
//
// 三条设计原则，和这个 App 其他部分保持一致：
//   1. **卡片不是气泡**：工具调用是一条「事件」，用整宽卡片 + 可展开输出呈现，
//      不要塞进圆形气泡里（塞进去就没法放 diff 和长输出）。
//   2. **状态用颜色说话**：运行中=琥珀、成功=绿、失败=红、不可逆=红底。
//      颜色之外一律配文字，不靠颜色单独传达信息。
//   3. **默认折叠**：一屏能放下十几个工具调用，全部展开会淹掉结论。

// MARK: - 卡片分发

struct AgentCardView: View {
    let message: ChatMessage

    var body: some View {
        switch message.kind {
        case "tool":     AgentToolCard(message: message)
        case "plan":     AgentPlanCard(message: message)
        case "approval": AgentApprovalCard(message: message)
        case "note":     AgentNoteRow(message: message)
        default:         AgentNoteRow(message: message)
        }
    }
}

// MARK: - 工具卡片

private struct AgentToolCard: View {
    let message: ChatMessage
    @State private var expanded = false

    private var name: String { message.meta?["name"] ?? message.body }
    private var args: [String: Any] {
        guard let raw = message.meta?["arguments"]?.data(using: .utf8),
              let o = try? JSONSerialization.jsonObject(with: raw) as? [String: Any] else { return [:] }
        return o
    }
    private var okFlag: String? { message.meta?["ok"] }
    private var running: Bool { (okFlag ?? "").isEmpty }
    private var failed: Bool { okFlag == "0" }
    private var output: String { message.meta?["output"] ?? "" }
    private var diff: String { message.meta?["diff"] ?? "" }
    private var risk: AgentRisk { AgentRisk(rawValue: message.meta?["risk"] ?? "") ?? .low }

    private var title: String {
        switch name {
        case "bash":
            return (args["command"] as? String ?? "").components(separatedBy: "\n").first ?? "命令"
        case "apply_patch":
            return message.meta?["files"].map { "改 \($0)" } ?? "应用补丁"
        case "read_file", "write_file":
            return args["path"] as? String ?? "文件"
        case "grep":
            return "搜索 \(args["pattern"] as? String ?? "")"
        case "glob":
            return args["pattern"] as? String ?? "匹配文件"
        case "list_dir":
            return "看目录 \(args["path"] as? String ?? ".")"
        case "todo_write":
            return "更新计划"
        case "task":
            return "子助手：\(args["description"] as? String ?? "")"
        default:
            return name
        }
    }

    private var symbol: String {
        switch name {
        case "bash": return "terminal"
        case "apply_patch": return "square.and.pencil"
        case "read_file": return "doc.text"
        case "write_file": return "doc.badge.plus"
        case "grep", "glob": return "magnifyingglass"
        case "list_dir": return "folder"
        case "todo_write": return "checklist"
        case "task": return "person.2"
        default: return "wrench.and.screwdriver"
        }
    }

    private var statusColor: Color {
        if running { return .orange }
        return failed ? .red : .green
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Button {
                withAnimation(.easeOut(duration: 0.16)) { expanded.toggle() }
            } label: {
                HStack(spacing: 8) {
                    ZStack {
                        RoundedRectangle(cornerRadius: 7, style: .continuous)
                            .fill(statusColor.opacity(0.12))
                        Image(systemName: symbol)
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(statusColor)
                    }
                    .frame(width: 24, height: 24)

                    VStack(alignment: .leading, spacing: 1) {
                        Text(title)
                            .font(.system(size: 12, weight: .medium, design: name == "bash" ? .monospaced : .default))
                            .foregroundStyle(.primary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                        HStack(spacing: 5) {
                            Text(message.meta?["display"] ?? "运行中")
                                .font(.system(size: 10))
                                .foregroundStyle(running ? .orange : .secondary)
                            if risk == .high {
                                Text("不可逆")
                                    .font(.system(size: 9, weight: .medium))
                                    .padding(.horizontal, 4)
                                    .padding(.vertical, 1)
                                    .background(Capsule().fill(Color.red.opacity(0.12)))
                                    .foregroundStyle(.red)
                            }
                        }
                    }

                    Spacer(minLength: 6)

                    if running {
                        ProgressView().controlSize(.mini)
                    } else {
                        Image(systemName: expanded ? "chevron.up" : "chevron.down")
                            .font(.system(size: 9, weight: .semibold))
                            .foregroundStyle(.tertiary)
                    }
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 8)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if expanded && !output.isEmpty {
                Divider().opacity(0.5)
                VStack(alignment: .leading, spacing: 6) {
                    if !diff.isEmpty {
                        Text(diff)
                            .font(.system(size: 10.5, design: .monospaced))
                            .foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    ScrollView(.vertical) {
                        Text(output)
                            .font(.system(size: 10.5, design: .monospaced))
                            .foregroundStyle(failed ? Color.red.opacity(0.9) : .primary)
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .frame(maxHeight: 260)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 8)
                .background(Color.primary.opacity(0.02))
            }
        }
        .background(
            RoundedRectangle(cornerRadius: Metric.rCard, style: .continuous)
                .fill(Color.primary.opacity(0.035))
        )
        .overlay(
            RoundedRectangle(cornerRadius: Metric.rCard, style: .continuous)
                .strokeBorder(statusColor.opacity(expanded ? 0.28 : 0.14), lineWidth: 1)
        )
        .frame(maxWidth: 420, alignment: .leading)
    }
}

// MARK: - 计划卡片

private struct AgentPlanCard: View {
    let message: ChatMessage
    private var done: Int { Int(message.meta?["done"] ?? "0") ?? 0 }
    private var total: Int { Int(message.meta?["total"] ?? "0") ?? 0 }

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 6) {
                Image(systemName: "checklist").font(.system(size: 10, weight: .semibold))
                Text("计划").font(.system(size: 11, weight: .semibold))
                Spacer()
                Text("\(done)/\(total)").font(.system(size: 10, design: .monospaced)).foregroundStyle(.secondary)
            }
            .foregroundStyle(.secondary)

            if total > 0 {
                GeometryReader { geo in
                    ZStack(alignment: .leading) {
                        Capsule().fill(Color.primary.opacity(0.08))
                        Capsule().fill(Color.accentColor.opacity(0.75))
                            .frame(width: geo.size.width * CGFloat(done) / CGFloat(max(total, 1)))
                    }
                }
                .frame(height: 3)
            }

            VStack(alignment: .leading, spacing: 4) {
                ForEach(message.body.components(separatedBy: "\n"), id: \.self) { line in
                    HStack(alignment: .top, spacing: 6) {
                        Image(systemName: icon(for: line))
                            .font(.system(size: 9, weight: .bold))
                            .foregroundStyle(color(for: line))
                            .padding(.top, 2)
                        Text(clean(line))
                            .font(.system(size: 11.5))
                            .foregroundStyle(line.hasPrefix("- [x]") ? .secondary : .primary)
                            .strikethrough(line.hasPrefix("- [x]"), color: .secondary)
                    }
                }
            }
        }
        .padding(11)
        .background(RoundedRectangle(cornerRadius: Metric.rCard, style: .continuous)
            .fill(Color.accentColor.opacity(0.05)))
        .overlay(RoundedRectangle(cornerRadius: Metric.rCard, style: .continuous)
            .strokeBorder(Color.accentColor.opacity(0.16), lineWidth: 1))
        .frame(maxWidth: 420, alignment: .leading)
    }

    private func icon(for line: String) -> String {
        if line.hasPrefix("- [x]") { return "checkmark.circle.fill" }
        if line.hasPrefix("- [>]") { return "circle.inset.filled" }
        if line.hasPrefix("- [!]") { return "exclamationmark.triangle.fill" }
        return "circle"
    }

    private func color(for line: String) -> Color {
        if line.hasPrefix("- [x]") { return .green }
        if line.hasPrefix("- [>]") { return .accentColor }
        if line.hasPrefix("- [!]") { return .orange }
        return Color.secondary.opacity(0.5)
    }

    private func clean(_ line: String) -> String {
        for prefix in ["- [x] ", "- [>] ", "- [ ] ", "- [!] "] where line.hasPrefix(prefix) {
            return String(line.dropFirst(prefix.count))
        }
        return line
    }
}

// MARK: - 审批卡片

private struct AgentApprovalCard: View {
    let message: ChatMessage

    private var decision: String { message.meta?["decision"] ?? "" }
    private var risk: AgentRisk { AgentRisk(rawValue: message.meta?["risk"] ?? "") ?? .medium }

    private var stateText: String {
        switch decision {
        case "once": return "已允许一次"
        case "always": return "本会话已允许"
        case "denied": return "已拒绝"
        default: return "等待确认"
        }
    }

    private var stateColor: Color {
        switch decision {
        case "once", "always": return .green
        case "denied": return .red
        default: return .orange
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Image(systemName: risk == .high ? "exclamationmark.shield.fill" : "hand.raised.fill")
                    .font(.system(size: 11))
                    .foregroundStyle(stateColor)
                Text(message.meta?["title"] ?? message.meta?["tool"] ?? "需要确认")
                    .font(.system(size: 11.5, weight: .medium))
                    .lineLimit(1)
                Spacer(minLength: 4)
                Text(stateText)
                    .font(.system(size: 10))
                    .foregroundStyle(stateColor)
            }
            Text(message.body)
                .font(.system(size: 10.5, design: .monospaced))
                .foregroundStyle(.secondary)
                .lineLimit(6)
                .textSelection(.enabled)
        }
        .padding(10)
        .background(RoundedRectangle(cornerRadius: Metric.rCard, style: .continuous)
            .fill(stateColor.opacity(0.06)))
        .overlay(RoundedRectangle(cornerRadius: Metric.rCard, style: .continuous)
            .strokeBorder(stateColor.opacity(0.22), lineWidth: 1))
        .frame(maxWidth: 420, alignment: .leading)
    }
}

// MARK: - 提示行

private struct AgentNoteRow: View {
    let message: ChatMessage

    var body: some View {
        HStack(spacing: 6) {
            Rectangle().fill(Color.primary.opacity(0.08)).frame(height: 1)
            Text(message.body)
                .font(.system(size: 10))
                .foregroundStyle(.tertiary)
                .fixedSize()
            Rectangle().fill(Color.primary.opacity(0.08)).frame(height: 1)
        }
        .frame(maxWidth: 420)
        .padding(.vertical, 2)
    }
}

// MARK: - 确认面板
//
// 破坏性操作只有三种答复：允许一次 / 本会话别再问 / 拒绝（可带原因）。
// 「总是允许」只在**当前会话**生效，不写盘——避免几个月后忘了自己放行过什么。

struct AgentApprovalSheet: View {
    @EnvironmentObject var store: Store
    let request: AgentApproval
    @State private var reason = ""
    @State private var showReason = false

    private var tint: Color {
        switch request.risk {
        case .high: return .red
        case .medium: return .orange
        case .low: return .accentColor
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 9) {
                ZStack {
                    Circle().fill(tint.opacity(0.12))
                    Image(systemName: request.risk == .high ? "exclamationmark.shield.fill" : "hand.raised.fill")
                        .font(.system(size: 14))
                        .foregroundStyle(tint)
                }
                .frame(width: 32, height: 32)

                VStack(alignment: .leading, spacing: 2) {
                    Text(request.title)
                        .font(.system(size: 13.5, weight: .semibold))
                        .lineLimit(2)
                    Text("\(request.risk.label) · \(request.tool)")
                        .font(.system(size: 10.5))
                        .foregroundStyle(.secondary)
                }
                Spacer()
            }

            ScrollView {
                Text(request.detail)
                    .font(.system(size: 11, design: .monospaced))
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(maxHeight: 220)
            .padding(9)
            .background(RoundedRectangle(cornerRadius: 9).fill(Color.primary.opacity(0.04)))

            if request.risk == .high {
                Text("这是不可逆操作：删除/覆盖的文件与 git 历史无法靠撤销恢复。确认前先看一眼上面的内容。")
                    .font(.system(size: 10.5))
                    .foregroundStyle(.red.opacity(0.85))
                    .fixedSize(horizontal: false, vertical: true)
            }

            if showReason {
                TextField("告诉它为什么不行（可以让它换一种做法）", text: $reason)
                    .textFieldStyle(.roundedBorder)
                    .font(.system(size: 11.5))
            }

            HStack(spacing: 14) {
                Button("拒绝") {
                    store.resolveApproval(.deny(reason.trimmingCharacters(in: .whitespacesAndNewlines)))
                }
                .buttonStyle(.plain)
                .foregroundStyle(.red)

                Button(showReason ? "收起原因" : "填原因") {
                    withAnimation(.easeOut(duration: 0.15)) { showReason.toggle() }
                }
                .buttonStyle(.plain)
                .foregroundStyle(.tertiary)

                Spacer()

                Button("本会话总是允许") {
                    store.resolveApproval(.allowAlways)
                }
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)

                Button("允许一次") {
                    store.resolveApproval(.allowOnce)
                }
                .keyboardShortcut(.defaultAction)
                .buttonStyle(.borderedProminent)
                .tint(tint)
            }
        }
        .padding(18)
        .frame(width: 460)
    }
}

// MARK: - 运行状态条

struct AgentRunBar: View {
    @EnvironmentObject var store: Store
    let convId: String
    let profile: AIProfile

    var body: some View {
        HStack(spacing: 9) {
            ZStack {
                Circle().fill(Color.accentColor.opacity(0.12))
                Image(systemName: "hammer.fill").font(.system(size: 9)).foregroundStyle(Color.accentColor)
            }
            .frame(width: 20, height: 20)

            Text(profile.projectRootPath.isEmpty ? "未选项目目录" : shortPath(profile.projectRootPath))
                .font(.system(size: 10.5, design: .monospaced))
                .foregroundStyle(profile.projectRootPath.isEmpty ? .red : .secondary)
                .lineLimit(1)
                .truncationMode(.middle)
                .help(profile.projectRootPath)

            Text(profile.approvalMode.label)
                .font(.system(size: 9.5))
                .padding(.horizontal, 5)
                .padding(.vertical, 1.5)
                .background(Capsule().fill(Color.primary.opacity(0.07)))
                .foregroundStyle(.secondary)

            Spacer()

            if let todos = store.agentTodos[convId], !todos.isEmpty {
                let done = todos.filter { $0.status == .done }.count
                Text("\(done)/\(todos.count)")
                    .font(.system(size: 10, design: .monospaced))
                    .foregroundStyle(.secondary)
            }

            if store.isAIStreaming(convId) {
                Button {
                    store.stopAgent(convId)
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "stop.fill").font(.system(size: 8))
                        Text("停").font(.system(size: 10.5))
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(Capsule().fill(Color.red.opacity(0.12)))
                    .foregroundStyle(.red)
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .background(Color.primary.opacity(0.03))
    }

    private func shortPath(_ p: String) -> String {
        let home = NSHomeDirectory()
        return p.hasPrefix(home) ? "~" + p.dropFirst(home.count) : p
    }
}

// MARK: - 设置：执行助手
//
// 用四个独立 Binding 而不是整份 AIProfile：配置面板是「草稿 + 保存」语义，
// 直接改 profile 会把没保存的改动提前写进通讯录。

struct AgentSettingsCard: View {
    @Binding var enabled: Bool
    @Binding var projectRoot: String
    @Binding var mode: AgentApprovalMode
    @Binding var contextTokens: Int

    /// 工作台能力总闸：关掉后下面这些工具连描述都不下发。
    @AppStorage(WorkbenchTools.switchKey) private var workbenchControl = true

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Toggle(isOn: $enabled) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("执行助手模式").font(.system(size: 12, weight: .medium))
                    Text("能读写项目文件、跑命令、看结果自我修复，而不只是给建议")
                        .font(.system(size: 10.5))
                        .foregroundStyle(.secondary)
                }
            }
            .toggleStyle(.switch)

            // 总闸：控制 AI 能不能动这个 App 本身（不只是项目文件）。
            Toggle(isOn: $workbenchControl) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("允许 AI 操作工作台").font(.system(size: 12, weight: .medium))
                    Text("改主题、加待办、写便签、查系统负载、发消息、读订阅——它自己动手，不用你点")
                        .font(.system(size: 10.5))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .toggleStyle(.switch)

            if enabled {
                Divider().opacity(0.5)

                VStack(alignment: .leading, spacing: 5) {
                    Text("项目目录").font(.system(size: 11, weight: .medium))
                    HStack(spacing: 7) {
                        Text(projectRoot.isEmpty ? "还没选" : projectRoot)
                            .font(.system(size: 10.5, design: .monospaced))
                            .foregroundStyle(projectRoot.isEmpty ? .secondary : .primary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        Button("选择…") { chooseFolder() }
                            .controlSize(.small)
                    }
                    Text("助手只能在这个目录内读写；出了这个目录的路径会被直接拒绝。")
                        .font(.system(size: 10))
                        .foregroundStyle(.tertiary)
                }

                VStack(alignment: .leading, spacing: 5) {
                    Text("确认强度").font(.system(size: 11, weight: .medium))
                    Picker("", selection: $mode) {
                        ForEach(AgentApprovalMode.allCases, id: \.self) { m in
                            Text(m.label).tag(m)
                        }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    Text(mode.hint)
                        .font(.system(size: 10))
                        .foregroundStyle(.tertiary)
                }

                VStack(alignment: .leading, spacing: 5) {
                    Text("上下文预算").font(.system(size: 11, weight: .medium))
                    HStack(spacing: 8) {
                        TextField("32000", value: $contextTokens, format: .number)
                            .textFieldStyle(.roundedBorder)
                            .frame(width: 90)
                            .font(.system(size: 11, design: .monospaced))
                        Text("token，超过 80% 会自动压缩早前对话")
                            .font(.system(size: 10))
                            .foregroundStyle(.tertiary)
                    }
                }
            }
        }
        .padding(12)
        .background(RoundedRectangle(cornerRadius: Metric.rCard, style: .continuous)
            .fill(Color.primary.opacity(0.03)))
        .overlay(RoundedRectangle(cornerRadius: Metric.rCard, style: .continuous)
            .strokeBorder(Color.primary.opacity(0.07), lineWidth: 1))
    }

    private func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.prompt = "设为项目目录"
        panel.message = "选一个文件夹作为助手的工作范围"
        if !projectRoot.isEmpty {
            panel.directoryURL = URL(fileURLWithPath: projectRoot)
        }
        if panel.runModal() == .OK, let url = panel.url {
            projectRoot = url.path
        }
    }
}
