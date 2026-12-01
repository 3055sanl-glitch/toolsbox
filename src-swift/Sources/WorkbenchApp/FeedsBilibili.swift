import Foundation
import CryptoKit

// 哔哩哔哩的作品抓取与 ISO8601 时间工具。
// 这两块是上一批已经跑通的代码，原样保留；拆分出来只是为了让 Feeds.swift 专注模型与仓库。

// MARK: - 抓取错误

enum FeedError: Error {
    case badStatus(Int)

    var message: String {
        switch self {
        case .badStatus(let code): return "接口返回 HTTP \(code)"
        }
    }
}

// MARK: - 哔哩哔哩原生接口

enum BilibiliError: Error {
    case risk(String)
    case api(String)
    case decode

    var message: String {
        switch self {
        case .risk: return "B 站风控拦截：稍等几分钟再试"
        case .api(let m): return m
        case .decode: return "B 站返回内容解析失败"
        }
    }
}

/// B 站 web 接口的最小实现：搜作者 + 按作者名搜作品后按 mid 过滤。
///
/// 为什么不用「空间投稿列表」（`/x/space/wbi/arc/search`）：那个接口现在需要登录态，
/// 未登录会返回 -352/-403。搜索接口不带登录也能用，所以用「作者名 + 按 mid 过滤」聚合作品。
enum BilibiliAPI {
    private static let mixinTable = [
        46, 47, 18, 2, 53, 8, 23, 32, 15, 50, 10, 31, 58, 3, 45, 35,
        27, 43, 5, 49, 33, 9, 42, 19, 29, 28, 14, 39, 12, 38, 41, 13,
        37, 48, 7, 16, 24, 55, 40, 61, 26, 17, 0, 1, 60, 51, 30, 4,
        22, 25, 54, 21, 56, 59, 6, 63, 57, 62, 11, 36, 20, 34, 44, 52
    ]

    /// wbi 密钥会轮换，缓存 20 分钟够用，避免每次搜索都多打一次 nav。
    private static var cachedMixin: (key: String, at: Date)?

    private static var userAgent: String {
        "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 "
        + "(KHTML, like Gecko) Version/17.0 Safari/605.1.15"
    }

    /// 作者名片：昵称 / 头像 / 粉丝数。关注时补资料用，不需要登录。
    static func card(uid: String) async -> (name: String, avatar: String?, fans: Int?)? {
        guard let url = URL(string: "https://api.bilibili.com/x/web-interface/card?mid=\(uid)") else { return nil }
        var req = URLRequest(url: url)
        req.timeoutInterval = 12
        req.setValue("https://space.bilibili.com/\(uid)", forHTTPHeaderField: "Referer")
        req.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        guard let (data, _) = try? await URLSession.shared.data(for: req),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let root = obj["data"] as? [String: Any],
              let card = root["card"] as? [String: Any],
              let name = card["name"] as? String, !name.isEmpty else { return nil }
        let face = card["face"] as? String
        let fans = card["fans"] as? Int
        return (name, face.flatMap { $0.isEmpty ? nil : $0 }, fans)
    }

    // MARK: 搜作者

    static func searchAuthors(_ keyword: String) async throws -> [AuthorCandidate] {
        let query = try await signedQuery([
            "search_type": "bili_user",
            "keyword": keyword,
            "page": 1
        ])
        let url = URL(string: "https://api.bilibili.com/x/web-interface/wbi/search/type?\(query)")!
        let json = try await getJSON(url)

        let code = json["code"] as? Int ?? -1
        if code == -412 || code == -352 { throw BilibiliError.risk("") }
        guard code == 0 else {
            throw BilibiliError.api(json["message"] as? String ?? "B 站接口返回 \(code)")
        }
        guard let data = json["data"] as? [String: Any],
              let result = data["result"] as? [[String: Any]] else { return [] }

        return result.compactMap { raw in
            guard let mid = raw["mid"] as? Int, mid > 0,
                  let name = raw["uname"] as? String else { return nil }
            var avatar = raw["upic"] as? String
            if avatar?.hasPrefix("//") == true { avatar = "https:" + avatar! }
            let fans = (raw["fans"] as? Int)
            let bio = (raw["usign"] as? String).flatMap { $0.isEmpty ? nil : $0 }
            return AuthorCandidate(platform: .bilibili,
                                   uid: String(mid),
                                   name: Self.stripTags(name),
                                   avatar: avatar,
                                   fans: fans,
                                   bio: bio)
        }
    }

    // MARK: 抓作品

    /// 用「作者名」搜视频，再按 mid 过滤出真正属于他的作品。
    ///
    /// 三个排序各抓一页：`click`/`dm` 命中热门作品多，`totalrank` 做兜底。
    /// 扫码登录后改走空间投稿接口 —— 那个接口要登录态，但结果更全也更准。
    static func works(author: FeedAuthor) async throws -> [FeedItem] {
        guard let mid = Int(author.uid) else { throw BilibiliError.api("UID 不是数字，无法抓取") }

        if CookieBox.shared.get(.bilibili) != nil,
           let space = try? await spaceWorks(mid: mid, author: author), !space.isEmpty {
            return space
        }

        var collected: [String: FeedItem] = [:]
        var lastError: Error?

        for (order, pages) in [("click", [1, 2]), ("dm", [1]), ("totalrank", [1])] {
            for page in pages {
                do {
                    let query = try await signedQuery([
                        "search_type": "video",
                        "keyword": author.name,
                        "order": order,
                        "page": page
                    ])
                    let url = URL(string: "https://api.bilibili.com/x/web-interface/wbi/search/type?\(query)")!
                    let json = try await getJSON(url)
                    let code = json["code"] as? Int ?? -1
                    if code == -412 || code == -352 { throw BilibiliError.risk("") }
                    guard code == 0 else { throw BilibiliError.api(json["message"] as? String ?? "B 站接口返回 \(code)") }

                    guard let data = json["data"] as? [String: Any],
                          let result = data["result"] as? [[String: Any]] else { continue }

                    for raw in result {
                        guard (raw["mid"] as? Int) == mid,
                              let bvid = raw["bvid"] as? String, !bvid.isEmpty else { continue }
                        var cover = raw["pic"] as? String
                        if cover?.hasPrefix("//") == true { cover = "https:" + cover! }
                        var published = ISO8601DateFormatter().string(from: Date())
                        if let ts = raw["pubdate"] as? Int {
                            published = ISO8601DateFormatter().string(from: Date(timeIntervalSince1970: TimeInterval(ts)))
                        }
                        let item = FeedItem(
                            id: "bili-\(bvid)",
                            sourceId: author.id,
                            platform: .bilibili,
                            author: Self.stripTags(raw["author"] as? String ?? author.name),
                            title: Self.stripTags(raw["title"] as? String ?? "无标题"),
                            link: "https://www.bilibili.com/video/\(bvid)",
                            cover: cover,
                            summary: Self.stripTags(raw["description"] as? String ?? ""),
                            publishedAt: published,
                            media: .video,
                            mediaURL: nil,
                            gallery: [],
                            likes: nil,
                            duration: FeedDuration.display(raw["duration"] as? String, platform: .bilibili),
                            views: Self.countText(raw["play"] as? Int)
                        )
                        collected[bvid] = item
                    }
                } catch {
                    lastError = error
                }
            }
        }

        if collected.isEmpty {
            if let lastError { throw lastError }
            throw BilibiliError.api("没搜到该作者的作品，换个作者或稍后再试")
        }
        return collected.values.sorted { $0.publishedAt > $1.publishedAt }
    }

    /// 空间投稿（`/x/space/wbi/arc/search`）：需要登录 cookie，未登录会 -352。
    /// 这条通道能拿到完整时长与更准确的发布时间，登录后优先用它。
    private static func spaceWorks(mid: Int, author: FeedAuthor) async throws -> [FeedItem] {
        let query = try await signedQuery([
            "mid": mid,
            "ps": 30,
            "pn": 1,
            "order": "pubdate"
        ])
        guard let url = URL(string: "https://api.bilibili.com/x/space/wbi/arc/search?\(query)") else {
            throw BilibiliError.decode
        }
        let json = try await getJSON(url, referer: "https://space.bilibili.com/\(mid)/video")
        let code = json["code"] as? Int ?? -1
        if code == -352 || code == -412 { throw BilibiliError.risk("") }
        guard code == 0 else { throw BilibiliError.api(json["message"] as? String ?? "空间接口返回 \(code)") }
        guard let data = json["data"] as? [String: Any],
              let list = data["list"] as? [String: Any],
              let vlist = list["vlist"] as? [[String: Any]] else { return [] }

        return vlist.compactMap { raw in
            guard let bvid = raw["bvid"] as? String, !bvid.isEmpty else { return nil }
            var cover = raw["pic"] as? String
            if cover?.hasPrefix("//") == true { cover = "https:" + cover! }
            var published = ISO8601DateFormatter().string(from: Date())
            if let ts = raw["created"] as? Int {
                published = ISO8601DateFormatter().string(from: Date(timeIntervalSince1970: TimeInterval(ts)))
            }
            return FeedItem(id: "bili-\(bvid)",
                            sourceId: author.id,
                            platform: .bilibili,
                            author: author.name,
                            title: Self.stripTags(raw["title"] as? String ?? "无标题"),
                            link: "https://www.bilibili.com/video/\(bvid)",
                            cover: cover,
                            summary: Self.stripTags(raw["description"] as? String ?? ""),
                            publishedAt: published,
                            media: .video,
                            mediaURL: nil,
                            gallery: [],
                            likes: nil,
                            duration: FeedDuration.display(raw["length"] as? String, platform: .bilibili),
                            views: Self.countText(raw["play"] as? Int))
        }
    }

    // MARK: 签名与请求

    private static func signedQuery(_ params: [String: Any]) async throws -> String {
        let mixin = try await mixinKey()
        var all = params
        all["wts"] = Int(Date().timeIntervalSince1970)

        let encoded = all.keys.sorted().map { key -> String in
            let value = "\(all[key]!)"
            return "\(percent(key))=\(percent(value))"
        }.joined(separator: "&")

        let rid = md5Hex(encoded + mixin)
        return encoded + "&w_rid=" + rid
    }

    private static func mixinKey() async throws -> String {
        if let c = cachedMixin, Date().timeIntervalSince(c.at) < 1200 { return c.key }
        let url = URL(string: "https://api.bilibili.com/x/web-interface/nav")!
        let json = try await getJSON(url)
        guard let data = json["data"] as? [String: Any],
              let wbi = data["wbi_img"] as? [String: Any],
              let imgURL = wbi["img_url"] as? String,
              let subURL = wbi["sub_url"] as? String else {
            throw BilibiliError.decode
        }
        let img = imgURL.split(separator: "/").last.map(String.init)?.split(separator: ".").first.map(String.init) ?? ""
        let sub = subURL.split(separator: "/").last.map(String.init)?.split(separator: ".").first.map(String.init) ?? ""
        let raw = img + sub
        guard raw.count >= 64 else { throw BilibiliError.decode }

        let key = mixinTable.map { String(raw[raw.index(raw.startIndex, offsetBy: $0)]) }.joined()
        cachedMixin = (key, Date())
        return key
    }

    private static func getJSON(_ url: URL, referer: String = "https://search.bilibili.com/") async throws -> [String: Any] {
        var req = URLRequest(url: url)
        req.timeoutInterval = 15
        req.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        req.setValue(referer, forHTTPHeaderField: "Referer")
        req.setValue("application/json, text/plain, */*", forHTTPHeaderField: "Accept")
        if let cookie = CookieBox.shared.get(.bilibili) {
            req.setValue(cookie, forHTTPHeaderField: "Cookie")
        }

        let (data, resp) = try await URLSession.shared.data(for: req)
        if let http = resp as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            if http.statusCode == 412 { throw BilibiliError.risk("") }
            throw FeedError.badStatus(http.statusCode)
        }
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw BilibiliError.decode
        }
        return json
    }

    private static func percent(_ s: String) -> String {
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        return s.addingPercentEncoding(withAllowedCharacters: allowed) ?? s
    }

    private static func md5Hex(_ s: String) -> String {
        let digest = Insecure.MD5.hash(data: Data(s.utf8))
        return digest.map { String(format: "%02x", $0) }.joined()
    }

    /// 播放量折成短写：12345 → 1.2万。
    static func countText(_ n: Int?) -> String? {
        guard let n, n > 0 else { return nil }
        if n >= 100_000_000 { return String(format: "%.1f亿", Double(n) / 100_000_000) }
        if n >= 10_000 { return String(format: "%.1f万", Double(n) / 10_000) }
        return "\(n)"
    }

    /// 搜索结果标题里混着 `<em class="keyword">` 高亮标签，去掉。
    private static func stripTags(_ s: String) -> String {
        var out = s
        let entities = [("&nbsp;", " "), ("&lt;", "<"), ("&gt;", ">"),
                        ("&quot;", "\""), ("&#39;", "'"), ("&amp;", "&"), ("&mdash;", "—")]
        for (k, v) in entities { out = out.replacingOccurrences(of: k, with: v) }
        out = out.replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression)
        out = out.replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
        return out.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}


// MARK: - 时间工具

enum ISO8601 {
    private static let rfc822: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(secondsFromGMT: 0)
        f.dateFormat = "EEE, dd MMM yyyy HH:mm:ss Z"
        return f
    }()

    private static let rfc822Short: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(secondsFromGMT: 0)
        f.dateFormat = "EEE, d MMM yyyy HH:mm:ss Z"
        return f
    }()

    static func string(from raw: String?) -> String {
        guard let raw = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else {
            return ISO8601DateFormatter().string(from: Date())
        }
        if let d = rfc822.date(from: raw) ?? rfc822Short.date(from: raw) {
            return ISO8601DateFormatter().string(from: d)
        }
        if let d = ISO8601DateFormatter().date(from: raw) {
            return ISO8601DateFormatter().string(from: d)
        }
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd HH:mm:ss"
        if let d = f.date(from: raw) { return ISO8601DateFormatter().string(from: d) }
        let f2 = DateFormatter()
        f2.locale = Locale(identifier: "en_US_POSIX")
        f2.dateFormat = "yyyy-MM-dd"
        if let d = f2.date(from: raw) { return ISO8601DateFormatter().string(from: d) }
        return ISO8601DateFormatter().string(from: Date())
    }
}
