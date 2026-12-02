import Foundation
import SwiftUI

// MARK: - 备忘录数据

/// 一条便签。
///
/// 备忘录是纯本机数据（不参与同步，也不走后端 SQLite），
/// 落盘在 `~/Library/Application Support/cn.workbench.swift/memos.json`，
/// 这样切版本、重装 App 都不会丢。
struct Memo: Codable, Identifiable, Hashable {
    var id: String = UUID().uuidString
    var text: String = ""
    var colorIndex: Int = 0
    var pinned: Bool = false
    var createdAt: Date = Date()
    var updatedAt: Date = Date()

    /// 便签配色（浅/深色都能读的柔和底色）。
    var tint: Color { Memo.palette[max(0, min(colorIndex, Memo.palette.count - 1))] }

    static let palette: [Color] = [
        Color(red: 1.00, green: 0.90, blue: 0.62),   // 米黄
        Color(red: 0.79, green: 0.92, blue: 0.80),   // 浅绿
        Color(red: 0.78, green: 0.89, blue: 0.99),   // 浅蓝
        Color(red: 0.98, green: 0.82, blue: 0.85),   // 浅粉
        Color(red: 0.88, green: 0.84, blue: 0.97),   // 浅紫
        Color(red: 0.85, green: 0.88, blue: 0.90)    // 灰
    ]

    static let paletteNames = ["米黄", "浅绿", "浅蓝", "浅粉", "浅紫", "灰"]
}

@MainActor
final class MemoStore: ObservableObject {
    static let shared = MemoStore()

    @Published private(set) var memos: [Memo] = []

    private let fileURL: URL
    private let fm = FileManager.default

    private init() {
        let base = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support")
        let dir = base.appendingPathComponent("cn.workbench.swift", isDirectory: true)
        try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
        fileURL = dir.appendingPathComponent("memos.json")
        load()
    }

    // MARK: 读写

    func load() {
        guard let data = try? Data(contentsOf: fileURL) else { return }
        let dec = JSONDecoder()
        dec.dateDecodingStrategy = .secondsSince1970
        memos = (try? dec.decode([Memo].self, from: data)) ?? []
    }

    private func persist() {
        let enc = JSONEncoder()
        enc.dateEncodingStrategy = .secondsSince1970
        enc.outputFormatting = [.prettyPrinted]
        guard let data = try? enc.encode(memos) else { return }
        try? data.write(to: fileURL, options: .atomic)
        pruneAssets()
    }

    /// 便签删除或改写过图片后，把没人引用的附件清掉，别让 memos/assets 一直涨。
    private func pruneAssets() {
        let used = memos.reduce(into: Set<String>()) { set, memo in
            set.formUnion(MemoParser.assetIDs(in: memo.text))
        }
        MemoAssets.prune(keeping: used)
    }

    // MARK: 增删改

    func add(_ memo: Memo) {
        memos.insert(memo, at: 0)
        persist()
    }

    /// 整表替换（恢复备份·覆盖模式）：备份里的便签整体接管本机。
    func replaceAll(_ list: [Memo]) {
        memos = list
        persist()
    }

    func update(_ memo: Memo) {
        guard let i = memos.firstIndex(where: { $0.id == memo.id }) else { return }
        var next = memo
        next.updatedAt = Date()
        memos[i] = next
        persist()
    }

    func delete(_ memo: Memo) {
        memos.removeAll { $0.id == memo.id }
        persist()
    }

    func togglePin(_ memo: Memo) {
        guard let i = memos.firstIndex(where: { $0.id == memo.id }) else { return }
        memos[i].pinned.toggle()
        memos[i].updatedAt = Date()
        persist()
    }

    // MARK: 批量编辑

    /// 批量统一改配色（colorIndex 为 nil 表示这项不改）。
    func batchApplyColor(_ ids: Set<String>, colorIndex: Int) {
        var changed = false
        for i in memos.indices where ids.contains(memos[i].id) {
            guard memos[i].colorIndex != colorIndex else { continue }
            memos[i].colorIndex = colorIndex
            memos[i].updatedAt = Date()
            changed = true
        }
        if changed { persist() }
    }

    /// 批量统一置顶 / 取消置顶。
    func batchSetPinned(_ ids: Set<String>, pinned: Bool) {
        var changed = false
        for i in memos.indices where ids.contains(memos[i].id) {
            guard memos[i].pinned != pinned else { continue }
            memos[i].pinned = pinned
            memos[i].updatedAt = Date()
            changed = true
        }
        if changed { persist() }
    }

    /// 批量删除。
    func batchDelete(_ ids: Set<String>) {
        memos.removeAll { ids.contains($0.id) }
        persist()
    }

    /// 置顶优先，其余按更新时间倒序。
    var sorted: [Memo] {
        memos.sorted {
            if $0.pinned != $1.pinned { return $0.pinned }
            return $0.updatedAt > $1.updatedAt
        }
    }
}
