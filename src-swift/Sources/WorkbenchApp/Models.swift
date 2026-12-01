import Foundation

// MARK: - 协议镜像模型（对应 Rust protocol crate，字段只加不删）

/// 统一响应包装：{"ok":true,"data":…} 或 {"ok":false,"error":{…}}
struct ApiEnvelope<T: Decodable>: Decodable {
    let ok: Bool
    let data: T?
    let error: ApiErrorDetail?
}

struct ApiErrorDetail: Decodable, LocalizedError {
    let code: String
    let message: String
    let retryable: Bool
    var errorDescription: String? { message }
}

// MARK: - 设备

struct Peer: Codable, Identifiable, Hashable {
    let deviceId: String
    let name: String
    let ip: String
    let port: Int
    let version: String
    let isSelf: Bool

    enum CodingKeys: String, CodingKey {
        case deviceId = "device_id"
        case name, ip, port, version
        case isSelf = "is_self"
    }

    var id: String { deviceId }
}

struct PeersData: Decodable {
    let peers: [Peer]
    let selfDeviceId: String
    enum CodingKeys: String, CodingKey {
        case peers
        case selfDeviceId = "self_device_id"
    }
}

/// 本机身份，展示在设置页：设备 ID / 名称 / 局域网地址。
struct DeviceInfo {
    var deviceId: String = ""
    var name: String = ""
    var lanIP: String = ""
    var port: Int = 8787
    var version: String = ""

    var lanAddress: String {
        lanIP.isEmpty ? "未检测到" : "http://\(lanIP):\(port)"
    }
}

// MARK: - 聊天

struct ChatMessage: Codable, Identifiable, Hashable {
    let seq: Int
    let id: String
    let clientId: String
    let sender: String
    let body: String
    let createdAt: String
    let v: Int
    let conversationId: String
    let toDevice: String?
    let fromDevice: String?
    /// AI 会话里用来区分气泡类型：nil = 普通文本，tool / plan / approval / diff 各自渲染。
    /// 局域网聊天不用这个字段，老数据没有也是 nil，行为不变。
    let kind: String?
    var meta: [String: String]?

    enum CodingKeys: String, CodingKey {
        case seq, id, sender, body, v, kind, meta
        case clientId = "client_id"
        case createdAt = "created_at"
        case conversationId = "conversation_id"
        case toDevice = "to_device"
        case fromDevice = "from_device"
    }

    /// 缺省字段兼容旧数据（serde default）。
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        seq = try c.decode(Int.self, forKey: .seq)
        id = try c.decode(String.self, forKey: .id)
        clientId = try c.decodeIfPresent(String.self, forKey: .clientId) ?? ""
        sender = try c.decodeIfPresent(String.self, forKey: .sender) ?? ""
        body = try c.decodeIfPresent(String.self, forKey: .body) ?? ""
        createdAt = try c.decodeIfPresent(String.self, forKey: .createdAt) ?? ""
        v = try c.decodeIfPresent(Int.self, forKey: .v) ?? 1
        conversationId = try c.decodeIfPresent(String.self, forKey: .conversationId) ?? "group:lan"
        toDevice = try c.decodeIfPresent(String.self, forKey: .toDevice)
        fromDevice = try c.decodeIfPresent(String.self, forKey: .fromDevice)
        kind = try c.decodeIfPresent(String.self, forKey: .kind)
        meta = try c.decodeIfPresent([String: String].self, forKey: .meta)
    }

    /// 乐观发送用：构造一条待确认消息。
    init(id: String, clientId: String, sender: String, body: String, createdAt: String,
         conversationId: String, toDevice: String?, fromDevice: String?,
         kind: String? = nil, meta: [String: String]? = nil) {
        self.seq = -1
        self.id = id
        self.clientId = clientId
        self.sender = sender
        self.body = body
        self.createdAt = createdAt
        self.v = 1
        self.conversationId = conversationId
        self.toDevice = toDevice
        self.fromDevice = fromDevice
        self.kind = kind
        self.meta = meta
    }
}

struct MessageSendReq: Encodable {
    let id: String
    let clientId: String
    let sender: String
    let body: String
    let createdAt: String
    let conversationId: String
    let toDevice: String?
    let fromDevice: String?

    enum CodingKeys: String, CodingKey {
        case id, sender, body
        case clientId = "client_id"
        case createdAt = "created_at"
        case conversationId = "conversation_id"
        case toDevice = "to_device"
        case fromDevice = "from_device"
    }
}

struct MessagesData: Decodable {
    let messages: [ChatMessage]
    let lastSeq: Int
    enum CodingKeys: String, CodingKey {
        case messages
        case lastSeq = "last_seq"
    }
}

struct MessagePostData: Decodable {
    let seq: Int
}

struct Conversation: Codable, Identifiable, Hashable {
    let id: String
    let title: String
    let isGroup: Bool
    let lastBody: String
    let lastAt: String
    let unread: Int
    let peerOnline: Bool

    enum CodingKeys: String, CodingKey {
        case id, title, unread
        case isGroup = "is_group"
        case lastBody = "last_body"
        case lastAt = "last_at"
        case peerOnline = "peer_online"
    }
}

struct ConversationsData: Decodable {
    let conversations: [Conversation]
}

// MARK: - 待办

struct TodoItem: Codable, Identifiable, Hashable {
    let id: String
    var title: String
    var due: String?
    var done: Bool
    let createdAt: String
    var updatedAt: String
    var sort: Double
    var deletedAt: String?

    enum CodingKeys: String, CodingKey {
        case id, title, due, done, sort
        case createdAt = "created_at"
        case updatedAt = "updated_at"
        case deletedAt = "deleted_at"
    }
}

struct TodoCreateReq: Encodable {
    let title: String
    let due: String?
    let sort: Double
}

/// 待办局部更新。nil 字段不会编码（服务端按「不改」处理）；
/// 清除日期时传空字符串，服务端会写入 "" 表示无截止时间。
struct TodoPatchReq: Encodable {
    var title: String? = nil
    var due: String? = nil
    var done: Bool? = nil
    var sort: Double? = nil
    let updatedAt: String

    enum CodingKeys: String, CodingKey {
        case title, due, done, sort
        case updatedAt = "updated_at"
    }
}

// MARK: - 天气 / 黄历

struct WeatherData: Codable {
    let stale: Bool
    let fetchedAt: String
    let payload: WeatherPayload?
    /// 本次查询对应的地点（精确到区县），旧版本后端不返回时为空。
    var place: String? = nil
    enum CodingKeys: String, CodingKey {
        case stale, payload, place
        case fetchedAt = "fetched_at"
    }
}

/// 地理编码结果（`/api/geocode`）：省 · 市 · 区县 + 经纬度。
struct GeoPlace: Codable, Identifiable, Hashable {
    let name: String
    let admin1: String
    let admin2: String
    let admin3: String
    let country: String
    let latitude: Double
    let longitude: Double
    let display: String

    var id: String { "\(latitude),\(longitude),\(name)" }

    /// 只取最末级（区县/城市）做紧凑标题，如「城关区」。
    var shortName: String {
        display.components(separatedBy: " · ").last ?? name
    }
}

struct WeatherPayload: Codable {
    let current: WeatherCurrent?
}

struct WeatherCurrent: Codable {
    let temperature2m: Double?
    let relativeHumidity2m: Int?
    let windSpeed10m: Double?
    enum CodingKeys: String, CodingKey {
        case temperature2m = "temperature_2m"
        case relativeHumidity2m = "relative_humidity_2m"
        case windSpeed10m = "wind_speed_10m"
    }
}

struct AlmanacData: Codable {
    let date: String
    let yi: [String]
    let ji: [String]
    let ganZhi: String
    let lunar: String
    let chong: String?
    let jiShen: String?
    let jieQi: String?
    let dataVersion: String
    enum CodingKeys: String, CodingKey {
        case date, yi, ji, lunar, chong
        case ganZhi = "gan_zhi"
        case jiShen = "ji_shen"
        case jieQi = "jie_qi"
        case dataVersion = "data_version"
    }
}

// MARK: - 文件快传

struct FileMeta: Codable, Identifiable, Hashable {
    let id: String
    let uploadId: String?
    let filename: String
    let bytes: Int64
    let sha256: String
    let storedPath: String
    let createdAt: String
    enum CodingKeys: String, CodingKey {
        case id, filename, bytes, sha256
        case uploadId = "upload_id"
        case storedPath = "stored_path"
        case createdAt = "created_at"
    }
}

struct FilesData: Decodable { let files: [FileMeta] }

struct UploadInitReq: Encodable {
    let filename: String
    let size: Int64
    let chunkSize: Int64
    let sha256Full: String?
    enum CodingKeys: String, CodingKey {
        case filename, size
        case chunkSize = "chunk_size"
        case sha256Full = "sha256_full"
    }
}

struct UploadInitData: Decodable {
    let uploadId: String
    let offset: Int64
    enum CodingKeys: String, CodingKey {
        case uploadId = "upload_id"
        case offset
    }
}

struct UploadChunkData: Decodable {
    let uploadId: String
    let offset: Int64
    let receivedBytes: Int64
    let sha256ChunkOk: Bool
    enum CodingKeys: String, CodingKey {
        case uploadId = "upload_id"
        case offset, receivedBytes = "received_bytes"
        case sha256ChunkOk = "sha256_chunk_ok"
    }
}

// MARK: - 备份

struct BackupState: Decodable {
    let lastStatus: String
    let lastAttemptAt: String
    let lastSuccessAt: String?
    let lastErrorMessage: String?
    enum CodingKeys: String, CodingKey {
        case lastStatus = "last_status"
        case lastAttemptAt = "last_attempt_at"
        case lastSuccessAt = "last_success_at"
        case lastErrorMessage = "last_error_message"
    }
}

struct BackupStatusData: Decodable {
    let state: BackupState?
    let daysSinceLastSuccess: Int?
    enum CodingKeys: String, CodingKey {
        case state
        case daysSinceLastSuccess = "days_since_last_success"
    }
}

struct TriggerBackupData: Decodable {
    let jobId: String
    enum CodingKeys: String, CodingKey { case jobId = "job_id" }
}

// MARK: - 工具

extension Date {
    /// 解析 ISO8601（含 +08:00 时区）。
    static func fromISO(_ s: String) -> Date? {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let d = f.date(from: s) { return d }
        f.formatOptions = [.withInternetDateTime]
        return f.date(from: s)
    }

    var shortTime: String {
        let f = DateFormatter()
        f.dateFormat = "HH:mm"
        return f.string(from: self)
    }

    var shortDate: String {
        let f = DateFormatter()
        f.dateFormat = "M/d"
        return f.string(from: self)
    }
}
