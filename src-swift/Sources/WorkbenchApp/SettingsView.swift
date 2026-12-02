import SwiftUI
import AppKit

// MARK: - 设置页路由

/// 设置的一级分类。除「外观」这类高频开关留在首页，其余都进二级页。
enum SettingsRoute: String, Identifiable, CaseIterable {
    case feeds, chat, privacy, location, data, about

    var id: String { rawValue }

    var title: String {
        switch self {
        case .feeds: return "娱乐与账号"
        case .chat: return "协作与提醒"
        case .privacy: return "安全与隐私"
        case .location: return "定位与天气"
        case .data: return "数据与存储"
        case .about: return "本机信息"
        }
    }

    var subtitle: String {
        switch self {
        case .feeds: return "登录状态、订阅源导入与缓存"
        case .chat: return "消息与待办的提醒、输入框、手动备份"
        case .privacy: return "局域网访问令牌、消息加密与口令"
        case .location: return "天气所用地区"
        case .data: return "分类清理缓存、数据目录与日志"
        case .about: return "设备身份、访问令牌、版本与连接状态"
        }
    }

    var icon: Icon {
        switch self {
        case .feeds: return .rss
        case .chat: return .chat
        case .privacy: return .shield
        case .location: return .weather
        case .data: return .folder
        case .about: return .device
        }
    }

    /// 设置项统一用强调色：六种彩色图标会让页面像调色板，层级反而看不清。
    var tint: Color { Palette.accent }
}

// MARK: - 设置详情

struct SettingsDetail: View {
    @EnvironmentObject var store: Store
    @Environment(\.layout) private var layout

    @State private var cacheBytes: Int64 = 0
    @State private var clearedMessage = ""
    @State private var showClearConfirm = false
    /// 待清理的缓存类别（确认弹窗里说明要清的是什么）。
    @State private var clearTarget = ""
    /// 恢复结果（成功/失败都写在这里，不用弹窗打断）。
    @State private var restoreMessage = ""
    @State private var restoring = false
    /// 待二次确认的恢复动作：本地文件 / 坚果云最新。
    @State private var pendingRestore: PendingRestore?
    @State private var exporting = false

    enum PendingRestore {
        case local(URL)
        case webdavLatest
    }
    /// 订阅缓存（作品清单 + 封面）占用。
    @State private var feedCacheBytes: Int64 = 0

    // 主题（跟随系统 / 白天 / 黑夜）
    @AppStorage(AppearanceMode.storageKey) private var appearanceMode = AppearanceMode.system.rawValue

    // 订阅源导入
    @State private var showImportSourceSheet = false

    // 偏好
    @AppStorage("chat.inputMinHeight") private var inputMin: Double = 34
    @AppStorage("chat.notify") private var notifyEnabled = true
    @AppStorage("todo.notify") private var todoNotify = true
    @AppStorage("feeds.notify") private var feedsNotify = true
    /// AI 能不能直接动这个 App（与「AI 助手 → 执行助手」里的开关是同一个键）。
    @AppStorage(WorkbenchTools.switchKey) private var aiControl = true
    @AppStorage("chat.encrypt") private var encryptEnabled = false
    @AppStorage("chat.pass") private var passphrase = ""

    // 显示偏好
    @AppStorage("ui.showPoem") private var showPoem = true

    // 定位
    @State private var placePickerOpen = false
    @State private var placeHint = ""

    // 作者订阅
    @ObservedObject private var reader = FeedsStore.shared
    @ObservedObject private var login = LoginStore.shared

    @State private var passDraft = ""
    @State private var cryptoHint = ""
    /// 口令明文/密文切换（默认按密码隐藏，点眼睛才显示）。
    @State private var revealPass = false

    /// 一级页面上的分组入口；选中即切到二级页，左上角返回键回到索引。
    @State private var route: SettingsRoute?

    /// 订阅平台的登录面板（登录入口从订阅页挪到这里）。
    @State private var loginTarget: FeedPlatform?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Space.section) {
                if let route {
                    pageHeader(route)
                    pageBody(route)
                } else {
                    header
                    indexSections
                }
            }
            .padding(.horizontal, layout.pagePad)
            .padding(.top, Metric.titlebarInset)
            .padding(.bottom, Space.xxl)
            .frame(maxWidth: 760, alignment: .leading)
            .frame(maxWidth: .infinity, alignment: .center)
        }
        .scrollIndicators(.hidden)
        // Esc 返回一级页：原来挂在返回按钮上的快捷键，现在统一挂这里。
        .onExitCommand {
            if route != nil { withAnimation(Motion.soft) { route = nil } }
        }
        .onAppear {
            refreshCacheSize()
            passDraft = passphrase
            // 验收用：--settings=feeds 直达二级页，省得截图时手动点。
            if route == nil, let raw = LaunchConfig.value("settings"),
               let r = SettingsRoute(rawValue: raw) {
                route = r
            }
        }
        // 主题切换：写入 UserDefaults 的同时立刻整 App 生效。
        .onChange(of: appearanceMode) { _ in
            AppearanceMode(rawValue: appearanceMode)?.apply()
        }
        // 订阅页的「去设置登录」：直接落到「内容与账号」，不用再点一层。
        .onReceive(NotificationCenter.default.publisher(for: .openSettingsFeeds)) { _ in
            withAnimation(Motion.soft) { route = .feeds }
        }
        .confirmationDialog("确定清除\(clearTarget)？", isPresented: $showClearConfirm, titleVisibility: .visible) {
            Button("清除", role: .destructive) { clearCacheCategory(clearTarget) }
            Button("取消", role: .cancel) {}
        } message: {
            Text(clearTargetHint)
        }
    }

    // MARK: 一级：分组索引

    private var indexSections: some View {
        VStack(alignment: .leading, spacing: 16) {
            // 最常用的留在首页，进来就能拨。
            section("外观") {
                // 主题：跟随系统 / 白天 / 黑夜，整 App 立即生效。
                HStack(alignment: .center, spacing: 12) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text("主题").font(.system(size: 12.5, weight: .medium))
                        Text("切换立即生效，界面配色、材质与订阅页全部跟随。")
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 8)
                    Picker("", selection: $appearanceMode) {
                        ForEach(AppearanceMode.allCases) { m in
                            Text(m.label).tag(m.rawValue)
                        }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .frame(width: 236)
                }
                .padding(.vertical, 4)
                RowDivider()
                toggleRow("显示诗句",
                          "中枢页头问候语下面显示本次启动随机抽的一句古诗词。",
                          $showPoem)
                RowDivider()
                HStack(spacing: 11) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("天气在问候语里 · 黄历在页头").font(.system(size: 12.5, weight: .medium))
                        Text("天气不再是小组件：它直接并进中枢页头问候语（「晚上好，当前所在 xx 天气 0°」）；日期与黄历固定显示在中枢页头问候区的最右边。")
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer(minLength: 8)
                    Text("中枢")
                        .font(.system(size: 10.5))
                        .foregroundStyle(.tertiary)
                }
                .padding(.vertical, 4)
            }

            section("功能设置") {
                linkRow(.feeds)
                RowDivider()
                linkRow(.chat)
                RowDivider()
                linkRow(.privacy)
                RowDivider()
                linkRow(.location)
                RowDivider()
                linkRow(.data)
            }

            section("关于") {
                ValueRow(label: "当前版本", value: appVersion, mono: true)
                RowDivider()
                ValueRow(label: "连接状态",
                        value: store.backendReady ? (store.wsConnected ? "服务运行中 · 实时通道已连接" : "服务运行中") : "启动中…",
                        tint: store.backendReady ? Palette.online : Palette.warn)
                RowDivider()
                linkRow(.about)
            }
        }
    }

    /// 一行入口：图标 + 标题 + 副标题 + 右侧摘要与箭头。
    private func linkRow(_ r: SettingsRoute) -> some View {
        Button {
            withAnimation(Motion.soft) { route = r }
        } label: {
            HStack(spacing: 11) {
                ZStack {
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(r.tint.opacity(0.15))
                    r.icon.body(size: 12).foregroundStyle(r.tint)
                }
                .frame(width: 26, height: 26)

                VStack(alignment: .leading, spacing: 2) {
                    Text(r.title).font(.system(size: 12.5, weight: .medium))
                    Text(r.subtitle)
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }

                Spacer(minLength: 8)

                Text(summary(for: r))
                    .font(.system(size: 10.5, design: .monospaced))
                    .foregroundStyle(.tertiary)
                    .lineLimit(1)

                Icon.chevron.body(size: 9)
                    .foregroundStyle(.tertiary)
            }
            .padding(.vertical, 9)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    /// 入口右侧的一句话摘要。
    private func summary(for r: SettingsRoute) -> String {
        switch r {
        case .feeds: return "\(reader.authors.count) 位作者"
        case .chat: return notifyEnabled ? "通知已开" : "通知已关"
        case .privacy: return encryptEnabled ? "已加密" : "未加密"
        case .location: return placeFull
        case .data: return cacheBytes == 0 ? "空" : DiskCache.humanSize(cacheBytes)
        case .about: return appVersion
        }
    }

    // MARK: 二级页

    private func pageHeader(_ r: SettingsRoute) -> some View {
        PageHeader(title: r.title,
                   subtitle: r.subtitle,
                   icon: r.icon,
                   tint: r.tint,
                   backTitle: "设置",
                   onBack: { withAnimation(Motion.soft) { route = nil } },
                   topInset: 0)
    }

    @ViewBuilder
    private func pageBody(_ r: SettingsRoute) -> some View {
        switch r {
        case .feeds:
            section("平台与账号") { readerRows }
            section("源设置") { sourceRows }
            section("订阅源导入") { importRows }
        case .chat:
            section("输入与通知") {
                inputHeightRow
                RowDivider()
                notifyRow
                RowDivider()
                toggleRow("待办到期提醒", "按到期时间发本地通知；逾期项每天汇总提醒一次（开着 App 才排程）。", $todoNotify)
                RowDivider()
                toggleRow("订阅更新提醒", "启动后台刷新后，发现新作品才提示；12 小时内的缓存不重复抓。", $feedsNotify)
                RowDivider()
                toggleRow("允许 AI 操作工作台", "开着时，AI 能直接改主题、加待办、写便签、查资源、发消息；关掉后这些能力连描述都不下发给模型。", $aiControl)
            }
        case .privacy:
            section("局域网加密") { encryptionRows }
            section("局域网") {
                Text("同一 Wi-Fi 下打开本应用即会自动发现彼此，无需扫码或配对码。消息走本机服务直连，不经过公网。")
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.vertical, 4)
            }
        case .location:
            section("定位与天气") { locationRows }
        case .data:
            section("坚果云备份") { JianguoyunBackupPanel() }
            RowDivider()
            section("备份导出与恢复") { restoreRows }
            RowDivider()
            section("分类清理缓存") { cacheCategoryRows }
            section("数据目录") {
                HStack(spacing: 10) {
                    Button("打开数据目录") { openPath("\(NSHomeDirectory())/Workbench") }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    Button("打开日志目录") { openPath("\(NSHomeDirectory())/Workbench/logs") }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    Spacer()
                }
            }
        case .about:
            section("本机身份") {
                ValueRow(label: "设备 ID", value: store.device.deviceId, mono: true, copyable: true)
                RowDivider()
                ValueRow(label: "设备名称", value: store.device.name, copyable: true)
                RowDivider()
                ValueRow(label: "局域网地址", value: store.device.lanAddress, mono: true, copyable: true)
                RowDivider()
                ValueRow(label: "监听端口", value: "\(store.device.port)", mono: true)
                RowDivider()
                ValueRow(label: "局域网令牌",
                         value: store.lanToken.isEmpty ? "读取中…" : store.lanToken,
                         mono: true, copyable: !store.lanToken.isEmpty)
                RowDivider()
                ValueRow(label: "当前版本", value: appVersion, mono: true)
                HStack(alignment: .top, spacing: 6) {
                    Text("其他设备访问本机的聊天、文件、待办等接口时需带 X-Workbench-Token；本机 App 走回环，不受影响。")
                        .font(.system(size: 10.5))
                        .foregroundStyle(.tertiary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(.top, 8)
            }
            section("关于") {
                HStack(spacing: 12) {
                    AppMark(size: 40)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("个人工作台").font(.system(size: 12.5, weight: .semibold))
                        Text("SwiftUI 原生界面 · 图标素材来自 OpenMoji（CC BY-SA 4.0）")
                            .font(.system(size: 10.5))
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                }
                .padding(.vertical, 4)
            }
        }
    }

    // MARK: 组件

    private var appVersion: String {
        let v = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String
        return v?.isEmpty == false ? v! : (store.device.version.isEmpty ? "—" : store.device.version)
    }

    private var header: some View {
        HStack(alignment: .center, spacing: Space.l) {
            AppMark(size: 46)
            VStack(alignment: .leading, spacing: 3) {
                Text("设置").font(Type.title)
                Text("身份 · 协作 · 安全 · 备份")
                    .font(Type.callout)
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: Space.m)
            HStack(spacing: Space.s) {
                Chip(text: appVersion, tint: Palette.info)
                if store.backendReady {
                    Chip(text: store.wsConnected ? "实时通道已连接" : "服务运行中", tint: Palette.online)
                }
            }
        }
        .padding(.bottom, Space.xs)
    }

    @ViewBuilder
    private func section<Content: View>(_ title: String, @ViewBuilder content: @escaping () -> Content) -> some View {
        GroupCard(title: title) { content() }
    }

    // MARK: 输入框高度

    // MARK: 显示 / 定位

    private func toggleRow(_ title: String, _ desc: String, _ binding: Binding<Bool>) -> some View {
        ToggleRow(label: title, hint: desc, isOn: binding)
    }

    private var placeFull: String {
        guard let w = store.weatherNow, !w.placeFull.isEmpty else { return "未设置 · 默认拉萨" }
        return w.placeFull
    }

    private var locationRows: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .center, spacing: 12) {
                VStack(alignment: .leading, spacing: 3) {
                    Text("当前地区").font(.system(size: 12.5, weight: .medium))
                    Text(placeFull)
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                    if let w = store.weatherNow {
                        Text("当前 \(w.tempDetail) · \(w.stale ? "缓存" : "实时") · 更新于 \(w.at.shortTime)")
                            .font(.system(size: 10.5))
                            .foregroundStyle(.tertiary)
                    }
                }
                Spacer(minLength: 8)

                Button { placePickerOpen = true } label: {
                    HStack(spacing: 4) {
                        Icon.search.body(size: 10.5)
                        Text("换地区").font(.system(size: 11))
                    }
                    .padding(.horizontal, 9)
                    .padding(.vertical, 4)
                    .background(Capsule().fill(Color.primary.opacity(0.06)))
                    .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .popover(isPresented: $placePickerOpen, arrowEdge: .bottom) {
                    PlacePickerPopover(current: placeFull) { picked in
                        placePickerOpen = false
                        Task { await applyPlace(picked) }
                    } search: { q in
                        let local = PlaceIndex.shared.search(q)
                        if !local.isEmpty { return local }
                        let encoded = q.addingPercentEncoding(withAllowedCharacters:
                            CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-._~")) ?? q
                        return try await store.apiCall("/api/geocode?q=\(encoded)")
                    }
                }

                Button {
                    Task {
                        await store.refreshWeatherNow()
                        placeHint = "天气已刷新"
                    }
                } label: {
                    Icon.refresh.body(size: 12)
                        .foregroundStyle(.secondary)
                        .frame(width: 24, height: 24)
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .help("立即刷新天气")
            }

            if !placeHint.isEmpty {
                Text(placeHint)
                    .font(.system(size: 10.5))
                    .foregroundStyle(Palette.online)
            }

            Text("内置 3,237 条区县索引，输入「婺源」「西湖区」这类县级地名也能直接命中；地区只用于天气查询，存在本机不联网上报。")
                .font(.system(size: 10.5))
                .foregroundStyle(.tertiary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    // MARK: 作者订阅

    private var readerRows: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("四家都按作者聚合。登录入口统一在这里：登录后小红书 / 抖音能抓到正文与整组图片，B 站走扫码、酷安只读编辑精选；各家账号互不共用会话。")
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            VStack(spacing: 0) {
                // 登录状态只列内置源；导入源不参与登录，不在此展示「外部源」标识。
                ForEach(Array(FeedPlatform.allCases.filter { $0 != .external }.enumerated()), id: \.offset) { idx, p in
                    if idx > 0 { RowDivider() }
                    platformLoginRow(p)
                }
            }
            .padding(.vertical, 4)
            .padding(.horizontal, 10)
            .background(RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(Color.primary.opacity(0.035)))

            HStack(spacing: 8) {
                Text("\(reader.authors.count) 位作者 · \(reader.items.count) 条作品")
                    .font(.system(size: 10.5))
                    .foregroundStyle(.tertiary)
                Text("· 缓存 \(reader.cacheStats.sizeText) / \(reader.cacheStats.savedText)")
                    .font(.system(size: 10.5))
                    .foregroundStyle(.tertiary)
                Spacer()
                Button {
                    reader.clearCache()
                } label: {
                    Text("清除订阅缓存").font(.system(size: 11))
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .disabled(reader.cacheStats.itemCount == 0)
                Button {
                    Task { await reader.refreshAll() }
                } label: {
                    HStack(spacing: 4) {
                        Icon.refresh.body(size: 10)
                        Text(reader.refreshing ? "抓取中…" : "立即抓取全部").font(.system(size: 11))
                    }
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .disabled(reader.refreshing)
            }
        }
        .sheet(item: $loginTarget) { p in
            PlatformLoginSheet(platform: p) { loginTarget = nil }
        }
    }

    /// 一家平台的登录状态与动作：未登录给「登录」，已登录给「重新登录 / 退出」。
    private func platformLoginRow(_ p: FeedPlatform) -> some View {
        HStack(spacing: 8) {
            p.brandIcon(12)
                .frame(width: 16)
            Text(p.label)
                .font(.system(size: 11.5, weight: .medium))
                .frame(width: 56, alignment: .leading)

            if p.needsLogin {
                LoginBadge(state: login.state(p), compact: true, onDark: false)
            } else {
                // 酷安没有登录入口，显示「未登录」会让人以为要去登录。
                Text("只读")
                    .font(.system(size: 9, weight: .medium))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 6).padding(.vertical, 2)
                    .background(Capsule().fill(FeedPalette.wash(0.08)))
            }

            Text(p.fetchNote)
                .font(.system(size: 10.5))
                .foregroundStyle(.tertiary)
                .lineLimit(1)
                .layoutPriority(-1)

            Spacer(minLength: 6)

            if p.needsLogin {
                if login.isLoggedIn(p) {
                    Button("重新登录") { loginTarget = p }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    Button("退出") { login.signOut(p) }
                        .buttonStyle(.borderless)
                        .controlSize(.small)
                        .foregroundStyle(Palette.danger)
                } else {
                    Button("登录") { loginTarget = p }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                }
            }
        }
        .padding(.vertical, 7)
    }

    // MARK: 源设置（启用 / 停用 / 恢复）

    /// 全部源的开关面板。与订阅侧栏不同，这里**不过滤停用项**：
    /// 停用的无登录源会从订阅列表整体隐藏，若这里也隐藏，就没有任何地方能再启用它。
    private var sourceRows: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("停用后该源不再抓取、也不出现在订阅列表；登录源的内容仍保留，无登录源（酷安编辑精选、导入源）会连入口一起收起。随时可以在这里重新启用。")
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            if reader.configurableAuthors.isEmpty, !reader.builtinCoolapkDismissed {
                Text("还没有源。去订阅页点「+」关注作者，或导入一个订阅源。")
                    .font(.system(size: 11.5))
                    .foregroundStyle(.tertiary)
                    .padding(.vertical, 6)
            } else {
                VStack(spacing: 0) {
                    ForEach(Array(reader.configurableAuthors.enumerated()), id: \.element.id) { idx, author in
                        if idx > 0 { RowDivider() }
                        sourceRow(author)
                    }
                }
            }

            // 内置酷安编辑精选被移除后，这里是唯一的还原入口。
            if reader.builtinCoolapkDismissed {
                HStack(spacing: 8) {
                    Icon.rss.body(size: 11)
                        .foregroundStyle(.secondary)
                        .frame(width: 16)
                    VStack(alignment: .leading, spacing: 1) {
                        Text("酷安编辑精选").font(.system(size: 11.5, weight: .medium))
                        Text("内置源已被移除，恢复后重新出现在订阅列表")
                            .font(.system(size: 10))
                            .foregroundStyle(.tertiary)
                    }
                    Spacer(minLength: 6)
                    Button("恢复") { reader.restoreBuiltinSources() }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                }
                .padding(.vertical, 7)
            }
        }
    }

    private func sourceRow(_ author: FeedAuthor) -> some View {
        HStack(spacing: 8) {
            AuthorAvatar(author: author, size: 20)
            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 5) {
                    Text(author.name)
                        .font(.system(size: 11.5, weight: .medium))
                        .lineLimit(1)
                    if !author.enabled {
                        Text("已停用")
                            .font(.system(size: 8.5))
                            .padding(.horizontal, 4).padding(.vertical, 1)
                            .background(Capsule().fill(Color.primary.opacity(0.07)))
                            .foregroundStyle(.tertiary)
                    }
                }
                Text("\(author.platform.shortLabel) · \(reader.count(for: author.id)) 条")
                    .font(.system(size: 9.5))
                    .foregroundStyle(.tertiary)
            }
            Spacer(minLength: 6)
            Toggle("", isOn: Binding(
                get: { author.enabled },
                set: { reader.setEnabled(author.id, $0) }
            ))
            .toggleStyle(.switch)
            .controlSize(.mini)
            .labelsHidden()
            .help(author.enabled ? "停用该源" : "启用该源")

            if author.platform.needsLogin {
                Button {
                    reader.unfollow(author.id)
                } label: {
                    Icon.trash.body(size: 10)
                        .foregroundStyle(.tertiary)
                        .frame(width: 20, height: 20)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("移除该源")
            }
        }
        .padding(.vertical, 6)
    }

    // MARK: 订阅源导入与规范

    /// 导入入口 + 已导入源管理 + 内置/导入源的编写规范摘要。
    private var importRows: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("所有订阅源按统一的「源」模型管理：内置四家（B 站 / 抖音 / 小红书 / 酷安）与导入源走同一套作者-作品结构、同一套组件与阅读器；导入源直接以源配置里的名称展示，不单独标注来源类型。")
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            HStack(spacing: 8) {
                Button {
                    showImportSourceSheet = true
                } label: {
                    HStack(spacing: 5) {
                        Icon.rss.body(size: 11)
                        Text("导入订阅源…").font(.system(size: 11.5))
                    }
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)

                Button {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(Self.sourceTemplate, forType: .string)
                    importHint = "模板已复制到剪贴板，改完保存为 .json 即可导入。"
                } label: {
                    Text("复制导入模板").font(.system(size: 11.5))
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                Spacer()
            }

            if !importHint.isEmpty {
                Text(importHint)
                    .font(.system(size: 10.5))
                    .foregroundStyle(Palette.online)
            }

            // 已导入源：改名/替换都走「重新导入同名源」，这里可直接移除。
            if !reader.externalAuthors.isEmpty {
                VStack(spacing: 0) {
                    ForEach(Array(reader.externalAuthors.enumerated()), id: \.element.id) { idx, a in
                        if idx > 0 { RowDivider() }
                        HStack(spacing: 8) {
                            Icon.rss.body(size: 10).foregroundStyle(.secondary)
                            Text(a.name)
                                .font(.system(size: 11.5, weight: .medium))
                                .lineLimit(1)
                            Spacer(minLength: 6)
                            Text("\(reader.count(for: a.id)) 条")
                                .font(.system(size: 10, design: .rounded))
                                .monospacedDigit()
                                .foregroundStyle(.tertiary)
                            Button("移除") { reader.removeExternalSource(a.id) }
                                .buttonStyle(.borderless)
                                .controlSize(.small)
                                .foregroundStyle(Palette.danger)
                        }
                        .padding(.vertical, 5)
                    }
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 4)
                .background(RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(Color.primary.opacity(0.035)))
            }

            // 编写规范摘要：内置源一条路由 + 导入源一个 JSON。
            VStack(alignment: .leading, spacing: 7) {
                Text("源编写规范（摘要）")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.secondary)

                Label("内置源（四个平台已内置，无需编写）：新增平台不改 UI —— 加一条抓取路由（WorksProvider）+ 一个 FeedItem.media 分派即可接入统一阅读器；B 站走官方接口、抖音/小红书走离屏 WebView 签名、酷安抓编辑精选页。",
                      systemImage: "dot.square")
                    .font(.system(size: 10.5))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)

                Label("导入源：一个 JSON = 一个源，必填 name 与 items[].id；条目给 video（视频直链）、images（图集）或 summary（文字）其一即可，title / link / cover / publishedAt / likes / views / duration 可选。完整规范见仓库 docs/外部订阅源规范.md，内置源机制见 docs/订阅源规范.md。",
                      systemImage: "doc.text")
                    .font(.system(size: 10.5))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)

                Text(Self.sourceTemplate)
                    .font(.system(size: 9.5, design: .monospaced))
                    .foregroundStyle(.tertiary)
                    .textSelection(.enabled)
                    .padding(8)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .fill(Color.primary.opacity(0.05)))
            }
            .padding(.top, 2)
        }
        .sheet(isPresented: $showImportSourceSheet) {
            ExternalSourceSheet()
        }
    }

    @State private var importHint = ""

    /// 导入模板（也是规范的最小示例）。
    private static let sourceTemplate = """
    {
      "name": "我的源",
      "items": [
        { "id": "demo-1", "title": "一条视频", "video": "https://example.com/clip.mp4", "publishedAt": "2026-11-29 10:00" },
        { "id": "demo-2", "title": "一组图", "images": ["https://example.com/1.jpg"], "summary": "图集说明" },
        { "id": "demo-3", "title": "纯文字", "summary": "直接在阅读器里读的正文。" }
      ]
    }
    """

    // MARK: 分类缓存清理

    private var cacheCategoryRows: some View {
        VStack(alignment: .leading, spacing: 0) {
            cacheCategoryRow(title: "订阅数据",
                             desc: "订阅源的作品清单与封面图；导入源的内容有单独持久化，清理后自动重建，不会丢。",
                             bytes: feedCacheBytes) {
                clearTarget = "订阅数据"
                showClearConfirm = true
            }
            RowDivider()
            cacheCategoryRow(title: "通用缓存",
                             desc: "天气与黄历的离线快照，清除后下次打开会重新获取。",
                             bytes: cacheBytes) {
                clearTarget = "通用缓存"
                showClearConfirm = true
            }
            RowDivider()
            cacheCategoryRow(title: "网页缓存",
                             desc: "URL 网络响应缓存；只清响应体，不影响任何登录状态。",
                             bytes: nil) {
                clearTarget = "网页缓存"
                showClearConfirm = true
            }
            RowDivider()
            HStack(alignment: .center, spacing: 12) {
                VStack(alignment: .leading, spacing: 3) {
                    Text("全部清除").font(.system(size: 12.5, weight: .medium))
                    Text("以上三类一次清完；聊天记录、文件与登录状态不受影响。")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 8)
                Button("全部清除") {
                    clearTarget = "全部缓存"
                    showClearConfirm = true
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }
            .padding(.vertical, 9)

            if !clearedMessage.isEmpty {
                RowDivider()
                Text(clearedMessage)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .padding(.vertical, 8)
            }
        }
    }

    /// 一类缓存：名称 + 说明 + 体积 + 单独的清理按钮。
    private func cacheCategoryRow(title: String, desc: String, bytes: Int64?, action: @escaping () -> Void) -> some View {
        HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.system(size: 12.5, weight: .medium))
                Text(desc)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 8)
            if let bytes {
                Text(bytes == 0 ? "空" : DiskCache.humanSize(bytes))
                    .font(.system(size: 11.5, design: .monospaced))
                    .foregroundStyle(.secondary)
            }
            Button("清理") { action() }
                .buttonStyle(.bordered)
                .controlSize(.small)
        }
        .padding(.vertical, 9)
    }

    private var clearTargetHint: String {
        switch clearTarget {
        case "订阅数据": return "将删除订阅作品清单与封面缓存；导入源会自动重建内容。"
        case "通用缓存": return "将删除天气与黄历的离线快照，下次打开重新获取。"
        case "网页缓存": return "将清空网络响应缓存，不影响聊天记录、文件与登录状态。"
        default: return "将清空以上三类缓存；聊天记录、文件与登录状态不受影响。"
        }
    }

    private func applyPlace(_ place: GeoPlace) async {
        let body: [String: String] = [
            "weather_lat": String(format: "%.4f", place.latitude),
            "weather_lon": String(format: "%.4f", place.longitude),
            "weather_city": place.display
        ]
        do {
            let _: EmptyData = try await store.apiCall("/api/settings", method: "POST", json: body)
            placeHint = "已切换到 \(place.display)"
            await store.refreshWeatherNow()
        } catch {
            placeHint = "切换失败：\(error.localizedDescription)"
        }
    }

    private var inputHeightRow: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                VStack(alignment: .leading, spacing: 3) {
                    Text("输入框高度").font(.system(size: 12.5, weight: .medium))
                    Text("默认高度，输入多行会自动变高（最高 260）。")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Text("\(Int(inputMin)) pt")
                    .font(.system(size: 11.5, design: .monospaced))
                    .foregroundStyle(.secondary)
            }
            HStack(spacing: 10) {
                Text("矮").font(.system(size: 10)).foregroundStyle(.tertiary)
                Slider(value: $inputMin, in: 28...96, step: 2)
                Text("高").font(.system(size: 10)).foregroundStyle(.tertiary)
            }
        }
        .padding(.vertical, 9)
    }

    // MARK: 通知

    private var notifyRow: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .center, spacing: 12) {
                VStack(alignment: .leading, spacing: 3) {
                    Text("消息通知").font(.system(size: 12.5, weight: .medium))
                    Text("收到非当前会话的消息时弹系统通知，点通知可直接跳到该会话。")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 8)
                Toggle("", isOn: $notifyEnabled)
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .controlSize(.small)
            }
        }
        .padding(.vertical, 9)
    }

    // MARK: 备份

    // MARK: 备份导出与恢复

    private var restoreRows: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("备份文件名自带日期（workbench-backup-年月日-时分秒.json.enc）。恢复是**覆盖式**的：备份里的数据接管本机的待办、便签、AI 配置与订阅数据。")
                .font(.system(size: 11.5))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            HStack(spacing: 10) {
                Button {
                    restoreMessage = ""
                    if let url = BackupRestore.pickBackupFile() {
                        pendingRestore = .local(url)
                    }
                } label: {
                    HStack(spacing: 6) {
                        if restoring { ProgressView().controlSize(.mini) }
                        Text("本地恢复…")
                    }
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .disabled(restoring)

                Button {
                    restoreMessage = ""
                    pendingRestore = .webdavLatest
                } label: {
                    HStack(spacing: 6) {
                        if restoring { ProgressView().controlSize(.mini) }
                        Text("恢复坚果云最新备份")
                    }
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .disabled(restoring || !BackupPrefs.credentialsReady)

                Button {
                    restoreMessage = ""
                    exporting = true
                    Task { @MainActor in
                        let out = await BackupRestore.exportLocalBackup()
                        restoreMessage = out.message
                        exporting = false
                    }
                } label: {
                    HStack(spacing: 6) {
                        if exporting { ProgressView().controlSize(.mini) }
                        Text("导出本地备份")
                    }
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .disabled(exporting)
                Spacer()
            }

            if !restoreMessage.isEmpty {
                Text(restoreMessage)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Text("聊天记录不在恢复范围：消息的事实源在本机服务数据库，POST 导入会向全屋设备重新广播一遍。")
                .font(.system(size: 10.5))
                .foregroundStyle(.tertiary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.vertical, 4)
        // 恢复的二次确认：覆盖会清掉本机现有数据，必须明确点过一次「覆盖恢复」才执行。
        .confirmationDialog(confirmTitle,
                            isPresented: Binding(get: { pendingRestore != nil },
                                                 set: { if !$0 { pendingRestore = nil } }),
                            titleVisibility: .visible) {
            Button("覆盖恢复（不可撤销）", role: .destructive) { runPendingRestore() }
            Button("取消", role: .cancel) { pendingRestore = nil }
        } message: {
            Text(confirmMessage)
        }
    }

    private var confirmTitle: String {
        switch pendingRestore {
        case .webdavLatest: return "恢复坚果云上的最新备份？"
        case .local(let url): return "恢复「\(url.lastPathComponent)」？"
        case nil: return ""
        }
    }

    private var confirmMessage: String {
        "恢复将以备份包内容**覆盖**本机现有数据：待办先清空再重建、便签与 AI 配置整体接管、订阅数据替换。聊天记录不受影响。此操作不可撤销。"
    }

    private func runPendingRestore() {
        guard let pending = pendingRestore else { return }
        restoring = true
        Task { @MainActor in
            let out: BackupRestore.Outcome
            switch pending {
            case .local(let url): out = await BackupRestore.restore(from: url, replace: true)
            case .webdavLatest: out = await BackupRestore.restoreLatestFromWebDAV(replace: true)
            }
            restoreMessage = out.message
            restoring = false
            pendingRestore = nil
        }
    }

    // MARK: 加密

    @ViewBuilder
    private var encryptionRows: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .center, spacing: 12) {
                VStack(alignment: .leading, spacing: 3) {
                    Text("消息加密").font(.system(size: 12.5, weight: .medium))
                    Text("开启后聊天正文用 AES-256-GCM 加密后再落库与转发；两端口令一致才能解密。")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 8)
                Toggle("", isOn: encryptBinding)
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .controlSize(.small)
            }

            RowDivider()

            HStack(spacing: 8) {
                // 口令框：默认密文，右侧眼睛按钮可临时显示成明文核对。
                HStack(spacing: 6) {
                    Group {
                        if revealPass {
                            TextField("加密口令（两端需一致）", text: $passDraft)
                        } else {
                            SecureField("加密口令（两端需一致）", text: $passDraft)
                        }
                    }
                    .textFieldStyle(.plain)
                    .font(.system(size: 12))
                    .onSubmit { savePassphrase() }

                    Button {
                        withAnimation(Motion.soft) { revealPass.toggle() }
                    } label: {
                        (revealPass ? Icon.eyeOff : Icon.eye).body(size: 13)
                            .foregroundStyle(revealPass ? Palette.accent : Color.secondary)
                            .frame(width: 18, height: 18)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help(revealPass ? "隐藏口令" : "显示口令")
                    .accessibilityLabel(revealPass ? "隐藏口令" : "显示口令")
                }
                .padding(.horizontal, 9)
                .padding(.vertical, 6)
                .background(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(Color.primary.opacity(0.05))
                )

                Button("保存口令") { savePassphrase() }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .disabled(passDraft.trimmingCharacters(in: .whitespaces).isEmpty)

                Button("清空") {
                    passDraft = ""
                    passphrase = ""
                    encryptEnabled = false
                    cryptoHint = "已清空口令并关闭加密。"
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .disabled(passphrase.isEmpty && passDraft.isEmpty)
            }

            HStack(spacing: 6) {
                Icon.lock.body(size: 10)
                    .foregroundStyle(encryptEnabled ? Palette.online : Color.secondary)
                Text(cryptoStateText)
                    .font(.system(size: 10.5))
                    .foregroundStyle(cryptoHint.isEmpty ? .secondary : .primary)
            }

            if !cryptoHint.isEmpty {
                Text(cryptoHint)
                    .font(.system(size: 10.5))
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 9)
    }

    private var cryptoStateText: String {
        if encryptEnabled {
            return "已开启 · 口令 \(passphrase.count) 位 · 旧消息若用别的口令将显示为「加密消息」"
        }
        return "未开启 · 消息以明文在局域网传输"
    }

    private var encryptBinding: Binding<Bool> {
        Binding(get: { encryptEnabled }, set: { on in
            if on && passphrase.trimmingCharacters(in: .whitespaces).isEmpty {
                encryptEnabled = false
                cryptoHint = "请先填写并保存口令，再开启加密。"
            } else {
                encryptEnabled = on
                cryptoHint = on ? "已开启加密，新消息将以密文传输。" : "已关闭加密。"
            }
        })
    }

    private func savePassphrase() {
        let pass = passDraft.trimmingCharacters(in: .whitespaces)
        guard !pass.isEmpty else { return }
        let changed = !passphrase.isEmpty && passphrase != pass
        passphrase = pass
        cryptoHint = changed
            ? "口令已更新。此前的旧消息用旧口令加密，将无法解密。"
            : "口令已保存。其他设备需要填写同一口令才能读懂消息。"
    }

    // MARK: 动作

    private func refreshCacheSize() {
        cacheBytes = DiskCache.shared.totalBytes()
        feedCacheBytes = FeedCache.shared.totalBytes()
    }

    /// 按类别清缓存；"全部缓存" 一次清三类。
    private func clearCacheCategory(_ target: String) {
        var freed: Int64 = 0
        var parts: [String] = []

        if target == "订阅数据" || target == "全部缓存" {
            let before = FeedCache.shared.totalBytes()
            reader.clearCache()
            freed += before
            parts.append("订阅数据 \(DiskCache.humanSize(before))")
        }
        if target == "通用缓存" || target == "全部缓存" {
            let before = DiskCache.shared.clear()
            NotificationCenter.default.post(name: .cacheCleared, object: nil)
            freed += before
            parts.append("通用缓存 \(DiskCache.humanSize(before))")
        }
        if target == "网页缓存" || target == "全部缓存" {
            URLCache.shared.removeAllCachedResponses()
            parts.append("网页缓存")
        }

        clearedMessage = parts.isEmpty
            ? "缓存已是空的"
            : "已清除（\(parts.joined(separator: " · "))）\(freed > 0 ? "，释放 \(DiskCache.humanSize(freed))" : "")"
        refreshCacheSize()
    }

    private func openPath(_ path: String) {
        let url = URL(fileURLWithPath: path)
        if !FileManager.default.fileExists(atPath: path) {
            try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        }
        NSWorkspace.shared.open(url)
    }
}

// MARK: - 键值行

struct ValueRow: View {
    let label: String
    let value: String
    var mono: Bool = false
    var copyable: Bool = false
    var tint: Color? = nil

    @State private var justCopied = false

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: Space.xl) {
            Text(label)
                .font(Type.callout)
                .foregroundStyle(.secondary)
                .frame(width: 132, alignment: .leading)

            Text(value.isEmpty ? "—" : value)
                .font(mono ? Type.mono : Type.callout)
                .foregroundStyle(tint ?? .primary)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)

            if copyable {
                Button {
                    let pb = NSPasteboard.general
                    pb.clearContents()
                    pb.setString(value, forType: .string)
                    withAnimation(Motion.soft) { justCopied = true }
                    DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) {
                        withAnimation(Motion.soft) { justCopied = false }
                    }
                } label: {
                    Group {
                        if justCopied {
                            Icon.check.body(size: 12).foregroundStyle(Palette.online)
                        } else {
                            Icon.copy.body(size: 12).foregroundStyle(.secondary)
                        }
                    }
                    .frame(width: 22, height: 22)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("复制")

            }
        }
        .padding(.vertical, 9)
    }
}

// 行分隔线已抽到 Components.swift 的 RowDivider（支持 inset）。


// MARK: - App 标记（矢量，与 App 图标同源）

struct AppMark: View {
    var size: CGFloat = 44

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: size * 0.235, style: .continuous)
                .fill(
                    LinearGradient(
                        colors: [Color(red: 0.36, green: 0.42, blue: 0.96),
                                 Color(red: 0.24, green: 0.76, blue: 0.86)],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )
                )
                .overlay(
                    RoundedRectangle(cornerRadius: size * 0.235, style: .continuous)
                        .strokeBorder(Color.white.opacity(0.22), lineWidth: 1)
                )
            Icon.logo.body(size: size * 0.56)
                .foregroundStyle(.white)
        }
        .frame(width: size, height: size)
        .shadow(color: .black.opacity(0.16), radius: size * 0.09, y: size * 0.03)
    }
}

extension Notification.Name {
    static let cacheCleared = Notification.Name("cacheCleared")
}
// MARK: - 地区选择（区县级）

/// 搜索地名 → 选一个 → 写入设置。数据源是 Open-Meteo Geocoding（GeoNames），
/// 返回里带 admin1/admin2/admin3，正好对应省 / 地市 / 区县。
struct PlacePickerPopover: View {
    let current: String
    var onPick: (GeoPlace) -> Void
    var search: (String) async throws -> [GeoPlace]

    @State private var query = ""
    @State private var results: [GeoPlace] = []
    @State private var loading = false
    @State private var message = ""
    @FocusState private var focused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            VStack(alignment: .leading, spacing: 2) {
                Text("定位到区县").font(.system(size: 12.5, weight: .semibold))
                Text("当前：\(current)")
                    .font(.system(size: 10.5))
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            }

            HStack(spacing: 6) {
                TextField("省 / 市 / 区县，如「婺源」", text: $query)
                    .textFieldStyle(.plain)
                    .font(.system(size: 12))
                    .focused($focused)
                    .onSubmit { Task { await runSearch() } }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 5)
                    .background(
                        RoundedRectangle(cornerRadius: 7, style: .continuous)
                            .fill(Color.primary.opacity(0.06))
                    )

                Button("搜索") { Task { await runSearch() } }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .disabled(query.trimmingCharacters(in: .whitespaces).isEmpty || loading)
            }

            if loading {
                HStack(spacing: 6) {
                    ProgressView().controlSize(.small)
                    Text("搜索中…").font(.system(size: 10.5)).foregroundStyle(.secondary)
                }
            } else if !message.isEmpty {
                Text(message).font(.system(size: 10.5)).foregroundStyle(.secondary)
            }

            if !results.isEmpty {
                ScrollView {
                    VStack(spacing: 0) {
                        ForEach(results) { p in
                            Button { onPick(p) } label: { row(p) }
                                .buttonStyle(.plain)
                            if p.id != results.last?.id {
                                Rectangle().fill(Palette.hairline).frame(height: 1)
                            }
                        }
                    }
                }.scrollIndicators(.hidden)
                .frame(maxHeight: 216)
            } else if !loading && message.isEmpty {
                Text("内置 \(PlaceIndex.shared.count) 个行政区划，输入区县名即可（如「婺源」「西湖区」）。")
                    .font(.system(size: 10.5))
                    .foregroundStyle(.tertiary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(12)
        .frame(width: 306)
        .onAppear { focused = true }
    }

    private func row(_ p: GeoPlace) -> some View {
        HStack(spacing: 8) {
            Icon.weather.body(size: 12).foregroundStyle(Palette.warn.opacity(0.8))
            VStack(alignment: .leading, spacing: 1) {
                Text(p.display.isEmpty ? p.name : p.display)
                    .font(.system(size: 11.5))
                    .lineLimit(1)
                Text(String(format: "%.3f, %.3f", p.latitude, p.longitude))
                    .font(.system(size: 9.5))
                    .foregroundStyle(.tertiary)
            }
            Spacer(minLength: 4)
        }
        .padding(.vertical, 5)
        .contentShape(Rectangle())
    }

    private func runSearch() async {
        let q = query.trimmingCharacters(in: .whitespaces)
        guard !q.isEmpty else { return }
        loading = true
        message = ""
        do {
            let hits = try await search(q)
            results = hits
            if hits.isEmpty { message = "没找到「\(q)」，换个更完整的名字试试。" }
        } catch {
            results = []
            message = "搜索失败：\(error.localizedDescription)"
        }
        loading = false
    }
}
