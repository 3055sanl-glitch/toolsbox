import SwiftUI
import AppKit

// MARK: - 平台

/// 关注作者所在的平台。
///
/// 四家都是「按作者聚合」：搜到（或粘链接）→ 关注 → 抓他的作品 → 瀑布流。
/// 抓取方式各自不同：
/// - **哔哩哔哩**：官方 web 接口自带 wbi 签名，搜作者与抓作品都不需要登录；
/// - **抖音**：作品接口要 `a_bogus`，交给离屏 WebView 让页面自己算（见 `DouyinWeb`）；
/// - **小红书**：列表接口要 `x-s`，同一套 WebView 方案（见 `XhsWeb`）；
/// - **酷安**：官方接口被 567 风控挡住，改为抓服务端渲染的编辑精选页（见 `CoolapkEditor`）。
enum FeedPlatform: String, Codable, CaseIterable, Identifiable {
    case bilibili, douyin, xiaohongshu, coolapk
    /// 外部导入源（JSON 规范见 docs/外部订阅源规范.md），不联网抓取，内容随导入文件。
    case external

    var id: String { rawValue }

    var label: String {
        switch self {
        case .bilibili: return "哔哩哔哩"
        case .douyin: return "抖音"
        case .xiaohongshu: return "小红书"
        case .coolapk: return "酷安"
        case .external: return "外部源"
        }
    }

    var shortLabel: String {
        switch self {
        case .bilibili: return "B站"
        case .douyin: return "抖音"
        case .xiaohongshu: return "小红书"
        case .coolapk: return "酷安"
        case .external: return "源"
        }
    }

    /// 界面里统一用强调色。品牌辨识度交给 `PlatformBrandIcon` 的真彩 logo，
    /// 其余标签、胶囊、卡片底色不再各用一套品牌色 —— 满屏彩色是最吵的那种「设计」。
    var tint: Color { Palette.accent }

    var icon: Icon {
        switch self {
        case .bilibili: return .play
        case .douyin: return .music
        case .xiaohongshu: return .photo
        case .coolapk: return .coolapk
        case .external: return .rss
        }
    }

    var fieldHint: String {
        switch self {
        case .bilibili: return "UP 主 UID 或空间链接（space.bilibili.com/2267573）"
        case .douyin: return "分享链接（v.douyin.com/…）、主页链接或 sec_uid"
        case .xiaohongshu: return "分享链接（xhslink.cn/…）或主页链接"
        case .coolapk: return "酷安不需要关注作者：编辑精选会自动出现在这里"
        case .external: return "在导入面板选择 JSON 文件或粘贴内容，规范见 docs/外部订阅源规范.md"
        }
    }

    /// 这三家登录后抓得更全；酷安没有登录入口（编辑精选是只读的）。
    var needsLogin: Bool { self != .coolapk && self != .external }

    /// 能不能按作者关注。酷安只提供编辑精选，没有作者维度。
    var followable: Bool { self != .coolapk && self != .external }

    /// 内置的酷安编辑精选源（不是用户关注的作者）。
    static let coolapkEditorUID = "editorChoice"
    static let coolapkEditorId = "coolapk-editor"

    /// 添加作者面板里的一句话说明，提前把「这家能抓到什么」讲清楚。
    var fetchNote: String {
        switch self {
        case .bilibili: return "官方接口直连；扫码登录后走空间投稿，作品更全"
        case .douyin: return "借页面自身的签名抓作品，登录后更完整"
        case .xiaohongshu: return "登录后能读笔记正文与整组图片"
        case .coolapk: return "只读编辑精选，不需要登录"
        case .external: return "内容来自导入的源文件，不联网抓取"
        }
    }

    func profileURL(uid: String) -> String {
        switch self {
        case .bilibili: return "https://space.bilibili.com/\(uid)"
        case .douyin: return "https://www.douyin.com/user/\(uid)"
        case .xiaohongshu: return "https://www.xiaohongshu.com/user/profile/\(uid)"
        case .coolapk: return "https://www.coolapk.com/u/\(uid)"
        case .external: return ""
        }
    }

    /// 从粘贴的主页链接里抠 UID，抠不到就原样当 UID 用。
    func extractId(from raw: String) -> String {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if self == .coolapk { return CoolapkEditor.uid(in: text) }
        if self == .external { return text }
        guard text.contains("://") || text.contains(".com") || text.contains("xhslink") else { return text }
        let patterns: [String]
        switch self {
        case .bilibili: patterns = ["space\\.bilibili\\.com/(\\d+)"]
        case .douyin: patterns = ["douyin\\.com/user/([A-Za-z0-9_\\-]+)"]
        case .xiaohongshu: patterns = ["xiaohongshu\\.com/user/profile/([A-Za-z0-9]+)"]
        case .coolapk: patterns = ["coolapk\\.com/u/(\\d+)"]
        case .external: patterns = []
        }
        for p in patterns {
            if let re = try? NSRegularExpression(pattern: p),
               let m = re.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
               m.numberOfRanges > 1,
               let r = Range(m.range(at: 1), in: text) {
                return String(text[r])
            }
        }
        return text
    }
}

// MARK: - 数据模型

/// 一条作品的主体是什么 —— 阅读器据此切换播放器 / 图集 / 文字。
enum FeedMedia: String, Codable {
    case video, images, text
}

/// 关注的作者（= 一个抓取源）。
struct FeedAuthor: Codable, Identifiable, Hashable {
    var id: String
    var platform: FeedPlatform
    var name: String
    var uid: String
    var avatar: String?
    var fans: Int?
    var bio: String?
    var enabled: Bool
    var createdAt: String

    var profileURL: String { platform.profileURL(uid: uid) }

    var fansText: String? {
        guard let fans else { return nil }
        if fans >= 10_000 { return String(format: "%.1f 万粉", Double(fans) / 10_000) }
        return "\(fans) 粉"
    }
}

/// 一条作品（视频 / 笔记 / 动态…），瀑布流里的一张卡、阅读器里的一个条目。
struct FeedItem: Codable, Identifiable, Hashable {
    var id: String
    var sourceId: String
    var platform: FeedPlatform
    var author: String
    var title: String
    var link: String
    var cover: String?
    var summary: String
    var publishedAt: String
    /// 主体类型：视频 / 图集 / 纯文字。
    var media: FeedMedia = .text
    /// 视频直链（抓得到就存下来，阅读器直接播；抓不到就看 `link`）。
    var mediaURL: String?
    /// 图集里的图片地址。
    var gallery: [String] = []
    /// 实况照片对应的短视频，与 `gallery` 一一对应（空串 = 这张是普通图片）。
    /// 抖音图集里每张图可能带一段两三秒的动态片段，阅读器里按一下就动起来。
    var live: [String] = []
    /// 点赞数（平台给的是字符串，原样保留「1.2万」这种写法）。
    var likes: String?
    /// 视频时长（`07:18` 这种写法），抓得到才填，卡片右下角显示。
    var duration: String?
    /// 播放量（已折成「12.3万」）。有就优先于点赞显示在卡片左下。
    var views: String?
    /// 作者头像（酷安列表页能拿到；其它平台留空，用首字占位）。
    var authorAvatar: String?
    /// 发布设备（酷安帖子会带「小米14」这类机型，阅读器头部照原站显示）。
    var device: String?

    var kindText: String {
        switch media {
        case .video: return "视频"
        case .images:
            let liveCount = live.filter { !$0.isEmpty }.count
            if liveCount > 0 { return "实况 · \(gallery.count) 图" }
            return gallery.count > 1 ? "\(gallery.count) 图" : "图片"
        case .text: return "动态"
        }
    }
}

// MARK: - 图片地址规整

/// 订阅里的图片 / 头像地址统一走这里。
///
/// 两个坑都是真实踩过的：
/// 1. **明文 http**：B 站 `card.face` 与旧数据里是 `http://i1.hdslb.com/…`，ATS 直接拦掉，
///    表现就是「B 站头像永远不显示」。
/// 2. **非法字符**：小红书头像带 `|`（`…?imageView2/2/w/360/format/jpg|imageMogr2/strip`），
///    macOS 14 的 `URL(string:)` 对未转义的 `|` 返回 nil —— 头像地址有值却加载不出来。
enum FeedURL {
    static func normalized(_ raw: String?) -> String? {
        guard var s = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !s.isEmpty else { return nil }
        if s.hasPrefix("//") { s = "https:" + s }
        if s.hasPrefix("http://") { s = "https://" + s.dropFirst("http://".count) }
        if URL(string: s) == nil,
           let escaped = s.addingPercentEncoding(withAllowedCharacters: .urlFragmentAllowed) {
            s = escaped
        }
        return URL(string: s) == nil ? nil : s
    }

    static func url(_ raw: String?) -> URL? {
        normalized(raw).flatMap { URL(string: $0) }
    }
}

/// 时长文本修复。
///
/// 0.6.22 及以前抖音的 `video.duration` 是**毫秒**，却被当秒格式化：
/// 30 秒的片子存成了 `500:00`。抓取端已改为先折秒，这里兜住老缓存：
/// 分钟数 ≥ 100 一定是毫秒误存（真正的 100 分钟视频也是 `100:00`，无法区分，
/// 但那种长视频在抖音作品里极少，宁可修正常的短片）。
enum FeedDuration {
    /// 只修抖音：B 站/酷安的时长本来就可能是「100:00」这种真长视频，
    /// 抖音作品最长 30 分钟，出现三位数分钟必然是毫秒误存。
    static func repaired(_ text: String?, platform: FeedPlatform) -> String? {
        guard platform == .douyin else { return text }
        guard let text, !text.isEmpty else { return nil }
        let parts = text.split(separator: ":")
        guard parts.count == 2, let m = Int(parts[0]), let s = Int(parts[1]) else { return text }
        guard m >= 100 else { return text }
        let ms = m * 60 + s          // 当时按「秒→分:秒」格式化，倒推回去正是原始毫秒
        let sec = ms / 1000
        guard sec > 0, sec < 36_000 else { return nil }
        return String(format: "%02d:%02d", sec / 60, sec % 60)
    }

    /// 统一把各家五花八门的时长写法收敛成 `mm:ss` / `h:mm:ss`。
    ///
    /// B 站接口的 `length` 是**原样字符串**，实测真出现过 `63:7`（秒不补零、
    /// 分钟还超过 60）——直接显示就是「63:7」这种既不是分秒也不是时长的东西。
    /// 还有纯秒数（`"125"`）、`"1:3:7"`（时:分:秒都不补零）两种变体。
    /// 这里一律换成分解后的秒再格式化：分钟进位、秒补零，卡片角标宽度也可控。
    static func display(_ text: String?, platform: FeedPlatform) -> String? {
        guard let raw = text?.trimmingCharacters(in: .whitespaces), !raw.isEmpty else { return nil }
        // 抖音老缓存的毫秒误存先修掉，再走统一格式化（`repaired` 对别家是恒等）。
        let fixed = repaired(raw, platform: platform) ?? raw
        let parts = fixed.split(separator: ":", omittingEmptySubsequences: false)
        guard (1...3).contains(parts.count) else { return fixed }
        var numbers: [Int] = []
        for p in parts {
            guard let n = Int(p), n >= 0 else { return fixed }   // 认不出来就原样显示，别吞掉
            numbers.append(n)
        }
        var total = 0
        switch numbers.count {
        case 1: total = numbers[0]
        case 2: total = numbers[0] * 60 + numbers[1]
        default: total = numbers[0] * 3600 + numbers[1] * 60 + numbers[2]
        }
        // 0 秒或超过 100 小时都当无效（卡片角标不显示，比显示一串假数字好）。
        guard total > 0, total < 100 * 3600 else { return nil }
        let h = total / 3600, m = (total % 3600) / 60, s = total % 60
        if h > 0 { return String(format: "%d:%02d:%02d", h, m, s) }
        return String(format: "%02d:%02d", m, s)
    }
}


// MARK: - 外部导入源规范（v1）

/// 外部订阅源：一个 JSON 文件（或粘贴文本）描述的一组内容。
/// 完整规范见 `docs/外部订阅源规范.md`。设计原则：
/// - 字段尽量少、全部可省（除 `name` / `items[].id`），能描述视频 / 图集 / 文字三种主体；
/// - 解码宽容：`kind` / `version` 校验失败只警告不拒绝，`summary` 与 `text` 互为别名，
///   `publishedAt` 兼容 ISO8601 与 `2026-11-29 18:00:00` 两种写法。
struct ExternalSourceSpec: Codable {
    var kind: String?
    var version: Int?
    var name: String
    var homepage: String?
    var items: [Item] = []

    struct Item: Codable {
        var id: String
        var title: String?
        var author: String?
        var link: String?
        var cover: String?
        var summary: String?
        /// `summary` 的别名（RSS / 各类导出常用 description / text）。
        var text: String?
        var description_: String?
        var images: [String]?
        var video: String?
        var publishedAt: String?
        /// 下划线键的宽容字段（`published_at`）。
        var published_at: String?
        var likes: String?
        var views: String?
        var duration: String?

        var bodyText: String {
            let a = [summary, text, description_].compactMap { $0 }.first ?? ""
            return a.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        var dateText: String { publishedAt ?? published_at ?? "" }
    }

    enum SpecError: LocalizedError {
        case empty
        case noName
        case badJSON(String)

        var errorDescription: String? {
            switch self {
            case .empty: return "内容为空：选一个 JSON 文件或粘贴源内容"
            case .noName: return "缺少 `name` 字段：每个源都要有个显示名"
            case .badJSON(let why): return "JSON 解析失败：\(why)"
            }
        }
    }

    /// 宽松解码：容忍 BOM / 代码块包裹（```json … ```）与尾随空白。
    static func decode(_ raw: String) throws -> ExternalSourceSpec {
        var text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { throw SpecError.empty }
        // 去掉 Markdown 代码块包裹
        if text.hasPrefix("```") {
            text = text
                .replacingOccurrences(of: "```json", with: "")
                .replacingOccurrences(of: "```", with: "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
        }
        guard let data = text.data(using: .utf8) else { throw SpecError.badJSON("不是 UTF-8 文本") }
        do {
            let spec = try JSONDecoder().decode(ExternalSourceSpec.self, from: data)
            guard !spec.name.trimmingCharacters(in: .whitespaces).isEmpty else { throw SpecError.noName }
            return spec
        } catch {
            throw SpecError.badJSON(error.localizedDescription)
        }
    }

    /// 源标识：名字的稳定 slug（同一名字重复导入 = 替换，不是叠加）。
    var sourceUID: String {
        let base = name.trimmingCharacters(in: .whitespaces)
        let sum = base.unicodeScalars.reduce(0) { $0 &+ Int($1.value) }
        return "ext-" + String(format: "%08x", sum & 0xFFFF_FFFF)
    }

    /// 规范条目 → 订阅作品（平台固定 .external，阅读器按 media / gallery / link 通用路由）。
    func feedItems(sourceId: String) -> [FeedItem] {
        items.map { raw in
            let video = raw.video?.trimmingCharacters(in: .whitespaces)
            let imgs = (raw.images ?? []).filter { !$0.isEmpty }
            let media: FeedMedia = (video?.isEmpty == false) ? .video : (imgs.isEmpty ? .text : .images)
            return FeedItem(id: sourceId + "-" + raw.id,
                            sourceId: sourceId,
                            platform: .external,
                            author: raw.author ?? name,
                            title: raw.title ?? "",
                            link: raw.link ?? "",
                            cover: raw.cover,
                            summary: raw.bodyText,
                            publishedAt: raw.dateText ?? "",
                            media: media,
                            mediaURL: video?.isEmpty == false ? video : nil,
                            gallery: imgs,
                            likes: raw.likes,
                            duration: raw.duration,
                            views: raw.views)
        }
    }
}

/// 搜出来的「候选作者」（B 站搜索接口的产物，关注前先落在这一层）。
struct AuthorCandidate: Identifiable, Hashable {
    var id: String { "\(platform.rawValue)-\(uid)" }
    let platform: FeedPlatform
    let uid: String
    let name: String
    let avatar: String?
    let fans: Int?
    let bio: String?
}

struct FeedState: Codable {
    var ok: Bool
    var message: String
    var updatedAt: String
    var count: Int
}

// MARK: - 关注仓库

@MainActor
final class FeedsStore: ObservableObject {
    static let shared = FeedsStore()

    @Published private(set) var authors: [FeedAuthor] = []
    /// 作品全集。写入即重建索引（按 id + 按来源计数），
    /// 列表里几百行反复 `filter` 会变成 O(n·m)，这里换成 O(1) 查表。
    @Published private(set) var items: [FeedItem] = [] {
        didSet { reindex() }
    }
    @Published private(set) var states: [String: FeedState] = [:]
    @Published var selectedAuthorId: String?      // nil = 全部
    /// 平台筛选（右栏频道胶囊）。与作者筛选并存：先按平台，再按作者。
    @Published var platformFilter: FeedPlatform?
    @Published private(set) var refreshing = false
    @Published private(set) var lastRefresh: Date?

    /// 缓存快照：条数 / 封面数 / 体积 / 新鲜度，给「缓存状态」那一行用。
    @Published private(set) var cacheStats = FeedCache.Stats()
    /// 读缓存失败时的原始原因，界面上会显示成一句人话。
    @Published private(set) var cacheError = ""

    /// 上次「看过」之后新增的条数（内容页角标）。
    /// 用 id 集合而不是时间戳：各平台时间格式不统一，字符串比较会误判。
    @Published private(set) var newCount = 0

    /// 按链接关注时的转圈与报错（抖音/小红书要先解析短链再抓一次主页）。
    @Published private(set) var adding = false
    @Published private(set) var addError = ""

    private let defaults = UserDefaults.standard
    private static let authorsKey = "reader.authors"
    private static let legacyCacheKey = "reader-items-v2"
    /// 导入源的原始 JSON（author.id → 原文）。作品清单属于缓存、可被清理，
    /// 但导入源的内容必须能随时重建 —— 所以原文单独持久化。
    private static let externalSpecsKey = "reader.externalSpecs"
    /// 导入源原文（与上面同结构，运行时副本）。
    private var externalSpecs: [String: String] = [:]

    /// 索引：id → 条目、来源 id → 条数。`items` 每次变化后重建。
    private var indexById: [String: FeedItem] = [:]
    private var countBySource: [String: Int] = [:]
    private var platformCounts: [FeedPlatform: Int] = [:]

    private func reindex() {
        var byId = [String: FeedItem](minimumCapacity: items.count)
        var bySource = [String: Int](minimumCapacity: authors.count)
        var byPlatform = [FeedPlatform: Int](minimumCapacity: 5)
        for it in items {
            byId[it.id] = it
            bySource[it.sourceId, default: 0] += 1
            byPlatform[it.platform, default: 0] += 1
        }
        indexById = byId
        countBySource = bySource
        platformCounts = byPlatform
    }

    /// O(1) 取一条作品（下载 / 深链按 id 找条目时用）。
    func item(_ id: String) -> FeedItem? { indexById[id] }

    private init() {
        if let data = defaults.data(forKey: Self.externalSpecsKey),
           let saved = try? JSONDecoder().decode([String: String].self, from: data) {
            externalSpecs = saved
        }
        if let data = defaults.data(forKey: Self.authorsKey),
           let saved = try? JSONDecoder().decode([FeedAuthor].self, from: data) {
            // 老数据里头像可能是明文 http / 带 `|` 的地址，读进来先规整一遍。
            authors = saved.map { a in
                var copy = a
                copy.avatar = FeedURL.normalized(a.avatar)
                return copy
            }
        }
        loadCache()
        rebuildExternalItemsIfNeeded()
        migrateLegacySources()
        ensureCoolapkEditor()
        pruneOrphanItems()
        refreshCacheStats()
        // 历史封面是未压缩 TIFF（一张 1.6–5 MB），后台分小批转 JPEG；
        // 不清空、不阻塞首帧，几轮之后自然瘦下来。
        Task.detached(priority: .background) {
            FeedCache.shared.compactLegacyCovers()
        }
    }

    // MARK: 缓存

    private func loadCache() {
        if let hit = FeedCache.shared.loadItems() {
            // 读盘也过一遍稳定排序：老缓存里的顺序曾经是字典序，重启后与刷新后不一致。
            items = FeedCache.normalized(hit.items).sorted(by: Self.order)
            lastRefresh = hit.savedAt
        } else if FeedCache.shared.lastLoadCorrupted {
            cacheError = "本地缓存文件损坏，已忽略；刷新一次会重建"
        } else if let legacy = DiskCache.shared.load(Self.legacyCacheKey, as: [FeedItem].self) {
            // v0.6.2 及以前把作品放在通用 DiskCache 里，搬到订阅自己的目录后删掉旧文件。
            items = FeedCache.normalized(legacy.value).sorted(by: Self.order)
            lastRefresh = legacy.savedAt
            FeedCache.shared.saveItems(legacy.value, at: legacy.savedAt)
            DiskCache.shared.remove(Self.legacyCacheKey)
        }
        recomputeNewCount()
    }

    func refreshCacheStats() {
        cacheStats = FeedCache.shared.stats(itemCount: items.count, savedAt: lastRefresh)
    }

    /// 清掉订阅缓存（作品 + 封面）。作者与登录态不动；
    /// 导入源的内容不丢 —— 用持久化的源原文重建。
    func clearCache() {
        FeedCache.shared.clear()
        items = []
        states = [:]
        lastRefresh = nil
        cacheError = ""
        rebuildExternalItemsIfNeeded()
        refreshCacheStats()
    }

    /// 导入源的作品随缓存走：缓存被清（或损坏）后从源原文重建，内容不丢。
    private func rebuildExternalItemsIfNeeded() {
        let missing = authors.filter { $0.platform == .external && externalSpecs[$0.id] != nil }
            .filter { id in !items.contains { $0.sourceId == id.id } }
        guard !missing.isEmpty else { return }
        for author in missing {
            guard let raw = externalSpecs[author.id],
                  let spec = try? ExternalSourceSpec.decode(raw) else { continue }
            items.append(contentsOf: spec.feedItems(sourceId: author.id))
            states[author.id] = FeedState(ok: true,
                                          message: "来自导入源",
                                          updatedAt: ISO8601DateFormatter().string(from: Date()),
                                          count: spec.items.count)
        }
        lastRefresh = lastRefresh ?? Date()
        FeedCache.shared.saveItems(items, at: lastRefresh ?? Date())
    }

    private func persistExternalSpecs() {
        if let data = try? JSONEncoder().encode(externalSpecs) {
            defaults.set(data, forKey: Self.externalSpecsKey)
        }
    }

    /// 缓存过期了但还没重新抓 —— 界面提示「先看缓存 / 立即刷新」。
    /// 一条都没有（刚清缓存 / 首次启动）也算需要抓：否则打开就是一片空白，
    /// 「新鲜度」是 `.none`，以前这里返回 false，用户得自己点一下刷新。
    var cacheNeedsRefresh: Bool {
        if items.isEmpty, !authors.isEmpty { return true }
        return cacheStats.freshness == .stale || cacheStats.freshness == .expired
    }

    // MARK: 平台维度

    func count(for platform: FeedPlatform) -> Int {
        platformCounts[platform] ?? 0
    }

    func authorCount(for platform: FeedPlatform) -> Int {
        authors.filter { $0.platform == platform }.count
    }

    /// 该平台是否有作者需要抓但抓不动（登录缺失 / 风控）。
    func platformState(for platform: FeedPlatform) -> FeedState? {
        let ids = authors.filter { $0.platform == platform }.map(\.id)
        let failed = ids.compactMap { states[$0] }.filter { !$0.ok }
        guard !failed.isEmpty, failed.count == ids.count, !ids.isEmpty else { return nil }
        return failed.first
    }

    /// 作者被删掉后，作品缓存里会留下不再属于任何人的「孤儿条目」。
    /// 启动时清一次，避免左栏显示 N 位作者、右栏却翻出已取消关注的内容。
    private func pruneOrphanItems() {
        guard !items.isEmpty else { return }
        // 作者列表为空时一律不动手：这只会是「作者没读出来」（UserDefaults 域不同、
        // 解码失败、首次冷启动），而不是「用户把作者都取关了」——真取关走 `unfollow`，
        // 那条路自己会删条目。曾经因为裸跑二进制（域不同）在这里把整份缓存清空过，
        // 代价太大：宁可留下几条孤儿，也不能把用户的本地作品误删。
        guard !authors.isEmpty else { return }
        let alive = Set(authors.map(\.id))
        guard items.contains(where: { !alive.contains($0.sourceId) }) else { return }
        items.removeAll { !alive.contains($0.sourceId) }
        FeedCache.shared.saveItems(items, at: lastRefresh ?? Date())
    }

    /// 老版本存的是 RSS 源与 RSSHub 地址，新版四家都直连：
    /// 把旧偏好清掉，避免设置里翻出已经不起作用的开关。
    private func migrateLegacySources() {
        for key in ["feeds.sources", "feeds-items-v1", "reader-items-v1", "reader.rsshub"] {
            if defaults.object(forKey: key) != nil { defaults.removeObject(forKey: key) }
        }
    }

    /// 酷安改成「编辑精选」后不再有作者维度：这里塞一个内置源，用户不用做任何操作就能看到内容。
    /// 用户主动取消关注过就记住，不再每次启动都塞回去。
    private func ensureCoolapkEditor() {
        // 旧版本可以关注酷安作者，现在接口被 567 挡死、也没有作者维度：
        // 把这些抓不到的作者清掉（连同他们的缓存条目），换成内置的编辑精选。
        let legacy = authors.filter { $0.platform == .coolapk && $0.id != FeedPlatform.coolapkEditorId }
        if !legacy.isEmpty {
            let ids = Set(legacy.map(\.id))
            authors.removeAll { ids.contains($0.id) }
            items.removeAll { ids.contains($0.sourceId) }
            for id in ids { states[id] = nil }
            defaults.removeObject(forKey: "coolapk.editor.dismissed")
            persist()
        }

        guard !defaults.bool(forKey: "coolapk.editor.dismissed") else { return }
        guard !authors.contains(where: { $0.id == FeedPlatform.coolapkEditorId }) else { return }
        authors.append(FeedAuthor(id: FeedPlatform.coolapkEditorId,
                                  platform: .coolapk,
                                  name: "酷安编辑精选",
                                  uid: FeedPlatform.coolapkEditorUID,
                                  avatar: nil,
                                  fans: nil,
                                  bio: "coolapk.com/editorChoice",
                                  enabled: true,
                                  createdAt: ISO8601DateFormatter().string(from: Date())))
        persist()
    }

    // MARK: 查询

    var filteredItems: [FeedItem] {
        var list = items
        if let p = platformFilter { list = list.filter { $0.platform == p } }
        // 禁用的**无登录源**（酷安编辑精选 / 导入源）连作品带入口一起从订阅里消失；
        // 需要登录的源保持「暂停抓取」语义：列表还在、内容保留、只是不再刷新。
        let hidden = Set(authors.filter { !$0.enabled && !$0.platform.needsLogin }.map(\.id))
        if !hidden.isEmpty { list = list.filter { !hidden.contains($0.sourceId) } }
        if let id = selectedAuthorId { list = list.filter { $0.sourceId == id } }
        return list
    }

    /// 侧栏可见的源：无登录源被禁用时不显示整行（启用开关是它唯一的「移除」方式）。
    var visibleAuthors: [FeedAuthor] {
        authors.filter { $0.enabled || $0.platform.needsLogin }
    }

    func author(_ id: String) -> FeedAuthor? { authors.first { $0.id == id } }

    func count(for id: String) -> Int { countBySource[id] ?? 0 }

    func state(for id: String) -> FeedState? { states[id] }

    // MARK: 关注 / 取关

    @discardableResult
    private func insert(_ platform: FeedPlatform, uid: String, name: String,
                        avatar: String?, fans: Int?, bio: String?) -> FeedAuthor {
        if let existing = authors.first(where: { $0.platform == platform && $0.uid == uid }) {
            return existing
        }
        let author = FeedAuthor(id: UUID().uuidString,
                                platform: platform,
                                name: name,
                                uid: uid,
                                avatar: FeedURL.normalized(avatar),
                                fans: fans,
                                bio: bio,
                                enabled: true,
                                createdAt: ISO8601DateFormatter().string(from: Date()))
        authors.append(author)
        persist()
        Task { await refresh(ids: [author.id]) }
        return author
    }

    func unfollow(_ id: String) {
        if id == FeedPlatform.coolapkEditorId {
            defaults.set(true, forKey: "coolapk.editor.dismissed")
        }
        authors.removeAll { $0.id == id }
        items.removeAll { $0.sourceId == id }
        states[id] = nil
        if selectedAuthorId == id { selectedAuthorId = nil }
        persist()
        FeedCache.shared.saveItems(items, at: lastRefresh ?? Date())
        refreshCacheStats()
    }

    // MARK: 外部导入源

    /// 导入/替换一个外部源（JSON 规范见 docs/外部订阅源规范.md）。
    /// 同名源重复导入 = 整组替换条目，不会叠加；导入成功返回（作者, 条数）。
    @discardableResult
    func importExternalSource(json: String) throws -> (author: FeedAuthor, count: Int) {
        let spec = try ExternalSourceSpec.decode(json)
        let uid = spec.sourceUID

        let author: FeedAuthor
        if let existing = authors.first(where: { $0.platform == .external && $0.uid == uid }) {
            author = existing
        } else {
            author = FeedAuthor(id: UUID().uuidString,
                                platform: .external,
                                name: spec.name.trimmingCharacters(in: .whitespaces),
                                uid: uid,
                                avatar: nil,
                                fans: nil,
                                bio: spec.homepage ?? "外部导入源",
                                enabled: true,
                                createdAt: ISO8601DateFormatter().string(from: Date()))
            authors.append(author)
        }

        // 整组替换：先删旧条目再放新的。
        items.removeAll { $0.sourceId == author.id }
        let fresh = spec.feedItems(sourceId: author.id)
        items.append(contentsOf: fresh)

        states[author.id] = FeedState(ok: true,
                                      message: "导入 \(fresh.count) 条",
                                      updatedAt: ISO8601DateFormatter().string(from: Date()),
                                      count: fresh.count)
        // 原文持久化：清缓存后内容可重建；同名源替换时这里也会覆盖。
        externalSpecs[author.id] = json
        persistExternalSpecs()
        persist()
        FeedCache.shared.saveItems(items, at: lastRefresh ?? Date())
        refreshCacheStats()
        return (author, fresh.count)
    }

    /// 移除一个导入源（连同它的全部条目与持久化的源原文）。
    func removeExternalSource(_ id: String) {
        externalSpecs[id] = nil
        persistExternalSpecs()
        unfollow(id)
    }

    /// 外部源作者（订阅页「外部源」分区用）。
    var externalAuthors: [FeedAuthor] { authors.filter { $0.platform == .external } }

    func toggle(_ id: String) {
        guard let author = authors.first(where: { $0.id == id }) else { return }
        setEnabled(id, !author.enabled)
    }

    /// 明确设置启用状态（设置页开关用，避免「取反」语义在异步刷新时误翻转）。
    func setEnabled(_ id: String, _ enabled: Bool) {
        guard let idx = authors.firstIndex(where: { $0.id == id }) else { return }
        guard authors[idx].enabled != enabled else { return }
        authors[idx].enabled = enabled
        // 重新启用时把这位作者的作品补抓一次：停用期间缓存的条目可能已经过期。
        if enabled, authors[idx].platform != .external {
            Task { await refresh(ids: [id]) }
        }
        persist()
    }

    /// 内置源是否被用户移除过（酷安编辑精选）。设置页据此显示「恢复」。
    var builtinCoolapkDismissed: Bool {
        defaults.bool(forKey: "coolapk.editor.dismissed")
    }

    /// 「源设置」里列出的全部源：包含被停用的（侧栏会把停用的无登录源整体隐藏，
    /// 若设置页也按 `visibleAuthors` 过滤，停用后就再也点不到启用了）。
    var configurableAuthors: [FeedAuthor] { authors }

    /// 恢复内置源（酷安编辑精选）：清掉「已移除」记忆并重新塞回作者列表。
    func restoreBuiltinSources() {
        defaults.removeObject(forKey: "coolapk.editor.dismissed")
        ensureCoolapkEditor()
        refreshCacheStats()
        Task { await refresh(ids: [FeedPlatform.coolapkEditorId]) }
    }

    /// 按链接 / UID 关注。四家都要先解析出稳定 UID，顺便把昵称、头像、粉丝带回来，
    /// 作者列表不会显示成一串乱码 ID。
    @discardableResult
    func followResolved(platform: FeedPlatform, rawInput: String, name: String) async -> FeedAuthor? {
        let raw = rawInput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !raw.isEmpty else { return nil }
        addError = ""
        adding = true
        defer { adding = false }

        guard platform.followable else {
            addError = platform == .external
                ? "外部源走「导入源」面板，不用按链接关注"
                : "酷安现在只提供编辑精选，不需要关注作者"
            return nil
        }

        var uid = platform.extractId(from: raw)
        var display = name.trimmingCharacters(in: .whitespacesAndNewlines)
        var avatar: String?
        var fans: Int?
        var bio: String?

        switch platform {
        case .douyin:
            guard let sec = await DouyinWeb.shared.resolveSecUID(from: raw) else {
                addError = DouyinWeb.Failure.badLink.message
                return nil
            }
            uid = sec
            if let snap = try? await DouyinWeb.shared.snapshot(secUID: sec) {
                if display.isEmpty { display = snap.name }
                avatar = snap.avatar
                fans = snap.fans
                bio = snap.bio
            }

        case .xiaohongshu:
            guard let profile = await XhsWeb.shared.resolveProfileURL(from: raw) else {
                addError = XhsWeb.Failure.badLink.message
                return nil
            }
            guard let snap = try? await XhsWeb.shared.snapshot(profileURL: profile) else {
                addError = XhsWeb.Failure.timeout.message
                return nil
            }
            if !snap.uid.isEmpty { uid = snap.uid }
            if display.isEmpty { display = snap.name }
            avatar = snap.avatar
            bio = snap.bio
            // 小红书给的是「1千+」这种中文计数，换算不出精确值就不写，免得显示 0 粉。
            fans = Self.numericFans(snap.fans)

        case .coolapk:
            addError = "酷安现在只提供编辑精选，不需要关注作者"
            return nil

        case .external:
            addError = "外部源走「导入源」面板，不用按链接关注"
            return nil

        case .bilibili:
            if let card = await BilibiliAPI.card(uid: uid) {
                if display.isEmpty { display = card.name }
                avatar = card.avatar
                fans = card.fans
            }
        }

        guard !uid.isEmpty else {
            addError = "没解析出作者 ID，请检查链接"
            return nil
        }
        return insert(platform,
                      uid: uid,
                      name: display.isEmpty ? "\(platform.shortLabel) · \(String(uid.prefix(8)))" : display,
                      avatar: avatar, fans: fans, bio: bio)
    }

    /// 「1千+」「2.3万」这类中文计数尽量折成整数，折不出就返回 nil（不显示粉丝数）。
    nonisolated static func numericFans(_ text: String?) -> Int? {
        guard let text, !text.isEmpty else { return nil }
        let t = text.replacingOccurrences(of: "粉丝", with: "")
        if let plain = Int(t) { return plain }
        if t.contains("万"), let v = Double(t.replacingOccurrences(of: "万", with: "")
            .replacingOccurrences(of: "+", with: "")) {
            return Int(v * 10_000)
        }
        if t.contains("千"), let v = Double(t.replacingOccurrences(of: "千", with: "")
            .replacingOccurrences(of: "+", with: "")) {
            return Int(v * 1_000)
        }
        return nil
    }

    // MARK: 批量导入关注作者（JSON）
    //
    // 格式与解析规则见 docs/订阅源规范.md 第 12 节。要点：
    // - 数组条目：{"platform":"bilibili","link":"https://space.bilibili.com/2267573","name":"可选"}
    // - 字段宽容：platform/平台、link/url/homepage/主页/链接、name/昵称/名称/备注；
    // - 纯字符串条目按链接域名猜平台；platform 缺省时也从域名猜；
    // - 酷安（只读编辑精选）与外部源（走导入源面板）的条目会被跳过并说明原因；
    // - 与已关注/本批内重复的条目自动去重（insert 按 platform+uid 去重兜底）。

    struct BatchAuthorsParseResult {
        var entries: [BatchAuthorEntry] = []
        var problems: [String] = []
    }

    /// 一条批量导入条目：平台 + 主页链接（或分享链接/UID）+ 可选显示名。
    struct BatchAuthorEntry {
        var platform: FeedPlatform
        var link: String
        var name: String
    }

    /// 从链接域名猜平台（platform 字段缺省或纯字符串条目时用）。
    static func guessPlatform(from link: String) -> FeedPlatform? {
        let l = link.lowercased()
        if l.contains("bilibili.com") || l.contains("b23.tv") { return .bilibili }
        if l.contains("douyin.com") || l.contains("iesdouyin") || l.contains("v.douyin") { return .douyin }
        if l.contains("xiaohongshu.com") || l.contains("xhslink") { return .xiaohongshu }
        if l.contains("coolapk.com") { return .coolapk }
        return nil
    }

    /// 解析批量导入 JSON。宽容：BOM / ```json 代码块包裹 / 数组或 {"authors": [...]} 包裹 /
    /// 字段别名 / 纯字符串条目。解析不了的条目进 problems，不整体拒绝。
    static func parseBatchAuthors(_ raw: String) -> BatchAuthorsParseResult {
        var result = BatchAuthorsParseResult()
        var text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else {
            result.problems.append("内容为空：选一个 JSON 文件或粘贴内容")
            return result
        }
        if text.hasPrefix("```") {
            text = text
                .replacingOccurrences(of: "```json", with: "")
                .replacingOccurrences(of: "```", with: "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
        }
        guard let data = text.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data) else {
            result.problems.append("JSON 解析失败：请检查格式（要求数组或 {\"authors\": [...]}）")
            return result
        }

        // 顶层：数组 / {"authors"|"list"|"items": [...]} / 单对象
        var rawEntries: [Any] = []
        if let arr = obj as? [Any] {
            rawEntries = arr
        } else if let dict = obj as? [String: Any] {
            let wrapKeys = ["authors", "list", "items", "authors"]
            if let arr = wrapKeys.compactMap({ dict[$0] as? [Any] }).first {
                rawEntries = arr
            } else {
                rawEntries = [dict]
            }
        }
        guard !rawEntries.isEmpty else {
            result.problems.append("没有可导入的条目")
            return result
        }

        func field(_ dict: [String: Any], _ keys: [String]) -> String? {
            for k in keys {
                if let v = dict[k] as? String, !v.trimmingCharacters(in: .whitespaces).isEmpty {
                    return v.trimmingCharacters(in: .whitespaces)
                }
            }
            return nil
        }

        for (idx, e) in rawEntries.enumerated() {
            let no = idx + 1
            if let link = e as? String {
                // 纯字符串条目：按域名猜平台，name 缺省。
                guard let p = guessPlatform(from: link) else {
                    result.problems.append("条目 \(no)：认不出平台（\(link.prefix(40))…）")
                    continue
                }
                if p.followable {
                    result.entries.append(BatchAuthorEntry(platform: p, link: link, name: ""))
                } else {
                    result.problems.append("条目 \(no)：\(p.label)\(p.followable ? "" : "不需要按作者关注（\(p == .coolapk ? "编辑精选自动出现" : "走导入源面板")）")")
                }
                continue
            }
            guard let dict = e as? [String: Any] else {
                result.problems.append("条目 \(no)：格式不对（要对象或链接字符串）")
                continue
            }
            guard let link = field(dict, ["link", "url", "homepage", "home", "主页", "链接"]) else {
                result.problems.append("条目 \(no)：缺 link/url（作者主页链接或 UID）")
                continue
            }
            let name = field(dict, ["name", "昵称", "名称", "备注", "title"]) ?? ""
            let platformRaw = field(dict, ["platform", "平台"])
            let platform: FeedPlatform
            if let pr = platformRaw {
                let t = pr.lowercased()
                switch t {
                case "bilibili", "bili", "b站", "哔哩哔哩": platform = .bilibili
                case "douyin", "抖音", "tiktok": platform = .douyin
                case "xiaohongshu", "xhs", "小红书", "redbook": platform = .xiaohongshu
                case "coolapk", "酷安": platform = .coolapk
                case "external", "外部源": platform = .external
                default:
                    // platform 字段对不上就从链接猜，猜不出再跳过
                    guard let g = guessPlatform(from: link) else {
                        result.problems.append("条目 \(no)：platform 「\(pr)」认不出（支持 bilibili/douyin/xiaohongshu/coolapk）")
                        continue
                    }
                    platform = g
                }
            } else if let g = guessPlatform(from: link) {
                platform = g
            } else {
                result.problems.append("条目 \(no)：缺 platform 且认不出链接域名（\(link.prefix(40))…）")
                continue
            }
            guard platform.followable else {
                result.problems.append("条目 \(no)：\(platform.label)\(platform == .coolapk ? "不需要关注作者（编辑精选自动出现）" : "请走「导入订阅源」面板")")
                continue
            }
            result.entries.append(BatchAuthorEntry(platform: platform, link: link, name: name))
        }
        // 本批内去重（同平台 + 抠得出的 UID）
        var seen = Set<String>()
        result.entries = result.entries.filter { e in
            let uid = e.platform.extractId(from: e.link)
            let key = "\(e.platform.rawValue):\(uid)"
            if seen.contains(key) { return false }
            seen.insert(key)
            return true
        }
        return result
    }

    /// 逐条执行批量导入。返回 (新增数, 已关注跳过数, 失败明细)。
    /// 每条都走 followResolved 的完整链路（解析 UID + 抓昵称头像），失败继续下一条。
    @MainActor
    func importBatchAuthors(_ entries: [BatchAuthorEntry],
                            progress: @MainActor (Int, Int) -> Void = { _, _ in },
                            shouldStop: @MainActor () -> Bool = { false }) async
        -> (added: Int, duplicated: Int, failures: [String]) {
        var added = 0
        var duplicated = 0
        var failures: [String] = []

        for (idx, entry) in entries.enumerated() {
            if shouldStop() { break }
            progress(idx, entries.count)
            let before = authors
            let known = Set(before.map { "\($0.platform.rawValue):\($0.uid)" })
            addError = ""
            let author = await followResolved(platform: entry.platform,
                                              rawInput: entry.link,
                                              name: entry.name)
            if let author {
                let uid = author.uid
                if known.contains("\(author.platform.rawValue):\(uid)") || before.contains(where: { $0.id == author.id }) {
                    duplicated += 1
                } else {
                    added += 1
                }
            } else {
                let why = addError.isEmpty ? "解析失败" : addError
                failures.append("\(entry.platform.shortLabel) \(String(entry.link.suffix(40)))：\(why)")
            }
        }
        progress(entries.count, entries.count)
        return (added, duplicated, failures)
    }

    // MARK: 未读

    static let seenKey = "reader.seenIds"

    private func seenIds() -> Set<String> {
        Set(UserDefaults.standard.stringArray(forKey: Self.seenKey) ?? [])
    }

    /// 重算「新内容」条数。缓存载入、抓取完成、标记已读之后都要调。
    func recomputeNewCount() {
        let seen = seenIds()
        newCount = seen.isEmpty ? 0 : items.filter { !seen.contains($0.id) }.count
    }

    /// 用户真的看了（进了内容页 / 打开阅读器）：把当前清单记为已看。
    /// 只保留最近 1500 个 id，避免 UserDefaults 无限膨胀。
    func markSeen() {
        let ids = items.prefix(1500).map(\.id)
        UserDefaults.standard.set(Array(ids), forKey: Self.seenKey)
        newCount = 0
    }

    /// 首次使用（还没有 seen 记录）时不要一进来就显示几百条未读。
    var hasSeenBaseline: Bool { !seenIds().isEmpty }

    // MARK: 抓取

    /// 启动后台刷新：只在缓存过期（>12h）时抓，抓完算出新增条数。
    /// 返回新增数；0 表示没抓或没有新内容。
    @discardableResult
    func autoRefreshIfStale() async -> Int {
        guard !authors.isEmpty, !refreshing, cacheNeedsRefresh else { return 0 }
        if !hasSeenBaseline { markSeen() }   // 第一次先建基线，不算「新」
        let before = Set(items.map(\.id))
        await refreshAll()
        recomputeNewCount()
        let added = items.filter { !before.contains($0.id) }.count
        NSLog("WORKBENCH_FEEDS_AUTO new=\(added) total=\(items.count)")
        return added
    }

    func refreshAll() async {
        await refresh(ids: authors.filter(\.enabled).map(\.id))
    }

    func refresh(ids: [String]) async {
        guard !ids.isEmpty else { return }
        refreshing = true
        defer {
            refreshing = false
            refreshCacheStats()
        }

        for id in ids {
            guard let author = author(id), author.enabled else { continue }
            let cached = items.filter { $0.sourceId == id }
            do {
                let result = try await WorksProvider.fetch(author: author)
                // 增量合并（不再整段覆盖）：
                //   新数据追加、同 id 用新字段覆盖、旧数据保留、
                //   远端已删（或这页没翻到）的作品不清除 —— 收藏过的内容不该因为对方删帖就消失。
                merge(result.items, for: id)
                apply(result.profile, to: id)
                let total = count(for: id)
                states[id] = FeedState(ok: true,
                                       message: result.items.isEmpty ? "暂无公开作品" : "",
                                       updatedAt: ISO8601DateFormatter().string(from: Date()),
                                       count: total)
            } catch {
                // 抓取失败不清缓存：旧条目继续可读，状态里说明「显示的是缓存」。
                let reason = FeedsStore.humanize(error)
                states[id] = FeedState(ok: false,
                                       message: cached.isEmpty ? reason : "\(reason) · 显示缓存",
                                       updatedAt: ISO8601DateFormatter().string(from: Date()),
                                       count: cached.count)
            }
        }

        items.sort(by: Self.order)
        lastRefresh = Date()
        FeedCache.shared.saveItems(items, at: lastRefresh ?? Date())
        maintainCoverCache()
        cacheError = ""
        recomputeNewCount()
        refreshCacheStats()
    }

    /// 作品的**全局稳定顺序**：时间倒序，同时间用 id 兜底。
    ///
    /// 以前这里只按 `publishedAt` 排，且合并结果来自 `Dictionary.values`（顺序随机），
    /// 于是每次刷新后同一批作品的相对位置都可能变 —— 用户正好在刷新落地的瞬间点卡片，
    /// 手点的是 A、打开的却是 B（甚至只是画面「跳」了一下）。
    /// 加上 id 兜底后：同一份数据无论合并多少次，顺序都完全一致。
    nonisolated static func order(_ a: FeedItem, _ b: FeedItem) -> Bool {
        if a.publishedAt != b.publishedAt { return a.publishedAt > b.publishedAt }
        return a.id > b.id
    }

    /// 增量合并：按 id 去重，新条目覆盖同 id 的旧字段，**不删除**已有条目。
    /// 顺序固定为「这次抓到的新顺序 + 旧的剩余顺序」，不再经过字典乱序。
    private func merge(_ raw: [FeedItem], for sourceId: String) {
        guard !raw.isEmpty else { return }
        let fetched = FeedCache.normalized(raw)
        let others = items.filter { $0.sourceId != sourceId }
        items = others + Self.merged(existing: items, fetched: fetched, sourceId: sourceId)
    }

    /// 纯函数版本（自测直接调）：同 id 用新数据、其余保留，顺序确定。
    nonisolated static func merged(existing: [FeedItem],
                                   fetched: [FeedItem],
                                   sourceId: String) -> [FeedItem] {
        var out: [FeedItem] = []
        out.reserveCapacity(existing.count + fetched.count)
        var seen = Set<String>(minimumCapacity: existing.count + fetched.count)
        for new in fetched where seen.insert(new.id).inserted { out.append(new) }
        for old in existing where old.sourceId == sourceId && seen.insert(old.id).inserted {
            out.append(old)
        }
        return out
    }

    /// 封面缓存维护：删掉没有作品引用的图，再按预算裁旧图。
    /// 文件操作放后台，别挡主线程。
    private func maintainCoverCache() {
        let keys = Self.coverKeys(in: items)
        Task.detached(priority: .background) {
            FeedCache.shared.pruneCovers(referenced: keys)
        }
    }

    /// 作品清单里所有可能出现在界面上的图片地址 → 缓存文件名（SHA256 十六进制）。
    nonisolated static func coverKeys(in items: [FeedItem]) -> Set<String> {
        var urls: [String] = []
        urls.reserveCapacity(items.count * 2)
        for item in items {
            if let c = item.cover { urls.append(c) }
            urls.append(contentsOf: item.gallery)
            urls.append(contentsOf: item.live.compactMap { $0 })
            if let a = item.authorAvatar { urls.append(a) }
        }
        return Set(urls.compactMap { text -> String? in
            guard let url = FeedURL.url(text) else { return nil }
            return FeedCache.coverKey(for: url)
        })
    }

    /// 作者资料回写：昵称 / 头像 / 粉丝变了就更新并持久化。
    /// 头像缺失多半是「关注那一刻接口没给」—— 以前之后再也不补，现在每次刷新都补。
    private func apply(_ profile: FeedProfileUpdate?, to id: String) {
        guard let profile, let idx = authors.firstIndex(where: { $0.id == id }) else { return }
        var a = authors[idx]
        var changed = false
        if let name = profile.name, !name.isEmpty, name != a.name { a.name = name; changed = true }
        if let avatar = FeedURL.normalized(profile.avatar), avatar != a.avatar { a.avatar = avatar; changed = true }
        if let fans = profile.fans, fans > 0, fans != a.fans { a.fans = fans; changed = true }
        if let bio = profile.bio, !bio.isEmpty, bio != a.bio { a.bio = bio; changed = true }
        guard changed else { return }
        authors[idx] = a
        persist()
        // 条目里的 author 名字是快照，跟着改一下，卡片上不会一个旧名一个新名。
        // 一次成型再整体赋值：逐条改会触发 didSet 重建索引，几百条时很亏。
        guard items.contains(where: { $0.sourceId == id && $0.author != a.name }) else { return }
        var updated = items
        for i in updated.indices where updated[i].sourceId == id && updated[i].author != a.name {
            updated[i].author = a.name
        }
        items = updated
    }

    private func persist() {
        if let data = try? JSONEncoder().encode(authors) {
            defaults.set(data, forKey: Self.authorsKey)
        }
    }

    static func humanize(_ error: Error) -> String {
        if let e = error as? BilibiliError { return e.message }
        if let e = error as? DouyinWeb.Failure { return e.message }
        if let e = error as? XhsWeb.Failure { return e.message }
        if let e = error as? CoolapkEditor.Failure { return e.message }
        return error.localizedDescription
    }
}

// MARK: - 作品抓取分发

/// 一次抓取的结果：作品清单 + 顺带拿到的作者资料。
///
/// 作者资料以前只在「关注」那一刻写入，之后永远不更新 —— 这也是头像缺失的一大来源：
/// 关注时接口没给头像，后面抓一百次作品也不会补。现在刷新时一起回写。
struct FeedProfileUpdate {
    var name: String?
    var avatar: String?
    var fans: Int?
    var bio: String?
}

struct FeedFetch {
    var items: [FeedItem]
    var profile: FeedProfileUpdate?
}

enum WorksProvider {
    static func fetch(author: FeedAuthor) async throws -> FeedFetch {
        switch author.platform {
        case .bilibili:
            let items = try await BilibiliAPI.works(author: author)
            var profile: FeedProfileUpdate?
            if let card = await BilibiliAPI.card(uid: author.uid) {
                profile = FeedProfileUpdate(name: card.name,
                                            avatar: FeedURL.normalized(card.avatar),
                                            fans: card.fans,
                                            bio: nil)
            }
            return FeedFetch(items: items, profile: profile)
        case .douyin:
            return try await douyinItems(author: author)
        case .xiaohongshu:
            return try await xhsItems(author: author)
        case .coolapk:
            return FeedFetch(items: try await coolapkItems(author: author), profile: nil)
        case .external:
            // 外部源不联网抓取：条目随导入文件，直接返回缓存里的内容。
            let cached = await FeedsStore.shared.items.filter { $0.sourceId == author.id }
            return FeedFetch(items: cached, profile: nil)
        }
    }

    /// 抖音：借离屏 WebView 里页面自己的签名，拿到作者主页的作品列表。
    static func douyinItems(author: FeedAuthor) async throws -> FeedFetch {
        let snap = try await DouyinWeb.shared.snapshot(secUID: author.uid)
        let items = snap.posts.map { post in
            let play = post.playURL ?? ""
            let imgs = post.images
            // 类型判定分两级：接口给了 images 就是图集；images 被削但 aweme_type 是
            // 68/150（图集 / 实况）也按图集走 —— 以前这种情况会被当成播不动的视频。
            let isGallery = !imgs.isEmpty
                || post.awemeType == 68 || post.awemeType == 150 || post.awemeType == 2
            let media: FeedMedia = isGallery ? .images : .video
            // 图集被削到只剩封面时，至少把封面放进图集，阅读器里可放大看。
            let gallery = isGallery ? (imgs.isEmpty ? [post.cover].compactMap { $0 } : imgs) : []
            // 实况照片：只保留与 gallery 对齐的那部分动态片段。
            let live = isGallery && gallery.count == post.live.count ? post.live : []
            // 图集 / 实况的真实链接是 note 页，不是 video 页。
            let link = isGallery
                ? "https://www.douyin.com/note/\(post.id)"
                : "https://www.douyin.com/video/\(post.id)"
            return FeedItem(id: "\(author.id)::\(post.id)",
                            sourceId: author.id,
                            platform: .douyin,
                            author: author.name,
                            title: post.desc.isEmpty ? "抖音作品" : post.desc,
                            link: link,
                            cover: post.cover,
                            summary: post.desc,
                            publishedAt: post.createdAt.map { ISO8601DateFormatter().string(from: $0) } ?? "",
                            media: media,
                            // 图集/实况的 `a.video.play_addr` 是**背景音乐**（.mp3），
                            // 当视频直链给阅读器会去播一首歌：黑屏只有声音，看着就像「打不开」。
                            // 图集一律不走 mediaURL，图片链接走 gallery。
                            mediaURL: (isGallery || play.isEmpty) ? nil : play,
                            gallery: gallery,
                            live: live,
                            likes: nil,
                            duration: Self.mmss(post.duration),
                            views: BilibiliAPI.countText(post.play))
        }
        return FeedFetch(items: items,
                         profile: FeedProfileUpdate(name: snap.name.isEmpty ? nil : snap.name,
                                                    avatar: FeedURL.normalized(snap.avatar),
                                                    fans: snap.fans,
                                                    bio: snap.bio))
    }

    /// 秒 → `07:18`；0 或异常值返回 nil（卡片右下角就不显示）。
    static func mmss(_ seconds: Int) -> String? {
        guard seconds > 0, seconds < 36_000 else { return nil }
        return String(format: "%02d:%02d", seconds / 60, seconds % 60)
    }

    /// 小红书：作者资料与笔记列表都能拿到；笔记正文点开时由阅读器现取详情。
    static func xhsItems(author: FeedAuthor) async throws -> FeedFetch {
        let profile = author.platform.profileURL(uid: author.uid)
        let snap = try await XhsWeb.shared.snapshot(profileURL: profile)
        let items = snap.notes.enumerated().map { idx, note in
            let key = note.id.isEmpty ? "xhs-\(idx)-\(note.cover.suffix(18))" : note.id
            let cover = FeedURL.normalized(note.cover)
            return FeedItem(id: "\(author.id)::\(key)",
                            sourceId: author.id,
                            platform: .xiaohongshu,
                            author: author.name,
                            title: note.title.isEmpty ? "小红书笔记" : note.title,
                            link: note.openURL ?? profile,
                            cover: cover,
                            summary: note.title,
                            publishedAt: "",
                            media: note.isVideo ? .video : .images,
                            mediaURL: nil,
                            // 图片笔记：列表只给封面，先当单图看；点开后阅读器会取整组图。
                            gallery: note.isVideo ? [] : [cover].compactMap { $0 },
                            likes: note.likes.isEmpty ? nil : note.likes)
        }
        return FeedFetch(items: items,
                         profile: FeedProfileUpdate(name: snap.name.isEmpty ? nil : snap.name,
                                                    avatar: FeedURL.normalized(snap.avatar),
                                                    fans: FeedsStore.numericFans(snap.fans),
                                                    bio: snap.bio))
    }

    /// 酷安：编辑精选（服务端渲染页，纯 HTTP 抓取）。
    static func coolapkItems(author: FeedAuthor) async throws -> [FeedItem] {
        let posts = try await CoolapkEditor.fetch()
        return posts.map { p in
            let media: FeedMedia = p.images.isEmpty ? .text : .images
            return FeedItem(id: "coolapk-\(p.id)",
                            sourceId: author.id,
                            platform: .coolapk,
                            author: p.author,
                            title: p.title,
                            link: "https://www.coolapk.com/feed/\(p.id)",
                            cover: p.images.first,
                            summary: p.text,
                            publishedAt: ISO8601.string(from: p.date.isEmpty ? nil : p.date),
                            media: media,
                            mediaURL: nil,
                            gallery: p.images,
                            likes: p.likes.isEmpty ? nil : p.likes,
                            authorAvatar: p.avatar,
                            device: p.device.isEmpty ? nil : p.device)
        }
    }
}
