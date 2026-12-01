import SwiftUI
import AppKit

// MARK: - 工具定义
//
// 这些是「效率工具」：待办、快传、便签、资源监控。
// 一起看属于内容消费，已移到「内容」栏，不再混在工具里。

enum MiniPage: String, CaseIterable, Identifiable, Hashable {
    case todo, transfer, memo, monitor
    var id: String { rawValue }

    var label: String {
        switch self {
        case .todo: return "待办"
        case .transfer: return "文件快传"
        case .memo: return "便签"
        case .monitor: return "资源监控"
        }
    }

    var hint: String {
        switch self {
        case .todo: return "清单 · 日期 · 到期提醒"
        case .transfer: return "局域网断点续传"
        case .memo: return "瀑布流 · 可搜索"
        case .monitor: return "CPU · GPU · 内存 · 磁盘"
        }
    }

    var icon: Icon {
        switch self {
        case .todo: return .todo
        case .transfer: return .transfer
        case .memo: return .memo
        case .monitor: return .cpu
        }
    }

    /// 每个工具一个色相：图标 + 标题就能认出来，扫视成本低。
    var tint: Color {
        switch self {
        case .todo: return Palette.accent
        case .transfer: return Palette.mint
        case .memo: return Palette.warn
        case .monitor: return Palette.violet
        }
    }
}

// MARK: - 中间栏：工具宫格

struct MiniAppListView: View {
    @Binding var miniPage: MiniPage?
    @EnvironmentObject var store: Store
    @ObservedObject private var layout = MiniLayout.shared
    @State private var hovered: MiniPage?
    // 验收用：--mini-manage 启动即展开管理面板，方便截图核对排序/显隐界面。
    @State private var managing = LaunchConfig.flag("mini-manage")

    private let columns = [GridItem(.flexible(), spacing: 8), GridItem(.flexible(), spacing: 8)]

    var body: some View {
        VStack(spacing: 0) {
            ListHeader(title: "工具", subtitle: subtitle, topInset: 34) {
                HStack(spacing: Space.xxs) {
                    IconButton(icon: .grid, help: "宫格视图", active: !layout.listMode) {
                        layout.listMode = false
                    }
                    IconButton(icon: .list, help: "列表视图", active: layout.listMode) {
                        layout.listMode = true
                    }
                    IconButton(icon: .settings, help: "管理工具（排序 · 显隐）") { managing = true }
                        .popover(isPresented: $managing, arrowEdge: .bottom) {
                            MiniLayoutManager(layout: layout) { managing = false }
                        }
                }
            }

            ScrollView {
                if layout.visible.isEmpty {
                    VStack(spacing: 8) {
                        Icon.grid.body(size: 26).foregroundStyle(.quaternary)
                        Text("所有工具都被隐藏了").font(.system(size: 12)).foregroundStyle(.secondary)
                        Button("打开管理") { managing = true }
                            .buttonStyle(.link)
                            .font(.system(size: 11.5))
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.top, 40)
                } else if layout.listMode {
                    VStack(spacing: 2) {
                        ForEach(layout.visible) { page in
                            listRow(page)
                                .onHover { hovered = $0 ? page : (hovered == page ? nil : hovered) }
                                .onTapGesture { miniPage = page }
                                .padding(.horizontal, 6)
                        }
                    }
                    .padding(.vertical, 6)
                } else {
                    LazyVGrid(columns: columns, spacing: 8) {
                        ForEach(layout.visible) { page in
                            tile(page)
                                .onHover { hovered = $0 ? page : (hovered == page ? nil : hovered) }
                                .onTapGesture { miniPage = page }
                        }
                    }
                    .padding(.horizontal, 12)
                    .padding(.bottom, 12)
                }
            }.scrollIndicators(.hidden)
        }
    }

    private var subtitle: String {
        let total = MiniPage.allCases.count
        let shown = layout.visible.count
        return shown == total ? "效率工具 · 各干一件事" : "\(shown)/\(total) 个已显示 · 可管理排序"
    }

    private func viewToggle(icon: Icon, help: String, on: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            icon.body(size: 13)
                .foregroundStyle(on ? Palette.accent : Color.secondary)
                .frame(width: 24, height: 22)
                .background(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(on ? Palette.accent.opacity(0.12) : Color.clear)
                )
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(help)
    }

    private func listRow(_ page: MiniPage) -> some View {
        let selected = miniPage == page
        let hot = hovered == page
        return HStack(spacing: 10) {
            ZStack {
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(page.tint.gradient)
                page.icon.body(size: 14).foregroundStyle(.white)
            }
            .frame(width: 30, height: 30)

            VStack(alignment: .leading, spacing: 2) {
                Text(page.label).font(.system(size: 12.5, weight: .medium))
                Text(page.hint).font(.system(size: 10.5)).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer(minLength: 4)
            Icon.chevron.body(size: 10).foregroundStyle(.tertiary)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 7)
        .modifier(RowHighlight(selected: selected, hovered: hot))
        .contentShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
    }

    private func tile(_ page: MiniPage) -> some View {
        let selected = miniPage == page
        let hot = hovered == page
        return VStack(spacing: 7) {
            ZStack {
                RoundedRectangle(cornerRadius: 11, style: .continuous)
                    .fill(page.tint.gradient)
                page.icon.body(size: 19).foregroundStyle(.white)
            }
            .frame(width: 40, height: 40)
            Text(page.label)
                .font(.system(size: 11.5, weight: .medium))
                .lineLimit(1)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 11)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(selected ? Palette.selectionFill
                      : (hot ? Color.primary.opacity(0.055) : Color.primary.opacity(0.025)))
        )
        .contentShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
    }
}

// MARK: - 右侧：工具容器

/// 工具页外壳：页头（返回 + 标题 + 一句话说明）→ 分隔线 → 可滚动正文。
/// 页头只有这一处，各工具页不再自己画标题——原来「工具 / 返回 待办 / 待办事项」
/// 三层标题叠在一起，是这一片最显眼的毛病。
struct MiniAppDetail: View {
    @Binding var page: MiniPage?
    @Environment(\.layout) private var layout

    var body: some View {
        Group {
            if let page = page {
                VStack(spacing: 0) {
                    PageHeader(title: page.label,
                               subtitle: page.hint,
                               icon: page.icon,
                               tint: page.tint,
                               backTitle: "工具",
                               onBack: { withAnimation(Motion.soft) { self.page = nil } },
                               showsDivider: true)

                    ScrollView {
                        pageBody(page)
                            .padding(.horizontal, layout.pagePad)
                            .padding(.top, Space.xl)
                            .padding(.bottom, Space.xxl)
                            .frame(maxWidth: layout.contentMax, alignment: .leading)
                            .frame(maxWidth: .infinity)
                    }
                    .scrollIndicators(.hidden)
                }
            } else {
                VStack {
                    EmptyState(icon: .grid,
                               title: "选择一个工具",
                               detail: "待办 · 文件快传 · 便签 · 资源监控")
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
    }

    @ViewBuilder
    private func pageBody(_ page: MiniPage) -> some View {
        switch page {
        case .todo: TodoPage()
        case .transfer: TransferPage()
        case .memo: MemoPage()
        case .monitor: ResourceMonitorPage()
        }
    }
}

// MARK: - 通用：页面标题

struct PageTitle: View {
    let text: String
    var caption: String? = nil
    var action: (() -> Void)? = nil
    var actionIcon: Icon = .refresh

    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            VStack(alignment: .leading, spacing: 2) {
                Text(text).font(.system(size: 17, weight: .semibold))
                if let c = caption, !c.isEmpty {
                    Text(c).font(.system(size: 11)).foregroundStyle(.secondary)
                }
            }
            Spacer()
            if let action = action {
                Button(action: action) {
                    actionIcon.body(size: 13)
                        .foregroundStyle(.secondary)
                        .frame(width: 24, height: 24)
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .help("刷新")
            }
        }
    }
}

// MARK: - 待办（带日期）

/// 待办的内存快照。再进页面时先用它渲染，「空列表 → 数据」的闪屏就没了；
/// 启动时预热一次，第一次打开也是热数据。
enum TodoCache {
    static var items: [TodoItem] = []
    static var loaded = false

    static func warm(store: Store) async {
        guard !loaded else { return }
        guard let list: [TodoItem] = try? await store.apiCall("/api/todos") else { return }
        items = list
        loaded = true
    }
}

struct TodoPage: View {
    @EnvironmentObject var store: Store
    @Environment(\.layout) private var layout
    @Environment(\.colorScheme) private var scheme
    @State private var items: [TodoItem] = TodoCache.items
    /// 首次数据到没到：没到就别急着显示「还没有待办」，否则会闪一下再变成列表。
    @State private var loaded = TodoCache.loaded
    @State private var draft = ""
    @State private var errorMessage = ""
    @State private var withDue = false
    @State private var dueDate = TodoPage.defaultDue
    /// 归档区展开状态：默认收起，保持主列表干净（验收时可用 --archive-open 直接展开）。
    @State private var archiveOpen = LaunchConfig.flag("archive-open")

    /// 日历：当前显示月份 / 选中的那一天（nil = 不筛选）。
    @State private var calMonth: Date = Calendar.current.date(
        from: Calendar.current.dateComponents([.year, .month], from: Date())) ?? Date()
    @State private var calDay: Date? = nil

    private static var defaultDue: Date {
        // 默认给「今天 18:00」，改起来比从当前时刻挪更顺手。
        let cal = Calendar.current
        return cal.date(bySettingHour: 18, minute: 0, second: 0, of: Date()) ?? Date()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Space.l) {
            if !errorMessage.isEmpty {
                Callout(text: errorMessage, tint: Palette.danger)
            }

            HStack(alignment: .top, spacing: layout.gap) {
                // 左列：日历 + 新增。日历定宽，右边清单才有稳定的阅读宽度。
                VStack(alignment: .leading, spacing: Space.l) {
                    TodoCalendar(month: $calMonth, selected: $calDay, marks: calendarMarks)
                    addCard
                }
                .frame(width: layout.isCompact ? 268 : 300)

                // 右列：未完成清单 + 归档。
                VStack(alignment: .leading, spacing: Space.l) {
                    listCard
                    if !archived.isEmpty { archiveSection }
                    Text(calDay == nil
                         ? "勾选即归档；点日期可筛选当天的待办。"
                         : "正在看 \(calDay.map(Self.dayText) ?? "") 这一天 · 再点一次取消筛选")
                        .font(Type.caption)
                        .foregroundStyle(.tertiary)
                        .padding(.leading, 2)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .task { await load() }
        .onReceive(NotificationCenter.default.publisher(for: .todoChangedRemote)) { _ in
            Task { @MainActor in await load() }
        }
        .onChange(of: calDay) { day in
            // 选了哪一天，新增待办的默认截止时间就跟到那天 18:00。
            guard let day else { return }
            let cal = Calendar.current
            dueDate = cal.date(bySettingHour: 18, minute: 0, second: 0, of: day) ?? day
            if !withDue { withAnimation(Motion.soft) { withDue = true } }
        }
    }

    private static func dayText(_ d: Date) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "zh_CN")
        f.dateFormat = "M 月 d 日"
        return f.string(from: d)
    }

    // MARK: 新增卡

    private var addCard: some View {
        VStack(alignment: .leading, spacing: Space.m) {
            TextField("添加一条待办…", text: $draft)
                .textFieldStyle(.plain)
                .font(Type.callout)
                .padding(.horizontal, Space.m)
                .frame(height: 32)
                .background(
                    RoundedRectangle(cornerRadius: Radius.control, style: .continuous)
                        .fill(Palette.inset(scheme))
                )
                .onSubmit { Task { @MainActor in await add() } }

            HStack(spacing: Space.s) {
                Button {
                    withAnimation(Motion.soft) { withDue.toggle() }
                } label: {
                    HStack(spacing: Space.xs) {
                        Icon.almanac.body(size: 11)
                        Text(withDue ? "有日期" : "加日期").font(Type.caption)
                    }
                    .foregroundStyle(withDue ? Palette.accent : Color.secondary)
                    .padding(.horizontal, Space.m)
                    .frame(height: 26)
                    .background(
                        RoundedRectangle(cornerRadius: Radius.chip, style: .continuous)
                            .fill(withDue ? Palette.accent.opacity(0.12) : Palette.inset(scheme))
                    )
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)

                Spacer(minLength: 0)

                Button("添加") { Task { @MainActor in await add() } }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                    .disabled(draft.trimmingCharacters(in: .whitespaces).isEmpty)
            }

            if withDue {
                DatePicker("", selection: $dueDate, displayedComponents: [.date, .hourAndMinute])
                    .labelsHidden()
                    .datePickerStyle(.compact)
                    .controlSize(.small)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .card(padding: Space.l)
    }

    // MARK: 清单卡

    private var listCard: some View {
        VStack(spacing: 0) {
            if !loaded && shownPending.isEmpty {
                // 冷启动的首帧：留出与一条待办相当的高度，等数据到了直接淡入，不做占位闪烁。
                Color.clear.frame(height: 62)
            } else if shownPending.isEmpty {
                EmptyState(icon: .check,
                           title: calDay != nil ? "这一天没有未完成的待办" : "还没有待办",
                           detail: calDay != nil ? "点日历上同一天取消筛选，或换一天。" : "在左边加一条，回车即保存。")
                    .padding(.vertical, Space.xxl)
            }

            ForEach(shownPending) { item in
                TodoRow(item: item,
                        onToggle: { Task { @MainActor in await toggle(item) } },
                        onDelete: { Task { @MainActor in await remove(item) } },
                        onChangeDue: { newDue in Task { @MainActor in await setDue(item, newDue) } })

                if item.id != shownPending.last?.id {
                    RowDivider()
                }
            }
        }
        .card(padding: Space.l)
        .animation(.easeOut(duration: 0.18), value: loaded)
    }

    private var summary: String {
        let pendingCount = pending.count
        let overdue = pending.filter { isOverdue($0.due) }.count
        if items.isEmpty { return loaded ? "暂无条目" : " " }
        var parts: [String] = ["\(pendingCount) 项待完成"]
        if overdue > 0 { parts.append("\(overdue) 项已逾期") }
        if !archived.isEmpty { parts.append("归档 \(archived.count) 项") }
        return parts.joined(separator: " · ")
    }

    /// 未完成（主列表）。
    private var pending: [TodoItem] { items.filter { !$0.done } }

    /// 日历上有待办的日期 → 条数（只统计未完成的，完成即算「这件事办完了」）。
    private var calendarMarks: [Date: Int] {
        var out: [Date: Int] = [:]
        let cal = Calendar.current
        for item in pending {
            guard let d = TodoDue.parse(item.due) else { continue }
            out[cal.startOfDay(for: d), default: 0] += 1
        }
        return out
    }

    /// 按日历选中日期过滤后的主列表。
    private var shownPending: [TodoItem] {
        guard let day = calDay else { return pending }
        let cal = Calendar.current
        return pending.filter {
            guard let d = TodoDue.parse($0.due) else { return false }
            return cal.isDate(d, inSameDayAs: day)
        }
    }

    private var emptyHint: String {
        if calDay != nil { return "这一天没有未完成的待办。" }
        return archived.isEmpty ? "还没有待办，先加一条。" : "待办都完成了，看看下面的归档。"
    }
    /// 已完成（归档区）。
    private var archived: [TodoItem] {
        items.filter { $0.done }.sorted { ($0.updatedAt ?? "") > ($1.updatedAt ?? "") }
    }

    /// 归档区：标题行可折叠；每条可恢复或删除，整块可清空。
    private var archiveSection: some View {
        VStack(spacing: 0) {
            Button {
                withAnimation(Motion.soft) { archiveOpen.toggle() }
            } label: {
                HStack(spacing: 7) {
                    Icon.archive.body(size: 13).foregroundStyle(.secondary)
                    Text("已归档").font(.system(size: 12, weight: .medium))
                    Text("\(archived.count)")
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1)
                        .background(Capsule().fill(Color.primary.opacity(0.07)))
                    Spacer()
                    Button("清空归档") {
                        Task { @MainActor in await clearArchive() }
                    }
                    .buttonStyle(.plain)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .help("删除所有已完成的待办")
                    Icon.chevronDown.body(size: 11)
                        .foregroundStyle(.tertiary)
                        .rotationEffect(.degrees(archiveOpen ? 0 : -90))
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if archiveOpen {
                Rectangle().fill(Palette.hairline).frame(height: 1)
                VStack(spacing: 0) {
                    ForEach(archived) { item in
                        ArchivedTodoRow(
                            item: item,
                            onRestore: { Task { @MainActor in await restore(item) } },
                            onDelete: { Task { @MainActor in await remove(item) } }
                        )
                        if item.id != archived.last?.id {
                            Rectangle().fill(Palette.hairline).frame(height: 1)
                        }
                    }
                }
                .padding(.horizontal, 14)
            }
        }
        .card(padding: 0)
    }

    private func isOverdue(_ due: String?) -> Bool {
        guard let d = TodoDue.parse(due) else { return false }
        return d < Date()
    }

    private func load() async {
        do {
            let list: [TodoItem] = try await store.apiCall("/api/todos")
            items = list
            errorMessage = ""
            TodoCache.items = list
            TodoCache.loaded = true
            // 每次数据变化都全量重排提醒：完成 / 改期 / 删除后不该再响。
            TodoReminder.shared.reschedule(list)
        } catch {
            errorMessage = "加载失败：\(error.localizedDescription)"
        }
        loaded = true
    }

    private func add() async {
        let title = draft.trimmingCharacters(in: .whitespaces)
        guard !title.isEmpty else { return }
        let due = withDue ? TodoDue.format(dueDate) : nil
        let req = TodoCreateReq(title: title, due: due, sort: Date().timeIntervalSince1970)
        do {
            let _: TodoItem = try await store.apiCall("/api/todos", method: "POST", json: req)
            draft = ""
            await load()
        } catch {
            errorMessage = "添加失败：\(error.localizedDescription)"
        }
    }

    private func toggle(_ item: TodoItem) async {
        let req = TodoPatchReq(title: nil, due: nil, done: !item.done, sort: nil, updatedAt: item.updatedAt)
        do {
            let _: TodoItem = try await store.apiCall("/api/todos/\(item.id)", method: "PATCH", json: req)
            await load()
        } catch {
            errorMessage = "更新失败：\(error.localizedDescription)"
        }
    }

    /// 改期 / 清除日期（清除用空字符串表示）。
    private func setDue(_ item: TodoItem, _ date: Date?) async {
        let value = date.map { TodoDue.format($0) } ?? ""
        let req = TodoPatchReq(title: nil, due: value, done: nil, sort: nil, updatedAt: item.updatedAt)
        do {
            let _: TodoItem = try await store.apiCall("/api/todos/\(item.id)", method: "PATCH", json: req)
            await load()
        } catch {
            errorMessage = "改期失败：\(error.localizedDescription)"
        }
    }

    private func remove(_ item: TodoItem) async {
        let _: EmptyData = (try? await store.apiCall("/api/todos/\(item.id)", method: "DELETE")) ?? EmptyData()
        await load()
    }

    /// 从归档恢复到待办列表。
    private func restore(_ item: TodoItem) async {
        let req = TodoPatchReq(title: nil, due: nil, done: false, sort: nil, updatedAt: item.updatedAt)
        do {
            let _: TodoItem = try await store.apiCall("/api/todos/\(item.id)", method: "PATCH", json: req)
            await load()
        } catch {
            errorMessage = "恢复失败：\(error.localizedDescription)"
        }
    }

    /// 清空归档：仅删除已完成项，未完成的一条不动。
    private func clearArchive() async {
        let done = archived
        guard !done.isEmpty else { return }
        for item in done {
            let _: EmptyData = (try? await store.apiCall("/api/todos/\(item.id)", method: "DELETE")) ?? EmptyData()
        }
        await load()
    }
}

/// 待办日期格式与相对描述。
enum TodoDue {
    static func format(_ d: Date) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "zh_CN")
        f.dateFormat = "yyyy-MM-dd HH:mm"
        return f.string(from: d)
    }

    static func parse(_ s: String?) -> Date? {
        guard let s = s, !s.isEmpty else { return nil }
        let f = DateFormatter()
        f.locale = Locale(identifier: "zh_CN")
        f.dateFormat = "yyyy-MM-dd HH:mm"
        if let d = f.date(from: s) { return d }
        f.dateFormat = "yyyy-MM-dd"
        return f.date(from: s)
    }

    /// 「今天 18:00」「明天 09:30」「11月30日 18:00」，逾期标注。
    static func label(_ s: String?) -> (text: String, overdue: Bool)? {
        guard let d = parse(s) else { return nil }
        let cal = Calendar.current
        let time = DateFormatter()
        time.locale = Locale(identifier: "zh_CN")
        time.dateFormat = "HH:mm"
        let hm = time.string(from: d)

        let day: String
        if cal.isDateInToday(d) {
            day = "今天"
        } else if cal.isDateInTomorrow(d) {
            day = "明天"
        } else if cal.isDateInYesterday(d) {
            day = "昨天"
        } else {
            let f = DateFormatter()
            f.locale = Locale(identifier: "zh_CN")
            f.dateFormat = "M月d日"
            day = f.string(from: d)
        }
        return ("\(day) \(hm)", d < Date())
    }
}

struct TodoRow: View {
    let item: TodoItem
    var onToggle: () -> Void
    var onDelete: () -> Void
    var onChangeDue: (Date?) -> Void

    @State private var showDueEditor = false

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Button(action: onToggle) {
                ZStack {
                    RoundedRectangle(cornerRadius: 5, style: .continuous)
                        .strokeBorder(item.done ? Palette.online : Color.secondary.opacity(0.6), lineWidth: 1.4)
                        .frame(width: 17, height: 17)
                    if item.done {
                        Icon.check.body(size: 11).foregroundStyle(Palette.online)
                    }
                }
                .frame(width: 22, height: 22)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .padding(.top, 1)

            VStack(alignment: .leading, spacing: 4) {
                Text(item.title)
                    .font(.system(size: 13))
                    .strikethrough(item.done, color: .secondary)
                    .foregroundStyle(item.done ? .secondary : .primary)
                    .fixedSize(horizontal: false, vertical: true)

                if let due = TodoDue.label(item.due) {
                    Button {
                        showDueEditor = true
                    } label: {
                        HStack(spacing: 4) {
                            Icon.almanac.body(size: 9.5)
                            Text(due.text).font(.system(size: 10.5))
                        }
                        .foregroundStyle(due.overdue && !item.done ? Color.red : Color.secondary)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(
                            Capsule().fill(due.overdue && !item.done
                                           ? Color.red.opacity(0.10)
                                           : Color.primary.opacity(0.05))
                        )
                        .contentShape(Capsule())
                    }
                    .buttonStyle(.plain)
                    .help("点击修改日期")
                    .popover(isPresented: $showDueEditor, arrowEdge: .bottom) {
                        DueEditorPopover(initial: TodoDue.parse(item.due) ?? Date()) { date in
                            showDueEditor = false
                            onChangeDue(date)
                        } onClear: {
                            showDueEditor = false
                            onChangeDue(nil)
                        }
                    }
                }
            }

            Spacer(minLength: 4)

            Button(action: onDelete) {
                Icon.close.body(size: 11)
                    .foregroundStyle(.tertiary)
                    .frame(width: 22, height: 22)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("删除")
        }
        .padding(.vertical, 8)
    }
}

/// 归档行：样式比主列表更弱（更小、更灰），但保留恢复/删除两个动作。
struct ArchivedTodoRow: View {
    let item: TodoItem
    var onRestore: () -> Void
    var onDelete: () -> Void

    @State private var hovered = false

    var body: some View {
        HStack(spacing: 8) {
            Icon.check.body(size: 11).foregroundStyle(Palette.online.opacity(0.8))

            Text(item.title)
                .font(.system(size: 12))
                .strikethrough(true, color: .secondary)
                .foregroundStyle(.secondary)
                .lineLimit(2)
                .fixedSize(horizontal: false, vertical: true)

            Spacer(minLength: 6)

            if let d = Date.fromISO(item.updatedAt) {
                Text(d.shortDate)
                    .font(.system(size: 10))
                    .foregroundStyle(.tertiary)
            }

            HStack(spacing: 2) {
                Button(action: onRestore) {
                    Text("恢复")
                        .font(.system(size: 10.5))
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Capsule().fill(Color.primary.opacity(0.06)))
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .help("恢复到待办列表")

                Button(action: onDelete) {
                    Icon.trash.body(size: 11)
                        .foregroundStyle(.tertiary)
                        .frame(width: 20, height: 20)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("彻底删除")
            }
            .opacity(hovered ? 1 : 0.55)
        }
        .padding(.vertical, 7)
        .onHover { hovered = $0 }
    }
}

/// 待办改期气泡。
struct DueEditorPopover: View {
    let initial: Date
    var onSave: (Date) -> Void
    var onClear: () -> Void

    @State private var date: Date

    init(initial: Date, onSave: @escaping (Date) -> Void, onClear: @escaping () -> Void) {
        self.initial = initial
        self.onSave = onSave
        self.onClear = onClear
        _date = State(initialValue: initial)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            DatePicker("截止时间", selection: $date, displayedComponents: [.date, .hourAndMinute])
                .font(.system(size: 12))
            HStack {
                Button("清除日期") { onClear() }
                    .buttonStyle(.borderless)
                    .foregroundStyle(.red)
                Spacer()
                Button("取消") {}
                    .buttonStyle(.borderless)
                    .hidden()
                Button("确定") { onSave(date) }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
            }
        }
        .padding(12)
        .frame(width: 260)
    }
}

// MARK: - 文件快传

struct TransferPage: View {
    @EnvironmentObject var store: Store
    @State private var files: [FileMeta] = []
    @State private var uploadText = ""
    @State private var isUploading = false
    @State private var hoveredId: String?
    @State private var confirmDelete: FileMeta?

    /// 收件箱视图：列表 / 图标。
    @AppStorage("transfer.view") private var viewMode = "list"

    private let gridColumns = [GridItem(.adaptive(minimum: 108, maximum: 140), spacing: 12)]

    var body: some View {
        VStack(alignment: .leading, spacing: Space.l) {
            HStack(spacing: Space.m) {
                Button {
                    pickAndUpload()
                } label: {
                    HStack(spacing: 6) {
                        if isUploading {
                            ProgressView().controlSize(.small)
                        } else {
                            Icon.transfer.body(size: 13)
                        }
                        Text(isUploading ? "上传中…" : "选择文件发送到这台设备")
                            .font(.system(size: 12.5))
                    }
                }
                .buttonStyle(.borderedProminent)
                .disabled(isUploading)

                Spacer()

                viewToggle
            }

            if !uploadText.isEmpty {
                Text(uploadText).font(.system(size: 11)).foregroundStyle(.secondary)
            }

            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Text("收件箱").font(.system(size: 12, weight: .semibold)).foregroundStyle(.secondary)
                    Text("\(files.count) 个文件")
                        .font(.system(size: 10.5))
                        .foregroundStyle(.tertiary)
                    Spacer()
                }

                if files.isEmpty {
                    VStack(spacing: 6) {
                        Icon.folder.body(size: 24).foregroundStyle(.quaternary)
                        Text("暂无文件").font(.system(size: 12)).foregroundStyle(.tertiary)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 18)
                } else if viewMode == "grid" {
                    LazyVGrid(columns: gridColumns, spacing: 12) {
                        ForEach(files) { f in
                            FileTile(meta: f,
                                     hovered: hoveredId == f.id,
                                     onOpen: { open(f) },
                                     onDelete: { confirmDelete = f })
                                .onHover { inside in
                                    hoveredId = inside ? f.id : (hoveredId == f.id ? nil : hoveredId)
                                }
                        }
                    }
                } else {
                    VStack(spacing: 0) {
                        ForEach(files) { f in
                            FileRow(meta: f,
                                    hovered: hoveredId == f.id,
                                    onOpen: { open(f) },
                                    onDelete: { confirmDelete = f })
                                .onHover { inside in
                                    hoveredId = inside ? f.id : (hoveredId == f.id ? nil : hoveredId)
                                }
                            if f.id != files.last?.id {
                                Rectangle().fill(Palette.hairline).frame(height: 1)
                            }
                        }
                    }
                }
            }
            .card(padding: 14)
        }
        .task { await load() }
        .onReceive(NotificationCenter.default.publisher(for: .fileReceivedRemote)) { _ in
            Task { @MainActor in await load() }
        }
        .confirmationDialog(
            "删除这个文件？",
            isPresented: Binding(get: { confirmDelete != nil }, set: { if !$0 { confirmDelete = nil } }),
            titleVisibility: .visible
        ) {
            Button("删除", role: .destructive) {
                if let f = confirmDelete { Task { @MainActor in await delete(f) } }
                confirmDelete = nil
            }
            Button("取消", role: .cancel) { confirmDelete = nil }
        } message: {
            Text("将从本机收件箱彻底删除「\(confirmDelete?.filename ?? "")」，无法恢复。")
        }
    }

    private var viewToggle: some View {
        HStack(spacing: 2) {
            toggleButton("list", icon: .list, help: "列表视图")
            toggleButton("grid", icon: .grid, help: "图标视图")
        }
        .padding(2)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(Color.primary.opacity(0.05))
        )
    }

    private func toggleButton(_ mode: String, icon: Icon, help: String) -> some View {
        Button {
            viewMode = mode
        } label: {
            icon.body(size: 12)
                .foregroundStyle(viewMode == mode ? Color.primary : Color.secondary)
                .frame(width: 26, height: 20)
                .background(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(viewMode == mode ? Color.primary.opacity(0.09) : Color.clear)
                )
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(help)
    }

    /// 打开收件箱文件：图片/文本走内置查看器，其余交给系统默认应用。
    private func open(_ f: FileMeta) {
        Task { @MainActor in
            guard let url = try? await store.downloadTemp(fileId: f.id, filename: f.filename) else { return }
            store.openFile(url)
        }
    }

    private func delete(_ f: FileMeta) async {
        do {
            try await store.deleteFile(id: f.id)
            uploadText = "已删除：\(f.filename)"
            await load()
        } catch {
            uploadText = "删除失败：\(error.localizedDescription)"
        }
    }

    private func pickAndUpload() {
        let panel = NSOpenPanel()
        panel.title = "发送文件"
        panel.message = "选择要发送到这台设备的文件（支持断点续传，不限制大小）"
        panel.prompt = "发送"
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.begin { resp in
            guard resp == .OK, let url = panel.url else { return }
            Task { @MainActor in
                isUploading = true
                do {
                    try await store.upload(fileURL: url) { _, text in
                        Task { @MainActor in uploadText = text }
                    }
                    uploadText = "已发送：\(url.lastPathComponent)"
                    await load()
                } catch {
                    uploadText = "上传失败：\(error.localizedDescription)"
                }
                isUploading = false
            }
        }
    }

    private func load() async {
        if let result: FilesData = try? await store.apiCall("/api/files") {
            files = result.files
        }
    }
}

/// 收件箱列表行。
struct FileRow: View {
    let meta: FileMeta
    let hovered: Bool
    var onOpen: () -> Void
    var onDelete: () -> Void

    private var kind: FileKind { FileKind(name: meta.filename) }

    var body: some View {
        HStack(spacing: 10) {
            ZStack {
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(kind.tint.opacity(0.14))
                kind.icon.body(size: 14).foregroundStyle(kind.tint)
            }
            .frame(width: 28, height: 28)

            VStack(alignment: .leading, spacing: 1) {
                Text(meta.filename)
                    .font(.system(size: 12.5))
                    .lineLimit(1)
                    .truncationMode(.middle)
                Text(ByteCountFormatter.string(fromByteCount: meta.bytes, countStyle: .file))
                    .font(.system(size: 10))
                    .foregroundStyle(.tertiary)
            }

            Spacer(minLength: 6)

            if hovered {
                Button(action: onOpen) {
                    Text("打开").font(.system(size: 11))
                }
                .buttonStyle(.borderless)

                Button(action: onDelete) {
                    Icon.trash.body(size: 12).foregroundStyle(.red)
                        .frame(width: 22, height: 22)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("删除")
            } else {
                Text(shortDate)
                    .font(.system(size: 10))
                    .foregroundStyle(.tertiary)
            }
        }
        .padding(.vertical, 7)
        .contentShape(Rectangle())
        .onTapGesture(count: 2) { onOpen() }
    }

    private var shortDate: String {
        guard let d = Date.fromISO(meta.createdAt) else { return "" }
        return Calendar.current.isDateInToday(d) ? d.shortTime : d.shortDate
    }
}

/// 收件箱图标视图。
struct FileTile: View {
    let meta: FileMeta
    let hovered: Bool
    var onOpen: () -> Void
    var onDelete: () -> Void

    private var kind: FileKind { FileKind(name: meta.filename) }

    var body: some View {
        VStack(spacing: 6) {
            ZStack(alignment: .topTrailing) {
                RoundedRectangle(cornerRadius: 11, style: .continuous)
                    .fill(kind.tint.opacity(0.13))
                    .frame(height: 66)
                    .overlay(
                        kind.icon.body(size: 24).foregroundStyle(kind.tint)
                    )

                if hovered {
                    Button(action: onDelete) {
                        ZStack {
                            Circle().fill(Color(nsColor: .controlBackgroundColor))
                                .frame(width: 19, height: 19)
                                .shadow(color: .black.opacity(0.12), radius: 2, y: 1)
                            Icon.close.body(size: 8.5).foregroundStyle(.red)
                        }
                        .contentShape(Circle())
                    }
                    .buttonStyle(.plain)
                    .help("删除")
                    .offset(x: 5, y: -5)
                }
            }

            Text(meta.filename)
                .font(.system(size: 10.5))
                .lineLimit(2)
                .multilineTextAlignment(.center)
                .truncationMode(.middle)
                .frame(maxWidth: .infinity)

            Text(ByteCountFormatter.string(fromByteCount: meta.bytes, countStyle: .file))
                .font(.system(size: 9.5))
                .foregroundStyle(.tertiary)
        }
        .padding(8)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(hovered ? Color.primary.opacity(0.055) : Color.clear)
        )
        .contentShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .onTapGesture(count: 2) { onOpen() }
    }
}

/// 按扩展名判断文件类型，决定图标与配色。
enum FileKind {
    case image, doc, archive, audio, video, code, other

    init(name: String) {
        let ext = (name as NSString).pathExtension.lowercased()
        switch ext {
        case "png", "jpg", "jpeg", "gif", "heic", "webp", "tiff", "bmp", "svg":
            self = .image
        case "pdf", "doc", "docx", "pages", "txt", "md", "rtf", "xls", "xlsx", "csv", "numbers", "ppt", "pptx", "key":
            self = .doc
        case "zip", "rar", "7z", "tar", "gz", "dmg", "iso":
            self = .archive
        case "mp3", "wav", "flac", "aac", "m4a":
            self = .audio
        case "mp4", "mov", "mkv", "avi", "webm":
            self = .video
        case "swift", "rs", "js", "ts", "py", "go", "java", "json", "yml", "yaml", "sh", "toml":
            self = .code
        default:
            self = .other
        }
    }

    var icon: Icon {
        switch self {
        case .image: return .photo
        case .audio: return .music
        case .video: return .play
        case .code: return .memo
        default: return .folder
        }
    }

    /// 文件类型靠图标区分，颜色统一，列表才不花。
    var tint: Color { Palette.accent }
}

// MARK: - 备忘录（瀑布流）

struct MemoPage: View {
    @ObservedObject private var store = MemoStore.shared
    @Environment(\.colorScheme) private var scheme

    @State private var editing: Memo?
    @State private var isNew = false
    // 批量编辑：多选 → 统一改配色 / 置顶 / 删除。
    @State private var selectMode = false
    @State private var selected: Set<String> = []
    @State private var showColorPicker = false
    @State private var confirmBatchDelete = false
    /// 搜索：便签一多就只能靠置顶和颜色找，等于没有检索。这里按正文做不区分大小写的包含匹配。
    @State private var query = ""
    @FocusState private var searchFocused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .center, spacing: Space.m) {
                Text(subtitle)
                    .font(Type.caption)
                    .foregroundStyle(.secondary)
                Spacer()
                Button {
                    selectMode.toggle()
                    selected.removeAll()
                } label: {
                    Text(selectMode ? "完成" : "批量编辑")
                        .font(.system(size: 12))
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .disabled(store.memos.isEmpty)

                Button {
                    isNew = true
                    editing = Memo(colorIndex: Int.random(in: 0..<Memo.palette.count))
                } label: {
                    HStack(spacing: 5) {
                        Icon.plus.body(size: 11)
                        Text("新建便签").font(.system(size: 12))
                    }
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
            }

            if !store.memos.isEmpty {
                searchBar
            }

            if store.memos.isEmpty {
                VStack(spacing: 8) {
                    Icon.memo.body(size: 30).foregroundStyle(.quaternary)
                    Text("便签会以瀑布流排布，长短错落")
                        .font(.system(size: 11.5))
                        .foregroundStyle(.tertiary)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 56)
            } else if visible.isEmpty {
                VStack(spacing: 8) {
                    Icon.reader.body(size: 26).foregroundStyle(.quaternary)
                    Text("没有提到「\(query)」的便签")
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                    Button("清空搜索") { query = "" }
                        .buttonStyle(.link)
                        .font(.system(size: 11))
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 48)
            } else {
                // 两列瀑布流：按估算高度往矮的那一列放，视觉更平衡。
                let cols = distribute(visible)
                HStack(alignment: .top, spacing: 12) {
                    column(cols.0)
                    column(cols.1)
                }
            }

            // 批量操作条：进入选择模式且至少选中一条时出现。
            if selectMode, !selected.isEmpty {
                batchBar
            }
        }
        .popover(isPresented: $showColorPicker, arrowEdge: .bottom) {
            batchColorPicker
        }
        .confirmationDialog("删除选中的 \(selected.count) 条便签？", isPresented: $confirmBatchDelete, titleVisibility: .visible) {
            Button("删除", role: .destructive) {
                store.batchDelete(selected)
                selected.removeAll()
                if store.memos.isEmpty { selectMode = false }
            }
            Button("取消", role: .cancel) {}
        }
        .onAppear {
            // 验收用：--memo-edit 直接打开编辑器（没有便签就开一个空白草稿）。
            if LaunchConfig.flag("memo-edit"), editing == nil {
                editing = store.sorted.first ?? Memo(colorIndex: 0)
                isNew = store.memos.isEmpty
            }
        }
        .sheet(item: $editing) { memo in
            MemoEditor(memo: memo, isNew: isNew) { saved in
                if isNew {
                    store.add(saved)
                } else {
                    store.update(saved)
                }
                editing = nil
            } onCancel: {
                editing = nil
            }
        }
    }

    /// 命中规则：正文包含关键字（忽略大小写与首尾空白）。
    /// 不做分词、不搜颜色/置顶状态——一个搜索框只该做一件事。
    private var visible: [Memo] {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !q.isEmpty else { return store.sorted }
        return store.sorted.filter { $0.text.lowercased().contains(q) }
    }

    private var searchBar: some View {
        HStack(spacing: 7) {
            Icon.search.body(size: 12).foregroundStyle(.secondary)
            TextField("搜索便签内容", text: $query)
                .textFieldStyle(.plain)
                .font(.system(size: 12))
                .focused($searchFocused)
            if !query.isEmpty {
                Text("\(visible.count) 条")
                    .font(.system(size: 10.5))
                    .foregroundStyle(.tertiary)
                Button {
                    query = ""
                } label: {
                    Icon.close.body(size: 9).foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .help("清空")
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .background(RoundedRectangle(cornerRadius: 9, style: .continuous)
            .fill(Color.primary.opacity(0.05)))
        .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous)
            .strokeBorder(searchFocused ? Palette.accent.opacity(0.45) : Color.clear, lineWidth: 1))
        .onTapGesture { searchFocused = true }
    }

    private func column(_ memos: [Memo]) -> some View {
        VStack(spacing: 12) {
            ForEach(memos) { memo in
                MemoCard(memo: memo, scheme: scheme,
                         selectMode: selectMode,
                         selected: selected.contains(memo.id)) {
                    if selectMode {
                        // 选择模式：点卡片就是选/不选。
                        if selected.contains(memo.id) {
                            selected.remove(memo.id)
                        } else {
                            selected.insert(memo.id)
                        }
                    } else {
                        editing = memo
                        isNew = false
                    }
                } onPin: {
                    store.togglePin(memo)
                } onDelete: {
                    store.delete(memo)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .top)
    }

    private var subtitle: String {
        if selectMode {
            return selected.isEmpty
                ? "批量编辑：点卡片选中，可多选"
                : "已选 \(selected.count) / \(store.memos.count) 条"
        }
        return store.memos.isEmpty ? "还没有便签，记一条试试" : "\(store.memos.count) 条便签 · 仅存本机"
    }

    // MARK: 批量操作条

    private var batchBar: some View {
        HStack(spacing: 8) {
            Button {
                showColorPicker = true
            } label: {
                HStack(spacing: 4) {
                    Icon.photo.body(size: 11)
                    Text("改配色").font(.system(size: 11))
                }
            }
            .buttonStyle(.bordered)
            .controlSize(.small)

            Button {
                store.batchSetPinned(selected, pinned: true)
            } label: {
                Text("置顶").font(.system(size: 11))
            }
            .buttonStyle(.bordered)
            .controlSize(.small)

            Button {
                store.batchSetPinned(selected, pinned: false)
            } label: {
                Text("取消置顶").font(.system(size: 11))
            }
            .buttonStyle(.bordered)
            .controlSize(.small)

            Button(role: .destructive) {
                confirmBatchDelete = true
            } label: {
                Text("删除").font(.system(size: 11))
            }
            .buttonStyle(.bordered)
            .controlSize(.small)

            Spacer()

            if selected.count < store.memos.count {
                Button("全选") { selected = Set(store.memos.map(\.id)) }
                    .buttonStyle(.borderless)
                    .font(.system(size: 11))
            }
            Button("清除选择") { selected.removeAll() }
                .buttonStyle(.borderless)
                .font(.system(size: 11))
        }
        .padding(8)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous)
            .fill(Color.primary.opacity(0.05)))
    }

    /// 批量改配色的弹层：六个便签色任选。
    private var batchColorPicker: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("为选中的 \(selected.count) 条便签统一改配色")
                .font(.system(size: 12, weight: .medium))
            HStack(spacing: 8) {
                ForEach(Memo.palette.indices, id: \.self) { idx in
                    Circle()
                        .fill(scheme == .dark ? Memo.palette[idx].opacity(0.5) : Memo.palette[idx])
                        .frame(width: 22, height: 22)
                        .overlay(Circle().strokeBorder(Color.primary.opacity(0.15), lineWidth: 1))
                        .onTapGesture {
                            store.batchApplyColor(selected, colorIndex: idx)
                            showColorPicker = false
                        }
                        .help(Memo.paletteNames[idx])
                }
            }
        }
        .padding(14)
    }

    /// 贪心分列：每条按内容长度估高，放入当前较矮的一列。
    private func distribute(_ memos: [Memo]) -> ([Memo], [Memo]) {
        var left: [Memo] = []
        var right: [Memo] = []
        var leftH: CGFloat = 0
        var rightH: CGFloat = 0
        for m in memos {
            let h = estimatedHeight(m)
            if leftH <= rightH {
                left.append(m)
                leftH += h
            } else {
                right.append(m)
                rightH += h
            }
        }
        return (left, right)
    }

    /// 粗估卡片高度：中文按每行约 17 字（列宽约 300pt / 13pt 字号）估算。
    private func estimatedHeight(_ m: Memo) -> CGFloat {
        let charsPerLine = 17.0
        let plain = MemoParser.plainText(m.text, limit: 400)
        let lines = max(1, ceil(Double(plain.count) / charsPerLine))
        let body = min(lines, 14) * 19.0
        return CGFloat(34 + body + 26)
    }
}

struct MemoCard: View {
    let memo: Memo
    let scheme: ColorScheme
    /// 批量编辑模式：点卡片变成勾选，勾上显示角标。
    var selectMode: Bool = false
    var selected: Bool = false
    var onEdit: () -> Void
    var onPin: () -> Void
    var onDelete: () -> Void

    @State private var hovered = false

    private var bg: Color {
        // 深色下压暗，避免便签色刺眼；浅色下保留纸质感。
        scheme == .dark ? memo.tint.opacity(0.22) : memo.tint.opacity(0.62)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if memo.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                Text("（空白便签）")
                    .font(.system(size: 12.5))
                    .foregroundStyle(cardInk.opacity(0.6))
                    .frame(maxWidth: .infinity, alignment: .leading)
            } else {
                // 便签里的加粗 / 序号 / 表格 / 图片都按真实排版渲染，卡片就是它的缩略版。
                MemoRichText(text: memo.text,
                             compact: true,
                             foreground: cardInk,
                             dimImages: scheme == .dark)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }

            HStack(spacing: 6) {
                Text(dateLabel)
                    .font(.system(size: 9.5))
                    .foregroundStyle(scheme == .dark ? Color.white.opacity(0.45) : Color.black.opacity(0.38))
                Spacer(minLength: 0)
                if hovered {
                    Button(action: onPin) {
                        Text(memo.pinned ? "取消置顶" : "置顶")
                            .font(.system(size: 9))
                            .foregroundStyle(Color.black.opacity(0.45))
                            .padding(.horizontal, 4)
                            .frame(height: 16)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help(memo.pinned ? "取消置顶" : "置顶")

                    Button(action: onDelete) {
                        Icon.trash.body(size: 10)
                            .foregroundStyle(Color.black.opacity(0.45))
                            .frame(width: 18, height: 16)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help("删除")
                } else if memo.pinned {
                    Text("置顶")
                        .font(.system(size: 9))
                        .foregroundStyle(scheme == .dark ? Color.white.opacity(0.55) : Color.black.opacity(0.42))
                }
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 13, style: .continuous)
                .fill(bg)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 13, style: .continuous)
                .strokeBorder(Color.black.opacity(scheme == .dark ? 0.10 : 0.05), lineWidth: 1)
        )
        .shadow(color: .black.opacity(hovered ? 0.10 : 0.05), radius: hovered ? 6 : 3, y: 2)
        .contentShape(RoundedRectangle(cornerRadius: 13, style: .continuous))
        .onTapGesture { onEdit() }
        .onHover { hovered = $0 }
        .overlay(alignment: .topLeading) {
            // 批量编辑模式：左上角勾选角标。
            if selectMode {
                ZStack {
                    Circle()
                        .fill(selected ? Palette.accent : Color.primary.opacity(0.10))
                        .overlay(Circle().strokeBorder(.white.opacity(0.7), lineWidth: 1))
                    if selected {
                        Icon.check.body(size: 9).foregroundStyle(.white)
                    }
                }
                .frame(width: 18, height: 18)
                .padding(6)
            }
        }
    }

    /// 卡片正文色：便签底色偏亮，深色模式也用深字保证对比度。
    private var cardInk: Color {
        scheme == .dark ? Color.white.opacity(0.92) : Color.black.opacity(0.82)
    }

    private var dateLabel: String {
        let cal = Calendar.current
        if cal.isDateInToday(memo.updatedAt) {
            return "今天 " + memo.updatedAt.shortTime
        }
        let f = DateFormatter()
        f.locale = Locale(identifier: "zh_CN")
        f.dateFormat = "M月d日"
        return f.string(from: memo.updatedAt)
    }
}

struct MemoEditor: View {
    @State private var draft: Memo
    let isNew: Bool
    var onSave: (Memo) -> Void
    var onCancel: () -> Void

    @Environment(\.colorScheme) private var scheme
    @StateObject private var textCtl = MemoTextController()
    @State private var showDraw = false
    @State private var imageHint = ""
    @FocusState private var titleFocus: Bool

    init(memo: Memo, isNew: Bool, onSave: @escaping (Memo) -> Void, onCancel: @escaping () -> Void) {
        _draft = State(initialValue: memo)
        self.isNew = isNew
        self.onSave = onSave
        self.onCancel = onCancel
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline) {
                Text(isNew ? "新建便签" : "编辑便签")
                    .font(.system(size: 15, weight: .semibold))
                Spacer()
                Text("支持 **加粗** · 序号 · 表格 · 图片 · 手绘")
                    .font(.system(size: 10))
                    .foregroundStyle(.tertiary)
            }

            toolbar

            HStack(alignment: .top, spacing: 0) {
                ZStack(alignment: .topLeading) {
                    MemoTextView(text: $draft.text, controller: textCtl)
                    if draft.text.isEmpty {
                        Text("写点什么…\n第一行可以当标题，空一行分段")
                            .font(.system(size: 12.5))
                            .foregroundStyle(.tertiary)
                            .padding(.horizontal, 11)
                            .padding(.vertical, 10)
                            .allowsHitTesting(false)
                    }
                }
                .frame(width: 372, height: 306)
                .background(RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(draft.tint.opacity(scheme == .dark ? 0.14 : 0.26)))

                Rectangle().fill(Palette.hairline).frame(width: 1, height: 306).padding(.horizontal, 12)

                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 5) {
                        Text("预览").font(.system(size: 10, weight: .semibold)).foregroundStyle(.secondary)
                        Spacer()
                        if !imageHint.isEmpty {
                            Text(imageHint).font(.system(size: 9.5)).foregroundStyle(.tertiary)
                        }
                    }
                    ScrollView {
                        MemoRichText(text: draft.text, foreground: .primary)
                            .padding(10)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .scrollIndicators(.hidden)
                    .frame(width: 296, height: 280)
                    .background(RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(Color.primary.opacity(0.03)))
                }
            }

            HStack(spacing: 8) {
                Text("颜色").font(.system(size: 11)).foregroundStyle(.secondary)
                ForEach(0..<Memo.palette.count, id: \.self) { i in
                    Button {
                        draft.colorIndex = i
                    } label: {
                        Circle()
                            .fill(Memo.palette[i])
                            .frame(width: 18, height: 18)
                            .overlay(
                                Circle().strokeBorder(
                                    draft.colorIndex == i ? Color.accentColor : Color.black.opacity(0.12),
                                    lineWidth: draft.colorIndex == i ? 2 : 1
                                )
                            )
                    }
                    .buttonStyle(.plain)
                    .help(Memo.paletteNames[i])
                }
                Spacer()
            }

            HStack {
                Button("取消") { onCancel() }
                    .keyboardShortcut(.cancelAction)
                Spacer()
                Text("\(draft.text.count) 字")
                    .font(.system(size: 10.5))
                    .foregroundStyle(.tertiary)
                Button(isNew ? "添加" : "保存") {
                    onSave(draft)
                }
                .keyboardShortcut(.defaultAction)
                .buttonStyle(.borderedProminent)
                .disabled(draft.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(18)
        .frame(width: 748)
        .sheet(isPresented: $showDraw) {
            MemoDrawSheet { data in
                if let id = MemoAssets.savePNG(data) {
                    textCtl.insert("\n![](asset:\(id))\n")
                    imageHint = "已插入手绘"
                }
            }
        }
        .onAppear { textCtl.onChange = { _ in imageHint = "" } }
    }

    private var toolbar: some View {
        HStack(spacing: 4) {
            tipButton("B", help: "加粗选中文字") {
                textCtl.wrap("**", "**", placeholder: "加粗")
            }
            .font(.system(size: 12, weight: .bold))

            tipButton("1.", help: "行首插入序号") {
                textCtl.prefixLine("1. ")
            }
            tipButton("•", help: "行首插入圆点") {
                textCtl.prefixLine("- ")
            }
            tipButton(nil, symbol: "tablecells", help: "插入 3×3 表格") {
                textCtl.insert("\n| 项目 | 说明 |\n| --- | --- |\n| 内容 | 内容 |\n")
            }
            tipButton(nil, symbol: "photo", help: "插入图片") {
                importImages()
            }
            tipButton(nil, symbol: "pencil.tip.crop.circle", help: "手绘") {
                showDraw = true
            }
            Spacer()
        }
        .padding(.horizontal, 2)
    }

    private func tipButton(_ text: String?, symbol: String? = nil, help: String,
                           action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Group {
                if let text {
                    Text(text).font(.system(size: 11.5, weight: .medium))
                } else if let symbol {
                    Image(systemName: symbol).font(.system(size: 11))
                }
            }
            .foregroundStyle(.secondary)
            .frame(width: 26, height: 24)
            .background(RoundedRectangle(cornerRadius: 6, style: .continuous)
                .fill(Color.primary.opacity(0.055)))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(help)
    }

    private func importImages() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.image]
        panel.allowsMultipleSelection = true
        panel.prompt = "插入"
        guard panel.runModal() == .OK else { return }
        var inserted = 0
        for url in panel.urls {
            guard let image = NSImage(contentsOf: url), let png = image.pngPayload else { continue }
            guard let id = MemoAssets.savePNG(png) else { continue }
            textCtl.insert("\n![](asset:\(id))\n")
            inserted += 1
        }
        imageHint = inserted > 0 ? "已插入 \(inserted) 张" : "图片读取失败"
    }
}
