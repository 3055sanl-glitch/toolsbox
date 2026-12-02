import SwiftUI
import AppKit

/// 中枢首页能跳去的地方。
enum HubDestination {
    case todo, memo, transfer, monitor, feeds, watch, collaborate
}

// MARK: - 中枢首页
//
// v0.6.25：改成**模块化小组件**布局（对齐 iOS / macOS 小组件的心智）。
//
// - 首页不再写死四张卡，而是一组可增删、可换尺寸、可拖动排序的小组件；
// - 每个小组件都是一块功能的「窗口」：待办、订阅、便签、局域网、资源、天气、
//   黄历、快捷入口、曲线、一起看、传文件、AI；诗词固定在页头问候语下面，
//   日期/黄历/天气从「协作」搬到了这里（协作只做聊天）；
// - 布局落 UserDefaults，首次给一套默认排版，随时可以恢复默认。

struct HubView: View {
    @EnvironmentObject var store: Store
    @ObservedObject private var feeds = FeedsStore.shared
    @ObservedObject private var monitor = SystemMonitor.shared
    @ObservedObject private var layoutStore = HubLayoutStore.shared
    @Environment(\.layout) private var layout

    var onGo: (HubDestination) -> Void

    @State private var todos: [TodoItem] = TodoCache.items
    @AppStorage("ui.showPoem") private var showPoem = true
    @State private var editing = false
    @State private var picking = false

    private var open: [TodoItem] { todos.filter { $0.deletedAt == nil && !$0.done } }
    private var overdue: [TodoItem] {
        open.filter { (TodoDue.parse($0.due).map { $0 < Date() }) ?? false }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: layout.gap) {
                header
                grid
                if editing { editFooter }
            }
            .padding(.horizontal, layout.pagePad)
            .padding(.top, Metric.titlebarInset - 4)
            .padding(.bottom, Space.xxl)
            .frame(maxWidth: layout.contentMax)
            .frame(maxWidth: .infinity, alignment: .center)
        }
        .scrollIndicators(.hidden)
        .task { await reload() }
        // 中枢要显示 CPU/内存/磁盘，必须让采样器跑起来；离开中枢就停，省电。
        .onAppear { monitor.start() }
        .onDisappear { monitor.stop() }
        .onReceive(NotificationCenter.default.publisher(for: .todoChangedRemote)) { _ in
            Task { await reload() }
        }
        .onReceive(NotificationCenter.default.publisher(for: .hubMoveWidget)) { note in
            guard let payload = note.object as? (HubWidgetKind, Int) else { return }
            withAnimation(Motion.layout) { layoutStore.move(payload.0, by: payload.1) }
        }
        .sheet(isPresented: $picking) {
            HubWidgetPicker()
                .environmentObject(store)
        }
    }

    // MARK: 页头

    private var header: some View {
        HStack(alignment: .top, spacing: Space.xl) {
            VStack(alignment: .leading, spacing: Space.m) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(greeting).font(Type.display)
                    // 问候语下面先来一句按时间段变的贴心话，再接诗词。
                    // 字号层次：贴心话(13.5) > 诗句(12) < 问候语大字。
                    Text(warmLine)
                        .font(.system(size: 13.5, weight: .medium))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                    // 诗词常驻在问候语下面（不再单独占一张卡）。
                    // 用宋体（衬线）呈现诗句的「文气」，比黑体更像一行诗。
                    if showPoem, !store.poem.isEmpty {
                        Text(store.poem)
                            .font(.system(size: 12, design: .serif))
                            .italic()
                            .foregroundStyle(.secondary.opacity(0.9))
                            .lineLimit(2)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                HStack(spacing: Space.s) {
                    summaryPill
                    if !overdue.isEmpty {
                        Chip(text: "\(overdue.count) 项已逾期", tint: Palette.danger)
                    }
                    if !store.otherPeers.isEmpty || feeds.newCount > 0 {
                        dot
                        statusLine
                    }
                }
            }
            Spacer(minLength: Space.l)
            // 右侧一列：编辑/添加按钮在上，黄历小块贴在诗句那一行的最右边。
            VStack(alignment: .trailing, spacing: Space.m) {
                HStack(spacing: Space.s) {
                    Button {
                        withAnimation(Motion.snap) { editing.toggle() }
                        if !editing { picking = false }
                    } label: {
                        HStack(spacing: 4) {
                            Icon.settings.body(size: 9)
                            Text(editing ? "完成" : "编辑")
                                .font(Type.caption)
                        }
                        .padding(.horizontal, Space.m)
                        .frame(height: 24)
                        .background(Capsule().fill(editing ? Palette.accent.opacity(0.16)
                                                          : Color.primary.opacity(0.05)))
                        .foregroundStyle(editing ? Palette.accent : Color.secondary)
                        .contentShape(Capsule())
                    }
                    .buttonStyle(.plain)
                    .help(editing ? "退出编辑" : "编辑中枢布局：换尺寸、删除、拖动排序")

                    Button { picking = true } label: {
                        Icon.plus.body(size: 10)
                            .foregroundStyle(Palette.accent)
                            .frame(width: 24, height: 24)
                            .background(Circle().fill(Palette.accent.opacity(0.12)))
                            .contentShape(Circle())
                    }
                    .buttonStyle(.plain)
                    .help("添加小组件")
                }
                .padding(.top, 4)

                HeaderAlmanacChip()
                    .environmentObject(store)
                    .frame(maxWidth: 250)
                    .padding(.top, 2)
            }
            .frame(maxWidth: 260)
        }
        .padding(.bottom, Space.xs)
    }

    private var summaryPill: some View {
        Group {
            if open.isEmpty {
                Text("今天没有必须处理的事")
                    .font(Type.callout)
                    .foregroundStyle(.secondary)
            } else {
                Button { onGo(.todo) } label: {
                    HStack(spacing: Space.xs) {
                        Text("\(open.count) 项待办在等你")
                            .font(Type.callout)
                            .foregroundStyle(.secondary)
                        Icon.chevron.body(size: 9).foregroundStyle(.tertiary)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("打开待办")
            }
        }
    }

    private var statusLine: some View {
        HStack(spacing: Space.s) {
            if !store.otherPeers.isEmpty {
                Button { onGo(.collaborate) } label: {
                    Text("\(store.otherPeers.count) 台设备在线")
                        .font(Type.caption)
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .help("打开协作")
                dot
            }
            if feeds.newCount > 0 {
                Button { onGo(.feeds) } label: {
                    Text("\(feeds.newCount) 条新内容")
                        .font(Type.caption)
                        .foregroundStyle(Palette.warn)
                }
                .buttonStyle(.plain)
                .help("打开订阅")
            } else {
                Text("\(feeds.items.count) 条内容已缓存")
                    .font(Type.caption)
                    .foregroundStyle(.tertiary)
            }
        }
    }

    private var dot: some View {
        Circle().fill(Color.primary.opacity(0.22)).frame(width: 2.5, height: 2.5)
    }

    /// 按时间段分的问候 + 一句贴心话：深夜不再是干巴巴的「夜深了」。
    private var dayPhase: (title: String, warm: String) {
        switch Calendar.current.component(.hour, from: Date()) {
        case 5..<11: return ("早上好", "新的一天，慢慢来，不着急。")
        case 11..<14: return ("中午好", "忙了一上午，记得好好吃饭。")
        case 14..<18: return ("下午好", "泡杯茶，让节奏慢下来。")
        case 18..<23: return ("晚上好", "今天辛苦了，做点喜欢的事吧。")
        default: return ("夜深了", "放下一天的疲惫，早点休息。")
        }
    }

    private var greeting: String { dayPhase.title }
    private var warmLine: String { dayPhase.warm }

    // MARK: 小组件网格（一行四格）

    private var grid: some View {
        VStack(spacing: layout.gap) {
            ForEach(HubRowPlan.plan(layoutStore.items)) { row in
                rowView(row)
            }
        }
        // 增删、排序、换跨度时的整体重排都交给这一条动画。
        .animation(Motion.layout, value: layoutStore.items)
    }

    @ViewBuilder
    private func rowView(_ row: HubRowPlan) -> some View {
        GeometryReader { geo in
            let widths = row.widths(in: geo.size.width, gap: layout.gap)
            HStack(spacing: layout.gap) {
                ForEach(Array(row.items.enumerated()), id: \.element) { idx, item in
                    widgetView(item)
                        .frame(width: idx < widths.count ? widths[idx] : 0)
                }
            }
        }
        .frame(height: row.height(compact: layout.isCompact))
    }

    private func widgetView(_ item: HubWidgetItem) -> some View {
        GeometryReader { geo in
            HubWidgetShell(item: item,
                           subtitle: subtitle(for: item.kind),
                           editing: editing,
                           onOpen: { open(item.kind) },
                           onCycleSize: { withAnimation(Motion.layout) { layoutStore.cycleSize(item.kind) } },
                           onRemove: { withAnimation(Motion.layout) { layoutStore.remove(item.kind) } }) {
                HubWidgetBody(item: item, onGo: onGo)
            }
            // 右下角拖拽调宽：拖过的格数即目标跨度，松手落定。
            .overlay(alignment: .bottomTrailing) {
                HubResizeHandle(item: item, cardWidth: geo.size.width, gap: layout.gap) { span in
                    withAnimation(Motion.layout) { layoutStore.setSize(item.kind, span: span) }
                }
                .padding(7)
            }
        }
        .frame(height: item.size.height(compact: layout.isCompact))
        // 换跨度：宽度/高度由行布局动画，这里给卡片本体一个轻微的「落定」弹性。
        .animation(Motion.layout, value: item.size)
        .draggable(item.kind.rawValue) {
            Text(item.kind.title)
                .font(Type.caption)
                .padding(6)
                .background(Capsule().fill(Palette.accent.opacity(0.15)))
        }
        .dropDestination(for: String.self) { payload, _ in
            guard let raw = payload.first,
                  let kind = HubWidgetKind(rawValue: raw), kind != item.kind else { return false }
            withAnimation(Motion.layout) { layoutStore.move(kind: kind, before: item.kind) }
            return true
        }
    }

    private func subtitle(for kind: HubWidgetKind) -> String {
        switch kind {
        case .todo: return open.isEmpty ? "清空了" : "\(open.count) 项未完成"
        case .feeds: return feeds.newCount > 0 ? "\(feeds.newCount) 条未看" : "\(feeds.items.count) 条已缓存"
        case .device: return store.otherPeers.isEmpty ? "只看到本机" : "\(store.otherPeers.count) 台在线"
        case .system: return "\(monitor.cores) 核"
        case .memo: return MemoStore.shared.memos.isEmpty ? "" : "\(MemoStore.shared.memos.count) 张"
        case .weather: return ""
        case .monitor: return "近 90 秒"
        case .ai: return store.aiProfiles.isEmpty ? "" : "\(store.aiProfiles.count) 个"
        default: return ""
        }
    }

    /// 点卡片：能直接进对应页面。
    private func open(_ kind: HubWidgetKind) {
        switch kind {
        case .todo: onGo(.todo)
        case .feeds: onGo(.feeds)
        case .memo: onGo(.memo)
        case .device, .ai: onGo(.collaborate)
        case .system, .monitor: onGo(.monitor)
        case .watch: onGo(.watch)
        case .transfer: onGo(.transfer)
        case .weather: store.requestedTab = .settings
        case .quick:
            break   // 本身就是内容，不跳转
        }
    }

    // MARK: 编辑态页脚

    private var editFooter: some View {
        HStack(spacing: Space.m) {
            Text("拖动卡片可排序 · 左上角胶囊换跨度（一格～整行） · 右上角叉号删除")
                .font(Type.caption)
                .foregroundStyle(.tertiary)
            Spacer(minLength: Space.m)
            Button {
                withAnimation(Motion.layout) { layoutStore.reset() }
            } label: {
                Text("恢复默认布局")
                    .font(Type.caption)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, Space.m)
                    .frame(height: 24)
                    .background(Capsule().fill(Color.primary.opacity(0.05)))
            }
            .buttonStyle(.plain)
        }
        .padding(.top, Space.xs)
    }

    // MARK: 数据

    private func reload() async {
        if let list: [TodoItem] = try? await store.apiCall("/api/todos") {
            todos = list
            TodoCache.items = list
            TodoCache.loaded = true
            TodoReminder.shared.reschedule(list)
        }
    }
}

// MARK: - 添加小组件

/// 一个轻量选择面板：列出还没加进布局的小组件，点一下就加到末尾。
struct HubWidgetPicker: View {
    @ObservedObject private var layoutStore = HubLayoutStore.shared
    @Environment(\.dismiss) private var dismiss

    private let columns = [GridItem(.flexible(), spacing: Space.m),
                           GridItem(.flexible(), spacing: Space.m)]

    var body: some View {
        VStack(alignment: .leading, spacing: Space.l) {
            HStack {
                VStack(alignment: .leading, spacing: 1) {
                    Text("添加小组件").font(Type.heading)
                    Text("共 \(HubWidgetKind.allCases.count) 个可用功能，已放 \(layoutStore.items.count) 个")
                        .font(Type.caption)
                        .foregroundStyle(.tertiary)
                }
                Spacer()
                Button("完成") { dismiss() }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
            }

            ScrollView {
                if layoutStore.available.isEmpty {
                    Text("所有小组件都已经在中枢上了。")
                        .font(Type.callout)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.vertical, Space.xxl)
                } else {
                    LazyVGrid(columns: columns, spacing: Space.m) {
                        ForEach(layoutStore.available) { kind in
                            tile(kind)
                        }
                    }
                }
            }
            .scrollIndicators(.hidden)

            Divider()
            HStack {
                Text("布局会自动保存，随时可以恢复默认。")
                    .font(Type.caption)
                    .foregroundStyle(.tertiary)
                Spacer()
                Button("恢复默认布局") {
                    withAnimation(Motion.layout) { layoutStore.reset() }
                }
                .buttonStyle(.plain)
                .font(Type.caption)
                .foregroundStyle(Palette.accent)
            }
        }
        .padding(Space.xl)
        .frame(width: 520, height: 480)
    }

    private func tile(_ kind: HubWidgetKind) -> some View {
        Button {
            withAnimation(Motion.layout) { layoutStore.add(kind) }
        } label: {
            HStack(alignment: .top, spacing: Space.m) {
                ZStack {
                    RoundedRectangle(cornerRadius: Radius.chip, style: .continuous)
                        .fill(kind.tint.opacity(0.14))
                    kind.icon.body(size: 12).foregroundStyle(kind.tint)
                }
                .frame(width: 26, height: 26)

                VStack(alignment: .leading, spacing: 2) {
                    Text(kind.title).font(Type.callout).fontWeight(.medium)
                    Text(kind.summary)
                        .font(Type.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
                Icon.plus.body(size: 9).foregroundStyle(kind.tint)
            }
            .padding(Space.m)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: Radius.control, style: .continuous)
                .fill(Color.primary.opacity(0.04)))
            .overlay(RoundedRectangle(cornerRadius: Radius.control, style: .continuous)
                .strokeBorder(Palette.cardStroke, lineWidth: 1))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

// MARK: - 卡内行

/// 卡片里的一行：统一 32pt 行高、整行可点、悬停底色。
struct HubRow<Content: View>: View {
    var action: (() -> Void)?
    @ViewBuilder var content: () -> Content

    @State private var hot = false

    var body: some View {
        Group {
            if let action {
                Button(action: action) { row }.buttonStyle(.plain)
            } else {
                row
            }
        }
        .onHover { hot = $0 }
    }

    private var row: some View {
        HStack(spacing: 8) { content() }
            .padding(.horizontal, 8)
            .frame(height: 31)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(hot ? Color.primary.opacity(0.05) : Color.clear)
            )
            .contentShape(Rectangle())
    }
}

// MARK: - 快捷按钮

struct QuickAction: View {
    let title: String
    let icon: Icon
    let action: () -> Void

    @State private var hot = false
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        Button(action: action) {
            HStack(spacing: Space.m) {
                ZStack {
                    RoundedRectangle(cornerRadius: Radius.chip, style: .continuous)
                        .fill(Palette.accent.opacity(0.12))
                    icon.body(size: 12).foregroundStyle(Palette.accent)
                }
                .frame(width: 22, height: 22)
                Text(title).font(Type.callout)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, Space.l)
            .frame(height: 38)
            .frame(maxWidth: .infinity)
            .background(
                RoundedRectangle(cornerRadius: Radius.control, style: .continuous)
                    .fill(Palette.raised(scheme))
            )
            .overlay(
                RoundedRectangle(cornerRadius: Radius.control, style: .continuous)
                    .strokeBorder(hot ? Palette.accent.opacity(0.35) : Palette.cardStroke, lineWidth: 1)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hot = $0 }
    }
}

// MARK: - 内容 · 一起看（左栏说明）

/// 一起看本身是全宽页面（视频需要宽度），左栏只放「怎么用」与当前房间状态。
struct WatchListView: View {
    @ObservedObject private var session = WatchSession.shared
    @EnvironmentObject private var store: Store

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ListHeader(title: "一起看",
                       subtitle: session.connected ? "房间 \(session.roomCode)" : "局域网同看视频",
                       topInset: 4)
            ScrollView {
                VStack(alignment: .leading, spacing: Space.l) {
                    if session.connected {
                        stateBlock
                    } else {
                        VStack(alignment: .leading, spacing: Space.l) {
                            step("1", "开房", "在右侧选「局域网」，点「开一个房间」，拿到 6 位房间码。")
                            step("2", "给地址", "把「你的地址」和房间码发给同看的人。")
                            step("3", "贴视频", "直接贴 m3u8 / mp4 直链；进度、倍速全房间同步。")
                        }
                    }
                    Text("视频流各端直连，服务端只转发进度与聊天，不中转画面。")
                        .font(Type.caption)
                        .foregroundStyle(.tertiary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(.horizontal, Space.l)
                .padding(.bottom, Space.l)
            }
            .scrollIndicators(.hidden)
        }
    }

    private var stateBlock: some View {
        VStack(alignment: .leading, spacing: Space.m) {
            HStack(spacing: Space.s) {
                Circle().fill(Palette.online).frame(width: 6, height: 6)
                Text(session.users.joined(separator: "、"))
                    .font(Type.callout)
                    .lineLimit(2)
            }
            Text(session.videoTitle.isEmpty ? "还没选片" : session.videoTitle)
                .font(Type.subheading)
                .lineLimit(2)
            Button("退出房间") { session.leave() }
                .buttonStyle(.bordered)
                .controlSize(.small)
        }
        .padding(Space.l)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: Radius.tile, style: .continuous)
                .fill(Color.primary.opacity(0.04))
        )
    }

    private func step(_ n: String, _ title: String, _ detail: String) -> some View {
        HStack(alignment: .top, spacing: Space.m) {
            Text(n)
                .font(Type.micro)
                .foregroundStyle(.white)
                .frame(width: 16, height: 16)
                .background(Circle().fill(Palette.accent.opacity(0.8)))
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(Type.subheading)
                Text(detail)
                    .font(Type.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}
