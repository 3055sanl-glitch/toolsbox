import CryptoKit
import Foundation
import SwiftUI

// MARK: - 坚果云备份（WebDAV + AES-GCM 加密）
//
// 设计要点：
// - **凭据只由用户在设置里填写保存**（UserDefaults，与 AI API Key 同一安全边界），代码零硬编码；
// - 备份项按类型独立开关（9 类），缓存类默认不备份；
// - 备份包整体加密后才是合法文件：AES-256-GCM，密钥由「账号 + 应用密码」派生（HKDF），
//   没有凭据就连 manifest 都读不出来；
// - 默认每周自动备份一次，周期可选；支持手动立即备份；
// - 上传走坚果云 WebDAV（Basic Auth）：MKCOL 建目录 → PUT → GET 回执并解密校验。

/// 一个备份项的类型定义。
enum BackupItemKind: String, CaseIterable, Identifiable {
    case chat          // 聊天记录（局域网会话）
    case aiConfig      // AI 配置信息
    case aiChat        // AI 聊天记录
    case todos         // 待办清单（原本只有 local SQLite，重装必丢）
    case memos         // 便签（本地 memos.json）
    case feedsData     // 订阅信息（作品清单）
    case feedsConfig   // 订阅源配置（关注的作者 + 导入源）
    case feedsCache    // 订阅源缓存（封面图）
    case almanacCache  // 黄历/天气缓存

    var id: String { rawValue }

    var label: String {
        switch self {
        case .chat: return "聊天记录"
        case .aiConfig: return "AI 配置信息"
        case .aiChat: return "AI 聊天记录"
        case .todos: return "待办清单"
        case .memos: return "便签"
        case .feedsData: return "订阅信息"
        case .feedsConfig: return "订阅源配置"
        case .feedsCache: return "订阅源缓存"
        case .almanacCache: return "黄历/天气缓存"
        }
    }

    /// 缓存类默认不备份；AI 配置默认开；AI 聊天记录默认关；其余默认开。
    var isCache: Bool {
        switch self {
        case .feedsCache, .almanacCache: return true
        default: return false
        }
    }

    var defaultEnabled: Bool {
        switch self {
        case .aiConfig: return true
        case .aiChat: return false
        case .chat, .feedsData, .feedsConfig, .todos, .memos: return true
        case .feedsCache, .almanacCache: return false
        }
    }
}

// MARK: - 偏好存取

enum BackupPrefs {
    static let serverKey = "backup.server"
    static let accountKey = "backup.account"
    static let passwordKey = "backup.password"
    static let intervalKey = "backup.intervalDays"
    static let autoKey = "backup.autoEnabled"
    static let lastRunKey = "backup.lastRunAt"
    static let lastResultKey = "backup.lastResult"
    static func itemKey(_ kind: BackupItemKind) -> String { "backup.item." + kind.rawValue }

    static var server: String {
        let v = UserDefaults.standard.string(forKey: serverKey) ?? ""
        return v.isEmpty ? "https://dav.jianguoyun.com/dav/" : v
    }
    static var account: String { UserDefaults.standard.string(forKey: accountKey) ?? "" }
    static var password: String { UserDefaults.standard.string(forKey: passwordKey) ?? "" }
    static var intervalDays: Int {
        let v = UserDefaults.standard.integer(forKey: intervalKey)
        return v > 0 ? v : 7
    }
    static var autoEnabled: Bool {
        UserDefaults.standard.object(forKey: autoKey) as? Bool ?? true
    }
    static var lastRunAt: Date? {
        let t = UserDefaults.standard.double(forKey: lastRunKey)
        return t > 0 ? Date(timeIntervalSince1970: t) : nil
    }
    static var lastResult: String { UserDefaults.standard.string(forKey: lastResultKey) ?? "" }

    static func itemEnabled(_ kind: BackupItemKind) -> Bool {
        UserDefaults.standard.object(forKey: itemKey(kind)) as? Bool ?? kind.defaultEnabled
    }

    static var credentialsReady: Bool {
        !account.trimmingCharacters(in: .whitespaces).isEmpty
            && !password.trimmingCharacters(in: .whitespaces).isEmpty
            && !server.trimmingCharacters(in: .whitespaces).isEmpty
    }

    static var enabledItems: [BackupItemKind] {
        BackupItemKind.allCases.filter { itemEnabled($0) }
    }

    static func setLastRun(result: String) {
        UserDefaults.standard.set(Date().timeIntervalSince1970, forKey: lastRunKey)
        UserDefaults.standard.set(result, forKey: lastResultKey)
    }

    static func setServer(_ v: String) { UserDefaults.standard.set(v, forKey: serverKey) }
    static func setAccount(_ v: String) { UserDefaults.standard.set(v, forKey: accountKey) }
    static func setPassword(_ v: String) { UserDefaults.standard.set(v, forKey: passwordKey) }
    static func setInterval(_ v: Int) { UserDefaults.standard.set(v, forKey: intervalKey) }
    static func setAuto(_ v: Bool) { UserDefaults.standard.set(v, forKey: autoKey) }
    static func setItem(_ kind: BackupItemKind, enabled: Bool) {
        UserDefaults.standard.set(enabled, forKey: itemKey(kind))
    }
}

// MARK: - Store 引用桥

/// 备份时需要读聊天内存数据；Store 由 App 创建，这里弱引用挂过来。
final class BackupCenter {
    static let shared = BackupCenter()
    weak var store: Store?
}

// MARK: - 备份服务

@MainActor
final class JianguoyunBackupService: ObservableObject {
    static let shared = JianguoyunBackupService()

    @Published var running = false
    @Published var message = ""

    private var scheduler: Timer?
    private init() {}

    /// 启动定时器（App 启动时调用一次）：每 15 分钟对一次表，到期自动备份。
    func startScheduler() {
        guard scheduler == nil else { return }
        scheduler = Timer.scheduledTimer(withTimeInterval: 900, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                await self?.checkSchedule()
            }
        }
        Task { await checkSchedule() }
    }

    /// 到期检查：自动备份开启 + 凭据齐 + 有启用项 + 距上次成功 ≥ 周期。
    private func checkSchedule() async {
        guard BackupPrefs.autoEnabled, BackupPrefs.credentialsReady else { return }
        guard !BackupPrefs.enabledItems.isEmpty else { return }
        if let last = BackupPrefs.lastRunAt,
           Date().timeIntervalSince(last) < TimeInterval(BackupPrefs.intervalDays) * 86400 {
            return
        }
        await runBackup(manual: false)
    }

    // MARK: 备份执行

    /// 收集 + 打包 + 加密，产出一份可直接上传/落盘的备份容器。
    /// 备份（WebDAV）与「本地备份导出」共用这一条流水线，文件名自带日期。
    /// 返回 nil 表示收集/加密失败（message 已写明原因）。
    func buildEncryptedBackup(manual: Bool) -> (data: Data, stamp: String, itemCount: Int, sizeText: String)? {
        let kinds = BackupPrefs.enabledItems
        guard !kinds.isEmpty else {
            message = "没有启用任何备份项"
            return nil
        }

        let collected = collect(kinds: kinds)
        let problems = collected.compactMap { $0.problem }
        for p in problems where manual { message = p }
        let payloads = collected.compactMap(\.payload)
        guard !payloads.isEmpty else {
            message = "启用的备份项都收集不到数据"
            return nil
        }

        let stamp = Self.stamp()
        let manifest: [String: Any] = [
            "format": "wb-backup-1",
            "createdAt": ISO8601DateFormatter().string(from: Date()),
            "machine": Host.current().localizedName ?? "mac",
            "items": payloads.map { ["kind": $0.kind.rawValue, "bytes": $0.data.count] }
        ]
        let container: [String: Any] = [
            "manifest": manifest,
            "items": Dictionary(uniqueKeysWithValues: payloads.map { ($0.kind.rawValue, $0.data.base64EncodedString()) })
        ]
        guard let plain = try? JSONSerialization.data(withJSONObject: container, options: [.sortedKeys]) else {
            message = "备份包序列化失败"
            return nil
        }
        guard let encrypted = Self.encrypt(plain, account: BackupPrefs.account, password: BackupPrefs.password) else {
            message = "备份包加密失败"
            return nil
        }
        return (encrypted, stamp, payloads.count, DiskCache.humanSize(Int64(encrypted.count)))
    }

    /// 手动 / 自动备份入口。返回是否成功。
    @discardableResult
    func runBackup(manual: Bool) async -> Bool {
        guard !running else {
            if manual { message = "已有备份在进行中" }
            return false
        }
        guard BackupPrefs.credentialsReady else {
            message = "请先在设置里填写坚果云账号和应用密码"
            return false
        }

        running = true
        defer { running = false }

        // 1) 收集 + 打包 + 加密
        guard let pack = buildEncryptedBackup(manual: manual) else { return false }

        // 2) 上传（建目录 → PUT → GET 回执解密校验）
        let dir = "WorkbenchBackups"
        let remote = "\(dir)/workbench-backup-\(pack.stamp).json.enc"
        do {
            let dav = try Self.davClient()
            try await dav.ensureDirectory(dir)
            try await dav.put(remote, data: pack.data)
            // 回执：下载回来用同一密钥解开，确认远端字节与密钥都有效。
            // 回执校验：先解容器（WBBK1 JSON）再解密，比对明文与本地一致。
            // 注意不能把整个容器 JSON 直接当 combined 喂给 SealedBox——那只是结构碰巧成立、
            // 认证必败（实测踩过）。
            let back = try await dav.get(remote)
            guard back == pack.data,
                  let opened = Self.decrypt(back, account: BackupPrefs.account, password: BackupPrefs.password) else {
                throw BackupError.verifyFailed
            }
        } catch {
            message = "备份失败：\(error.localizedDescription)"
            BackupPrefs.setLastRun(result: "失败 · \(message)")
            return false
        }

        let summary = "\(manual ? "手动" : "自动")备份成功 · \(pack.itemCount) 项 · \(pack.sizeText) · workbench-backup-\(pack.stamp).json.enc"
        message = summary
        BackupPrefs.setLastRun(result: summary)
        NSLog("WORKBENCH_BACKUP_DONE ok items=\(pack.itemCount) bytes=\(pack.data.count)")
        return true
    }

    // MARK: 收集器

    struct Collected {
        var kind: BackupItemKind
        var payload: (kind: BackupItemKind, data: Data)?
        var problem: String?
    }

    private func collect(kinds: [BackupItemKind]) -> [Collected] {
        kinds.map { kind -> Collected in
            switch kind {
            case .chat:
                guard let store = BackupCenter.shared.store else {
                    return Collected(kind: kind, payload: nil, problem: "聊天记录还没准备好（未启动会话）")
                }
                var convs: [[String: Any]] = []
                for (convId, messages) in store.messagesByConv where !convId.hasPrefix("ai:") {
                    guard let arr = try? JSONEncoder().encode(messages),
                          let obj = try? JSONSerialization.jsonObject(with: arr) else { continue }
                    convs.append(["conversationId": convId, "messages": obj])
                }
                return done(kind, convs)

            case .aiConfig:
                let list = AIProfile.loadAll()
                guard let data = try? JSONEncoder().encode(list),
                      let obj = try? JSONSerialization.jsonObject(with: data) else {
                    return Collected(kind: kind, payload: nil, problem: nil)
                }
                return done(kind, obj)

            case .aiChat:
                var transcripts: [[String: Any]] = []
                for p in AIProfile.loadAll() {
                    guard let data = UserDefaults.standard.data(forKey: p.transcriptKey), !data.isEmpty,
                          let msgs = try? JSONSerialization.jsonObject(with: data) else { continue }
                    transcripts.append(["profileId": p.id, "profileName": p.name, "messages": msgs])
                }
                return done(kind, transcripts)

            case .todos:
                // 待办在 Rust 侧 SQLite，Swift 只持有内存快照（启动时 warm）。
                // 还没读入就明确报「未就绪」，而不是悄悄备份一个空数组。
                guard TodoCache.loaded else {
                    return Collected(kind: kind, payload: nil,
                                     problem: "待办还没读入内存，稍后再备份一次")
                }
                let list = TodoCache.items.filter { $0.deletedAt == nil }
                guard let data = try? JSONEncoder().encode(list),
                      let obj = try? JSONSerialization.jsonObject(with: data) else {
                    return Collected(kind: kind, payload: nil, problem: "待办序列化失败")
                }
                return done(kind, obj)

            case .memos:
                let list = MemoStore.shared.memos
                guard let data = try? JSONEncoder().encode(list),
                      let obj = try? JSONSerialization.jsonObject(with: data) else {
                    return Collected(kind: kind, payload: nil, problem: "便签序列化失败")
                }
                return done(kind, obj)

            case .feedsConfig:
                let d = UserDefaults.standard
                var obj: [String: Any] = [:]
                for (key, name) in [("reader.authors", "authors"), ("reader.externalSpecs", "externalSpecs")] {
                    if let raw = d.data(forKey: key),
                       let parsed = try? JSONSerialization.jsonObject(with: raw) {
                        obj[name] = parsed
                    }
                }
                guard !obj.isEmpty else { return Collected(kind: kind, payload: nil, problem: nil) }
                return done(kind, obj)

            case .feedsData:
                guard let data = try? Data(contentsOf: FeedCache.shared.itemsFileURL), !data.isEmpty,
                      let parsed = try? JSONSerialization.jsonObject(with: data) else {
                    return Collected(kind: kind, payload: nil, problem: nil)
                }
                return done(kind, parsed)

            case .feedsCache:
                // 封面是二进制散文件，打包成 zip 再塞进备份包。
                guard let zip = Self.zipDirectory(FeedCache.shared.coversURL) else {
                    return Collected(kind: kind, payload: nil, problem: nil)
                }
                return Collected(kind: kind,
                                 payload: (kind, zip),
                                 problem: nil)

            case .almanacCache:
                var files: [String: String] = [:]
                let root = DiskCache.shared.rootURL
                if let items = try? FileManager.default.contentsOfDirectory(atPath: root.path) {
                    for name in items where name.hasSuffix(".json") {
                        if let data = try? Data(contentsOf: root.appendingPathComponent(name)) {
                            files[name] = data.base64EncodedString()
                        }
                    }
                }
                guard !files.isEmpty else { return Collected(kind: kind, payload: nil, problem: nil) }
                return done(kind, files)
            }
        }
    }

    private func done(_ kind: BackupItemKind, _ obj: Any) -> Collected {
        guard let data = try? JSONSerialization.data(withJSONObject: obj, options: [.sortedKeys]) else {
            return Collected(kind: kind, payload: nil, problem: "\(kind.label) 序列化失败")
        }
        return Collected(kind: kind, payload: (kind, data), problem: nil)
    }

    // MARK: 加密

    /// 密钥派生：SHA-256(账号:密码) → HKDF(info "workbench-backup-v1")。
    /// 与局域网消息加密同一套思路；没有凭据就无法解开备份包。
    static func key(account: String, password: String) -> SymmetricKey {
        let seed = SHA256.hash(data: Data("\(account):\(password)".utf8))
        return HKDF<SHA256>.deriveKey(
            inputKeyMaterial: SymmetricKey(data: Data(seed)),
            info: Data("workbench-backup-v1".utf8),
            outputByteCount: 32
        )
    }

    /// 加密后的容器：`WBBK1` 魔数 + base64(AES-GCM combined)。整体不可读。
    static func encrypt(_ plain: Data, account: String, password: String) -> Data? {
        guard let box = try? AES.GCM.seal(plain, using: key(account: account, password: password)),
              let combined = box.combined else { return nil }
        let obj: [String: Any] = [
            "magic": "WBBK1",
            "createdAt": ISO8601DateFormatter().string(from: Date()),
            "data": combined.base64EncodedString()
        ]
        return try? JSONSerialization.data(withJSONObject: obj, options: [.sortedKeys])
    }

    /// 解开备份容器（设置里的「校验最近一份」用）。
    static func decrypt(_ blob: Data, account: String, password: String) -> Data? {
        guard let obj = try? JSONSerialization.jsonObject(with: blob) as? [String: Any],
              obj["magic"] as? String == "WBBK1",
              let b64 = obj["data"] as? String,
              let combined = Data(base64Encoded: b64),
              let box = try? AES.GCM.SealedBox(combined: combined),
              let plain = try? AES.GCM.open(box, using: key(account: account, password: password)) else {
            return nil
        }
        return plain
    }

    // MARK: WebDAV 客户端

    static func davClient() throws -> WebDavClient {
        guard let base = URL(string: BackupPrefs.server.trimmingCharacters(in: .whitespaces)) else {
            throw BackupError.badServer
        }
        return WebDavClient(base: base,
                            account: BackupPrefs.account.trimmingCharacters(in: .whitespaces),
                            password: BackupPrefs.password)
    }

    /// 把目录打包成 zip（封面缓存用）。走系统 /usr/bin/zip，失败返回 nil。
    static func zipDirectory(_ dir: URL) -> Data? {
        guard FileManager.default.fileExists(atPath: dir.path) else { return nil }
        let out = FileManager.default.temporaryDirectory
            .appendingPathComponent("wb-backup-\(UUID().uuidString).zip")
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/zip")
        proc.arguments = ["-r", "-q", "-X", out.path, "."]
        proc.currentDirectoryURL = dir
        proc.standardOutput = FileHandle.nullDevice
        proc.standardError = FileHandle.nullDevice
        do {
            try proc.run()
            proc.waitUntilExit()
            guard proc.terminationStatus == 0,
                  let data = try? Data(contentsOf: out) else {
                try? FileManager.default.removeItem(at: out)
                return nil
            }
            try? FileManager.default.removeItem(at: out)
            return data
        } catch {
            return nil
        }
    }

    static func stamp() -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyyMMdd-HHmmss"
        f.timeZone = TimeZone(identifier: "Asia/Shanghai")
        return f.string(from: Date())
    }
}

// MARK: - 轻量 WebDAV（只做备份要用的四件事）

struct WebDavClient {
    let base: URL
    let account: String
    let password: String

    private func request(_ method: String, _ path: String, body: Data? = nil) -> URLRequest {
        var url = base
        for part in path.split(separator: "/") {
            url.appendPathComponent(String(part))
        }
        var req = URLRequest(url: url)
        req.httpMethod = method
        req.timeoutInterval = 120
        let auth = Data("\(account):\(password)".utf8).base64EncodedString()
        req.setValue("Basic \(auth)", forHTTPHeaderField: "Authorization")
        if let body {
            req.setValue("application/octet-stream", forHTTPHeaderField: "Content-Type")
            req.httpBody = body
        }
        return req
    }

    /// MKCOL 建目录；已存在（405/301/409）视为成功。
    func ensureDirectory(_ path: String) async throws {
        let req = request("MKCOL", path)
        let (_, resp) = try await URLSession.shared.data(for: req)
        guard let http = resp as? HTTPURLResponse else { throw BackupError.badServer }
        switch http.statusCode {
        case 200..<300: return
        case 301, 405, 409: return   // 已存在
        default: throw BackupError.http(http.statusCode)
        }
    }

    func put(_ path: String, data: Data) async throws {
        let req = request("PUT", path, body: data)
        let (_, resp) = try await URLSession.shared.data(for: req)
        guard let http = resp as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            throw BackupError.http((resp as? HTTPURLResponse)?.statusCode ?? -1)
        }
    }

    func get(_ path: String) async throws -> Data {
        let req = request("GET", path)
        let (data, resp) = try await URLSession.shared.data(for: req)
        guard let http = resp as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            throw BackupError.http((resp as? HTTPURLResponse)?.statusCode ?? -1)
        }
        return data
    }

    /// PROPFIND 列目录（测连接 / 列远端备份用）。
    func list(_ path: String) async throws -> [String] {
        let body = Data("<?xml version=\"1.0\"?><D:propfind xmlns:D=\"DAV:\"><D:prop><D:resourcetype/></D:prop></D:propfind>".utf8)
        var req = request("PROPFIND", path, body: body)
        req.setValue("1", forHTTPHeaderField: "Depth")
        let (data, resp) = try await URLSession.shared.data(for: req)
        guard let http = resp as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            throw BackupError.http((resp as? HTTPURLResponse)?.statusCode ?? -1)
        }
        let text = String(decoding: data, as: UTF8.self)
        // 手工解析 <D:href>：坚果云返回的 XML 很规整，犯不上引正则引擎。
        var names: [String] = []
        var rest = text
        while let start = rest.range(of: "<D:href>") {
            rest = String(rest[start.upperBound...])
            guard let end = rest.range(of: "</D:href>") else { break }
            let href = String(rest[..<end.lowerBound])
            if let last = href.split(separator: "/").last, !last.isEmpty {
                names.append(String(last))
            }
            rest = String(rest[end.upperBound...])
        }
        return names
    }

}

/// 备份/WebDAV 全部错误（文件级，service 与 client 共用）。
enum BackupError: LocalizedError {
    case badServer, http(Int), verifyFailed
    var errorDescription: String? {
        switch self {
        case .badServer: return "服务器地址不合法（要以 https:// 开头）"
        case .http(let code): return "WebDAV 返回 HTTP \(code)（401=账号或应用密码不对，需用坚果云「应用密码」）"
        case .verifyFailed: return "回执校验失败：远端文件与本地不一致"
        }
    }
}

// MARK: - 设置面板（数据页「坚果云备份」区）

/// 坚果云备份设置：凭据（用户填写，落盘但不进代码）、分类开关、周期、手动备份与状态。
struct JianguoyunBackupPanel: View {
    @ObservedObject private var service = JianguoyunBackupService.shared

    @State private var server = BackupPrefs.server
    @State private var account = BackupPrefs.account
    @State private var password = BackupPrefs.password
    @State private var revealPassword = false
    @State private var autoOn = BackupPrefs.autoEnabled
    @State private var intervalDays = BackupPrefs.intervalDays
    @State private var itemStates: [BackupItemKind: Bool] = [:]
    @State private var lastResult = BackupPrefs.lastResult
    @State private var testing = false

    private let intervalChoices: [(Int, String)] = [(1, "每天"), (3, "每 3 天"), (7, "每周"), (30, "每月")]

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            // 凭据：标签列定宽，三个输入框左缘一条竖线。
            VStack(spacing: Space.xs) {
                FormRow(label: "服务器", labelWidth: 72) {
                    field($server, placeholder: "https://dav.jianguoyun.com/dav/")
                }
                FormRow(label: "账号", labelWidth: 72) {
                    field($account, placeholder: "坚果云邮箱")
                }
                FormRow(label: "应用密码", labelWidth: 72) {
                    HStack(spacing: Space.m) {
                        Group {
                            if revealPassword {
                                field($password, placeholder: "安全选项里生成的应用密码")
                            } else {
                                secureField($password, placeholder: "安全选项里生成的应用密码")
                            }
                        }
                        IconButton(icon: revealPassword ? .eyeOff : .eye,
                                   help: revealPassword ? "隐藏密码" : "显示密码") {
                            revealPassword.toggle()
                        }
                    }
                }
                FormRow(label: "", labelWidth: 72) {
                    HStack(spacing: Space.m) {
                        Button("保存凭据") { saveCredentials() }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                        Button {
                            testConnection()
                        } label: {
                            if testing { ProgressView().controlSize(.mini) } else { Text("测试连接") }
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .disabled(testing || account.isEmpty || password.isEmpty)
                        Text("凭据只存在本机；备份包用账号 + 密码派生密钥加密")
                            .font(Type.caption)
                            .foregroundStyle(.tertiary)
                            .lineLimit(1)
                        Spacer(minLength: 0)
                    }
                }
            }

            Hairline().padding(.vertical, Space.m)

            // 计划：开关 + 周期 + 手动执行，一条线。
            FormRow(label: "自动备份", labelWidth: 72) {
                HStack(spacing: Space.m) {
                    Toggle("", isOn: $autoOn)
                        .toggleStyle(.switch)
                        .labelsHidden()
                        .controlSize(.small)
                        .onChange(of: autoOn) { v in
                            BackupPrefs.setAuto(v)
                            refreshLast()
                        }
                    Picker("", selection: $intervalDays) {
                        ForEach(intervalChoices, id: \.0) { v, label in
                            Text(label).tag(v)
                        }
                    }
                    .labelsHidden()
                    .frame(width: 92)
                    .controlSize(.small)
                    .onChange(of: intervalDays) { v in
                        BackupPrefs.setInterval(v)
                        refreshLast()
                    }
                    .disabled(!autoOn)
                    .opacity(autoOn ? 1 : 0.45)

                    Spacer(minLength: Space.m)

                    Button {
                        runNow()
                    } label: {
                        if service.running {
                            ProgressView().controlSize(.mini)
                        } else {
                            Text("立即备份")
                        }
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                    .disabled(service.running || !BackupPrefs.credentialsReady)
                }
            }

            Hairline().padding(.vertical, Space.m)

            // 备份内容：两列对齐，行高一致；缓存类灰字标注。
            VStack(alignment: .leading, spacing: Space.s) {
                Text("备份内容")
                    .font(Type.caption)
                    .foregroundStyle(.secondary)
                LazyVGrid(columns: [GridItem(.flexible(), spacing: Space.xl),
                                    GridItem(.flexible(), spacing: Space.xl)],
                          alignment: .leading,
                          spacing: 0) {
                    ForEach(BackupItemKind.allCases) { kind in
                        itemToggle(kind)
                    }
                }
            }

            if !lastResult.isEmpty || !service.message.isEmpty {
                Hairline().padding(.vertical, Space.m)
                VStack(alignment: .leading, spacing: Space.xxs) {
                    if !lastResult.isEmpty { status(lastResult) }
                    if !service.message.isEmpty { status(service.message) }
                }
            }
        }
        .padding(.vertical, Space.s)
        .onAppear {
            server = BackupPrefs.server
            account = BackupPrefs.account
            password = BackupPrefs.password
            autoOn = BackupPrefs.autoEnabled
            intervalDays = BackupPrefs.intervalDays
            refreshLast()
            for kind in BackupItemKind.allCases {
                itemStates[kind] = BackupPrefs.itemEnabled(kind)
            }
        }
    }

    // MARK: 行部件

    private func itemToggle(_ kind: BackupItemKind) -> some View {
        HStack(spacing: Space.m) {
            Toggle("", isOn: binding(kind))
                .toggleStyle(.switch)
                .labelsHidden()
                .controlSize(.mini)
            Text(kind.label)
                .font(Type.callout)
                .lineLimit(1)
            if let note = note(kind) {
                Text(note)
                    .font(Type.caption)
                    .foregroundStyle(.tertiary)
                    .lineLimit(1)
            }
            Spacer(minLength: 0)
        }
        .frame(height: 30)
    }

    private func note(_ kind: BackupItemKind) -> String? {
        if kind == .aiChat { return "默认关" }
        if kind.isCache { return "缓存" }
        return nil
    }

    private func status(_ text: String) -> some View {
        Text(text)
            .font(Type.caption)
            .foregroundStyle(text.contains("成功") || text.contains("已保存") ? Palette.online : Palette.warn)
            .fixedSize(horizontal: false, vertical: true)
    }

    private func field(_ text: Binding<String>, placeholder: String) -> some View {
        TextField(placeholder, text: text)
            .textFieldStyle(.plain)
            .font(Type.mono)
            .padding(.horizontal, Space.m)
            .frame(height: 26)
            .background(
                RoundedRectangle(cornerRadius: Radius.control, style: .continuous)
                    .fill(Color.primary.opacity(0.05))
            )
    }

    private func secureField(_ text: Binding<String>, placeholder: String) -> some View {
        SecureField(placeholder, text: text)
            .textFieldStyle(.plain)
            .font(Type.mono)
            .padding(.horizontal, Space.m)
            .frame(height: 26)
            .background(
                RoundedRectangle(cornerRadius: Radius.control, style: .continuous)
                    .fill(Color.primary.opacity(0.05))
            )
    }

    private func binding(_ kind: BackupItemKind) -> Binding<Bool> {
        Binding(
            get: { itemStates[kind] ?? kind.defaultEnabled },
            set: { v in
                itemStates[kind] = v
                BackupPrefs.setItem(kind, enabled: v)
            }
        )
    }

    private func saveCredentials() {
        let s = server.trimmingCharacters(in: .whitespaces)
        BackupPrefs.setServer(s.isEmpty ? "https://dav.jianguoyun.com/dav/" : s)
        BackupPrefs.setAccount(account.trimmingCharacters(in: .whitespaces))
        BackupPrefs.setPassword(password)
        server = BackupPrefs.server
        service.message = ""
        service.message = "凭据已保存到本机"
        refreshLast()
    }

    private func testConnection() {
        saveCredentials()
        testing = true
        Task { @MainActor in
            defer { testing = false }
            do {
                let dav = try JianguoyunBackupService.davClient()
                let names = try await dav.list("")
                service.message = "连接成功 · 远端根目录 \(names.count) 项"
            } catch {
                service.message = "连接失败：\(error.localizedDescription)"
            }
        }
    }

    private func runNow() {
        Task { @MainActor in
            let ok = await service.runBackup(manual: true)
            if ok { refreshLast() }
        }
    }

    private func refreshLast() {
        lastResult = BackupPrefs.lastResult
    }
}
