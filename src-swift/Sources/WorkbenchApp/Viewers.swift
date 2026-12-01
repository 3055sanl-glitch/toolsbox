import SwiftUI
import AppKit
import UniformTypeIdentifiers

// MARK: - 打开文件的请求

/// 内置查看器的打开请求：图片一组（可左右翻）或单个文本。
enum ViewerRequest: Identifiable {
    case image(urls: [URL], start: Int)
    case text(url: URL)

    var id: String {
        switch self {
        case .image(let urls, let start):
            return "img-\(start)-" + urls.map(\.path).joined(separator: "|")
        case .text(let url):
            return "txt-\(url.path)"
        }
    }
}

// MARK: - 文件读取

enum FileRead {
    /// 文本上限 8 MB：再大就不是「读文章」而是「开日志」了，直接截断并提示。
    static let maxTextBytes = 8 * 1024 * 1024
    /// 单次渲染的字符上限，避免 SwiftUI Text 排版几十万行卡住主线程。
    static let maxDisplayChars = 300_000

    /// GB18030（兼容 GBK/GB2312）——中文老文本最常见的编码。
    static let gb18030: String.Encoding = {
        let cf = CFStringConvertEncodingToNSStringEncoding(
            CFStringEncoding(CFStringEncodings.GB_18030_2000.rawValue)
        )
        return String.Encoding(rawValue: cf)
    }()

    static func text(at url: URL) -> (text: String, encoding: String, truncated: Bool)? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        let truncated = data.count > maxTextBytes
        let slice = truncated ? data.prefix(maxTextBytes) : data
        let candidates: [(String.Encoding, String)] = [
            (.utf8, "UTF-8"),
            (gb18030, "GB18030"),
            (.utf16, "UTF-16"),
            (.utf16LittleEndian, "UTF-16 LE"),
            (.utf16BigEndian, "UTF-16 BE"),
            (.isoLatin1, "Latin-1")
        ]
        for (enc, label) in candidates {
            if let s = String(data: slice, encoding: enc), !s.contains("\u{0}") {
                return (s, label, truncated)
            }
        }
        return nil
    }

    /// 目录里所有能当图片打开的文件（按文件名排序）。
    static func images(in folder: URL) -> [URL] {
        let exts: Set<String> = ["png", "jpg", "jpeg", "heic", "gif", "webp", "tiff", "bmp", "svg"]
        let items = (try? FileManager.default.contentsOfDirectory(
            at: folder,
            includingPropertiesForKeys: nil,
            options: [.skipsHiddenFiles]
        )) ?? []
        return items
            .filter { exts.contains($0.pathExtension.lowercased()) }
            .sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
    }

    static func isImage(_ url: URL) -> Bool {
        ["png", "jpg", "jpeg", "heic", "gif", "webp", "tiff", "bmp", "svg"]
            .contains(url.pathExtension.lowercased())
    }

    static func isText(_ url: URL) -> Bool {
        let textExts: Set<String> = ["txt", "md", "markdown", "json", "log", "csv", "tsv",
                                     "swift", "rs", "py", "js", "ts", "html", "css", "yml", "yaml", "toml", "xml"]
        if textExts.contains(url.pathExtension.lowercased()) { return true }
        return url.pathExtension.isEmpty
    }
}

// MARK: - 系统面板

enum OpenPanel {
    static func text(completion: @escaping (URL?) -> Void) {
        let panel = NSOpenPanel()
        panel.title = "打开文本"
        panel.message = "选择要阅读的文本文件（txt / md / json / 代码等），自动识别 UTF-8 与 GB18030"
        panel.prompt = "打开"
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.begin { resp in
            completion(resp == .OK ? panel.url : nil)
        }
    }

    /// 选图片：可多选，也可选文件夹（取其中所有图片）。
    static func images(completion: @escaping ([URL], Int) -> Void) {
        let panel = NSOpenPanel()
        panel.title = "打开图片"
        panel.message = "选择一张或多张图片，也可以直接选一个文件夹"
        panel.prompt = "打开"
        panel.canChooseFiles = true
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = true
        panel.allowedContentTypes = [.image, .folder]
        panel.begin { resp in
            guard resp == .OK else { return }
            var urls: [URL] = []
            for item in panel.urls {
                var isDir: ObjCBool = false
                if FileManager.default.fileExists(atPath: item.path, isDirectory: &isDir), isDir.boolValue {
                    urls.append(contentsOf: FileRead.images(in: item))
                } else {
                    urls.append(item)
                }
            }
            var seen = Set<String>()
            let unique = urls.filter { seen.insert($0.path).inserted }
            completion(unique, 0)
        }
    }
}

// MARK: - 文本阅读

/// 阅读器正文：排版、字号、行距、编码提示都在这里；页面内嵌与弹窗共用。
struct TextReaderView: View {
    @Environment(\.colorScheme) private var scheme
    let url: URL
    /// 顶部是否显示「换文件」按钮（弹窗里用）。
    var onOpenOther: (() -> Void)? = nil

    @State private var body_: (text: String, encoding: String, truncated: Bool)?
    @State private var failed = false
    @State private var fontSize: Double = 15
    @State private var lineSpacing: Double = 6

    var body: some View {
        VStack(spacing: 0) {
            toolbar

            Rectangle().fill(Palette.hairline).frame(height: 1)

            if failed {
                VStack(spacing: 8) {
                    Icon.book.body(size: 30).foregroundStyle(.quaternary)
                    Text("这个文件读不出来").font(.system(size: 12.5, weight: .medium))
                    Text("可能不是文本文件，或编码不在 UTF-8 / GB18030 / UTF-16 之内。")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                    Button("换一个文件") { onOpenOther?() }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .opacity(onOpenOther == nil ? 0 : 1)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if let loaded = body_ {
                ScrollView {
                    VStack(alignment: .leading, spacing: 0) {
                        if loaded.truncated {
                            Text("文件超过 8 MB，只读取了前半部分。")
                                .font(.system(size: 10.5))
                                .foregroundStyle(Palette.warn)
                                .padding(.bottom, 8)
                        }
                        Text(displayText(loaded.text))
                            .font(.system(size: fontSize))
                            .lineSpacing(lineSpacing)
                            .textSelection(.enabled)
                            .frame(maxWidth: 720, alignment: .leading)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .frame(maxWidth: .infinity, alignment: .center)
                    .padding(.horizontal, 26)
                    .padding(.vertical, 18)
                }.scrollIndicators(.hidden)
            } else {
                ProgressView().controlSize(.small)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .background(Palette.content(scheme))
        .task(id: url) { load() }
    }

    private var toolbar: some View {
        HStack(spacing: 10) {
            Icon.book.body(size: 14).foregroundStyle(Palette.accent)
            VStack(alignment: .leading, spacing: 1) {
                Text(url.lastPathComponent)
                    .font(.system(size: 12, weight: .medium))
                    .lineLimit(1)
                HStack(spacing: 6) {
                    Text(pathLabel).lineLimit(1)
                    if let enc = body_?.encoding {
                        Text(enc)
                            .padding(.horizontal, 4)
                            .padding(.vertical, 0.5)
                            .background(Capsule().fill(Color.primary.opacity(0.06)))
                    }
                }
                .font(.system(size: 9.5))
                .foregroundStyle(.tertiary)
            }

            Spacer(minLength: 6)

            HStack(spacing: 5) {
                Text("字号")
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
                Slider(value: $fontSize, in: 11...26, step: 1)
                    .frame(width: 78)
                Text("\(Int(fontSize))")
                    .font(.system(size: 10, design: .monospaced))
                    .foregroundStyle(.secondary)
                    .frame(width: 15, alignment: .trailing)
            }
            .help("正文字号 \(Int(fontSize)) pt")

            HStack(spacing: 5) {
                Text("行距")
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
                Slider(value: $lineSpacing, in: 0...16, step: 1)
                    .frame(width: 64)
                Text("\(Int(lineSpacing))")
                    .font(.system(size: 10, design: .monospaced))
                    .foregroundStyle(.secondary)
                    .frame(width: 15, alignment: .trailing)
            }
            .help("行间距 \(Int(lineSpacing)) pt")

            if let onOpenOther {
                Button("换文件") { onOpenOther() }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 9)
    }

    private var pathLabel: String {
        url.deletingLastPathComponent().path.replacingOccurrences(
            of: NSHomeDirectory(), with: "~"
        )
    }

    private func displayText(_ s: String) -> String {
        if s.count <= FileRead.maxDisplayChars { return s }
        let cut = s.index(s.startIndex, offsetBy: FileRead.maxDisplayChars)
        return String(s[..<cut]) + "\n\n—— 已显示前 \(FileRead.maxDisplayChars / 1000) 千字符，其余请用外部编辑器打开 ——"
    }

    private func load() {
        failed = false
        body_ = nil
        if let loaded = FileRead.text(at: url) {
            body_ = loaded
        } else {
            failed = true
        }
    }
}

// MARK: - 图片查看

/// 看图器：滚轮/捏合缩放、拖拽平移、左右翻页、缩略条。
struct ImageCanvasView: View {
    let urls: [URL]
    @Binding var index: Int

    @State private var image: NSImage?
    @State private var zoom: CGFloat = 1
    @State private var lastZoom: CGFloat = 1
    @State private var offset: CGSize = .zero
    @State private var lastOffset: CGSize = .zero
    @State private var loadError = ""

    var body: some View {
        VStack(spacing: 0) {
            canvas
            if urls.count > 1 { filmstrip }
        }
        .task(id: index) { loadImage() }
        .onKeyPress(.leftArrow) { step(-1); return .handled }
        .onKeyPress(.rightArrow) { step(1); return .handled }
        .onKeyPress(.init("0")) { resetZoom(); return .handled }
    }

    private var canvas: some View {
        GeometryReader { geo in
            ZStack {
                Color.black.opacity(0.94)

                if let img = image {
                    Image(nsImage: img)
                        .resizable()
                        .interpolation(.high)
                        .aspectRatio(contentMode: .fit)
                        .frame(width: geo.size.width, height: geo.size.height)
                        .scaleEffect(zoom)
                        .offset(offset)
                        .gesture(
                            DragGesture()
                                .onChanged { v in
                                    guard zoom > 1 else { return }
                                    offset = CGSize(width: lastOffset.width + v.translation.width,
                                                    height: lastOffset.height + v.translation.height)
                                }
                                .onEnded { _ in lastOffset = offset }
                        )
                        .gesture(
                            MagnificationGesture()
                                .onChanged { v in zoom = clamp(lastZoom * v) }
                                .onEnded { _ in lastZoom = zoom }
                        )
                        .onTapGesture(count: 2) {
                            withAnimation(Motion.snap) {
                                zoom = zoom > 1.2 ? 1 : 2.4
                                lastZoom = zoom
                                if zoom == 1 { offset = .zero; lastOffset = .zero }
                            }
                        }
                } else if !loadError.isEmpty {
                    VStack(spacing: 6) {
                        Icon.photo.body(size: 30).foregroundStyle(.white.opacity(0.5))
                        Text(loadError).font(.system(size: 11.5)).foregroundStyle(.white.opacity(0.7))
                    }
                } else {
                    ProgressView().controlSize(.small).tint(.white)
                }

                // 左右翻页热区
                if urls.count > 1 {
                    HStack {
                        pageButton(-1)
                        Spacer()
                        pageButton(1)
                    }
                    .padding(.horizontal, 10)
                }
            }
            .frame(width: geo.size.width, height: geo.size.height)
            .clipped()
        }
        .overlay(alignment: .bottomTrailing) { zoomBadge }
    }

    private func pageButton(_ delta: Int) -> some View {
        let enabled = index + delta >= 0 && index + delta < urls.count
        return Button { step(delta) } label: {
            (delta < 0 ? Icon.back : Icon.chevron).body(size: 15)
                .foregroundStyle(.white.opacity(enabled ? 0.9 : 0.25))
                .frame(width: 34, height: 34)
                .background(Circle().fill(Color.black.opacity(0.35)))
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
        .opacity(urls.count > 1 ? 1 : 0)
    }

    private var zoomBadge: some View {
        Text("\(Int(zoom * 100))%")
            .font(.system(size: 10, weight: .medium, design: .rounded))
            .foregroundStyle(.white.opacity(0.9))
            .padding(.horizontal, 7)
            .padding(.vertical, 3)
            .background(Capsule().fill(Color.black.opacity(0.45)))
            .padding(10)
    }

    private var filmstrip: some View {
        ScrollViewReader { proxy in
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    ForEach(Array(urls.enumerated()), id: \.offset) { i, u in
                        Button {
                            index = i
                            resetZoom()
                        } label: {
                            Group {
                                if let thumb = NSImage(contentsOf: u) {
                                    Image(nsImage: thumb).resizable().aspectRatio(contentMode: .fill)
                                } else {
                                    Color.white.opacity(0.1)
                                }
                            }
                            .frame(width: 54, height: 40)
                            .clipShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
                            .overlay(
                                RoundedRectangle(cornerRadius: 5, style: .continuous)
                                    .strokeBorder(i == index ? Color.white.opacity(0.95) : Color.white.opacity(0.12),
                                                  lineWidth: i == index ? 2 : 1)
                            )
                        }
                        .buttonStyle(.plain)
                        .id(i)
                    }
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 8)
            }.scrollIndicators(.hidden)
            .background(Color.black.opacity(0.94))
            .onChange(of: index) { _, new in
                withAnimation(Motion.soft) { proxy.scrollTo(new, anchor: .center) }
            }
        }
    }

    private func clamp(_ v: CGFloat) -> CGFloat { min(max(v, 0.4), 8) }

    private func resetZoom() {
        withAnimation(Motion.snap) {
            zoom = 1; lastZoom = 1
            offset = .zero; lastOffset = .zero
        }
    }

    private func step(_ delta: Int) {
        let next = index + delta
        guard next >= 0, next < urls.count else { return }
        index = next
        resetZoom()
    }

    private func loadImage() {
        guard index >= 0, index < urls.count else { return }
        image = nil
        loadError = ""
        if let img = NSImage(contentsOf: urls[index]) {
            image = img
        } else {
            loadError = "这张图打不开：\(urls[index].lastPathComponent)"
        }
    }
}

// MARK: - 弹窗容器

struct ViewerSheet: View {
    let request: ViewerRequest
    var onClose: () -> Void

    @Environment(\.colorScheme) private var scheme
    @State private var imageIndex = 0

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                switch request {
                case .image(_, _):
                    Text("看图").font(.system(size: 12.5, weight: .semibold))
                case .text:
                    Text("阅读").font(.system(size: 12.5, weight: .semibold))
                }
                Spacer()
                Button { onClose() } label: {
                    Icon.close.body(size: 11)
                        .foregroundStyle(.secondary)
                        .frame(width: 22, height: 22)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .keyboardShortcut(.cancelAction)
                .help("关闭")
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 9)

            Rectangle().fill(Palette.hairline).frame(height: 1)

            switch request {
            case .image(let urls, let start):
                ImageCanvasView(urls: urls, index: $imageIndex)
                    .onAppear { imageIndex = min(max(start, 0), max(urls.count - 1, 0)) }
            case .text(let url):
                TextReaderView(url: url)
            }
        }
        .frame(minWidth: 720, minHeight: 520)
        .background(Palette.content(scheme))
    }
}
