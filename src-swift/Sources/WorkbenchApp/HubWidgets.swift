import SwiftUI
import AppKit

// MARK: - 中枢小组件：模型
//
// 设计对齐 iOS / macOS 的小组件：每个功能是一张不可再分的卡片，
// 有「方形 / 长方形 / 大号」三种尺寸，可增删、可换尺寸、可拖动排序，
// 布局落在 UserDefaults 里，重启后原样恢复。

/// 小组件尺寸。
enum HubWidgetSize: String, Codable, CaseIterable, Identifiable {
    case square     // 半宽方块，两个一行
    case wide       // 整行，矮
    case tall       // 整行，高（放图表/长列表）

    var id: String { rawValue }

    var label: String {
        switch self {
        case .square: return "方形"
        case .wide: return "长方形"
        case .tall: return "大号"
        }
    }

    /// 占几列（网格固定两列）。
    var columns: Int { self == .square ? 1 : 2 }

    func height(compact: Bool) -> CGFloat {
        switch self {
        case .square: return compact ? 150 : 160
        case .wide: return compact ? 138 : 148
        case .tall: return compact ? 296 : 330
        }
    }

    /// 编辑态点一下轮换：方形 → 长方形 → 大号 → 方形。
    var next: HubWidgetSize {
        switch self {
        case .square: return .wide
        case .wide: return .tall
        case .tall: return .square
        }
    }
}

/// 可添加的小组件种类。新增一个功能只要在这里加一个 case。
enum HubWidgetKind: String, Codable, CaseIterable, Identifiable {
    case todo, feeds, memo, device, system
    case weather, almanac
    case quick, monitor, watch, transfer, ai

    var id: String { rawValue }

    var title: String {
        switch self {
        case .todo: return "待办"
        case .feeds: return "订阅"
        case .memo: return "便签"
        case .device: return "局域网"
        case .system: return "本机"
        case .weather: return "天气"
        case .almanac: return "日期与黄历"
        case .quick: return "快捷入口"
        case .monitor: return "实时曲线"
        case .watch: return "一起看"
        case .transfer: return "传文件"
        case .ai: return "AI 助手"
        }
    }

    var summary: String {
        switch self {
        case .todo: return "未完成待办，勾一下就能结掉"
        case .feeds: return "关注作者的最新作品，点开即读"
        case .memo: return "随手记的便签，按最近修改排"
        case .device: return "同 Wi-Fi 下的其他设备"
        case .system: return "CPU / 内存 / 磁盘占用"
        case .weather: return "当前城市与温度"
        case .almanac: return "今天的农历、宜与忌"
        case .quick: return "新建待办、写便签、传文件、一起看"
        case .monitor: return "近 90 秒曲线 + 每核占用"
        case .watch: return "局域网同看视频的房间状态"
        case .transfer: return "本机地址，同网设备互传"
        case .ai: return "已配置的 AI 助手，点开就聊"
        }
    }

    var icon: Icon {
        switch self {
        case .todo: return .todo
        case .feeds: return .reader
        case .memo: return .memo
        case .device: return .wifi
        case .system: return .cpu
        case .weather: return .weather
        case .almanac: return .almanac
        case .quick: return .grid
        case .monitor: return .sparkles
        case .watch: return .play
        case .transfer: return .transfer
        case .ai: return .chat
        }
    }

    var tint: Color {
        switch self {
        case .todo: return Palette.accent
        case .feeds: return Palette.warn
        case .memo: return Palette.online
        case .device: return Palette.online
        case .system: return Palette.info
        case .weather: return Palette.warn
        case .almanac: return Palette.accent
        case .quick: return Palette.accent
        case .monitor: return Palette.info
        case .watch: return Palette.accent
        case .transfer: return Palette.online
        case .ai: return Palette.accent
        }
    }

    /// 新建时的默认尺寸。
    var defaultSize: HubWidgetSize {
        switch self {
        case .weather, .almanac, .watch, .transfer: return .square
        case .monitor: return .tall
        default: return .wide
        }
    }

    /// 允许的尺寸（有些内容只有整行才放得下）。
    var allowedSizes: [HubWidgetSize] {
        switch self {
        case .weather, .almanac, .watch, .transfer: return [.square, .wide]
        case .monitor: return [.tall, .wide]
        default: return [.square, .wide, .tall]
        }
    }
}

/// 布局里的一项。
struct HubWidgetItem: Codable, Identifiable, Hashable {
    var kind: HubWidgetKind
    var size: HubWidgetSize

    var id: String { kind.rawValue }

    init(_ kind: HubWidgetKind, _ size: HubWidgetSize? = nil) {
        self.kind = kind
        self.size = size ?? kind.defaultSize
    }
}

// MARK: - 布局仓库

/// 中枢布局的持久化仓库。数组顺序即展示顺序。
@MainActor
final class HubLayoutStore: ObservableObject {
    static let shared = HubLayoutStore()

    @Published private(set) var items: [HubWidgetItem] = []
    /// 第一次进来用一套默认布局；用户改过之后就一直用他自己的。
    @Published private(set) var customized = false

    private let key = "hub.widgets.v1"
    private let customKey = "hub.widgets.customized"
    private let defaults = UserDefaults.standard

    private init() {
        customized = defaults.bool(forKey: customKey)
        if let data = defaults.data(forKey: key), !data.isEmpty {
            let saved = Self.decode(data)
            if !saved.isEmpty {
                items = saved
                return
            }
        }
        items = Self.defaultLayout
    }

    /// 宽松解码：某个小组件被下架（比如早期的「诗词」）时，
    /// 只跳过那一条，其余布局照旧 —— 不能让整份布局因为一个枚举值不认识就回退默认。
    private struct RawItem: Decodable {
        let kind: String
        let size: String?
    }

    nonisolated static func decode(_ data: Data) -> [HubWidgetItem] {
        guard let raws = try? JSONDecoder().decode([RawItem].self, from: data) else { return [] }
        var seen = Set<HubWidgetKind>()
        return raws.compactMap { raw in
            guard let kind = HubWidgetKind(rawValue: raw.kind), !seen.contains(kind) else { return nil }
            seen.insert(kind)
            let wanted = raw.size.flatMap(HubWidgetSize.init(rawValue:)) ?? kind.defaultSize
            return HubWidgetItem(kind, kind.allowedSizes.contains(wanted) ? wanted : kind.defaultSize)
        }
    }

    /// 默认布局：先「与环境有关的两张小卡」，再三条内容主线，最后是随手可用的入口。
    static var defaultLayout: [HubWidgetItem] {
        [
            HubWidgetItem(.weather, .square),
            HubWidgetItem(.almanac, .square),
            HubWidgetItem(.todo, .wide),
            HubWidgetItem(.feeds, .wide),
            HubWidgetItem(.memo, .wide),
            HubWidgetItem(.device, .square),
            HubWidgetItem(.system, .square),
            HubWidgetItem(.quick, .wide)
        ]
    }

    var available: [HubWidgetKind] {
        HubWidgetKind.allCases.filter { kind in !items.contains { $0.kind == kind } }
    }

    func add(_ kind: HubWidgetKind) {
        guard !items.contains(where: { $0.kind == kind }) else { return }
        items.append(HubWidgetItem(kind))
        save()
    }

    func remove(_ kind: HubWidgetKind) {
        items.removeAll { $0.kind == kind }
        save()
    }

    func cycleSize(_ kind: HubWidgetKind) {
        guard let i = items.firstIndex(where: { $0.kind == kind }) else { return }
        let allowed = kind.allowedSizes
        guard allowed.count > 1 else { return }
        let current = items[i].size
        let nextIndex = (allowed.firstIndex(of: current).map { $0 + 1 } ?? 0) % allowed.count
        items[i].size = allowed[nextIndex]
        save()
    }

    func move(_ kind: HubWidgetKind, by delta: Int) {
        guard let i = items.firstIndex(where: { $0.kind == kind }) else { return }
        let j = i + delta
        guard items.indices.contains(j) else { return }
        items.swapAt(i, j)
        save()
    }

    /// 拖动排序：把 from 挪到 to 之前。
    func move(from: Int, to: Int) {
        guard items.indices.contains(from), to >= 0, to <= items.count, from != to else { return }
        let moving = items.remove(at: from)
        let target = from < to ? to - 1 : to
        items.insert(moving, at: min(max(target, 0), items.count))
        save()
    }

    func move(kind: HubWidgetKind, before target: HubWidgetKind) {
        guard let from = items.firstIndex(where: { $0.kind == kind }),
              let to = items.firstIndex(where: { $0.kind == target }), from != to else { return }
        move(from: from, to: to)
    }

    func reset() {
        items = Self.defaultLayout
        customized = false
        defaults.set(false, forKey: customKey)
        save()
    }

    private func save() {
        customized = true
        defaults.set(true, forKey: customKey)
        if let data = try? JSONEncoder().encode(items) {
            defaults.set(data, forKey: key)
        }
    }
}

// MARK: - 网格排版

/// 一行的排布：方形两两并排，其余整行占满。
enum HubRowPlan: Identifiable {
    case single(HubWidgetItem)
    case pair(HubWidgetItem, HubWidgetItem)

    var id: String {
        switch self {
        case .single(let a): return "s-\(a.id)"
        case .pair(let a, let b): return "p-\(a.id)-\(b.id)"
        }
    }

    var items: [HubWidgetItem] {
        switch self {
        case .single(let a): return [a]
        case .pair(let a, let b): return [a, b]
        }
    }

    /// 贪心打包：相邻的两个方形合成一行，其它各自一行。
    static func plan(_ items: [HubWidgetItem]) -> [HubRowPlan] {
        var out: [HubRowPlan] = []
        var pending: HubWidgetItem?
        for item in items {
            if item.size == .square {
                if let p = pending {
                    out.append(.pair(p, item))
                    pending = nil
                } else {
                    pending = item
                }
            } else {
                out.append(.single(item))
            }
        }
        if let p = pending { out.append(.single(p)) }
        return out
    }
}

// MARK: - 卡片外壳

/// 所有小组件共用的外壳。
///
/// 视觉上刻意做得「像一块实体卡」而不是「一个带边框的容器」：
/// 白色（深色下抬两层）底 + 从左上向右下扩散的一层极淡品牌色，
/// 顶边一道高光、四周一圈 1px 描边、底下一点柔和投影 —— 这三层叠起来才有厚度。
struct HubWidgetShell<Content: View>: View {
    let item: HubWidgetItem
    var subtitle: String?
    var editing: Bool
    var onOpen: (() -> Void)?
    var onCycleSize: () -> Void
    var onRemove: () -> Void
    @ViewBuilder var content: () -> Content

    @State private var hot = false
    @Environment(\.colorScheme) private var scheme

    private var shape: RoundedRectangle {
        RoundedRectangle(cornerRadius: 16, style: .continuous)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            content()
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .padding(.top, Space.m)
        }
        .padding(.horizontal, 15)
        .padding(.top, 13)
        .padding(.bottom, 14)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(surface)
        .overlay(border)
        .shadow(color: Color.black.opacity(scheme == .dark ? (hot ? 0.38 : 0.26)
                                                          : (hot ? 0.10 : 0.055)),
                radius: hot ? 13 : 8, y: hot ? 5 : 3)
        .overlay(alignment: .topTrailing) {
            if editing {
                HStack(spacing: 4) {
                    Button(action: onCycleSize) {
                        HStack(spacing: 3) {
                            Icon.grid.body(size: 8)
                            Text(item.size.label).font(.system(size: 9, weight: .medium))
                        }
                        .padding(.horizontal, 6).padding(.vertical, 3)
                        .background(Capsule().fill(item.kind.tint.opacity(0.14)))
                        .foregroundStyle(item.kind.tint)
                    }
                    .buttonStyle(.plain)
                    .help("换尺寸")

                    Button(action: onRemove) {
                        Icon.close.body(size: 8)
                            .foregroundStyle(Palette.danger)
                            .padding(4)
                            .background(Circle().fill(Palette.danger.opacity(0.12)))
                    }
                    .buttonStyle(.plain)
                    .help("移除这个小组件")
                }
                .padding(9)
            }
        }
        .overlay(alignment: .bottomTrailing) {
            if editing {
                HStack(spacing: 3) {
                    dragHandle(symbol: .chevronDown, help: "后移") {
                        NotificationCenter.default.post(name: .hubMoveWidget, object: (item.kind, 1))
                    }
                    dragHandle(symbol: .chevron, help: "前移", flipped: true) {
                        NotificationCenter.default.post(name: .hubMoveWidget, object: (item.kind, -1))
                    }
                }
                .padding(9)
            }
        }
        .contentShape(shape)
        .onHover { inside in
            withAnimation(Motion.soft) { hot = inside }
        }
        .onTapGesture {
            // 编辑态点整卡不跳转：那时用户想调整布局，误跳走很烦。
            guard !editing, let onOpen else { return }
            onOpen()
        }
        .scaleEffect(hot && !editing ? 1.006 : 1)
        .animation(Motion.snap, value: hot)
    }

    // MARK: 表面三层

    private var surface: some View {
        ZStack {
            shape.fill(scheme == .dark ? Palette.raised(scheme) : Color.white)
            // 品牌色只染左上角，浓度低到「几乎看不出颜色，但看得出有光」。
            shape.fill(
                LinearGradient(colors: [item.kind.tint.opacity(scheme == .dark ? 0.13 : 0.055), .clear],
                               startPoint: .topLeading,
                               endPoint: .center)
            )
        }
    }

    private var border: some View {
        shape.strokeBorder(
            editing
                ? AnyShapeStyle(item.kind.tint.opacity(hot ? 0.65 : 0.45))
                : AnyShapeStyle(LinearGradient(
                    colors: [Color.white.opacity(scheme == .dark ? 0.07 : 0.95),
                             Color.primary.opacity(0.07)],
                    startPoint: .top, endPoint: .bottom)),
            lineWidth: editing ? 1.4 : 1
        )
    }

    private func dragHandle(symbol: Icon, help: String, flipped: Bool = false, run: @escaping () -> Void) -> some View {
        Button(action: run) {
            symbol.body(size: 8)
                .rotationEffect(.degrees(flipped ? 90 : -90))
                .foregroundStyle(.secondary)
                .padding(4)
                .background(Circle().fill(Color.primary.opacity(0.06)))
        }
        .buttonStyle(.plain)
        .help(help)
    }

    private var header: some View {
        HStack(spacing: 6) {
            item.kind.icon.body(size: 11.5)
                .foregroundStyle(item.kind.tint)
                .frame(width: 14)

            Text(item.kind.title)
                .font(.system(size: 12.5, weight: .semibold))
                .lineLimit(1)

            Spacer(minLength: 6)

            if let subtitle, !subtitle.isEmpty {
                Text(subtitle)
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundStyle(.tertiary)
                    .lineLimit(1)
            }
            if let onOpen, !editing {
                Icon.chevron.body(size: 9)
                    .foregroundStyle(hot ? Palette.accent : Color.primary.opacity(0.16))
                    .onTapGesture(perform: onOpen)
            }
        }
        .frame(height: 18)
    }
}

/// 空态文案（卡内统一写法）。
struct HubEmpty: View {
    let title: String
    var detail: String?
    var action: (title: String, run: () -> Void)?

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(Type.callout).foregroundStyle(.secondary)
            if let detail {
                Text(detail)
                    .font(Type.caption)
                    .foregroundStyle(.tertiary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let action {
                Button(action: action.run) {
                    Text(action.title)
                        .font(Type.caption)
                        .foregroundStyle(Palette.accent)
                        .padding(.horizontal, Space.m)
                        .frame(height: 22)
                        .background(Capsule().fill(Palette.accent.opacity(0.10)))
                }
                .buttonStyle(.plain)
                .padding(.top, 2)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

extension Notification.Name {
    /// 编辑态里调整顺序：object 是 (HubWidgetKind, delta)。
    static let hubMoveWidget = Notification.Name("workbench.hub.moveWidget")
}

// MARK: - 小组件内容

/// 一张小组件的内容区。数据都取自现有单例，不额外起请求（黄历是唯一按需拉的）。
struct HubWidgetBody: View {
    let item: HubWidgetItem
    var onGo: (HubDestination) -> Void

    @EnvironmentObject private var store: Store
    @ObservedObject private var feeds = FeedsStore.shared
    @ObservedObject private var monitor = SystemMonitor.shared
    @ObservedObject private var memos = MemoStore.shared
    @ObservedObject private var watch = WatchSession.shared

    private var tall: Bool { item.size == .tall }
    private var square: Bool { item.size == .square }

    var body: some View {
        Group {
            switch item.kind {
            case .todo: todoBody
            case .feeds: feedBody
            case .memo: memoBody
            case .device: deviceBody
            case .system: systemBody
            case .weather: weatherBody
            case .almanac: AlmanacWidgetBody(square: square)
            case .quick: quickBody
            case .monitor: monitorBody
            case .watch: watchBody
            case .transfer: transferBody
            case .ai: aiBody
            }
        }
    }

    // MARK: 待办

    private var openTodos: [TodoItem] {
        TodoCache.items.filter { $0.deletedAt == nil && !$0.done }
            .sorted { (TodoDue.parse($0.due) ?? .distantFuture) < (TodoDue.parse($1.due) ?? .distantFuture) }
    }

    private var todoBody: some View {
        let list = openTodos
        return Group {
            if list.isEmpty {
                HubEmpty(title: "没有未完成的待办", detail: "加一条，勾掉一条，就这样。",
                         action: ("去新建", { onGo(.todo) }))
            } else {
                VStack(spacing: 0) {
                    ForEach(Array(list.prefix(tall ? 6 : 3))) { todo in
                        HubRow(action: nil) {
                            Icon.circle.body(size: 11).foregroundStyle(.tertiary)
                            Text(todo.title).font(Type.callout).lineLimit(1)
                            Spacer(minLength: Space.xs)
                            if let due = TodoDue.label(todo.due) {
                                Text(due.text)
                                    .font(Type.caption)
                                    .foregroundStyle(due.overdue ? Palette.danger : Color.secondary)
                            }
                        }
                    }
                    Spacer(minLength: 0)
                    if list.count > (tall ? 6 : 3) {
                        Text("还有 \(list.count - (tall ? 6 : 3)) 项")
                            .font(Type.caption)
                            .foregroundStyle(.tertiary)
                            .padding(.leading, Space.m)
                            .padding(.top, 2)
                    } else {
                        // 条数少的时候用一行「加一条」把空白填上，别留一大片空。
                        HubRow(action: { onGo(.todo) }) {
                            Icon.plus.body(size: 10).foregroundStyle(.tertiary)
                            Text("再加一条")
                                .font(Type.caption)
                                .foregroundStyle(.tertiary)
                        }
                    }
                }
            }
        }
    }

    // MARK: 订阅

    private var feedBody: some View {
        Group {
            if feeds.items.isEmpty {
                HubEmpty(title: "还没关注任何作者", detail: "加上一个主页链接，作品会按时出现在这里。",
                         action: ("去添加", { onGo(.feeds) }))
            } else {
                VStack(spacing: 0) {
                    ForEach(Array(feeds.items.prefix(tall ? 6 : 3))) { entry in
                        HubRow(action: { store.feedReader = entry }) {
                            entry.platform.brandIcon(14)
                            Text(entry.title).font(Type.callout).lineLimit(1)
                            Spacer(minLength: Space.xxs)
                            if let d = entry.duration, !d.isEmpty {
                                Text(d).font(Type.caption).foregroundStyle(.tertiary)
                            } else {
                                Text(entry.author).font(Type.caption).foregroundStyle(.tertiary).lineLimit(1)
                            }
                        }
                    }
                }
            }
        }
    }

    // MARK: 便签

    private var memoBody: some View {
        let list = memos.memos.sorted { $0.updatedAt > $1.updatedAt }
        return Group {
            if list.isEmpty {
                HubEmpty(title: "还没有便签", detail: "随手记一句，留在本机。",
                         action: ("写一张", { onGo(.memo) }))
                    .frame(maxHeight: .infinity, alignment: .center)
            } else {
                VStack(spacing: 0) {
                    ForEach(Array(list.prefix(tall ? 6 : 3))) { memo in
                        HubRow(action: { onGo(.memo) }) {
                            RoundedRectangle(cornerRadius: 2, style: .continuous)
                                .fill(memo.tint)
                                .frame(width: 8, height: 8)
                            Text(memo.text.split(separator: "\n").first.map(String.init) ?? "空白便签")
                                .font(Type.callout)
                                .lineLimit(1)
                            Spacer(minLength: Space.xs)
                            Text(memo.updatedAt.shortDate)
                                .font(Type.caption)
                                .foregroundStyle(.tertiary)
                        }
                    }
                }
            }
        }
    }

    // MARK: 局域网

    private var deviceBody: some View {
        VStack(spacing: 0) {
            HubRow(action: nil) {
                Circle().fill(Palette.online).frame(width: 6, height: 6)
                Text(store.device.name.isEmpty ? "本机" : store.device.name)
                    .font(Type.callout).fontWeight(.medium).lineLimit(1)
                Spacer(minLength: Space.xs)
                Text(store.device.lanAddress.replacingOccurrences(of: "http://", with: ""))
                    .font(Type.mono)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            if store.otherPeers.isEmpty {
                HubEmpty(title: square ? "只看到本机" : "同一 Wi-Fi 下打开本应用",
                         detail: square ? nil : "几秒内自动出现，不用输 IP。")
                    .padding(.top, Space.s)
            } else {
                ForEach(store.otherPeers.prefix(square ? 2 : (tall ? 5 : 3))) { peer in
                    HubRow(action: { onGo(.collaborate) }) {
                        Circle().fill(Palette.online.opacity(0.65)).frame(width: 6, height: 6)
                        Text(peer.name).font(Type.callout).lineLimit(1)
                        Spacer(minLength: Space.xs)
                        Text("\(peer.ip):\(peer.port)")
                            .font(Type.mono)
                            .foregroundStyle(.tertiary)
                            .lineLimit(1)
                    }
                }
            }
        }
    }

    // MARK: 本机资源

    private var systemBody: some View {
        VStack(alignment: .leading, spacing: 9) {
            MeterBar(label: "CPU", value: monitor.cpu,
                     text: "\(Int((min(max(monitor.cpu, 0), 1)) * 100))%",
                     tint: Palette.accent, height: 4)
            MeterBar(label: "内存",
                     value: monitor.memoryTotal == 0 ? 0 : Double(monitor.memoryUsed) / Double(monitor.memoryTotal),
                     text: monitor.memoryText, tint: Palette.violet, height: 4)
            if !square || tall {
                MeterBar(label: "磁盘",
                         value: monitor.diskTotal == 0 ? 0 : Double(monitor.diskUsed) / Double(monitor.diskTotal),
                         text: monitor.diskText, tint: Palette.mint, height: 4)
            }
            Spacer(minLength: 0)
            HStack(spacing: 5) {
                Text("\(monitor.cores) 核")
                if let t = monitor.cpuTemp {
                    Text("·").foregroundStyle(Color.primary.opacity(0.18))
                    Text("\(Int(t))°C")
                }
                if tall, let la = monitor.loadAverage {
                    Text("·").foregroundStyle(Color.primary.opacity(0.18))
                    Text(String(format: "负载 %.2f", la.one))
                }
                Spacer(minLength: 0)
            }
            .font(.system(size: 10.5, design: .rounded))
            .foregroundStyle(.tertiary)
            .monospacedDigit()
        }
    }

    // MARK: 天气

    private var weatherBody: some View {
        Group {
            if let w = store.weatherNow {
                HStack(alignment: .center, spacing: Space.s) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(w.tempText)
                            .font(.system(size: square ? 38 : 30, weight: .light, design: .rounded))
                            .monospacedDigit()
                        Text(w.place)
                            .font(Type.callout)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                        let bits = [w.humidity.map { "湿度 \($0)%" },
                                    w.wind.map { String(format: "风速 %.0f km/h", $0) }].compactMap { $0 }
                        if !bits.isEmpty {
                            Text(bits.joined(separator: " · "))
                                .font(Type.caption)
                                .foregroundStyle(.tertiary)
                                .lineLimit(1)
                        }
                    }
                    Spacer(minLength: Space.s)
                    // 右侧留白太多：用一枚大号天气图标把空间「撑住」。
                    Icon.weather.body(size: square ? 34 : 26)
                        .foregroundStyle(Palette.warn.opacity(0.55))
                        .frame(width: square ? 38 : 30)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
            } else {
                HubEmpty(title: "天气还没取到", detail: "稍等几秒，或去设置里检查地区。")
            }
        }
    }

    // MARK: 快捷入口

    private var quickBody: some View {
        let entries: [(String, Icon, HubDestination)] = [("新建待办", .todo, .todo),
                                                        ("写便签", .memo, .memo),
                                                        ("传文件", .transfer, .transfer),
                                                        ("一起看", .play, .watch)]
        return VStack(spacing: 7) {
            HStack(spacing: 7) {
                quickTile(entries[0].0, entries[0].1) { onGo(entries[0].2) }
                quickTile(entries[1].0, entries[1].1) { onGo(entries[1].2) }
            }
            HStack(spacing: 7) {
                quickTile(entries[2].0, entries[2].1) { onGo(entries[2].2) }
                quickTile(entries[3].0, entries[3].1) { onGo(entries[3].2) }
            }
        }
    }

    private func quickTile(_ title: String, _ icon: Icon, run: @escaping () -> Void) -> some View {
        Button(action: run) {
            HStack(spacing: 8) {
                ZStack {
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(Palette.accent.opacity(0.12))
                    icon.body(size: 10.5).foregroundStyle(Palette.accent)
                }
                .frame(width: 22, height: 22)
                Text(title)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(.primary)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 9)
            .frame(height: 36)
            .frame(maxWidth: .infinity)
            .background(RoundedRectangle(cornerRadius: 9, style: .continuous)
                .fill(Color.primary.opacity(0.04)))
            .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous)
                .strokeBorder(Palette.cardStroke, lineWidth: 1))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    // MARK: 实时曲线

    private var monitorBody: some View {
        VStack(alignment: .leading, spacing: Space.s) {
            if tall {
                coreGrid
            }
            MiniSpark(samples: monitor.history)
                .frame(height: tall ? 90 : 46)
            HStack(spacing: Space.l) {
                miniMetric("CPU", "\(Int(monitor.cpu * 100))%")
                miniMetric("内存", "\(Int(Double(monitor.memoryUsed) / Double(max(monitor.memoryTotal, 1)) * 100))%")
                miniMetric("CPU 温度", monitor.cpuTemp.map { "\(Int($0))°" } ?? "—")
                Spacer(minLength: 0)
            }
        }
    }

    private var coreGrid: some View {
        let cores = Array(monitor.perCore.enumerated())
        return LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 3), count: 8),
                         spacing: 3) {
            ForEach(cores, id: \.offset) { _, v in
                RoundedRectangle(cornerRadius: 1.5, style: .continuous)
                    .fill(v > 0.85 ? Palette.danger : Palette.accent.opacity(0.35 + 0.65 * v))
                    .frame(height: 14)
            }
        }
    }

    private func miniMetric(_ k: String, _ v: String) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(k).font(.system(size: 9)).foregroundStyle(.tertiary)
            Text(v).font(.system(size: 12, weight: .semibold, design: .rounded)).monospacedDigit()
        }
    }

    // MARK: 一起看

    private var watchBody: some View {
        Group {
            if watch.connected {
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 5) {
                        Circle().fill(Palette.online).frame(width: 5, height: 5)
                        Text("房间 \(watch.roomCode)").font(Type.callout).lineLimit(1)
                    }
                    Text(watch.videoTitle.isEmpty ? "还没选片" : watch.videoTitle)
                        .font(Type.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(square ? 2 : 1)
                    Text(watch.users.joined(separator: "、"))
                        .font(Type.caption)
                        .foregroundStyle(.tertiary)
                        .lineLimit(1)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            } else {
                HubEmpty(title: "没有正在看的房间", detail: square ? nil : "开一个房间，把房间码发给同看的人。",
                         action: ("去开房", { onGo(.watch) }))
            }
        }
    }

    // MARK: 传文件

    private var transferBody: some View {
        VStack(alignment: .leading, spacing: Space.s) {
            Text("本机地址").font(Type.caption).foregroundStyle(.tertiary)
            Text(store.device.lanAddress.replacingOccurrences(of: "http://", with: ""))
                .font(.system(size: 13, weight: .medium, design: .monospaced))
                .foregroundStyle(.primary)
                .lineLimit(1)
            if !square {
                Text("同网设备打开这个地址即可互传，文件不过服务器。")
                    .font(Type.caption)
                    .foregroundStyle(.tertiary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    // MARK: AI

    private var aiBody: some View {
        Group {
            if store.aiProfiles.isEmpty {
                HubEmpty(title: "还没有 AI 助手", detail: "在协作 → 设备与智能里点「+」添加。",
                         action: ("去添加", { onGo(.collaborate) }))
            } else {
                VStack(spacing: 0) {
                    ForEach(store.aiProfiles.prefix(tall ? 5 : 2)) { profile in
                        HubRow(action: {
                            NotificationCenter.default.post(name: .switchTab, object: RailTab.collaborate)
                            store.openConversation(profile.convId)
                        }) {
                            AIAvatar(profile: profile, size: 20)
                            Text(profile.name).font(Type.callout).lineLimit(1)
                            Spacer(minLength: Space.xs)
                            Text(profile.ready ? "可用" : "待配置")
                                .font(Type.caption)
                                .foregroundStyle(profile.ready ? Color.secondary : Palette.warn)
                        }
                    }
                }
            }
        }
    }
}

// MARK: - 黄历（自己拉一次数据）

/// 日期 + 农历 + 宜忌。日期/黄历从协作页搬到这里后，就靠这张卡承担。
private struct AlmanacWidgetBody: View {
    let square: Bool
    @EnvironmentObject private var store: Store
    @State private var data: AlmanacData?
    @State private var failed = false

    private var dayKey: String {
        let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd"
        return f.string(from: Date())
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Space.s) {
            VStack(alignment: .leading, spacing: 1) {
                Text(TodayBadge.dateText(Date()))
                    .font(.system(size: square ? 13 : 14, weight: .semibold))
                    .lineLimit(1)
                if let d = data {
                    Text("农历 \(d.lunar)\(d.ganZhi.isEmpty ? "" : " · \(d.ganZhi)")")
                        .font(Type.caption)
                        .foregroundStyle(.tertiary)
                        .lineLimit(1)
                } else if failed {
                    Text("黄历暂时读不到").font(Type.caption).foregroundStyle(.tertiary)
                } else {
                    Text("读取农历…").font(Type.caption).foregroundStyle(.tertiary)
                }
            }

            if let d = data {
                VStack(alignment: .leading, spacing: 5) {
                    sideRow("宜", color: Palette.online, items: d.yi)
                    if !square {
                        sideRow("忌", color: Palette.danger, items: d.ji)
                    }
                }
                .padding(.top, 2)
            }
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .task { await load() }
    }

    private func sideRow(_ title: String, color: Color, items: [String]) -> some View {
        HStack(spacing: 6) {
            Text(title)
                .font(.system(size: 9.5, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: 15, height: 15)
                .background(RoundedRectangle(cornerRadius: 4, style: .continuous).fill(color.opacity(0.9)))
            Text(items.isEmpty ? "无" : items.prefix(square ? 3 : 5).joined(separator: "  "))
                .font(Type.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
            Spacer(minLength: 0)
        }
    }

    private func load() async {
        let key = "almanac-\(dayKey)"
        if let hit = DiskCache.shared.load(key, as: AlmanacData.self) { data = hit.value }
        do {
            let fresh: AlmanacData = try await store.apiCall("/api/almanac?date=\(dayKey)")
            data = fresh
            DiskCache.shared.save(key, fresh)
        } catch {
            if data == nil { failed = true }
        }
    }
}

// MARK: - 迷你曲线

/// 只画 CPU 一条线（其余信息用数字表达），高度可控，适合卡片里当「一眼看趋势」。
private struct MiniSpark: View {
    let samples: [SystemMonitor.Sample]

    var body: some View {
        GeometryReader { geo in
            let w = geo.size.width, h = geo.size.height
            let pts = samples.enumerated().map { i, s -> CGPoint in
                let x = samples.count > 1 ? w * CGFloat(i) / CGFloat(samples.count - 1) : 0
                let y = h - h * CGFloat(min(max(s.cpu, 0), 1))
                return CGPoint(x: x, y: y)
            }
            ZStack {
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .fill(Color.primary.opacity(0.035))

                if pts.count > 1 {
                    Path { p in
                        p.move(to: CGPoint(x: 0, y: h))
                        for pt in pts { p.addLine(to: pt) }
                        p.addLine(to: CGPoint(x: w, y: h))
                        p.closeSubpath()
                    }
                    .fill(LinearGradient(colors: [Palette.accent.opacity(0.22), Palette.accent.opacity(0)],
                                         startPoint: .top, endPoint: .bottom))

                    Path { p in
                        p.move(to: pts[0])
                        for pt in pts.dropFirst() { p.addLine(to: pt) }
                    }
                    .stroke(Palette.accent.opacity(0.9),
                            style: StrokeStyle(lineWidth: 1.6, lineCap: .round, lineJoin: .round))
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
        }
    }
}
