//! 聊天：私聊定向转发 + 局域网群广播 + 单调 seq + 幂等 id。
//! 每台设备跑一个 App；发私聊 = 本机落库 + HTTP POST 到对方 /api/relay。

use axum::extract::{Query, State};
use axum::Json;
use protocol::{
    ApiOk, Message, MessageSendReq, MessagesData, CONVERSATION_GROUP,
};
use tracing::{info, warn};

use crate::error::Result;
use crate::state::AppState;

/// 插入消息并取 seq。幂等：同 id 返回 None（不广播）。
///
/// 单语句完成「判重 + 插入 + 取 seq」：
/// - `INSERT OR IGNORE` 靠 `id UNIQUE` 去重，省掉一次 SELECT；
/// - `RETURNING seq` 直接拿到自增号，不再 `SELECT MAX(seq)` —— 那条语句要走全表，
///   而且是「别人刚插入就读」的竞态源（可能读到别人的 seq）。
#[allow(clippy::too_many_arguments)]
pub fn insert_and_get_seq(
    state: &AppState,
    id: &str,
    client_id: &str,
    sender: &str,
    body: &str,
    created_at: &str,
    conversation_id: &str,
    to_device: Option<&str>,
    from_device: Option<&str>,
) -> Result<Option<i64>> {
    let conn = state.db();
    let attempt = conn.query_row(
        "INSERT OR IGNORE INTO messages(id,client_id,sender,body,created_at,v,conversation_id,to_device,from_device)
         VALUES(?1,?2,?3,?4,?5,1,?6,?7,?8)
         RETURNING seq",
        rusqlite::params![id, client_id, sender, body, created_at, conversation_id, to_device, from_device],
        |r| r.get::<_, i64>(0),
    );
    match attempt {
        Ok(seq) => Ok(Some(seq)),
        Err(rusqlite::Error::QueryReturnedNoRows) => Ok(None), // 已存在
        Err(e) => Err(e.into()),
    }
}

/// 组装 WS message.new 帧。
fn broadcast_message(
    state: &AppState,
    seq: i64,
    req: &MessageSendReq,
) {
    state.broadcast(protocol::ServerFrame::MessageNew {
        v: protocol::PROTOCOL_VERSION,
        seq,
        id: req.id.clone(),
        client_id: req.client_id.clone(),
        sender: req.sender.clone(),
        body: req.body.clone(),
        created_at: req.created_at.clone(),
        conversation_id: req.conversation_id.clone(),
        to_device: req.to_device.clone(),
        from_device: req.from_device.clone(),
    });
}

/// 本机落库 + 广播，返回最终 seq（幂等时返回库中已有 seq）。
fn store_and_broadcast(state: &AppState, req: &MessageSendReq) -> Result<i64> {
    match insert_and_get_seq(
        state, &req.id, &req.client_id, &req.sender, &req.body, &req.created_at,
        &req.conversation_id, req.to_device.as_deref(), req.from_device.as_deref(),
    )? {
        Some(seq) => { broadcast_message(state, seq, req); Ok(seq) }
        None => {
            let conn = state.db();
            conn.query_row("SELECT seq FROM messages WHERE id=?1", rusqlite::params![&req.id], |r| r.get(0)).map_err(Into::into)
        }
    }
}

/// POST /api/messages —— 前端发消息。私聊定向转发，群聊广播给所有在线 peer。
pub async fn post_message(
    State(state): State<AppState>,
    Json(req): Json<MessageSendReq>,
) -> Result<Json<ApiOk<serde_json::Value>>> {
    let seq = store_and_broadcast(&state, &req)?;

    // 转发给其他设备：私聊只发给目标；群聊发给所有在线 peer。
    // 我们已经在本地落库，转发时用同一 id，对方幂等不会回环。
    let self_id = state.device_id();
    let targets: Vec<(String, u16)> = if req.conversation_id == CONVERSATION_GROUP || req.conversation_id.is_empty() {
        crate::peer_cache::snapshot().into_iter().map(|p| (p.ip, p.port)).collect()
    } else if let Some(to) = &req.to_device {
        crate::peer_cache::snapshot().into_iter()
            .filter(|p| &p.device_id == to)
            .map(|p| (p.ip, p.port)).collect()
    } else {
        Vec::new()
    };
    drop(state); // 释放 State 持有，避免 async 中持锁

    if !targets.is_empty() {
        let relay_body = serde_json::json!({
            "id": req.id,
            "client_id": req.client_id,
            "sender": req.sender,
            "body": req.body,
            "created_at": req.created_at,
            "conversation_id": req.conversation_id,
            "to_device": req.to_device,
            "from_device": if req.from_device.is_some() { req.from_device.clone() } else { Some(self_id) },
        });
        tokio::spawn(async move {
            let client = match reqwest::Client::builder().timeout(std::time::Duration::from_secs(5)).build() {
                Ok(c) => c,
                Err(e) => { warn!(error=%e, "relay client build failed"); return; }
            };
            for (ip, port) in targets {
                let url = format!("http://{}:{}/api/relay", ip, port);
                match client.post(&url).json(&relay_body).send().await {
                    Ok(r) if r.status().is_success() => info!(%url, "relay delivered"),
                    Ok(r) => warn!(%url, status=%r.status(), "relay rejected"),
                    Err(e) => warn!(%url, error=%e, "relay failed"),
                }
            }
        });
    }

    Ok(Json(ApiOk::new(serde_json::json!({ "seq": seq }))))
}

/// POST /api/relay —— 接收其他设备转发来的消息（不再二次转发，防回环）。
pub async fn relay_message(
    State(state): State<AppState>,
    Json(req): Json<MessageSendReq>,
) -> Result<Json<ApiOk<serde_json::Value>>> {
    // 只接受来自其他设备的消息：from_device 必填且不等于本机。
    if req.from_device.as_deref().unwrap_or("").is_empty()
        || req.from_device.as_deref() == Some(state.device_id().as_str()) {
        return Err(crate::error::WorkbenchError::Internal("relay requires foreign from_device".into()));
    }
    // 私聊目标不是本机则拒收（防止被当成跳板）。
    if let Some(to) = &req.to_device {
        if to != &state.device_id() {
            return Err(crate::error::WorkbenchError::Internal("relay target is not this device".into()));
        }
    }
    let seq = store_and_broadcast(&state, &req)?;
    Ok(Json(ApiOk::new(serde_json::json!({ "seq": seq }))))
}

/// GET /api/messages?conversation_id=&after_seq=&before_seq=&limit=200
///
/// 两个方向都支持：
/// - `after_seq`：增量补漏（客户端已有历史，只问新的）；
/// - `before_seq`：向上翻历史（取比它更早的一页，按 seq 倒序取完再翻转）。
///
/// 两者都命中 `idx_messages_conv(conversation_id, seq)`，不再走全表 + 过滤。
pub async fn get_messages(
    State(state): State<AppState>,
    Query(q): Query<std::collections::HashMap<String, String>>,
) -> Result<Json<ApiOk<MessagesData>>> {
    let conv = q.get("conversation_id").cloned().unwrap_or_else(|| CONVERSATION_GROUP.to_string());
    let after_seq: i64 = q.get("after_seq").and_then(|s| s.parse().ok()).unwrap_or(0);
    let before_seq: Option<i64> = q.get("before_seq").and_then(|s| s.parse().ok());
    let limit: i64 = q.get("limit").and_then(|s| s.parse().ok()).unwrap_or(200).min(1000);
    let conn = state.db();

    fn row(r: &rusqlite::Row<'_>) -> rusqlite::Result<Message> {
        Ok(Message {
            seq: r.get(0)?, id: r.get(1)?, client_id: r.get(2)?, sender: r.get(3)?,
            body: r.get(4)?, created_at: r.get(5)?, v: r.get::<_, i64>(6)? as u32,
            conversation_id: r.get(7)?, to_device: r.get(8)?, from_device: r.get(9)?,
        })
    }
    const COLS: &str = "SELECT seq,id,client_id,sender,body,created_at,v,conversation_id,to_device,from_device";

    let messages: Vec<Message> = if let Some(before) = before_seq {        let mut stmt = conn.prepare(&format!(
            "{COLS} FROM messages WHERE conversation_id=?1 AND seq<?2 AND seq>?3 ORDER BY seq DESC LIMIT ?4"
        ))?;
        let mut rows: Vec<Message> = stmt
            .query_map(rusqlite::params![conv, before, after_seq, limit], row)?
            .filter_map(|r| match r { Ok(m) => Some(m), Err(e) => { warn!(error=%e, "message row error"); None } })
            .collect();
        rows.reverse();   // 倒序取完翻回时间正序
        rows
    } else {
        let mut stmt = conn.prepare(&format!(
            "{COLS} FROM messages WHERE conversation_id=?1 AND seq>?2 ORDER BY seq LIMIT ?3"
        ))?;
        let rows: Vec<Message> = stmt.query_map(rusqlite::params![conv, after_seq, limit], row)?
            .filter_map(|r| match r { Ok(m) => Some(m), Err(e) => { warn!(error=%e, "message row error"); None } })
            .collect();
        rows
    };
    let last_seq = messages.last().map(|m| m.seq).unwrap_or(after_seq);
    Ok(Json(ApiOk::new(MessagesData { messages, last_seq })))
}

/// GET /api/conversations —— 会话列表（每会话取最新一条）。
///
/// 用 `GROUP BY conversation_id` 求 `MAX(seq)` 再回连，SQLite 可以只扫
/// `(conversation_id, seq)` 索引；老写法是逐行相关子查询，会话一多就是 N 次索引查找。
pub async fn list_conversations(
    State(state): State<AppState>,
) -> Result<Json<ApiOk<protocol::ConversationsData>>> {
    let conn = state.db();
    let mut stmt = conn.prepare(
        "SELECT m.conversation_id, m.body, m.created_at
         FROM messages m
         JOIN (SELECT conversation_id, MAX(seq) AS s FROM messages GROUP BY conversation_id) latest
           ON latest.conversation_id = m.conversation_id AND latest.s = m.seq
         ORDER BY m.seq DESC LIMIT 100",
    )?;
    let rows = stmt.query_map([], |r| Ok((r.get::<_, String>(0)?, r.get::<_, String>(1)?, r.get::<_, String>(2)?)))?;
    let mut out: Vec<protocol::Conversation> = Vec::new();
    for row in rows.flatten() {
        let (id, last_body, last_at) = row;
        let is_group = id == CONVERSATION_GROUP;
        let title = if is_group {
            "局域网群".to_string()
        } else {
            let did = id.strip_prefix("d:").unwrap_or(&id);
            let cached_name: Option<String> = conn.query_row(
                "SELECT name FROM peers WHERE device_id=?1", rusqlite::params![did], |r| r.get(0),
            ).ok();
            cached_name.unwrap_or_else(|| did.chars().take(8).collect())
        };
        let peer_online = if is_group {
            !crate::peer_cache::snapshot().is_empty()
        } else {
            let did = id.strip_prefix("d:").unwrap_or(&id);
            crate::peer_cache::snapshot().iter().any(|p| p.device_id == did)
        };
        out.push(protocol::Conversation {
            id, title, is_group, last_body, last_at,
            unread: 0, // 未读数由前端按最后阅读时间本地计算，避免跨设备漂移。
            peer_online,
        });
    }
    if out.is_empty() {
        out.push(protocol::Conversation {
            id: CONVERSATION_GROUP.to_string(), title: "局域网群".into(), is_group: true,
            last_body: "还没有消息，打个招呼吧".into(), last_at: String::new(),
            unread: 0, peer_online: !crate::peer_cache::snapshot().is_empty(),
        });
    }
    Ok(Json(ApiOk::new(protocol::ConversationsData { conversations: out })))
}
