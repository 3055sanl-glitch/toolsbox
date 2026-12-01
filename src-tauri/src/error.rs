//! 统一错误类型：库层 thiserror，命令层 anyhow::Context。
//! 所有错误最终映射为 protocol::ApiErr {error:{code,message,retryable}}。

use axum::http::StatusCode;
use axum::response::{IntoResponse, Response};
use axum::Json;
use protocol::{code, ApiErr};
use thiserror::Error;
use tracing::error;

#[derive(Debug, Error)]
pub enum WorkbenchError {
    /// v1.0 配对码时代的错误码，v1.1 起不再构造；保留以兼容契约（字段只加不删）。
    #[allow(dead_code)]
    #[error("missing authorization bearer")]
    AuthMissing,
    #[allow(dead_code)]
    #[error("invalid or reset authorization token")]
    AuthInvalid,
    #[error("todo conflict: stale updated_at")]
    TodoConflict(Option<serde_json::Value>),
    #[error("upload not found: {0}")]
    UploadNotFound(String),
    #[error("upload offset mismatch: expected {expected}, got {got}")]
    UploadOffsetMismatch { expected: u64, got: u64 },
    #[error("upload hash mismatch")]
    UploadHashMismatch,
    #[error("weather unavailable: {0}")]
    WeatherUnavailable(String),
    #[error("almanac date out of range: {0}")]
    AlmanacOutOfRange(String),
    #[error("backup already in progress or too soon")]
    BackupInProgress,
    #[error("disk full: {0}")]
    #[allow(dead_code)]
    DiskFull(String),
    #[error("database snapshot failed: {0}")]
    DbSnapshot(String),
    #[error("keychain lookup failed: {0}")]
    Keychain(String),
    #[error("configuration missing: {0}")]
    ConfigMissing(String),
    #[error("unsupported WS frame version: {0}")]
    #[allow(dead_code)]
    UnsupportedVersion(u32),
    #[error("io error: {0}")]
    Io(#[from] std::io::Error),
    #[error("database error: {0}")]
    Db(#[from] rusqlite::Error),
    #[error("json error: {0}")]
    Json(#[from] serde_json::Error),
    #[error("http error: {0}")]
    Http(#[from] reqwest::Error),
    /// 上游站点不可达 / 返回非 200 / 页面结构变了。可重试。
    #[error("upstream unavailable: {0}")]
    Upstream(String),
    /// 入参不合法（例如剧集 ID 不是数字）。不可重试。
    #[error("invalid input: {0}")]
    BadInput(String),
    #[error("internal error: {0}")]
    Internal(String),
    #[error("anyhow error: {0}")]
    Anyhow(#[from] anyhow::Error),
}

impl WorkbenchError {
    pub fn code(&self) -> &'static str {
        match self {
            Self::AuthMissing => code::AUTH_MISSING,
            Self::AuthInvalid => code::AUTH_INVALID,
            Self::TodoConflict(_) => code::TODO_CONFLICT,
            Self::UploadNotFound(_) => code::UPLOAD_NOT_FOUND,
            Self::UploadOffsetMismatch { .. } => code::UPLOAD_OFFSET_MISMATCH,
            Self::UploadHashMismatch => code::UPLOAD_HASH_MISMATCH,
            Self::WeatherUnavailable(_) => code::WEATHER_UNAVAILABLE,
            Self::AlmanacOutOfRange(_) => code::ALMANAC_OUT_OF_RANGE,
            Self::BackupInProgress => code::BACKUP_IN_PROGRESS,
            Self::DiskFull(_) => code::DISK_FULL,
            Self::DbSnapshot(_) => code::DB_SNAPSHOT,
            Self::Keychain(_) => code::KEYCHAIN,
            Self::ConfigMissing(_) => code::CONFIG_MISSING,
            Self::UnsupportedVersion(_) => code::UNSUPPORTED_VERSION,
            Self::Io(_) => code::IO,
            Self::Db(_) => code::DB_SNAPSHOT,
            Self::Json(_) => code::INTERNAL,
            Self::Http(_) | Self::Upstream(_) => code::NETWORK,
            Self::BadInput(_) => code::INTERNAL,
            Self::Internal(_) | Self::Anyhow(_) => code::INTERNAL,
        }
    }

    pub fn retryable(&self) -> bool {
        matches!(self, Self::Http(_) | Self::WeatherUnavailable(_) | Self::Upstream(_))
    }

    pub fn status(&self) -> StatusCode {
        match self {
            Self::AuthMissing | Self::AuthInvalid => StatusCode::UNAUTHORIZED,
            Self::TodoConflict(_) | Self::UploadOffsetMismatch { .. } | Self::BackupInProgress => {
                StatusCode::CONFLICT
            }
            Self::UploadHashMismatch => StatusCode::UNPROCESSABLE_ENTITY,
            Self::UploadNotFound(_) => StatusCode::NOT_FOUND,
            Self::AlmanacOutOfRange(_) => StatusCode::BAD_REQUEST,
            Self::WeatherUnavailable(_) | Self::Upstream(_) => StatusCode::SERVICE_UNAVAILABLE,
            Self::BadInput(_) => StatusCode::BAD_REQUEST,
            Self::DiskFull(_) => StatusCode::INSUFFICIENT_STORAGE,
            _ => StatusCode::INTERNAL_SERVER_ERROR,
        }
    }
}

impl IntoResponse for WorkbenchError {
    fn into_response(self) -> Response {
        let status = self.status();
        let mut body = ApiErr::new(self.code(), self.to_string(), self.retryable());
        match &self {
            WorkbenchError::TodoConflict(current) => body.error.current = current.clone(),
            WorkbenchError::UploadOffsetMismatch { expected, .. } => body.error.offset = Some(*expected),
            _ => {}
        }
        error!(code = body.error.code, message = %body.error.message, "request failed");
        (status, Json(body)).into_response()
    }
}

pub type Result<T> = std::result::Result<T, WorkbenchError>;

/// 把 anyhow 错误转成统一错误（命令层用）。
#[allow(dead_code)]
pub fn from_anyhow(e: anyhow::Error) -> WorkbenchError {
    WorkbenchError::Internal(e.to_string())
}
