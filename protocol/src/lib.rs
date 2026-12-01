//! Workbench 共享协议类型（P0 冻结）
//!
//! 本 crate 冻结 `docs/api-contract.md` 的 JSON 契约：统一响应包装、错误码、
//! WS 帧、上传协议、备份 manifest。Mac 端与未来原生端共用同一组类型定义
//! （Kotlin / Swift 手写镜像模型），所有帧带 `v: 1`，未知版本必须显式报错。
//!
//! 硬规则：字段只加不删；任何变更必须走 `format_version` / `v` 升级。

use serde::{Deserialize, Serialize};

/// 协议版本。WS 帧与上传协议的 `v` 字段都取此值。
pub const PROTOCOL_VERSION: u32 = 1;
/// 默认监听端口。
pub const DEFAULT_PORT: u16 = 8787;

// ---------------------------------------------------------------------------
// 统一响应包装：所有 /api/* 返回 `{"ok":true,"data":…}` 或
// `{"ok":false,"error":{code,message,retryable}}`
// ---------------------------------------------------------------------------

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq)]
pub struct ApiOk<T> {
    pub ok: bool,
    pub data: T,
}

impl<T> ApiOk<T> {
    pub fn new(data: T) -> Self {
        Self { ok: true, data }
    }
}

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq)]
pub struct ApiErrorBody {
    pub code: String,
    pub message: String,
    pub retryable: bool,
    /// 409 TODO_CONFLICT 时返回库中当前对象，供用户裁决。其他场景为 None。
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub current: Option<serde_json::Value>,
    /// 409 UPLOAD_OFFSET_MISMATCH 时返回服务端权威 offset。
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub offset: Option<u64>,
}

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq)]
pub struct ApiErr {
    pub ok: bool,
    pub error: ApiErrorBody,
}

impl ApiErr {
    pub fn new(code: impl Into<String>, message: impl Into<String>, retryable: bool) -> Self {
        Self {
            ok: false,
            error: ApiErrorBody {
                code: code.into(),
                message: message.into(),
                retryable,
                current: None,
                offset: None,
            },
        }
    }

    /// 409 TODO_CONFLICT：带上当前对象。
    pub fn with_current(code: impl Into<String>, message: impl Into<String>, current: serde_json::Value) -> Self {
        let mut e = Self::new(code, message, false);
        e.error.current = Some(current);
        e
    }

    /// 409 UPLOAD_OFFSET_MISMATCH：带上服务端 offset。
    pub fn with_offset(code: impl Into<String>, message: impl Into<String>, offset: u64) -> Self {
        let mut e = Self::new(code, message, false);
        e.error.offset = Some(offset);
        e
    }
}

/// 带版本信封的通用帧包装（供不单独定义 struct 的帧使用）。
#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct Envelope<T> {
    pub v: u32,
    #[serde(flatten)]
    pub payload: T,
}

// ---------------------------------------------------------------------------
// 错误码常量（对应 docs/api-contract.md 第 6 节）
// ---------------------------------------------------------------------------

pub mod code {
    pub const AUTH_INVALID: &str = "AUTH_INVALID";
    pub const AUTH_MISSING: &str = "AUTH_MISSING";
    pub const TODO_CONFLICT: &str = "TODO_CONFLICT";
    pub const UPLOAD_OFFSET_MISMATCH: &str = "UPLOAD_OFFSET_MISMATCH";
    pub const UPLOAD_HASH_MISMATCH: &str = "UPLOAD_HASH_MISMATCH";
    pub const UPLOAD_NOT_FOUND: &str = "UPLOAD_NOT_FOUND";
    pub const WEATHER_UNAVAILABLE: &str = "WEATHER_UNAVAILABLE";
    pub const ALMANAC_OUT_OF_RANGE: &str = "ALMANAC_OUT_OF_RANGE";
    pub const BACKUP_IN_PROGRESS: &str = "BACKUP_IN_PROGRESS";
    pub const DISK_FULL: &str = "DISK_FULL";
    pub const DB_SNAPSHOT: &str = "DB_SNAPSHOT";
    pub const KEYCHAIN: &str = "KEYCHAIN";
    pub const CONFIG_MISSING: &str = "CONFIG_MISSING";
    pub const WEBDAV_AUTH: &str = "WEBDAV_AUTH";
    pub const WEBDAV_413_TOO_LARGE: &str = "WEBDAV_413_TOO_LARGE";
    pub const WEBDAV_429_QUOTA: &str = "WEBDAV_429_QUOTA";
    pub const WEBDAV_503_BUSY: &str = "WEBDAV_503_BUSY";
    pub const WEBDAV_VERIFY: &str = "WEBDAV_VERIFY";
    pub const NETWORK: &str = "NETWORK";
    pub const UNSUPPORTED_VERSION: &str = "UNSUPPORTED_VERSION";
    pub const IO: &str = "IO";
    pub const MANIFEST: &str = "MANIFEST";
    pub const ZIP: &str = "ZIP";
    pub const ENCRYPT: &str = "ENCRYPT";
    pub const LOCAL_KEEP: &str = "LOCAL_KEEP";
    pub const WEBDAV_PROPFIND: &str = "WEBDAV_PROPFIND";
    pub const INTERNAL: &str = "INTERNAL";
}

// ---------------------------------------------------------------------------
// 认证 / 配对
// ---------------------------------------------------------------------------

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct AuthCheckData {
    pub device_id: String,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct HealthData {
    pub version: String,
    pub uptime_s: u64,
}

// ---------------------------------------------------------------------------
// 聊天：单调 seq + 幂等 id
// ---------------------------------------------------------------------------

/// 会话 ID：私聊为 `d:<device_id>`，局域网群固定为 `group:lan`。
pub const CONVERSATION_GROUP: &str = "group:lan";
pub fn direct_conversation(device_id: &str) -> String { format!("d:{}", device_id) }

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct Message {
    pub seq: i64,
    pub id: String,
    pub client_id: String,
    pub sender: String,
    pub body: String,
    pub created_at: String,
    pub v: u32,
    /// 所属会话；缺省视为局域网群（向后兼容旧数据）。
    #[serde(default = "default_conversation")]
    pub conversation_id: String,
    /// 私聊目标设备；群聊为 None。
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub to_device: Option<String>,
    /// 发送方设备 ID（用于私聊回复地址）。
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub from_device: Option<String>,
}

fn default_conversation() -> String { CONVERSATION_GROUP.to_string() }

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct MessageSendReq {
    pub id: String,
    pub client_id: String,
    pub sender: String,
    pub body: String,
    pub created_at: String,
    /// 缺省 = 局域网群。
    #[serde(default = "default_conversation")]
    pub conversation_id: String,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub to_device: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub from_device: Option<String>,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct MessagesData {
    pub messages: Vec<Message>,
    pub last_seq: i64,
}

/// 局域网发现到的设备（mDNS TXT + A 记录）。
#[derive(Debug, Clone, Serialize, Deserialize, PartialEq)]
pub struct Peer {
    pub device_id: String,
    pub name: String,
    pub ip: String,
    pub port: u16,
    pub version: String,
    /// 本机自己：前端用于「我」的消息气泡样式。
    #[serde(default)]
    pub is_self: bool,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct PeersData {
    pub peers: Vec<Peer>,
    pub self_device_id: String,
}

/// 会话摘要（前端会话列表用）。
#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct Conversation {
    pub id: String,
    pub title: String,
    pub is_group: bool,
    pub last_body: String,
    pub last_at: String,
    pub unread: u32,
    pub peer_online: bool,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct ConversationsData {
    pub conversations: Vec<Conversation>,
}

// ---------------------------------------------------------------------------
// 待办：软删除 + 乐观锁
// ---------------------------------------------------------------------------

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct Todo {
    pub id: String,
    pub title: String,
    pub due: Option<String>,
    pub done: bool,
    pub created_at: String,
    pub updated_at: String,
    pub sort: f64,
    pub deleted_at: Option<String>,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct TodoCreateReq {
    pub title: String,
    pub due: Option<String>,
    pub sort: Option<f64>,
}

#[derive(Debug, Clone, Serialize, Deserialize, Default)]
pub struct TodoPatchReq {
    pub title: Option<String>,
    pub due: Option<Option<String>>,
    pub done: Option<bool>,
    pub sort: Option<f64>,
    /// 乐观锁依据：客户端持有的 updated_at。落后于库中值则 409。
    pub updated_at: String,
}

// ---------------------------------------------------------------------------
// 上传：tus 语义（服务端权威 offset）
// ---------------------------------------------------------------------------

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct UploadInitReq {
    pub filename: String,
    pub size: u64,
    pub chunk_size: u64,
    pub sha256_full: Option<String>,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct UploadInitData {
    pub upload_id: String,
    pub offset: u64,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct UploadChunkData {
    pub upload_id: String,
    pub offset: u64,
    pub received_bytes: u64,
    pub sha256_chunk_ok: bool,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct UploadCompleteReq {
    pub sha256_full: String,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct UploadStatusData {
    pub upload_id: String,
    pub offset: u64,
    pub size: u64,
    pub status: String,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct FileMeta {
    pub id: String,
    pub upload_id: Option<String>,
    pub filename: String,
    pub bytes: u64,
    pub sha256: String,
    pub stored_path: String,
    pub created_at: String,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct FilesData {
    pub files: Vec<FileMeta>,
}

// ---------------------------------------------------------------------------
// 天气缓存降级
// ---------------------------------------------------------------------------

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct WeatherData {
    /// 命中 30 分钟缓存为 false；断网返回缓存时为 true。
    pub stale: bool,
    pub fetched_at: String,
    /// Open-Meteo 原始 JSON（前端按字段渲染）。
    #[serde(default)]
    pub payload: serde_json::Value,
    /// 本次查询对应的地点文案（精确到区县，如「西藏自治区 · 拉萨市 · 城关区」）。
    #[serde(default)]
    pub place: String,
}

// ---------------------------------------------------------------------------
// 地理编码（区县级定位）
// ---------------------------------------------------------------------------

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq)]
pub struct GeoPlace {
    /// 区县/城市名，如「城关区」。
    pub name: String,
    /// 省级，如「西藏自治区」。
    #[serde(default)]
    pub admin1: String,
    /// 地市级，如「拉萨市」。
    #[serde(default)]
    pub admin2: String,
    /// 区县级，部分数据源可能为空。
    #[serde(default)]
    pub admin3: String,
    #[serde(default)]
    pub country: String,
    pub latitude: f64,
    pub longitude: f64,
    /// 前端直接显示的层级文案（已去重拼接）。
    #[serde(default)]
    pub display: String,
}

// ---------------------------------------------------------------------------
// 黄历（离线静态查表）
// ---------------------------------------------------------------------------

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct AlmanacData {
    pub date: String,
    pub yi: Vec<String>,
    pub ji: Vec<String>,
    pub gan_zhi: String,
    pub lunar: String,
    pub chong: Option<String>,
    pub ji_shen: Option<String>,
    pub jie_qi: Option<String>,
    pub data_version: String,
}

// ---------------------------------------------------------------------------
// 备份状态 / manifest
// ---------------------------------------------------------------------------

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct BackupState {
    pub id: i32,
    pub last_success_at: Option<String>,
    pub last_attempt_at: String,
    pub last_status: String,
    pub last_artifact_name: Option<String>,
    pub last_bytes: Option<u64>,
    pub last_error_code: Option<String>,
    pub last_error_message: Option<String>,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct BackupStatusData {
    pub state: Option<BackupState>,
    pub days_since_last_success: Option<i64>,
    pub job: Option<BackupProgress>,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct TriggerBackupData {
    pub job_id: String,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct ManifestPart {
    pub name: String,
    pub bytes: u64,
    pub sha256: String,
}

/// 备份包自描述 manifest。format_version 是三年后恢复的活路。
#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct Manifest {
    pub format_version: u32,
    pub created_at: String,
    pub machine: String,
    pub app_version: String,
    pub almanac_data_version: String,
    pub db: ManifestPart,
    pub files: ManifestFiles,
    pub encrypted: bool,
    pub parts: Vec<ManifestPart>,
    pub total_parts: u32,
    pub settings_sha256: String,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct ManifestFiles {
    pub count: usize,
    pub bytes: u64,
    pub sha256: String,
}

pub const MANIFEST_FORMAT_VERSION: u32 = 1;

// ---------------------------------------------------------------------------
// WebSocket 帧（服务端 → 客户端 / 客户端 → 服务端）
// 所有帧带 `v: 1`；`type` 字段标识具体帧。
// ---------------------------------------------------------------------------

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(tag = "type")]
pub enum ServerFrame {
    #[serde(rename = "hello")]
    Hello {
        v: u32,
        client_id: String,
        server_time: String,
        last_seq: i64,
        /// 本机设备 ID（v=1 新增，缺省空串）。
        #[serde(default)]
        device_id: String,
    },
    #[serde(rename = "message.new")]
    MessageNew {
        v: u32,
        seq: i64,
        id: String,
        client_id: String,
        sender: String,
        body: String,
        created_at: String,
        #[serde(default = "default_conversation")]
        conversation_id: String,
        #[serde(default, skip_serializing_if = "Option::is_none")]
        to_device: Option<String>,
        #[serde(default, skip_serializing_if = "Option::is_none")]
        from_device: Option<String>,
    },
    #[serde(rename = "peer.online")]
    PeerOnline {
        v: u32,
        peer: Peer,
    },
    #[serde(rename = "peer.offline")]
    PeerOffline {
        v: u32,
        device_id: String,
    },
    #[serde(rename = "peers.snapshot")]
    PeersSnapshot {
        v: u32,
        peers: Vec<Peer>,
    },
    #[serde(rename = "todo.changed")]
    TodoChanged {
        v: u32,
        op: String, // "upsert" | "delete"
        todo: Todo,
    },
    #[serde(rename = "upload.progress")]
    UploadProgress {
        v: u32,
        upload_id: String,
        received_bytes: u64,
        size: u64,
        pct: u8,
    },
    #[serde(rename = "file.received")]
    FileReceived {
        v: u32,
        file: FileMeta,
    },
    #[serde(rename = "backup.progress")]
    BackupProgress {
        v: u32,
        job_id: String,
        stage: String, // freeze|pack|encrypt|propfind|put|verify|done|failed
        pct: u8,
        detail: String,
    },
    #[serde(rename = "pong")]
    Pong {
        v: u32,
        ts: String,
    },
    #[serde(rename = "error")]
    Error {
        v: u32,
        code: String,
        message: String,
        retryable: bool,
    },
}

impl ServerFrame {
    /// 发送前统一打上当前协议版本，避免各 handler 手写 `v` 出错。
    pub fn versioned(self) -> Self {
        match self {
            ServerFrame::Hello { client_id, server_time, last_seq, device_id, .. } => ServerFrame::Hello {
                v: PROTOCOL_VERSION, client_id, server_time, last_seq, device_id,
            },
            ServerFrame::MessageNew { seq, id, client_id, sender, body, created_at, conversation_id, to_device, from_device, .. } => ServerFrame::MessageNew {
                v: PROTOCOL_VERSION, seq, id, client_id, sender, body, created_at,
                conversation_id, to_device, from_device,
            },
            ServerFrame::PeerOnline { peer, .. } => ServerFrame::PeerOnline { v: PROTOCOL_VERSION, peer },
            ServerFrame::PeerOffline { device_id, .. } => ServerFrame::PeerOffline { v: PROTOCOL_VERSION, device_id },
            ServerFrame::PeersSnapshot { peers, .. } => ServerFrame::PeersSnapshot { v: PROTOCOL_VERSION, peers },
            ServerFrame::TodoChanged { op, todo, .. } => ServerFrame::TodoChanged { v: PROTOCOL_VERSION, op, todo },
            ServerFrame::UploadProgress { upload_id, received_bytes, size, pct, .. } => ServerFrame::UploadProgress {
                v: PROTOCOL_VERSION, upload_id, received_bytes, size, pct,
            },
            ServerFrame::FileReceived { file, .. } => ServerFrame::FileReceived { v: PROTOCOL_VERSION, file },
            ServerFrame::BackupProgress { job_id, stage, pct, detail, .. } => ServerFrame::BackupProgress {
                v: PROTOCOL_VERSION, job_id, stage, pct, detail,
            },
            ServerFrame::Pong { ts, .. } => ServerFrame::Pong { v: PROTOCOL_VERSION, ts },
            ServerFrame::Error { code, message, retryable, .. } => ServerFrame::Error {
                v: PROTOCOL_VERSION, code, message, retryable,
            },
        }
    }
}

/// 备份进度（API 与 WS 共用）。
#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct BackupProgress {
    pub job_id: String,
    pub stage: String,
    pub pct: u8,
    pub detail: String,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(tag = "type")]
pub enum ClientFrame {
    #[serde(rename = "message.send")]
    MessageSend {
        v: u32,
        id: String,
        sender: String,
        body: String,
        created_at: String,
    },
    #[serde(rename = "ping")]
    Ping { v: u32, ts: String },
}

/// 校验帧版本：未知 v 返回 UNSUPPORTED_VERSION（由调用方关闭连接）。
pub fn check_version(v: u32) -> Result<(), ApiErrorBody> {
    if v == PROTOCOL_VERSION {
        Ok(())
    } else {
        Err(ApiErrorBody {
            code: code::UNSUPPORTED_VERSION.into(),
            message: format!("unsupported protocol version: {} (expected {})", v, PROTOCOL_VERSION),
            retryable: false,
            current: None,
            offset: None,
        })
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn version_check() {
        assert!(check_version(1).is_ok());
        assert!(check_version(2).is_err());
    }

    #[test]
    fn server_frame_versioned() {
        let f = ServerFrame::Pong { v: 0, ts: "t".into() }.versioned();
        let json = serde_json::to_string(&f).unwrap();
        assert!(json.contains("\"v\":1"));
        assert!(json.contains("\"type\":\"pong\""));
    }

    #[test]
    fn api_err_shape() {
        let e = ApiErr::new(code::AUTH_MISSING, "missing bearer", false);
        let json = serde_json::to_value(&e).unwrap();
        assert_eq!(json["ok"], false);
        assert_eq!(json["error"]["code"], "AUTH_MISSING");
        assert_eq!(json["error"]["retryable"], false);
    }
}
