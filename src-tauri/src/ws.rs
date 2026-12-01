//! WebSocket /ws：hello + after_seq 补漏、单调 seq、幂等 id、心跳。
//! 局域网自动信任：无 token；未知 v 显式报错并关闭（契约第 4 条）。

use axum::extract::ws::{Message, WebSocket, WebSocketUpgrade};
use axum::extract::{Query, State};
use axum::response::Response;
use futures::StreamExt;
use protocol::{check_version, ClientFrame, ServerFrame, PROTOCOL_VERSION};
use tokio::time::{interval, Duration};
use tracing::{info, warn};

use crate::state::AppState;

#[derive(serde::Deserialize)]
pub struct WsQuery {
    client_id: String,
    #[serde(default)]
    after_seq: i64,
    /// 预留：将来按会话订阅时用于过滤；当前 WS 推全量帧由前端过滤。
    #[allow(dead_code)]
    #[serde(default)]
    conversation_id: String,
}

/// GET /ws?client_id=&after_seq=N&conversation_id=
pub async fn ws_upgrade(
    State(state): State<AppState>,
    Query(q): Query<WsQuery>,
    upgrade: WebSocketUpgrade,
) -> Response {
    upgrade.on_upgrade(move |ws| ws_handler(ws, state, q))
}

async fn ws_handler(mut ws: WebSocket, state: AppState, q: WsQuery) {
    let mut rx = state.subscribe();
    let server_time = chrono::Utc::now().to_rfc3339();
    let last_seq = {
        let conn = state.db();
        conn.query_row("SELECT COALESCE(MAX(seq),0) FROM messages", [], |r| r.get(0)).unwrap_or(0)
    };
    let hello = ServerFrame::Hello {
        v: PROTOCOL_VERSION,
        client_id: q.client_id.clone(),
        server_time,
        last_seq,
        device_id: state.device_id(),
    };
    let _ = ws.send(Message::Text(serde_json::to_string(&hello).unwrap().into())).await;
    info!(client_id = %q.client_id, last_seq, "ws connected");

    // 先推当前在线设备快照，前端无需再额外发一次 /api/peers。
    let mut peers = crate::peer_cache::snapshot();
    peers.insert(0, protocol::Peer {
        device_id: state.device_id(), name: state.device_name(),
        ip: state.lan_ip().unwrap_or_default(), port: protocol::DEFAULT_PORT,
        version: env!("CARGO_PKG_VERSION").to_string(), is_self: true,
    });
    let _ = ws.send(Message::Text(serde_json::to_string(&ServerFrame::PeersSnapshot {
        v: PROTOCOL_VERSION, peers,
    }).unwrap().into())).await;

    // 历史补漏由前端按当前会话走 HTTP /api/messages 拉取；WS 只推实时帧。
    // 这样打开 App 就能收到所有会话的新消息（含发给本机的私聊），前端自行过滤。
    let _ = &q.after_seq;

    let mut heartbeat = interval(Duration::from_secs(30));
    let mut last_pong = tokio::time::Instant::now();
    let client_id = q.client_id.clone();

    loop {
        tokio::select! {
            _ = heartbeat.tick() => {
                if last_pong.elapsed() > Duration::from_secs(90) {
                    warn!(client_id = %client_id, "ws timeout (no pong for 90s)");
                    break;
                }
                let ping = ServerFrame::Pong { v: PROTOCOL_VERSION, ts: chrono::Utc::now().to_rfc3339() };
                if ws.send(Message::Text(serde_json::to_string(&ping).unwrap().into())).await.is_err() { break; }
            }
            incoming = ws.next() => {
                match incoming {
                    Some(Ok(Message::Text(text))) => {
                        let parsed: serde_json::Value = match serde_json::from_str(&text) {
                            Ok(v) => v, Err(_) => continue,
                        };
                        let v = parsed.get("v").and_then(|x| x.as_u64()).unwrap_or(0) as u32;
                        if let Err(e) = check_version(v) {
                            let err = ServerFrame::Error {
                                v: PROTOCOL_VERSION, code: e.code, message: e.message, retryable: e.retryable,
                            };
                            let _ = ws.send(Message::Text(serde_json::to_string(&err).unwrap().into())).await;
                            break;
                        }
                        let typ = parsed.get("type").and_then(|x| x.as_str()).unwrap_or("");
                        match typ {
                            "ping" => { last_pong = tokio::time::Instant::now(); }
                            "message.send" => {
                                if let Ok(ClientFrame::MessageSend { id, sender, body, created_at, .. }) = serde_json::from_value::<ClientFrame>(parsed) {
                                    // WS 发送视为群聊（前端私聊走 HTTP，因需定向转发）。
                                    match crate::chat::insert_and_get_seq(
                                        &state, &id, &client_id, &sender, &body, &created_at,
                                        protocol::CONVERSATION_GROUP, None, Some(state.device_id().as_str()),
                                    ) {
                                        Ok(Some(seq)) => {
                                            state.broadcast(protocol::ServerFrame::MessageNew {
                                                v: PROTOCOL_VERSION, seq, id, client_id: client_id.clone(),
                                                sender, body, created_at,
                                                conversation_id: protocol::CONVERSATION_GROUP.to_string(),
                                                to_device: None, from_device: Some(state.device_id()),
                                            });
                                        }
                                        Ok(None) => {}
                                        Err(e) => warn!(error=%e, "message insert failed"),
                                    }
                                }
                            }
                            _ => {}
                        }
                    }
                    Some(Ok(Message::Ping(data))) => {
                        last_pong = tokio::time::Instant::now();
                        if ws.send(Message::Pong(data)).await.is_err() { break; }
                    }
                    Some(Ok(Message::Close(_))) | None => break,
                    _ => {}
                }
            }
            broadcast_msg = rx.recv() => {
                match broadcast_msg {
                    Ok(frame) => {
                        if ws.send(Message::Text(serde_json::to_string(&frame).unwrap().into())).await.is_err() { break; }
                    }
                    Err(tokio::sync::broadcast::error::RecvError::Lagged(_)) => continue,
                    Err(_) => break,
                }
            }
        }
    }
    info!(client_id = %client_id, "ws disconnected");
}
