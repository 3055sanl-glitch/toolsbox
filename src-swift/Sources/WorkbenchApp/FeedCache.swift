import AppKit
import CryptoKit
import Foundation

/// 订阅模块的本地缓存。
///
/// 与通用 `DiskCache` 分开放在 `feeds/` 子目录，好处是「清订阅缓存」不会顺带把天气/黄历一起清掉，
/// 也能单独统计订阅占用了多少磁盘。
///
/// 三件事：
/// 1. **作品清单**落盘（`items.json`），断网/重启后立刻有内容；
/// 2. **封面图**落盘（`covers/<sha1>.img`），抓取失败时仍能显示上一次的图；
/// 3. 给 UI 提供**新鲜度**与**体积**，让「缓存状态」能被看见。
final class FeedCache {
    static let shared = FeedCache()

    /// 缓存多久算「过期」。作品是低频内容，12 小时内直接读盘不打扰用户；
    /// 超过 12 小时仍在（陈旧），超过 3 天才算过期。
    static let freshWindow: TimeInterval = 12 * 3600
    static let staleWindow: TimeInterval = 3 * 24 * 3600

    enum Freshness: String {
        case none        // 没有缓存
        case fresh       // 12 小时内
        case stale       // 12 小时 ~ 3 天
        case expired     // 3 天以上

        var label: String {
            switch self {
            case .none: return "无缓存"
            case .fresh: return "缓存新鲜"
            case .stale: return "缓存陈旧"
            case .expired: return "缓存已过期"
            }
        }
    }

    struct Stats {
        var itemCount = 0
        var coverCount = 0
        var bytes: Int64 = 0
        var savedAt: Date?
        var freshness: Freshness = .none

        var sizeText: String { DiskCache.humanSize(bytes) }
        var savedText: String {
            guard let savedAt else { return "还没抓取过" }
            return Self.relative(savedAt)
        }

        static func relative(_ date: Date) -> String {
            let delta = Date().timeIntervalSince(date)
            if delta < 60 { return "刚刚" }
            if delta < 3600 { return "\(Int(delta / 60)) 分钟前" }
            if delta < 86400 { return "\(Int(delta / 3600)) 小时前" }
            return "\(Int(delta / 86400)) 天前"
        }
    }

    private let fm = FileManager.default
    private let root: URL
    private let covers: URL
    private let itemsFile: URL

    private init() {
        let base = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support")
        root = base
            .appendingPathComponent("cn.workbench.swift", isDirectory: true)
            .appendingPathComponent("feeds", isDirectory: true)
        covers = root.appendingPathComponent("covers", isDirectory: true)
        itemsFile = root.appendingPathComponent("items.json")
        try? fm.createDirectory(at: covers, withIntermediateDirectories: true)
    }

    // 备份模块用的只读路径口。
    var itemsFileURL: URL { itemsFile }
    var coversURL: URL { covers }

    /// 读盘后统一规整图片地址（老数据里 B 站封面/头像是明文 http，ATS 会直接拦掉）。
    /// 只改内存，不立刻回写 —— 下次正常保存时会带进磁盘。
    static func normalized(_ items: [FeedItem]) -> [FeedItem] {
        items.map { item in
            var copy = item
            copy.cover = FeedURL.normalized(item.cover)
            copy.gallery = item.gallery.compactMap { FeedURL.normalized($0) }
            copy.live = item.live.map { FeedURL.normalized($0) ?? "" }
            copy.mediaURL = FeedURL.normalized(item.mediaURL)
            copy.authorAvatar = FeedURL.normalized(item.authorAvatar)
            copy.duration = FeedDuration.display(item.duration, platform: item.platform)
            return copy
        }
    }

    // MARK: - 作品清单

    private struct ItemsEnvelope: Codable {
        var items: [FeedItem]
        var savedAt: Date
    }

    func saveItems(_ items: [FeedItem], at date: Date = Date()) {
        let enc = JSONEncoder()
        enc.dateEncodingStrategy = .secondsSince1970
        guard let data = try? enc.encode(ItemsEnvelope(items: items, savedAt: date)) else { return }
        try? data.write(to: itemsFile, options: .atomic)
    }

    /// 最近一次读取是否「文件在、但解不开」—— 用来在界面上如实提示缓存损坏。
    private(set) var lastLoadCorrupted = false

    func loadItems() -> (items: [FeedItem], savedAt: Date)? {
        lastLoadCorrupted = false
        guard let data = try? Data(contentsOf: itemsFile) else { return nil }
        let dec = JSONDecoder()
        dec.dateDecodingStrategy = .secondsSince1970
        guard let env = try? dec.decode(ItemsEnvelope.self, from: data) else {
            lastLoadCorrupted = true
            return nil
        }
        return (env.items, env.savedAt)
    }

    // MARK: - 封面

    private func coverFile(_ url: URL) -> URL {
        let digest = SHA256.hash(data: Data(url.absoluteString.utf8))
        let name = digest.map { String(format: "%02x", $0) }.joined()
        return covers.appendingPathComponent("\(name).img")
    }

    /// 只读磁盘，不发请求 —— 给同步渲染路径用（首帧就有图）。
    func cachedCover(_ url: URL) -> NSImage? {
        guard let data = try? Data(contentsOf: coverFile(url)) else { return nil }
        return NSImage(data: data)
    }

    /// 图床普遍只认浏览器 UA。
    static let browserUA = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 "
        + "(KHTML, like Gecko) Version/17.4 Safari/605.1.15"

    /// 磁盘优先，其次网络；网络成功则写盘。
    func cover(_ url: URL, referer: String?) async -> NSImage? {
        if let hit = cachedCover(url) { return hit }
        var req = URLRequest(url: url)
        req.timeoutInterval = 12
        // 一定要带浏览器 UA：默认的 App UA 会被图床（酷安 WAF）直接 567 拒掉。
        req.setValue(Self.browserUA, forHTTPHeaderField: "User-Agent")
        req.setValue("image/avif,image/webp,image/*,*/*;q=0.8", forHTTPHeaderField: "Accept")
        if let referer { req.setValue(referer, forHTTPHeaderField: "Referer") }
        guard let (data, resp) = try? await URLSession.shared.data(for: req),
              (resp as? HTTPURLResponse).map({ (200..<400).contains($0.statusCode) }) ?? true,
              let img = NSImage(data: data) else { return nil }
        if let rep = img.tiffRepresentation {
            try? rep.write(to: coverFile(url), options: .atomic)
        }
        return img
    }

    // MARK: - 统计与维护

    /// 订阅缓存当前占用（作品清单 + 封面目录）。
    func totalBytes() -> Int64 {
        directoryBytes(covers)
            + ((try? itemsFile.resourceValues(forKeys: [.fileSizeKey]))?.fileSize.map(Int64.init) ?? 0)
    }

    func stats(itemCount: Int, savedAt: Date?) -> Stats {
        var s = Stats()
        s.itemCount = itemCount
        s.savedAt = savedAt
        s.coverCount = (try? fm.contentsOfDirectory(atPath: covers.path))?.count ?? 0
        s.bytes = directoryBytes(covers) + ((try? itemsFile.resourceValues(forKeys: [.fileSizeKey]))?.fileSize.map(Int64.init) ?? 0)
        s.freshness = freshness(savedAt)
        return s
    }

    func freshness(_ savedAt: Date?) -> Freshness {
        guard let savedAt else { return .none }
        let age = Date().timeIntervalSince(savedAt)
        if age <= Self.freshWindow { return .fresh }
        if age <= Self.staleWindow { return .stale }
        return .expired
    }

    /// 清掉封面与作品清单，返回释放的字节数。
    @discardableResult
    func clear() -> Int64 {
        let before = directoryBytes(covers) + ((try? itemsFile.resourceValues(forKeys: [.fileSizeKey]))?.fileSize.map(Int64.init) ?? 0)
        try? fm.removeItem(at: itemsFile)
        let names = (try? fm.contentsOfDirectory(atPath: covers.path)) ?? []
        for n in names { try? fm.removeItem(at: covers.appendingPathComponent(n)) }
        return before
    }

    private func directoryBytes(_ dir: URL) -> Int64 {
        guard let en = fm.enumerator(at: dir, includingPropertiesForKeys: [.fileSizeKey]) else { return 0 }
        var total: Int64 = 0
        for case let u as URL in en {
            total += Int64((try? u.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0)
        }
        return total
    }
}
