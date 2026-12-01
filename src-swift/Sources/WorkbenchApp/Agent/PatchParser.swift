import Foundation

// MARK: - apply_patch 解析
//
// 直接照 codex 的补丁语法（packages 里的 patch-grammar.txt / codex-rs/apply-patch）：
//
//   *** Begin Patch
//   *** Add File: path
//   +line
//   *** Update File: path
//   *** Move to: newpath          (可选)
//   @@ 可选上下文标注
//    context line
//   -removed line
//   +added line
//   *** Delete File: path
//   *** End Patch
//
// 为什么不用「整篇覆盖」或 JSON 的 old/new 字段：
//   1. 整篇覆盖在大文件上既费 token 又容易把无关内容改掉；
//   2. JSON 转义让模型频繁写坏（引号、换行、反斜杠），失败率高；
//   3. 带上下文的补丁天然可校验——对不上就报错，不会静默改错位置。

struct PatchHunk: Equatable {
    /// 上下文 + 被删除的行（用来定位）。
    var old: [String]
    /// 上下文 + 新增的行（用来替换）。
    var new: [String]
    /// `@@` 后面的标注，仅用于报错时指路。
    var label: String?
}

enum PatchOp: Equatable {
    case add(path: String, lines: [String])
    case delete(path: String)
    case update(path: String, moveTo: String?, hunks: [PatchHunk])

    var path: String {
        switch self {
        case .add(let p, _), .delete(let p), .update(let p, _, _): return p
        }
    }
}

enum PatchError: LocalizedError, Equatable {
    case noHunks
    case badMarker(String)
    case fileExists(String)
    case fileMissing(String)
    case contextNotFound(path: String, line: Int, snippet: String)

    var errorDescription: String? {
        switch self {
        case .noHunks:
            return "补丁里没有任何 *** Add/Update/Delete File 段"
        case .badMarker(let m):
            return "无法识别的补丁标记：\(m)"
        case .fileExists(let p):
            return "\(p) 已存在；要改内容请用 *** Update File"
        case .fileMissing(let p):
            return "\(p) 不存在，无法修改或删除"
        case .contextNotFound(let p, let line, let snippet):
            return "在 \(p) 第 \(line) 行附近找不到补丁里的上下文：\(snippet)"
        }
    }
}

enum PatchParser {
    static func parse(_ text: String) throws -> [PatchOp] {
        var lines = text.components(separatedBy: "\n")
        // 去掉整体包裹的代码围栏（模型常把补丁包在 ```diff 里）
        if let first = lines.first, first.trimmingCharacters(in: .whitespaces).hasPrefix("```") {
            lines.removeFirst()
            if let last = lines.last, last.trimmingCharacters(in: .whitespaces).hasPrefix("```") {
                lines.removeLast()
            }
        }
        var ops: [PatchOp] = []
        var i = 0
        var sawBegin = false

        while i < lines.count {
            let raw = lines[i]
            let line = raw.trimmingCharacters(in: .whitespaces)

            if line == "*** Begin Patch" {
                sawBegin = true
                i += 1
                continue
            }
            if line == "*** End Patch" {
                i += 1
                continue
            }
            if line.hasPrefix("*** Add File:") {
                let path = String(line.dropFirst("*** Add File:".count)).trimmingCharacters(in: .whitespaces)
                i += 1
                var body: [String] = []
                while i < lines.count {
                    let l = lines[i]
                    if l.trimmingCharacters(in: .whitespaces).hasPrefix("*** ") { break }
                    if l.hasPrefix("+") {
                        body.append(String(l.dropFirst()))
                    } else if l.trimmingCharacters(in: .whitespaces).isEmpty {
                        // 容忍模型在文件之间留空行
                        if body.isEmpty { break }
                        break
                    } else {
                        throw PatchError.badMarker(l)
                    }
                    i += 1
                }
                guard !path.isEmpty else { throw PatchError.badMarker("*** Add File: 缺少路径") }
                ops.append(.add(path: path, lines: body))
                continue
            }
            if line.hasPrefix("*** Delete File:") {
                let path = String(line.dropFirst("*** Delete File:".count)).trimmingCharacters(in: .whitespaces)
                guard !path.isEmpty else { throw PatchError.badMarker("*** Delete File: 缺少路径") }
                ops.append(.delete(path: path))
                i += 1
                continue
            }
            if line.hasPrefix("*** Update File:") {
                let path = String(line.dropFirst("*** Update File:".count)).trimmingCharacters(in: .whitespaces)
                guard !path.isEmpty else { throw PatchError.badMarker("*** Update File: 缺少路径") }
                i += 1
                var moveTo: String?
                if i < lines.count, lines[i].trimmingCharacters(in: .whitespaces).hasPrefix("*** Move to:") {
                    moveTo = String(lines[i].trimmingCharacters(in: .whitespaces)
                        .dropFirst("*** Move to:".count)).trimmingCharacters(in: .whitespaces)
                    i += 1
                }
                var hunks: [PatchHunk] = []
                var current: PatchHunk? = nil
                var label: String? = nil

                func flush() {
                    if let h = current { hunks.append(h) }
                    current = nil
                }

                while i < lines.count {
                    let l = lines[i]
                    let t = l.trimmingCharacters(in: .whitespaces)
                    if t.hasPrefix("*** ") { break }
                    if t.hasPrefix("@@") {
                        flush()
                        label = t == "@@" ? nil : String(t.dropFirst(2)).trimmingCharacters(in: .whitespaces)
                        current = PatchHunk(old: [], new: [], label: label)
                        i += 1
                        continue
                    }
                    if t.isEmpty {
                        // 空行容错：有内容就收尾，没内容跳过
                        if current == nil { i += 1; continue }
                        break
                    }
                    if current == nil { current = PatchHunk(old: [], new: [], label: label) }
                    if l.hasPrefix(" ") {
                        let body = String(l.dropFirst())
                        current?.old.append(body)
                        current?.new.append(body)
                    } else if l.hasPrefix("-") {
                        current?.old.append(String(l.dropFirst()))
                    } else if l.hasPrefix("+") {
                        current?.new.append(String(l.dropFirst()))
                    } else if t == "*** End of File" {
                        i += 1
                        continue
                    } else {
                        throw PatchError.badMarker(l)
                    }
                    i += 1
                }
                flush()
                ops.append(.update(path: path, moveTo: moveTo, hunks: hunks))
                continue
            }

            // 补丁体之外的内容：允许空行/说明文字，但出现 `+`/`-` 开头说明标记漏了
            if !sawBegin, !line.isEmpty, line.hasPrefix("+") || line.hasPrefix("-") {
                throw PatchError.badMarker(raw)
            }
            i += 1
        }

        if ops.isEmpty { throw PatchError.noHunks }
        return ops
    }
}

// MARK: - 应用
//
// 定位策略：把「上下文 + 删除行」当成一个子序列，在文件里从上次位置往后找，
// 比较时忽略行尾空白（模型经常把行尾空格吃掉，这点和 codex 一致）。
// 找不到就报错并指出行号——让模型自己重读文件再来一次，比静默改错位置安全得多。

enum PatchApplier {
    struct Applied {
        var files: [String]
        var added: Int
        var removed: Int
        var diff: String
    }

    static func apply(_ ops: [PatchOp], guard g: AgentPathGuard) throws -> Applied {
        var files: [String] = []
        var added = 0
        var removed = 0
        var diffLines: [String] = []

        for op in ops {
            let url = try g.resolve(op.path)
            let rel = g.relative(url)
            switch op {
            case .add(_, let lines):
                if FileManager.default.fileExists(atPath: url.path) {
                    throw PatchError.fileExists(rel)
                }
                try FileManager.default.createDirectory(at: url.deletingLastPathComponent(),
                                                        withIntermediateDirectories: true)
                let body = lines.joined(separator: "\n") + (lines.isEmpty ? "" : "\n")
                try body.write(to: url, atomically: true, encoding: .utf8)
                files.append(rel)
                added += lines.count
                diffLines.append("+++ 新增 \(rel)（\(lines.count) 行）")

            case .delete:
                guard FileManager.default.fileExists(atPath: url.path) else {
                    throw PatchError.fileMissing(rel)
                }
                let old = (try? String(contentsOf: url, encoding: .utf8)) ?? ""
                try FileManager.default.removeItem(at: url)
                files.append(rel)
                removed += old.components(separatedBy: "\n").count
                diffLines.append("--- 删除 \(rel)")

            case .update(_, let moveTo, let hunks):
                guard FileManager.default.fileExists(atPath: url.path) else {
                    throw PatchError.fileMissing(rel)
                }
                let original = try String(contentsOf: url, encoding: .utf8)
                var lines = original.components(separatedBy: "\n")
                // 末行是空串表示文件以换行结尾；先摘掉，写回时再补。
                let hadTrailingNewline = original.hasSuffix("\n")
                if hadTrailingNewline, lines.last == "" { lines.removeLast() }

                var cursor = 0
                for hunk in hunks {
                    if hunk.old.isEmpty && hunk.new.isEmpty { continue }
                    let found = seek(hunk.old, in: lines, from: cursor)
                    guard let at = found else {
                        let near = hunk.old.first ?? ""
                        throw PatchError.contextNotFound(path: rel, line: cursor + 1, snippet: near)
                    }
                    lines.replaceSubrange(at..<(at + hunk.old.count), with: hunk.new)
                    cursor = at + hunk.new.count
                    removed += hunk.old.count
                    added += hunk.new.count
                }

                var text = lines.joined(separator: "\n")
                if hadTrailingNewline || !lines.isEmpty { text += "\n" }

                var target = url
                if let moveTo, !moveTo.isEmpty {
                    target = try g.resolve(moveTo)
                    try FileManager.default.createDirectory(at: target.deletingLastPathComponent(),
                                                            withIntermediateDirectories: true)
                }
                try text.write(to: target, atomically: true, encoding: .utf8)
                if target != url { try? FileManager.default.removeItem(at: url) }
                files.append(g.relative(target))
                diffLines.append("~~~ 修改 \(g.relative(target))（+\(hunks.reduce(0) { $0 + $1.new.count }) / -\(hunks.reduce(0) { $0 + $1.old.count })）")
            }
        }

        return Applied(files: files, added: added, removed: removed,
                       diff: diffLines.joined(separator: "\n"))
    }

    /// 在 lines[from...] 里找 old 子序列的起始位置；行尾空白不参与比较。
    private static func seek(_ old: [String], in lines: [String], from: Int) -> Int? {
        guard !old.isEmpty else { return min(from, lines.count) }
        guard old.count <= lines.count else { return nil }
        let target = old.map { $0.trimmingCharacters(in: .whitespaces) }
        var start = max(0, from)
        while start + old.count <= lines.count {
            var matched = true
            for k in 0..<old.count {
                if lines[start + k].trimmingCharacters(in: .whitespaces) != target[k] {
                    matched = false
                    break
                }
            }
            if matched { return start }
            start += 1
        }
        // 从头再试一次：模型可能给了不准确的位置提示，但内容其实在前面
        if from > 0 {
            return seek(old, in: lines, from: 0)
        }
        return nil
    }
}
