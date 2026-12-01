import Foundation
import SwiftUI
import AppKit

/// 备份包的恢复路径。
///
/// 在这之前备份是**只写不读**：能传上去，出事了没有一键找回。
/// 聊天与 AI 记录本身有本地事实源，风险主要在待办（SQLite）和便签（memos.json）——
/// 这两类重装就没了，所以先补它们的恢复。
///
/// 只处理本地已有文件：坚果云上的列表/下载仍按 runbook 手动做，避免把
/// 「恢复」做成一个会误覆盖线上数据的黑盒。
enum BackupRestore {
    struct Outcome {
        var todos = 0
        var memos = 0
        var skipped = 0
        var message = ""
        var ok = false
    }

    /// 从 `workbench-backup-*.json.enc` 恢复待办与便签。
    @MainActor
    static func restore(from url: URL) async -> Outcome {
        var out = Outcome()

        guard let blob = try? Data(contentsOf: url) else {
            out.message = "读不到这个文件"
            return out
        }
        guard let plain = JianguoyunBackupService.decrypt(blob,
                                                          account: BackupPrefs.account,
                                                          password: BackupPrefs.password) else {
            out.message = "解密失败：请先在「数据与存储」确认坚果云账号与应用密码与备份时一致"
            return out
        }
        guard let root = try? JSONSerialization.jsonObject(with: plain) as? [String: Any],
              let items = root["items"] as? [String: String] else {
            out.message = "不是有效的备份包（缺少 items）"
            return out
        }

        let store = BackupCenter.shared.store

        // 待办：按标题去重，避免重复「恢复」堆出一堆同样的条目。
        if let b64 = items["todos"], let data = Data(base64Encoded: b64),
           let incoming = try? JSONDecoder().decode([TodoItem].self, from: data) {
            var existing: [TodoItem] = TodoCache.items
            if let store, let list: [TodoItem] = try? await store.apiCall("/api/todos") {
                existing = list
            }
            let titles = Set(existing.map { $0.title + "|" + ($0.due ?? "") })
            for t in incoming where !titles.contains(t.title + "|" + (t.due ?? "")) {
                guard let store else { break }
                let req = TodoCreateReq(title: t.title, due: t.due, sort: t.sort)
                let created: TodoItem? = try? await store.apiCall("/api/todos", method: "POST", json: req)
                if created != nil { out.todos += 1 }
            }
            out.skipped += max(0, incoming.count - out.todos)
            if let store, let list: [TodoItem] = try? await store.apiCall("/api/todos") {
                TodoCache.items = list
                TodoCache.loaded = true
                TodoReminder.shared.reschedule(list)
            }
        }

        // 便签：正文相同就不重复导入（便签没有稳定 id，正文是最合理的判重键）。
        if let b64 = items["memos"], let data = Data(base64Encoded: b64) {
            let dec = JSONDecoder()
            dec.dateDecodingStrategy = .secondsSince1970
            if let incoming = try? dec.decode([Memo].self, from: data) {
                let texts = Set(MemoStore.shared.memos.map(\.text))
                for var m in incoming where !texts.contains(m.text) {
                    m.id = UUID().uuidString
                    MemoStore.shared.add(m)
                    out.memos += 1
                }
                out.skipped += incoming.count - out.memos
            }
        }

        out.ok = out.todos + out.memos > 0
        if out.todos == 0 && out.memos == 0 {
            out.message = "这份备份里没有待办或便签（或已全部存在）"
        } else {
            out.message = "已恢复 待办 \(out.todos) 条、便签 \(out.memos) 条"
                + (out.skipped > 0 ? "；跳过 \(out.skipped) 条重复" : "")
        }
        NSLog("WORKBENCH_RESTORE todos=\(out.todos) memos=\(out.memos) skipped=\(out.skipped)")
        return out
    }

    /// 选文件 → 恢复。按钮直接调这个。
    @MainActor
    static func pickAndRestore() async -> Outcome {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.message = "选择 workbench-backup-*.json.enc"
        panel.prompt = "恢复"
        guard panel.runModal() == .OK, let url = panel.url else {
            return Outcome(message: "已取消", ok: false)
        }
        return await restore(from: url)
    }
}
