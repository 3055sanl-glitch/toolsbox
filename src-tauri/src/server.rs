//! axum HTTP/WS 服务：单进程内嵌，只绑回环 + 本机 LAN IP。
//!
//! 两个监听器共用同一份状态，但策略不同：
//! - **回环**：本机 App 专用，免验（请求根本出不了这台机器）。
//! - **局域网**：敏感接口必须带 `X-Workbench-Token`；只有
//!   `/health`（设备探测）、`/api/relay`（跨设备消息）、`/api/watch/*`（房间码即凭据）
//!   这三类免验。
//!
//! 不再返回任何 CORS 头：原生 App 的 URLSession 不受同源策略约束，
//! 而浏览器（含任意网页对 127.0.0.1 的请求）拿不到读权限。

use std::net::SocketAddr;

use axum::extract::{Request, State};
use axum::http::StatusCode;
use axum::middleware::{self, Next};
use axum::response::{IntoResponse, Response};
use axum::routing::{get, post};
use axum::Json;
use axum::Router;
use protocol::{code, ApiErr, ApiOk, HealthData, PROTOCOL_VERSION};
use tracing::info;

use crate::auth::auth_check;
use crate::state::AppState;

/// 回环路由：本机 App 用，免验。
pub fn router(state: AppState) -> Router { router_with_business(state) }

/// 局域网路由：在回环路由外面套一层令牌闸门。
pub fn router_lan(state: AppState) -> Router {
    router_with_business(state.clone())
        .layer(middleware::from_fn_with_state(state, lan_guard))
}

/// 免验路径：设备探测、跨设备消息转发、一起看（房间码即能力凭据）。
fn is_public_path(path: &str) -> bool {
    path == "/health"
        || path == "/ws"
        || path == "/api/relay"
        || path.starts_with("/api/watch/")
}

/// 局域网闸门：令牌不对就 401，且不回显期望值。
async fn lan_guard(State(state): State<AppState>, req: Request, next: Next) -> Response {
    if is_public_path(req.uri().path()) {
        return next.run(req).await;
    }
    let token = req
        .headers()
        .get("x-workbench-token")
        .and_then(|v| v.to_str().ok())
        .unwrap_or("");
    if state.token_matches(token) {
        return next.run(req).await;
    }
    (
        StatusCode::UNAUTHORIZED,
        Json(serde_json::json!({
            "ok": false,
            "error": {
                "code": "UNAUTHORIZED",
                "message": "局域网访问需要令牌：在「设置 → 本机身份」复制 X-Workbench-Token",
                "retryable": false
            }
        })),
    )
        .into_response()
}

pub fn router_with_business(state: AppState) -> Router {
    use crate::almanac::get_almanac;
    use crate::backup::{backup_artifacts, backup_status, trigger_backup};
    use crate::chat::{get_messages, list_conversations, post_message, relay_message};
    use crate::discovery::list_peers;
    use crate::todo::{create_todo, delete_todo, list_todos, patch_todo};
    use crate::upload::{
        complete_upload, delete_file, download_file, init_upload, list_files, upload_chunk,
        upload_status,
    };
    use crate::weather::{geocode, get_weather};

    let api = Router::new()
        .route("/api/auth/check", post(auth_check))
        // 设备发现 + 聊天
        .route("/api/peers", get(list_peers))
        .route("/api/conversations", get(list_conversations))
        .route("/api/messages", get(get_messages).post(post_message))
        .route("/api/relay", post(relay_message))
        // 数据底座 + 三张卡
        .route("/api/todos", get(list_todos).post(create_todo))
        .route("/api/todos/{id}", axum::routing::patch(patch_todo).delete(delete_todo))
        .route("/api/weather", get(get_weather))
        .route("/api/geocode", get(geocode))
        .route("/api/almanac", get(get_almanac))
        // 文件快传
        .route("/api/uploads/init", post(init_upload))
        .route("/api/uploads/{id}/chunk", axum::routing::patch(upload_chunk))
        .route("/api/uploads/{id}", get(upload_status))
        .route("/api/uploads/{id}/complete", post(complete_upload))
        .route("/api/files", get(list_files))
        .route("/api/files/{id}", axum::routing::delete(delete_file))
        .route("/api/files/{id}/download", get(download_file))
        // 手动备份
        .route("/api/backup/trigger", post(trigger_backup))
        .route("/api/backup/status", get(backup_status))
        .route("/api/backup/artifacts", get(backup_artifacts))
        // 设置
        .route("/api/settings", get(crate::settings::get_settings).post(crate::settings::put_settings));

    // 聊天里可以直接发 ≤10MB 的文件/图片，正文以 base64 随消息体走，
    // axum 默认 2MB 的 JSON 上限会拒收，这里放宽到 32MB（仍只绑本机 + 局域网）。
    let body_limit = axum::extract::DefaultBodyLimit::max(32 * 1024 * 1024);

    Router::new()
        .route("/health", get(health))
        .route("/ws", get(crate::ws::ws_upgrade))
        .merge(crate::watch::router())
        .merge(api)
        .layer(body_limit)
        .with_state(state)
}

/// GET /health —— 返回本机身份与版本，供 peer 探测。
pub async fn health(State(state): State<AppState>) -> Json<ApiOk<HealthData>> {
    Json(ApiOk::new(HealthData {
        version: env!("CARGO_PKG_VERSION").to_string(),
        uptime_s: state.uptime_s(),
    }))
}

/// 探测本机 LAN IP（非 127.0.0.1 的第一个私网地址）。
pub fn detect_lan_ip() -> Option<std::net::IpAddr> {
    use std::net::UdpSocket;
    let s = UdpSocket::bind("0.0.0.0:0").ok()?;
    s.connect("223.5.5.5:80").ok()?; // 只让内核选路，不实际发包
    let ip = s.local_addr().ok()?.ip();
    if ip.is_loopback() || ip.is_unspecified() { None } else { Some(ip) }
}

/// 启动 axum 服务：回环（免验）+ 局域网（令牌）两个监听器。
pub async fn serve(state: AppState, port: u16) -> anyhow::Result<()> {
    // 局域网监听先起：失败（端口被占）应当直接报错退出，而不是悄悄只剩回环。
    if let Some(ip) = detect_lan_ip() {
        let lan = tokio::net::TcpListener::bind(SocketAddr::from((ip, port))).await?;
        let lan_state = state.clone();
        tokio::spawn(async move {
            info!(%ip, %port, "LAN listener up (token required for sensitive APIs)");
            if let Err(e) = axum::serve(lan, router_lan(lan_state)).await {
                tracing::error!(error = %e, "LAN listener exited");
            }
        });
    } else {
        info!(%port, "LAN IP not detected; only loopback bound");
    }

    let lo = tokio::net::TcpListener::bind(SocketAddr::from(([127, 0, 0, 1], port))).await?;
    info!(%port, "loopback listener up (no auth)");
    axum::serve(lo, router(state)).await?;
    Ok(())
}

/// 未知协议版本显式错误（契约保留）。
#[allow(dead_code)]
pub fn unsupported_version(v: u32) -> ApiErr {
    ApiErr::new(
        code::UNSUPPORTED_VERSION,
        format!("unsupported v={} (expected {})", v, PROTOCOL_VERSION),
        false,
    )
}

#[cfg(test)]
mod tests {
    use super::*;
    use axum::body::Body;
    use axum::http::{Request, StatusCode};
    use tower::ServiceExt;

    fn test_state() -> AppState {
        let conn = rusqlite::Connection::open_in_memory().unwrap();
        crate::db::migrate(&conn).unwrap();
        AppState::new(conn, "device-test".into(), "测试机".into())
    }

    #[tokio::test]
    async fn health_ok_without_token() {
        let app = router(test_state());
        let resp = app.oneshot(Request::builder().uri("/health").body(Body::empty()).unwrap()).await.unwrap();
        assert_eq!(resp.status(), StatusCode::OK);
        let body = axum::body::to_bytes(resp.into_body(), usize::MAX).await.unwrap();
        let v: serde_json::Value = serde_json::from_slice(&body).unwrap();
        assert_eq!(v["ok"], true);
        assert_eq!(v["data"]["version"], env!("CARGO_PKG_VERSION"));
    }

    #[tokio::test]
    async fn lan_sensitive_api_requires_token() {
        let state = test_state();
        let token = state.lan_token();

        // 无令牌 → 401
        let resp = router_lan(state.clone())
            .oneshot(Request::builder().uri("/api/todos").body(Body::empty()).unwrap())
            .await
            .unwrap();
        assert_eq!(resp.status(), StatusCode::UNAUTHORIZED);

        // 错令牌 → 401
        let resp = router_lan(state.clone())
            .oneshot(
                Request::builder()
                    .uri("/api/todos")
                    .header("x-workbench-token", "wrong")
                    .body(Body::empty())
                    .unwrap(),
            )
            .await
            .unwrap();
        assert_eq!(resp.status(), StatusCode::UNAUTHORIZED);

        // 正确令牌 → 200
        let resp = router_lan(state.clone())
            .oneshot(
                Request::builder()
                    .uri("/api/todos")
                    .header("x-workbench-token", token)
                    .body(Body::empty())
                    .unwrap(),
            )
            .await
            .unwrap();
        assert_eq!(resp.status(), StatusCode::OK);

        // 跨设备入口免验：relay 不带令牌也不应该是 401
        let resp = router_lan(state)
            .oneshot(
                Request::builder()
                    .method("POST")
                    .uri("/api/relay")
                    .header("content-type", "application/json")
                    .body(Body::from(r#"{"id":"x","client_id":"c","sender":"s","body":"b","created_at":"2026-01-01T00:00:00Z","from_device":"other"}"#))
                    .unwrap(),
            )
            .await
            .unwrap();
        assert_ne!(resp.status(), StatusCode::UNAUTHORIZED);
    }

    #[tokio::test]
    async fn api_open_without_auth() {
        let app = router(test_state());
        let resp = app.oneshot(Request::builder().uri("/api/todos").body(Body::empty()).unwrap()).await.unwrap();
        assert_eq!(resp.status(), StatusCode::OK);
    }

    #[tokio::test]
    async fn peers_include_self() {
        let app = router(test_state());
        let resp = app.oneshot(Request::builder().uri("/api/peers").body(Body::empty()).unwrap()).await.unwrap();
        assert_eq!(resp.status(), StatusCode::OK);
        let body = axum::body::to_bytes(resp.into_body(), usize::MAX).await.unwrap();
        let v: serde_json::Value = serde_json::from_slice(&body).unwrap();
        assert_eq!(v["data"]["self_device_id"], "device-test");
    }
}
