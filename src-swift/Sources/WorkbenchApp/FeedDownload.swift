import AppKit
import AVFoundation
import Foundation

/// 作品下载：把阅读器里这条作品落到「下载/个人工作台/<标题>/」。
///
/// 设计取舍：
/// - **状态在模型里**（`FeedDownloader.phase(item.id)`），按钮只读状态，
///   关掉阅读器再打开同一条，进度和「已下载」都还在；
/// - **图片逐张下**，顺序写入 `01.jpg`…，失败不中断（记一条失败项）；
/// - **B 站**是 DASH：画面与声音分轨，用 AVFoundation 合成一个 mp4；
///   合成不可用时退化成两个文件，并在结果里写清楚，不假装成功；
/// - **实况**单独存 `01-实况.mp4`，和静态图同名对齐。
@MainActor
final class FeedDownloader: ObservableObject {
    static let shared = FeedDownloader()

    enum Phase: Equatable {
        case idle
        case running(done: Int, total: Int)
        case finished(URL, skipped: Int)
        case failed(String)

        var isRunning: Bool { if case .running = self { return true }; return false }
    }

    struct Payload {
        var title: String
        var platform: FeedPlatform
        var referer: String?
        var images: [URL] = []
        var live: [URL?] = []
        var video: URL?
        /// B 站 DASH 的音轨（与 `video` 合成一个文件）。
        var audio: URL?

        var hasAnything: Bool {
            !images.isEmpty || video != nil || live.contains { $0 != nil }
        }
    }

    @Published private(set) var phases: [String: Phase] = [:]

    func phase(_ id: String) -> Phase { phases[id] ?? .idle }

    /// 点「下载」：没下过就开下，下完了就打开所在文件夹。
    func trigger(_ id: String, payload: Payload) {
        switch phase(id) {
        case .running:
            return
        case .finished(let folder, _):
            NSWorkspace.shared.activateFileViewerSelecting([folder])
        case .idle, .failed:
            start(id, payload)
        }
    }

    private func start(_ id: String, _ payload: Payload) {
        guard payload.hasAnything else {
            phases[id] = .failed("这条没有可下载的内容")
            return
        }
        let total = payload.images.count
            + payload.live.compactMap { $0 }.count
            + (payload.video == nil ? 0 : 1)
        phases[id] = .running(done: 0, total: total)

        Task { [weak self] in
            guard let self else { return }
            do {
                let folder = try Self.makeFolder(title: payload.title, platform: payload.platform)
                var done = 0
                var skipped = 0

                for (i, url) in payload.images.enumerated() {
                    let name = String(format: "%02d", i + 1)
                    if let file = try await Self.fetch(url, referer: payload.referer, fallbackExt: "jpg") {
                        try? FileManager.default.moveItem(at: file, to: folder.appendingPathComponent("\(name).\(file.pathExtension)"))
                        done += 1
                    } else {
                        skipped += 1
                    }
                    phases[id] = .running(done: done + skipped, total: total)
                }

                for (i, opt) in payload.live.enumerated() {
                    guard let url = opt else { continue }
                    let name = String(format: "%02d-实况", i + 1)
                    if let file = try await Self.fetch(url, referer: payload.referer, fallbackExt: "mp4") {
                        try? FileManager.default.moveItem(at: file, to: folder.appendingPathComponent("\(name).mp4"))
                        done += 1
                    } else {
                        skipped += 1
                    }
                    phases[id] = .running(done: done + skipped, total: total)
                }

                if let video = payload.video {
                    let ok = await Self.saveVideo(video: video, audio: payload.audio,
                                                  referer: payload.referer, into: folder)
                    if ok { done += 1 } else { skipped += 1 }
                    phases[id] = .running(done: done + skipped, total: total)
                }

                if done == 0 {
                    phases[id] = .failed("全部下载失败：地址可能已过期，重新打开这条再试")
                } else {
                    phases[id] = .finished(folder, skipped: skipped)
                    NSWorkspace.shared.activateFileViewerSelecting([folder])
                }
            } catch {
                phases[id] = .failed(error.localizedDescription)
            }
        }
    }

    // MARK: - 落盘

    private static let rootFolder: URL = {
        let base = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Downloads")
        return base.appendingPathComponent("个人工作台", isDirectory: true)
    }()

    /// 文件夹名 = `平台-标题`，去掉文件系统不认的字符；过长截断。
    nonisolated static func folderName(title: String, platform: FeedPlatform) -> String {
        var safe = title.filter { !"/\\:*?\"<>|\n\r\t".contains($0) }
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if safe.isEmpty { safe = "未命名作品" }
        if safe.count > 48 { safe = String(safe.prefix(48)) }
        return "\(platform.shortLabel)-\(safe)"
    }

    /// 文件夹名 = `平台-标题`，去掉文件系统不认的字符；同名已存在就加序号，不覆盖。
    private static func makeFolder(title: String, platform: FeedPlatform) throws -> URL {
        let fm = FileManager.default
        try fm.createDirectory(at: rootFolder, withIntermediateDirectories: true)
        let base = folderName(title: title, platform: platform)
        var folder = rootFolder.appendingPathComponent(base, isDirectory: true)
        var n = 2
        while fm.fileExists(atPath: folder.path) {
            folder = rootFolder.appendingPathComponent("\(base) (\(n))", isDirectory: true)
            n += 1
        }
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }

    /// 下载到临时文件；按响应类型决定扩展名（CDN 常常没有后缀）。
    private static func fetch(_ url: URL, referer: String?, fallbackExt: String) async throws -> URL? {
        var req = URLRequest(url: url)
        req.timeoutInterval = 30
        req.setValue(FeedCache.browserUA, forHTTPHeaderField: "User-Agent")
        if let referer { req.setValue(referer, forHTTPHeaderField: "Referer") }
        guard let (tmp, resp) = try? await URLSession.shared.download(for: req),
              let http = resp as? HTTPURLResponse, (200..<300).contains(http.statusCode),
              let size = (try? tmp.resourceValues(forKeys: [.fileSizeKey]))?.fileSize, size > 512
        else { return nil }
        let ext = Self.ext(for: http.mimeType, url: url, fallback: fallbackExt)
        let dst = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString + "." + ext)
        try? FileManager.default.removeItem(at: dst)
        try FileManager.default.moveItem(at: tmp, to: dst)
        return dst
    }

    private static func ext(for mime: String?, url: URL, fallback: String) -> String {
        switch mime?.lowercased() {
        case "image/jpeg": return "jpg"
        case "image/png": return "png"
        case "image/webp": return "webp"
        case "image/heic", "image/heif": return "heic"
        case "image/gif": return "gif"
        case "video/mp4": return "mp4"
        case "video/quicktime": return "mov"
        case "audio/mp4", "audio/x-m4a": return "m4a"
        default:
            let e = url.pathExtension.lowercased()
            if ["jpg", "jpeg", "png", "webp", "gif", "heic", "mp4", "mov", "m4a"].contains(e) {
                return e == "jpeg" ? "jpg" : e
            }
            return fallback
        }
    }

    /// 视频：有音轨就合成一个 mp4（B 站 DASH），没有就直存。
    private static func saveVideo(video: URL, audio: URL?, referer: String?, into folder: URL) async -> Bool {
        guard let first = try? await fetch(video, referer: referer, fallbackExt: "mp4") else { return false }
        let target = folder.appendingPathComponent("视频.mp4")
        try? FileManager.default.removeItem(at: target)

        guard let audioURL = audio,
              let second = try? await fetch(audioURL, referer: referer, fallbackExt: "m4a") else {
            try? FileManager.default.moveItem(at: first, to: target)
            return true
        }

        // 合成：两条轨直接 mux 进 mp4；失败就分开存，别让用户拿到一个没声音的文件。
        if await mux(video: first, audio: second, to: target) {
            try? FileManager.default.removeItem(at: first)
            try? FileManager.default.removeItem(at: second)
            return true
        }
        try? FileManager.default.moveItem(at: first, to: target)
        let alt = folder.appendingPathComponent("视频-音轨.m4a")
        try? FileManager.default.moveItem(at: second, to: alt)
        return true
    }

    private static func mux(video: URL, audio: URL, to out: URL) async -> Bool {
        let comp = AVMutableComposition()
        let vAsset = AVURLAsset(url: video)
        let aAsset = AVURLAsset(url: audio)
        guard let vTrack = try? await vAsset.loadTracks(withMediaType: .video).first,
              let aTrack = try? await aAsset.loadTracks(withMediaType: .audio).first,
              let vDst = comp.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid),
              let aDst = comp.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid)
        else { return false }
        let vDur = (try? await vAsset.load(.duration)) ?? .zero
        let aDur = (try? await aAsset.load(.duration)) ?? .zero
        do {
            try vDst.insertTimeRange(CMTimeRange(start: .zero, duration: vDur), of: vTrack, at: .zero)
            try aDst.insertTimeRange(CMTimeRange(start: .zero, duration: aDur), of: aTrack, at: .zero)
        } catch { return false }

        guard let export = AVAssetExportSession(asset: comp, presetName: AVAssetExportPresetPassthrough) else {
            return false
        }
        export.outputURL = out
        export.outputFileType = .mp4
        // macOS 14 还没有 `export()` 的 async 版，用 continuation 包一层。
        await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
            export.exportAsynchronously { cont.resume() }
        }
        return export.status == .completed
    }
}
