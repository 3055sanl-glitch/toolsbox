import SwiftUI
import AppKit

// MARK: - 便签里能写什么
//
// 便签正文仍是一段纯文本（`Memo.text`），好处是：老数据零迁移、搜索/复制/备份
// 全部还能用。语法只有六样，够日常记事，又不用引入一整块富文本引擎：
//
//   **加粗**              → 行内加粗
//   1. 第一项 / 2. 第二项  → 有序列表（渲染时按顺序自动重排号）
//   - 一条                → 无序列表
//   | 表头 | 表头 |        → 表格（第二行是 |---| 分隔）
//   ![图片](asset:ID)      → 图片（附件落在 memos/assets/）
//
// 解析是逐行的、容错的：认不出的行原样当段落显示，不会因为一个星号没配对就整段丢失。

// MARK: - 附件

/// 便签附件（插入的图片 / 手绘）。按内容 UID 落盘，便签正文里只存一个 token。
enum MemoAssets {
    static var directory: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support")
        let dir = base.appendingPathComponent("cn.workbench.swift/memos/assets", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    /// 存一段 PNG 数据，返回便签里引用的 ID。
    @discardableResult
    static func savePNG(_ data: Data) -> String? {
        let id = UUID().uuidString
        let url = directory.appendingPathComponent(id).appendingPathExtension("png")
        do {
            try data.write(to: url, options: .atomic)
            return id
        } catch {
            return nil
        }
    }

    static func url(for id: String) -> URL? {
        let url = directory.appendingPathComponent(id).appendingPathExtension("png")
        return FileManager.default.fileExists(atPath: url.path) ? url : nil
    }

    static func image(for id: String) -> NSImage? {
        guard let url = url(for: id) else { return nil }
        return NSImage(contentsOf: url)
    }

    /// 清理没有任何便签引用的附件（删除/改写便签后调用）。
    static func prune(keeping ids: Set<String>) {
        let fm = FileManager.default
        guard let files = try? fm.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil) else { return }
        for file in files {
            let id = file.deletingPathExtension().lastPathComponent
            if !ids.contains(id) { try? fm.removeItem(at: file) }
        }
    }
}

// MARK: - 解析

enum MemoBlock: Identifiable {
    case paragraph(String)
    case numbered(Int, String)
    case bullet(String)
    case table(header: [String], rows: [[String]])
    case image(String)

    var id: String {
        switch self {
        case .paragraph(let t): return "p-\(t.hashValue)"
        case .numbered(let n, let t): return "n-\(n)-\(t.hashValue)"
        case .bullet(let t): return "b-\(t.hashValue)"
        case .table(let h, let r): return "t-\(h.joined().hashValue)-\(r.count)"
        case .image(let id): return "i-\(id)"
        }
    }
}

enum MemoParser {
    /// 逐行解析。表格靠「连续以 | 开头的行」聚合，其余行一条一块。
    static func blocks(_ text: String) -> [MemoBlock] {
        var out: [MemoBlock] = []
        let lines = text.components(separatedBy: .newlines)
        var i = 0
        var listNo = 0
        while i < lines.count {
            let raw = lines[i]
            let line = raw.trimmingCharacters(in: .whitespaces)

            if line.isEmpty {
                listNo = 0
                i += 1
                continue
            }

            // 图片 token：整行只有一个 token 才当图，段落里出现就按原文显示。
            if let asset = imageToken(line) {
                out.append(.image(asset))
                i += 1
                continue
            }

            // 表格：当前行以 | 开头且下一行是分隔符
            if line.hasPrefix("|"), i + 1 < lines.count,
               isSeparator(lines[i + 1].trimmingCharacters(in: .whitespaces)) {
                var header = cells(line)
                var rows: [[String]] = []
                i += 2
                while i < lines.count {
                    let next = lines[i].trimmingCharacters(in: .whitespaces)
                    guard next.hasPrefix("|") else { break }
                    if !isSeparator(next) { rows.append(cells(next)) }
                    i += 1
                }
                if header.isEmpty { header = ["", ""] }
                out.append(.table(header: header, rows: rows))
                continue
            }

            // 有序列表：1. / 1) / 1、
            if let (_, body) = orderedItem(line) {
                listNo += 1
                out.append(.numbered(listNo, body))
                i += 1
                continue
            }

            if line.hasPrefix("- ") || line.hasPrefix("• ") {
                out.append(.bullet(String(line.dropFirst(2))))
                i += 1
                continue
            }

            listNo = 0
            out.append(.paragraph(line))
            i += 1
        }
        return out
    }

    /// 一段文本切成「普通 / 加粗」片段。
    /// `**` 必须成对出现；落单时整段按普通文本处理，宁可不加粗也不吐出星号。
    static func inline(_ text: String) -> [(text: String, bold: Bool)] {
        guard text.contains("**") else { return [(text, false)] }
        let marks = text.components(separatedBy: "**").count - 1
        guard marks >= 2, marks % 2 == 0 else { return [(text, false)] }
        var out: [(String, Bool)] = []
        var bold = false
        for chunk in text.components(separatedBy: "**") {
            if !chunk.isEmpty { out.append((chunk, bold)) }
            bold.toggle()
        }
        return out
    }

    /// 便签涉及的全部附件 ID（清理孤立文件时用）。
    static func assetIDs(in text: String) -> Set<String> {
        var out = Set<String>()
        for line in text.components(separatedBy: .newlines) {
            if let id = imageToken(line.trimmingCharacters(in: .whitespaces)) { out.insert(id) }
        }
        return out
    }

    /// 卡片预览用的纯文本（去掉标记，图片变成占位说明）。
    static func plainText(_ text: String, limit: Int = 220) -> String {
        var parts: [String] = []
        for block in blocks(text) {
            switch block {
            case .paragraph(let t): parts.append(t.replacingOccurrences(of: "**", with: ""))
            case .numbered(_, let t): parts.append(t.replacingOccurrences(of: "**", with: ""))
            case .bullet(let t): parts.append(t.replacingOccurrences(of: "**", with: ""))
            case .table: parts.append("[表格]")
            case .image: parts.append("[图片]")
            }
            if parts.joined(separator: " ").count > limit { break }
        }
        let joined = parts.joined(separator: "\n")
        return joined.count > limit ? String(joined.prefix(limit)) : joined
    }

    // MARK: 私有

    private static func imageToken(_ line: String) -> String? {
        guard line.hasPrefix("!["), line.hasSuffix(")"), let range = line.range(of: "](asset:") else { return nil }
        let id = line[range.upperBound...].dropLast()
        return id.isEmpty ? nil : String(id)
    }

    private static func isSeparator(_ line: String) -> Bool {
        guard line.hasPrefix("|") else { return false }
        let set = Set(line.filter { !$0.isWhitespace })
        return !set.isEmpty && set.isSubset(of: Set("|-:"))
    }

    private static func cells(_ line: String) -> [String] {
        var s = line
        if s.hasPrefix("|") { s.removeFirst() }
        if s.hasSuffix("|") { s.removeLast() }
        return s.components(separatedBy: "|").map {
            $0.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: "**", with: "")
        }
    }

    private static func orderedItem(_ line: String) -> (Int, String)? {
        guard let re = try? NSRegularExpression(pattern: "^(\\d{1,3})[.、)]\\s*(.+)$") else { return nil }
        let range = NSRange(line.startIndex..., in: line)
        guard let m = re.firstMatch(in: line, range: range), m.numberOfRanges == 3,
              let nRange = Range(m.range(at: 1), in: line),
              let bodyRange = Range(m.range(at: 2), in: line) else { return nil }
        return (Int(line[nRange]) ?? 0, String(line[bodyRange]))
    }
}

// MARK: - 渲染

/// 便签正文的渲染视图。卡片预览（compact）与编辑器实时预览共用一套排版。
struct MemoRichText: View {
    let text: String
    var compact = false
    var foreground: Color = .primary
    /// 深色便签底上，图片也要跟着压亮度，避免刺眼。
    var dimImages = false

    private var blocks: [MemoBlock] { MemoParser.blocks(text) }

    var body: some View {
        VStack(alignment: .leading, spacing: compact ? 4 : 7) {
            ForEach(Array(blocks.prefix(compact ? 6 : 400).enumerated()), id: \.offset) { _, block in
                blockView(block)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder
    private func blockView(_ block: MemoBlock) -> some View {
        switch block {
        case .paragraph(let t):
            inlineText(t)
                .font(.system(size: compact ? 12 : 12.5))
                .lineLimit(compact ? 3 : nil)
                .fixedSize(horizontal: false, vertical: true)

        case .numbered(let n, let t):
            HStack(alignment: .firstTextBaseline, spacing: 5) {
                Text("\(n).")
                    .font(.system(size: compact ? 12 : 12.5, weight: .medium, design: .rounded))
                    .foregroundStyle(foreground.opacity(0.55))
                    .monospacedDigit()
                    .frame(minWidth: 14, alignment: .trailing)
                inlineText(t)
                    .font(.system(size: compact ? 12 : 12.5))
                    .lineLimit(compact ? 2 : nil)
                    .fixedSize(horizontal: false, vertical: true)
            }

        case .bullet(let t):
            HStack(alignment: .firstTextBaseline, spacing: 5) {
                Text("•")
                    .font(.system(size: compact ? 12 : 12.5))
                    .foregroundStyle(foreground.opacity(0.55))
                inlineText(t)
                    .font(.system(size: compact ? 12 : 12.5))
                    .lineLimit(compact ? 2 : nil)
                    .fixedSize(horizontal: false, vertical: true)
            }

        case .table(let header, let rows):
            tableGrid(header: header, rows: compact ? Array(rows.prefix(2)) : rows)

        case .image(let id):
            if let image = MemoAssets.image(for: id) {
                Image(nsImage: image)
                    .resizable()
                    .interpolation(.high)
                    .aspectRatio(contentMode: .fit)
                    .frame(maxWidth: .infinity, maxHeight: compact ? 120 : 360, alignment: .leading)
                    .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .strokeBorder(Color.primary.opacity(0.08), lineWidth: 1))
                    .opacity(dimImages ? 0.92 : 1)
            } else {
                HStack(spacing: 4) {
                    Image(systemName: "photo.badge.exclamationmark").font(.system(size: 10))
                    Text("图片已丢失").font(.system(size: 10))
                }
                .foregroundStyle(foreground.opacity(0.45))
            }
        }
    }

    private func inlineText(_ text: String) -> Text {
        MemoParser.inline(text).reduce(Text("")) { partial, piece in
            partial + Text(piece.text).fontWeight(piece.bold ? .bold : .regular)
        }
        .foregroundColor(foreground)
    }

    private func tableGrid(header: [String], rows: [[String]]) -> some View {
        let columns = max(header.count, rows.map(\.count).max() ?? 0, 1)
        return VStack(spacing: 0) {
            HStack(spacing: 0) {
                ForEach(0..<columns, id: \.self) { c in
                    Text(c < header.count ? header[c] : "")
                        .font(.system(size: compact ? 10 : 10.5, weight: .semibold))
                        .foregroundStyle(foreground.opacity(0.85))
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 6)
                        .padding(.vertical, compact ? 3 : 4)
                }
            }
            .background(foreground.opacity(0.06))

            ForEach(Array(rows.enumerated()), id: \.offset) { _, row in
                Rectangle().fill(foreground.opacity(0.07)).frame(height: 1)
                HStack(spacing: 0) {
                    ForEach(0..<columns, id: \.self) { c in
                        Text(c < row.count ? row[c] : "")
                            .font(.system(size: compact ? 10 : 10.5))
                            .foregroundStyle(foreground.opacity(0.78))
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.horizontal, 6)
                            .padding(.vertical, compact ? 3 : 4)
                    }
                }
            }
        }
        .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous)
            .strokeBorder(foreground.opacity(0.12), lineWidth: 1))
        .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
    }
}

// MARK: - 带插入能力的文本编辑框

/// 包一层 NSTextView：SwiftUI 的 TextEditor 拿不到光标位置，工具栏就插不进去。
/// 这里只暴露三件事：绑定正文、插入片段、对选中文字加粗。
@MainActor
final class MemoTextController: ObservableObject {
    weak var textView: NSTextView?
    var onChange: ((String) -> Void)?

    func focus() {
        guard let tv = textView else { return }
        tv.window?.makeFirstResponder(tv)
    }

    /// 在光标处插入；snippet 里含 `|` 时把光标停在那儿（`|` 本身不写进正文）。
    func insert(_ snippet: String) {
        guard let tv = textView else { return }
        let marker: Character = "|"
        guard let cut = snippet.firstIndex(of: marker) else {
            tv.insertText(snippet, replacementRange: tv.selectedRange())
            onChange?(tv.string)
            return
        }
        let head = String(snippet[..<cut])
        let tail = String(snippet[snippet.index(after: cut)...])
        tv.insertText(head, replacementRange: tv.selectedRange())
        let caret = tv.selectedRange().location
        if !tail.isEmpty {
            tv.insertText(tail, replacementRange: NSRange(location: caret, length: 0))
        }
        tv.setSelectedRange(NSRange(location: caret, length: 0))
        onChange?(tv.string)
    }

    /// 选中文字两侧包一层（加粗）。
    func wrap(_ prefix: String, _ suffix: String, placeholder: String) {
        guard let tv = textView else { return }
        let range = tv.selectedRange()
        let current = tv.string as NSString
        if range.length > 0 {
            let picked = current.substring(with: range)
            let replaced = prefix + picked + suffix
            tv.insertText(replaced, replacementRange: range)
        } else {
            let replaced = prefix + placeholder + suffix
            tv.insertText(replaced, replacementRange: range)
            tv.setSelectedRange(NSRange(location: range.location + prefix.utf16.count,
                                        length: placeholder.utf16.count))
        }
        onChange?(tv.string)
    }

    /// 当前行行首插入前缀（序号）。
    func prefixLine(_ prefix: String) {
        guard let tv = textView else { return }
        let ns = tv.string as NSString
        let sel = tv.selectedRange()
        var lineStart = 0
        ns.getLineStart(&lineStart, end: nil, contentsEnd: nil, for: NSRange(location: sel.location, length: 0))
        tv.setSelectedRange(NSRange(location: lineStart, length: 0))
        tv.insertText(prefix, replacementRange: NSRange(location: lineStart, length: 0))
        onChange?(tv.string)
    }
}

struct MemoTextView: NSViewRepresentable {
    @Binding var text: String
    let controller: MemoTextController

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSTextView.scrollableTextView()
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        guard let tv = scroll.documentView as? NSTextView else { return scroll }
        tv.delegate = context.coordinator
        tv.isRichText = false
        tv.allowsUndo = true
        tv.drawsBackground = false
        tv.font = .systemFont(ofSize: 13)
        tv.textContainerInset = NSSize(width: 6, height: 8)
        tv.string = text
        tv.autoresizingMask = [.width]
        controller.textView = tv
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        guard let tv = scroll.documentView as? NSTextView else { return }
        controller.textView = tv
        if tv.string != text, tv.window?.firstResponder !== tv {
            tv.string = text
        }
    }

    final class Coordinator: NSObject, NSTextViewDelegate {
        private let parent: MemoTextView
        init(_ parent: MemoTextView) { self.parent = parent }

        func textDidChange(_ notification: Notification) {
            guard let tv = notification.object as? NSTextView else { return }
            parent.text = tv.string
            parent.controller.onChange?(tv.string)
        }
    }
}

// MARK: - 手绘

/// 便签里的「画一笔」：一块白板 + 三档笔迹粗细 + 橡皮/撤销。
/// 确认时用 ImageRenderer 导出 PNG，落到 memos/assets/，正文里只留一个 token。
struct MemoDrawSheet: View {
    var onDone: (Data) -> Void

    @Environment(\.dismiss) private var dismiss

    private struct Stroke: Identifiable {
        let id = UUID()
        var color: Color
        var width: CGFloat
        var points: [CGPoint]
    }

    @State private var strokes: [Stroke] = []
    @State private var current: Stroke?
    @State private var penColor: Color = .black
    @State private var penWidth: CGFloat = 3

    private let colors: [(Color, String)] = [(.black, "墨黑"), (Color(red: 0.75, green: 0.16, blue: 0.16), "朱红"),
                                            (Color(red: 0.13, green: 0.36, blue: 0.70), "靛蓝")]

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                Text("手绘").font(.system(size: 15, weight: .semibold))
                Text("拖动即可画，插入后是便签里的一张图").font(.system(size: 10.5)).foregroundStyle(.secondary)
                Spacer()
            }

            HStack(spacing: 10) {
                ForEach(colors.indices, id: \.self) { i in
                    Button { penColor = colors[i].0 } label: {
                        Circle()
                            .fill(colors[i].0)
                            .frame(width: 16, height: 16)
                            .overlay(Circle().strokeBorder(penColor == colors[i].0 ? Color.accentColor : Color.clear, lineWidth: 2))
                    }
                    .buttonStyle(.plain)
                    .help(colors[i].1)
                }
                Divider().frame(height: 12)
                ForEach([2.0, 3.5, 6.0], id: \.self) { w in
                    Button { penWidth = CGFloat(w) } label: {
                        Circle()
                            .fill(Color.primary.opacity(penWidth == CGFloat(w) ? 0.85 : 0.3))
                            .frame(width: CGFloat(w) + 5, height: CGFloat(w) + 5)
                            .frame(width: 20, height: 20)
                    }
                    .buttonStyle(.plain)
                    .help("笔迹 \(Int(w)) pt")
                }
                Spacer()
                Button("撤销") { if !strokes.isEmpty { strokes.removeLast() } }
                    .buttonStyle(.bordered).controlSize(.small)
                    .disabled(strokes.isEmpty)
                Button("清空") { strokes.removeAll() }
                    .buttonStyle(.bordered).controlSize(.small)
                    .disabled(strokes.isEmpty)
            }

            board
                .frame(width: 620, height: 340)
                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(Color.primary.opacity(0.12), lineWidth: 1))

            HStack {
                Text("\(strokes.count) 笔").font(.system(size: 10.5)).foregroundStyle(.tertiary)
                Spacer()
                Button("取消") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("插入便签") { export() }
                    .keyboardShortcut(.defaultAction)
                    .buttonStyle(.borderedProminent)
                    .disabled(strokes.isEmpty)
            }
        }
        .padding(18)
    }

    private var board: some View {
        Canvas { ctx, _ in
            for s in strokes { draw(s, in: &ctx) }
            if let c = current { draw(c, in: &ctx) }
        }
        .background(Color.white)
        .gesture(
            DragGesture(minimumDistance: 0, coordinateSpace: .local)
                .onChanged { v in
                    if current == nil {
                        current = Stroke(color: penColor, width: penWidth, points: [v.location])
                    } else {
                        current?.points.append(v.location)
                    }
                }
                .onEnded { _ in
                    if let c = current, c.points.count > 1 { strokes.append(c) }
                    current = nil
                }
        )
    }

    private func draw(_ s: Stroke, in ctx: inout GraphicsContext) {
        guard let first = s.points.first else { return }
        var path = Path()
        path.move(to: first)
        for p in s.points.dropFirst() { path.addLine(to: p) }
        ctx.stroke(path, with: .color(s.color),
                   style: StrokeStyle(lineWidth: s.width, lineCap: .round, lineJoin: .round))
    }

    private func export() {
        let content = board
            .frame(width: 620, height: 340)
            .background(Color.white)
        let renderer = ImageRenderer(content: content)
        renderer.scale = 2
        guard let image = renderer.nsImage,
              let tiff = image.tiffRepresentation,
              let rep = NSBitmapImageRep(data: tiff),
              let png = rep.representation(using: .png, properties: [:]) else { return }
        onDone(png)
        dismiss()
    }
}

extension NSImage {
    /// 便签插入图片时统一转 PNG（HEIC / TIFF 也能进便签，渲染端只认 PNG）。
    var pngPayload: Data? {
        guard let tiff = tiffRepresentation, let rep = NSBitmapImageRep(data: tiff) else { return nil }
        return rep.representation(using: .png, properties: [:])
    }
}
