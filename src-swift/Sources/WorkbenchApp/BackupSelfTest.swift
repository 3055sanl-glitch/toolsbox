import Foundation

/// 备份/恢复的进程内自测（`--backup-selftest`）。
///
/// 只覆盖最容易出错、又不该碰线上数据的那一段：**打包 → 加密 → 解密 → 解码**。
/// 真正的写入（POST /api/todos、MemoStore.add）走的是已经被待办用例覆盖的接口，
/// 这里不重复造数据，也不往用户的库里塞测试条目。
@MainActor
enum BackupSelfTest {
    static func runAndExit() {
        var pass = 0
        var fail = 0

        func check(_ name: String, _ ok: Bool, _ detail: String = "") {
            if ok { pass += 1; print("PASS \(name) \(detail)") }
            else { fail += 1; print("FAIL \(name) \(detail)") }
        }

        let enc = JSONEncoder()
        enc.dateEncodingStrategy = .secondsSince1970

        let todo = TodoItem(id: "t1", title: "写周报", due: "2026-12-01 18:00", done: false,
                            createdAt: "2026-11-30T10:00:00Z", updatedAt: "2026-11-30T10:00:00Z",
                            sort: 1, deletedAt: nil)
        let memo = Memo(id: "m1", text: "买扩展坞", colorIndex: 2, pinned: true,
                        createdAt: Date(timeIntervalSince1970: 1_800_000_000),
                        updatedAt: Date(timeIntervalSince1970: 1_800_000_000))

        let todosData = (try? enc.encode([todo])) ?? Data()
        let memosData = (try? enc.encode([memo])) ?? Data()
        check("待办可编码", !todosData.isEmpty)
        check("便签可编码", !memosData.isEmpty)

        // 与真实备份同构：manifest + items(kind → base64)
        let container: [String: Any] = [
            "manifest": ["format": "wb-backup-1", "items": [["kind": "todos"], ["kind": "memos"]]],
            "items": [
                "todos": todosData.base64EncodedString(),
                "memos": memosData.base64EncodedString()
            ]
        ]
        guard let plain = try? JSONSerialization.data(withJSONObject: container, options: [.sortedKeys]),
              let blob = JianguoyunBackupService.encrypt(plain, account: "self@test", password: "app-pass") else {
            check("加密", false)
            finish(pass: pass, fail: fail)
        }
        // 容器是 JSON：{"magic":"WBBK1","data":"<base64 AES-GCM combined>"}，不是字节前缀。
        let magic = (try? JSONSerialization.jsonObject(with: blob) as? [String: Any])??["magic"] as? String
        check("加密产出 WBBK1 容器", magic == "WBBK1")

        guard let opened = JianguoyunBackupService.decrypt(blob, account: "self@test", password: "app-pass") else {
            check("解密", false)
            finish(pass: pass, fail: fail)
        }
        check("解密还原明文", opened == plain)

        // 错误口令必须解不开（否则「加密」是假账）
        check("错误口令无法解密",
              JianguoyunBackupService.decrypt(blob, account: "self@test", password: "wrong") == nil)

        guard let root = try? JSONSerialization.jsonObject(with: opened) as? [String: Any],
              let items = root["items"] as? [String: String],
              let todoB64 = items["todos"], let todoData = Data(base64Encoded: todoB64),
              let memoB64 = items["memos"], let memoData = Data(base64Encoded: memoB64) else {
            check("容器结构", false)
            finish(pass: pass, fail: fail)
        }
        check("容器含 todos / memos", true)

        let dec = JSONDecoder()
        dec.dateDecodingStrategy = .secondsSince1970
        let backTodos = (try? dec.decode([TodoItem].self, from: todoData)) ?? []
        let backMemos = (try? dec.decode([Memo].self, from: memoData)) ?? []
        check("待办往返一致", backTodos.first?.title == "写周报" && backTodos.first?.due == "2026-12-01 18:00")
        check("便签往返一致", backMemos.first?.text == "买扩展坞" && backMemos.first?.pinned == true)

        finish(pass: pass, fail: fail)
    }

    private static func finish(pass: Int, fail: Int) -> Never {
        print("SELFTEST backup pass=\(pass) fail=\(fail)")
        NSLog("WORKBENCH_BACKUP_SELFTEST pass=\(pass) fail=\(fail)")
        exit(fail == 0 ? 0 : 1)
    }
}
