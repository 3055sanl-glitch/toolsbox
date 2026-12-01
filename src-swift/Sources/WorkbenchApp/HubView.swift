import SwiftUI
import AppKit

/// 中枢首页能跳去的地方。
enum HubDestination {
    case todo, memo, transfer, monitor, feeds, watch, collaborate
}

// MARK: - 中枢首页
//
// 定位：**个人中枢**的第一屏。它只回答四个问题——
// 今天要做什么（待办）、周围有什么（设备）、有什么新内容（订阅）、机器还好吗（资源）。
// 不放聊天：聊天在「协作」里，首页不承担社交入口的叙事。
//
// v0.6.18 版式：页头 → 四张等高档卡（自适应 1/2 列）→ 快捷入口条。
// 卡片内部统一「标题行 / 分隔线 / 内容行」，四张卡的行高与缩进一致。

struct HubView: View {
    @EnvironmentObject var store: Store
    @ObservedObject private var feeds = FeedsStore.shared
    @ObservedObject private var monitor = SystemMonitor.shared
    @Environment(\.layout) private var layout

    var onGo: (HubDestination) -> Void

    @State private var todos: [TodoItem] = TodoCache.items

    private var open: [TodoItem] { todos.filter { $0.deletedAt == nil && !$0.done } }
    private var overdue: [TodoItem] { open.filter { (TodoDue.parse($0.due).map { $0 < Date() }) ?? false } }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: layout.gap) {
                header
                grid
                quickActions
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
    }

    // MARK: 页头

    /// 页头只留两层信息：一句问候 + 一行「今天的状态」。
    /// 以前是 4 个彩色 Chip 横着排，窄窗口会挤成两行、颜色也各说各话；
    /// 现在统一成一句可点的摘要，逾期单独用危险色点出来。
    private var header: some View {
        HStack(alignment: .top, spacing: Space.xl) {
            VStack(alignment: .leading, spacing: Space.m) {
                Text(greeting).font(Type.display)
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
            HStack(spacing: Space.m) {
                WeatherChip()
                TodayBadge()
            }
            .padding(.top, 4)
        }
        .padding(.bottom, Space.xs)
    }

    /// 待办摘要：有未完成就点数字，全清空就表扬一句。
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

    /// 页头右侧的「设备 / 内容」计数：与待办摘要同一行、同一字号，不再各占一个彩色胶囊。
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

    private var greeting: String {
        switch Calendar.current.component(.hour, from: Date()) {
        case 5..<11: return "早上好"
        case 11..<14: return "中午好"
        case 14..<18: return "下午好"
        case 18..<23: return "晚上好"
        default: return "夜深了"
        }
    }

    // MARK: 卡片网格

    private var grid: some View {
        LazyVGrid(
            columns: [GridItem(.flexible(), spacing: layout.gap),
                      GridItem(.flexible(), spacing: layout.gap)],
            alignment: .leading,
            spacing: layout.gap
        ) {
            // 每张卡都撑满整行高度：同一行两张卡等高，边线、分隔线才对得齐。
            todoCard.frame(maxWidth: .infinity, maxHeight: .infinity)
            deviceCard.frame(maxWidth: .infinity, maxHeight: .infinity)
            feedCard.frame(maxWidth: .infinity, maxHeight: .infinity)
            systemCard.frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private var cardHeight: CGFloat { layout.isWide ? 200 : (layout.isCompact ? 168 : 184) }

    // MARK: 待办卡

    private var todoCard: some View {
        SectionCard(title: "待办",
                    subtitle: open.isEmpty ? "清空了" : "\(open.count) 项未完成",
                    icon: .todo,
                    tint: Palette.accent,
                    minHeight: cardHeight,
                    trailing: {
            CardAction(text: "全部") { onGo(.todo) }
        }) {
            if open.isEmpty {
                emptyHint("没有未完成的待办", "加一条，勾掉一条，就这样。",
                          action: ("新建待办", { onGo(.todo) }))
            } else {
                VStack(spacing: 0) {
                    ForEach(Array(open.sorted { dueRank($0) < dueRank($1) }.prefix(4))) { item in
                        HubRow(action: { Task { await toggle(item) } }) {
                            Icon.circle.body(size: 12).foregroundStyle(.tertiary)
                            Text(item.title)
                                .font(Type.callout)
                                .lineLimit(1)
                            Spacer(minLength: Space.xs)
                            if let due = TodoDue.label(item.due) {
                                Text(due.text)
                                    .font(Type.caption)
                                    .foregroundStyle(due.overdue ? Palette.danger : Color.secondary)
                            }
                        }
                        .help("勾选完成")
                    }
                }
            }
        }
    }

    /// 窄卡片里省掉协议头，地址就不会折成两行。
    private func shortAddress(_ raw: String) -> String {
        raw.replacingOccurrences(of: "http://", with: "")
    }

    /// 有日期的排前面（按时间），没日期的排后面。
    private func dueRank(_ item: TodoItem) -> Double {
        TodoDue.parse(item.due)?.timeIntervalSince1970 ?? .greatestFiniteMagnitude
    }

    // MARK: 设备卡

    private var deviceCard: some View {
        SectionCard(title: "局域网",
                    subtitle: store.otherPeers.isEmpty ? "只看到本机" : "\(store.otherPeers.count) 台在线",
                    icon: .wifi,
                    tint: Palette.online,
                    minHeight: cardHeight,
                    trailing: {
            CardAction(text: "协作") { onGo(.collaborate) }
        }) {
            VStack(spacing: 0) {
                HubRow(action: nil) {
                    Circle().fill(Palette.online).frame(width: 6, height: 6)
                    Text(store.device.name.isEmpty ? "本机" : store.device.name)
                        .font(Type.callout)
                        .fontWeight(.medium)
                        .lineLimit(1)
                    Spacer(minLength: Space.xs)
                    Text(shortAddress(store.device.lanAddress))
                        .font(Type.mono)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .layoutPriority(-1)
                    Button {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(store.device.lanAddress, forType: .string)
                    } label: {
                        Icon.copy.body(size: 10).foregroundStyle(.secondary)
                            .frame(width: 18, height: 18)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help("复制地址")
                }

                ForEach(store.otherPeers.prefix(3)) { peer in
                    HubRow(action: nil) {
                        Circle().fill(Palette.online.opacity(0.7)).frame(width: 6, height: 6)
                        Text(peer.name).font(Type.callout).lineLimit(1)
                        Spacer(minLength: Space.xs)
                        Text("\(peer.ip):\(peer.port)")
                            .font(Type.mono)
                            .foregroundStyle(.secondary)
                    }
                }

                if store.otherPeers.isEmpty {
                    emptyHint("同一 Wi-Fi 下打开本应用", "几秒内自动出现，不用输 IP。")
                }
            }
        }
    }

    // MARK: 订阅卡

    private var feedCard: some View {
        SectionCard(title: "订阅",
                    subtitle: feeds.newCount > 0 ? "\(feeds.newCount) 条未看" : "\(feeds.items.count) 条已缓存",
                    icon: .reader,
                    tint: Palette.warn,
                    minHeight: cardHeight,
                    trailing: {
            CardAction(text: "去翻") { onGo(.feeds) }
        }) {
            if feeds.items.isEmpty {
                emptyHint("还没关注任何作者", "加上一个主页链接，作品会按时出现在这里。",
                          action: ("去添加订阅源", { onGo(.feeds) }))
            } else {
                VStack(spacing: 0) {
                    ForEach(Array(feeds.items.prefix(3))) { item in
                        HubRow(action: { store.feedReader = item }) {
                            // 品牌图标代替文字胶囊：三行里平台色块长度不一，最容易显乱的是它。
                            item.platform.brandIcon(15)
                            Text(item.title).font(Type.callout).lineLimit(1)
                            Spacer(minLength: Space.xxs)
                            Text(item.author)
                                .font(Type.caption)
                                .foregroundStyle(.tertiary)
                                .lineLimit(1)
                        }
                    }
                }
            }
        }
    }

    // MARK: 系统卡

    private var systemCard: some View {
        SectionCard(title: "本机",
                    subtitle: "\(monitor.cores) 核 · 实时采样",
                    icon: .cpu,
                    tint: Palette.info,
                    minHeight: cardHeight,
                    trailing: {
            CardAction(text: "详情") { onGo(.monitor) }
        }) {
            VStack(spacing: Space.l) {
                MeterBar(label: "CPU", value: monitor.cpu,
                         text: "\(Int(monitor.cpu * 100))%")
                MeterBar(label: "内存",
                         value: monitor.memoryTotal == 0 ? 0 : Double(monitor.memoryUsed) / Double(monitor.memoryTotal),
                         text: monitor.memoryText)
                MeterBar(label: "磁盘",
                         value: monitor.diskTotal == 0 ? 0 : Double(monitor.diskUsed) / Double(monitor.diskTotal),
                         text: monitor.diskText)
            }
        }
    }

    // MARK: 快捷动作

    private var quickActions: some View {
        VStack(alignment: .leading, spacing: Space.m) {
            SectionLabel(text: "快捷") {
                Text("⌘1–5 切换栏目")
                    .font(Type.caption)
                    .foregroundStyle(.tertiary)
            }

            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: Space.m), count: 4),
                      spacing: Space.m) {
                quick("新建待办", .todo) { onGo(.todo) }
                quick("写便签", .memo) { onGo(.memo) }
                quick("传文件", .transfer) { onGo(.transfer) }
                quick("一起看", .play) { onGo(.watch) }
            }
        }
    }

    private func quick(_ title: String, _ icon: Icon, action: @escaping () -> Void) -> some View {
        QuickAction(title: title, icon: icon, action: action)
    }

    private func emptyHint(_ title: String,
                           _ detail: String,
                           action: (title: String, run: () -> Void)? = nil) -> some View {
        VStack(alignment: .leading, spacing: Space.s) {
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(Type.callout).fontWeight(.medium)
                Text(detail)
                    .font(Type.caption)
                    .foregroundStyle(.tertiary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let action {
                Button {
                    action.run()
                } label: {
                    Text(action.title)
                        .font(Type.caption)
                        .foregroundStyle(Palette.accent)
                        .padding(.horizontal, Space.l)
                        .frame(height: 24)
                        .background(Capsule().fill(Palette.accent.opacity(0.10)))
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.top, Space.s)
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

    private func toggle(_ item: TodoItem) async {
        let req = TodoPatchReq(title: nil, due: nil, done: !item.done, sort: nil, updatedAt: item.updatedAt)
        let _: TodoItem? = try? await store.apiCall("/api/todos/\(item.id)", method: "PATCH", json: req)
        await reload()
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
        HStack(spacing: Space.m) { content() }
            .padding(.horizontal, Space.m)
            .frame(height: Metric.rowCompact)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: Radius.chip, style: .continuous)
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
