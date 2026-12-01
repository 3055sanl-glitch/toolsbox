//! 设置：读写 settings 表（KV）。WebDAV 应用密码不通过此端点暴露。
//! 白名单键：天气经纬度、监听端口、备份保留份数、本地 DNS 名。
//! 局域网令牌只读下发（本机回环专用；局域网读它本身就需要令牌，等于不泄露）。

use axum::extract::State;
use axum::Json;
use protocol::ApiOk;
use serde_json::{json, Value};

use crate::error::{Result, WorkbenchError};
use crate::state::AppState;

/// 允许通过 API 读写的设置键（白名单；敏感键永不在列）。
const ALLOWED_KEYS: &[&str] = &[
    "weather_lat",
    "weather_lon",
    "weather_city",
    "listen_port",
    "keep_local_n",
    "lan_dns_name",
];

/// GET /api/settings —— 返回白名单设置（不含 token / 应用密码）。
pub async fn get_settings(State(state): State<AppState>) -> Result<Json<ApiOk<Value>>> {
    let conn = state.db();
    let mut out = serde_json::Map::new();
    for key in ALLOWED_KEYS {
        let v: Option<String> = conn
            .query_row("SELECT value FROM settings WHERE key=?1", rusqlite::params![key], |r| r.get(0))
            .ok();
        out.insert((*key).to_string(), json!(v));
    }
    // 未设置项给默认值（前端据此渲染）
    if out.get("weather_lat").map(|v| v.is_null()).unwrap_or(true) { out.insert("weather_lat".into(), json!("29.65")); }
    if out.get("weather_lon").map(|v| v.is_null()).unwrap_or(true) { out.insert("weather_lon".into(), json!("91.14")); }
    if out.get("weather_city").map(|v| v.is_null()).unwrap_or(true) { out.insert("weather_city".into(), json!("拉萨")); }
    if out.get("keep_local_n").map(|v| v.is_null()).unwrap_or(true) { out.insert("keep_local_n".into(), json!("5")); }
    // 只读：给「设置 → 本机身份」显示与复制用，写请求里出现会被白名单拒绝。
    out.insert("lan_token".into(), json!(state.lan_token()));
    Ok(Json(ApiOk::new(Value::Object(out))))
}

/// POST /api/settings —— 批量写白名单键。
pub async fn put_settings(
    State(state): State<AppState>,
    Json(body): Json<Value>,
) -> Result<Json<ApiOk<serde_json::Value>>> {
    let obj = body.as_object().ok_or_else(|| WorkbenchError::Internal("settings must be an object".into()))?;
    let conn = state.db();
    for (k, v) in obj {
        if !ALLOWED_KEYS.contains(&k.as_str()) {
            return Err(WorkbenchError::Internal(format!("setting key not allowed: {}", k)));
        }
        let val = match v {
            Value::String(s) => s.clone(),
            Value::Number(n) => n.to_string(),
            Value::Bool(b) => b.to_string(),
            _ => return Err(WorkbenchError::Internal(format!("invalid value for {}", k))),
        };
        conn.execute(
            "INSERT INTO settings(key,value) VALUES(?1,?2)
             ON CONFLICT(key) DO UPDATE SET value=excluded.value",
            rusqlite::params![k, val],
        )?;
    }
    Ok(Json(ApiOk::new(json!({"updated": obj.len()}))))
}
