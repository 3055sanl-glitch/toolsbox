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

    /// 同一张封面的并发请求合并成一次。
    ///
    /// 列表里同一个作者/同一条作品会在不同卡片、不同尺寸控件里各请求一次；
    /// 以前每个都独立下载 + 独立写盘，既浪费流量，也会让「读到写了一半的文件」——
    /// 表现就是封面偶尔糊成一片马赛克或花屏。这里用 in-flight 表把并发收敛成一次。
    private let inflightLock = NSLock()
    private var inflight: [String: Task<NSImage?, Never>] = [:]

    /// 封面落盘规格：最长边 1080、JPEG 质量 0.8。
    ///
    /// 以前直接把 `NSImage` 的 TIFF 位图写盘（不压缩），小红书一张 640×853 就是 1.6 MB、
    /// 大图 5 MB 起步，475 张封面吃掉 2.4 GB。改成等比缩到 1080 再编码 JPEG，
    /// 同样的图大约 60–150 KB，观感在 2x 屏的卡片与阅读器里都够用。
    static let coverMaxEdge: CGFloat = 1080
    static let coverQuality: CGFloat = 0.8
    /// 缓存总预算：超过就从最旧的开始删（见 `trimCovers`）。
    static let coverBudgetBytes: Int64 = 320 * 1024 * 1024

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
        covers.appendingPathComponent("\(Self.coverKey(for: url)).img")
    }

    /// URL → 缓存文件名。单独抽出来给「按作品清单清理孤儿封面」复用。
    nonisolated static func coverKey(for url: URL) -> String {
        let digest = SHA256.hash(data: Data(url.absoluteString.utf8))
        return digest.map { String(format: "%02x", $0) }.joined()
    }

    /// 只读磁盘，不发请求 —— 给同步渲染路径用（首帧就有图）。
    func cachedCover(_ url: URL) -> NSImage? {
        guard let data = try? Data(contentsOf: coverFile(url)) else { return nil }
        return NSImage(data: data)
    }

    /// 图床普遍只认浏览器 UA。
    static let browserUA = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 "
        + "(KHTML, like Gecko) Version/17.4 Safari/605.1.15"

    /// 磁盘优先，其次网络；网络成功则写盘（统一转成有界 JPEG）。
    ///
    /// 三个要点：
    /// 1. **并发收敛**：同一 URL 同时只会有一个下载任务，其余等它的结果；
    /// 2. **解码校验**：解不出位图 / 尺寸过小（占位图、错误图）一律当失败，不写盘 ——
    ///    这正是「封面花屏、马赛克」的来源之一：把半截或错误的数据当成图片缓存下来，
    ///    之后每次渲染都在放大一张垃圾图；
    /// 3. **有界落盘**：最长边 1080 的 JPEG，不再写未压缩 TIFF。
    func cover(_ url: URL, referer: String?) async -> NSImage? {
        if let hit = cachedCover(url) { return hit }
        let key = url.absoluteString
        let task: Task<NSImage?, Never>
        inflightLock.lock()
        if let running = inflight[key] {
            task = running
            inflightLock.unlock()
        } else {
            task = Task<NSImage?, Never> { [weak self] in
                await self?.downloadCover(url, referer: referer)
            }
            inflight[key] = task
            inflightLock.unlock()
        }
        let image = await task.value
        inflightLock.lock()
        if inflight[key] == task { inflight[key] = nil }
        inflightLock.unlock()
        return image
    }

    private func downloadCover(_ url: URL, referer: String?) async -> NSImage? {
        var req = URLRequest(url: url)
        req.timeoutInterval = 12
        req.setValue(Self.browserUA, forHTTPHeaderField: "User-Agent")
        // 只要 JPEG/PNG：小红书 CDN 默认按 Accept 给 WebP/AVIF，
        // 部分变体在 ImageIO 里解出来是错位/块状的（就是用户看到的「花屏」）。
        req.setValue("image/jpeg,image/png;q=0.9,image/*;q=0.5", forHTTPHeaderField: "Accept")
        if let referer { req.setValue(referer, forHTTPHeaderField: "Referer") }
        guard let (data, resp) = try? await URLSession.shared.data(for: req),
              (resp as? HTTPURLResponse).map({ (200..<400).contains($0.statusCode) }) ?? true,
              Self.looksComplete(data, response: resp) else { return nil }
        guard let image = NSImage(data: data), Self.isDecodable(image) else { return nil }
        if let encoded = Self.encodeJPEG(image) {
            try? encoded.write(to: coverFile(url), options: .atomic)
        }
        return image
    }

    /// 小于 1 KB 的响应基本都是错误页 / 空图；比声明的长度短说明只传了一半。
    nonisolated static func looksComplete(_ data: Data, response: URLResponse?) -> Bool {
        guard data.count >= 1024 else { return false }
        if let http = response as? HTTPURLResponse, http.expectedContentLength > 0 {
            return Int64(data.count) >= http.expectedContentLength
        }
        return true
    }

    /// 能取到位图、且边长不是「占位小方块」才算有效。
    nonisolated static func isDecodable(_ image: NSImage) -> Bool {
        var rect = CGRect(origin: .zero, size: image.size)
        guard let cg = image.cgImage(forProposedRect: &rect, context: nil, hints: nil) else { return false }
        return cg.width >= 120 && cg.height >= 120
    }

    /// 等比缩到最长边 1080 再编码 JPEG（质量 0.8）。透明底填白，避免 JPEG 变黑。
    nonisolated static func encodeJPEG(_ image: NSImage,
                                       maxEdge: CGFloat = FeedCache.coverMaxEdge) -> Data? {
        var rect = CGRect(origin: .zero, size: image.size)
        guard let cg = image.cgImage(forProposedRect: &rect, context: nil, hints: nil) else { return nil }
        let w = CGFloat(cg.width), h = CGFloat(cg.height)
        guard w >= 16, h >= 16 else { return nil }
        let scale = min(1, maxEdge / max(w, h))
        let tw = max(1, Int((w * scale).rounded()))
        let th = max(1, Int((h * scale).rounded()))
        guard let ctx = CGContext(data: nil, width: tw, height: th,
                                  bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        ctx.interpolationQuality = .high
        ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: tw, height: th))
        ctx.draw(cg, in: CGRect(x: 0, y: 0, width: tw, height: th))
        guard let out = ctx.makeImage() else { return nil }
        let rep = NSBitmapImageRep(cgImage: out)
        return rep.representation(using: .jpeg,
                                  properties: [.compressionFactor: FeedCache.coverQuality])
    }

    // MARK: 缓存维护

    /// 删掉不再被任何作品引用的封面，再按总预算从旧到新裁。
    /// 在保存作品清单之后调用（那时 items 才是最新的）。
    ///
    /// 孤儿图先留 7 天再删：地址规整（http→https）会让新算出的 key 与旧文件名对不上，
    /// 万一那条地址已经过期（小红书签名图 403），删掉就再也补不回来 —— 宁可多占几天。
    @discardableResult
    func pruneCovers(referenced: Set<String>,
                     budgetBytes: Int64 = FeedCache.coverBudgetBytes,
                     orphanMinAge: TimeInterval = 7 * 86_400) -> Int64 {
        var freed: Int64 = 0
        let now = Date()
        let names = (try? fm.contentsOfDirectory(atPath: covers.path)) ?? []
        for name in names where name.hasSuffix(".img") {
            let path = covers.appendingPathComponent(name)
            let key = String(name.dropLast(4))
            guard !referenced.contains(key) else { continue }
            let at = (try? path.resourceValues(forKeys: [.contentModificationDateKey]))?
                .contentModificationDate ?? .distantPast
            guard now.timeIntervalSince(at) > orphanMinAge else { continue }
            freed += size(path)
            try? fm.removeItem(at: path)
        }
        // 超预算：按修改时间从旧到新删，直到回到预算内。
        var files: [(URL, Int64, Date)] = []
        var total: Int64 = 0
        for name in (try? fm.contentsOfDirectory(atPath: covers.path)) ?? [] where name.hasSuffix(".img") {
            let path = covers.appendingPathComponent(name)
            let s = size(path)
            let at = (try? path.resourceValues(forKeys: [.contentModificationDateKey]))?
                .contentModificationDate ?? .distantPast
            files.append((path, s, at))
            total += s
        }
        guard total > budgetBytes else { return freed }
        for (path, s, _) in files.sorted(by: { $0.2 < $1.2 }) {
            guard total > budgetBytes else { break }
            try? fm.removeItem(at: path)
            total -= s
            freed += s
        }
        return freed
    }

    /// 把历史遗留的未压缩 TIFF 封面就地转成 JPEG。
    ///
    /// 启动时后台跑一批（默认 250 个，单张解码+编码约 15 ms，一批几秒），
    /// 不阻塞首帧；一批糙完下次启动继续，几轮就能把历史体积压下来。
    @discardableResult
    func compactLegacyCovers(limit: Int = 250, minBytes: Int = 300 * 1024) -> Int {
        let names = (try? fm.contentsOfDirectory(atPath: covers.path)) ?? []
        var converted = 0
        for name in names where name.hasSuffix(".img") {
            guard converted < limit else { break }
            let path = covers.appendingPathComponent(name)
            guard size(path) > Int64(minBytes) else { continue }
            guard let data = try? Data(contentsOf: path),
                  let image = NSImage(data: data),
                  let jpeg = Self.encodeJPEG(image),
                  jpeg.count < data.count else { continue }
            try? jpeg.write(to: path, options: .atomic)
            converted += 1
        }
        return converted
    }

    private func size(_ url: URL) -> Int64 {
        Int64((try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0)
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
