import Foundation
import AppKit

/// 聊天内发送附件用到的系统交互。
/// 所有面板文案都显式写中文，不依赖系统语言。
enum Attachments {

    // MARK: - 选择

    /// 选择要发送的文件。`imagesOnly` 为真时只允许图片类型。
    static func chooseFile(imagesOnly: Bool, completion: @escaping (URL?) -> Void) {
        let panel = NSOpenPanel()
        panel.title = imagesOnly ? "发送图片" : "发送文件"
        panel.message = imagesOnly
            ? "选择一张图片，会自动压缩到 1 MB 内后发送"
            : "选择要发送的文件，单个不超过 10 MB；更大的文件请用「工具 → 文件快传」"
        panel.prompt = "发送"
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.resolvesAliases = true
        if imagesOnly {
            panel.allowedContentTypes = [.image]
        }
        panel.begin { resp in
            completion(resp == .OK ? panel.url : nil)
        }
    }

    /// 选择要保存的位置（下载聊天里的文件用）。
    static func saveData(_ data: Data, suggestedName: String, completion: ((Bool) -> Void)? = nil) {
        let panel = NSSavePanel()
        panel.title = "存储文件"
        panel.message = "选择保存位置"
        panel.prompt = "存储"
        panel.nameFieldStringValue = suggestedName
        panel.canCreateDirectories = true
        panel.begin { resp in
            guard resp == .OK, let url = panel.url else {
                completion?(false)
                return
            }
            do {
                try data.write(to: url, options: .atomic)
                completion?(true)
            } catch {
                presentError("无法保存文件", error.localizedDescription)
                completion?(false)
            }
        }
    }

    /// 校验并读取文件字节（≤10 MB）。
    /// - Returns: 文件数据；超限或读取失败时抛错。
    static func readInlineFile(_ url: URL) throws -> Data {
        let values = try url.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey])
        guard values.isRegularFile == true else {
            throw AttachmentError.notAFile
        }
        let size = values.fileSize ?? 0
        guard size <= MessageCodec.inlineFileLimit else {
            throw AttachmentError.tooLarge(size)
        }
        return try Data(contentsOf: url, options: .mappedIfSafe)
    }

    // MARK: - 图片压缩

    /// 把图片压成 JPEG：限制最长边，再按质量降到目标体积内。
    ///
    /// 聊天消息要经 base64 走 HTTP 转发，体积直接决定发送耗时，
    /// 所以这里宁可牺牲一点画质也要压到 1.2 MB 以内。
    static func compressImage(url: URL, maxDimension: CGFloat = 1600, targetBytes: Int = 1_200_000) -> Data? {
        guard let src = NSImage(contentsOf: url) else { return nil }
        return compressImage(src, maxDimension: maxDimension, targetBytes: targetBytes)
    }

    static func compressImage(_ src: NSImage, maxDimension: CGFloat = 1600, targetBytes: Int = 1_200_000) -> Data? {
        let size = src.size
        guard size.width > 0, size.height > 0 else { return nil }
        let scale = min(1, maxDimension / max(size.width, size.height))
        let target = NSSize(width: max(1, (size.width * scale).rounded()),
                            height: max(1, (size.height * scale).rounded()))

        guard let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: Int(target.width), pixelsHigh: Int(target.height),
            bitsPerSample: 8, samplesPerPixel: 4,
            hasAlpha: true, isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: 0, bitsPerPixel: 0
        ) else { return nil }
        rep.size = target

        NSGraphicsContext.saveGraphicsState()
        if let ctx = NSGraphicsContext(bitmapImageRep: rep) {
            NSGraphicsContext.current = ctx
            ctx.imageInterpolation = .high
            src.draw(in: NSRect(origin: .zero, size: target),
                     from: .zero, operation: .sourceOver, fraction: 1.0)
        }
        NSGraphicsContext.restoreGraphicsState()

        var quality: CGFloat = 0.82
        var data = rep.representation(using: .jpeg, properties: [.compressionFactor: quality])
        while let d = data, d.count > targetBytes, quality > 0.28 {
            quality -= 0.14
            data = rep.representation(using: .jpeg, properties: [.compressionFactor: quality])
        }
        return data
    }

    // MARK: - 错误

    static func presentError(_ title: String, _ detail: String) {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = title
        alert.informativeText = detail
        alert.addButton(withTitle: "好")
        alert.runModal()
    }
}

enum AttachmentError: LocalizedError {
    case notAFile
    case tooLarge(Int)

    var errorDescription: String? {
        switch self {
        case .notAFile:
            return "选中的不是普通文件。"
        case .tooLarge(let bytes):
            let mb = String(format: "%.1f", Double(bytes) / 1024 / 1024)
            return "文件 \(mb) MB，超过聊天发送上限 10 MB。请改用「工具 → 文件快传」，它支持断点续传。"
        }
    }
}
