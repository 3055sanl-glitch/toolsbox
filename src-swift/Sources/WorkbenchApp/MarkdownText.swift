import SwiftUI
import Foundation

// MARK: - Markdown 渲染（AI 回复）
//
// 只做「聊天里会用到的那一部分」Markdown，不追求 CommonMark 全量：
//   块级：标题 / 段落 / 有序·无序列表 / 代码块 / 引用 / 分割线 / 表格
//   行内：**粗体** *斜体* `代码` [链接](url)
//
// 两条刻意的取舍：
//   1. 段落里的单个换行保留成换行（聊天里模型经常用换行分点，按 CommonMark 会挤成一段）；
//   2. 流式输出时常见「代码块还没闭合」，这里把未闭合的 ``` 一直到结尾都当代码块，
//      这样半截文本不会闪成正文再跳回代码。

enum MarkdownBlock {
    case heading(level: Int, text: String)
    case paragraph(String)
    case bullets([String])
    case ordered([(Int, String)])
    case code(language: String, body: String)
    case quote(String)
    case rule
    case table(header: [String], rows: [[String]])
}

enum MarkdownParser {
    static func blocks(_ text: String) -> [MarkdownBlock] {
        var out: [MarkdownBlock] = []
        let lines = text.components(separatedBy: .newlines)
        var i = 0
        while i < lines.count {
            let line = lines[i]
            let trimmed = line.trimmingCharacters(in: .whitespaces)

            if trimmed.isEmpty { i += 1; continue }

            // 代码块：```lang … ```
            if trimmed.hasPrefix("```") {
                let lang = String(trimmed.dropFirst(3)).trimmingCharacters(in: .whitespaces)
                var body: [String] = []
                i += 1
                while i < lines.count {
                    if lines[i].trimmingCharacters(in: .whitespaces).hasPrefix("```") { i += 1; break }
                    body.append(lines[i])
                    i += 1
                }
                out.append(.code(language: lang, body: body.joined(separator: "\n")))
                continue
            }

            // 标题
            if let heading = parseHeading(trimmed) {
                out.append(heading)
                i += 1
                continue
            }

            // 分割线
            if isRule(trimmed) {
                out.append(.rule)
                i += 1
                continue
            }

            // 表格：本行以 | 开头（或以 | 结尾）且下一行是分隔行
            if trimmed.contains("|"), i + 1 < lines.count,
               isTableSeparator(lines[i + 1].trimmingCharacters(in: .whitespaces)) {
                let header = cells(trimmed)
                var rows: [[String]] = []
                i += 2
                while i < lines.count {
                    let next = lines[i].trimmingCharacters(in: .whitespaces)
                    guard next.contains("|"), !next.isEmpty else { break }
                    if !isTableSeparator(next) { rows.append(cells(next)) }
                    i += 1
                }
                out.append(.table(header: header, rows: rows))
                continue
            }

            // 引用：连续的 > 行合成一段
            if trimmed.hasPrefix(">") {
                var body: [String] = []
                while i < lines.count {
                    let cur = lines[i].trimmingCharacters(in: .whitespaces)
                    guard cur.hasPrefix(">") else { break }
                    body.append(String(cur.dropFirst()).trimmingCharacters(in: .whitespaces))
                    i += 1
                }
                out.append(.quote(body.joined(separator: "\n")))
                continue
            }

            // 无序列表
            if let first = bulletBody(trimmed) {
                var items: [String] = [first]
                i += 1
                var pending = ""
                while i < lines.count {
                    let cur = lines[i]
                    let t = cur.trimmingCharacters(in: .whitespaces)
                    if t.isEmpty { break }
                    if let b = bulletBody(t) {
                        if !pending.isEmpty { items[items.count - 1] += "\n" + pending; pending = "" }
                        items.append(b)
                        i += 1
                        continue
                    }
                    // 缩进的续行并进上一条
                    if cur.hasPrefix("  ") || cur.hasPrefix("\t") {
                        pending = pending.isEmpty ? t : pending + "\n" + t
                        i += 1
                        continue
                    }
                    break
                }
                if !pending.isEmpty, !items.isEmpty { items[items.count - 1] += "\n" + pending }
                out.append(.bullets(items))
                continue
            }

            // 有序列表
            if let (no, body) = orderedBody(trimmed) {
                var items: [(Int, String)] = [(no, body)]
                i += 1
                while i < lines.count {
                    let t = lines[i].trimmingCharacters(in: .whitespaces)
                    if t.isEmpty { break }
                    if let (n, b) = orderedBody(t) {
                        items.append((n, b))
                        i += 1
                        continue
                    }
                    if lines[i].hasPrefix("  ") || lines[i].hasPrefix("\t") {
                        items[items.count - 1].1 += "\n" + t
                        i += 1
                        continue
                    }
                    break
                }
                out.append(.ordered(items))
                continue
            }

            // 普通段落：吃到空行或下一个块开始
            var para: [String] = [trimmed]
            i += 1
            while i < lines.count {
                let raw = lines[i]
                let t = raw.trimmingCharacters(in: .whitespaces)
                if t.isEmpty { break }
                if t.hasPrefix("```") || parseHeading(t) != nil || isRule(t)
                    || (t.hasPrefix(">")) || bulletBody(t) != nil || orderedBody(t) != nil {
                    break
                }
                para.append(t)
                i += 1
            }
            out.append(.paragraph(para.joined(separator: "\n")))
        }
        return out
    }

    // MARK: 小工具

    private static func parseHeading(_ line: String) -> MarkdownBlock? {
        guard line.hasPrefix("#") else { return nil }
        let hashes = line.prefix { $0 == "#" }
        guard hashes.count <= 6 else { return nil }
        let rest = line.dropFirst(hashes.count)
        guard rest.hasPrefix(" ") else { return nil }
        return .heading(level: hashes.count, text: rest.trimmingCharacters(in: .whitespaces))
    }

    private static func isRule(_ line: String) -> Bool {
        let stripped = line.replacingOccurrences(of: " ", with: "")
        guard stripped.count >= 3 else { return false }
        return stripped.allSatisfy { $0 == "-" } || stripped.allSatisfy { $0 == "*" }
            || stripped.allSatisfy { $0 == "_" }
    }

    private static func bulletBody(_ line: String) -> String? {
        for mark in ["- ", "* ", "+ ", "• "] where line.hasPrefix(mark) {
            return String(line.dropFirst(mark.count))
        }
        return nil
    }

    private static func orderedBody(_ line: String) -> (Int, String)? {
        var digits = ""
        var idx = line.startIndex
        while idx < line.endIndex, line[idx].isNumber {
            digits.append(line[idx])
            idx = line.index(after: idx)
        }
        guard !digits.isEmpty, let no = Int(digits), idx < line.endIndex else { return nil }
        let sep = line[idx]
        guard sep == "." || sep == ")" || sep == "、" else { return nil }
        var body = String(line[line.index(after: idx)...])
        if body.hasPrefix(" ") { body.removeFirst() }
        return (no, body.trimmingCharacters(in: .whitespaces))
    }

    private static func isTableSeparator(_ line: String) -> Bool {
        guard line.contains("-"), line.contains("|") else { return false }
        let allowed = Set("|-: ")
        return line.allSatisfy { allowed.contains($0) }
    }

    private static func cells(_ line: String) -> [String] {
        var body = line
        if body.hasPrefix("|") { body.removeFirst() }
        if body.hasSuffix("|") { body.removeLast() }
        return body.split(separator: "|", omittingEmptySubsequences: false)
            .map { $0.trimmingCharacters(in: .whitespaces) }
    }
}

// MARK: - 行内样式

enum InlineMarkdown {
    /// 行内只解析粗体/斜体/行内代码/链接；解析失败时退回纯文本，绝不让气泡变空。
    static func attributed(_ text: String, codeTint: Color) -> AttributedString {
        var attr: AttributedString
        if let parsed = try? AttributedString(
            markdown: text,
            options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)
        ) {
            attr = parsed
        } else {
            attr = AttributedString(text)
        }
        for run in attr.runs {
            guard let intent = run.inlinePresentationIntent else { continue }
            if intent.contains(.code) {
                attr[run.range].font = .system(size: 11.5, design: .monospaced)
                attr[run.range].backgroundColor = codeTint
            }
            if intent.contains(.stronglyEmphasized) {
                attr[run.range].inlinePresentationIntent = .stronglyEmphasized
            }
        }
        return attr
    }
}

// MARK: - 视图

/// AI 回复用的 Markdown 文本块。宽度由气泡决定，代码块按行折断而不横向滚动
/// （聊天窗口很窄，横向滚动在垂直滚动列表里抢手势）。
struct MarkdownText: View {
    let text: String
    var foreground: Color = .primary
    var accent: Color = Palette.accent

    private var codeFill: Color { Color.primary.opacity(0.06) }
    private var inlineCodeFill: Color { Color.primary.opacity(0.09) }

    var body: some View {
        let blocks = MarkdownParser.blocks(text)
        VStack(alignment: .leading, spacing: 8) {
            ForEach(Array(blocks.enumerated()), id: \.offset) { _, block in
                view(for: block)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .foregroundStyle(foreground)
    }

    @ViewBuilder
    private func view(for block: MarkdownBlock) -> some View {
        switch block {
        case .heading(let level, let text):
            Text(inline(text))
                .font(.system(size: headingSize(level), weight: .semibold))
                .padding(.top, level <= 2 ? 2 : 0)
                .fixedSize(horizontal: false, vertical: true)

        case .paragraph(let text):
            Text(inline(text))
                .font(.system(size: 13.5))
                .lineSpacing(2.5)
                .fixedSize(horizontal: false, vertical: true)

        case .bullets(let items):
            VStack(alignment: .leading, spacing: 4) {
                ForEach(Array(items.enumerated()), id: \.offset) { _, item in
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Circle()
                            .fill(foreground.opacity(0.35))
                            .frame(width: 3.5, height: 3.5)
                            .offset(y: -3)
                        Text(inline(item))
                            .font(.system(size: 13.5))
                            .lineSpacing(2)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }

        case .ordered(let items):
            VStack(alignment: .leading, spacing: 4) {
                ForEach(Array(items.enumerated()), id: \.offset) { _, item in
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Text("\(item.0).")
                            .font(.system(size: 12.5, weight: .medium, design: .rounded))
                            .foregroundStyle(foreground.opacity(0.55))
                            .monospacedDigit()
                            .frame(minWidth: 14, alignment: .trailing)
                        Text(inline(item.1))
                            .font(.system(size: 13.5))
                            .lineSpacing(2)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }

        case .code(let language, let body):
            VStack(alignment: .leading, spacing: 0) {
                if !language.isEmpty {
                    Text(language)
                        .font(.system(size: 9, weight: .medium))
                        .foregroundStyle(.tertiary)
                        .padding(.horizontal, 9)
                        .padding(.top, 6)
                }
                Text(body)
                    .font(.system(size: 11.5, design: .monospaced))
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 9)
                    .padding(.vertical, language.isEmpty ? 8 : 6)
            }
            .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(codeFill))
            .overlay(
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .strokeBorder(Color.primary.opacity(0.06), lineWidth: 1)
            )

        case .quote(let body):
            HStack(alignment: .top, spacing: 8) {
                RoundedRectangle(cornerRadius: 1.5, style: .continuous)
                    .fill(accent.opacity(0.45))
                    .frame(width: 2.5)
                Text(inline(body))
                    .font(.system(size: 12.5))
                    .foregroundStyle(foreground.opacity(0.8))
                    .lineSpacing(2)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .fixedSize(horizontal: false, vertical: true)

        case .rule:
            Rectangle()
                .fill(Color.primary.opacity(0.10))
                .frame(height: 1)
                .padding(.vertical, 1)

        case .table(let header, let rows):
            MarkdownTable(header: header, rows: rows,
                          foreground: foreground, inlineCodeFill: inlineCodeFill)
        }
    }

    private func inline(_ text: String) -> AttributedString {
        InlineMarkdown.attributed(text, codeTint: inlineCodeFill)
    }

    private func headingSize(_ level: Int) -> CGFloat {
        switch level {
        case 1: return 16
        case 2: return 14.5
        case 3: return 13.5
        default: return 12.5
        }
    }
}

/// 表格：列宽按内容比例分配，表头加一层浅底，行间用发丝线分隔。
private struct MarkdownTable: View {
    let header: [String]
    let rows: [[String]]
    let foreground: Color
    let inlineCodeFill: Color

    private var columns: Int {
        max(header.count, rows.map(\.count).max() ?? 0)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            row(header, isHeader: true)
            ForEach(Array(rows.enumerated()), id: \.offset) { _, r in
                Rectangle().fill(Color.primary.opacity(0.07)).frame(height: 1)
                row(r, isHeader: false)
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .background(RoundedRectangle(cornerRadius: 8, style: .continuous)
            .fill(Color.primary.opacity(0.03)))
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.08), lineWidth: 1)
        )
    }

    private func row(_ cells: [String], isHeader: Bool) -> some View {
        HStack(alignment: .top, spacing: 0) {
            ForEach(Array(0..<max(columns, 1)), id: \.self) { idx in
                let cell = idx < cells.count ? cells[idx] : ""
                Text(InlineMarkdown.attributed(cell, codeTint: inlineCodeFill))
                    .font(.system(size: isHeader ? 11.5 : 12,
                                  weight: isHeader ? .semibold : .regular))
                    .lineSpacing(1.5)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 6)
                if idx < columns - 1 {
                    Rectangle().fill(Color.primary.opacity(0.07)).frame(width: 1)
                }
            }
        }
        .background(isHeader ? Color.primary.opacity(0.045) : Color.clear)
    }
}
