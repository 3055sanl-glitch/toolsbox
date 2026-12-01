import SwiftUI
import AppKit

// MARK: - 订阅页配色
//
// 跟随系统外观：浅色下就是白底（与聊天的正文区一致），深色下才回落到沉浸底。
// 全部走 `Color.primary` 的透明度分级，不再写死白/黑，切换主题时文字自动反色。

enum FeedPalette {
    /// 动态色：浅色 / 深色两套值，由系统外观决定。
    private static func dynamic(_ light: NSColor, _ dark: NSColor) -> Color {
        Color(nsColor: NSColor(name: nil) { app in
            app.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? dark : light
        })
    }

    /// 中栏（平台 / 作者列表）底色：比正文区稍暗一档，拉开层次。
    static let bg = dynamic(NSColor(calibratedWhite: 0.965, alpha: 1),
                            NSColor(calibratedWhite: 0.098, alpha: 1))
    /// 右栏（作品流）底色：浅色下纯白。
    static let contentBg = dynamic(NSColor(calibratedWhite: 1.0, alpha: 1),
                                   NSColor(calibratedWhite: 0.145, alpha: 1))
    /// 次级面板（缓存条、提示条）。
    static let panel = dynamic(NSColor(calibratedWhite: 0.949, alpha: 1),
                               NSColor(calibratedWhite: 0.157, alpha: 1))
    /// 卡片 / 封面占位底。
    static let card = dynamic(NSColor(calibratedWhite: 0.906, alpha: 1),
                              NSColor(calibratedWhite: 0.180, alpha: 1))
    /// 独立弹窗（登录、设置二级页）底色。
    static let sheetBg = dynamic(NSColor(calibratedWhite: 0.976, alpha: 1),
                                 NSColor(calibratedWhite: 0.055, alpha: 1))

    static let stroke = Color.primary.opacity(0.10)
    static let strokeStrong = Color.primary.opacity(0.20)
    static let primary = Color.primary
    static let secondary = Color.primary.opacity(0.62)
    static let tertiary = Color.primary.opacity(0.42)

    /// 浮在表面上的淡色块（按钮底、标签底、骨架屏）——用前景色兑透明度，两套主题都成立。
    static func wash(_ opacity: Double) -> Color { Color.primary.opacity(opacity) }

    /// 封面占位底：一层很淡的强调色渐变，替代以前按平台各染一色。
    static func tile(_ platform: FeedPlatform) -> LinearGradient {
        _ = platform
        return LinearGradient(colors: [Palette.accent.opacity(0.10), Color.primary.opacity(0.03)],
                              startPoint: .topLeading, endPoint: .bottomTrailing)
    }
}

/// 整行高亮（列表行悬停 / 选中）。
private struct FeedRowHighlight: ViewModifier {
    var selected: Bool
    var hovered: Bool

    func body(content: Content) -> some View {
        content
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(selected ? FeedPalette.wash(0.10)
                          : (hovered ? FeedPalette.wash(0.055) : Color.clear))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .strokeBorder(selected ? FeedPalette.wash(0.12) : Color.clear, lineWidth: 1)
            )
    }
}

// MARK: - 中栏：平台 / 作者 / 缓存

struct FeedsListView: View {
    @ObservedObject private var feeds = FeedsStore.shared

    @State private var adding = false
    @State private var showAddForm = false
    @State private var showBatchImport = false
    @State private var hovered: String?
    @State private var showCachePanel = false
    @State private var showImportSheet = false

    var body: some View {
        VStack(spacing: 0) {
            header
            Rectangle().fill(FeedPalette.stroke).frame(height: 1)

            ScrollView {
                // 统一「源」列表：内置编辑精选、关注的作者、导入的源都按名称展示，
                // 不再区分平台（登录等平台级操作统一在「设置 → 内容与账号」）。
                VStack(alignment: .leading, spacing: 14) {
                    authorSection
                }
                .padding(.horizontal, 12)
                .padding(.top, 12)
                .padding(.bottom, 16)
            }.scrollIndicators(.hidden)

            cacheBar
        }
        .background(FeedPalette.bg)
    }

    // MARK: 头部

    private var header: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                Text("订阅源")
                    .font(Type.heading)
                    .foregroundStyle(FeedPalette.primary)
                Text("\(feeds.visibleAuthors.count) 个源 · \(feeds.items.count) 条作品")
                    .font(Type.caption)
                    .foregroundStyle(FeedPalette.tertiary)
            }
            Spacer(minLength: 4)

            HStack(spacing: 6) {
                Button { showImportSheet = true } label: {
                    Icon.rss.body(size: 13)
                        .foregroundStyle(FeedPalette.secondary)
                        .frame(width: 26, height: 24)
                        .background(RoundedRectangle(cornerRadius: 7, style: .continuous)
                            .fill(Color.primary.opacity(0.05)))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("导入订阅源（JSON）")

                Button { adding = true } label: {
                    Icon.plus.body(size: 13)
                        .foregroundStyle(FeedPalette.secondary)
                        .frame(width: 26, height: 24)
                        .background(RoundedRectangle(cornerRadius: 7, style: .continuous)
                            .fill(FeedPalette.wash(0.07)))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("关注作者 / 批量导入")
                .popover(isPresented: $adding, arrowEdge: .bottom) {
                    // 加号菜单：单个关注 / 批量导入（JSON）两个入口。
                    VStack(alignment: .leading, spacing: 2) {
                        Button {
                            adding = false
                            showAddForm = true
                        } label: {
                            HStack(spacing: 8) {
                                Icon.plus.body(size: 11).foregroundStyle(FeedPalette.secondary)
                                VStack(alignment: .leading, spacing: 1) {
                                    Text("按主页链接关注").font(.system(size: 12, weight: .medium))
                                    Text("粘一个作者的主页或分享链接").font(.system(size: 9.5)).foregroundStyle(.tertiary)
                                }
                            }
                            .padding(.horizontal, 10)
                            .padding(.vertical, 7)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)

                        Divider().padding(.horizontal, 8)

                        Button {
                            adding = false
                            showBatchImport = true
                        } label: {
                            HStack(spacing: 8) {
                                Icon.rss.body(size: 11).foregroundStyle(FeedPalette.secondary)
                                VStack(alignment: .leading, spacing: 1) {
                                    Text("批量导入关注作者（JSON）").font(.system(size: 12, weight: .medium))
                                    Text("一次导入一组：主页链接清单").font(.system(size: 9.5)).foregroundStyle(.tertiary)
                                }
                            }
                            .padding(.horizontal, 10)
                            .padding(.vertical, 7)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                    .padding(.vertical, 6)
                    .frame(width: 250)
                }
            }
        }
        .padding(.horizontal, 14)
        .padding(.top, 8)
        .padding(.bottom, 10)
        .sheet(isPresented: $showImportSheet) {
            ExternalSourceSheet()
        }
        .sheet(isPresented: $showAddForm) {
            AddAuthorSheet(isPresented: $showAddForm)
        }
        .sheet(isPresented: $showBatchImport) {
            BatchImportAuthorsSheet()
        }
    }

    // MARK: 源区（统一模型）

    private var authorSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Text("源")
                    .font(.system(size: 10, weight: .semibold))
                    .tracking(0.6)
                    .foregroundStyle(FeedPalette.tertiary)
                Text("\(feeds.visibleAuthors.count)")
                    .font(.system(size: 9.5))
                    .foregroundStyle(FeedPalette.tertiary.opacity(0.8))
                Spacer()
                // 停用的源会从侧栏隐藏，启用/恢复必须在设置页完成 —— 这里给一个直达入口。
                Button {
                    postOpenSettingsFeeds()
                } label: {
                    HStack(spacing: 2) {
                        Text("管理").font(.system(size: 9.5))
                        Icon.chevron.body(size: 7)
                    }
                    .foregroundStyle(FeedPalette.tertiary)
                    .padding(.horizontal, 5)
                    .padding(.vertical, 2)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("源设置：启用 / 停用 / 恢复内置源")
            }
            .padding(.horizontal, 2)

            allRow

            ForEach(feeds.visibleAuthors) { author in
                authorRow(author)
            }

            if feeds.authors.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    Text("还没有订阅源")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(FeedPalette.secondary)
                    Text("点右上角「+」粘主页或分享链接关注作者，或用 RSS 图标导入订阅源（规范见「设置 → 内容与账号 → 订阅源导入」）。")
                        .font(.system(size: 10.5))
                        .foregroundStyle(FeedPalette.tertiary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.vertical, 14)
                .padding(.horizontal, 10)
                .background(RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(FeedPalette.wash(0.035)))
            }
        }
    }

    private func sectionLabel(_ text: String, trailing: String?) -> some View {
        HStack {
            Text(text)
                .font(.system(size: 10, weight: .semibold))
                .tracking(0.6)
                .foregroundStyle(FeedPalette.tertiary)
            Spacer()
            if let trailing {
                Text(trailing)
                    .font(.system(size: 9.5))
                    .foregroundStyle(FeedPalette.tertiary.opacity(0.8))
            }
        }
        .padding(.horizontal, 2)
    }

    private var allRow: some View {
        let selected = feeds.selectedAuthorId == nil
        return Button {
            withAnimation(Motion.snap) { feeds.selectedAuthorId = nil }
        } label: {
            HStack(spacing: 9) {
                ZStack {
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .fill(FeedPalette.wash(0.09))
                    Icon.grid.body(size: 11).foregroundStyle(FeedPalette.primary)
                }
                .frame(width: 24, height: 24)

                Text("全部作品")
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundStyle(FeedPalette.primary)
                Spacer(minLength: 4)
                Text("\(feeds.filteredItems.count)")
                    .font(.system(size: 10, design: .rounded))
                    .foregroundStyle(FeedPalette.tertiary)
                    .monospacedDigit()
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 6)
            .modifier(FeedRowHighlight(selected: selected, hovered: hovered == "all"))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 ? "all" : (hovered == "all" ? nil : hovered) }
    }

    private func authorRow(_ author: FeedAuthor) -> some View {
        let selected = feeds.selectedAuthorId == author.id
        let state = feeds.state(for: author.id)
        return Button {
            withAnimation(Motion.snap) {
                feeds.selectedAuthorId = author.id
                if let p = feeds.platformFilter, p != author.platform { feeds.platformFilter = nil }
            }
        } label: {
            HStack(spacing: 9) {
                AuthorAvatar(author: author, size: 28)

                VStack(alignment: .leading, spacing: 1.5) {
                    HStack(spacing: 5) {
                        Text(author.name)
                            .font(.system(size: 12.5, weight: .medium))
                            .foregroundStyle(FeedPalette.primary)
                            .lineLimit(1)
                        if !author.enabled {
                            Text("暂停")
                                .font(.system(size: 8.5))
                                .padding(.horizontal, 4).padding(.vertical, 1)
                                .background(Capsule().fill(FeedPalette.wash(0.10)))
                                .foregroundStyle(FeedPalette.tertiary)
                        }
                    }
                    HStack(spacing: 4) {
                        Circle()
                            .fill(state == nil ? FeedPalette.wash(0.28)
                                  : (state!.ok ? Palette.online : Palette.warn))
                            .frame(width: 4.5, height: 4.5)
                        if let s = state, !s.ok {
                            Text(s.message)
                        } else {
                            Text("\(feeds.count(for: author.id)) 条")
                        }
                    }
                    .font(.system(size: 9.5))
                    .foregroundStyle(FeedPalette.tertiary)
                    .lineLimit(1)
                }

                Spacer(minLength: 2)

                if hovered == author.id {
                    // 启用/禁用开关：无登录源禁用后从订阅里整体隐藏，登录源只暂停抓取。
                    Toggle("", isOn: Binding(
                        get: { author.enabled },
                        set: { _ in feeds.toggle(author.id) }
                    ))
                    .toggleStyle(.switch)
                    .controlSize(.mini)
                    .labelsHidden()
                    .help(author.enabled ? "停用该源" : "启用该源")

                    // 无登录源（酷安编辑精选 / 导入源）不提供删除：前者是内置精选，
                    // 后者的移除入口在设置页「订阅源导入」管理区。
                    if author.platform.needsLogin {
                        Button {
                            feeds.unfollow(author.id)
                        } label: {
                            Icon.trash.body(size: 10.5)
                                .foregroundStyle(FeedPalette.tertiary)
                                .frame(width: 18, height: 18)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .help("取消关注")
                    }
                }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .modifier(FeedRowHighlight(selected: selected, hovered: hovered == author.id))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 ? author.id : (hovered == author.id ? nil : hovered) }
        .contextMenu {
            Button(author.enabled ? "暂停抓取" : "恢复抓取") { feeds.toggle(author.id) }
            if !author.profileURL.isEmpty {
                Button("打开主页") {
                    SafeOpen.open(author.profileURL)
                }
            }
            if author.platform.needsLogin {
                Divider()
                Button("移除该源", role: .destructive) { feeds.unfollow(author.id) }
            }
        }
    }

    // MARK: 缓存条

    private var cacheBar: some View {
        let stats = feeds.cacheStats
        return VStack(spacing: 0) {
            Rectangle().fill(FeedPalette.stroke).frame(height: 1)
            HStack(spacing: 7) {
                Circle()
                    .fill(freshnessColor(stats.freshness))
                    .frame(width: 5, height: 5)
                Text("缓存 \(stats.itemCount) 条 · \(stats.sizeText)")
                    .font(.system(size: 10))
                    .foregroundStyle(FeedPalette.secondary)
                Text("· \(stats.savedText)")
                    .font(.system(size: 10))
                    .foregroundStyle(FeedPalette.tertiary)
                    .lineLimit(1)

                Spacer(minLength: 4)

                if stats.itemCount > 0 {
                    Button {
                        feeds.clearCache()
                    } label: {
                        Text("清理")
                            .font(.system(size: 10))
                            .foregroundStyle(FeedPalette.tertiary)
                            .padding(.horizontal, 7).padding(.vertical, 3)
                            .background(Capsule().fill(FeedPalette.wash(0.06)))
                    }
                    .buttonStyle(.plain)
                    .help("删除本地作品与封面缓存")
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
        }
    }

    private func freshnessColor(_ f: FeedCache.Freshness) -> Color {
        switch f {
        case .fresh: return Palette.online
        case .stale: return Palette.warn
        case .expired: return Palette.danger
        case .none: return FeedPalette.wash(0.25)
        }
    }
}

// MARK: - 右栏：作品

struct FeedsDetailView: View {
    @Environment(\.layout) private var layout
    @ObservedObject private var feeds = FeedsStore.shared
    @ObservedObject private var login = LoginStore.shared
    @EnvironmentObject private var store: Store

    @State private var columnCount = 3

    var body: some View {
        VStack(spacing: 0) {
            header
            Rectangle().fill(FeedPalette.stroke).frame(height: 1)

            if feeds.refreshing && feeds.filteredItems.isEmpty {
                loading
            } else if feeds.filteredItems.isEmpty {
                emptyState
            } else {
                content
            }
        }
        .background(FeedPalette.contentBg)
    }

    // MARK: 头部

    private var title: String {
        if let id = feeds.selectedAuthorId, let a = feeds.author(id) { return a.name }
        return "全部作品"
    }

    private var header: some View {
        HStack(alignment: .center, spacing: Space.l) {
            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                    .font(Type.title)
                    .foregroundStyle(FeedPalette.primary)
                    .lineLimit(1)

                Text(caption)
                    .font(Type.caption)
                    .foregroundStyle(FeedPalette.tertiary)
                    .lineLimit(1)
            }
            Spacer()

            // 列数：原来三个裸数字挤在一起，看不出是控件。
            HStack(spacing: 2) {
                ForEach(2...4, id: \.self) { n in
                    Button { columnCount = n } label: {
                        Text("\(n)")
                            .font(.system(size: 10.5, weight: .medium, design: .rounded))
                            .foregroundStyle(columnCount == n ? FeedPalette.primary : FeedPalette.tertiary)
                            .frame(width: 24, height: 20)
                            .background(RoundedRectangle(cornerRadius: 5, style: .continuous)
                                .fill(columnCount == n ? Color.primary.opacity(0.09) : Color.clear))
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help("\(n) 列")
                }
            }
            .padding(2)
            .background(
                RoundedRectangle(cornerRadius: Radius.control, style: .continuous)
                    .fill(FeedPalette.wash(0.07))
            )

            Button {
                Task { await feeds.refreshAll() }
            } label: {
                HStack(spacing: 5) {
                    Icon.refresh.body(size: 11)
                    Text(feeds.refreshing ? "抓取中" : "刷新").font(.system(size: 11))
                }
                .foregroundStyle(FeedPalette.primary)
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .background(Capsule().fill(FeedPalette.wash(0.10)))
                .contentShape(Capsule())
            }
            .buttonStyle(.plain)
            .disabled(feeds.refreshing)
            .padding(.top, 2)
        }
        .padding(.horizontal, layout.pagePad)
        .padding(.top, Metric.titlebarInset)
        .padding(.bottom, Space.l)
    }

    private var caption: String {
        var parts: [String] = ["\(feeds.filteredItems.count) 条"]
        parts.append("缓存 \(feeds.cacheStats.savedText)")
        parts.append(feeds.cacheStats.sizeText)
        if feeds.refreshing { parts.append("正在抓取…") }
        return parts.joined(separator: " · ")
    }

    // MARK: 内容

    private var content: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                alertStack

                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 16),
                                         count: columnCount),
                          spacing: 18) {
                    ForEach(feeds.filteredItems) { item in
                        FeedCard(item: item) { store.feedReader = item }
                    }
                }
            }
            .padding(.horizontal, layout.pagePad)
            .padding(.top, Space.l)
            .padding(.bottom, Space.xxl)
            .frame(maxWidth: layout.contentMax, alignment: .leading)
            .frame(maxWidth: .infinity)
        }.scrollIndicators(.hidden)
    }

    /// 状态提示：未登录 / 缓存陈旧 / 抓取失败，各自带一个动作按钮。
    @ViewBuilder
    private var alertStack: some View {
        VStack(spacing: 6) {
            if let p = unloggedPlatformWithAuthors {
                FeedAlertRow(tint: Palette.warn,
                             text: "\(p.label)还没登录，\(login.requirement(p))",
                             action: "去设置登录") { postOpenSettingsFeeds() }
            }
            if feeds.cacheNeedsRefresh, !feeds.refreshing {
                FeedAlertRow(tint: Palette.warn,
                             text: "本地缓存是 \(feeds.cacheStats.savedText) 的，内容可能已过期",
                             action: "立即刷新") { Task { await feeds.refreshAll() } }
            }
            if let failure = firstFailure {
                if let captcha = douyinCaptchaAuthor {
                    // 抖音撞上风控验证页时，光重试没用，得让用户过一下人机验证。
                    FeedAlertRow(tint: Palette.danger,
                                 text: failure,
                                 action: "去验证") {
                        DouyinWeb.shared.showVerification(secUID: captcha.uid) {
                            Task { await feeds.refreshAll() }
                        }
                    }
                } else {
                    FeedAlertRow(tint: Palette.danger,
                                 text: failure,
                                 action: "重试") { Task { await feeds.refreshAll() } }
                }
            }
            if !feeds.cacheError.isEmpty {
                FeedAlertRow(tint: Palette.danger,
                             text: feeds.cacheError,
                             action: "刷新") { Task { await feeds.refreshAll() } }
            }
        }
    }

    private var unloggedPlatformWithAuthors: FeedPlatform? {
        for p in FeedPlatform.allCases where feeds.authorCount(for: p) > 0 {
            let needLogin = p == .xiaohongshu || p == .douyin
            if needLogin, !login.isLoggedIn(p) { return p }
        }
        return nil
    }

    /// 抖音作者里因为「人机验证」失败的那一位（没有就 nil）。
    private var douyinCaptchaAuthor: FeedAuthor? {
        for a in feeds.authors where a.platform == .douyin {
            if let s = feeds.state(for: a.id), !s.ok, s.message.contains("验证") { return a }
        }
        return nil
    }

    private var firstFailure: String? {
        for id in feeds.authors.map(\.id) {
            guard let s = feeds.state(for: id), !s.ok, !s.message.isEmpty else { continue }
            if let a = feeds.author(id) { return "\(a.name)：\(s.message)" }
            return s.message
        }
        return nil
    }

    private var loading: some View {
        VStack(spacing: 10) {
            ProgressView().controlSize(.small).tint(FeedPalette.secondary)
            Text("正在抓取作者作品…").font(.system(size: 11.5)).foregroundStyle(FeedPalette.secondary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var emptyState: some View {
        VStack(spacing: 10) {
            Icon.reader.body(size: 34).foregroundStyle(FeedPalette.tertiary.opacity(0.6))
            Text(feeds.authors.isEmpty ? "还没有关注的作者" : "这里还没有作品")
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(FeedPalette.secondary)

            Text(feeds.authors.isEmpty
                 ? "点左栏右上角「+」粘主页链接关注作者，或导入订阅源。"
                 : emptyHint)
                .font(.system(size: 11))
                .foregroundStyle(FeedPalette.tertiary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 420)

            if !feeds.authors.isEmpty {
                HStack(spacing: 8) {
                    Button {
                        Task { await feeds.refreshAll() }
                    } label: {
                        Text("重新抓取")
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 12).padding(.vertical, 5)
                            .background(Capsule().fill(Palette.accent))
                    }
                    .buttonStyle(.plain)

                    if feeds.cacheStats.itemCount > 0 {
                        Text("缓存里还有 \(feeds.cacheStats.itemCount) 条，切到「全部」看看")
                            .font(.system(size: 10))
                            .foregroundStyle(FeedPalette.tertiary)
                    }
                }
                .padding(.top, 4)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var emptyHint: String {
        "这个源暂时没有抓到作品，点上方「刷新」再试一次；酷安编辑精选接口有风控，失败时可稍后再试。"
    }
}

// MARK: - 登录入口（统一收到设置页）

/// 订阅页不再自己弹登录面板：一律跳到「设置 → 内容与账号」，
/// 那边有完整的登录状态、重新登录与退出登录。
private func postOpenSettingsFeeds() {
    NotificationCenter.default.post(name: .openSettingsFeeds, object: nil)
}

// MARK: - 状态提示行
private struct FeedAlertRow: View {
    let tint: Color
    let text: String
    let action: String
    var onTap: () -> Void

    var body: some View {
        HStack(spacing: 8) {
            Circle().fill(tint).frame(width: 5, height: 5)
            Text(text)
                .font(.system(size: 10.5))
                .foregroundStyle(FeedPalette.secondary)
                .lineLimit(2)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 6)
            Button(action: onTap) {
                Text(action)
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(FeedPalette.primary)
                    .padding(.horizontal, 8).padding(.vertical, 3)
                    .background(Capsule().fill(FeedPalette.wash(0.12)))
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .background(RoundedRectangle(cornerRadius: 8, style: .continuous)
            .fill(tint.opacity(0.09)))
        .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous)
            .strokeBorder(tint.opacity(0.20), lineWidth: 0.8))
    }
}

// MARK: - 作品卡片（参考风格：16:9 封面 + 浮层 + 两行标题 + @作者·时间）

/// 封面左上角的平台胶囊：品牌图标 + 平台名，所有作品统一这一个样式。
/// 用材质底而不是纯黑底：浅色封面 / 深色封面都能读，跟着系统主题走。
struct PlatformPill: View {
    let platform: FeedPlatform

    var body: some View {
        HStack(spacing: 4) {
            platform.brandIcon(11)
            Text(platform.shortLabel)
                .font(.system(size: 9, weight: .medium))
                .foregroundStyle(.primary)
                .lineLimit(1)
        }
        .padding(.leading, 4)
        .padding(.trailing, 7)
        .padding(.vertical, 3)
        .background(
            Capsule().fill(.regularMaterial)
        )
        .overlay(
            Capsule().strokeBorder(Color.primary.opacity(0.10), lineWidth: 0.7)
        )
        .shadow(color: .black.opacity(0.16), radius: 3, y: 1)
    }
}

struct FeedCard: View {
    let item: FeedItem
    var onOpen: () -> Void

    @State private var hovered = false

    var body: some View {
        Button(action: onOpen) {
            VStack(alignment: .leading, spacing: 0) {
                coverBlock
                caption
            }
            .contentShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 }
        .help(item.link)
    }

    private var coverBlock: some View {
        Color.clear
            .aspectRatio(16.0 / 9.0, contentMode: .fit)
            .overlay {
                if let cover = item.cover, let url = FeedURL.url(cover) {
                    FillCover(url: url)
                        .scaleEffect(hovered ? 1.035 : 1)
                        .animation(Motion.soft, value: hovered)
                } else {
                    FeedPalette.tile(item.platform)
                        .overlay(
                            Icon.reader.body(size: 22)
                                .foregroundStyle(item.platform.tint.opacity(0.55))
                        )
                }
            }
            .overlay(alignment: .topLeading) {
                PlatformPill(platform: item.platform)
                    .padding(7)
            }
            .overlay(alignment: .bottomLeading) {
                if let views = item.views {
                    metricsTag(icon: "play.fill", text: views).padding(7)
                } else if let likes = item.likes, !likes.isEmpty {
                    metricsTag(icon: "heart", text: likes).padding(7)
                }
            }
            .overlay(alignment: .bottomTrailing) {
                if let d = item.duration, item.media == .video {
                    Text(d)
                        .fixedSize()
                        .font(.system(size: 9, weight: .medium, design: .rounded))
                        .foregroundStyle(.white.opacity(0.92))
                        .padding(.horizontal, 4).padding(.vertical, 1.5)
                        .background(RoundedRectangle(cornerRadius: 3, style: .continuous)
                            .fill(.black.opacity(0.55)))
                        .padding(7)
                }
            }
            .overlay {
                if item.media == .video && hovered {
                    ZStack {
                        Circle().fill(.black.opacity(0.42))
                        Circle().strokeBorder(.white.opacity(0.5), lineWidth: 1)
                        Icon.play.body(size: 14).foregroundStyle(.white)
                    }
                    .frame(width: 40, height: 40)
                    .transition(.opacity)
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(hovered ? Color.white.opacity(0.28) : Color.white.opacity(0.05),
                                  lineWidth: 1)
            )
    }

    private var caption: some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(item.title)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(FeedPalette.primary)
                .lineLimit(2)
                .multilineTextAlignment(.leading)
                .frame(height: 36, alignment: .topLeading)
                .fixedSize(horizontal: false, vertical: true)

            HStack(spacing: 4) {
                Text("@\(item.author)")
                    .foregroundStyle(FeedPalette.secondary)
                    .lineLimit(1)
                if !relativeTime.isEmpty {
                    Text("·")
                        .foregroundStyle(FeedPalette.tertiary)
                    Text(relativeTime)
                        .foregroundStyle(FeedPalette.tertiary)
                        .lineLimit(1)
                }
                Spacer(minLength: 2)
                Text(item.kindText)
                    .font(.system(size: 9))
                    .foregroundStyle(FeedPalette.tertiary)
            }
            .font(.system(size: 10.5))
        }
        .padding(.top, 8)
        .padding(.horizontal, 1)
    }

    private func metricsTag(icon: String, text: String) -> some View {
        HStack(spacing: 3) {
            Image(systemName: icon)
                .font(.system(size: 8, weight: .medium))
            Text(text).font(.system(size: 9, weight: .medium, design: .rounded))
        }
        .foregroundStyle(.white.opacity(0.92))
        .padding(.horizontal, 4).padding(.vertical, 1.5)
        .background(RoundedRectangle(cornerRadius: 3, style: .continuous)
            .fill(.black.opacity(0.45)))
    }

    private var relativeTime: String {
        guard let d = Date.fromISO(item.publishedAt) else { return "" }
        let delta = Date().timeIntervalSince(d)
        if delta < 60 { return "刚刚" }
        if delta < 3600 { return "\(Int(delta / 60)) 分钟前" }
        if delta < 86400 { return "\(Int(delta / 3600)) 小时前" }
        if delta < 86400 * 8 { return "\(Int(delta / 86400)) 天前" }
        let f = DateFormatter()
        f.locale = Locale(identifier: "zh_CN")
        f.dateFormat = "M月d日"
        return f.string(from: d)
    }
}

// MARK: - 封面（内存 → 磁盘 → 网络）

/// 铺满容器的封面图。三级缓存：NSCache → `FeedCache` 磁盘 → 网络，
/// 断网时也能显示上一次抓到的图。
struct FillCover: View {
    let url: URL

    @State private var image: NSImage?
    @State private var failed = false

    private static let memory = NSCache<NSURL, NSImage>()

    var body: some View {
        ZStack {
            if let image {
                Image(nsImage: image)
                    .resizable()
                    .aspectRatio(contentMode: .fill)
            } else if failed {
                FeedPalette.wash(0.05)
                Image(systemName: "photo")
                    .font(.system(size: 16))
                    .foregroundStyle(.white.opacity(0.18))
            } else {
                FeedPalette.wash(0.04)
            }
        }
        .task(id: url) { await load() }
    }

    private func load() async {
        if let hit = Self.memory.object(forKey: url as NSURL) {
            image = hit
            return
        }
        if let disk = FeedCache.shared.cachedCover(url) {
            Self.memory.setObject(disk, forKey: url as NSURL)
            image = disk
            return
        }
        // 各家图床的防盗链规则不一样：B 站要 bilibili 的 referer；
        // 酷安 image.coolapk.com 不带编辑精选页的 referer 会直接 567；
        // 小红书 / 抖音的 CDN 反而不能带 referer（带了 403）。
        let host = url.host ?? ""
        var referer: String?
        if host.contains("hdslb") || host.contains("biliimg") || host.contains("bilibili") {
            referer = "https://www.bilibili.com"
        } else if host.contains("coolapk") {
            referer = CoolapkEditor.pageURL
        }
        guard let img = await FeedCache.shared.cover(url, referer: referer) else {
            failed = true
            return
        }
        Self.memory.setObject(img, forKey: url as NSURL)
        image = img
    }
}

// MARK: - 按链接关注

struct AddAuthorSheet: View {
    @Binding var isPresented: Bool
    @ObservedObject private var feeds = FeedsStore.shared

    @State private var platform: FeedPlatform = .bilibili
    @State private var input = ""
    @State private var name = ""
    @State private var working = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("按主页关注作者").font(.system(size: 13, weight: .semibold))
            Text("四家都按作者聚合：关注后抓他的作品，点卡片在应用内阅读。")
                .font(.system(size: 10.5))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            LazyVGrid(columns: [GridItem(.flexible(), spacing: 6), GridItem(.flexible(), spacing: 6)],
                      spacing: 6) {
                ForEach(FeedPlatform.allCases) { p in
                    Button { platform = p } label: {
                        HStack(spacing: 5) {
                            p.brandIcon(13)
                            Text(p.label).font(.system(size: 11))
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 7)
                        .background(RoundedRectangle(cornerRadius: 7, style: .continuous)
                            .fill(platform == p ? p.tint.opacity(0.18) : Color.primary.opacity(0.05)))
                        .foregroundStyle(platform == p ? p.tint : Color.secondary)
                        .contentShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
                    }
                    .buttonStyle(.plain)
                }
            }

            VStack(alignment: .leading, spacing: 4) {
                Text(platform.fetchNote)
                    .font(.system(size: 10))
                    .foregroundStyle(platform.tint.opacity(0.9))
                    .fixedSize(horizontal: false, vertical: true)
                Text(platform.fieldHint).font(.system(size: 10)).foregroundStyle(.tertiary)
                TextField("主页链接或 UID", text: $input)
                    .textFieldStyle(.roundedBorder)
                    .font(.system(size: 12))
                TextField("显示名（可留空，会自动抓昵称）", text: $name)
                    .textFieldStyle(.roundedBorder)
                    .font(.system(size: 12))
                if !feeds.addError.isEmpty {
                    Text(feeds.addError)
                        .font(.system(size: 10.5))
                        .foregroundStyle(.red)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            HStack {
                Spacer()
                Button("取消") { isPresented = false }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                Button {
                    working = true
                    Task { @MainActor in
                        let done = await feeds.followResolved(platform: platform,
                                                              rawInput: input,
                                                              name: name) != nil
                        working = false
                        if done {
                            input = ""
                            name = ""
                            isPresented = false
                        }
                    }
                } label: {
                    HStack(spacing: 5) {
                        if working { ProgressView().controlSize(.small) }
                        Text(working ? "解析中…" : "关注").font(.system(size: 12))
                    }
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
                .disabled(working || input.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
        .padding(14)
        .frame(width: 350)
    }
}

// MARK: - 批量导入关注作者

/// 左上角加号 → 批量导入关注作者（JSON）。
/// 输入：文件或粘贴；解析规则见 docs/订阅源规范.md 第 12 节；逐条走 followResolved 完整链路。
struct BatchImportAuthorsSheet: View {
    @ObservedObject private var feeds = FeedsStore.shared
    @Environment(\.dismiss) private var dismiss

    @State private var text = ""
    @State private var message = ""
    @State private var ok = false
    @State private var working = false
    @State private var done = 0
    @State private var total = 0
    @State private var resultLines: [String] = []

    private let template = """
        [
          {"platform": "bilibili", "link": "https://space.bilibili.com/2267573", "name": "可选昵称"},
          {"platform": "douyin", "link": "https://www.douyin.com/user/MS4wLjABAAAA…"},
          {"platform": "xiaohongshu", "link": "https://www.xiaohongshu.com/user/profile/5ff0e6…"},
          "https://space.bilibili.com/546195"      ← 纯链接也行，按域名猜平台
        ]
        """

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                Icon.contacts.body(size: 15).foregroundStyle(Palette.accent)
                Text("批量导入关注作者").font(.system(size: 15, weight: .semibold))
                Spacer()
                Button { dismiss() } label: {
                    Icon.close.body(size: 11)
                        .foregroundStyle(.secondary)
                        .frame(width: 24, height: 24)
                        .background(Circle().fill(Color.primary.opacity(0.06)))
                }
                .buttonStyle(.plain)
            }

            Text("JSON 数组，每条一个作者：platform（bilibili / douyin / xiaohongshu）+ link（主页链接、分享链接或 UID）+ 可选 name。字段名宽容（平台/链接/昵称），纯链接字符串也行；重复的自动跳过；酷安与外部源不适用。导入规则见 docs/订阅源规范.md 第 12 节。")
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            HStack(spacing: 8) {
                Button {
                    let panel = NSOpenPanel()
                    panel.canChooseFiles = true
                    panel.allowsMultipleSelection = false
                    panel.allowedFileTypes = ["json", "txt"]
                    panel.message = "选择关注作者清单 JSON 文件"
                    if panel.runModal() == .OK, let url = panel.url,
                       let raw = try? String(contentsOf: url, encoding: .utf8) {
                        text = raw
                        message = ""
                    }
                } label: {
                    HStack(spacing: 5) {
                        Icon.folder.body(size: 12)
                        Text("选择 JSON 文件…").font(.system(size: 11.5))
                    }
                }
                .buttonStyle(.bordered)

                Button {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(template, forType: .string)
                    message = "模板已复制到剪贴板，粘进编辑器改一改就能用"
                    ok = true
                } label: {
                    HStack(spacing: 5) {
                        Icon.copy.body(size: 12)
                        Text("复制模板").font(.system(size: 11.5))
                    }
                }
                .buttonStyle(.bordered)

                Text("支持 ```json 代码块包裹；本批内与已关注的重复条目自动跳过")
                    .font(.system(size: 9.5))
                    .foregroundStyle(.tertiary)
                Spacer()
            }

            TextEditor(text: $text)
                .font(.system(size: 11.5, design: .monospaced))
                .scrollContentBackground(.hidden)
                .padding(8)
                .background(RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .fill(Color.primary.opacity(0.05)))
                .frame(minHeight: 120)

            if working {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text("正在导入 \(done)/\(total)（每条要解析 UID 和昵称，逐条来）")
                        .font(.system(size: 10.5))
                        .foregroundStyle(.secondary)
                }
            }

            if !message.isEmpty {
                Text(message)
                    .font(.system(size: 10.5))
                    .foregroundStyle(ok ? Palette.online : Palette.warn)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if !resultLines.isEmpty {
                VStack(alignment: .leading, spacing: 3) {
                    ForEach(resultLines, id: \.self) { line in
                        Text(line)
                            .font(.system(size: 10))
                            .foregroundStyle(line.hasPrefix("✗") ? Palette.warn : .secondary)
                            .lineLimit(2)
                    }
                }
                .padding(8)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(Color.primary.opacity(0.04)))
            }

            HStack(spacing: 10) {
                Button("开始导入") { runImport() }
                    .buttonStyle(.borderedProminent)
                    .disabled(working || text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                if working {
                    Button("停止") { working = false }
                        .buttonStyle(.bordered)
                }
                Spacer()
                Text("解析失败不会中断，失败的条目会列在下面")
                    .font(.system(size: 9.5))
                    .foregroundStyle(.tertiary)
            }
        }
        .padding(18)
        .frame(width: 620)
    }

    private func runImport() {
        let parsed = FeedsStore.parseBatchAuthors(text)
        guard !parsed.entries.isEmpty else {
            ok = false
            message = parsed.problems.isEmpty ? "没有可导入的条目" : parsed.problems.joined(separator: "；")
            return
        }
        working = true
        ok = true
        total = parsed.entries.count
        done = 0
        resultLines = []
        message = ""
        Task { @MainActor in
            let result = await feeds.importBatchAuthors(parsed.entries,
                                                        progress: { d, t in
                done = d
                total = t
            },
            shouldStop: { !working })
            let stopped = done < total
            working = false
            if stopped {
                message = "已停止：完成 \(done)/\(total)"
                ok = false
            } else {
                message = "完成：新增 \(result.added) 个，已关注跳过 \(result.duplicated) 个，失败 \(result.failures.count) 个"
            }
            resultLines = parsed.problems.map { "⚠ \($0)" } + result.failures.map { "✗ \($0)" }
            if resultLines.isEmpty {
                resultLines = ["✓ 全部导入成功"]
            }
        }
    }
}

// MARK: - 头像

/// 已关注作者的头像：有远程图就加载，没有就用平台色 + 首字兜底。
struct AuthorAvatar: View {
    let author: FeedAuthor
    var size: CGFloat = 30

    var body: some View {
        CandidateAvatar(url: author.avatar, platform: author.platform, size: size, fallback: author.name)
    }
}

struct CandidateAvatar: View {
    let url: String?
    let platform: FeedPlatform
    var size: CGFloat = 30
    var fallback: String = ""

    @State private var image: NSImage?

    private static let cache = NSCache<NSURL, NSImage>()

    var body: some View {
        ZStack {
            if let image {
                Image(nsImage: image).resizable().scaledToFill()
            } else {
                // 没有头像时用平台品牌图标兜底：比一个首字母更能说明「这是哪家的作者」。
                platform.tint.opacity(0.12)
                platform.brandIcon(size * 0.62)
            }
        }
        .frame(width: size, height: size)
        .clipShape(Circle())
        .overlay(Circle().strokeBorder(FeedPalette.wash(0.12), lineWidth: 0.8))
        .task(id: url) { await load() }
    }

    private func load() async {
        // 统一规整：明文 http 会被 ATS 拦，带 `|` 的小红书头像 URL 直接解析失败。
        guard let url, let u = FeedURL.url(url) else { return }
        if let hit = Self.cache.object(forKey: u as NSURL) { image = hit; return }
        if let disk = FeedCache.shared.cachedCover(u) {
            Self.cache.setObject(disk, forKey: u as NSURL)
            image = disk
            return
        }
        var referer: String?
        if let host = u.host, host.contains("hdslb") || host.contains("biliimg") || host.contains("bilibili") {
            referer = "https://www.bilibili.com"
        }
        guard let img = await FeedCache.shared.cover(u, referer: referer) else { return }
        Self.cache.setObject(img, forKey: u as NSURL)
        image = img
    }
}

// MARK: - 外部源导入

/// 外部订阅源导入面板：选 JSON 文件 / 直接粘贴，导入后内容进入订阅流，
/// 与四个内置平台共用同一套阅读器组件。源编写规范见 docs/外部订阅源规范.md。
struct ExternalSourceSheet: View {
    @EnvironmentObject var store: Store
    @ObservedObject private var feeds = FeedsStore.shared
    @Environment(\.dismiss) private var dismiss

    @State private var text = ""
    @State private var message = ""
    @State private var ok = false
    @State private var working = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                Icon.rss.body(size: 15).foregroundStyle(Palette.accent)
                Text("导入订阅源").font(.system(size: 15, weight: .semibold))
                Spacer()
                Button { dismiss() } label: {
                    Icon.close.body(size: 11)
                        .foregroundStyle(.secondary)
                        .frame(width: 24, height: 24)
                        .background(Circle().fill(Color.primary.opacity(0.06)))
                }
                .buttonStyle(.plain)
            }

            Text("一个 JSON 文件描述一个源：名称 + 条目数组，条目可以是视频（video 字段）、图集（images）或纯文字（summary）。导入后源直接以配置中的名称展示，与内置源同样使用统一阅读器。编写规范见 docs/订阅源编写规范.md。")
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            HStack(spacing: 8) {
                Button {
                    pickFile()
                } label: {
                    HStack(spacing: 5) {
                        Icon.folder.body(size: 12)
                        Text("选择 JSON 文件…").font(.system(size: 11.5))
                    }
                }
                .buttonStyle(.bordered)
                Text("支持 ```json 代码块包裹，重复导入同名源 = 替换")
                    .font(.system(size: 9.5))
                    .foregroundStyle(.tertiary)
                Spacer()
            }

            TextEditor(text: $text)
                .font(.system(size: 11.5, design: .monospaced))
                .scrollContentBackground(.hidden)
                .padding(8)
                .background(RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .fill(Color.primary.opacity(0.05)))
                .frame(minHeight: 130)

            if !message.isEmpty {
                Text(message)
                    .font(.system(size: 10.5))
                    .foregroundStyle(ok ? Palette.online : Palette.warn)
                    .lineLimit(3)
            }

            HStack(spacing: 10) {
                if working { ProgressView().controlSize(.mini) }
                Button("导入") { importNow() }
                    .buttonStyle(.borderedProminent)
                    .disabled(working || text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)

                Spacer()

                if !feeds.externalAuthors.isEmpty {
                    Menu {
                        ForEach(feeds.externalAuthors) { a in
                            Button("\(a.name)（\(feeds.count(for: a.id)) 条）") {}
                            Button("删除「\(a.name)」", role: .destructive) {
                                feeds.removeExternalSource(a.id)
                            }
                        }
                    } label: {
                        HStack(spacing: 4) {
                            Text("已导入 \(feeds.externalAuthors.count) 个源")
                            Icon.chevronDown.body(size: 9)
                        }
                        .font(.system(size: 10.5))
                        .foregroundStyle(.secondary)
                    }
                    .menuStyle(.borderlessButton)
                    .fixedSize()
                }
            }
        }
        .padding(18)
        .frame(width: 560)
    }

    /// 文件选择：读进来填进文本框，统一走 importNow 的解析与报错。
    private func pickFile() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.allowedFileTypes = ["json", "txt"]
        panel.message = "选择外部订阅源 JSON 文件"
        if panel.runModal() == .OK, let url = panel.url,
           let raw = try? String(contentsOf: url, encoding: .utf8) {
            text = raw
            message = ""
        }
    }

    private func importNow() {
        working = true
        message = ""
        do {
            let result = try feeds.importExternalSource(json: text)
            ok = true
            message = "已导入「\(result.author.name)」，\(result.count) 条内容进入订阅流。"
        } catch {
            ok = false
            message = error.localizedDescription
        }
        working = false
    }
}
