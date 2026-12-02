import Foundation
import SwiftUI
import AppKit

// MARK: - 备份的恢复与导出
//
// v6.28 之前：备份只写不读，恢复只有「从本地文件恢复待办/便签（去重合并）」。
// 现在补齐三条路：
//   1. 本地恢复：选一个 workbench-backup-*.json.enc，**覆盖式**写回（先二次确认）；
//   2. WebDAV 恢复最新的：列远端 WorkbenchBackups/，取文件名日期最新的一份下载恢复；
//   3. 本地备份导出：用与上传完全相同的打包+加密流水线，把备份落到 ~/Downloads/个人工作台/备份/。
//
// 覆盖语义：待办=清掉现有再建（POST/DELETE 走既有接口）；便签=replaceAll；
// AI 配置=saveAll 接管；AI 聊天记录=transcript 接管；订阅配置/数据/缓存=文件直接替换。
// 聊天记录不在恢复范围：消息的事实源在本机服务 SQLite，POST 导入会向全屋设备再广播一遍。

enum BackupRestore {
    struct Outcome {
        var todos = 0
        var memos = 0
        var aiConfig = 0
        var aiChat = 0
        var feeds = 0
        var message = ""
        var ok = false
    }

    // MARK: 容器解码

    enum RestoreError: Error {
        case text(String)
        var message: String {
            if case .text(let m) = self { return m }
            return ""
        }
    }

    /// 解开 `.json.enc` → items 字典（kind → 原始 Data）。任何一步失败都给可读的错误。
    @MainActor
    static func decodeItems(from blob: Data) -> Result<[String: Data], RestoreError> {
        guard let plain = JianguoyunBackupService.decrypt(blob,
                                                          account: BackupPrefs.account,
                                                          password: BackupPrefs.password) else {
            return .failure(.text("解密失败：请确认「数据与存储」里的坚果云账号与应用密码和备份时一致"))
        }
        guard let root = try? JSONSerialization.jsonObject(with: plain) as? [String: Any],
              let rawItems = root["items"] as? [String: String] else {
            return .failure(.text("不是有效的备份包（缺少 items）"))
        }
        var items: [String: Data] = [:]
        for (kind, b64) in rawItems {
            if let data = Data(base64Encoded: b64) { items[kind] = data }
        }
        guard !items.isEmpty else { return .failure(.text("备份包里没有任何数据项")) }
        return .success(items)
    }

    // MARK: 覆盖式恢复

    /// 把备份 items 覆盖写回本机。调用前必须完成二次确认。
    @MainActor
    static func applyRestore(items: [String: Data], replace: Bool) async -> Outcome {
        var out = Outcome()
        let store = BackupCenter.shared.store
        let dec = JSONDecoder()

        // 待办：覆盖 = 清掉现有再逐条重建；合并 = 按标题+日期去重追加。
        if let data = items["todos"], let incoming = try? dec.decode([TodoItem].self, from: data), !incoming.isEmpty,
           let store = BackupCenter.shared.store {
            if replace {
                if let list: [TodoItem] = try? await store.apiCall("/api/todos") {
                    for t in list {
                        let _: EmptyData? = try? await store.apiCall("/api/todos/\(t.id)", method: "DELETE")
                    }
                }
            } else {
                // 合并：与现有去重
            }
            var titles = Set<[String]>()
            if !replace, let list: [TodoItem] = try? await store.apiCall("/api/todos") {
                titles = Set(list.map { [$0.title, $0.due ?? ""] })
            }
            for t in incoming where replace || !titles.contains([t.title, t.due ?? ""]) {
                let req = TodoCreateReq(title: t.title, due: t.due, sort: t.sort)
                if let _: TodoItem = try? await store.apiCall("/api/todos", method: "POST", json: req) {
                    out.todos += 1
                }
            }
            if let list: [TodoItem] = try? await store.apiCall("/api/todos") {
                TodoCache.items = list
                TodoCache.loaded = true
                TodoReminder.shared.reschedule(list)
            }
        }

        // 便签：覆盖 = replaceAll；合并 = 正文去重追加。
        if let data = items["memos"] {
            var d = dec
            d.dateDecodingStrategy = .secondsSince1970
            if let incoming = try? d.decode([Memo].self, from: data), !incoming.isEmpty {
                if replace {
                    MemoStore.shared.replaceAll(incoming)
                    out.memos = incoming.count
                } else {
                    let texts = Set(MemoStore.shared.memos.map(\.text))
                    for var m in incoming where !texts.contains(m.text) {
                        m.id = UUID().uuidString
                        MemoStore.shared.add(m)
                        out.memos += 1
                    }
                }
            }
        }

        // AI 配置：备份里的名单接管本机（覆盖与合并都按同一份写入；合并模式只补缺）。
        if let data = items["aiConfig"], let incoming = try? dec.decode([AIProfile].self, from: data), !incoming.isEmpty {
            let current = AIProfile.loadAll()
            if replace {
                AIProfile.saveAll(incoming)
                out.aiConfig = incoming.count
            } else {
                let ids = Set(current.map(\.id))
                let added = incoming.filter { !ids.contains($0.id) }
                if !added.isEmpty {
                    AIProfile.saveAll(current + added)
                    out.aiConfig = added.count
                }
            }
        }

        // AI 聊天记录：transcript 直接写回 UserDefaults（AI 会话是本地会话）。
        if let raw = items["aiChat"],
           let list = try? JSONSerialization.jsonObject(with: raw) as? [[String: Any]] {
            var n = 0
            for entry in list {
                guard let pid = entry["profileId"] as? String,
                      let messages = entry["messages"] else { continue }
                if !replace,
                   UserDefaults.standard.data(forKey: "ai.transcript." + pid) != nil {
                    continue   // 合并模式：已有记录的 AI 不动
                }
                if let data = try? JSONSerialization.data(withJSONObject: messages) {
                    UserDefaults.standard.set(data, forKey: "ai.transcript." + pid)
                    n += 1
                }
            }
            if n > 0 {
                out.aiChat = n
                NotificationCenter.default.post(name: .aiTranscriptRestored, object: nil)
            }
        }

        // 订阅源配置：authors / externalSpecs 写回 UserDefaults。
        if let raw = items["feedsConfig"],
           let obj = try? JSONSerialization.jsonObject(with: raw) as? [String: Any] {
            let d = UserDefaults.standard
            if let authors = obj["authors"], let data = try? JSONSerialization.data(withJSONObject: authors) {
                d.set(data, forKey: "reader.authors")
                out.feeds += 1
            }
            if let specs = obj["externalSpecs"], let data = try? JSONSerialization.data(withJSONObject: specs) {
                d.set(data, forKey: "reader.externalSpecs")
            }
        }

        // 订阅作品数据：items 文件直接替换，下次打开订阅页重新读入。
        if let data = items["feedsData"], !data.isEmpty {
            try? data.write(to: FeedCache.shared.itemsFileURL, options: .atomic)
            out.feeds += 1
        }

        // 黄历/天气缓存：文件名 → 内容（base64 已在外层解开）。
        if let raw = items["almanacCache"],
           let files = try? JSONSerialization.jsonObject(with: raw) as? [String: String] {
            for (name, b64) in files where name.hasSuffix(".json") {
                if let data = Data(base64Encoded: b64) {
                    try? data.write(to: DiskCache.shared.rootURL.appendingPathComponent(name), options: .atomic)
                }
            }
        }

        let parts = ["待办 \(out.todos)", "便签 \(out.memos)", "AI 配置 \(out.aiConfig)", "AI 记录 \(out.aiChat)"]
        out.ok = out.todos + out.memos + out.aiConfig + out.aiChat + out.feeds > 0
        out.message = out.ok
            ? "恢复完成 · " + parts.joined(separator: " · ") + (replace ? "（覆盖模式）" : "")
            : "这份备份里没有可恢复的数据项"
        NSLog("WORKBENCH_RESTORE replace=%d todos=%d memos=%d ai=%d chat=%d feeds=%d",
              replace ? 1 : 0, out.todos, out.memos, out.aiConfig, out.aiChat, out.feeds)
        return out
    }

    // MARK: 三条恢复/导出路径

    /// 1) 本地恢复：选文件 → 二次确认由调用方完成 → restore(from:)。
    @MainActor
    static func restore(from url: URL, replace: Bool) async -> Outcome {
        guard let blob = try? Data(contentsOf: url) else {
            return Outcome(message: "读不到这个文件")
        }
        switch decodeItems(from: blob) {
        case .failure(let e): return Outcome(message: e.message)
        case .success(let items): return await applyRestore(items: items, replace: replace)
        }
    }

    /// 选本地备份文件。
    @MainActor
    static func pickBackupFile() -> URL? {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.message = "选择 workbench-backup-*.json.enc"
        panel.prompt = "恢复"
        guard panel.runModal() == .OK else { return nil }
        return panel.url
    }

    /// 2) WebDAV：取远端最新的备份恢复（文件名自带日期，按名字排序取最后一份）。
    @MainActor
    static func restoreLatestFromWebDAV(replace: Bool) async -> Outcome {
        do {
            let dav = try JianguoyunBackupService.davClient()
            let names = try await dav.list("WorkbenchBackups")
            let backups = names
                .filter { $0.hasPrefix("workbench-backup-") && $0.hasSuffix(".json.enc") }
                .sorted()
            guard let latest = backups.last else {
                return Outcome(message: "坚果云上还没有备份：先在上方点「立即备份」")
            }
            let blob = try await dav.get("WorkbenchBackups/\(latest)")
            switch decodeItems(from: blob) {
            case .failure(let e):
                return Outcome(message: e.message + "（\(latest)）")
            case .success(let items):
                var out = await applyRestore(items: items, replace: replace)
                if out.ok { out.message = "已恢复最新备份 \(latest) · " + out.message }
                return out
            }
        } catch {
            return Outcome(message: "从坚果云取备份失败：\(error.localizedDescription)")
        }
    }

    /// 3) 本地备份导出：与上传同一套打包+加密，落盘到 ~/Downloads/个人工作台/备份/。
    @MainActor
    static func exportLocalBackup() async -> Outcome {
        guard let service = try? exportService() else {
            return Outcome(message: "备份服务不可用")
        }
        guard let pack = service.buildEncryptedBackup(manual: true) else {
            return Outcome(message: service.message.isEmpty ? "备份包生成失败" : service.message)
        }
        let dir = URL(fileURLWithPath: NSHomeDirectory())
            .appendingPathComponent("Downloads/个人工作台/备份", isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let file = dir.appendingPathComponent("workbench-backup-\(pack.stamp).json.enc")
            try pack.data.write(to: file, options: .atomic)
            NSWorkspace.shared.activateFileViewerSelecting([file])
            return Outcome(message: "已导出 \(file.lastPathComponent)（\(pack.itemCount) 项 · \(pack.sizeText)），已在访达中定位", ok: true)
        } catch {
            return Outcome(message: "导出失败：\(error.localizedDescription)")
        }
    }

    @MainActor
    private static func exportService() -> JianguoyunBackupService { JianguoyunBackupService.shared }
}

extension Notification.Name {
    /// AI 聊天记录恢复完成：会话层重新载入 transcript 快照。
    static let aiTranscriptRestored = Notification.Name("workbench.ai.transcript.restored")
}
