import AppKit
import Foundation

// MARK: - 安全打开链接
//
// 为什么需要它：`NSWorkspace.open` 遇到系统没有处理程序的 URL（`douyin://`、
// `snssdk1128://`、只有域名没有 scheme 的 `www.xxx.com`）会弹一个
// 「未设定用来打开 URL 的应用程序」的系统框。用户连着点几下就是连续弹窗。
//
// 这里统一收口：只把 http / https / 存在的文件交给系统，其余复制到剪贴板并返回 false，
// 由调用方决定要不要提示。
enum SafeOpen {
    /// 支持的 scheme：网页与本地文件。
    static func isOpenable(_ url: URL) -> Bool {
        if url.isFileURL { return FileManager.default.fileExists(atPath: url.path) }
        guard let scheme = url.scheme?.lowercased() else { return false }
        return scheme == "http" || scheme == "https"
    }

    /// 把用户可见的字符串（可能是 `www.bilibili.com/x` 这种没 scheme 的）整理成 URL。
    static func normalize(_ raw: String) -> URL? {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }
        if let url = URL(string: text), url.scheme != nil { return url }
        // 只有域名 / 路径时补 https；纯 ID 之类补了也没用，直接放弃。
        if text.contains(".") && !text.contains(" ") { return URL(string: "https://" + text) }
        return nil
    }

    @discardableResult
    static func open(_ url: URL?) -> Bool {
        guard let url, isOpenable(url) else {
            if let url { copyFallback(url.absoluteString) }
            return false
        }
        return NSWorkspace.shared.open(url)
    }

    @discardableResult
    static func open(_ raw: String?) -> Bool {
        guard let raw, !raw.isEmpty else { return false }
        guard let url = normalize(raw) else {
            copyFallback(raw)
            return false
        }
        return open(url)
    }

    private static func copyFallback(_ text: String) {
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setString(text, forType: .string)
        NSLog("WORKBENCH_OPEN_FALLBACK copied=\(text.prefix(120))")
    }
}

extension URL {
    /// 只接受 http/https 的链接（模型的 link 字段落库前过一道）。
    var isWebLink: Bool {
        guard let scheme = scheme?.lowercased() else { return false }
        return scheme == "http" || scheme == "https"
    }
}
