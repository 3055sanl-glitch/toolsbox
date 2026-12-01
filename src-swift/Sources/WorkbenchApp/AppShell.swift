import SwiftUI
import AppKit

// MARK: - 一级导航
//
// 定位：**个人中枢**——局域网协作 + 内容聚合 + 效率工具。
// 中枢不是「聊天软件」，聊天只是协作的一种方式，所以它排在「中枢」之后、
// 和「内容」「工具」平级，不再占据首位叙事。

enum RailTab: String, CaseIterable, Identifiable {
    case home          // 中枢：今天的概览与快捷入口
    case collaborate   // 协作：局域网会话 + 设备
    case entertainment // 娱乐：订阅聚合 + 一起看
    case tools         // 工具：待办 / 便签 / 快传 / 资源监控
    case settings

    var id: String { rawValue }

    var label: String {
        switch self {
        case .home: return "中枢"
        case .collaborate: return "协作"
        case .entertainment: return "娱乐"
        case .tools: return "工具"
        case .settings: return "设置"
        }
    }

    /// 侧栏里的辅助说明：一句话讲清这一栏是干什么的。
    var hint: String {
        switch self {
        case .home: return "今天要处理的事"
        case .collaborate: return "局域网会话与设备"
        case .entertainment: return "订阅 · 一起看"
        case .tools: return "待办 · 便签 · 快传 · 监控"
        case .settings: return "身份 · 备份 · 通知"
        }
    }

    var icon: Icon {
        switch self {
        case .home: return .logo
        case .collaborate: return .chat
        case .entertainment: return .play
        case .tools: return .grid
        case .settings: return .settings
        }
    }

    var key: KeyEquivalent {
        switch self {
        case .home: return "1"
        case .collaborate: return "2"
        case .entertainment: return "3"
        case .tools: return "4"
        case .settings: return "5"
        }
    }

    /// 兼容老的启动参数与深链：`--tab=chat` 仍然落在协作，`mini` 落在工具。
    static func parse(_ raw: String?) -> RailTab? {
        switch raw {
        case "home": return .home
        case "collaborate", "chat", "contacts": return .collaborate
        case "entertainment", "content", "feeds": return .entertainment
        case "tools", "mini": return .tools
        case "settings": return .settings
        default: return nil
        }
    }
}

enum CollabSegment: String, CaseIterable, Identifiable {
    case conversations, devices
    var id: String { rawValue }
    var label: String { self == .conversations ? "会话" : "设备" }
}

enum EntertainSegment: String, CaseIterable, Identifiable {
    case feeds, watch
    var id: String { rawValue }
    var label: String {
        switch self {
        case .feeds: return "订阅"
        case .watch: return "一起看"
        }
    }
}

// MARK: - 根视图

struct ContentView: View {
    @EnvironmentObject var store: Store
    @Environment(\.colorScheme) private var scheme
    @Environment(\.layout) private var layout

    // 验收钩子：--tab=xxx 优先，其次 defaults 里的 dev.tab（open -a 不会转发 --args 时用）。
    @State private var tab: RailTab = RailTab.parse(LaunchConfig.value("tab")
        ?? UserDefaults.standard.string(forKey: "dev.tab")) ?? .home
    @State private var miniPage: MiniPage? =
        LaunchConfig.value("mini").flatMap { MiniPage(rawValue: $0) }
    @State private var collabSeg: CollabSegment =
        (LaunchConfig.value("seg") ?? UserDefaults.standard.string(forKey: "dev.seg")) == "devices" ? .devices : .conversations
    @State private var entertainSeg: EntertainSegment =
        (LaunchConfig.value("seg") ?? UserDefaults.standard.string(forKey: "dev.seg")) == "watch" ? .watch : .feeds
    /// 用户手动拖过的列表宽度；nil 表示跟随窗口自适应。
    @State private var listWidthManual: CGFloat? = nil

    var body: some View {
        GeometryReader { geo in
            let layout = Layout(windowWidth: geo.size.width)
            shell(layout)
                .environment(\.layout, layout)
        }
        .frame(minWidth: 900, minHeight: 580)
        .windowChrome()
        .onReceive(NotificationCenter.default.publisher(for: .switchTab)) { note in
            if let t = note.object as? RailTab {
                withAnimation(Motion.snap) { tab = t }
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .openMiniPage)) { note in
            if let p = note.object as? MiniPage {
                withAnimation(Motion.snap) {
                    tab = .tools
                    miniPage = p
                }
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .openViewer)) { note in
            if let req = note.object as? ViewerRequest { store.viewer = req }
        }
        .onReceive(NotificationCenter.default.publisher(for: .openFeedReader)) { note in
            if let item = note.object as? FeedItem { store.feedReader = item }
        }
        .onChange(of: store.requestedTab) { wanted in
            guard let wanted else { return }
            withAnimation(Motion.snap) { tab = wanted }
            store.requestedTab = nil
        }
        .onChange(of: tab) { now in
            // 进了娱乐页就当「看过」：角标是提醒，不是待办。
            guard now == .entertainment else { return }
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) {
                FeedsStore.shared.markSeen()
            }
        }
        .task {
            // 启动就把待办读进内存，中枢首页与工具页都不用先空一下。
            await TodoCache.warm(store: store)
            // 待办提醒：拿到数据立刻重排（否则关掉 App 就不会响）。
            TodoReminder.shared.reschedule(TodoCache.items)
            TodoReminder.shared.notifyOverdueIfNeeded(TodoCache.items)

            // 订阅后台刷新：只在缓存过期（>12h）时抓，有新内容才提示。
            Task { @MainActor in
                try? await Task.sleep(nanoseconds: 8_000_000_000)
                let added = await FeedsStore.shared.autoRefreshIfStale()
                if added > 0 {
                    let sample = FeedsStore.shared.items.prefix(2).map(\.title).joined(separator: " · ")
                    NotifyService.shared.notifyFeed(count: added, sample: sample)
                }
            }

            // 验收用：--wb-selftest 把工作台工具挨个真跑一遍（走真后端、真主线程），
            // 结果打到 stdout 后退出。没有这个钩子，工具层的「接了但没通」只能靠手点。
            if LaunchConfig.flag("wb-selftest") {
                await store.runWorkbenchSelfCheck()
                exit(0)
            }

            // 验收用：--conv=ai:<id> 启动即打开某个会话（截图核对排版）。
            // 等 bootstrap 落定再切，否则会被它默认选中的群聊覆盖掉。
            if let conv = LaunchConfig.value("conv") {
                try? await Task.sleep(nanoseconds: 1_500_000_000)
                withAnimation(Motion.snap) { tab = .collaborate }
                store.openConversation(conv)
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .openConversationFromNotify)) { note in
            if let id = note.object as? String {
                withAnimation(Motion.snap) { tab = .collaborate }
                collabSeg = .conversations
                store.openConversation(id)
            }
        }
        // 订阅页的「去登录」跳到这里：登录入口统一在设置页，不在内容流里。
        .onReceive(NotificationCenter.default.publisher(for: .openSettingsFeeds)) { _ in
            withAnimation(Motion.snap) { tab = .settings }
        }
        .onReceive(NotificationCenter.default.publisher(for: .aiTestRequested)) { note in
            guard let q = note.object as? String else { return }
            let profile = store.aiProfiles.first ?? store.addAIProfile()
            withAnimation(Motion.snap) { tab = .collaborate }
            store.openConversation(profile.convId)
            Task { @MainActor in
                await store.sendToAI(q, in: profile.convId)
                NSLog("WORKBENCH_AI_DONE")
            }
        }
    }

    // MARK: 三栏骨架

    private func shell(_ layout: Layout) -> some View {
        ZStack {
            Palette.canvas(scheme).ignoresSafeArea()

            HStack(spacing: 0) {
                RailView(tab: $tab, layout: layout)
                    .frame(width: layout.railWidth)

                if showsList {
                    HStack(spacing: 0) {
                        listPane(layout)
                            .frame(width: listWidthManual ?? layout.listWidth)
                        ResizeHandle(width: Binding(
                            get: { listWidthManual ?? layout.listWidth },
                            set: { listWidthManual = min(max($0, Metric.listMin), Metric.listMax) }
                        ))
                    }
                    .transition(.move(edge: .leading).combined(with: .opacity))
                }

                detailPane
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(Palette.content(scheme))
            }
            .ignoresSafeArea(.container, edges: .top)
        }
        .overlay(alignment: .topTrailing) {
            if let item = store.toast {
                ToastBanner(item: item) {
                    store.openConversation(item.conversationId)
                }
                .padding(.top, Metric.titlebarInset + 4)
                .padding(.trailing, 18)
                .transition(.move(edge: .top).combined(with: .opacity))
            }
        }
        .animation(.spring(response: 0.32, dampingFraction: 0.85), value: store.toast?.id)
        .overlay {
            if let item = store.feedReader {
                FeedReaderOverlay(item: item) {
                    withAnimation(Motion.smooth) { store.feedReader = nil }
                }
            }
        }
        .animation(Motion.smooth, value: store.feedReader?.id)
        .sheet(item: $store.viewer) { req in
            ViewerSheet(request: req) { store.viewer = nil }
        }
        // 执行助手的破坏性操作确认。不给点外面关掉：关掉等于默默拒绝，
        // 循环会一直挂着等一个永远不会来的答复。
        .sheet(item: $store.pendingApproval) { req in
            AgentApprovalSheet(request: req)
                .environmentObject(store)
                .interactiveDismissDisabled()
        }
    }

    /// 中枢与设置是整幅页面，不切两栏；其余三栏保持一致。
    private var showsList: Bool { tab != .home && tab != .settings }

    @ViewBuilder
    private func listPane(_ layout: Layout) -> some View {
        Group {
            switch tab {
            case .collaborate:
                VStack(spacing: 0) {
                    SegmentBar(items: CollabSegment.allCases.map(\.label),
                               index: collabSeg == .conversations ? 0 : 1) { idx in
                        withAnimation(Motion.soft) {
                            collabSeg = idx == 0 ? .conversations : .devices
                        }
                    }
                    .padding(.top, Metric.titlebarInset - 12)
                    .padding(.bottom, Space.m)

                    if collabSeg == .conversations {
                        ConversationListView()
                    } else {
                        ContactsListView()
                    }
                }
            case .entertainment:
                VStack(spacing: 0) {
                    SegmentBar(items: EntertainSegment.allCases.map(\.label),
                               index: EntertainSegment.allCases.firstIndex(of: entertainSeg) ?? 0) { idx in
                        withAnimation(Motion.soft) {
                            entertainSeg = EntertainSegment.allCases[idx]
                        }
                    }
                    .padding(.top, Metric.titlebarInset - 12)
                    .padding(.bottom, Space.m)

                    switch entertainSeg {
                    case .feeds: FeedsListView()
                    case .watch: WatchListView()
                    }
                }
            case .tools:
                MiniAppListView(miniPage: $miniPage)
            case .home, .settings:
                EmptyView()
            }
        }
        .background(Palette.list(scheme))
        .overlay(alignment: .trailing) {
            Rectangle().fill(Palette.hairline).frame(width: 1)
        }
    }

    @ViewBuilder
    private var detailPane: some View {
        switch tab {
        case .home:
            HubView { dest in
                switch dest {
                case .todo: miniPage = .todo; tab = .tools
                case .memo: miniPage = .memo; tab = .tools
                case .transfer: miniPage = .transfer; tab = .tools
                case .monitor: miniPage = .monitor; tab = .tools
                case .feeds: entertainSeg = .feeds; tab = .entertainment
                case .watch: entertainSeg = .watch; tab = .entertainment
                case .collaborate: collabSeg = .conversations; tab = .collaborate
                }
            }
        case .collaborate:
            if collabSeg == .conversations {
                ChatWindow()
            } else {
                ContactsDetail()
            }
        case .entertainment:
            if entertainSeg == .feeds {
                FeedsDetailView()
            } else {
                // 一起看原本挂在工具页的容器里（自带滚动 + 内边距），独立成页后要自己补；
                // 顶部必须让出标题栏高度，否则标题会顶到窗口红绿灯那条线上。
                ScrollView {
                    WatchPage()
                        .padding(.horizontal, layout.pagePad)
                        .padding(.top, Metric.titlebarInset - Space.m)
                        .padding(.bottom, Space.xxl)
                        .frame(maxWidth: layout.contentMax, alignment: .topLeading)
                        .frame(maxWidth: .infinity, alignment: .top)
                }
                .scrollIndicators(.hidden)
            }
        case .tools:
            MiniAppDetail(page: $miniPage)
        case .settings:
            SettingsDetail()
        }
    }
}

// MARK: - 左侧功能栏
//
// 两态：
//   常规（≥1080）图标 + 文字 + 角标，184 宽；
//   紧凑（<1080）只剩图标，64 宽，靠 tooltip 说名字——窄窗口里正文比导航重要。
// 选中态用「左侧 3pt 指示条 + 底色」，比整块高亮更轻。

struct RailView: View {
    @Binding var tab: RailTab
    var layout: Layout
    @EnvironmentObject var store: Store
    @ObservedObject private var feeds = FeedsStore.shared
    @Environment(\.colorScheme) private var scheme
    @State private var hovered: RailTab?

    var body: some View {
        VStack(alignment: .leading, spacing: Space.xxs) {
            identity

            Spacer().frame(height: layout.isCompact ? Space.l : Space.xl)

            ForEach(RailTab.allCases.filter { $0 != .settings }) { t in
                railButton(t)
            }

            Spacer(minLength: Space.l)

            Rectangle().fill(Palette.hairline)
                .frame(height: 1)
                .padding(.horizontal, layout.isCompact ? 12 : 14)
                .padding(.bottom, Space.s)
            railButton(.settings)
        }
        .padding(.top, Metric.titlebarInset - 6)
        .padding(.bottom, Space.l)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(GlassSurface(kind: .sidebar, tint: Palette.railTint(scheme)))
        .overlay(alignment: .trailing) {
            Rectangle().fill(Palette.hairline).frame(width: 1)
        }
    }

    /// 顶部身份区：头像 + 机器名。紧凑态只留头像。
    @ViewBuilder
    private var identity: some View {
        if layout.isCompact {
            DeviceAvatar(
                deviceId: store.device.deviceId,
                name: store.device.name,
                size: 30,
                online: store.backendReady,
                showsStatus: false
            )
            .overlay(Circle().strokeBorder(Color.white.opacity(0.16), lineWidth: 1))
            .frame(maxWidth: .infinity)
            .help("我：\(store.device.name.isEmpty ? "本机" : store.device.name)")
        } else {
            HStack(spacing: Space.m) {
                DeviceAvatar(
                    deviceId: store.device.deviceId,
                    name: store.device.name,
                    size: 30,
                    online: store.backendReady,
                    showsStatus: false
                )
                .overlay(Circle().strokeBorder(Color.white.opacity(0.16), lineWidth: 1))

                VStack(alignment: .leading, spacing: 1) {
                    Text(store.device.name.isEmpty ? "本机" : store.device.name)
                        .font(.system(size: 12, weight: .medium))
                        .lineLimit(1)
                    Text(store.backendReady ? "服务已连接" : "正在启动…")
                        .font(Type.micro)
                        .foregroundStyle(store.backendReady ? Palette.online : Color.secondary)
                        .lineLimit(1)
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 12)
            .help("我：\(store.device.name.isEmpty ? "本机" : store.device.name)")
        }
    }

    private func railButton(_ t: RailTab) -> some View {
        let selected = tab == t
        let hot = hovered == t
        let shape = RoundedRectangle(cornerRadius: Radius.tile, style: .continuous)
        let badge = (t == .entertainment && feeds.newCount > 0) ? feeds.newCount : 0

        return Button {
            guard tab != t else { return }
            withAnimation(Motion.snap) { tab = t }
        } label: {
            HStack(spacing: Space.l) {
                t.icon.body(size: 16)
                    .foregroundStyle(selected ? Palette.accent : Color.secondary)
                    .frame(width: 20)

                if !layout.isCompact {
                    Text(t.label)
                        .font(.system(size: 13, weight: selected ? .semibold : .regular))
                        .foregroundStyle(selected ? Color.primary : Color.secondary)
                    Spacer(minLength: 0)
                    if badge > 0 { CountBadge(count: badge) }
                } else if badge > 0 {
                    Circle().fill(Palette.danger).frame(width: 6, height: 6)
                }
            }
            .padding(.horizontal, layout.isCompact ? 0 : 11)
            .frame(height: Metric.railButtonH)
            .frame(maxWidth: .infinity, alignment: layout.isCompact ? .center : .leading)
            .background(
                shape.fill(selected ? Palette.selectionFill
                            : (hot ? Color.primary.opacity(0.055) : Color.clear))
            )
            .padding(.horizontal, layout.isCompact ? 12 : 10)
            .contentShape(shape)
        }
        .buttonStyle(.plain)
        .onHover { inside in
            withAnimation(Motion.soft) {
                if inside { hovered = t } else if hovered == t { hovered = nil }
            }
        }
        .help(layout.isCompact ? "\(t.label) · \(t.hint)" : t.hint)
        .accessibilityLabel(t.label)
        .accessibilityAddTraits(selected ? [.isSelected] : [])
    }
}
