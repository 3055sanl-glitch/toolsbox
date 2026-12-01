import Foundation

/// 本地磁盘缓存。
///
/// 天气/黄历这类"打开就要立刻有内容"的数据，先读缓存立即渲染，
/// 再后台请求刷新；网络不可用时也不会白屏。
final class DiskCache {
    static let shared = DiskCache()

    private let fm = FileManager.default
    let root: URL

    private struct Envelope<T: Codable>: Codable {
        let value: T
        let savedAt: Date
    }

    init() {
        let base = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support")
        root = base
            .appendingPathComponent("cn.workbench.swift", isDirectory: true)
            .appendingPathComponent("cache", isDirectory: true)
        try? fm.createDirectory(at: root, withIntermediateDirectories: true)
    }

    /// 备份模块用的只读目录口。
    var rootURL: URL { root }

    private func file(_ key: String) -> URL {
        root.appendingPathComponent("\(key).json")
    }

    // MARK: - 读写

    func load<T: Codable>(_ key: String, as type: T.Type) -> (value: T, savedAt: Date)? {
        guard let data = try? Data(contentsOf: file(key)) else { return nil }
        let dec = JSONDecoder()
        dec.dateDecodingStrategy = .secondsSince1970
        guard let env = try? dec.decode(Envelope<T>.self, from: data) else { return nil }
        return (env.value, env.savedAt)
    }

    func save<T: Codable>(_ key: String, _ value: T) {
        let enc = JSONEncoder()
        enc.dateEncodingStrategy = .secondsSince1970
        let env = Envelope(value: value, savedAt: Date())
        guard let data = try? enc.encode(env) else { return }
        try? data.write(to: file(key), options: .atomic)
    }

    func remove(_ key: String) {
        try? fm.removeItem(at: file(key))
    }

    // MARK: - 维护

    /// 缓存目录当前占用字节数。
    func totalBytes() -> Int64 {
        guard let en = fm.enumerator(at: root, includingPropertiesForKeys: [.fileSizeKey]) else { return 0 }
        var total: Int64 = 0
        for case let url as URL in en {
            let size = (try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0
            total += Int64(size)
        }
        return total
    }

    /// 清空缓存目录，返回释放的字节数。
    @discardableResult
    func clear() -> Int64 {
        let before = totalBytes()
        guard let items = try? fm.contentsOfDirectory(at: root, includingPropertiesForKeys: nil) else { return 0 }
        for item in items {
            try? fm.removeItem(at: item)
        }
        // 顺带清掉 URL 缓存。
        URLCache.shared.removeAllCachedResponses()
        return before
    }

    /// 可读体积，例如 "1.2 MB"。
    static func humanSize(_ bytes: Int64) -> String {
        let f = ByteCountFormatter()
        f.countStyle = .file
        f.allowedUnits = [.useKB, .useMB, .useGB]
        return f.string(fromByteCount: bytes)
    }
}
